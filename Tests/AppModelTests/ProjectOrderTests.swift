import BeadsKit
import Foundation
import Testing

/// The user drags projects up and down in the sidebar.
@MainActor
struct ProjectOrderTests {
    @Test func aNewOrderIsKept() async throws {
        let app = try await threeProjects()
        app.model.moveProjects(from: [2], to: 0)
        #expect(app.order == ["o/third", "o/r", "o/second"])
        // Down: the place is counted in the list as it was before.
        app.model.moveProjects(from: [0], to: 2)
        #expect(app.order == ["o/r", "o/third", "o/second"])

        try await app.relaunch().finished()
        #expect(app.order == ["o/r", "o/third", "o/second"])
    }

    /// It saves the commit it found, and with it the whole list.
    @Test func aSyncThatEndsLaterKeepsTheNewOrder() async throws {
        let app = try await threeProjects()
        let gate = Gate()
        app.remote.syncGate = gate
        app.remote.data = try beads(issue("a", status: "closed"))
        let before = app.model.project(app.id)?.lastCommit
        app.model.startSync(app.id)
        try await until("the sync runs") { app.remote.events == [.syncBegan] }

        app.model.moveProjects(from: [0], to: 3)
        gate.open()
        try await app.settle()
        #expect(app.model.project(app.id)?.lastCommit != before)
        #expect(app.order == ["o/second", "o/third", "o/r"])

        try await app.relaunch().finished()
        #expect(app.order == ["o/second", "o/third", "o/r"])
    }

    @Test func aProjectDroppedWhereItWasChangesNothing() async throws {
        let app = try await threeProjects()
        // A needless write would fail, and a notice would say so.
        app.canSaveProjects = false
        app.model.moveProjects(from: [1], to: 1)
        app.model.moveProjects(from: [1], to: 2)
        #expect(app.order == ["o/r", "o/second", "o/third"])
        #expect(app.model.edits.values.allSatisfy { $0.notices.isEmpty })
    }

    /// `o/r`, `o/second` and `o/third`, all synced.
    private func threeProjects() async throws -> TestApp {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        for address in ["o/second", "o/third"] {
            let added = try await app.model.addProject(address: address, keyPath: nil)
            try await until("\(address) is synced") { app.model.state(of: added.id).board != nil && app.isIdle }
        }
        app.remote.forgetEvents()
        return app
    }
}

private extension TestApp {
    /// The projects as the sidebar shows them.
    var order: [String] { model.projects.map(\.remote.description) }
}
