import Foundation

public struct BdInfo: Hashable, Sendable {
    public let version: String
    /// Schema this `bd` writes (`latest_schema_migration`).
    public let schema: Int
    public init(version: String, schema: Int) { self.version = version; self.schema = schema }
}

public enum BdError: Error, Hashable, Sendable, CustomStringConvertible {
    case missing
    /// `bd` exited with an error; `message` is the reason without warnings.
    case failed(String)

    public var description: String {
        switch self {
        case .missing: "The bundled bd is missing."
        case let .failed(message): message
        }
    }
}

/// Runs the bundled `bd`: always sandboxed, without network, with a private home.
///
/// Every method throws `BdError` when there is no `bd` or it refuses, and `ProcessError` when it could not be started or
/// did not finish: then nothing is known about the command's effect.
public struct BdClient: Sendable {
    /// Issue prefix for `bd init`, which also names the database directory. A clone replaces that database, so no issue
    /// ever gets this prefix.
    static let databaseName = "app"

    let env: ToolEnvironment
    public init(env: ToolEnvironment) { self.env = env }

    /// The `bd` to run; throws `.missing` if there is none.
    @discardableResult
    func executable() throws -> URL {
        guard let bd = env.bdExecutable, FileManager.default.isExecutableFile(atPath: bd.path) else { throw BdError.missing }
        return bd
    }

    public func info() async throws -> BdInfo {
        struct Version: Decodable { let version: String; let latest_schema_migration: Int }
        let out = try await bd(["version", "--json"], in: env.paths.bdHome)
        guard let info = try? JSONDecoder().decode(Version.self, from: out.stdout) else {
            throw BdError.failed("Unexpected output of bd version")
        }
        return BdInfo(version: info.version, schema: info.latest_schema_migration)
    }

    /// `bd init` in an empty directory.
    public func initWorkspace(at workspace: URL) async throws {
        try await bd(["init", "--prefix=\(Self.databaseName)", "--skip-hooks", "--skip-agents", "--non-interactive",
                      "--role=maintainer"], in: workspace)
    }

    public func run(_ step: BdStep, actor: String, in workspace: URL) async throws {
        try await bd(["--actor=\(actor)"] + step.arguments, in: workspace)
    }

    @discardableResult
    private func bd(_ arguments: [String], in workspace: URL) async throws -> ProcessOutput {
        let bd = try executable()
        let out = try await ProcessRunner.run(bd, ["--sandbox"] + arguments, environment: environment(),
                                              currentDirectory: workspace, timeout: 60,
                                              sandboxProfile: sandboxProfile(workspace: workspace, bd: bd))
        guard out.status == 0 else { throw BdError.failed(Self.reason(out)) }
        return out
    }

    /// Built from scratch: `bd` takes names, remotes and consent to migrate from variables, so none are passed on.
    private func environment() -> [String: String] {
        var environment = ToolEnvironment.neutralGitAuthor.merging([
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": env.paths.bdHome.path,
            "LANG": "en_US.UTF-8",
            "BD_NON_INTERACTIVE": "1",
            "BD_DISABLE_METRICS": "1",
            "DO_NOT_TRACK": "1",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_TERMINAL_PROMPT": "0",
        ]) { $1 }
        environment["TMPDIR"] = ProcessInfo.processInfo.environment["TMPDIR"]
        return environment
    }

    /// Like `DoltClient.sandboxProfile`: no network, writes only to the workspace and the private home, and no reading
    /// below the user's home folder except those and `bd` itself. `bd` and git also look at each parent folder of the
    /// workspace, so its metadata (not its contents) is readable.
    private func sandboxProfile(workspace: URL, bd: URL) -> String {
        let home = Self.realPath(URL(filePath: NSHomeDirectory()))
        let allowed = [workspace, env.paths.bdHome].map(Self.realPath)
        let tool = Self.realPath(bd.deletingLastPathComponent())
        let parents = Set(allowed.flatMap { Self.parents(of: $0, below: home) }).sorted()
        let writable = allowed.map { "(subpath \(Self.quote($0)))" }.joined(separator: " ")
        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* \(writable) (literal "/dev/null") (subpath "/private/var/folders"))
        (deny file-read* (subpath \(Self.quote(home))))
        (allow file-read-metadata \(([home] + parents).map { "(literal \(Self.quote($0)))" }.joined(separator: " ")))
        (allow file-read* \(writable) (subpath \(Self.quote(tool))))
        """
    }

    /// The path the kernel checks. `URL.resolvingSymlinksInPath` drops a leading `/private`, which a rule must have.
    private static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func parents(of path: String, below home: String) -> [String] {
        var parents: [String] = []
        var url = URL(filePath: path).deletingLastPathComponent()
        while url.path.hasPrefix(home + "/") {
            parents.append(url.path)
            url.deleteLastPathComponent()
        }
        return parents
    }

    private static func quote(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Why `bd` failed, in its own words: the first line of stderr that is not (part of) a warning, without its
    /// `Error: ` or `Error updating <id>: `. Later lines only repeat it.
    static func reason(_ output: ProcessOutput) -> String {
        let lines = output.stderrString.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        let notices = ["warning", "notice", "note:", "hint:", "tip:", "⚠"]
        var isInNotice = false
        let reason = lines.first { line in
            // Indented lines continue the one above.
            if line.first?.isWhitespace != true { isInNotice = notices.contains(where: line.lowercased().hasPrefix) }
            return !isInNotice
        }
        guard let line = reason ?? lines.first else { return "bd exited with status \(output.status)" }
        return line.trimmingCharacters(in: .whitespaces)
            .replacing(#/^Error(?: [a-z]+ [A-Za-z0-9._-]+)?: /#, with: "")
    }
}
