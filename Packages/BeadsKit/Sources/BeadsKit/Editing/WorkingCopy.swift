import Foundation

/// Where a working copy clones from and pushes to.
public struct DoltRemote: Hashable, Sendable {
    /// As dolt expects it, e.g. `git+ssh://git@github.com/owner/repo.git`.
    public let url: String
    public let host: String
    public let identity: SSHIdentity

    public init(url: String, host: String, identity: SSHIdentity) {
        self.url = url
        self.host = host
        self.identity = identity
    }

    public init(_ project: Project) {
        self.init(url: "git+\(project.remote.gitURL)", host: project.remote.host, identity: project.identity)
    }
}

public enum WorkingCopyError: Error, Hashable, Sendable {
    /// Someone else pushed first.
    case rejected
    case readOnly(ReadOnlyReason)
    /// Network, ssh or tool failure, with a user-facing text.
    case failed(String)
}

/// The hidden beads workspace of one project (`projects/<id>/workspace/`). `dolt` does all network work and the
/// checks; `bd` only edits the local database. Callers serialize access.
///
/// Every method throws only `WorkingCopyError`.
public struct WorkingCopy: Sendable {
    let env: ToolEnvironment
    let remote: DoltRemote
    public let workspace: URL
    /// A clone in progress; renamed to `workspace` when complete, so a killed one never looks usable.
    private let staging: URL
    /// TMPDIR of this project's network commands. A killed push leaves index files there, and only a directory that no
    /// other project uses can be emptied safely.
    private let temporaryDirectory: URL

    public init(env: ToolEnvironment, projectDir: URL, remote: DoltRemote) {
        self.env = env
        self.remote = remote
        workspace = projectDir.appending(path: "workspace", directoryHint: .isDirectory)
        staging = projectDir.appending(path: "workspace-new", directoryHint: .isDirectory)
        temporaryDirectory = projectDir.appending(path: "workspace-tmp", directoryHint: .isDirectory)
    }

    /// Dolt database directory inside the workspace.
    public var database: URL { Self.database(in: workspace) }

    private static func database(in workspace: URL) -> URL {
        workspace.appending(path: ".beads/embeddeddolt/\(BdClient.databaseName)", directoryHint: .isDirectory)
    }

    // MARK: - Remote state

    private static let remoteMain = "remotes/origin/main"

    /// Makes the copy equal to the remote's `main`: fetch + hard reset, or a new clone.
    ///
    /// If the remote cannot be reached or refuses access, the copy stays as it was. Throws `.readOnly` only if there is
    /// no `bd` to make a workspace with.
    public func refresh() async throws {
        try await reportingErrors {
            if clonedURL == remote.url, try await update() { return }
            try await clone()
        }
    }

    /// Fetches into the existing copy; `false` if the copy itself is unusable.
    private func update() async throws -> Bool {
        do {
            // Without the branch name dolt succeeds even if the remote's data is gone, and the next push would publish
            // it again.
            try await dolt("fetch", ["origin", "main"], in: database)
            try await hardReset(to: Self.remoteMain)
            try await adoptProjectID(in: workspace)
            return true
        } catch let failure as DoltFailure where failure.isRemoteTrouble {
            throw failure
        } catch let error as WorkingCopyError {
            throw error
        } catch {
            // A stopped task says nothing about the copy.
            if Task.isCancelled { throw error }
            return false
        }
    }

    /// Address the copy was cloned from; `nil` if there is no copy.
    private var clonedURL: String? {
        struct RepoState: Decodable {
            struct Remote: Decodable { let url: String }
            let remotes: [String: Remote]
        }
        let file = database.appending(path: ".dolt/repo_state.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(RepoState.self, from: data).remotes["origin"]?.url
    }

    /// `bd init --remote` could clone as well, but it needs the network and may upgrade the schema. So `bd` makes an
    /// empty workspace, and the database in it is replaced by a clone made with `dolt`.
    private func clone() async throws {
        let bd = BdClient(env: env)
        try bd.executable()
        let fm = FileManager.default
        delete()
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        // Before `bd init`, which takes seconds: offline this fails at once.
        let clone = staging.appending(path: "clone", directoryHint: .isDirectory)
        try await dolt("clone", ["--branch=main", remote.url, clone.path], in: staging)
        let fresh = staging.appending(path: "workspace", directoryHint: .isDirectory)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        try await bd.initWorkspace(at: fresh)
        try fm.removeItem(at: Self.database(in: fresh))
        try fm.moveItem(at: clone, to: Self.database(in: fresh))
        try await adoptProjectID(in: fresh)
        try fm.moveItem(at: fresh, to: workspace)
    }

    /// `bd` refuses a database whose project id differs from the one in `metadata.json`.
    private func adoptProjectID(in workspace: URL) async throws {
        let database = Self.database(in: workspace)
        // Not a real table: leave it unread. `inspect` refuses such a database.
        guard try await tableTypes(in: database)["metadata"] == Self.baseTable else { return }
        struct Row: Decodable { let v: String }
        let rows = try await DoltClient(env: env).query(["SELECT value AS v FROM metadata WHERE `key` = '_project_id'"], in: database)
        guard let id = try JSONDecoder().decode([Row].self, from: rows[0]).first?.v else { return }

        let file = workspace.appending(path: ".beads/metadata.json")
        guard var metadata = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
        }
        guard metadata["project_id"] as? String != id else { return }
        metadata["project_id"] = id
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
    }

