import Foundation
import Testing
@testable import BeadsKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func makeEdit(_ issueID: String = "bd-1", _ action: EditAction = .priority(1),
                      confirmed: Set<ConfirmationReason> = []) -> IssueEdit {
    IssueEdit(issueID: issueID, action: action,
              seen: SeenValues(Issue(id: issueID, title: "T", status: "open", priority: 2, issueType: "task")),
              confirmed: confirmed, actor: "alice")
}

private func report(_ outcomes: [(IssueEdit, EditOutcome)] = [], stop: SendStop? = nil) -> SendReport {
    SendReport(outcomes: Dictionary(uniqueKeysWithValues: outcomes.map { ($0.0.id, $0.1) }), stop: stop)
}

/// Runs one send of `queue` that ends with `stop` and no outcomes.
private func failOnce(_ queue: inout EditQueue, now: Date = t0) {
    _ = queue.beginSend()
    queue.finish(report(stop: .retryLater("offline")), now: now)
}

@Suite struct EditQueueTests {
    @Test func addedEditsWaitAndAreShownOldestFirst() {
        var queue = EditQueue()
        #expect(!queue.isDue(now: t0))
        let first = makeEdit("bd-1"), second = makeEdit("bd-2")
        queue.add(first)
        queue.add(second)
        #expect(queue.waiting == [PendingEdit(edit: first), PendingEdit(edit: second)])
        #expect(queue.overlay == [first, second])
        #expect(queue.pendingIssueIDs == ["bd-1", "bd-2"])
        #expect(queue.isDue(now: t0))
        #expect(!queue.isSending)
    }

    @Test func oneSendAtATime() {
        var queue = EditQueue()
        #expect(queue.beginSend().isEmpty)
        #expect(!queue.isSending)

        let first = makeEdit("bd-1")
        queue.add(first)
        #expect(queue.beginSend().map(\.edit) == [first])
        #expect(queue.inFlight == [first.id])
        #expect(queue.isSending)

        queue.add(makeEdit("bd-2"))
        queue.retryNow()
        #expect(!queue.isDue(now: t0))
        #expect(queue.beginSend().isEmpty)
        #expect(queue.inFlight == [first.id])
    }

    @Test func savedEditsStayShownUntilSynced() {
        var queue = EditQueue()
        let first = makeEdit("bd-1"), second = makeEdit("bd-2")
        queue.add(first)
        queue.add(second)
        _ = queue.beginSend()
        queue.finish(report([(second, .saved), (first, .saved)]), now: t0)

        #expect(queue.waiting.isEmpty)
        #expect(queue.saved == [first, second])
        #expect(queue.overlay == [first, second])
        #expect(queue.pendingIssueIDs.isEmpty)
        #expect(queue.notices.isEmpty)
        #expect(!queue.isSending)

        queue.synced([first.id])
        #expect(queue.saved == [second])
    }

    @Test func savedComeBeforeWaitingInTheOverlay() {
        var queue = EditQueue()
        let first = makeEdit("bd-1"), second = makeEdit("bd-2")
        queue.add(first)
        _ = queue.beginSend()
        queue.add(second)
        queue.finish(report([(first, .saved)]), now: t0)
        #expect(queue.overlay == [first, second])
    }

    @Test func syncedDoesNotTouchWaitingEdits() {
        var queue = EditQueue()
        let edit = makeEdit()
        queue.add(edit)
        queue.synced([edit.id])
        #expect(queue.waiting.map(\.edit) == [edit])
    }

