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
    /// The database of a complete clone that did not become a workspace, because `bd init` failed. Nothing else gets this
    /// name: a clone that was stopped looks almost the same.
    private let download: URL
    /// TMPDIR of this project's network commands. A killed push leaves index files there, and only a directory that no
    /// other project uses can be emptied safely.
    private let temporaryDirectory: URL

    public init(env: ToolEnvironment, projectDir: URL, remote: DoltRemote) {
        self.env = env
        self.remote = remote
        workspace = projectDir.appending(path: "workspace", directoryHint: .isDirectory)
        staging = projectDir.appending(path: "workspace-new", directoryHint: .isDirectory)
        download = projectDir.appending(path: "workspace-clone", directoryHint: .isDirectory)
        temporaryDirectory = projectDir.appending(path: "workspace-tmp", directoryHint: .isDirectory)
    }

    /// Dolt database directory inside the workspace.
    public var database: URL { BdClient.database(in: workspace) }

    // MARK: - Remote state

    private static let remoteMain = "remotes/origin/main"

    /// Makes the copy equal to the remote's `main`: fetch + hard reset, or a new clone.
    ///
    /// If the remote cannot be reached or refuses access, the copy stays as it was. Throws `.readOnly` only if there is
    /// no `bd` to make a workspace with.
    public func refresh() async throws {
        try await reportingErrors {
            if try await update(database, finally: { try await adoptProjectID(in: workspace) }) { return }
            try await clone()
        }
    }

    /// Makes an existing clone equal to the remote's `main`; `false` if it is unusable or there is none.
    private func update(_ database: URL, finally finish: () async throws -> Void = {}) async throws -> Bool {
        guard Self.clonedURL(of: database) == remote.url else { return false }
        do {
            // Without the branch name dolt succeeds even if the remote's data is gone, and the next push would publish
            // it again.
            try await dolt("fetch", ["origin", "main"], in: database, timeout: Self.downloadTimeout)
            try await hardReset(database, to: Self.remoteMain)
            try await finish()
            return true
        } catch let failure as DoltFailure where failure.hasOutsideCause {
            throw failure
        } catch let error as WorkingCopyError {
            throw error
        } catch {
            // A stopped task says nothing about the copy.
            if Task.isCancelled { throw error }
            return false
        }
    }

    /// Address a database was cloned from; `nil` if there is no database.
    private static func clonedURL(of database: URL) -> String? {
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
    ///
    /// An older copy or download stays until there is a new one: if they can't be updated, the reason may also be git or
    /// the connection, and then the clone fails, too.
    private func clone() async throws {
        let bd = BdClient(env: env)
        try bd.executable()
        let fm = FileManager.default
        try? fm.removeItem(at: staging)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        // Before `bd init`, which takes seconds: offline this fails at once.
        if try await !update(download) {
            let clone = staging.appending(path: "clone", directoryHint: .isDirectory)
            do {
                try await dolt("clone", ["--branch=main", remote.url, clone.path], in: staging, timeout: Self.downloadTimeout)
            } catch let failure as DoltFailure where failure.hasNoData {
                delete()
                throw failure
            }
            try? fm.removeItem(at: download)
            try fm.moveItem(at: clone, to: download)
        }
        let fresh = staging.appending(path: "workspace", directoryHint: .isDirectory)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        try await bd.initWorkspace(at: fresh)
        try fm.removeItem(at: BdClient.database(in: fresh))
        try fm.moveItem(at: download, to: BdClient.database(in: fresh))
        try await adoptProjectID(in: fresh)
        try? fm.removeItem(at: workspace)
        try fm.moveItem(at: fresh, to: workspace)
    }

    /// `bd` refuses a database whose project id differs from the one in `metadata.json`.
    private func adoptProjectID(in workspace: URL) async throws {
        let database = BdClient.database(in: workspace)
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
    ///
    /// If neither the remote nor the connection is to blame, the copy is deleted: the next push from it would fail as well.
    public func push() async throws {
        try await reportingErrors {
            guard Self.clonedURL(of: database) == remote.url else {
                throw WorkingCopyError.failed("The local copy belongs to another address, so nothing was pushed.")
            }
            do {
                try await dolt("push", ["origin", "main"], in: database)
            } catch let failure as DoltFailure {
                if case .failed = failure.pushError, !failure.hasOutsideCause { delete() }
                throw failure.pushError
            }
        }
    }

    /// Bytes of new data after which `compact` does something: 100 to 180 edits.
    private static let compactionThreshold = 10_000_000

    /// Dolt keeps every state its tables went through, about 0.1 MB for each edit, until it is told to clean up. That takes
    /// less than a second and moves what is left to `oldgen`. (Its git cache of the remote it cleans once a day by itself.)
    /// A failure does no harm.
    public func compact() async {
        let files = try? FileManager.default.contentsOfDirectory(
            at: database.appending(path: ".dolt/noms"), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        let sizes = (files ?? []).compactMap { file -> Int? in
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            return values?.isRegularFile == true ? values?.fileSize : nil
        }
        guard sizes.reduce(0, +) > Self.compactionThreshold else { return }
        _ = try? await DoltClient(env: env).query(["CALL DOLT_GC()"], in: database)
    }

    // MARK: - Local state

    private static let baseTable = "BASE TABLE"

    /// Throws `.readOnly` unless the database has exactly this schema and holds no SQL except what `bd` itself puts there.
    ///
    /// `bd`'s statements would run that SQL, and what it reads, such as a file from this Mac, would be published with the
    /// edit. `information_schema` can't be redefined by the database; a table is read only after that shows it to be a
    /// real one.
    public func inspect(schema: Int) async throws {
        try await reportingErrors {
            let dolt = DoltClient(env: env)
            let decoder = JSONDecoder()
            struct Name: Decodable { let n: String }
            // A push publishes commits, but the queries below read the tables as they are now.
            let status = try await dolt.query(["SELECT DISTINCT table_name AS n FROM dolt_status ORDER BY n"], in: database)
            let changed = try decoder.decode([Name].self, from: status[0]).map(\.n)
            guard changed.isEmpty else {
                throw WorkingCopyError.failed("The local copy has uncommitted changes (\(changed.joined(separator: ", "))).")
            }

            let types = try await tableTypes(in: database)
            func requireTable(_ name: String) throws {
                guard let type = types[name] else { throw unsafe("no table \(name)") }
                guard type == Self.baseTable else { throw unsafe("the view \(name)") }
            }
            try requireTable("schema_migrations")
            // First the version: another schema may lack some tables or come with views of its own.
            struct Version: Decodable { let v: Int }
            let versions = try await dolt.query(["SELECT COALESCE(MAX(version), 0) AS v FROM schema_migrations"], in: database)
            let found = try decoder.decode([Version].self, from: versions[0]).first?.v ?? 0
            guard found == schema else { throw WorkingCopyError.readOnly(.schema(found: found, supported: schema)) }

            try BeadsReader.knownTables.union(["metadata"]).sorted().forEach(requireTable)
            if let foreign = try await StoredSQL.all(in: database, dolt: dolt).first(where: { !$0.isCreatedByBd }) {
                throw unsafe("\(foreign.kind) \(foreign.name)")
            }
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
            try await hardReset(database, to: commit)
        }
    }

    /// Runs as sandboxed SQL: unlike the network commands it needs nothing outside the database.
    private func hardReset(_ database: URL, to revision: String) async throws {
        // A reset keeps tables that were never committed; `DOLT_CLEAN` drops them, except those beads keeps local.
        _ = try await DoltClient(env: env).query(["CALL DOLT_RESET('--hard', '\(revision)')", "CALL DOLT_CLEAN()"], in: database)
    }

    public func delete() {
        for directory in [workspace, staging, download, temporaryDirectory] { try? FileManager.default.removeItem(at: directory) }
    }

    /// Dolt writes hashes in base32. They are spliced into SQL, so nothing else may pass.
    private static func isCommitHash(_ s: String) -> Bool {
        s.wholeMatch(of: /[0-9a-v]{32}/) != nil
    }

    // MARK: - Running dolt

    /// Long, because a database may be big, and a stopped download starts over.
    private static let downloadTimeout: TimeInterval = 1800

    /// Runs a dolt command that talks to the remote, with the project's key like every `git` call. No sandbox: ssh needs
    /// the network, the key and the shared connection.
    private func dolt(_ command: String, _ arguments: [String], in directory: URL, timeout: TimeInterval = 600) async throws {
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
            .merging([
                "TMPDIR": temporaryDirectory.path,
                // dolt keeps git repositories inside the copy: no hook in them may run.
                "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.hooksPath", "GIT_CONFIG_VALUE_0": "/dev/null",
            ]) { $1 }
        let out: ProcessOutput
        do {
            // Even a refused push takes a while: dolt repeats it for about 16 s before it gives up.
            out = try await ProcessRunner.run(env.doltExecutable, [command] + arguments, environment: environment,
                                              currentDirectory: directory, timeout: timeout)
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

/// A piece of SQL that a database carries and that runs when somebody uses its tables.
struct StoredSQL: Hashable, Decodable {
    /// What it is, in the words of `ReadOnlyReason.unsafeDatabase`.
    let kind: String
    let name: String
    let body: String

    private static let columnDefault = "the default of"

    /// Every place where SQL can hide. Dolt keeps views, triggers, events and procedures in two tables of its own. They are
    /// read as well, because `bd` contains another version of Dolt than the one that answers here.
    private static let queries = [
        query("'the view'", "table_name", "view_definition", from: "information_schema.views WHERE table_schema = DATABASE()"),
        query("'the trigger'", "trigger_name", "action_statement",
              from: "information_schema.triggers WHERE trigger_schema = DATABASE()"),
        query("'the event'", "event_name", "event_definition", from: "information_schema.events WHERE event_schema = DATABASE()"),
        query("'the stored procedure'", "routine_name", "''",
              from: "information_schema.routines WHERE routine_schema = DATABASE()"),
        query("CONCAT('the ', type)", "name", "fragment", from: "dolt_schemas"),
        query("'the stored procedure'", "name", "create_stmt", from: "dolt_procedures"),
        // A table that lives on another branch, with whatever is stored there.
        query("'the nonlocal table'", "table_name", "target_ref", from: "dolt_nonlocal_tables"),
        // Before the columns: its own is hidden there, but turns the plain defaults of the table into expressions.
        query("'the expression index'", "index_name", "expression",
              from: "information_schema.statistics WHERE table_schema = DATABASE() AND expression IS NOT NULL"),
        // `extra` tells an expression from a plain value that only looks like one.
        query("IF(generation_expression <> '' OR extra LIKE '% GENERATED', 'the generated column', '\(columnDefault)')",
              "CONCAT(table_name, '.', column_name)",
              "CONCAT(extra, ': ', COALESCE(column_default, generation_expression, ''))",
              from: """
              information_schema.columns
              WHERE table_schema = DATABASE() AND (extra NOT IN ('', 'auto_increment') OR generation_expression <> '')
              """),
        query("'the CHECK constraint'", "constraint_name", "check_clause",
              from: "information_schema.check_constraints WHERE constraint_schema = DATABASE()"),
    ]

    private static func query(_ kind: String, _ name: String, _ body: String, from source: String) -> String {
        "SELECT \(kind) AS kind, \(name) AS name, \(body) AS body FROM \(source)"
    }

    static func all(in database: URL, dolt: DoltClient) async throws -> [StoredSQL] {
        try await dolt.query(queries, in: database).flatMap { try JSONDecoder().decode([StoredSQL].self, from: $0) }
    }

    var isCreatedByBd: Bool { Self.createdByBd.contains(comparable) }

    /// A default does the same in every column, so it is allowed by its text alone; everything else by name and text.
    var comparable: StoredSQL {
        kind == Self.columnDefault ? StoredSQL(kind: kind, name: "", body: body) : self
    }

    /// All SQL in a database made by the bundled `bd`; a test compares it with a new one. Databases that it migrated from
    /// an older schema have the same texts: checked with releases from 0.56 on, the first with Dolt on macOS.
    static let createdByBd: Set<StoredSQL> = {
        let defaults = [
            "DEFAULT_GENERATED: CURRENT_TIMESTAMP",
            "DEFAULT_GENERATED on update CURRENT_TIMESTAMP: CURRENT_TIMESTAMP",
            "DEFAULT_GENERATED: json_object()",
        ]
        let oneTarget = "((((NOT(`depends_on_issue_id` IS NULL)) + (NOT(`depends_on_wisp_id` IS NULL)))"
            + " + (NOT(`depends_on_external` IS NULL))) = 1)"
        let checks = [
            "ck_dep_one_target": oneTarget,
            "ck_wisp_dep_one_target": oneTarget,
            "ck_epoch_minted_addresses_gone_not_before_mint": "(`gone_at_epoch` IS NULL OR (`gone_at_epoch` >= `minted_epoch`))",
            "ck_store_epoch_singleton": "(`id` = 1)",
        ]
        return Set(defaults.map { StoredSQL(kind: columnDefault, name: "", body: $0) }
            + checks.map { StoredSQL(kind: "the CHECK constraint", name: $0, body: $1) }
            + viewsOfBd.flatMap { name, definition in
                [definition, "CREATE OR REPLACE VIEW \(name) AS\n\(definition)"]
                    .map { StoredSQL(kind: "the view", name: name, body: $0) }
            })
    }()

    private static let viewsOfBd = [
        "blocked_issues": """
            WITH done_frozen AS (
                SELECT name FROM custom_statuses WHERE category IN ('done', 'frozen')
            )
            SELECT
                i.*,
                (SELECT COUNT(*)
                 FROM dependencies d
                 WHERE d.issue_id = i.id
                   AND d.type = 'blocks'
                   AND EXISTS (
                     SELECT 1 FROM issues blocker
                     WHERE blocker.id = d.depends_on_issue_id
                       AND blocker.status NOT IN ('closed', 'pinned')
                       AND blocker.status NOT IN (SELECT name FROM done_frozen)
                   )
                ) as blocked_by_count
            FROM issues i
            WHERE i.status NOT IN ('closed', 'pinned')
              AND i.status NOT IN (SELECT name FROM done_frozen)
              AND EXISTS (
                SELECT 1 FROM dependencies d
                WHERE d.issue_id = i.id
                  AND d.type = 'blocks'
                  AND EXISTS (
                    SELECT 1 FROM issues blocker
                    WHERE blocker.id = d.depends_on_issue_id
                      AND blocker.status NOT IN ('closed', 'pinned')
                      AND blocker.status NOT IN (SELECT name FROM done_frozen)
                  )
              )
            """,
        "ready_issues": """
            WITH RECURSIVE
              blocked_directly AS (
                SELECT DISTINCT d.issue_id
                FROM dependencies d
                WHERE d.type = 'blocks'
                  AND EXISTS (
                    SELECT 1 FROM issues blocker
                    WHERE blocker.id = d.depends_on_issue_id
                      AND blocker.status NOT IN ('closed', 'pinned')
                  )
              ),
              blocked_transitively AS (
                SELECT issue_id, 0 as depth
                FROM blocked_directly
                UNION ALL
                SELECT d.issue_id, bt.depth + 1
                FROM blocked_transitively bt
                JOIN dependencies d ON d.depends_on_issue_id = bt.issue_id
                WHERE d.type = 'parent-child'
                  AND bt.depth < 50
              )
            SELECT i.*
            FROM issues i
            LEFT JOIN blocked_transitively bt ON bt.issue_id = i.id
            WHERE (
                i.status = 'open'
                OR i.status IN (SELECT name FROM custom_statuses WHERE category = 'active')
              )
              AND (i.ephemeral = 0 OR i.ephemeral IS NULL)
              AND bt.issue_id IS NULL
              AND (i.defer_until IS NULL OR i.defer_until <= UTC_TIMESTAMP())
              AND NOT EXISTS (
                SELECT 1 FROM dependencies d_parent
                JOIN issues parent ON parent.id = d_parent.depends_on_issue_id
                WHERE d_parent.issue_id = i.id
                  AND d_parent.type = 'parent-child'
                  AND parent.defer_until IS NOT NULL
                  AND parent.defer_until > UTC_TIMESTAMP()
              )
            """,
    ]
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

    /// Git doesn't work, or the remote could not be reached, refused, or the connection broke off: the local copy is not to
    /// blame.
    var hasOutsideCause: Bool {
        guard case .gitFailed = RemoteError.classify(stderr: output, command: command) else { return true }
        // git ends every message about a connection that was never made with the first; the next ones are about one that was.
        return ["Could not read from remote repository", "the remote end hung up", "early EOF", "unexpected disconnect",
                "expected flush after ref listing", "[remote rejected]", "remote error:", "Xcode license"]
            .contains { output.contains($0) }
    }

    /// The remote was reached, and somebody removed the beads data there.
    var hasNoData: Bool { output.contains("contains no Dolt data") }

    var error: WorkingCopyError {
        if hasNoData { return .failed(RemoteError.noBeadsData.description) }
        let cause = RemoteError.classify(stderr: output, command: command)
        if case let .gitFailed(command, detail) = cause { return .failed("dolt \(command) failed.\n\(detail)") }
        return .failed(cause.description)
    }

    /// The meaning of the failure if the command was a push. Substrings, most specific first: `hasOutsideCause` holds
    /// for a refused write as well.
    var pushError: WorkingCopyError {
        // The second: others were faster at each of dolt's own attempts.
        if output.contains("(non-fast-forward)") || output.contains("(stale info)") { return .rejected }
        // GitHub's words for a user without write access, a read-only deploy key and an archived repository.
        let refusals = [/Permission to \S+ denied to/, /marked as read only/, /archived so it is read-only/]
        if refusals.contains(where: { output.contains($0) }) { return .readOnly(.noWriteAccess) }
        return error
    }
}
