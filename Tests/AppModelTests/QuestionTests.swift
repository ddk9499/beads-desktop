import BeadsKit
import Testing

/// What the user is asked before an edit, and what happens meanwhile.
@MainActor
struct QuestionTests {
    @Test func theFirstEditAsksForTheNameAndRemembersIt() async throws {
        let app = try TestApp(beads(issue("a", assignee: "ann"), issue("b")), name: nil)
        try await app.launch()

        let edit = try app.edit("a", .priority(0))
        let question = try await app.dialogs.nextQuestion()
        guard case let .name(project, choices, _) = question.question else {
            Testing.Issue.record("Not the question for the name")
            return
        }
        #expect(project == "o/r")
        #expect(choices == ["me", "ann"])

        app.dialogs.answer(question.id, with: "ann")
        try await edit.finished()
        try await app.settle()
        #expect(app.model.project(app.id)?.actorName == "ann")
        #expect(app.defaults.string(forKey: SettingsKeys.lastActorName) == "ann")
        #expect(app.remote.data.issues[0].priority == 0)
    }

    @Test func withoutANameNothingIsEdited() async throws {
        let app = try TestApp(beads(issue("a")), name: nil)
        try await app.launch()

        let edit = try app.edit("a", .priority(0))
        app.dialogs.answer(try await app.dialogs.nextQuestion().id, with: nil)
        try await edit.finished()
        #expect(app.model.project(app.id)?.actorName == nil)
        #expect(app.queue.waiting.isEmpty)
        #expect(app.notices.isEmpty)
    }

    @Test func aNameThatTheProjectKnowsIsUsedWithoutAQuestion() async throws {
        let app = try TestApp(beads(issue("a", assignee: "ann")), name: nil)
        app.tools.gitName = "ann"
        try await app.launch()

        try await app.edit("a", .priority(0)).finished()
        #expect(app.dialogs.current == nil)
        #expect(app.model.project(app.id)?.actorName == "ann")
        try await app.settle()
        #expect(app.remote.data.issues[0].priority == 0)
    }

    @Test func theNameUsedLastComesBeforeTheOneInGit() async throws {
        let app = try TestApp(beads(issue("a", assignee: "ann")), name: nil)
        app.defaults.set("ann", forKey: SettingsKeys.lastActorName)
        app.tools.gitName = "me"
        try await app.launch()

        try await app.edit("a", .priority(0)).finished()
        #expect(app.dialogs.current == nil)
        #expect(app.model.project(app.id)?.actorName == "ann")
    }

    @Test func aValueThatChangedWhileTheQuestionWasOpenIsKept() async throws {
        let app = try TestApp(beads(issue("a")), name: nil)
        try await app.launch()
        let edit = try app.edit("a", .priority(0))
        let question = try await app.dialogs.nextQuestion()

        app.remote.data = try beads(issue("a", priority: 1))
        try await app.sync()
        #expect(app.shown("a")?.priority == 1)
        app.dialogs.answer(question.id, with: "me")
        try await edit.finished()
        #expect(app.queue.waiting.isEmpty)
        #expect(app.notices == ["a: priority is now P1 (changed by someone else). Your change was not applied."])
    }

    @Test func aConfirmationIsRepeatedWhenThereAreNewReasons() async throws {
        let taken = issue("a", status: "in_progress", assignee: "ann")
        let app = try TestApp(beads(taken, issue("b")))
        try await app.launch()
        let edit = try app.edit("a", .status("closed"))
        let first = try await app.dialogs.nextQuestion()
        #expect(first.confirmation == ["Close a?", "ann is working on it.", "Close"])

        app.remote.data = try beads(taken, issue("b"), blockers: ["a": "b"])
        try await app.sync()
        app.dialogs.answer(first.id, with: "Close")
        let second = try await app.dialogs.nextQuestion()
        #expect(second.confirmation == ["Close a?", "ann is working on it. Blocked by b.", "Close"])

        app.dialogs.answer(second.id, with: "Close")
        try await edit.finished()
        try await app.settle()
        #expect(app.remote.data.issues[0].status == "closed")
        #expect(app.notices.isEmpty)
    }

    @Test func aQuestionInOneWindowDoesNotHoldUpAnother() async throws {
        let app = try TestApp(beads(issue("a", status: "in_progress", assignee: "ann"), issue("b")))
        try await app.launch()
        let edit = try app.edit("a", .status("closed"))
        let question = try await app.dialogs.nextQuestion()

        let otherWindow = EditDialogs()
        try await app.edit("b", .priority(0), in: otherWindow).finished()
        try await app.settle()
        #expect(app.remote.data.issues[1].priority == 0)
        #expect(otherWindow.current == nil)
        #expect(app.dialogs.current?.id == question.id)

        app.dialogs.answer(question.id, with: nil)
        try await edit.finished()
        #expect(app.remote.data.issues[0].status == "in_progress")
    }

    @Test func questionsInOneWindowComeOneAfterTheOther() async throws {
        let app = try TestApp(beads(issue("a", status: "in_progress", assignee: "ann")))
        try await app.launch()
        let closing = try app.edit("a", .status("closed"))
        let first = try await app.dialogs.nextQuestion()
        let releasing = try app.edit("a", .status("open"))
        try await aMoment()
        #expect(app.dialogs.current?.id == first.id)

        app.dialogs.answer(first.id, with: nil)
        try await closing.finished()
        let second = try await app.dialogs.nextQuestion()
        #expect(second.confirmation?.first == "Release a?")
        // A second click on the old question is no answer to the new one.
        app.dialogs.answer(first.id, with: "Close")
        #expect(app.dialogs.current?.id == second.id)

        app.dialogs.answer(second.id, with: nil)
        try await releasing.finished()
        #expect(app.dialogs.current == nil)
        #expect(app.queue.waiting.isEmpty)
    }

    @Test func whatIsNotAllowedIsRefusedWithAMessage() async throws {
        let app = try TestApp(beads(issue("a", assignee: "ann")))
        try await app.launch()

        try await app.edit("a", .status("in_progress")).finished()
        #expect(app.queue.waiting.isEmpty)
        #expect(app.notices == ["a: Taken by ann."])

        app.model.dismissNotice(app.queue.notices[0].id, in: app.id)
        #expect(app.notices.isEmpty)
    }

    @Test func pickingTheCurrentValueDoesNothing() async throws {
        let app = try TestApp(beads(issue("a", priority: 2)))
        try await app.launch()
        try await app.edit("a", .priority(2)).finished()
        #expect(app.queue.waiting.isEmpty)
        #expect(app.notices.isEmpty)
    }
}

extension EditDialogs.Request {
    /// Title, message and button; `nil` if this is another question.
    var confirmation: [String]? {
        guard case let .confirm(title, message, button) = question else { return nil }
        return [title, message, button]
    }
}