    @Test func droppedEditsLeaveOneNoticeEachInOrder() throws {
        var queue = EditQueue()
        let first = makeEdit("bd-1"), second = makeEdit("bd-2")
        queue.add(first)
        queue.add(second)
        _ = queue.beginSend()
        queue.finish(report([(second, .dropped(.gone)), (first, .dropped(.notWritten))]), now: t0)

        #expect(queue.waiting.isEmpty)
        #expect(queue.saved.isEmpty)
        #expect(queue.notices.map(\.text) == [EditMessages.dropped(first, .notWritten),
                                              EditMessages.dropped(second, .gone)])
        queue.dismissNotice(try #require(queue.notices.first).id)
        #expect(queue.notices.map(\.text) == [EditMessages.dropped(second, .gone)])
    }

    @Test func noteAddsANotice() {
        var queue = EditQueue()
        queue.note("bd-12: Taken by alice.")
        #expect(queue.notices.map(\.text) == ["bd-12: Taken by alice."])
    }

    @Test func backsOffAndRetries() {
        var queue = EditQueue()
        queue.add(makeEdit())
        var now = t0
        for delay in [30.0, 60, 120, 240, 480, 600, 600] {
            failOnce(&queue, now: now)
            #expect(queue.failure == "offline")
            #expect(queue.nextAttempt == now + delay)
            #expect(!queue.isDue(now: now + delay - 1))
            #expect(queue.isDue(now: now + delay))
            now += delay
        }
        #expect(queue.waiting.count == 1)
    }

    @Test func manyFailuresKeepTheLongestDelay() {
        var queue = EditQueue()
        queue.add(makeEdit())
        for _ in 0..<200 { failOnce(&queue) }
        #expect(queue.nextAttempt == t0 + 600)
    }

    @Test func addingAfterAFailureIsDueAtOnceButKeepsTheCount() {
        var queue = EditQueue()
        queue.add(makeEdit("bd-1"))
        failOnce(&queue)
        queue.add(makeEdit("bd-2"))
        #expect(queue.isDue(now: t0))
        #expect(queue.failure == "offline")
        failOnce(&queue)
        #expect(queue.nextAttempt == t0 + 60)
    }

    @Test func retryNowIsDueAtOnceButKeepsTheCount() {
        var queue = EditQueue()
        queue.add(makeEdit())
        failOnce(&queue)
        queue.retryNow()
        #expect(queue.isDue(now: t0))
        failOnce(&queue)
        #expect(queue.nextAttempt == t0 + 60)
    }

    @Test func successResetsFailureAndCount() {
        var queue = EditQueue()
        let first = makeEdit()
        queue.add(first)
        failOnce(&queue)
        failOnce(&queue)
        _ = queue.beginSend()
        queue.finish(report([(first, .saved)]), now: t0)
        #expect(queue.failure == nil)
        #expect(queue.nextAttempt == nil)

        queue.add(makeEdit())
        failOnce(&queue)
        #expect(queue.nextAttempt == t0 + 30)
    }

    @Test func editAddedDuringASendBecomesDueAfterIt() {
        var queue = EditQueue()
        let first = makeEdit("bd-1"), second = makeEdit("bd-2")
        queue.add(first)
        _ = queue.beginSend()
        queue.add(second)
        queue.finish(report([(first, .saved)]), now: t0)
        #expect(queue.waiting.map(\.edit) == [second])
        #expect(queue.isDue(now: t0))
    }

    @Test func editAddedDuringAFailedSendWaitsForTheRetry() {
        var queue = EditQueue()
        queue.add(makeEdit("bd-1"))
        _ = queue.beginSend()
        queue.add(makeEdit("bd-2"))
        queue.finish(report(stop: .retryLater("offline")), now: t0)
        #expect(queue.waiting.count == 2)
        #expect(!queue.isDue(now: t0))
        #expect(queue.isDue(now: t0 + 30))
    }

    @Test func outcomesForEditsNotInFlightAreIgnored() {
        var queue = EditQueue()
        let first = makeEdit("bd-1"), second = makeEdit("bd-2")
        queue.add(first)
        _ = queue.beginSend()
        queue.add(second)
        queue.finish(report([(second, .saved), (makeEdit("bd-3"), .dropped(.gone))]), now: t0)
        #expect(queue.waiting.map(\.edit) == [first, second])
        #expect(queue.saved.isEmpty)
        #expect(queue.notices.isEmpty)
    }

    @Test func attemptedCommitSurvivesAFailureAndARelaunch() throws {
        let dir = try TemporaryDirectory()
        let store = PendingEditsStore(projectDir: dir.url)
        var queue = EditQueue()
        let first = makeEdit("bd-1"), second = makeEdit("bd-2")
        queue.add(first)
        _ = queue.beginSend()
        queue.add(second)
        queue.willPush([first.id], commit: "abc")
        #expect(queue.waiting.map(\.attemptedCommit) == ["abc", nil])
        queue.finish(report(stop: .retryLater("timed out")), now: t0)
        #expect(queue.waiting.map(\.attemptedCommit) == ["abc", nil])

        try store.save(queue.stored)
        let relaunched = EditQueue(try store.load())
        #expect(relaunched.waiting == queue.waiting)
        #expect(relaunched.isDue(now: t0))
    }

    /// Quit between the push and the sync after it: the edit is shown and waits for a sync, but there is nothing to send.
    @Test func aSavedEditSurvivesARelaunch() throws {
        let dir = try TemporaryDirectory()
        let store = PendingEditsStore(projectDir: dir.url)
        var queue = EditQueue()
        let edit = makeEdit()
        queue.add(edit)
        _ = queue.beginSend()
        queue.finish(report([(edit, .saved)]), now: t0)

        try store.save(queue.stored)
        var relaunched = EditQueue(try store.load())
        #expect(relaunched.saved == [edit] && relaunched.overlay == [edit])
        #expect(!relaunched.isDue(now: t0) && relaunched.beginSend().isEmpty)
        relaunched.dropAll(.noWriteAccess)
        #expect(relaunched.saved == [edit] && relaunched.notices.isEmpty)
        relaunched.synced([edit.id])
        #expect(relaunched.stored.isEmpty)
    }

    @Test func readOnlyDropsEverythingLeftWithOneNotice() {
        var queue = EditQueue()
        let saved = makeEdit("bd-1"), left = makeEdit("bd-2"), added = makeEdit("bd-3")
        queue.add(makeEdit("bd-0"))
        failOnce(&queue)
        queue.discard()
        queue.add(saved)
        queue.add(left)
        _ = queue.beginSend()
        queue.add(added)
        queue.finish(report([(saved, .saved)], stop: .readOnly(.noWriteAccess)), now: t0)

        #expect(queue.waiting.isEmpty)
        #expect(queue.saved == [saved])
        #expect(queue.notices.map(\.text) == [EditMessages.droppedAll([left, added], .noWriteAccess)])
        #expect(queue.failure == nil)
        #expect(queue.nextAttempt == nil)
        #expect(!queue.isSending)
    }

    @Test func readOnlyWithNothingLeftAddsNoNotice() {
        var queue = EditQueue()
        let edit = makeEdit()
        queue.add(edit)
        _ = queue.beginSend()
        queue.finish(report([(edit, .saved)], stop: .readOnly(.noWriteAccess)), now: t0)
        #expect(queue.notices.isEmpty)
        queue.dropAll(.noWriteAccess)
        #expect(queue.notices.isEmpty)
    }

    @Test func dropAllDropsEverythingAndClearsTheFailure() {
        var queue = EditQueue()
        let first = makeEdit("bd-1"), second = makeEdit("bd-2")
        queue.add(first)
        queue.add(second)
        failOnce(&queue)
        queue.dropAll(.bdUnavailable("missing"))

        #expect(queue.waiting.isEmpty)
        #expect(queue.notices.map(\.text) == [EditMessages.droppedAll([first, second], .bdUnavailable("missing"))])
        #expect(queue.failure == nil)
        #expect(queue.nextAttempt == nil)
        queue.add(makeEdit())
        failOnce(&queue)
        #expect(queue.nextAttempt == t0 + 30)
    }

    /// A queue whose first edit is being sent while the project turns out read-only.
    private func droppedDuringASend() -> (queue: EditQueue, sent: IssueEdit, later: IssueEdit) {
        var queue = EditQueue()
        let sent = makeEdit("bd-1"), later = makeEdit("bd-2")
        queue.add(sent)
        _ = queue.beginSend()
        queue.add(later)
        queue.dropAll(.noWriteAccess)
        return (queue, sent, later)
    }

    @Test func dropAllSparesEditsInFlight() {
        var (queue, sent, later) = droppedDuringASend()
        #expect(queue.waiting.map(\.edit) == [sent])
        #expect(queue.notices.map(\.text) == [EditMessages.droppedAll([later], .noWriteAccess)])
        #expect(queue.isSending)
        #expect(queue.beginSend().isEmpty)
        queue.dropAll(.noWriteAccess)
        #expect(queue.notices.count == 1)
    }

    @Test func anEditSavedAfterDropAllIsSaved() {
        var (queue, sent, _) = droppedDuringASend()
        queue.finish(report([(sent, .saved)]), now: t0)
        #expect(queue.saved == [sent])
        #expect(queue.waiting.isEmpty)
        #expect(queue.notices.count == 1) // only the one about the edit that was not in flight
    }

    @Test func anEditDroppedAfterDropAllGetsOneNotice() {
        var (queue, sent, _) = droppedDuringASend()
        queue.finish(report([(sent, .dropped(.gone))]), now: t0)
        #expect(queue.waiting.isEmpty)
        #expect(queue.saved.isEmpty)
        #expect(queue.notices.count == 2)
        #expect(queue.notices.last?.text == EditMessages.dropped(sent, .gone))
    }

    @Test func anEditLeftByTheSendIsDroppedByTheNextDropAll() {
        var (queue, sent, _) = droppedDuringASend()
        queue.finish(report(stop: .retryLater("offline")), now: t0)
        #expect(queue.waiting.map(\.edit) == [sent])
        queue.dropAll(.noWriteAccess)
        #expect(queue.waiting.isEmpty)
        #expect(queue.notices.count == 2)
        #expect(queue.notices.last?.text == EditMessages.droppedAll([sent], .noWriteAccess))
        #expect(queue.failure == nil)
    }

    @Test func aFailureWithNothingLeftToRetryIsNotKept() {
        var queue = EditQueue()
        let edit = makeEdit()
        queue.add(edit)
        _ = queue.beginSend()
        queue.finish(report([(edit, .saved)], stop: .retryLater("offline")), now: t0)
        #expect(queue.failure == nil)
        #expect(queue.nextAttempt == nil)
    }

    @Test func discardDropsWaitingEditsSilently() {
        var queue = EditQueue()
        queue.add(makeEdit())
        failOnce(&queue)
        queue.discard()
        #expect(queue.waiting.isEmpty)
        #expect(queue.notices.isEmpty)
        #expect(queue.failure == nil)
        #expect(queue.nextAttempt == nil)
        queue.add(makeEdit())
        failOnce(&queue)
        #expect(queue.nextAttempt == t0 + 30)
    }

    @Test(arguments: [EditOutcome.saved, nil])
    func discardKeepsEditsInFlight(outcome: EditOutcome?) {
        var queue = EditQueue()
        let sent = makeEdit("bd-1")
        queue.add(sent)
        _ = queue.beginSend()
        queue.add(makeEdit("bd-2"))
        queue.discard()
        #expect(queue.waiting.map(\.edit) == [sent])
        #expect(queue.isSending)

        if let outcome {
            queue.finish(report([(sent, outcome)]), now: t0)
            #expect(queue.saved == [sent])
            #expect(queue.waiting.isEmpty)
        } else {
            queue.finish(report(stop: .retryLater("offline")), now: t0)
            #expect(queue.waiting.map(\.edit) == [sent])
            #expect(queue.nextAttempt == t0 + 30)
        }
    }
}

