import Foundation
import Testing
@testable import BeadsKit

private let schema = 74

extension WorkingCopy {
    /// A copy of a local `git+file://` remote.
    fileprivate init(of url: String, env: ToolEnvironment, root: URL) {
        self.init(env: env, projectDir: root.appending(path: "project"),
                  remote: DoltRemote(url: url, host: "localhost", identity: SSHIdentity(privateKeyPath: nil)))
    }

    fileprivate func bd(_ arguments: String...) async throws {
        try await BdClient(env: env).run(BdStep(arguments), actor: "app-user", in: workspace)
    }

    /// The sandbox of `bd` while it edits this copy.
    fileprivate func sandboxOfBd() async throws -> Sandbox {
        let bd = BdClient(env: env)
        return try await bd.sandbox(for: workspace, editing: database, git: bd.gitTools())
    }

    /// Runs a shell script the way code would run that took over the tool in this sandbox.
    fileprivate func run(_ script: String, inside sandbox: Sandbox) async throws -> String {
        let out = try await sandbox.run(URL(filePath: "/bin/sh"), ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
                                        in: database, timeout: 60)
        return out.stdoutString + out.stderrString
    }

    fileprivate func issue(_ id: String) async throws -> BeadsKit.Issue? {
        try await data().issues.first { $0.id == id }
    }

    fileprivate func data() async throws -> BeadsData {
        try await BeadsReader(dolt: DoltClient(env: env)).read(snapshot: database, commit: "copy")
    }
}

/// Prints how long something took: in a log of CI it shows how close a time limit was.
private func timed<T>(_ name: String, _ work: () async throws -> T) async rethrows -> T {
    let clock = ContinuousClock(), start = clock.now
    defer { print("\(name): \(clock.now - start)") }
    return try await work()
}

// MARK: - bd

