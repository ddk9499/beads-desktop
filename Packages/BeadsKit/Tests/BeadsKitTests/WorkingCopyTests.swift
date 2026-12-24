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

    fileprivate func issue(_ id: String) async throws -> BeadsKit.Issue? {
        try await data().issues.first { $0.id == id }
    }

    fileprivate func data() async throws -> BeadsData {
        try await BeadsReader(dolt: DoltClient(env: env)).read(snapshot: database, commit: "copy")
    }
}

// MARK: - bd

@Suite(.enabled(if: EditingFixtures.hasTools), .serialized) struct WorkingCopyBdTests {
    @Test func reportsTheSchemaItWrites() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let info = try await BdClient(env: env).info()
        #expect(info == BdInfo(version: "1.4.2", schema: schema))
        #expect(BeadsReader.testedSchemaVersions.contains(info.schema))

        let copy = WorkingCopy(of: "git+file:///none", env: env, root: root)
        try FileManager.default.createDirectory(at: copy.workspace, withIntermediateDirectories: true)
        try await BdClient(env: env).initWorkspace(at: copy.workspace)
        #expect(try await copy.data().schemaVersion == info.schema)

        // bd commits to the workspace's own git repository: not under the macOS user's name.
        let authors = try EditingFixtures.run(URL(filePath: "/usr/bin/git"), ["log", "--format=%an <%ae> %cn <%ce>"], in: copy.workspace,
                                              environment: EditingFixtures.gitEnvironment(author: "test"))
        #expect(authors == "BeadsDesktop <beadsdesktop@localhost> BeadsDesktop <beadsdesktop@localhost>")
        // No usage metrics: neither a queue of events nor a file about them.
        let home = FileManager.default.enumerator(atPath: env.paths.bdHome.path)?.compactMap { $0 as? String } ?? []
        #expect(!home.contains { $0.hasSuffix(".evtq") || $0.contains("config/bd") }, "\(home)")
    }

    /// One workspace for everything `bd` refuses: making one takes seconds.
    @Test func reportsRefusalsAndStaysInItsSandbox() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = WorkingCopy(of: "git+file:///none", env: env, root: root)
        try FileManager.default.createDirectory(at: copy.workspace, withIntermediateDirectories: true)
        try await BdClient(env: env).initWorkspace(at: copy.workspace)
        for id in ["app-1", "app-2"] { try await copy.bd("create", "Issue \(id)", "--id=\(id)") }

        // Refusals
        try await copy.bd("dep", "add", "app-1", "app-2")
        #expect(await failure { try await copy.bd("close", "app-1") }?.hasPrefix("cannot close blocked issue") == true)
        try await copy.bd("update", "app-2", "--assignee=bob", "--status=in_progress")
        #expect(await failure { try await copy.bd("update", "app-2", "--claim") } == "issue already claimed by bob")
        #expect(await failure { try await copy.bd("update", "app-1", "--priority=9") }?.hasPrefix("invalid priority") == true)

        // Files: the same command works with a file it may read.
        let secret = URL(filePath: NSHomeDirectory()).appending(path: ".beadskit-bd-probe-\(getpid())")
        try Data("secret".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }
        let allowed = copy.workspace.appending(path: "body.txt")
        try Data("fine".utf8).write(to: allowed)
        try await copy.bd("update", "app-1", "--body-file=\(allowed.path)")
        #expect(await failure { try await copy.bd("update", "app-1", "--body-file=\(secret.path)") }?
            .contains("operation not permitted") == true)

        // Network
        let listener = try LoopbackListener()
        defer { listener.close() }
        try await copy.bd("dolt", "remote", "add", "outside", "git+ssh://git@127.0.0.1:\(listener.port)/o/r.git")
        #expect(await failure { try await copy.bd("dolt", "pull", "--remote=outside") }?
            .contains("Operation not permitted") == true)
        #expect(!listener.hasVisitor())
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
        ("", "bd exited with status 3"),
    ])
    func bdReason(_ stderr: String, _ reason: String) {
        let output = ProcessOutput(status: 3, stdout: Data("ignored".utf8), stderr: Data(stderr.utf8))
        #expect(BdClient.reason(output) == reason)
    }

    static let spinner = "- Uploading...\\ Uploading...| Uploading.../ Uploading..."
    static let unreachable = "\r\nfatal: Could not read from remote repository.\n\nPlease make sure you have the correct access rights\nand the repository exists.\n"

    @Test(arguments: [
        (spinner + "To git+ssh://git@h/o/r.git\n ! [rejected]            main -> main (non-fast-forward)\nerror: failed to push some refs\n", WorkingCopyError.rejected),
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
        ("kex_exchange_identification: read: Connection reset by peer", "git push failed."),
    ])
    func otherPushFailures(_ cause: String, _ start: String) throws {
        let failure = DoltFailure(command: "push", output: Self.spinner + cause + Self.unreachable + "hint: dolt does not support prompts\n")
        #expect(failure.isRemoteTrouble)
        guard case let .failed(text) = failure.pushError else {
            Testing.Issue.record("unexpected \(failure.pushError)")
            return
        }
        #expect(text.hasPrefix(start))
        #expect(text.contains(cause))
        // The user reads this text: no spinner, control characters or hints about dolt's own command line.
        #expect(!text.contains("Uploading") && !text.contains("\r") && !text.contains("hint:"), "\(text)")
    }

    @Test func aBrokenCopyIsNotRemoteTrouble() {
        #expect(!DoltFailure(command: "fetch", output: "corrupt manifest").isRemoteTrouble)
    }
}

