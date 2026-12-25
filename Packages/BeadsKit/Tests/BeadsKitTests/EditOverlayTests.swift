import Foundation
import Testing
@testable import BeadsKit

@Suite struct EditOverlayTests {
    static let when = Date(timeIntervalSince1970: 1_800_000_000)

    static func issue(_ id: String, _ status: String = "open", priority: Int = 2, type: String = "task",
                      assignee: String? = nil, closedAt: Date? = nil) -> BeadsKit.Issue {
        BeadsKit.Issue(id: id, title: id, status: status, priority: priority, issueType: type, assignee: assignee,
                       closedAt: closedAt)
    }

    static func data(_ issues: [BeadsKit.Issue], _ deps: [Dependency] = [], labels: [BeadsKit.Label] = []) -> BeadsData {
        BeadsData(commit: "abc", schemaVersion: 74, issues: issues, dependencies: deps, labels: labels,
                  customStatuses: [CustomStatus(name: "qa", category: "wip")],
                  tables: ["issues"], skippedRows: 3)
    }

    static func edit(_ id: String, _ action: EditAction, actor: String = "me", at: Date = when) -> IssueEdit {
        IssueEdit(issueID: id, action: action, seen: SeenValues(issue(id)), actor: actor, createdAt: at)
    }

    static func applied(_ actions: [EditAction], to issue: BeadsKit.Issue) -> BeadsKit.Issue {
        EditOverlay.apply(actions.map { edit(issue.id, $0) }, to: data([issue])).issues[0]
    }

    static func foreign(_ old: BeadsData, _ new: BeadsData, saved: [IssueEdit] = [],
                        pending: [IssueEdit] = []) -> [IssueChange] {
        ChangeDetector.foreignChanges(from: old, to: new, saved: saved, pending: pending)
    }

    // MARK: - apply

    @Test func setsFieldsAndUpdatedAt() {
        let result = Self.applied([.priority(0), .type("bug"), .assignee("bee")], to: Self.issue("a"))
        #expect(result.priority == 0)
        #expect(result.issueType == "bug")
        #expect(result.assignee == "bee")
        #expect(result.status == "open")
        #expect(result.updatedAt == Self.when)
        #expect(Self.applied([.assignee(nil)], to: Self.issue("a", assignee: "bee")).assignee == nil)
    }

    @Test func statusFollowsAssigneeAndClosingDate() {
        let claimed = Self.applied([.status("in_progress")], to: Self.issue("a", assignee: "bee"))
        #expect(claimed.status == "in_progress")
        #expect(claimed.assignee == "me")

        #expect(Self.applied([.status("open")], to: Self.issue("a", "in_progress", assignee: "bee")).assignee == nil)
        #expect(Self.applied([.status("open")], to: Self.issue("a", "deferred", assignee: "bee")).assignee == "bee")
        // "From in_progress" means at that point in the chain.
        #expect(Self.applied([.status("in_progress"), .status("open")], to: Self.issue("a")).assignee == nil)

        let closed = Self.applied([.status("closed")], to: Self.issue("a", "in_progress", assignee: "bee"))
        #expect(closed.closedAt == Self.when)
        #expect(closed.assignee == "bee")
        let reopened = Self.applied([.status("open")], to: Self.issue("a", "closed", closedAt: .distantPast))
        #expect(reopened.closedAt == nil)
        // Only a status edit touches the closing date.
        #expect(Self.applied([.priority(1)], to: Self.issue("a", "closed", closedAt: .distantPast)).closedAt == .distantPast)
    }