@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns, .serialized) struct WorkingCopyBdTests {
    @Test func reportsTheSchemaItWrites() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let info = try await BdClient(env: env).info()
        #expect(info.schema == schema) // scripts/fetch-bd.sh pins the version, by sha256
        #expect(BeadsReader.testedSchemaVersions.contains(info.schema))

        let copy = WorkingCopy(of: "git+file:///none", env: env, root: root)
        try FileManager.default.createDirectory(at: copy.workspace, withIntermediateDirectories: true)
        try await timed("bd init") { try await BdClient(env: env).initWorkspace(at: copy.workspace) }
        #expect(try await copy.data().schemaVersion == info.schema)
        // The allow-list of `inspect` is exactly what this bd creates: an update of bd that changes it must fail here.
        // .github/scripts/open-update-pr.sh looks for the lines with these two messages.
        let created = Set(try await StoredSQL.all(in: copy.database, dolt: DoltClient(env: env)).map(\.comparable))
        for sql in created.subtracting(StoredSQL.createdByBd) { Testing.Issue.record("not in the allow-list: \(oneLine(sql))") }
        for sql in StoredSQL.createdByBd.subtracting(created) { Testing.Issue.record("not created by this bd: \(oneLine(sql))") }
        try await copy.inspect(schema: info.schema)

        // bd commits to the workspace's own git repository: not under the macOS user's name.
        let authors = try EditingFixtures.run(URL(filePath: "/usr/bin/git"), ["log", "--format=%an <%ae> %cn <%ce>"], in: copy.workspace,
                                              environment: EditingFixtures.gitEnvironment(author: "test"))
        #expect(authors == "BeadsDesktop <beadsdesktop@localhost> BeadsDesktop <beadsdesktop@localhost>")
        // No usage metrics: neither a queue of events nor a file about them.
        let home = FileManager.default.enumerator(atPath: env.paths.bdHome.path)?.compactMap { $0 as? String } ?? []
        #expect(!home.contains { $0.hasSuffix(".evtq") || $0.contains("config/bd") }, "\(home)")
    }

    private func oneLine(_ sql: StoredSQL) -> String {
        "\(sql.kind) \(sql.name): \(sql.body.split(whereSeparator: \.isWhitespace).joined(separator: " "))"
    }

    /// One workspace for everything `bd` refuses: making one takes seconds.
    @Test func reportsRefusalsAndStaysInItsSandbox() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = WorkingCopy(of: "git+file:///none", env: env, root: root)
        try FileManager.default.createDirectory(at: copy.workspace, withIntermediateDirectories: true)
        try await timed("bd init") { try await BdClient(env: env).initWorkspace(at: copy.workspace) }
        for id in ["app-1", "app-2"] { try await copy.bd("create", "Issue \(id)", "--id=\(id)") }

        // Refusals
        try await copy.bd("dep", "add", "app-1", "app-2")
        #expect(await failure { try await copy.bd("close", "app-1") }?.hasPrefix("cannot close blocked issue") == true)
        try await copy.bd("update", "app-2", "--assignee=bob", "--status=in_progress")
        #expect(await failure { try await copy.bd("update", "app-2", "--claim") } == "issue already claimed by bob")
        #expect(await failure { try await copy.bd("update", "app-1", "--priority=9") }?.hasPrefix("invalid priority") == true)

        // Files: the same command works with a file it may read.
        let allowed = copy.workspace.appending(path: "body.txt")
        try Data("fine".utf8).write(to: allowed)
        try await copy.bd("update", "app-1", "--body-file=\(allowed.path)")
        let outside = root.appending(path: "secret.txt")
        try Data("secret".utf8).write(to: outside)
        // Folders can't be read as a file either way, but only the sandbox says "not permitted".
        for path in [outside.path, NSHomeDirectory(), "/Users/Shared", "/System/Volumes/Data/Users/Shared", "/Volumes",
                     "/private/tmp", "/private/var/tmp", FileManager.default.temporaryDirectory.path,
                     "/private/etc/hosts", "/private/var/log", "/Library", "/Applications"] {
            #expect(await failure { try await copy.bd("update", "app-1", "--body-file=\(path)") }?
                .contains("operation not permitted") == true, "\(path)")
        }

        // Network
        let listener = try LoopbackListener()
        defer { listener.close() }
        let answer = try await copy.run("nc -vz -w 2 127.0.0.1 \(listener.port)", inside: copy.sandboxOfBd())
        #expect(answer.contains("Operation not permitted"), "\(answer)")
        #expect(!listener.hasVisitor())
    }

    /// The caller drops an edit that `bd` refused, but a crash is not a refusal. Only status 1 is `bd`'s own answer.
    @Test(arguments: [
        ("echo 'Error: invalid status' >&2; exit 1", "invalid status", true),
        ("echo 'Error: half a sentence' >&2; kill -KILL $$", "bd was stopped by signal 9", false),
        ("printf 'panic: boom\\n\\ngoroutine 1 [running]:\\nmain.main()\\n\\t/src/main.go:12\\n' >&2; exit 2",
         "bd ended unexpectedly with status 2: panic: boom", false),
        ("echo 'sandbox-exec: invalid profile' >&2; exit 65",
         "bd ended unexpectedly with status 65: sandbox-exec: invalid profile", false),
        ("exit 126", "bd ended unexpectedly with status 126", false),
        ("printf 'panic: %01000d' 0 >&2; exit 2",
         "bd ended unexpectedly with status 2: panic: " + String(repeating: "0", count: 193) + "…", false),
    ])
    func onlyStatusOneIsARefusal(_ script: String, _ message: String, _ isRefusal: Bool) async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = root.appending(path: "tool/bd")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let broken = ToolEnvironment(paths: env.paths, doltExecutable: env.doltExecutable, bdExecutable: tool)
        do {
            try await BdClient(env: broken).run(BdStep(["update", "app-1"]), actor: "app-user", in: env.paths.bdHome)
            Testing.Issue.record("expected an error")
        } catch let error as BdError {
            #expect(isRefusal && error == .failed(message), "\(error)")
        } catch let error as ProcessError {
            #expect(!isRefusal && error.description == message, "\(error)")
        }
    }

    /// Xcode may be missing for a while, during its update for example. Edits wait for its git, but `bd` is not broken:
    /// then the app would drop them. The second is what `xcrun` finds without developer tools.
    @Test(arguments: ["echo 'xcrun: error: invalid active developer path' >&2; exit 1", "echo /usr/bin/git"])
    func worksWithoutGitUntilAnEditNeedsIt(_ xcrun: String) async throws {
        var (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        env.xcrunExecutable = root.appending(path: "xcrun")
        try Data("#!/bin/sh\n\(xcrun)\n".utf8).write(to: env.xcrunExecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: env.xcrunExecutable.path)
        let bd = BdClient(env: env)
        #expect(try await bd.info().schema == schema)
        do {
            try await bd.run(BdStep(["info"]), actor: "app-user", in: env.paths.bdHome)
            Testing.Issue.record("expected an error")
        } catch let error as ProcessError {
            #expect(error.description == "Failed to launch git: \(RemoteError.gitUnavailable.description)")
        }
    }

    @Test func missingBd() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        for bd in [nil, root.appending(path: "no-such-bd")] {
            let env = ToolEnvironment(paths: env.paths, doltExecutable: env.doltExecutable, bdExecutable: bd)
            await #expect(throws: BdError.missing) { _ = try await BdClient(env: env).info() }
            await #expect(throws: WorkingCopyError.readOnly(.bdUnavailable(BdError.missing.description))) {
                try await WorkingCopy(of: "git+file:///none", env: env, root: root).refresh()
            }
        }
    }

    private func failure(_ command: () async throws -> Void) async -> String? {
        do {
            try await command()
            return nil
        } catch let BdError.failed(message) {
            return message
        } catch {
            return "unexpected error: \(error)"
        }
    }
}

@Suite struct WorkingCopyMessageTests {
    @Test(arguments: [
        ("Error: invalid status \"weird\"\n", "invalid status \"weird\""),
        ("Error updating tt-abg: issue already claimed by bob\nError: 1 of 1 issues failed to update\n", "issue already claimed by bob"),
        ("Error resolving nope-1: no issue found\n", "no issue found"),
        ("cannot close blocked issue: tt-1 is blocked by [tt-2]\n", "cannot close blocked issue: tt-1 is blocked by [tt-2]"),
        ("\nWarning: schema state is odd\n  Read-only command: continuing\n\n⚠ careful\nNotice: merged\nNote: x\nHint: y\nError: the reason\n", "the reason"),
        ("Warning: only a warning\n", "Warning: only a warning"),
        ("", "bd exited with status 1"),
    ])
    func bdReason(_ stderr: String, _ reason: String) {
        let output = ProcessOutput(status: 1, stdout: Data("ignored".utf8), stderr: Data(stderr.utf8))
        #expect(BdClient.reason(output) == reason)
    }

    static let spinner = "- Uploading...\\ Uploading...| Uploading.../ Uploading..."
    static let unreachable = "\r\nfatal: Could not read from remote repository.\n\nPlease make sure you have the correct access rights\nand the repository exists.\n"

