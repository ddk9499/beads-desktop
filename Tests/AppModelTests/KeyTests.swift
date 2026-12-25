import BeadsKit
import Foundation
import Testing

/// Another SSH key for a project. At first it has the default one.
@MainActor
struct KeyTests {
    private let key = "/keys/work"

    @Test func anotherKeyMakesAReadOnlyProjectEditable() async throws {
        let app = try TestApp(beads(issue("a")))
        app.remote.readOnlyKeys = [nil]
        try await app.launch()
        try await app.edit("a", .priority(0)).finished()
        try await until("the edit is dropped") { app.notices.count == 1 && app.isIdle }
        #expect(!app.isEditable)
        app.remote.forgetEvents()

        try app.model.changeKey(of: app.id, to: key)
        #expect(app.isEditable)
        try await until("the project is synced") { app.remote.events == [.syncBegan, .syncEnded] && app.isIdle }

        try await app.edit("a", .priority(0)).finished()
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)

        try await app.relaunch().finished()
        #expect(app.model.project(app.id)?.identity == SSHIdentity(privateKeyPath: key))
        try await app.settle()
    }

    @Test func aSendWithTheOldKeyDropsNothing() async throws {
        let app = try TestApp(beads(issue("a")))
        app.remote.readOnlyKeys = [nil]
        try await app.launch()
        let gate = Gate()
        app.remote.sendGate = gate
        try await app.edit("a", .priority(0)).finished()
        try await until("the send runs") { app.remote.events == [.sendBegan(edits: 1)] }

        try app.model.changeKey(of: app.id, to: key)
        gate.open()
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
        #expect(app.isEditable)
        #expect(app.notices.isEmpty)
    }

    @Test func aSyncWithTheOldKeyIsRepeatedAndItsErrorNotShown() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.remote.refusedKeys = [nil]
        let old = Gate(), new = Gate()
        app.remote.syncGate = old
        app.model.startSync(app.id)
        try await until("the sync runs") { app.remote.events == [.syncBegan] }

        app.remote.syncGate = new
        try app.model.changeKey(of: app.id, to: key)
        old.open()
        try await until("another sync runs") { app.remote.events == [.syncBegan, .syncEnded, .syncBegan] }
        #expect(app.model.state(of: app.id).error == nil)
        new.open()
        try await app.settle()
        #expect(app.model.state(of: app.id).error == nil)
    }

    /// Without waiting for the next try, which can be 10 minutes away.
    @Test func whatWaitsIsSentAtOnce() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        app.remote.refusedKeys = [nil]
        try await app.edit("a", .priority(0)).finished()
        try await until("the send fails") { app.queue.failure != nil && app.isIdle }

        try app.model.changeKey(of: app.id, to: key)
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
        #expect(app.queue.failure == nil)
    }

    /// What is in the database doesn't depend on who reads it.
    @Test func aKeyIsNoAnswerToUnsafeData() async throws {
        let app = try TestApp(beads(issue("a")))
        app.remote.sendStop = .readOnly(.unsafeDatabase("view x"))
        try await app.launch()
        try await app.edit("a", .priority(0)).finished()
        try await until("the edit is dropped") { app.notices.count == 1 && app.isIdle }

        try app.model.changeKey(of: app.id, to: key)
        try await app.settle()
        #expect(!app.isEditable)
    }

    @Test func addingTheRepositoryAgainChangesItsKey() async throws {
        let app = try TestApp(beads(issue("a")))
        try await app.launch()
        let added = try await app.model.addProject(address: "https://github.com/o/r", keyPath: key)
        #expect(added.id == app.id)
        #expect(app.model.projects.map(\.identity.privateKeyPath) == [key])
        try await until("the project is synced") { app.remote.events == [.syncBegan, .syncEnded] && app.isIdle }

        // The same key: nothing to do.
        _ = try await app.model.addProject(address: "o/r", keyPath: key)
        try await aMoment()
        #expect(app.model.projects.count == 1)
        #expect(app.remote.events == [.syncBegan, .syncEnded])
    }
}