    @Test func labelsHaveNoDuplicates() {
        let data = Self.data([Self.issue("a"), Self.issue("b")],
                             labels: [BeadsKit.Label(issueID: "a", label: "ui"), BeadsKit.Label(issueID: "a", label: "old"),
                                      BeadsKit.Label(issueID: "b", label: "old")])
        let result = EditOverlay.apply([
            Self.edit("a", .addLabel("ui")), Self.edit("a", .addLabel("new")), Self.edit("a", .removeLabel("old")),
            Self.edit("a", .removeLabel("missing")), Self.edit("a", .addLabel("gone")),
            Self.edit("a", .removeLabel("gone")),
        ], to: data)
        #expect(BoardIndex(result).labels == ["a": ["new", "ui"], "b": ["old"]])
        #expect(result.labels.count == 3)
        #expect(result.issues[0].updatedAt == Self.when)
        #expect(result.issues[1].updatedAt == nil)
    }

    @Test func editsApplyInOrder() {
        let later = Self.when.addingTimeInterval(60)
        let result = EditOverlay.apply([Self.edit("a", .priority(1)), Self.edit("a", .priority(0), at: later)],
                                       to: Self.data([Self.issue("a")]))
        #expect(result.issues[0].priority == 0)
        #expect(result.issues[0].updatedAt == later)
    }

    @Test func unknownIssuesAreSkippedAndTheRestIsKept() {
        let dep = BoardTests.dep("a", "b", "blocks")
        let data = Self.data([Self.issue("a"), Self.issue("b")], [dep])
        let result = EditOverlay.apply([Self.edit("x", .addLabel("ui")), Self.edit("x", .status("closed"))], to: data)
        #expect(result.issues == data.issues)
        #expect(result.labels.isEmpty)
        #expect(result.dependencies == [dep])
        #expect(result.commit == "abc")
        #expect(result.schemaVersion == 74)
        #expect(result.tables == ["issues"])
        #expect(result.skippedRows == 3)

        let edited = EditOverlay.apply([Self.edit("a", .priority(0))], to: data)
        #expect(edited.commit == "abc")
        #expect(edited.tables == ["issues"])
        #expect(edited.skippedRows == 3)
        #expect(edited.dependencies == [dep])
        #expect(edited.customStatuses == data.customStatuses)
    }

    @Test func noEditsChangeNothing() {
        let data = Self.data([Self.issue("a")], labels: [BeadsKit.Label(issueID: "a", label: "ui")])
        let result = EditOverlay.apply([], to: data)
        #expect(result.issues == data.issues)
        #expect(result.labels == data.labels)
    }

    @Test func boardFollowsFromTheEditedData() {
        let data = Self.data([Self.issue("epic", type: "epic"), Self.issue("kid"), Self.issue("next")],
                             [BoardTests.dep("kid", "epic", "parent-child"), BoardTests.dep("next", "kid", "blocks")])
        #expect(BoardIndex(data).columns["next"] == .blocked)
        let board = BoardIndex(EditOverlay.apply([Self.edit("kid", .status("closed"))], to: data))
        #expect(board.columns["kid"] == .done)
        #expect(board.columns["next"] == .ready)
        #expect(board.progress(of: "epic")! == (1, 1))
    }

    @Test func externalBlockersAreKept() {
        let data = BeadsData(commit: "abc", schemaVersion: 74, issues: [Self.issue("a")], dependencies: [], labels: [],
                             customStatuses: [], externallyBlocked: ["a"])
        #expect(EditOverlay.apply([Self.edit("a", .priority(0))], to: data).externallyBlocked == ["a"])
    }

    // MARK: - foreignChanges

    static let blockedPair = [BoardTests.dep("next", "a", "blocks")]

    @Test func ownSavedCloseIsNotAChange() {
        let old = Self.data([Self.issue("a"), Self.issue("next")], Self.blockedPair)
        let new = Self.data([Self.issue("a", "closed"), Self.issue("next")], Self.blockedPair)
        #expect(Self.foreign(old, new, saved: [Self.edit("a", .status("closed"))]).isEmpty)
    }

    @Test func landedPendingEditsAreNotChanges() {
        let old = Self.data([Self.issue("a"), Self.issue("next")], Self.blockedPair)
        let new = Self.data([Self.issue("a", "closed"), Self.issue("next")], Self.blockedPair)
        #expect(Self.foreign(old, new, pending: [Self.edit("a", .status("closed"))]).isEmpty)
    }