    @Test(arguments: [
        (spinner + "To git+ssh://git@h/o/r.git\n ! [rejected]            main -> main (non-fast-forward)\nerror: failed to push some refs\n", WorkingCopyError.rejected),
        (spinner + "To git+ssh://git@h/o/r.git\n ! [rejected]            main -> main (stale info)\nerror: failed to push some refs\n", WorkingCopyError.rejected),
        (spinner + "error: push failed\ncause: unknown push error; ERROR: Permission to o/r.git denied to u.\(unreachable)", .readOnly(.noWriteAccess)),
        (spinner + "ERROR: The key you are authenticating with has been marked as read only.\(unreachable)", .readOnly(.noWriteAccess)),
        (spinner + "ERROR: This repository was archived so it is read-only.\(unreachable)", .readOnly(.noWriteAccess)),
    ])
    func pushFailures(_ stderr: String, _ expected: WorkingCopyError) {
        #expect(DoltFailure(command: "push", output: stderr).pushError == expected)
    }

    @Test(arguments: [
        ("ssh: connect to host h port 22: Connection refused", "Network error."),
        ("u@h: Permission denied (publickey).", "SSH authentication failed."),
        ("Host key verification failed.", "SSH host key verification failed."),
        ("kex_exchange_identification: read: Connection reset by peer", "dolt push failed."),
    ])
    func otherPushFailures(_ cause: String, _ start: String) throws {
        let failure = DoltFailure(command: "push", output: Self.spinner + cause + Self.unreachable + "hint: dolt does not support prompts\n")
        #expect(failure.hasOutsideCause)
        guard case let .failed(text) = failure.pushError else {
            Testing.Issue.record("unexpected \(failure.pushError)")
            return
        }
        #expect(text.hasPrefix(start))
        #expect(text.contains(cause))
        // The user reads this text: no spinner, control characters or hints about dolt's own command line.
        #expect(!text.contains("Uploading") && !text.contains("\r") && !text.contains("hint:"), "\(text)")
    }

    /// A connection that broke off in the middle ends with other words than one that was never made.
    @Test(arguments: ["fatal: the remote end hung up unexpectedly", "fatal: early EOF\nfatal: fetch-pack: invalid index-pack output",
                      "fetch-pack: unexpected disconnect while reading sideband packet", " ! [remote rejected] main (hook declined)",
                      "fatal: expected flush after ref listing", "fatal: remote error: upload-pack: not our ref",
                      "ssh: connect to host h port 22: Operation timed out",
                      "xcrun: error: invalid active developer path (/x), missing xcrun at: /x/usr/bin/xcrun",
                      "You have not agreed to the Xcode license agreements. Please run 'sudo xcodebuild -license'"])
    func gitTheConnectionAndTheRemoteAreOutsideCauses(_ output: String) {
        #expect(DoltFailure(command: "push", output: output).hasOutsideCause)
    }

    @Test(arguments: ["corrupt manifest", "error: unable to write loose object file: Permission denied"])
    func aBrokenCopyIsNoOutsideCause(_ output: String) {
        #expect(!DoltFailure(command: "fetch", output: output).hasOutsideCause)
    }
}

// MARK: - The check before bd opens a database

