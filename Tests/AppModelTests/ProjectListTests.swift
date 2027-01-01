import BeadsKit
import Foundation
import Testing

/// `projects.json` can't be written: the disk is full, for example. The app must not go on with a list that the next
/// start doesn't know.
@MainActor
struct ProjectListTests {
    private let problem = "The list of projects can't be saved on this Mac."

    @Test func aProjectThatCantBeSavedIsNotAdded() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.canSaveProjects = false
        await expectProblem { _ = try await app.model.addProject(address: "o/other", keyPath: nil) }
        #expect(app.model.projects.map(\.id) == [app.id])
        #expect(Array(app.model.edits.keys) == [app.id])

        app.canSaveProjects = true
        let added = try await app.model.addProject(address: "o/other", keyPath: nil)
        try await until("the new project is synced") { app.model.state(of: added.id).board != nil && app.isIdle }
        #expect(app.model.projects.map(\.id) == [app.id, added.id])
    }

    @Test func aProjectThatCantBeRemovedStaysAsItWas() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.remote.sendStop = .retryLater("offline")
        try await app.edit("a", .priority(0)).finished()
        try await until("the send fails") { app.queue.failure != nil && app.isIdle }
        app.remote.forgetEvents()

        app.canSaveProjects = false
        let removal = Job("the removal") { [model = app.model] in await model.removeProject(app.id, asking: app.dialogs) }
        app.dialogs.answer(try await app.dialogs.nextQuestion().id, with: "Remove")
        try await removal.finished()
        try await aMoment()
        #expect(app.model.projects.map(\.id) == [app.id])
        #expect(app.queue.waiting.count == 1)
        #expect(app.shown("a")?.priority == 0)
        #expect(app.remote.events.isEmpty, "Its folder is still needed")
        #expect(app.notices.count == 1 && app.notices.allSatisfy { $0.hasPrefix("o/r was not removed. \(problem)") })

        app.canSaveProjects = true
        app.model.removeProject(app.id)
        try await until("the folder is deleted") { app.remote.events == [.folderRemoved] }
        #expect(app.model.projects.isEmpty)
    }

    @Test func anOrderThatCantBeSavedIsNotUsed() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        let other = try await app.model.addProject(address: "o/other", keyPath: nil)
        try await until("the new project is synced") { app.model.state(of: other.id).board != nil && app.isIdle }

        app.canSaveProjects = false
        app.model.moveProjects(from: [0], to: 2)
        #expect(app.model.projects.map(\.id) == [app.id, other.id])
        #expect(app.notices.count == 1 && app.notices.allSatisfy { $0.hasPrefix("o/r was not moved. \(problem)") })
        #expect(app.model.edits[other.id]?.notices.isEmpty == true)

        app.canSaveProjects = true
        app.model.moveProjects(from: [0], to: 2)
        #expect(app.model.projects.map(\.id) == [other.id, app.id])
    }

    @Test func aKeyThatCantBeSavedIsNotUsed() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.canSaveProjects = false
        await expectProblem { try app.model.changeKey(of: app.id, to: "/keys/work") }
        // The same from the sheet that adds a repository.
        await expectProblem { _ = try await app.model.addProject(address: "o/r", keyPath: "/keys/work") }
        try await aMoment()
        #expect(app.model.project(app.id)?.identity == SSHIdentity(privateKeyPath: nil))
        #expect(app.remote.events.isEmpty)
    }

    @Test func aNameThatCantBeSavedIsNotUsed() async throws {
        let app = try TestApp(beads(issue("a", assignee: "ann")), name: nil)
        try await app.launch()
        app.canSaveProjects = false
        let edit = try app.edit("a", .priority(0))
        app.dialogs.answer(try await app.dialogs.nextQuestion().id, with: "ann")
        try await edit.finished()
        #expect(app.model.project(app.id)?.actorName == nil)
        #expect(app.defaults.string(forKey: SettingsKeys.lastActorName) == nil)
        #expect(app.queue.waiting.isEmpty)
        #expect(app.notices.count == 1 && app.notices.allSatisfy { $0.hasPrefix("Your name was not changed. \(problem)") })
    }

    /// The next start shows the snapshot that the list on disk names. Without the edits it would take them for somebody
    /// else's when the newer one arrives.
    @Test func savedEditsAreKeptUntilTheirSnapshotIsInTheList() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.canSaveProjects = false
        try await app.edit("a", .status("closed")).finished()
        try await until("the edit is pushed and the sync over") { app.remote.events.last == .syncEnded && app.isIdle }
        #expect(app.hasStoredEdits)
        #expect(app.shown("a")?.status == "closed")

        app.canSaveProjects = true
        app.relaunch()
        try await app.settle()
        #expect(app.shown("a")?.status == "closed")
        #expect(app.notifier.posted.isEmpty)
        #expect(!app.hasStoredEdits)
    }

    @Test func aSyncThatCantBeSavedIsRepeated() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.canSaveProjects = false
        app.remote.data = try beads(issue("a", status: "closed"))
        try await app.sync()
        #expect(app.model.state(of: app.id).error?.hasPrefix(problem) == true)
        #expect(app.shown("a")?.status == "open")
        #expect(app.notifier.posted.isEmpty)

        app.canSaveProjects = true
        try await app.clock.endPause(of: 15)
        try await app.clock.endPause(of: 15)
        try await until("the change arrives") { app.notifier.posted.map(\.issue.id) == ["a"] && app.isIdle }
        #expect(app.shown("a")?.status == "closed")
        #expect(app.model.state(of: app.id).error == nil)
    }

    private func expectProblem(sourceLocation: SourceLocation = #_sourceLocation, _ work: () async throws -> Void) async {
        do {
            try await work()
            Testing.Issue.record("Nobody learns that it was not saved", sourceLocation: sourceLocation)
        } catch {
            #expect("\(error)".hasPrefix(problem), sourceLocation: sourceLocation)
        }
    }
}
