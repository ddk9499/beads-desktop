import Foundation
import Testing
@testable import BeadsKit

private let schema = 74

// MARK: - Scene

/// Runs blocking work on a thread of its own. Tests run in parallel, and on a Mac with few cores they would otherwise
/// keep the sender waiting for a thread.
private func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await ProcessRunner.onBlockingThread { Result { try work() } }.get()
}

/// Another beads user of the same project: `try await alice { try $0.bd("close", id) }`.
private struct Colleague: Sendable {
    let agent: EditingFixtures.Agent

    @discardableResult
    func callAsFunction<T: Sendable>(_ work: @escaping @Sendable (EditingFixtures.Agent) throws -> T) async throws -> T {
        try await offPool { [agent] in try work(agent) }
    }
}

/// `bd init` takes 5 s, so tests start with a copy of one workspace, redirected to their own remote.
private actor WarmWorkspace {
    static let shared = WarmWorkspace()

    private static let directory: URL = {
        atexit { try? FileManager.default.removeItem(at: WarmWorkspace.directory) }
        return FileManager.default.temporaryDirectory.appending(path: "beadskit-workspace-\(getpid())")
    }()

    private var building: Task<(workspace: URL, url: String), any Error>?

    func copy(to copy: WorkingCopy, url: String) async throws {
        let task = building ?? Task {
            let (env, root) = try EditingFixtures.makeEnv()
            defer { try? FileManager.default.removeItem(at: root) }
            let (url, _) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
            let built = WorkingCopy(env: env, projectDir: Self.directory,
                                    remote: DoltRemote(url: url, host: "localhost", identity: SSHIdentity(privateKeyPath: nil)))
            try await built.refresh()
            return (built.workspace, url)
        }
        building = task
        let warm = try await task.value
        try FileManager.default.createDirectory(at: copy.workspace.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: warm.workspace, to: copy.workspace)
        let state = copy.database.appending(path: ".dolt/repo_state.json")
        let redirected = try String(contentsOf: state, encoding: .utf8).replacing(warm.url, with: url)
        try redirected.write(to: state, atomically: true, encoding: .utf8)
    }
}

/// Copies of the tools, for scripts that stand in for them. All in one directory: in the sandboxes a tool may read no other
/// below the home folder. Shared, because macOS checks a new copy for over a second when it first runs.
private enum ToolCopies {
    static let directory: Result<URL, any Error> = Result {
        atexit { if let url = try? ToolCopies.directory.get() { try? FileManager.default.removeItem(at: url) } }
        let url = FileManager.default.temporaryDirectory.appending(path: "beadskit-tools-\(getpid())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, original) in [("real-bd", EditingFixtures.bdURL), ("real-dolt", Offline.doltURL)] {
            try FileManager.default.copyItem(at: #require(original), to: url.appending(path: name))
        }
        return url
    }
}

/// A project with a remote of its own, seen from the app. Everything lives below `root`, so tests can run in parallel.
private struct Scene {
    struct Push: Equatable, Sendable {
        let ids: [UUID]
        let commit: String
    }

    struct Sent: Sendable {
        let report: SendReport
        let pushes: [Push]
    }

    private actor PushLog {
        private(set) var pushes: [Push] = []
        func add(_ push: Push) -> Int {
            pushes.append(push)
            return pushes.count
        }
    }

    let env: ToolEnvironment
    let root: URL
    let url: String
    let ids: [String]
    let project = Project(remote: RemoteURL(host: "localhost", owner: "o", repo: "r"), identity: SSHIdentity(privateKeyPath: nil))