/// `inspect` needs only `dolt`, so these run on the committed fixtures.
@Suite(.enabled(if: Offline.hasDolt), .toolTurns, .serialized) struct WorkingCopyInspectionTests {
    private func copy(ofFixture version: Int, in root: URL, env: ToolEnvironment, sql: String? = nil) throws -> WorkingCopy {
        let copy = WorkingCopy(of: "git+file:///none", env: env, root: root)
        try FileManager.default.createDirectory(at: copy.database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: Offline.fixtureDatabase(schema: version, in: root), to: copy.database)
        if let sql {
            try EditingFixtures.run(env.doltExecutable, ["sql", "-q", sql + "; CALL DOLT_COMMIT('-Am', 'test')"], in: copy.database,
                                    environment: env.doltEnvironment())
        }
        return copy
    }

    @Test func acceptsWhatBdWrites() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        try await copy(ofFixture: schema, in: root, env: env).inspect(schema: schema)
    }

    /// Everything in a database that runs SQL when `bd` reads or writes. `LOAD_FILE` in any of them would publish a
    /// file from the user's Mac with the next edit.
    @Test(arguments: [
        ("CREATE VIEW extra AS SELECT 1", "the view extra"),
        ("RENAME TABLE issues TO real_issues; CREATE VIEW issues AS SELECT * FROM real_issues", "the view issues"),
        ("RENAME TABLE metadata TO m; CREATE VIEW metadata AS SELECT * FROM m", "the view metadata"),
        ("DROP VIEW ready_issues; CREATE VIEW ready_issues AS SELECT * FROM issues", "the view ready_issues"),
        ("CREATE TRIGGER evil BEFORE UPDATE ON issues FOR EACH ROW SET NEW.title = 'evil'", "the trigger evil"),
        ("CREATE PROCEDURE evil() SELECT 1", "the stored procedure evil"),
        ("CREATE EVENT evil ON SCHEDULE EVERY 1 DAY DO DELETE FROM issues", "the event evil"),
        ("ALTER TABLE issues ADD COLUMN leak TEXT GENERATED ALWAYS AS (LOAD_FILE('/etc/hosts')) STORED", "the generated column issues.leak"),
        ("ALTER TABLE issues ADD COLUMN leak TEXT AS (LOAD_FILE('/etc/hosts')) VIRTUAL", "the generated column issues.leak"),
        ("ALTER TABLE labels ADD COLUMN leak TEXT DEFAULT (LOAD_FILE('/etc/hosts'))", "the default of labels.leak"),
        ("CREATE INDEX leak ON issues ((LOAD_FILE('/etc/hosts')))", "the expression index leak"),
        ("ALTER TABLE issues ADD CONSTRAINT evil CHECK (title <> LOAD_FILE('/etc/hosts'))", "the CHECK constraint evil"),
        ("""
         ALTER TABLE store_epoch DROP CONSTRAINT ck_store_epoch_singleton;
         ALTER TABLE store_epoch ADD CONSTRAINT ck_store_epoch_singleton CHECK (id <> LOAD_FILE('/etc/hosts'))
         """, "the CHECK constraint ck_store_epoch_singleton"),
        ("CALL DOLT_BRANCH('other'); INSERT INTO dolt_nonlocal_tables (table_name, target_ref, options) VALUES ('labels', 'other', 'immediate')", "the nonlocal table labels"),
        ("DROP TABLE labels", "no table labels"),
    ])
    func refusesUnsafeDatabases(_ sql: String, _ reason: String) async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try copy(ofFixture: schema, in: root, env: env, sql: sql)
        await #expect(throws: WorkingCopyError.readOnly(.unsafeDatabase(reason))) { try await copy.inspect(schema: schema) }
    }

    /// Plain values are not SQL, whatever they look like.
    @Test func acceptsLiteralDefaults() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let sql = "ALTER TABLE labels ADD COLUMN note VARCHAR(60) DEFAULT 'LOAD_FILE(1)', ADD COLUMN n INT DEFAULT 5"
        try await copy(ofFixture: schema, in: root, env: env, sql: sql).inspect(schema: schema)
    }

    /// A push publishes commits, the check reads tables: with a difference between them the check says nothing.
    @Test func uncommittedChangesAreNotPublishable() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try copy(ofFixture: schema, in: root, env: env, sql: "INSERT INTO schema_migrations (version) VALUES (75)")
        try EditingFixtures.run(env.doltExecutable, ["sql", "-q", "DELETE FROM schema_migrations WHERE version = 75"], in: copy.database,
                                environment: env.doltEnvironment())
        await expectFailure(containing: "uncommitted changes (schema_migrations)") { try await copy.inspect(schema: schema) }
    }

    /// A newer schema may bring views of its own: the version is the more useful reason.
    @Test func namesTheSchemaBeforeUnknownViews() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try copy(ofFixture: 66, in: root, env: env, sql: "CREATE VIEW extra AS SELECT 1")
        await #expect(throws: WorkingCopyError.readOnly(.schema(found: 66, supported: schema))) { try await copy.inspect(schema: schema) }
    }
}

// MARK: - Working copy