    /// Whether the last fetched remote `main` contains the commit.
    public func remoteContains(_ commit: String) async throws -> Bool {
        guard Self.isCommitHash(commit) else { return false }
        return try await reportingErrors {
            let rows = try await DoltClient(env: env).query(
                ["SELECT commit_hash AS h FROM dolt_log('\(Self.remoteMain)') WHERE commit_hash = '\(commit)'"], in: database)
            return try !JSONDecoder().decode([Hash].self, from: rows[0]).isEmpty
        }
    }

    /// Throws `.rejected` if someone else pushed first, `.readOnly(.noWriteAccess)` if the key may not write. After any
    /// other error the push may still have arrived: `refresh`, then ask `remoteContains`.
    public func push() async throws {
        try await reportingErrors {
            do {
                try await dolt("push", ["origin", "main"], in: database)
            } catch let failure as DoltFailure {
                throw failure.pushError
            }
        }
    }

    // MARK: - Local state

    private static let baseTable = "BASE TABLE"
    /// Views that beads itself creates.
    private static let expectedViews: Set<String> = ["ready_issues", "blocked_issues"]

    /// Throws `.readOnly` unless the database is safe for `bd` and has exactly this schema.
    ///
    /// Views, triggers and procedures are SQL from the repository that `bd`'s statements could run. `information_schema`
    /// can't be redefined by the database; a table is read only after that shows it to be a real one.
    public func inspect(schema: Int) async throws {
        try await reportingErrors {
            let types = try await tableTypes(in: database)
            func requireTable(_ name: String) throws {
                guard let type = types[name] else { throw unsafe("no table \(name)") }
                guard type == Self.baseTable else { throw unsafe("the view \(name)") }
            }
            try requireTable("schema_migrations")

            struct Version: Decodable { let v: Int }
            struct Name: Decodable { let n: String }
            let rows = try await DoltClient(env: env).query([
                "SELECT COALESCE(MAX(version), 0) AS v FROM schema_migrations",
                "SELECT trigger_name AS n FROM information_schema.triggers WHERE trigger_schema = DATABASE()",
                "SELECT routine_name AS n FROM information_schema.routines WHERE routine_schema = DATABASE()",
            ], in: database)
            let decoder = JSONDecoder()
            // First the version: another schema may lack some tables or come with views of its own.
            let found = try decoder.decode([Version].self, from: rows[0]).first?.v ?? 0
            guard found == schema else { throw WorkingCopyError.readOnly(.schema(found: found, supported: schema)) }

            try BeadsReader.knownTables.union(["metadata"]).sorted().forEach(requireTable)
            let views = types.filter { $0.value != Self.baseTable }.keys
            if let view = Set(views).subtracting(Self.expectedViews).min() { throw unsafe("the view \(view)") }
            if let trigger = try decoder.decode([Name].self, from: rows[1]).first { throw unsafe("the trigger \(trigger.n)") }
            if let routine = try decoder.decode([Name].self, from: rows[2]).first { throw unsafe("the stored procedure \(routine.n)") }
        }
    }

    private func unsafe(_ what: String) -> WorkingCopyError { .readOnly(.unsafeDatabase(what)) }

    /// Lowercased name → `BASE TABLE`, `VIEW`, ….
    private func tableTypes(in database: URL) async throws -> [String: String] {
        struct Row: Decodable { let n: String; let t: String }
        let rows = try await DoltClient(env: env).query(
            ["SELECT LOWER(table_name) AS n, UPPER(table_type) AS t FROM information_schema.tables WHERE table_schema = DATABASE()"],
            in: database)
        return Dictionary(try JSONDecoder().decode([Row].self, from: rows[0]).map { ($0.n, $0.t) }) { first, _ in first }
    }

    private struct Hash: Decodable { let h: String }

    /// Hash of the local HEAD commit.
    public func head() async throws -> String {
        try await reportingErrors {
            let rows = try await DoltClient(env: env).query(["SELECT DOLT_HASHOF('HEAD') AS h"], in: database)
            guard let hash = try JSONDecoder().decode([Hash].self, from: rows[0]).first?.h, Self.isCommitHash(hash) else {
                throw DoltError.malformedOutput("no HEAD commit")
            }
            return hash
        }
    }