    init() async throws {
        (env, root) = try EditingFixtures.makeEnv()
        (url, ids) = try await EditingFixtures.makeRemote(in: root, env: env, issues: ["First", "Second"])
        try await WarmWorkspace.shared.copy(to: copy, url: url)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    var remote: DoltRemote { DoltRemote(url: url, host: "localhost", identity: SSHIdentity(privateKeyPath: nil)) }
    /// The copy that the sender works on.
    var copy: WorkingCopy { WorkingCopy(env: env, projectDir: env.paths.projectDir(project.id), remote: remote) }
    var hooks: URL { EditingFixtures.repository(of: url).appending(path: "hooks") }

    func sender(env: ToolEnvironment? = nil, schema: Int = schema) -> EditSender {
        EditSender(env: env ?? self.env, schema: schema) { [remote] _ in remote }
    }

    func alice() async throws -> Colleague {
        try await Colleague(agent: offPool { [url, root] in try EditingFixtures.Agent(cloning: url, in: root, name: "alice") })
    }

    func refs() throws -> String { try EditingFixtures.refs(of: url) }

    /// Every test sends through this, so what the app relies on is checked in all of them.
    /// - Parameter beforePush: runs inside `willPush`, with the number of the push.
    func send(_ edits: [PendingEdit], of project: Project? = nil, with sender: EditSender? = nil,
              sourceLocation: SourceLocation = #_sourceLocation,
              beforePush: @Sendable (Int) async throws -> Void = { _ in }) async -> Sent {
        let log = PushLog()
        let report = await (sender ?? self.sender()).send(edits, project: project ?? self.project) { ids, commit in
            let number = await log.add(Push(ids: ids, commit: commit))
            do {
                try await beforePush(number)
            } catch {
                Testing.Issue.record("before push \(number): \(error)", sourceLocation: sourceLocation)
            }
        }
        let sent = Set(edits.map(\.edit.id)), settled = Set(report.outcomes.keys)
        #expect(settled.isSubset(of: sent), sourceLocation: sourceLocation)
        // The app sends an edit without an outcome again at once, unless there is a reason to stop.
        #expect(report.stop != nil || settled == sent, "no outcome and no stop", sourceLocation: sourceLocation)
        return Sent(report: report, pushes: await log.pushes)
    }

    /// The app's environment with tools that misbehave.
    /// - Parameters: branches of a shell `case` over the arguments. What they don't handle goes to the real tool.
    func misbehaving(bd: String? = nil, dolt: String? = nil) throws -> ToolEnvironment {
        let tools = try ToolCopies.directory.get()
        func script(_ name: String, _ cases: String) throws -> URL {
            let file = tools.appending(path: "\(name)-\(UUID().uuidString.prefix(8))")
            try writeScript("""
                #!/bin/sh
                tools=${0%/*}
                case "$*" in
                \(cases)
                esac
                exec "$tools/real-\(name)" "$@"

                """, to: file)
            return file
        }
        return ToolEnvironment(paths: env.paths, doltExecutable: try dolt.map { try script("dolt", $0) } ?? env.doltExecutable,
                               bdExecutable: try bd.map { try script("bd", $0) } ?? env.bdExecutable)
    }

    func writeScript(_ script: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// Commands still running somewhere below `root`: every tool of a send works in a directory there.
    func runningTools() async throws -> [String] {
        let out = try await ProcessRunner.run(URL(filePath: "/usr/sbin/lsof"), ["-a", "-u", "\(getuid())", "-d", "cwd", "-Fcn"],
                                              environment: ["PATH": "/usr/bin:/bin:/usr/sbin"])
        var command = ""
        var found: [String] = []
        for line in out.stdoutString.split(separator: "\n") {
            if line.hasPrefix("c") { command = String(line.dropFirst()) }
            if line.hasPrefix("n"), line.contains(root.lastPathComponent) { found.append("\(command) in \(line.dropFirst())") }
        }
        return found
    }
}

/// An edit of an issue that looked like this to the user.
private func edit(_ id: String, _ action: EditAction, status: String = "open", assignee: String? = nil, priority: Int = 2,
                  confirmed: Set<ConfirmationReason> = [], actor: String = "app-user", attempted: String? = nil) -> PendingEdit {
    let seen = SeenValues(BeadsKit.Issue(id: id, title: "", status: status, priority: priority, issueType: "task",
                                         assignee: assignee))
    return PendingEdit(edit: IssueEdit(issueID: id, action: action, seen: seen, confirmed: confirmed, actor: actor),
                       attemptedCommit: attempted)
}

/// An issue as `bd list --json` shows it.
private struct Row: Decodable, Equatable {
    var status = "open"
    var priority = 2
    var issue_type = "task"
    var assignee: String?
    var labels: [String]?
}

/// Writes a file for `bd import`: fields as in `bd export`, by id.
private func issuesFile(_ issues: [String: [String: Any]], in workspace: URL) throws -> URL {
    let lines = try issues.map { id, fields in
        let issue = ["id": id, "title": id, "priority": 2].merging(fields) { $1 }
        return String(decoding: try JSONSerialization.data(withJSONObject: issue), as: UTF8.self)
    }
    let file = workspace.appending(path: "issues.jsonl")
    try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    return file
}

extension EditingFixtures.Agent {
    /// Adds issues with one command.
    fileprivate func add(_ issues: [String: [String: Any]]) throws {
        try bd("import", issuesFile(issues, in: workspace).path)
    }

    fileprivate func rows() throws -> [String: Row] {
        struct ID: Decodable { let id: String }
        let list = Data(try bd("list", "--all", "--limit=0", "--json").utf8)
        let ids = try JSONDecoder().decode([ID].self, from: list), rows = try JSONDecoder().decode([Row].self, from: list)
        return Dictionary(uniqueKeysWithValues: zip(ids.map(\.id), rows))
    }
}

extension SendReport {
    fileprivate static func allSaved(_ edits: [PendingEdit]) -> SendReport {
        SendReport(outcomes: Dictionary(uniqueKeysWithValues: edits.map { ($0.edit.id, .saved) }))
    }

    fileprivate var asksToRetry: Bool {
        if case .retryLater = stop { true } else { false }
    }
}

/// Waits without blocking a thread: the send that makes the file needs one.
private func waitForFile(_ file: URL) async throws {
    let deadline = ContinuousClock.now + .seconds(180)
    while !FileManager.default.fileExists(atPath: file.path) {
        try #require(ContinuousClock.now < deadline, "\(file.lastPathComponent) did not appear")
        try await Task.sleep(for: .milliseconds(20))
    }
}

// MARK: - What arrives

@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns) struct EditSenderActionTests {
    @Test func everyActionReachesOtherAgents() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let alice = try await scene.alice()
        try await alice {
            try $0.add([
                "tt-fields": [:], "tt-release": [:], "tt-close": [:], "tt-blocked": ["status": "blocked"],
                "tt-deferred": ["status": "deferred", "defer_until": "2099-01-01T00:00:00Z"], "tt-closed": ["status": "closed"],
                "tt-labels": ["labels": ["old", "kept"]], "tt-assigned": ["assignee": "alice"],
            ])
            try $0.push()
        }

        let me = #"O'Brien "Ünal""#, label = #"-x y "z" 🚀"#
        let edits = [
            // Compared with each other in order, not with the remote.
            edit("tt-fields", .priority(1), actor: me), edit("tt-fields", .priority(0), priority: 1, actor: me),
            edit("tt-fields", .type("bug"), actor: me), edit("tt-fields", .addLabel(label), actor: me),
            edit("tt-fields", .assignee("bob"), actor: me),
            edit("tt-release", .status("in_progress"), actor: me),
            edit("tt-release", .status("open"), status: "in_progress", assignee: me, actor: me),
            edit("tt-close", .status("closed"), actor: me),
            // Each takes two commands.
            edit("tt-blocked", .status("in_progress"), status: "blocked", actor: me),
            edit("tt-deferred", .status("in_progress"), status: "deferred", actor: me),
            edit("tt-closed", .status("in_progress"), status: "closed", actor: me),
            edit("tt-labels", .removeLabel("old"), actor: me), edit("tt-labels", .status("deferred"), actor: me),
            edit("tt-assigned", .assignee(nil), assignee: "alice", actor: me), edit("tt-assigned", .status("blocked"), actor: me),
        ]
        let sent = await scene.send(edits)
        #expect(sent.report == .allSaved(edits))
        #expect(sent.pushes.map(\.ids) == [edits.map(\.edit.id)])
        #expect(try await scene.copy.head() == sent.pushes.first?.commit)

        let rows = try await alice { try $0.pull(); return try $0.rows() }
        let claimed = Row(status: "in_progress", assignee: me)
        #expect(rows == [
            scene.ids[0]: Row(), scene.ids[1]: Row(),
            "tt-fields": Row(priority: 0, issue_type: "bug", assignee: "bob", labels: [label]),
            "tt-release": Row(), "tt-close": Row(status: "closed"),
            "tt-blocked": claimed, "tt-deferred": claimed, "tt-closed": claimed,
            "tt-labels": Row(status: "deferred", labels: ["kept"]), "tt-assigned": Row(status: "blocked"),
        ])
    }

    @Test(.enabled(if: LoopbackSSH.isAvailable)) func sendsOverSSH() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let server = try LoopbackSSH(serving: EditingFixtures.repository(of: scene.url), in: scene.root)
        defer { server.stop() }
        try server.trust(in: scene.env)

        let change = edit(scene.ids[0], .priority(0))
        let sent = await scene.send([change], of: Project(remote: server.remote, identity: server.identity),
                                    with: EditSender(env: scene.env, schema: schema))
        #expect(sent.report == SendReport(outcomes: [change.edit.id: .saved]))
        let rows = try await scene.alice()({ try $0.rows() })
        #expect(rows[scene.ids[0]]?.priority == 0)
    }
}

