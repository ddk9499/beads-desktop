import Foundation

public struct BdInfo: Hashable, Sendable {
    public let version: String
    /// Schema this `bd` writes (`latest_schema_migration`).
    public let schema: Int
    public init(version: String, schema: Int) { self.version = version; self.schema = schema }
}

public enum BdError: Error, Hashable, Sendable, CustomStringConvertible {
    case missing
    /// `bd` reported an error; the text is its reason without warnings.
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
/// Every method throws `BdError` when there is no `bd` or it reports an error, and `ProcessError` when it could not be
/// started, crashed or did not finish: then nothing is known about the command's effect.
public struct BdClient: Sendable {
    /// Issue prefix for `bd init`, which also names the database directory. A clone replaces that database, so no issue
    /// ever gets this prefix.
    static let databaseName = "app"

    /// Dolt database directory of a workspace.
    static func database(in workspace: URL) -> URL {
        workspace.appending(path: ".beads/embeddeddolt/\(databaseName)", directoryHint: .isDirectory)
    }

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
        let out = try await bd(["version", "--json"], in: env.paths.bdHome, sandbox: sandbox(for: env.paths.bdHome))
        guard let info = try? JSONDecoder().decode(Version.self, from: out.stdout) else {
            throw BdError.failed("Unexpected output of bd version")
        }
        return BdInfo(version: info.version, schema: info.latest_schema_migration)
    }

    /// `bd init` in an empty directory.
    public func initWorkspace(at workspace: URL) async throws {
        try await bd(["init", "--prefix=\(Self.databaseName)", "--skip-hooks", "--skip-agents", "--non-interactive",
                      "--role=maintainer"], in: workspace, sandbox: sandbox(for: workspace))
    }

    public func run(_ step: BdStep, actor: String, in workspace: URL) async throws {
        try await bd(["--actor=\(actor)"] + step.arguments, in: workspace,
                     sandbox: sandbox(for: workspace, editing: Self.database(in: workspace)))
    }

    @discardableResult
    private func bd(_ arguments: [String], in workspace: URL, sandbox: Sandbox) async throws -> ProcessOutput {
        let out = try await sandbox.run(executable(), ["--sandbox"] + arguments, environment: environment(), in: workspace, timeout: 60)
        switch out.status {
        case 0: return out
        // `bd`'s own answer. A Go program that crashes ends with 2, `sandbox-exec` with other numbers if it can't start it.
        case 1: throw BdError.failed(Self.reason(out))
        default:
            // Only the start: a stack trace follows it.
            let line = Self.firstLine(out) ?? ""
            let detail = line.count > 200 ? line.prefix(200) + "…" : line
            throw ProcessError.unexpectedExit(executable: "bd", status: out.status, detail: detail)
        }
    }

    /// Built from scratch: `bd` takes names, remotes and consent to migrate from variables, so none are passed on.
    private func environment() -> [String: String] {
        ToolEnvironment.neutralGitAuthor.merging([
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
    }

    /// - Parameter database: the database to edit, which is pushed later; `nil` if this workspace's own is thrown away.
    func sandbox(for workspace: URL, editing database: URL? = nil) throws -> Sandbox {
        Sandbox(writable: [workspace, env.paths.bdHome], readable: [try executable().deletingLastPathComponent()],
                home: env.home, database: database)
    }

    /// Why `bd` failed, in its own words: the first line of stderr that is not (part of) a warning, without its
    /// `Error: ` or `Error updating <id>: `. Later lines only repeat it.
    static func reason(_ output: ProcessOutput) -> String {
        guard let line = firstLine(output) else { return "bd exited with status \(output.status)" }
        return line.replacing(#/^Error(?: [a-z]+ [A-Za-z0-9._-]+)?: /#, with: "")
    }

    /// The first line of stderr that is not (part of) a warning, or of a warning if there is nothing else.
    private static func firstLine(_ output: ProcessOutput) -> String? {
        let lines = output.stderrString.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        let notices = ["warning", "notice", "note:", "hint:", "tip:", "⚠"]
        var isInNotice = false
        let line = lines.first { line in
            // Indented lines continue the one above.
            if line.first?.isWhitespace != true { isInNotice = notices.contains(where: line.lowercased().hasPrefix) }
            return !isInNotice
        }
        return (line ?? lines.first)?.trimmingCharacters(in: .whitespaces)
    }
}