    @Test func landedPendingChainIsNotAChange() {
        let old = Self.data([Self.issue("a")])
        let new = Self.data([Self.issue("a", assignee: "cat")])
        let pending = [Self.edit("a", .assignee("bee")), Self.edit("a", .assignee("cat"))]
        #expect(Self.foreign(old, new, pending: pending).isEmpty)
    }

    @Test func unlandedPendingEditLeavesOnlyForeignChanges() {
        let old = Self.data([Self.issue("a"), Self.issue("b")])
        let new = Self.data([Self.issue("a"), Self.issue("b", "closed")])
        let changes = Self.foreign(old, new, pending: [Self.edit("a", .status("closed"))])
        #expect(changes.map(\.id) == ["closed:b"])
    }

    @Test func pendingEditOfAVanishedIssueIsIgnored() {
        let old = Self.data([Self.issue("a"), Self.issue("next")], Self.blockedPair)
        let new = Self.data([Self.issue("next")], Self.blockedPair)
        #expect(Self.foreign(old, new, pending: [Self.edit("a", .status("closed"))]).isEmpty)
    }

    @Test func closeByAnAgentAfterOwnClaimIsReported() {
        let old = Self.data([Self.issue("a")])
        let new = Self.data([Self.issue("a", "closed", assignee: "me")])
        let changes = Self.foreign(old, new, saved: [Self.edit("a", .status("in_progress"))])
        #expect(changes.map(\.id) == ["closed:a"])
        #expect(changes.first?.from == .inProgress)
    }

    @Test func reopenByAnAgentAfterOwnCloseIsReported() {
        let old = Self.data([Self.issue("a")])
        let new = Self.data([Self.issue("a")])
        let changes = Self.foreign(old, new, saved: [Self.edit("a", .status("closed"))])
        #expect(changes.map(\.id) == ["reopened:a"])
    }

    @Test func landedLabelEditDoesNotHideForeignChanges() {
        let old = Self.data([Self.issue("a")])
        let new = Self.data([Self.issue("a", assignee: "bee")], labels: [BeadsKit.Label(issueID: "a", label: "ui")])
        let changes = Self.foreign(old, new, pending: [Self.edit("a", .addLabel("ui"))])
        #expect(changes.map(\.id) == ["reassigned:a"])
    }

    @Test func landedClaimAndCloseAreNotAChange() {
        let old = Self.data([Self.issue("a")])
        let new = Self.data([Self.issue("a", "closed", assignee: "me")])
        let pending = [Self.edit("a", .status("in_progress")), Self.edit("a", .status("closed"))]
        #expect(Self.foreign(old, new, pending: pending).isEmpty)
    }

    @Test func landedReleaseOfASavedClaimIsNotAChange() {
        let data = Self.data([Self.issue("a")])
        #expect(Self.foreign(data, data, saved: [Self.edit("a", .status("in_progress"))],
                             pending: [Self.edit("a", .status("open"))]).isEmpty)
    }

    @Test func editsAfterTheLandedRunDoNotHideForeignChanges() {
        let old = Self.data([Self.issue("a")])
        let new = Self.data([Self.issue("a", "in_progress", priority: 0)])
        let pending = [Self.edit("a", .priority(1)), Self.edit("a", .priority(0)), Self.edit("a", .status("closed"))]
        #expect(Self.foreign(old, new, pending: pending).map(\.id) == ["moved:a"])
    }

    @Test func pendingEditsAreJudgedPerIssue() {
        let old = Self.data([Self.issue("a"), Self.issue("b")])
        let new = Self.data([Self.issue("a", "closed", assignee: "me"), Self.issue("b", assignee: "bee")])
        let pending = [Self.edit("a", .status("in_progress")), Self.edit("b", .status("closed")),
                       Self.edit("a", .status("closed"))]
        #expect(Self.foreign(old, new, pending: pending).map(\.id) == ["reassigned:b"])
    }
}