// MARK: - What is shown until then

/// The board shows an edit before `bd` has written it. If the two differed, the user's next edit would be dropped as
/// "changed by someone else", and they would be told about their own change.
@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns) struct EditOverlayAgainstBdTests {
    private static let me = "app-user"

    private struct Case {
        let id: String
        var fields: [String: Any]
        let action: EditAction

        init(_ id: String, _ status: String, of assignee: String? = nil, _ action: EditAction) {
            self.id = "tt-\(id)"
            self.action = action
            fields = ["status": status]
            fields["assignee"] = assignee
        }
    }

    /// What the user sees of an issue.
    private struct Shown: Equatable {
        let status: String, assignee: String?, isClosed: Bool, labels: [String], column: BoardColumn?

        init(_ issue: BeadsKit.Issue, in board: BoardIndex) {
            status = issue.status
            assignee = issue.assignee
            isClosed = issue.closedAt != nil
            labels = (board.labels[issue.id] ?? []).sorted()
            column = board.columns[issue.id]
        }
    }

    /// One case per rule: `bd` takes most of a second for each.
    private static func cases() -> [Case] {
        var child = Case("last-child", "in_progress", of: me, .status("closed"))
        child.fields["dependencies"] = [["issue_id": child.id, "depends_on_id": "tt-epic", "type": "parent-child"]]
        return [
            // Releasing gives the issue up, whoever had it. From other statuses, `open` leaves the assignee alone.
            Case("release", "in_progress", of: "bob", .status("open")),
            Case("reopen", "closed", of: "bob", .status("open")),
            // Claiming takes the issue, if need be after opening it.
            Case("claim-mine", "open", of: me, .status("in_progress")),
            Case("claim-closed", "closed", .status("in_progress")),
            // The others leave the assignee alone.
            Case("block", "in_progress", of: "bob", .status("blocked")),
            Case("defer", "in_progress", of: "bob", .status("deferred")),
            Case("close", "in_progress", of: "bob", .status("closed")), child,
            Case("review", "in_progress", of: "bob", .status("review")), Case("ship", "open", .status("shipped")),
            Case("assign", "open", .assignee("carol")), Case("unassign", "in_progress", of: "bob", .assignee(nil)),
            Case("label", "open", .addLabel("Area:iOS")),
        ]
    }

    @Test func showsWhatBdWrites() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let copy = scene.copy
        let cases = Self.cases()
        var issues = Dictionary(uniqueKeysWithValues: cases.map { ($0.id, $0.fields) })
        issues["tt-epic"] = ["issue_type": "epic"]
        let file = try issuesFile(issues, in: copy.workspace)
        for arguments in [["config", "set", "status.custom", "review:wip,shipped:done"], ["import", file.path]] {
            try await BdClient(env: scene.env).run(BdStep(arguments), actor: "alice", in: copy.workspace)
        }
        try await copy.push()
        let reader = BeadsReader(dolt: DoltClient(env: scene.env))
        let before = try await reader.read(snapshot: copy.database, commit: "before")

        let board = BoardIndex(before)
        let edits = try cases.map { item in
            let issue = try #require(board.issuesByID[item.id])
            let decision = EditRules.decide(item.action, on: issue, in: board, actor: Self.me)
            guard case .allowed(let reasons) = decision else {
                throw EditingFixtures.ToolFailure(description: "\(item.id): \(decision)")
            }
            return PendingEdit(edit: IssueEdit(issueID: issue.id, action: item.action, seen: SeenValues(issue),
                                               confirmed: reasons, actor: Self.me))
        }
        #expect(await scene.send(edits).report == .allSaved(edits))

        let after = try await reader.read(snapshot: copy.database, commit: "after")
        let own = edits.map(\.edit)
        let expected = BoardIndex(EditOverlay.apply(own, to: before)), written = BoardIndex(after)
        #expect(written.data.issues.count == issues.count + scene.ids.count)
        for issue in written.data.issues {
            let overlaid = try #require(expected.issuesByID[issue.id])
            #expect(Shown(overlaid, in: expected) == Shown(issue, in: written), "\(issue.id)")
        }
        #expect(!ChangeDetector.foreignChanges(from: before, to: after, saved: [], pending: []).isEmpty)
        #expect(ChangeDetector.foreignChanges(from: before, to: after, saved: own, pending: []) == [])
        #expect(ChangeDetector.foreignChanges(from: before, to: after, saved: [], pending: own) == [])
    }
}