    /// Makes the copy equal to a local commit, uncommitted changes included.
    public func reset(to commit: String) async throws {
        try await reportingErrors {
            guard Self.isCommitHash(commit) else { throw DoltError.queryFailed("invalid commit \(commit)") }
            try await hardReset(to: commit)
        }
    }

    /// Runs as sandboxed SQL: unlike the network commands it needs nothing outside the database.
    private func hardReset(to revision: String) async throws {
        // A reset keeps tables that were never committed; `DOLT_CLEAN` drops them, except those beads keeps local.
        _ = try await DoltClient(env: env).query(["CALL DOLT_RESET('--hard', '\(revision)')", "CALL DOLT_CLEAN()"], in: database)
    }

    public func delete() {
        for directory in [workspace, staging, temporaryDirectory] { try? FileManager.default.removeItem(at: directory) }
    }

    /// Dolt writes hashes in base32. They are spliced into SQL, so nothing else may pass.
    private static func isCommitHash(_ s: String) -> Bool {
        s.wholeMatch(of: /[0-9a-v]{32}/) != nil
    }

    // MARK: - Running dolt

    /// Runs a dolt command that talks to the remote, with the project's key like every `git` call. No sandbox: ssh needs
    /// the network, the key and the shared connection.
    private func dolt(_ command: String, _ arguments: [String], in directory: URL) async throws {
        if let key = remote.identity.privateKeyPath, !FileManager.default.isReadableFile(atPath: key) {
            throw WorkingCopyError.failed(RemoteError.keyFileMissing(path: key).description)
        }
        let fm = FileManager.default
        try? fm.removeItem(at: temporaryDirectory)
        try fm.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporaryDirectory) }

        let environment = env.doltEnvironment()
            .merging(env.gitEnvironment(remote.identity, host: remote.host)) { $1 }
            .merging(ToolEnvironment.neutralGitAuthor) { $1 }
            .merging(["TMPDIR": temporaryDirectory.path]) { $1 }
        let out: ProcessOutput
        do {
            // Long: a clone may be big, and dolt repeats a refused push for about 16 s before it gives up.
            out = try await ProcessRunner.run(env.doltExecutable, [command] + arguments, environment: environment,
                                              currentDirectory: directory, timeout: 600)
        } catch {
            // Not finished: that is about the connection, not about the copy.
            throw WorkingCopyError.failed("\(error)")
        }
        guard out.status == 0 else { throw DoltFailure(command: command, output: out.stderrString) }
    }

    /// Translates everything the tools throw into the one error type of this API.
    private func reportingErrors<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as WorkingCopyError {
            throw error
        } catch let failure as DoltFailure {
            throw failure.error
        } catch BdError.missing {
            throw WorkingCopyError.readOnly(.bdUnavailable(BdError.missing.description))
        } catch let error as CocoaError {
            throw WorkingCopyError.failed(error.localizedDescription)
        } catch {
            throw WorkingCopyError.failed("\(error)")
        }
    }
}

/// A dolt network command that ended with an error.
struct DoltFailure: Error {
    let command: String
    /// stderr as a person would want to read it.
    let output: String

    /// - Parameter output: raw stderr. Without a terminal, dolt writes all frames of its spinner into it
    ///   (`- Uploading...\ Uploading...`) and glues the first line of the message to the last frame; ssh ends its
    ///   lines with CR LF; `hint:` lines are about dolt's own command line.
    init(command: String, output: String) {
        self.command = command
        self.output = output
            .replacing(/[-\\|\/] [A-Z][a-z]+\.\.\./, with: "")
            .split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("hint:") && !$0.allSatisfy(\.isWhitespace) }
            .joined(separator: "\n")
    }

    /// The remote could not be reached or refused access, so the local copy is not to blame. git ends every such
    /// message, whatever the cause, with this line.
    var isRemoteTrouble: Bool { output.contains("Could not read from remote repository") }

    var error: WorkingCopyError {
        let cause = output.contains("contains no Dolt data") ? .noBeadsData : RemoteError.classify(stderr: output, command: command)
        return .failed(cause.description)
    }

    /// The meaning of the failure if the command was a push. Substrings, most specific first: `isRemoteTrouble` holds
    /// for a refused write as well.
    var pushError: WorkingCopyError {
        if output.contains("(non-fast-forward)") { return .rejected }
        // GitHub's words for a user without write access, a read-only deploy key and an archived repository.
        let refusals = [/Permission to \S+ denied to/, /marked as read only/, /archived so it is read-only/]
        if refusals.contains(where: { output.contains($0) }) { return .readOnly(.noWriteAccess) }
        return error
    }
}
