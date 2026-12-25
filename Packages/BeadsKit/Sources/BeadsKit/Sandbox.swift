import Foundation

/// Runs a tool under `sandbox-exec` on data from an untrusted repository: no network, writes only to its own folders, and
/// reads only there and in macOS itself. Everything else is closed, also what does not exist yet or nobody thought of.
struct Sandbox {
    /// Folders the tool may read and write.
    let writable: [URL]
    /// Folders it may only read, its own among them.
    let readable: [URL]
    /// A Dolt database in one of the writable folders, which `dolt` may later open without a sandbox. So the tool can't
    /// change where that `dolt` pushes or its settings, give its git repositories hooks or settings that run code, or
    /// plant links that it would follow.
    var database: URL?

    /// Apple's files, which programs need to start: nothing of the user's is in them.
    private static let system = ["/bin", "/usr/bin", "/usr/lib", "/usr/share", "/System/Library", "/System/Cryptexes",
                                 "/System/Volumes/Preboot/Cryptexes"]
    /// Settings of this Mac. `/etc/localtime` is a link into the folder after it: without the time zone, dates that a
    /// database fills in would be in UTC. The last says which shell `/bin/sh` is, and `sh` complains if it can't read that.
    private static let settings = ["/private/etc/localtime", "/private/var/db/timezone", "/private/var/select"]

    /// The tool gets a TMPDIR of its own, which is deleted afterwards. Throws only `ProcessError`.
    func run(_ executable: URL, _ arguments: [String], environment: [String: String], in directory: URL,
             timeout: Double) async throws -> ProcessOutput {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appending(path: "beads-sandbox-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        } catch {
            throw ProcessError.launchFailed(executable: executable.path, underlying: "\(error)")
        }
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        return try await ProcessRunner.run(executable, arguments,
                                           environment: environment.merging(["TMPDIR": temporaryDirectory.path]) { $1 },
                                           currentDirectory: directory, timeout: timeout,
                                           sandboxProfile: profile(temporaryDirectory: temporaryDirectory))
    }

    /// Later rules win. Tools look at each parent of their folders, so the metadata of those (not the contents) is
    /// readable. A program can't start without reading `/`, which lists only the names in it.
    private func profile(temporaryDirectory: URL) -> String {
        let writable = (writable + [temporaryDirectory]).map(Self.realPath)
        let readable = writable + readable.map(Self.realPath) + Self.system + Self.settings
        // `/etc` and `/var` are links into `/private`.
        let parents = Set(readable.flatMap(Self.parents) + ["/etc", "/var"]).sorted()
        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* \(Self.rules("subpath", writable)) (literal "/dev/null"))
        (deny file-read*)
        (allow file-read-metadata \(Self.rules("literal", parents)))
        (allow file-read* \(Self.rules("subpath", readable)) (literal "/") (literal "/dev/null"))
        \(databaseRules(writable: writable))
        """
    }

    private func databaseRules(writable: [String]) -> String {
        guard let database = database.map(Self.realPath) else { return "" }
        let store = "\(database)/.dolt"
        // Whoever can rename a folder above can put another one in its place.
        let folders = [store] + Self.parents(of: store).filter { folder in
            writable.contains { folder == $0 || folder.hasPrefix($0 + "/") }
        }
        let protected = ["git-remote-cache", "repo_state.json", "config.json", "sql-server.info"]
            .map { "\(store)/\($0)" }
        return """
        (deny file-write* \(Self.rules("subpath", protected)))
        (deny file-write-unlink \(Self.rules("literal", folders)))
        (deny file-write-create (vnode-type SYMLINK))
        """
    }

    private static func rules(_ filter: String, _ paths: [String]) -> String {
        paths.map { path in
            let quoted = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "(\(filter) \"\(quoted)\")"
        }.joined(separator: " ")
    }

    /// The path the kernel checks, also for something that does not exist yet. `URL.resolvingSymlinksInPath` drops a
    /// leading `/private`, which a rule must have.
    private static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else {
            return URL(filePath: realPath(url.deletingLastPathComponent())).appending(path: url.lastPathComponent).path
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func parents(of path: String) -> [String] {
        var parents: [String] = []
        var url = URL(filePath: path)
        while url.path != "/" {
            url.deleteLastPathComponent()
            parents.append(url.path)
        }
        return parents
    }
}