// MARK: - Other people's changes

@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns) struct EditSenderConflictTests {
    @Test func judgesEveryEditOnItsOwn() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let alice = try await scene.alice()
        let blockers = scene.ids
        try await alice {
            try $0.add([
                "tt-changed": ["priority": 0], "tt-same": ["priority": 3], "tt-plain": [:], "tt-good": [:],
                "tt-taken": ["assignee": "alice"],
                "tt-held": ["dependencies": blockers.map { ["issue_id": "tt-held", "depends_on_id": $0, "type": "blocks"] }],
            ])
            try $0.push()
        }

        let refusal = EditOutcome.dropped(.refusedByBd("validation failed: invalid issue type weird"))
        let settled: [(edit: PendingEdit, outcome: EditOutcome)] = [
            (edit("tt-changed", .priority(1)), .dropped(.changed(.priority, now: "P0"))),
            (edit("tt-same", .priority(3)), .saved),
            (edit("tt-plain", .type("weird")), refusal),
            (edit("tt-held", .status("closed"), confirmed: [.openBlocker(blockers[0])]),
             .dropped(.needsConfirmation([.openBlocker(blockers[1])]))),
            (edit("tt-taken", .status("in_progress"), assignee: "alice"), .dropped(.notAllowed("Taken by alice"))),
            (edit("tt-none", .priority(1)), .dropped(.gone)),
        ]
        let refs = try scene.refs()
        let nothingToPush = await scene.send(settled.map(\.edit))
        let expected = Dictionary(uniqueKeysWithValues: settled.map { ($0.edit.edit.id, $0.outcome) })
        #expect(nothingToPush.report == SendReport(outcomes: expected))
        #expect(nothingToPush.pushes.isEmpty)
        #expect(try scene.refs() == refs)

        let good = [edit("tt-good", .priority(0)), edit("tt-good", .type("bug")),
                    edit("tt-held", .status("closed"), confirmed: Set(blockers.map(ConfirmationReason.openBlocker)))]
        let bad = edit("tt-plain", .type("weird"))
        let mixed = await scene.send([good[0], bad, good[1], good[2]])
        #expect(mixed.report == SendReport(outcomes: [good[0].edit.id: .saved, bad.edit.id: refusal,
                                                      good[1].edit.id: .saved, good[2].edit.id: .saved]))
        #expect(mixed.pushes.map(\.ids) == [good.map(\.edit.id)])

        let rows = try await alice { try $0.pull(); return try $0.rows() }
        #expect(rows["tt-good"] == Row(priority: 0, issue_type: "bug"))
        #expect(rows["tt-plain"] == Row())
        #expect(rows["tt-held"]?.status == "closed")
    }

    /// The refused edit gets halfway, so undoing it must not undo the edit of the same issue before it.
    @Test func aRefusedEditLeavesItsNeighboursAlone() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let id = scene.ids[0]
        let alice = try await scene.alice()
        try await alice { try $0.bd("defer", id); try $0.push() }
        // `undefer` before it works.
        let env = try scene.misbehaving(bd: "*--claim*) echo 'Error updating x: not today' >&2; exit 1 ;;")

        let before = edit(id, .priority(1)), refused = edit(id, .status("in_progress"), status: "deferred")
        let after = edit(id, .addLabel("after"))
        let sent = await scene.send([before, refused, after], with: scene.sender(env: env))
        #expect(sent.report == SendReport(outcomes: [before.edit.id: .saved, refused.edit.id: .dropped(.refusedByBd("not today")),
                                                     after.edit.id: .saved]))
        #expect(sent.pushes.map(\.ids) == [[before, after].map(\.edit.id)])
        let rows = try await alice { try $0.pull(); return try $0.rows() }
        #expect(rows == [id: Row(status: "deferred", priority: 1, labels: ["after"]), scene.ids[1]: Row()])
    }

    @Test func startsOverWhenSomeoneElsePushedFirst() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let (first, second) = (scene.ids[0], scene.ids[1])
        let alice = try await scene.alice()

        let label = edit(first, .addLabel("from-app")), priority = edit(first, .priority(1))
        let overtaken = edit(second, .priority(0))
        let sent = await scene.send([label, overtaken, priority]) { number in
            guard number == 1 else { return }
            try await alice {
                try $0.bd("comment", first, "from alice")
                try $0.bd("update", second, "--priority=4")
                try $0.push()
            }
        }
        // The first round had applied all three.
        #expect(sent.report == SendReport(outcomes: [label.edit.id: .saved, priority.edit.id: .saved,
                                                     overtaken.edit.id: .dropped(.changed(.priority, now: "P4"))]))
        #expect(sent.pushes.map(\.ids) == [[label, overtaken, priority], [label, priority]].map { $0.map(\.edit.id) })

        // Alice has not seen the push and changes the same field: her pull merges.
        let (rows, comments) = try await alice {
            try $0.bd("update", first, "--priority=3", "--add-label=from-alice")
            try $0.pull()
            try $0.push()
            return (try $0.rows(), try $0.bd("comments", first))
        }
        #expect(rows[first]?.labels == ["from-alice", "from-app"])
        #expect(rows[second]?.priority == 4)
        #expect(comments.contains("from alice"))
    }

    /// `dolt` repeats a push whose connection broke. If the first try did arrive and somebody pushed since, the last word is
    /// "rejected".
    @Test func recognisesAPushThatArrivedAndWasThenRejected() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let arrived = scene.root.appending(path: "arrived"), overtaken = scene.root.appending(path: "overtaken")
        let env = try scene.misbehaving(dolt: """
            push*)
              "$tools/real-dolt" "$@" && touch '\(arrived.path)'
              while [ ! -e '\(overtaken.path)' ]; do sleep 0.1; done
              echo ' ! [rejected] main -> main (non-fast-forward)' >&2; exit 1 ;;
            """)
        let change = edit(scene.ids[0], .priority(0))
        async let sending = scene.send([change], with: scene.sender(env: env))
        try await waitForFile(arrived)
        let alice = try await scene.alice()
        try await alice { try $0.bd("update", scene.ids[0], "--priority=4"); try $0.push() }
        try Data().write(to: overtaken)

        let sent = await sending
        #expect(sent.report == SendReport(outcomes: [change.edit.id: .saved]))
        #expect(sent.pushes.count == 1)
    }

    @Test func givesUpAfterThreeRejections() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let alice = try await scene.alice()
        let sent = await scene.send([edit(scene.ids[0], .priority(0))]) { number in
            try await alice {
                try $0.bd("update", scene.ids[1], "--priority=\(number)")
                try $0.push()
            }
        }
        #expect(sent.report == SendReport(stop: .retryLater("Others keep changing this project. Will try again.")))
        #expect(sent.pushes.count == 3)
        let rows = try await alice { try $0.pull(); return try $0.rows() }
        #expect(rows[scene.ids[0]] == Row())
    }
}