extension EditQueueTests {
    @Test func sidebarMarkSaysWhatTheProjectHasToShow() {
        var queue = EditQueue()
        #expect(EditMessages.sidebarMark(for: queue) == nil)
        queue.add(makeEdit("bd-1"))
        #expect(EditMessages.sidebarMark(for: queue) == nil, "on its way")

        _ = queue.beginSend()
        queue.finish(report(stop: .retryLater("Network error.\nssh: connect to host …")), now: t0)
        #expect(EditMessages.sidebarMark(for: queue) == "1 change is not sent yet. Network error.")
        queue.add(makeEdit("bd-2"))
        queue.note("bd-3: Taken by alice.")
        #expect(EditMessages.sidebarMark(for: queue) == """
            2 changes are not sent yet. Network error.
            1 message about your changes
            """)

        // Also while they are being sent again: whether it works is not known yet.
        let sent = queue.beginSend().map(\.edit)
        #expect(EditMessages.sidebarMark(for: queue)?.hasPrefix("2 changes are not sent yet.") == true)
        queue.finish(report([(sent[0], .saved), (sent[1], .dropped(.gone))]), now: t0)
        #expect(EditMessages.sidebarMark(for: queue) == "2 messages about your changes")

        queue.notices.map(\.id).forEach { queue.dismissNotice($0) }
        #expect(EditMessages.sidebarMark(for: queue) == nil)
    }

    @Suite struct Store {
        private let dir: TemporaryDirectory
        let store: PendingEditsStore

        init() throws {
            dir = try TemporaryDirectory()
            store = PendingEditsStore(projectDir: dir.url)
        }

        private var file: URL { dir.url.appending(path: "pending-edits.json") }
        private var aside: URL { dir.url.appending(path: "pending-edits.unreadable.json") }

        private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        private func mode() throws -> Int? {
            (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
        }

        @Test func roundTripsEveryActionAndReason() throws {
            let actions: [EditAction] = [.priority(0), .type("bug"), .status("closed"), .assignee("O'Brien \"Ü\" 🚀"),
                                         .assignee(nil), .addLabel("-x y"), .removeLabel("z")]
            let reasons: Set<ConfirmationReason> = [.inProgressUnder("bd-2"), .openBlocker("bd-3"), .openChild("bd-4")]
            var edits = actions.map { PendingEdit(edit: makeEdit("bd-1", $0, confirmed: reasons)) }
            edits[1].attemptedCommit = "abc"
            let stored = StoredEdits(waiting: edits, saved: [makeEdit("bd-2")])
            try store.save(stored)
            #expect(try store.load() == stored)
            // What versions of the app read that know nothing of saved edits.
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            #expect(json?["version"] as? Int == 1)
            #expect((json?["edits"] as? [Any])?.count == actions.count)
        }

        @Test func readsAFileWithoutSavedEdits() throws {
            let edit = PendingEdit(edit: makeEdit())
            let edits = String(decoding: try JSONEncoder().encode([edit]), as: UTF8.self)
            try Data(#"{"version":1,"edits":\#(edits)}"#.utf8).write(to: file)
            #expect(try store.load() == StoredEdits(waiting: [edit]))
        }

        @Test func onlyTheUserCanReadTheFile() throws {
            try store.save(StoredEdits(waiting: [PendingEdit(edit: makeEdit())]))
            #expect(try mode() == 0o600)
            try store.save(StoredEdits(waiting: [PendingEdit(edit: makeEdit())]))
            #expect(try mode() == 0o600)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path) == ["pending-edits.json"])
        }

        @Test func savingNothingRemovesTheFile() throws {
            try store.save(StoredEdits())
            for stored in [StoredEdits(waiting: [PendingEdit(edit: makeEdit())]), StoredEdits(saved: [makeEdit()])] {
                try store.save(stored)
                #expect(exists(file))
                try store.save(StoredEdits())
                #expect(!exists(file))
            }
            #expect(try store.load().isEmpty)
        }

        @Test func anEmptyListIsNoError() throws {
            try Data(#"{"version":1,"edits":[]}"#.utf8).write(to: file)
            #expect(try store.load().isEmpty)
            #expect(!exists(aside))
        }

        @Test func missingFileIsEmpty() throws {
            #expect(try store.load().isEmpty)
            #expect(!exists(aside))
        }

        @Test func failedSaveThrows() {
            let missing = PendingEditsStore(projectDir: dir.url.appending(path: "gone"))
            #expect(throws: (any Error).self) { try missing.save(StoredEdits(waiting: [PendingEdit(edit: makeEdit())])) }
        }

        @Test(arguments: ["{", "", #"{"version":2,"edits":[]}"#, #"{"version":1,"edits":[{}]}"#])
        func setsUnreadableFilesAside(content: String) throws {
            try Data("older".utf8).write(to: aside)
            try Data(content.utf8).write(to: file)
            let error = #expect(throws: UnreadableEditsFile.self) { try store.load() }
            #expect(error?.keptAs.path == aside.path)
            #expect(!exists(file))
            #expect(try String(contentsOf: aside, encoding: .utf8) == content)
            #expect(try store.load().isEmpty)
        }

        @Test func setsAFileItMayNotReadAside() throws {
            try store.save(StoredEdits(waiting: [PendingEdit(edit: makeEdit())]))
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            #expect(throws: UnreadableEditsFile.self) { try store.load() }
            #expect(!exists(file))
            #expect(exists(aside))
        }
    }

    @Suite struct Names {
        @Test(arguments: [
            ("  alice \n", "alice"),
            ("O'Brien \"Ünal\"", "O'Brien \"Ünal\""),
            ("Dev 👩‍💻", "Dev 👩‍💻"),
            (String(repeating: "a", count: 100), String(repeating: "a", count: 100)),
        ])
        func accepts(raw: String, name: String) {
            #expect(ActorName.normalized(raw) == name)
        }

        @Test(arguments: ["", "  ", "a\nb", "a\tb", "a\u{0}b", "a\u{2028}b", String(repeating: "a", count: 101)])
        func refuses(raw: String) {
            #expect(ActorName.normalized(raw) == nil)
        }

        private let data = BeadsData(
            commit: "c", schemaVersion: 74,
            issues: [("carol", "bob"), ("bob", nil), ("alice", "alice"), ("a\nb", " dan ")].enumerated().map {
                Issue(id: "bd-\($0.offset)", title: "T", status: "open", priority: 2, issueType: "task",
                      assignee: $0.element.1, createdBy: $0.element.0)
            },
            dependencies: [], labels: [], customStatuses: [])

        @Test func listsUsableNamesByUseThenAlphabet() {
            #expect(ActorName.namesInUse(data) == ["alice", "bob", "carol"])
        }

        @Test func usesTheCandidateOnlyIfTheProjectKnowsIt() {
            #expect(ActorName.automatic(candidate: " bob ", in: data) == "bob")
            #expect(ActorName.automatic(candidate: "Bob", in: data) == nil)
            #expect(ActorName.automatic(candidate: "erin", in: data) == nil)
            #expect(ActorName.automatic(candidate: nil, in: data) == nil)
        }

        /// Runs `gitGlobal` against a private home with the given `.gitconfig`.
        private func gitName(config: String?) async throws -> String? {
            let dir = try TemporaryDirectory()
            if let config { try Data(config.utf8).write(to: dir.url.appending(path: ".gitconfig")) }
            let env = ToolEnvironment(paths: AppPaths(root: dir.url, sshControlDir: dir.url),
                                      doltExecutable: URL(filePath: "/usr/bin/false"))
            return await ActorName.gitGlobal(env: env, home: dir.url)
        }

        @Test func readsTheGlobalGitName() async throws {
            #expect(try await gitName(config: "[user]\n\tname = O'Brien Ünal 🚀\n") == "O'Brien Ünal 🚀")
        }

        @Test func followsIncludesInTheGlobalConfig() async throws {
            let dir = try TemporaryDirectory()
            let included = dir.url.appending(path: "name")
            try Data("[user]\n\tname = alice\n".utf8).write(to: included)
            #expect(try await gitName(config: "[include]\n\tpath = \(included.path)\n") == "alice")
        }

        @Test(arguments: [nil, "[user]\n\temail = a@example.com\n", "[user\n"])
        func hasNoGitNameWithoutOne(config: String?) async throws {
            #expect(try await gitName(config: config) == nil)
        }
    }
}

/// A directory removed when the test that owns it ends.
private final class TemporaryDirectory: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "edit-queue-\(UUID().uuidString)",
                                                              directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