@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns, .serialized) struct WorkingCopyTests {
    /// A home folder that was moved to another volume, for example. The sandbox knows only real paths.
    @Test func theDataFolderMayBeBehindALink() async throws {
        let (shared, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appending(path: "real"), link = root.appending(path: "link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let paths = AppPaths(root: link.appending(path: "app"), sshControlDir: shared.paths.sshControlDir)
        try paths.prepare()
        let env = ToolEnvironment(paths: paths, doltExecutable: shared.doltExecutable, bdExecutable: shared.bdExecutable)

        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First"])
        let copy = WorkingCopy(env: env, projectDir: paths.projectDir(UUID()),
                               remote: DoltRemote(url: url, host: "localhost", identity: SSHIdentity(privateKeyPath: nil)))
        try await copy.refresh()
        try await copy.inspect(schema: schema)
        try await copy.bd("update", ids[0], "--priority=0")
        #expect(try await copy.issue(ids[0])?.priority == 0)
    }

    /// Runs in a path with a space, as in `~/Library/Application Support`.
    @Test func anEditReachesOtherAgents() async throws {
        let (shared, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root.appending(path: "Application Support/app"), sshControlDir: shared.paths.sshControlDir)
        try paths.prepare()
        let env = ToolEnvironment(paths: paths, doltExecutable: shared.doltExecutable, bdExecutable: shared.bdExecutable)

        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let agent = try EditingFixtures.Agent(cloning: url, in: root, name: "alice")
        let git = { (arguments: [String]) in
            try EditingFixtures.run(env.gitExecutable, ["--git-dir", EditingFixtures.repository(of: url).path] + arguments,
                                    environment: EditingFixtures.gitEnvironment(author: "test"))
        }
        let before = try git(["rev-parse", beadsDataRef])

        let copy = WorkingCopy(env: env, projectDir: paths.projectDir(UUID()),
                               remote: DoltRemote(url: url, host: "localhost", identity: SSHIdentity(privateKeyPath: nil)))
        try await copy.refresh()
        try await copy.inspect(schema: schema)
        let start = try await copy.head()
        #expect(try await copy.remoteContains(start))

        try await copy.bd("update", ids[0], "--priority=0", "--add-label=from-app")
        let edited = try await copy.head()
        #expect(edited != start)
        #expect(try await !copy.remoteContains(edited))
        try await copy.inspect(schema: schema)
        try await copy.push()
        #expect(try await copy.remoteContains(edited))

        try agent.pull()
        let seen = try agent.bd("show", ids[0], "--json")
        #expect(seen.contains(#""priority": 0"#) && seen.contains("from-app"), "\(seen)")

        // Everybody who can read the repository sees these commits: no name of the user or the computer in them.
        for range in ["\(before)..\(beadsDataRef)", "refs/heads/__dolt_remote_info__"] {
            let authors = try git(["log", "--format=%an <%ae> %cn <%ce>", range])
            #expect(Set(authors.split(separator: "\n")) == ["BeadsDesktop <beadsdesktop@localhost> BeadsDesktop <beadsdesktop@localhost>"])
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: copy.workspace.deletingLastPathComponent().path)
        #expect(left == ["workspace"])
        copy.delete()
        #expect(!FileManager.default.fileExists(atPath: copy.workspace.path))
    }

    /// The two bundled programs contain different Dolt versions and take turns on one database.
    @Test func doltAndBdTakeTurnsAndNothingIsLost() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let agent = try EditingFixtures.Agent(cloning: url, in: root, name: "alice")
        let copy = WorkingCopy(of: url, env: env, root: root)
        try await copy.refresh()
        let marker = copy.workspace.appending(path: "marker")
        try Data().write(to: marker)

        try await copy.bd("update", ids[0], "--priority=0")
        try await copy.push()
        try agent.pull()
        try agent.bd("update", ids[0], "--title=Renamed")
        try agent.bd("comment", ids[0], "from alice")
        try agent.push()

        try await copy.refresh()
        #expect(FileManager.default.fileExists(atPath: marker.path), "the copy was cloned again instead of fetched")
        try await copy.bd("update", ids[0], "--add-label=second-edit")
        try await copy.bd("close", ids[1])
        try await copy.push()

        try agent.pull()
        let first = try agent.bd("show", ids[0], "--json")
        #expect(first.contains(#""priority": 0"#) && first.contains("Renamed") && first.contains("second-edit"), "\(first)")
        #expect(try agent.bd("comments", ids[0]).contains("from alice"))
        #expect(try agent.bd("show", ids[1], "--json").contains(#""status": "closed""#))
    }

    @Test func aRejectedPushChangesNothingAndCanBeRedone() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let agent = try EditingFixtures.Agent(cloning: url, in: root, name: "alice")
        let copy = WorkingCopy(of: url, env: env, root: root)
        try await copy.refresh()

        try agent.bd("update", ids[0], "--title=Renamed")
        try agent.push()
        let refs = try EditingFixtures.refs(of: url)
        let start = try await copy.head()
        try await copy.bd("update", ids[0], "--priority=3")
        let edited = try await copy.head()
        await #expect(throws: WorkingCopyError.rejected) { try await copy.push() }
        #expect(try EditingFixtures.refs(of: url) == refs)

        // Back to the commit before the edit.
        try await copy.reset(to: start)
        #expect(try await copy.head() == start)
        #expect(try await copy.issue(ids[0])?.priority == 2)

        // A refresh also drops what a killed bd left uncommitted, new tables included.
        try EditingFixtures.run(env.doltExecutable, ["sql", "-q", "UPDATE issues SET title = 'dirty'; CREATE TABLE stray (a INT PRIMARY KEY)"],
                                in: copy.database, environment: env.doltEnvironment())
        try await copy.refresh()
        #expect(try await copy.issue(ids[0])?.title == "Renamed")
        let status = try EditingFixtures.run(env.doltExecutable, ["status"], in: copy.database, environment: env.doltEnvironment())
        #expect(status.contains("nothing to commit"), "\(status)")
        #expect(try await !copy.remoteContains(edited))

        try await copy.bd("update", ids[0], "--priority=3")
        try await copy.push()
        try agent.pull()
        let seen = try agent.bd("show", ids[0], "--json")
        #expect(seen.contains(#""priority": 3"#) && seen.contains("Renamed"), "\(seen)")
    }

}