// MARK: - Failures

@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns) struct EditSenderFailureTests {
    @Test func judgesByTheDataAndNotByTheExitCode() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let (first, second) = (scene.ids[0], scene.ids[1])
        let alice = try await scene.alice()
        try await alice { try $0.bd("defer", second); try $0.push() }
        let env = try scene.misbehaving(bd: """
            *--priority=0*) exit 0 ;;
            *--priority=3*) "$tools/real-bd" "$@"; echo "Error: said for no reason" >&2; exit 1 ;;
            *--claim*) echo "Error updating x: not today" >&2; exit 1 ;;
            """)

        let ignored = edit(first, .priority(0))
        // Its first step, `undefer`, works.
        let halfDone = edit(second, .status("in_progress"), status: "deferred")
        let complained = edit(first, .priority(3)), good = edit(first, .addLabel("good"))
        let sent = await scene.send([ignored, halfDone, complained, good], with: scene.sender(env: env))
        #expect(sent.report == SendReport(outcomes: [
            ignored.edit.id: .dropped(.notWritten), halfDone.edit.id: .dropped(.refusedByBd("not today")),
            complained.edit.id: .saved, good.edit.id: .saved,
        ]))
        #expect(sent.pushes.map(\.ids) == [[complained, good].map(\.edit.id)])

        let rows = try await alice { try $0.pull(); return try $0.rows() }
        #expect(rows == [first: Row(priority: 3, labels: ["good"]), second: Row(status: "deferred")])
    }

    /// Publishing another schema would lock everybody else out.
    @Test func neverPublishesAnotherSchema() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        try await scene.copy.refresh()
        let landed = edit(scene.ids[1], .priority(0), attempted: try await scene.copy.head())
        let refs = try scene.refs()

        // The project itself has another schema. What landed before counts all the same.
        let other = await scene.send([landed, edit(scene.ids[0], .priority(0))], with: scene.sender(schema: schema + 1))
        #expect(other.report == SendReport(outcomes: [landed.edit.id: .saved],
                                           stop: .readOnly(.schema(found: schema, supported: schema + 1))))

        // `bd` upgrades it on the way.
        let env = try scene.misbehaving(bd: """
            *update*)
              "$tools/real-bd" "$@" || exit 1
              cd .beads/embeddeddolt/\(BdClient.databaseName) || exit 1
              DOLT_ROOT_PATH="$HOME" DOLT_DISABLE_EVENT_FLUSH=1 exec "$tools/real-dolt" sql -q "
                INSERT INTO schema_migrations (version) VALUES (\(schema + 1));
                CALL DOLT_COMMIT('-Am', 'upgrade', '--author', 'x <x@example.invalid>')" ;;
            """)
        let upgraded = await scene.send([landed, edit(scene.ids[0], .priority(0))], with: scene.sender(env: env))
        #expect(upgraded.report == SendReport(outcomes: [landed.edit.id: .saved],
                                              stop: .readOnly(.schema(found: schema + 1, supported: schema))))
        #expect(other.pushes.isEmpty && upgraded.pushes.isEmpty)
        #expect(try scene.refs() == refs)
        #expect(!FileManager.default.fileExists(atPath: scene.copy.workspace.path))
    }

    /// No edit is lost or called saved because a tool or the remote failed.
    @Test func keepsTheEditsWhenToolsFail() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        try await scene.copy.refresh()
        let refs = try scene.refs()
        let landed = edit(scene.ids[1], .priority(0), attempted: try await scene.copy.head())
        let edits = [landed, edit(scene.ids[0], .priority(0))]
        let onlyLanded: [UUID: EditOutcome] = [landed.edit.id: .saved]

        let nothing = await scene.send([])
        #expect(nothing.report == SendReport())

        let noBd = ToolEnvironment(paths: scene.env.paths, doltExecutable: scene.env.doltExecutable, bdExecutable: nil)
        let missing = await scene.send(edits, with: scene.sender(env: noBd))
        #expect(missing.report == SendReport(outcomes: onlyLanded, stop: .readOnly(.bdUnavailable(BdError.missing.description))))

        let readOnlyKey = try scene.misbehaving(dolt: "push*) echo 'ERROR: Permission to o/r.git denied to u.' >&2; exit 1 ;;")
        let refused = await scene.send(edits, with: scene.sender(env: readOnlyKey))
        #expect(refused.report == SendReport(outcomes: onlyLanded, stop: .readOnly(.noWriteAccess)))

        let repository = EditingFixtures.repository(of: scene.url), hidden = scene.root.appending(path: "hidden.git")
        let offline = await scene.send(edits) { _ in try FileManager.default.moveItem(at: repository, to: hidden) }
        #expect(offline.report.asksToRetry && offline.report.outcomes == onlyLanded, "\(offline.report)")
        #expect(offline.pushes.count == 1)
        let stillOffline = await scene.send(edits)
        #expect(stillOffline.report.asksToRetry && stillOffline.report.outcomes.isEmpty, "\(stillOffline.report)")

        try FileManager.default.moveItem(at: hidden, to: repository)
        var noGit = scene.env
        noGit.xcrunExecutable = scene.root.appending(path: "xcrun")
        try scene.writeScript("#!/bin/sh\nexit 1\n", to: noGit.xcrunExecutable)
        let withoutGit = await scene.send(edits, with: scene.sender(env: noGit))
        #expect(withoutGit.report.asksToRetry && withoutGit.report.outcomes == onlyLanded, "\(withoutGit.report)")

        // Fails like a refusal, but whatever it is asked.
        let brokenBd = try scene.misbehaving(bd: "*) echo 'Error: no way' >&2; exit 1 ;;")
        let broken = await scene.send(edits, with: scene.sender(env: brokenBd))
        #expect(broken.report == SendReport(outcomes: onlyLanded, stop: .retryLater("The bundled bd does not work: no way")))
        #expect(try scene.refs() == refs)
    }

    /// `bd` writes first and commits afterwards. What it leaves in between can be read, but no push sends it.
    @Test(arguments: ["", "; kill -9 $$"]) func aValueWithoutACommitIsNotSaved(_ ending: String) async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let refs = try scene.refs()
        let env = try scene.misbehaving(bd: """
            *--priority=0*) "$tools/real-bd" --dolt-auto-commit=batch "$@"\(ending); exit 0 ;;
            """)
        let edits = [edit(scene.ids[0], .priority(3)), edit(scene.ids[1], .priority(0))]
        // Also when it is the only edit, and so nothing seems to need a push.
        for batch in [edits, [edits[1]]] {
            let sent = await scene.send(batch, with: scene.sender(env: env))
            #expect(sent.report.asksToRetry && sent.report.outcomes.isEmpty, "\(sent.report)")
            #expect(sent.pushes.isEmpty)
        }
        #expect(try scene.refs() == refs)
        let again = await scene.send(edits)
        #expect(again.report == .allSaved(edits))
    }

    /// A Go program that crashes is not ended by a signal: it prints this and exits with status 2.
    private static let panic = """
        printf 'panic: runtime error: index out of range [3] with length 3\\n\\n' >&2
        printf 'goroutine 1 [running]:\\nmain.main()\\n\\t/src/cmd/bd/main.go:12 +0x1d\\n' >&2
        exit 2
        """

    @Test(arguments: ["kill -9 $$", panic]) func aKilledBdHasNotRefused(_ end: String) async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let refs = try scene.refs()
        let env = try scene.misbehaving(bd: "*--priority=0*) \(end) ;;")
        let edits = [edit(scene.ids[0], .priority(3)), edit(scene.ids[1], .priority(0))]
        let sent = await scene.send(edits, with: scene.sender(env: env))
        #expect(sent.report.asksToRetry && sent.report.outcomes.isEmpty, "\(sent.report)")
        #expect(sent.pushes.isEmpty)
        #expect(try scene.refs() == refs)
    }

    /// `bd` does not open a database of another project. That says nothing about the edit, and a new copy helps.
    @Test func aBrokenCopyIsReplacedAndCostsNoEdit() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let refs = try scene.refs()
        let env = try scene.misbehaving(bd: """
            *--priority=0*) sed -i '' 's/"project_id" *: *"[^"]*"/"project_id": "wrong"/' .beads/metadata.json ;;
            """)
        let edits = [edit(scene.ids[0], .priority(3)), edit(scene.ids[1], .priority(0))]
        let sent = await scene.send(edits, with: scene.sender(env: env))
        #expect(sent.report.asksToRetry && sent.report.outcomes.isEmpty, "\(sent.report)")
        #expect(sent.pushes.isEmpty)
        #expect(try scene.refs() == refs)
        #expect(!FileManager.default.fileExists(atPath: scene.copy.workspace.path))

        let again = await scene.send(edits)
        #expect(again.report == .allSaved(edits))
    }

    /// Whatever is wrong with the copy, the next push from it would fail as well. A bad connection is no reason to
    /// download everything again.
    @Test func aPushThatFailsOnThisMacLeadsToANewCopy() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let mark = scene.copy.database.appending(path: ".dolt/broken")
        try Data().write(to: mark)
        let env = try scene.misbehaving(dolt: """
            push*) if [ -e .dolt/broken ]; then cat .dolt/broken >&2; exit 1; fi ;;
            """)
        let edits = [edit(scene.ids[0], .priority(0))]
        try Data("fatal: the remote end hung up unexpectedly".utf8).write(to: mark)
        let disconnected = await scene.send(edits, with: scene.sender(env: env))
        #expect(disconnected.report.asksToRetry && FileManager.default.fileExists(atPath: mark.path))

        try Data("error: unable to write loose object file: Permission denied".utf8).write(to: mark)
        let failed = await scene.send(edits, with: scene.sender(env: env))
        #expect(failed.report.asksToRetry && failed.report.outcomes.isEmpty, "\(failed.report)")
        let again = await scene.send(edits, with: scene.sender(env: env))
        #expect(again.report == .allSaved(edits))
        #expect(again.pushes.count == 1)
    }

    /// The commit of a failed push is still there, and nothing removes it. The edit is in the data, but only on this Mac.
    @Test func anEditThatIsOnlyInTheCopyIsPushed() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let offline = try scene.misbehaving(dolt: """
            push*) echo 'fatal: Could not read from remote repository.' >&2; exit 1 ;;
            """)
        var pending = edit(scene.ids[0], .priority(0))
        let failed = await scene.send([pending], with: scene.sender(env: offline))
        #expect(failed.report.asksToRetry)
        pending.attemptedCommit = try #require(failed.pushes.first?.commit)

        let withoutReset = try scene.misbehaving(dolt: """
            *"'--hard', 'remotes/origin/main'"*) echo '{"rows": [{"status":0}]}'; echo '{"rows": [{"status":0}]}'; exit 0 ;;
            """)
        let sent = await scene.send([pending], with: scene.sender(env: withoutReset))
        #expect(sent.report == .allSaved([pending]))
        #expect(sent.pushes.count == 1)
        #expect(try await scene.alice()({ try $0.rows() })[scene.ids[0]]?.priority == 0)
    }

    /// The download is the expensive part, and it is brought up to date before it is used.
    @Test func aFinishedDownloadSurvivesAFailingInit() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        scene.copy.delete()
        let clones = scene.root.appending(path: "clones"), countClones = "clone*) echo clone >> '\(clones.path)' ;;"
        let env = try scene.misbehaving(bd: "*' init '*) echo 'Error: no space left on device' >&2; exit 1 ;;", dolt: countClones)
        let edits = [edit(scene.ids[0], .priority(0))]
        for _ in 1...2 {
            let failed = await scene.send(edits, with: scene.sender(env: env))
            #expect(failed.report == SendReport(stop: .retryLater("no space left on device")))
        }
        let alice = try await scene.alice()
        try await alice { try $0.bd("update", scene.ids[1], "--priority=4"); try $0.push() }

        let sent = await scene.send(edits, with: scene.sender(env: try scene.misbehaving(dolt: countClones)))
        #expect(sent.report == .allSaved(edits))
        #expect(try String(contentsOf: clones, encoding: .utf8) == "clone\n")
        let rows = try await alice { try $0.pull(); return try $0.rows() }
        #expect(rows.mapValues(\.priority) == [scene.ids[0]: 0, scene.ids[1]: 4])
        let projectDir = scene.copy.workspace.deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: projectDir.path) == ["workspace"])
    }

    /// Whatever words a tool finds for a passing problem, it costs no download. And a clone that is there but reported as
    /// failed is not taken for a complete one.
    @Test func nothingIsDeletedBeforeANewCloneIsThere() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let download = scene.copy.workspace.deletingLastPathComponent().appending(path: "workspace-clone")
        try FileManager.default.copyItem(at: scene.copy.database, to: download)
        let marks = [scene.copy.database, download].map { $0.appending(path: ".dolt/mark") }
        for mark in marks { try Data().write(to: mark) }
        let edits = [edit(scene.ids[0], .priority(0))]

        let env = try scene.misbehaving(dolt: """
            fetch*) echo 'fatal: words that nobody has seen' >&2; exit 1 ;;
            clone*) "$tools/real-dolt" "$@"; echo 'fatal: words that nobody has seen' >&2; exit 1 ;;
            """)
        let failed = await scene.send(edits, with: scene.sender(env: env))
        #expect(failed.report.asksToRetry && failed.report.outcomes.isEmpty, "\(failed.report)")
        for mark in marks { #expect(FileManager.default.fileExists(atPath: mark.path)) }

        let again = await scene.send(edits)
        #expect(again.report == .allSaved(edits))
        #expect(FileManager.default.fileExists(atPath: marks[0].path))
    }

    /// Dolt adds about 0.1 MB for each send and cleans up only when told to.
    @Test(arguments: [false, true]) func compactsACopyThatHasGrown(whileCompactingFails fails: Bool) async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        // In the database, because the sandbox lets the clean-up write nowhere else.
        let calls = scene.copy.database.appending(path: ".dolt/calls")
        let env = try scene.misbehaving(dolt: """
            push*) echo push >> .dolt/calls ;;
            *DOLT_GC*) echo compact >> .dolt/calls; \(fails ? "exit 1" : "") ;;
            """)
        let first = [edit(scene.ids[0], .priority(0))], second = [edit(scene.ids[0], .priority(3), priority: 0)]
        #expect(await scene.send(first, with: scene.sender(env: env)).report == .allSaved(first))
        #expect(try String(contentsOf: calls, encoding: .utf8) == "push\n")

        let noms = scene.copy.database.appending(path: ".dolt/noms")
        try Data(count: 11_000_000).write(to: noms.appending(path: "grown"))
        #expect(await scene.send(second, with: scene.sender(env: env)).report == .allSaved(second))
        #expect(try String(contentsOf: calls, encoding: .utf8) == "push\npush\ncompact\n")
        let hasOldData = try FileManager.default.contentsOfDirectory(atPath: noms.appending(path: "oldgen").path).count > 1
        #expect(hasOldData == !fails)

        let third = [edit(scene.ids[1], .priority(1))]
        #expect(await scene.send(third, with: scene.sender(env: env)).report == .allSaved(third))
        #expect(try await scene.alice()({ try $0.rows() }).mapValues(\.priority) == [scene.ids[0]: 3, scene.ids[1]: 1])
    }
}

