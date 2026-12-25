import BeadsKit
import Foundation
import Testing

/// A removed project leaves nothing behind, whatever was going on.
@MainActor
struct RemovalTests {
    @Test func unsentEditsAreOnlyDiscardedAfterAQuestion() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.remote.sendStop = .retryLater("offline")
        try await app.edit("a", .priority(0)).finished()
        try await until("the send fails") { app.queue.failure != nil && app.isIdle }

        let cancelled = app.removal()
        let question = try await app.dialogs.nextQuestion()
        #expect(question.confirmation == ["Remove o/r and discard 1 unsent change?",
                                          "What was not sent yet exists only on this Mac.", "Remove"])
        app.dialogs.answer(question.id, with: nil)
        try await cancelled.finished()
        #expect(app.model.projects.map(\.id) == [app.id])
        #expect(app.queue.waiting.count == 1)

        let confirmed = app.removal()
        app.dialogs.answer(try await app.dialogs.nextQuestion().id, with: "Remove")
        try await confirmed.finished()
        try await until("the folder is deleted") { !app.hasFolder }
        try await app.relaunch().finished()
        #expect(app.model.setupError == nil)
        #expect(app.model.projects.isEmpty)
    }

    @Test func aRunningSyncIsStoppedBeforeTheFolderIsDeleted() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        let gate = Gate()
        app.remote.syncGate = gate
        app.remote.data = try beads(issue("a", status: "closed"))
        app.model.startSync(app.id)
        try await until("the sync runs") { app.remote.events == [.syncBegan] }

        try await app.removal().finished()
        try await aMoment()
        #expect(app.hasFolder, "The sync still works in it")

        gate.open()
        try await until("the folder is deleted") { !app.hasFolder }
        #expect(app.remote.events == [.syncBegan, .syncCancelled, .folderRemoved])
        #expect(app.notifier.posted.isEmpty)
        expectNoTrace(in: app)
    }

    @Test(arguments: [false, true])
    func aRunningSendIsStoppedBeforeTheFolderIsDeleted(whileASyncWaitsForIt: Bool) async throws {
        let app = try TestApp(beads(issue("a", status: "in_progress", assignee: "ann"), issue("b")))
        try await app.launch()
        let gate = Gate()
        app.remote.sendGate = gate
        try await app.edit("b", .priority(0)).finished()
        try await until("the send runs") { app.remote.events == [.sendBegan(edits: 1)] }
        if whileASyncWaitsForIt { app.model.startSync(app.id) }
        let unanswered = try app.edit("a", .status("closed"))
        _ = try await app.dialogs.nextQuestion()

        app.model.removeProject(app.id)
        // The window does this when the list of projects changes.
        app.dialogs.cancelAll(except: Set(app.model.projects.map(\.id)))
        try await unanswered.finished()
        try await aMoment()
        #expect(app.hasFolder, "The send still works in it")

        gate.open()
        try await until("the folder is deleted") { !app.hasFolder }
        #expect(app.remote.events == [.sendBegan(edits: 1), .sendCancelled, .folderRemoved])
        expectNoTrace(in: app)
    }

    private func expectNoTrace(in app: TestApp) {
        #expect(app.model.projects.isEmpty)
        #expect(app.model.states[app.id] == nil)
        #expect(app.model.edits[app.id] == nil)
        #expect(app.model.recentChanges[app.id] == nil)
        #expect(app.isIdle)
    }
}

private extension TestApp {
    /// The user removes the project; it is over after the answer to a question, if there is one.
    func removal() -> Job {
        Job("the removal") { [model, id, dialogs] in await model.removeProject(id, asking: dialogs) }
    }

    var hasFolder: Bool { FileManager.default.fileExists(atPath: projectFolder.path) }
}