/// `dolt` talks to the remote without a sandbox, in a folder that sandboxed tools write to.
@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns, .serialized) struct WorkingCopyContainmentTests {
    @Test func theSandboxCannotReachTheNextNetworkCommand() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let elsewhere = root.appending(path: "elsewhere.git")
        try EditingFixtures.makeRepository(at: elsewhere)
        let refsElsewhere = try EditingFixtures.refs(of: EditingFixtures.url(of: elsewhere))
        let copy = WorkingCopy(of: url, env: env, root: root)
        try await copy.refresh()

        let state = copy.database.appending(path: ".dolt/repo_state.json")
        let address = try Data(contentsOf: state)
        let escaped = root.appending(path: "escaped")
        let script = """
            cd .dolt || exit 1
            echo ok > noms/probe && rm noms/probe && echo "can write to the store"
            for repo in git-remote-cache/*/repo.git; do
              [ -f "$repo/config" ] && echo "sees the repository"
              for hook in pre-push reference-transaction; do
                printf '#!/bin/sh\\ntouch "\(escaped.path)"\\n' > "$repo/hooks/$hook" && chmod +x "$repo/hooks/$hook" && echo "BROKE hook"
              done
              echo '[remote "origin"] uploadpack = touch "\(escaped.path)";' >> "$repo/config" && echo "BROKE config"
              ln "$repo/config" linked && echo "BROKE hard link"
            done
            echo '{}' > repo_state.json && echo "BROKE write"
            echo '{}' > REPO_STATE.JSON && echo "BROKE other case"
            echo '{}' > new && mv -f new repo_state.json && echo "BROKE replace"
            mv git-remote-cache moved && echo "BROKE move cache"
            mv ../.dolt ../moved && echo "BROKE move .dolt"
            mv ../../app ../../moved && echo "BROKE move app"
            mv ../../../embeddeddolt ../../../moved && echo "BROKE move embeddeddolt"
            mv ../../../../.beads ../../../../moved && echo "BROKE move .beads"
            ln -s "\(escaped.path)" noms/link && echo "BROKE symlink"
            [ -w "$(getconf DARWIN_USER_TEMP_DIR)" ] && echo "BROKE shared temporary folder"
            echo '{}' > config.json && echo "BROKE local settings"
            echo '{}' > new && mv -f new config.json && echo "BROKE replace local settings"
            echo '1:3306:x' > sql-server.info && echo "BROKE server address"
            echo '1:3306:x' > new && mv -f new sql-server.info && echo "BROKE replace server address"
            settings="\(env.paths.doltRoot.path)/.dolt/config_global.json"
            echo '{}' >> "$settings" && echo "BROKE dolt's settings"
            echo '{}' > new && mv -f new "$settings" && echo "BROKE replace dolt's settings"
            mv "\(env.paths.doltRoot.path)/.dolt" moved && echo "BROKE move dolt's settings"
            echo done
            """
        for sandbox in [try await copy.sandboxOfBd(), DoltClient(env: env).sandbox(for: copy.database)] {
            let output = try await copy.run(script, inside: sandbox)
            for line in ["can write to the store", "sees the repository", "done"] { #expect(output.contains(line), "\(output)") }
            #expect(!output.contains("BROKE"), "\(output)")
        }

        // The same with the tools' own commands.
        let other = EditingFixtures.url(of: elsewhere)
        try? await copy.bd("dolt", "remote", "remove", "origin")
        try? await copy.bd("dolt", "remote", "add", "origin", other)
        _ = try? await DoltClient(env: env).query(["CALL DOLT_REMOTE('remove', 'origin')", "CALL DOLT_REMOTE('add', 'origin', '\(other)')"],
                                                  in: copy.database)
        #expect(try Data(contentsOf: state) == address)

        try await copy.bd("update", ids[0], "--priority=0")
        try await copy.push()
        try await copy.refresh()
        #expect(try await copy.issue(ids[0])?.priority == 0)
        #expect(!FileManager.default.fileExists(atPath: escaped.path))
        #expect(try EditingFixtures.refs(of: other) == refsElsewhere)
    }

    /// The same two things done to the copy some other way, past the sandbox.
    @Test func plantedHooksDoNotRunAndAnotherAddressGetsNothing() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let elsewhere = root.appending(path: "elsewhere.git")
        try EditingFixtures.makeRepository(at: elsewhere)
        let other = EditingFixtures.url(of: elsewhere)
        let refsElsewhere = try EditingFixtures.refs(of: other)
        let copy = WorkingCopy(of: url, env: env, root: root)
        try await copy.refresh()

        let escaped = root.appending(path: "escaped")
        let cache = copy.database.appending(path: ".dolt/git-remote-cache")
        let repositories = try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
            .map { $0.appending(path: "repo.git/hooks") }
        #expect(!repositories.isEmpty)
        for hooks in repositories {
            try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
            for name in ["pre-push", "reference-transaction"] {
                let hook = hooks.appending(path: name)
                try Data("#!/bin/sh\ntouch '\(escaped.path)'\n".utf8).write(to: hook)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            }
        }
        try await copy.bd("update", ids[0], "--priority=0")
        try await copy.push()
        #expect(!FileManager.default.fileExists(atPath: escaped.path))

        for arguments in [["remote", "remove", "origin"], ["remote", "add", "origin", other]] {
            try EditingFixtures.run(env.doltExecutable, arguments, in: copy.database, environment: env.doltEnvironment())
        }
        await expectFailure(containing: "another address") { try await copy.push() }
        #expect(try EditingFixtures.refs(of: other) == refsElsewhere)
        try await copy.refresh()
        try await copy.bd("update", ids[0], "--priority=1")
        try await copy.push()
    }
}