// MARK: - Interruptions

@Suite(.enabled(if: EditingFixtures.hasTools), .toolTurns) struct EditSenderInterruptionTests {
    /// Far more than a stop takes: a tool has 5 s to end by itself before it is killed. Far less than the 60 s for which the
    /// tools in these tests hang, so a send that waits for them is noticed.
    private static let limit = Duration.seconds(30)

    /// Cancels the send as soon as the file exists, and checks that it ends soon and leaves nothing running.
    private func interrupt(_ scene: Scene, _ edits: [PendingEdit], with sender: EditSender,
                           when file: URL) async throws -> Scene.Sent {
        let sending = Task { await scene.send(edits, with: sender) }
        try await waitForFile(file)
        #expect(try await !scene.runningTools().isEmpty)
        let cancelled = ContinuousClock.now
        sending.cancel()
        let sent = await sending.value
        #expect(ContinuousClock.now - cancelled < Self.limit)
        #expect(sent.report.asksToRetry && sent.report.outcomes.isEmpty, "\(sent.report)")
        var running = try await scene.runningTools()
        while !running.isEmpty, ContinuousClock.now - cancelled < Self.limit {
            try await Task.sleep(for: .milliseconds(200))
            running = try await scene.runningTools()
        }
        #expect(running == [])
        return sent
    }

    @Test func stopsWhileBdWorks() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let refs = try scene.refs()
        // The first edit is complete when the second one hangs.
        let env = try scene.misbehaving(bd: "*--priority=0*) touch started; exec sleep 60 ;;")
        let edits = [edit(scene.ids[0], .priority(3)), edit(scene.ids[1], .priority(0))]
        let started = scene.copy.workspace.appending(path: "started")
        let sent = try await interrupt(scene, edits, with: scene.sender(env: env), when: started)
        #expect(sent.pushes.isEmpty)
        #expect(try scene.refs() == refs)

        // What the stopped run left behind does no harm.
        let again = await scene.send(edits)
        #expect(again.report == .allSaved(edits))
    }

    /// Stopped once before and once after the remote took the commit. Then somebody changes the same field.
    @Test func findsOutWhetherAStoppedPushArrived() async throws {
        let scene = try await Scene()
        defer { scene.remove() }
        let refs = try scene.refs()
        let hook = scene.hooks.appending(path: "pre-receive"), started = scene.root.appending(path: "started")
        try scene.writeScript("#!/bin/sh\ntouch '\(started.path)'\nexec sleep 60\n", to: hook)
        var pending = edit(scene.ids[0], .priority(0))
        let stopped = try await interrupt(scene, [pending], with: scene.sender(), when: started)
        #expect(stopped.pushes.map(\.ids) == [[pending.edit.id]])
        #expect(try scene.refs() == refs)
        try FileManager.default.removeItem(at: hook)

        pending.attemptedCommit = stopped.pushes.first?.commit
        let arrived = scene.root.appending(path: "arrived")
        let env = try scene.misbehaving(dolt: """
            push*) "$tools/real-dolt" "$@" && touch '\(arrived.path)'; exec sleep 60 ;;
            """)
        let unnoticed = try await interrupt(scene, [pending], with: scene.sender(env: env), when: arrived)
        #expect(unnoticed.pushes.map(\.ids) == [[pending.edit.id]])

        pending.attemptedCommit = unnoticed.pushes.first?.commit
        let alice = try await scene.alice()
        #expect(try await alice { try $0.rows() }[scene.ids[0]]?.priority == 0)
        try await alice { try $0.bd("update", scene.ids[0], "--priority=4"); try $0.push() }
        let after = try scene.refs()
        let last = await scene.send([pending])
        #expect(last.report == SendReport(outcomes: [pending.edit.id: .saved]))
        #expect(last.pushes.isEmpty)
        #expect(try scene.refs() == after)
    }
}