// MARK: - The check before bd opens a database

/// `inspect` needs only `dolt`, so these run on the committed fixtures.
@Suite(.enabled(if: Offline.hasDolt), .serialized) struct WorkingCopyInspectionTests {
    private func copy(ofFixture version: Int, in root: URL, env: ToolEnvironment, sql: String? = nil) throws -> WorkingCopy {
        let copy = WorkingCopy(of: "git+file:///none", env: env, root: root)
        try FileManager.default.createDirectory(at: copy.database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: Offline.fixtureDatabase(schema: version, in: root), to: copy.database)
        if let sql {
            try EditingFixtures.run(env.doltExecutable, ["sql", "-q", sql], in: copy.database, environment: env.doltEnvironment())
        }
        return copy
    }

    @Test func acceptsWhatBdWrites() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        try await copy(ofFixture: schema, in: root, env: env).inspect(schema: schema)
    }

    @Test(arguments: [
        ("CREATE VIEW extra AS SELECT 1", "the view extra"),
        ("RENAME TABLE issues TO real_issues; CREATE VIEW issues AS SELECT * FROM real_issues", "the view issues"),
        ("RENAME TABLE metadata TO m; CREATE VIEW metadata AS SELECT * FROM m", "the view metadata"),
        ("CREATE TRIGGER evil BEFORE UPDATE ON issues FOR EACH ROW SET NEW.title = 'evil'", "the trigger evil"),
        ("CREATE PROCEDURE evil() SELECT 1", "the stored procedure evil"),
        ("DROP TABLE labels", "no table labels"),
    ])
    func refusesUnsafeDatabases(_ sql: String, _ reason: String) async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try copy(ofFixture: schema, in: root, env: env, sql: sql)
        await #expect(throws: WorkingCopyError.readOnly(.unsafeDatabase(reason))) { try await copy.inspect(schema: schema) }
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

@Suite(.enabled(if: EditingFixtures.hasTools), .serialized) struct WorkingCopyTests {
    /// Runs below the real home folder, in a path with a space, as in `~/Library/Application Support`: only there do
    /// the sandbox's rules for the home folder apply to the app's own files.
    @Test func anEditReachesOtherAgents() async throws {
        let home = URL(filePath: NSHomeDirectory()).appending(path: ".beadskit-home-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: home) }
        let (shared, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: home.appending(path: "Application Support/app"), sshControlDir: shared.paths.sshControlDir)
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

@Suite(.enabled(if: EditingFixtures.hasTools), .serialized) struct WorkingCopyRecoveryTests {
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
    }

    @Test func aDamagedCopyIsClonedAgainAndAnUnreachableRemoteKeepsIt() async throws {
        let (env, root) = try EditingFixtures.makeEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        let copy = WorkingCopy(of: url, env: env, root: root)
        // A clone stopped half-way must not look like a workspace.
        let stopped = Task { try await copy.refresh() }
        try await Task.sleep(for: .seconds(1))
        stopped.cancel()
        await #expect(throws: WorkingCopyError.self) { try await stopped.value }
        #expect(!FileManager.default.fileExists(atPath: copy.workspace.path))

        // What a quit in the middle and a broken copy leave behind.
        let projectDir = copy.workspace.deletingLastPathComponent()
        for garbage in ["workspace/.beads/embeddeddolt/app/.dolt/noms", "workspace-new/.beads", "workspace-tmp"] {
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
@Suite(.enabled(if: EditingFixtures.hasTools && LoopbackSSH.isAvailable), .serialized) struct WorkingCopySSHTests {
    private func makeServer(env: ToolEnvironment, root: URL) async throws -> (server: LoopbackSSH, url: String, ids: [String]) {
        let (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        return (try LoopbackSSH(serving: EditingFixtures.repository(of: url), in: root), url, ids)
    }

    private func timed<T>(_ name: String, _ work: () async throws -> T) async rethrows -> T {
        let clock = ContinuousClock(), start = clock.now
        defer { print("ssh \(name): \(clock.now - start)") }
        return try await work()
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

        try await timed("clone") { try await copy.refresh() }
        try await copy.inspect(schema: schema)
        try await copy.bd("update", ids[0], "--priority=0")
        try await timed("first push") { try await copy.push() }
        try await copy.bd("update", ids[0], "--priority=1")
        try await timed("second push") { try await copy.push() }

        let agent = try EditingFixtures.Agent(cloning: url, in: root, name: "alice")
        #expect(try agent.bd("show", ids[0], "--json").contains(#""priority": 1"#))
        try agent.bd("update", ids[0], "--title=Renamed")
        try agent.push()
        try await copy.bd("update", ids[0], "--priority=4")
        await #expect(throws: WorkingCopyError.rejected) { try await timed("rejected push") { try await copy.push() } }

        let marker = copy.workspace.appending(path: "marker")
        try Data().write(to: marker)
        try await timed("fetch") { try await copy.refresh() }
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
        await #expect(throws: WorkingCopyError.readOnly(.noWriteAccess)) { try await timed("refused push") { try await copy.push() } }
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

@Suite(.enabled(if: RealHost.isEnabled)) struct WorkingCopyRealHostTests {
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