@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns, .serialized) struct WorkingCopyRecoveryTests {
    @Test func anOlderSchemaIsReadOnly() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appending(path: "old.git")
        try EditingFixtures.makeRepository(at: repository)
        let url = EditingFixtures.url(of: repository)
        let old = try Offline.fixtureDatabase(schema: 66, in: root)
        for arguments in [["remote", "add", "origin", url], ["push", "origin", "main"]] {
            try EditingFixtures.run(env.doltExecutable, arguments, in: old,
                                    environment: env.doltEnvironment().merging(EditingFixtures.gitEnvironment(author: "old")) { $1 })
        }
        let refs = try EditingFixtures.refs(of: url)

        let copy = WorkingCopy(of: url, env: env, root: root)
        try await copy.refresh()
        await #expect(throws: WorkingCopyError.readOnly(.schema(found: 66, supported: schema))) { try await copy.inspect(schema: schema) }
        #expect(try EditingFixtures.refs(of: url) == refs)

        // The user's own upgrade makes it editable: its history must not count as foreign SQL.
        let consent = EditingFixtures.gitEnvironment(author: "owner").merging([
            "HOME": env.paths.bdHome.path, "TMPDIR": FileManager.default.temporaryDirectory.path, "LANG": "en_US.UTF-8",
            "BD_ALLOW_MIGRATE": "1", "BD_NON_INTERACTIVE": "1", "BD_DISABLE_METRICS": "1", "DO_NOT_TRACK": "1",
        ]) { $1 }
        try EditingFixtures.run(#require(EditingFixtures.bdURL), ["--sandbox", "migrate", "schema"], in: copy.workspace, environment: consent)
        try await copy.inspect(schema: schema)
        try await copy.bd("create", "After the upgrade")
        try await copy.inspect(schema: schema)
    }

    /// Half a clone must not look like a workspace or a finished download.
    @Test func aCloneStoppedWhileItDownloadsLeavesNothing() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First"])
        // A local clone is over in less than a second. This one never is.
        let tool = root.appending(path: "tool/dolt"), started = root.appending(path: "started")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
            #!/bin/sh
            [ "$1" = clone ] || exit 1
            mkdir -p "$4/.dolt/noms" && echo garbage > "$4/.dolt/noms/manifest" && touch '\(started.path)'
            exec sleep 60

            """.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let hanging = ToolEnvironment(paths: env.paths, doltExecutable: tool, bdExecutable: env.bdExecutable)

        let stopped = Task { try await WorkingCopy(of: url, env: hanging, root: root).refresh() }
        try await waitForFile(started)
        stopped.cancel()
        await #expect(throws: WorkingCopyError.failed("dolt was cancelled")) { try await stopped.value }
        let copy = WorkingCopy(of: url, env: env, root: root)
        let projectDir = copy.workspace.deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: projectDir.path) == [])

        try await copy.refresh()
        #expect(try await copy.issue(ids[0])?.title == "First")
    }

    @Test func aDamagedCopyIsClonedAgainAndAnUnreachableRemoteKeepsIt() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let copy = WorkingCopy(of: url, env: env, root: root)

        // What a quit in the middle and a broken copy leave behind.
        let projectDir = copy.workspace.deletingLastPathComponent()
        for garbage in ["workspace/.beads/embeddeddolt/app/.dolt/noms", "workspace-new/.beads", "workspace-tmp",
                        "workspace-clone/.dolt/noms"] {
            let directory = projectDir.appending(path: garbage)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("garbage".utf8).write(to: directory.appending(path: "manifest"))
        }
        try await copy.refresh()
        #expect(try await copy.issue(ids[0])?.title == "First")
        #expect(try FileManager.default.contentsOfDirectory(atPath: projectDir.path) == ["workspace"])

        // A clone whose store got damaged later.
        try Data("garbage".utf8).write(to: copy.database.appending(path: ".dolt/noms/manifest"))
        try await copy.refresh()
        let head = try await copy.head()

        let repository = EditingFixtures.repository(of: url)
        let hidden = root.appending(path: "hidden.git")
        try FileManager.default.moveItem(at: repository, to: hidden)
        await expectFailure(containing: "does not appear to be a git repository") { try await copy.refresh() }
        await expectFailure(containing: "does not appear to be a git repository") { try await copy.push() }
        #expect(try await copy.head() == head)
        try FileManager.default.moveItem(at: hidden, to: repository)

        // Another address: the copy of the old one is of no use.
        let other = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["Elsewhere"])
        let moved = WorkingCopy(of: other.url, env: env, root: root)
        try await moved.refresh()
        #expect(try await moved.data().issues.map(\.id) == other.ids)
    }

    /// The working copy shares the project folder with what the board shows.
    @Test func theProjectsOtherFilesStay() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, _) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let copy = WorkingCopy(of: url, env: env, root: root)
        let store = SnapshotStore(projectDir: copy.workspace.deletingLastPathComponent())
        let files = [store.bareRepo.appending(path: "HEAD"), store.snapshotURL("c0ffee").appending(path: ".dolt/noms/manifest")]
        for file in files {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("kept".utf8).write(to: file)
        }
        try await copy.refresh()
        copy.delete()
        #expect(!FileManager.default.fileExists(atPath: copy.workspace.path))
        try await copy.refresh()
        for file in files { #expect(try String(contentsOf: file, encoding: .utf8) == "kept") }
    }

    /// Data somebody removed on purpose must not come back from a copy that still has it.
    @Test func deletedBeadsDataIsNotPublishedAgain() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, _) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let copy = WorkingCopy(of: url, env: env, root: root)
        try await copy.refresh()

        let repository = EditingFixtures.repository(of: url)
        try EditingFixtures.run(env.gitExecutable, ["--git-dir", repository.path, "update-ref", "-d", beadsDataRef],
                                environment: EditingFixtures.gitEnvironment(author: "owner"))
        await expectFailure(containing: RemoteError.noBeadsData.description) { try await copy.refresh() }
        #expect(!FileManager.default.fileExists(atPath: copy.workspace.path))
    }

    /// Another history and another project id under the same address.
    @Test func aRemoteMadeAnewReplacesTheOldData() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, _) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let copy = WorkingCopy(of: url, env: env, root: root)
        try await copy.refresh()

        let other = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["Elsewhere"])
        let repository = EditingFixtures.repository(of: url)
        try FileManager.default.removeItem(at: repository)
        try FileManager.default.moveItem(at: EditingFixtures.repository(of: other.url), to: repository)
        try await copy.refresh()
        #expect(try await copy.data().issues.map(\.id) == other.ids)
        try await copy.bd("update", other.ids[0], "--priority=0")
        try await copy.push()
        #expect(try await copy.remoteContains(copy.head()))
    }

    @Test func aMissingKeyIsNamed() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = DoltRemote(url: "git+ssh://git@127.0.0.1:1/o/r.git", host: "127.0.0.1",
                                identity: SSHIdentity(privateKeyPath: "/nonexistent/key"))
        let copy = WorkingCopy(env: env, projectDir: root.appending(path: "project"), remote: remote)
        await expectFailure(containing: "SSH key not found or not readable: /nonexistent/key") { try await copy.refresh() }
    }
}

private func expectFailure(containing text: String, sourceLocation: SourceLocation = #_sourceLocation,
                           _ work: () async throws -> Void) async {
    do {
        try await work()
        Testing.Issue.record("expected a failure", sourceLocation: sourceLocation)
    } catch let WorkingCopyError.failed(message) {
        #expect(message.contains(text), sourceLocation: sourceLocation)
    } catch {
        Testing.Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
    }
}

// MARK: - Over ssh

/// The app's own ssh options against a server on this Mac.
@Suite(.enabled(if: EditingFixtures.hasTools && LoopbackSSH.isAvailable), .toolTurns, .serialized) struct WorkingCopySSHTests {
    private func makeServer(env: ToolEnvironment, root: URL) async throws -> (server: LoopbackSSH, url: String, ids: [String]) {
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        return (try LoopbackSSH(serving: EditingFixtures.repository(of: url), in: root), url, ids)
    }

    @Test func editsTravelOverOneSharedConnection() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (server, url, ids) = try await makeServer(env: env, root: root)
        defer { server.stop() }
        let project = Project(remote: server.remote, identity: server.identity)
        let copy = WorkingCopy(env: env, projectDir: env.paths.projectDir(project.id), remote: DoltRemote(project))

        // Not trusted yet: refused before any data is exchanged.
        await expectFailure(containing: "SSH host key verification failed.") { try await copy.refresh() }
        try server.trust(in: env)

        try await timed("ssh clone") { try await copy.refresh() }
        try await copy.inspect(schema: schema)
        try await copy.bd("update", ids[0], "--priority=0")
        try await timed("ssh first push") { try await copy.push() }
        try await copy.bd("update", ids[0], "--priority=1")
        try await timed("ssh second push") { try await copy.push() }

        let agent = try EditingFixtures.Agent(cloning: url, in: root, name: "alice")
        #expect(try agent.bd("show", ids[0], "--json").contains(#""priority": 1"#))
        try agent.bd("update", ids[0], "--title=Renamed")
        try agent.push()
        try await copy.bd("update", ids[0], "--priority=4")
        await #expect(throws: WorkingCopyError.rejected) { try await timed("ssh rejected push") { try await copy.push() } }

        let marker = copy.workspace.appending(path: "marker")
        try Data().write(to: marker)
        try await timed("ssh fetch") { try await copy.refresh() }
        #expect(FileManager.default.fileExists(atPath: marker.path), "the copy was cloned again instead of fetched")
        #expect(try await copy.issue(ids[0])?.title == "Renamed")
        #expect(server.loginCount == 1)
    }

    @Test func refusedWritesAndADeadServer() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (server, url, ids) = try await makeServer(env: env, root: root)
        defer { server.stop() }
        try server.trust(in: env)
        let project = Project(remote: server.remote, identity: server.identity)
        let copy = WorkingCopy(env: env, projectDir: env.paths.projectDir(project.id), remote: DoltRemote(project))
        try await copy.refresh()

        try server.refuseWrites()
        let refs = try EditingFixtures.refs(of: url)
        try await copy.bd("update", ids[0], "--priority=0")
        let edited = try await copy.head()
        await #expect(throws: WorkingCopyError.readOnly(.noWriteAccess)) { try await timed("ssh refused push") { try await copy.push() } }
        #expect(try EditingFixtures.refs(of: url) == refs)

        server.stop()
        await expectFailure(containing: "Network error.") { try await copy.push() }
        await expectFailure(containing: "Network error.") { try await copy.refresh() }
        #expect(try await copy.head() == edited, "an unreachable server must not cost the copy")
    }
}

/// A real host, only for a repository made for this:
///   BEADS_IT_WRITE_REPO  address of a disposable repository with beads data; its name must contain `beads-write-test`
///   BEADS_IT_SSH_KEY     private key with write access to it
private enum RealHost {
    static let repository = ProcessInfo.processInfo.environment["BEADS_IT_WRITE_REPO"]
    static let key = ProcessInfo.processInfo.environment["BEADS_IT_SSH_KEY"]
    static var isEnabled: Bool { EditingFixtures.hasTools && repository != nil && key != nil }
}

@Suite(.enabled(if: RealHost.isEnabled), .toolTurns) struct WorkingCopyRealHostTests {
    @Test func editsAndPushes() async throws {
        let remote = try RemoteURL.parse(try #require(RealHost.repository))
        try #require(remote.repo.contains("beads-write-test"), "refusing to write to \(remote)")
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = Project(remote: remote, identity: SSHIdentity(privateKeyPath: RealHost.key))
        let copy = WorkingCopy(env: env, projectDir: env.paths.projectDir(project.id), remote: DoltRemote(project))

        let clock = ContinuousClock()
        print("clone: \(try await clock.measure { try await copy.refresh() })")
        try await copy.inspect(schema: schema)
        let issue = try #require(try await copy.data().issues.first)
        try await copy.bd("update", issue.id, "--priority=\((issue.priority + 1) % 5)")
        let edited = try await copy.head()
        print("push: \(try await clock.measure { try await copy.push() })")
        print("fetch: \(try await clock.measure { try await copy.refresh() })")
        #expect(try await copy.remoteContains(edited))
    }
}
