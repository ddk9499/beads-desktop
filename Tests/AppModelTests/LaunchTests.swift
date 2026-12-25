import BeadsKit
import Foundation
import Testing

/// Starting the app: what it finds on disk, the self-check of its tools, and the timer.
@MainActor
struct LaunchTests {
    @Test func theLastSnapshotIsShownWhileTheProjectSyncs() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.remote.syncGate = Gate()

        try await app.relaunch().finished()
        try await until("the sync runs") { app.remote.events == [.syncBegan] }
        #expect(app.shown("a")?.status == "open")
        #expect(app.model.state(of: app.id).isSyncing)
        #expect(app.model.toolWarning == nil)
        try await until("the app asks to notify") { app.notifier.hasAskedForPermission }
    }

    @Test func aClickOnANotificationOpensItsIssue() throws {
        let app = try TestApp(beads(issue("a")))
        // Before the start: the click may be what launched the app.
        app.notifier.onOpen?(app.id, "a")
        #expect(app.model.focusRequest == AppModel.FocusRequest(project: app.id, issue: "a"))
    }

    @Test func theRemoteIsCheckedAsOftenAsTheSettingsSay() async throws {
        let app = try TestApp(beads(issue("a")))
        app.defaults.set(60.0, forKey: SettingsKeys.pollSeconds)
        try await app.launch()
        app.remote.data = try beads(issue("a", status: "closed"))

        for _ in 1...3 { try await app.clock.endPause(of: 15) }
        try await aMoment()
        #expect(app.remote.events.isEmpty, "Only 45 of the 60 seconds have passed")
        try await app.clock.endPause(of: 15)
        try await until("the change arrives") { app.notifier.posted.map(\.issue.id) == ["a"] && app.isIdle }
        #expect(app.remote.events == [.syncBegan, .syncEnded])
    }

    // MARK: - Edits from the last run

    @Test func storedEditsAreShownAndSent() async throws {
        let app = try await appWithAStoredEdit()
        let gate = Gate()
        app.remote.sendGate = gate
        try await app.relaunch().finished()
        try await until("the board shows the edit") { app.shown("a")?.priority == 0 }

        gate.open()
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
        #expect(!app.hasStoredEdits)
        #expect(app.notices.isEmpty)
    }

    /// The commit of a push is stored before the push starts. Without it the app would take its own value for one
    /// that is still to be sent.
    @Test func aPushThatArrivedBeforeTheAppWasQuitIsNotRepeated() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.remote.pushedGate = Gate()
        try await app.edit("a", .priority(0)).finished()
        try await until("the push arrives") { app.remote.events.last == .pushed }
        app.remote.data = try beads(issue("a", priority: 3))

        app.remote.pushedGate = nil
        app.relaunch()
        try await app.settle()
        #expect(app.notices.isEmpty)
        #expect(app.shown("a")?.priority == 3)
        #expect(app.remote.data.issues[0].priority == 3)
    }

    /// The push has arrived, but the last snapshot is from before it.
    @Test func whatTheUserDidBeforeTheAppWasQuitIsNoNews() async throws {
        let app = try TestApp(beads(issue("a"), issue("b")))
        try await app.launch()
        app.remote.syncGate = Gate()
        try await app.edit("a", .status("closed")).finished()
        try await until("the sync after the push runs") { app.remote.events.last == .syncBegan }
        #expect(app.hasStoredEdits)
        app.remote.data = try beads(issue("a", status: "closed"), issue("b", status: "closed"))
        app.remote.forgetEvents()

        let gate = Gate()
        app.remote.syncGate = gate
        try await app.relaunch().finished()
        try await until("the board shows the edit") { app.shown("a")?.status == "closed" }
        #expect(app.shown("b")?.status == "open")
        #expect(app.queue.pendingIssueIDs.isEmpty)

        gate.open()
        try await app.settle()
        try await until("the change by somebody else is news") { !app.notifier.posted.isEmpty }
        #expect(app.notifier.posted.map(\.issue.id) == ["b"])
        #expect(app.model.recentChanges[app.id]?.keys.sorted() == ["b"])
        #expect(app.remote.events == [.syncBegan, .syncEnded])
        #expect(!app.hasStoredEdits)
        #expect(app.notices.isEmpty)
    }

    /// An edit may only be forgotten on disk when the snapshot that contains it is the one the next start shows.
    @Test func quittingWhileASyncIsTakenOverMakesNoNewsEither() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.boards.gates[0] = Gate()
        try await app.edit("a", .status("closed")).finished()
        try await until("the new snapshot replaces the edit") { app.remote.events.last == .syncEnded && app.queue.overlay.isEmpty }

        app.boards.gates = [:]
        app.relaunch()
        try await app.settle()
        #expect(app.shown("a")?.status == "closed")
        #expect(app.notifier.posted.isEmpty)
        #expect(app.model.recentChanges[app.id] == nil)
    }

    @Test func unreadableEditsAreKeptAndReported() async throws {
        let app = try await appWithAStoredEdit()
        try Data("junk".utf8).write(to: app.projectFolder.appending(path: "pending-edits.json"))

        try await app.relaunch().finished()
        #expect(app.queue.waiting.isEmpty)
        #expect(app.notices == ["Unsent changes from an earlier run could not be read. They were not sent. "
                                + "The file was kept as pending-edits.unreadable.json."])
        let kept = try Data(contentsOf: app.projectFolder.appending(path: "pending-edits.unreadable.json"))
        #expect(kept == Data("junk".utf8))
    }

    // MARK: - The check of bd

    /// After an update, for example, macOS checks the large binary before its first run, which can take too long.
    @Test func aPassingProblemOfBdCostsNothing() async throws {
        let app = try await appWithAStoredEdit()
        let slow = ProcessError.timedOut(executable: "bd", seconds: 30)
        app.tools.bdProblems = [slow, slow]
        app.tools.gitProblem = RemoteError.gitUnavailable

        let start = app.relaunch()
        // Neither the warning nor a sync waits for the next try.
        try await until("the problem of git is shown") { app.model.toolWarning != nil && app.tools.bdChecks == 1 }
        try await app.sync()
        #expect(app.model.editing(app.id, asking: app.dialogs).readOnlyText == "")
        #expect(app.queue.waiting.count == 1)

        try await app.clock.endPause(of: 2)
        try await app.clock.endPause(of: 10)
        try await start.finished()
        #expect(app.tools.bdChecks == 3)
        #expect(app.model.toolWarning == "\(RemoteError.gitUnavailable)")
        #expect(app.model.editing(app.id, asking: app.dialogs).isEditable)
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
        #expect(app.notices.isEmpty)
    }

    @Test func aLastingProblemOfBdDropsStoredEdits() async throws {
        let app = try await appWithAStoredEdit()
        app.tools.bdProblems = Array(repeating: BdError.failed("cannot run"), count: 3)

        let start = app.relaunch()
        try await app.clock.endPause(of: 2)
        try await app.clock.endPause(of: 10)
        try await start.finished()
        #expect(app.model.toolWarning == "Editing is off. cannot run")
        try await until("the edit is dropped") { app.queue.waiting.isEmpty }
        #expect(app.notices == ["1 change was not saved. Read-only: the bundled bd does not work. cannot run\n"
                                + "• a: priority P0"])
        #expect(!app.hasStoredEdits)
    }

    @Test func aMissingBdIsNotLookedForAgain() async throws {
        let app = try TestApp(beads(issue("a")))
        app.tools.bdProblems = [BdError.missing]
        try await app.launch()
        #expect(app.tools.bdChecks == 1)
        #expect(app.model.toolWarning == "Editing is off. The bundled bd is missing.")
        #expect(app.model.editing(app.id, asking: app.dialogs).readOnlyText
            == "Read-only: the bundled bd does not work. The bundled bd is missing.")
    }

    /// The remote was out of reach when "a" got priority 0, and the app is about to be started again.
    private func appWithAStoredEdit() async throws -> TestApp {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.remote.sendStop = .retryLater("offline")
        try await app.edit("a", .priority(0)).finished()
        try await until("the send fails") { app.queue.failure != nil && app.isIdle }
        #expect(app.hasStoredEdits)
        app.remote.sendStop = nil
        app.remote.forgetEvents()
        app.tools.forgetChecks()
        return app
    }
}
