import BeadsKit
import Foundation
import Testing

/// The way of an edit: from the click to the remote, and back with the next sync.
@MainActor
struct SendingTests {
    @Test func anEditShowsAtOnceAndIsSentInTheBackground() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        let gate = Gate()
        app.remote.sendGate = gate

        try await app.edit("a", .priority(0)).finished()
        try await until("the board shows the edit") { app.shown("a")?.priority == 0 }
        #expect(app.queue.pendingIssueIDs == ["a"])
        #expect(app.hasStoredEdits)
        #expect(app.remote.data.issues[0].priority == 2)

        gate.open()
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
        #expect(app.shown("a")?.priority == 0)
        #expect(!app.hasStoredEdits)
        #expect(app.remote.events == [.sendBegan(edits: 1), .pushed, .sendEnded, .syncBegan, .syncEnded])
    }

    /// A sync that looks at the remote while a push lands could find an edit that doesn't count as saved yet.
    @Test func anEditMadeDuringASyncIsSentAfterIt() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        let gate = Gate()
        app.remote.syncGate = gate
        app.model.startSync(app.id)
        try await until("the sync runs") { app.remote.events == [.syncBegan] }

        try await app.edit("a", .priority(0)).finished()
        try await until("the board shows the edit") { app.shown("a")?.priority == 0 }
        try await aMoment()
        #expect(app.remote.events == [.syncBegan])

        gate.open()
        try await app.settle()
        #expect(app.remote.events == [.syncBegan, .syncEnded,
                                      .sendBegan(edits: 1), .pushed, .sendEnded, .syncBegan, .syncEnded])
    }

    @Test func aSyncAndAnEditDuringASendWaitForIt() async throws {
        let app = try TestApp(beads(issue("a"), issue("b")))
        try await app.launch()
        let gate = Gate()
        app.remote.sendGate = gate
        try await app.edit("a", .priority(0)).finished()
        try await until("the send runs") { app.remote.events == [.sendBegan(edits: 1)] }

        app.model.startSync(app.id)
        app.model.startSync(app.id)
        #expect(app.model.state(of: app.id).isSyncing)
        try await app.edit("b", .priority(1)).finished()
        try await aMoment()
        #expect(app.remote.events == [.sendBegan(edits: 1)])

        gate.open()
        try await app.settle()
        // Both requests got the same sync, and the second edit was sent after it.
        #expect(app.remote.events == [.sendBegan(edits: 1), .pushed, .sendEnded, .syncBegan, .syncEnded,
                                      .sendBegan(edits: 1), .pushed, .sendEnded, .syncBegan, .syncEnded])
        #expect(!app.model.state(of: app.id).isSyncing)
        #expect(app.shown("a")?.priority == 0)
        #expect(app.shown("b")?.priority == 1)
    }

    // MARK: - News

    @Test func whatTheUserDidIsNoNews() async throws {
        let app = try TestApp(beads(issue("a"), issue("b"), blockers: ["b": "a"]))
        try await app.launch()
        #expect(app.model.state(of: app.id).board?.columns["b"] == .blocked)

        try await app.edit("a", .status("closed")).finished()
        try await app.settle()
        #expect(app.model.state(of: app.id).board?.columns["b"] == .ready)
        #expect(app.notifier.posted.isEmpty)
        #expect(app.model.recentChanges[app.id] == nil)
    }

    @Test func whatOthersDidIsNewsNextToAnOwnEdit() async throws {
        let app = try TestApp(beads(issue("a"), issue("b")))
        try await app.launch()
        let gate = Gate()
        app.remote.pushedGate = gate
        try await app.edit("a", .status("closed")).finished()
        try await until("the push arrives") { app.remote.events.last == .pushed }
        app.remote.data = try beads(issue("a", status: "closed"), issue("b", status: "closed"))

        gate.open()
        try await app.settle()
        #expect(app.notifier.posted.map(\.issue.id) == ["b"])
        #expect(app.model.recentChanges[app.id]?.keys.sorted() == ["b"])
    }

    // MARK: - What can go wrong

    @Test func aValueThatSomebodyChangedFirstIsKept() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.remote.data = try beads(issue("a", priority: 0))

        try await app.edit("a", .priority(3)).finished()
        try await until("the board shows the other value") { app.shown("a")?.priority == 0 && app.isIdle }
        #expect(app.notices == ["a: priority is now P0 (changed by someone else). Your change was not applied."])
        #expect(app.remote.data.issues[0].priority == 0)
    }

    /// Without the repeated sync the edit would wait for one forever, and in manual mode nothing else starts it.
    @Test func aFailedSyncAfterASendIsRepeatedInManualModeToo() async throws {
        let app = try TestApp(beads(issue("a")))
        app.defaults.set(0.0, forKey: SettingsKeys.pollSeconds)
        try await app.launch()
        app.remote.syncProblem = RemoteError.noBeadsData
        try await app.edit("a", .priority(0)).finished()
        try await until("the board shows the edit") { app.shown("a")?.priority == 0 }
        try await until("the sync fails") { app.model.state(of: app.id).error != nil && app.isIdle }
        #expect(app.queue.saved.count == 1)
        #expect(app.shown("a")?.priority == 0)

        app.remote.syncProblem = nil
        app.remote.forgetEvents()
        app.model.appDidBecomeActive()
        #expect(app.isIdle, "Too early after the failure")
        app.clock.advance(by: 30)
        try await app.clock.endPause(of: 15)
        try await app.settle()
        #expect(app.remote.events == [.syncBegan, .syncEnded])

        // From here on manual means manual again.
        app.clock.advance(by: 3600)
        try await app.clock.endPause(of: 15)
        try await aMoment()
        #expect(app.remote.events == [.syncBegan, .syncEnded])
    }

    @Test func anEditThatCouldNotBeSentIsSentAgainAfterAPause() async throws {
        let app = try await appWithAFailedSend()
        #expect(app.hasStoredEdits)

        try await app.clock.endPause(of: 15)
        try await aMoment()
        #expect(app.remote.events == [.sendBegan(edits: 1), .sendEnded], "Too early after the failure")

        try await app.clock.endPause(of: 15)
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
        #expect(app.queue.failure == nil)
    }

    @Test func retrySendsAtOnce() async throws {
        let app = try await appWithAFailedSend()
        app.model.retryEdits(app.id)
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
    }

    @Test func comingToTheFrontSendsWhatWaits() async throws {
        let app = try await appWithAFailedSend()
        app.model.appDidBecomeActive()
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
    }

    @Test func discardTakesTheEditBackAndLooksAtTheRemote() async throws {
        let app = try await appWithAFailedSend()
        app.remote.forgetEvents()

        app.model.discardEdits(app.id)
        #expect(app.queue.waiting.isEmpty)
        #expect(app.queue.failure == nil)
        #expect(!app.hasStoredEdits)
        try await until("the old value is back") { app.shown("a")?.priority == 2 }
        try await until("the project is synced") { app.remote.events == [.syncBegan, .syncEnded] && app.isIdle }
    }

    /// The push that seemed to fail may have arrived after that sync looked at the remote.
    @Test func discardDuringASyncIsFollowedByAnotherOne() async throws {
        let app = try await appWithAFailedSend()
        app.remote.forgetEvents()
        let gate = Gate()
        app.remote.syncGate = gate
        app.model.startSync(app.id)
        try await until("the sync runs") { app.remote.events == [.syncBegan] }

        app.model.discardEdits(app.id)
        gate.open()
        try await until("a second sync has run") {
            app.remote.events == [.syncBegan, .syncEnded, .syncBegan, .syncEnded] && app.isIdle
        }
    }

    @Test func aFullOrLockedDiskIsReportedOnceAndTheEditIsStillSent() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: app.projectFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: app.projectFolder.path) }

        try await app.edit("a", .priority(0)).finished()
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
        #expect(app.notices.count == 1)
        #expect(app.notices.first?.hasPrefix("Unsent changes can't be stored on this Mac") == true)
    }

    /// Once it is on the remote, nothing is lost by quitting.
    @Test func aFullDiskIsNoNewsAfterTheEditWasSent() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: app.projectFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: app.projectFolder.path) }
        let gate = Gate()
        app.remote.pushedGate = gate
        try await app.edit("a", .priority(0)).finished()
        try await until("the push arrives") { app.remote.events.last == .pushed }
        app.queue.notices.forEach { app.model.dismissNotice($0.id, in: app.id) }

        gate.open()
        try await app.settle()
        #expect(app.notices.isEmpty)
    }

    /// The discarded edit is still in the file and would be sent after the next start: not something to be silent about.
    @Test func anEditThatCannotBeRemovedFromTheDiskIsReported() async throws {
        let app = try await appWithAFailedSend()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: app.projectFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: app.projectFolder.path) }
        app.model.discardEdits(app.id)
        #expect(app.hasStoredEdits)
        #expect(app.notices.count == 1)
    }

    @Test func aBoardThatIsReadyLateDoesNotReplaceANewerOne() async throws {
        let app = try TestApp(beads(issue("a"), issue("b")))
        try await app.launch()
        app.remote.sendGate = Gate()
        let slowBoard = Gate()
        app.boards.gates[1] = slowBoard

        try await app.edit("a", .priority(0)).finished()
        try await app.edit("b", .priority(1)).finished()
        try await until("the board shows both edits") {
            app.shown("a")?.priority == 0 && app.shown("b")?.priority == 1
        }
        slowBoard.open()
        try await aMoment()
        #expect(app.shown("b")?.priority == 1)
    }

    // MARK: - Read-only projects

    @Test func aKeyWithoutWriteAccessMakesTheProjectReadOnly() async throws {
        let app = try TestApp(beads(issue("a"), issue("b")))
        try await app.launch()
        let gate = Gate()
        app.remote.sendGate = gate
        app.remote.sendStop = .readOnly(.noWriteAccess)
        try await app.edit("a", .priority(0)).finished()
        try await app.edit("b", .priority(0)).finished()

        gate.open()
        try await until("the edits are dropped") { app.queue.waiting.isEmpty && app.isIdle }
        let reason = "Read-only: your SSH key has no write access to this repository."
        #expect(app.notices == ["2 changes were not saved. \(reason)\n• a: priority P0\n• b: priority P0"])
        #expect(!app.hasStoredEdits)
        let editing = app.model.editing(app.id, asking: app.dialogs)
        #expect(editing.readOnlyText == reason)
        #expect(editing.readOnlyHelp == nil)

        // From a menu that was already open.
        try await app.edit("a", .priority(0)).finished()
        #expect(app.queue.waiting.isEmpty)
        #expect(app.notices.last == "Your change to a was not saved. \(reason)")
    }

    @Test func anotherSchemaMakesTheProjectReadOnly() async throws {
        let app = try await appWithAFailedSend()
        app.remote.data = try beads(issue("a"), schema: 66)

        try await app.sync()
        let reason = "Read-only: this project uses beads schema 66, the app edits schema 74."
        #expect(app.notices == ["1 change was not saved. \(reason)\n• a: priority P0"])
        #expect(app.queue.failure == nil)
        #expect(app.model.editing(app.id, asking: app.dialogs).readOnlyHelp != nil)
        try await until("the old value is back") { app.shown("a")?.priority == 2 }
    }

    /// The remote was out of reach when "a" got priority 0; now it is back. Nothing is synced on a timer.
    private func appWithAFailedSend() async throws -> TestApp {
        let app = try TestApp(beads(issue("a")))
        app.defaults.set(0.0, forKey: SettingsKeys.pollSeconds)
        try await app.launch()
        app.remote.sendStop = .retryLater("offline")
        try await app.edit("a", .priority(0)).finished()
        try await until("the send fails") { app.queue.failure == "offline" && app.isIdle }
        #expect(app.remote.events == [.sendBegan(edits: 1), .sendEnded])
        app.remote.sendStop = nil
        return app
    }
}
