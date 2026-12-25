import Foundation
import Testing
@testable import BeadsKit

/// Shared fixtures. The issue under test is always `bd-12` and the user is `me`.
private enum Fixture {
    static let id = "bd-12"
    static let custom = [CustomStatus(name: "review", category: "wip"), CustomStatus(name: "shipped", category: "done"),
                         CustomStatus(name: "icebox", category: nil)]

    static func issue(_ status: String = "open", assignee: String? = nil, id: String = Fixture.id, priority: Int = 2,
                      type: String = "task", pinned: Bool = false, createdBy: String? = nil) -> BeadsKit.Issue {
        BeadsKit.Issue(id: id, title: id, status: status, priority: priority, issueType: type, assignee: assignee,
                       createdBy: createdBy, pinned: pinned)
    }

    static func dep(_ from: String, _ to: String, _ type: String) -> Dependency {
        let data = try! JSONSerialization.data(withJSONObject: ["issue_id": from, "depends_on_issue_id": to, "type": type])
        return try! JSONDecoder().decode(Dependency.self, from: data)
    }

    /// What `bd` checks and the board does not show.
    enum Hidden: CaseIterable, Sendable {
        case externalBlocker, child
    }

    /// `blockers` and `children` map an id to that issue's status.
    static func board(_ issue: BeadsKit.Issue, blockers: [String: String] = [:], children: [String: String] = [:],
                      labels: [String] = [], others: [BeadsKit.Issue] = [], hidden: Hidden? = nil,
                      custom: [CustomStatus] = Fixture.custom) -> BoardIndex {
        let issues = [issue] + others
            + blockers.map { Fixture.issue($0.value, id: $0.key) }
            + children.map { Fixture.issue($0.value, id: $0.key) }
        let dependencies = blockers.keys.map { dep(issue.id, $0, "blocks") }
            + children.keys.map { dep($0, issue.id, "parent-child") }
            + (hidden == .child ? [dep("bd-template", issue.id, "parent-child")] : [])
        return BoardIndex(BeadsData(commit: "c", schemaVersion: 74, issues: issues, dependencies: dependencies,
                                    labels: labels.map { Label(issueID: issue.id, label: $0) }, customStatuses: custom,
                                    externallyBlocked: hidden == .externalBlocker ? [issue.id] : []))
    }

    static func edit(_ action: EditAction, seen: BeadsKit.Issue, confirmed: Set<ConfirmationReason> = [],
                     id: String = Fixture.id) -> IssueEdit {
        IssueEdit(issueID: id, action: action, seen: SeenValues(seen), confirmed: confirmed, actor: "me")
    }

    static func check(_ action: EditAction, _ issue: BeadsKit.Issue, blockers: [String: String] = [:],
                      children: [String: String] = [:], confirmed: Set<ConfirmationReason> = []) -> EditCheck {
        EditRules.check(edit(action, seen: issue, confirmed: confirmed),
                        in: board(issue, blockers: blockers, children: children))
    }

    static func decide(_ action: EditAction, _ issue: BeadsKit.Issue, blockers: [String: String] = [:],
                       children: [String: String] = [:], labels: [String] = []) -> EditDecision {
        EditRules.decide(action, on: issue, in: board(issue, blockers: blockers, children: children, labels: labels),
                         actor: "me")
    }

    /// Expected steps, one command line per string.
    static func run(_ lines: String...) -> EditCheck {
        .run(lines.map { BdStep($0.split(separator: " ").map(String.init)) })
    }
}

@Suite struct EditRulesOptionTests {
    @Test func statusOptionsAreBuiltInThenCustom() {
        let custom = Fixture.custom + [CustomStatus(name: "hooked", category: "wip"),
                                       CustomStatus(name: "open", category: "active")]
        let board = Fixture.board(Fixture.issue("pinned"), custom: custom)
        #expect(EditRules.statusOptions(board)
            == ["open", "in_progress", "blocked", "deferred", "closed", "icebox", "review", "shipped"])
    }

    @Test func typeOptionsAreCoreThenOtherTypesInUse() {
        let others = [Fixture.issue(id: "a", type: "zeta"), Fixture.issue(id: "b", type: "gate"),
                      Fixture.issue(id: "c", type: "alpha"), Fixture.issue(id: "d", type: "bug")]
        #expect(EditRules.typeOptions(Fixture.board(Fixture.issue(), others: others))
            == ["task", "bug", "feature", "chore", "epic", "decision", "spike", "story", "milestone", "alpha", "zeta"])
    }

    @Test func assigneeOptionsAreEveryoneElseInUse() {
        let others = [Fixture.issue(assignee: "carol", id: "a", createdBy: "bot"),
                      Fixture.issue(assignee: "me", id: "b", createdBy: "carol"),
                      // Can't be assigned as it is.
                      Fixture.issue(id: "c", createdBy: " dan ")]
        let board = Fixture.board(Fixture.issue(), others: others)
        #expect(EditRules.assigneeOptions(board, for: Fixture.issue(), me: "me") == ["bot", "carol"])
        #expect(EditRules.assigneeOptions(board, for: Fixture.issue(), me: nil) == ["bot", "carol", "me"])
    }

    @Test func assigneeOptionsAreSortedAsPeopleDoIt() {
        let names: [String] = ["Zoe", "claude", "Ann", "agent10", "agent9"]
        let others = names.map { Fixture.issue(id: "of-\($0)", createdBy: $0) }
        let board = Fixture.board(Fixture.issue(), others: others)
        #expect(EditRules.assigneeOptions(board, for: Fixture.issue(), me: nil) == ["agent9", "agent10", "Ann", "claude", "Zoe"])
    }

    /// Otherwise the menu would show no checkmark.
    @Test func assigneeOptionsKeepTheCurrentOne() {
        let issue = Fixture.issue(assignee: " dan ", createdBy: "ann")
        #expect(EditRules.assigneeOptions(Fixture.board(issue), for: issue, me: "me") == [" dan ", "ann"])
        let mine = Fixture.issue(assignee: "me")
        #expect(EditRules.assigneeOptions(Fixture.board(mine), for: mine, me: "me") == [])
    }

    @Test(arguments: ["hooked", "pinned"])
    func toolStatusLocksStatusAndAssignee(status: String) {
        let issue = Fixture.issue(status)
        #expect(EditField.allCases.filter { EditRules.canEdit($0, of: issue) } == [.priority, .type, .labels])
    }

    @Test(arguments: ["message", "molecule", "gate", "event"])
    func systemTypeIsReadOnly(type: String) {
        let issue = Fixture.issue(type: type)
        #expect(EditField.allCases.filter { EditRules.canEdit($0, of: issue) }
            == [.priority, .status, .assignee, .labels])
    }

    @Test func everythingElseIsEditable() {
        #expect(EditField.allCases.allSatisfy { EditRules.canEdit($0, of: Fixture.issue(pinned: true)) })
    }

    @Test(arguments: [(" ios ", "ios"), ("ios\n", "ios"), ("-x", "-x"), ("two words", "two words"),
                      ("👩‍💻", "👩‍💻"), ("", nil), ("  ", nil), ("a,b", nil), ("a\nb", nil), ("a\u{2028}b", nil),
                      ("a\u{7}b", nil), ("a\tb", nil)] as [(String, String?)])
    func labelNormalization(raw: String, expected: String?) {
        #expect(EditRules.normalizedLabel(raw) == expected)
    }
}

@Suite struct EditRulesDragTests {
    /// The spec's table: a card in each row dropped on each column. `nil` = not accepted.
    /// Order: backlog, ready, inProgress, blocked, done.
    @Test(arguments: [
        ("open", false, ["deferred", nil, "in_progress", nil, "closed"]),
        ("in_progress", false, ["deferred", "open", nil, nil, "closed"]),
        ("in_progress", true, ["deferred", "open", nil, nil, "closed"]),
        ("blocked", false, ["deferred", "open", "in_progress", nil, "closed"]),
        ("blocked", true, ["deferred", nil, "in_progress", nil, "closed"]),
        ("open", true, ["deferred", nil, "in_progress", nil, "closed"]),
        ("deferred", false, [nil, "open", "in_progress", nil, "closed"]),
        ("closed", false, ["deferred", "open", "in_progress", nil, nil]),
        ("review", false, ["deferred", "open", nil, nil, "closed"]),
        ("shipped", false, ["deferred", "open", "in_progress", nil, nil]),
        ("hooked", false, [nil, nil, nil, nil, nil]),
        ("pinned", false, [nil, nil, nil, nil, nil]),
        ("deferred", true, [nil, "open", "in_progress", nil, "closed"]),
        ("closed", true, ["deferred", "open", "in_progress", nil, nil]),
    ] as [(String, Bool, [String?])])
    func dragTable(status: String, hasOpenBlocker: Bool, expected: [String?]) {
        let issue = Fixture.issue(status)
        let board = Fixture.board(issue, blockers: hasOpenBlocker ? ["bd-3": "open"] : [:])
        let columns: [BoardColumn] = [.backlog, .ready, .inProgress, .blocked, .done]
        #expect(columns.map { EditRules.wantedStatus(dropping: issue, on: $0, in: board) } == expected)
    }
}

@Suite struct EditRulesDecisionTests {
    /// Current status and assignee of `bd-12`.
    struct Current: Sendable {
        let status: String
        var assignee: String? = nil
    }

    enum Expected: Sendable {
        case run([String])
        case ask([String])
        case nothing
    }

    static let current: [Current] = [
        Current(status: "open"), Current(status: "in_progress", assignee: "me"), Current(status: "in_progress"),
        Current(status: "in_progress", assignee: "alice"), Current(status: "blocked"), Current(status: "deferred"),
        Current(status: "closed"), Current(status: "review"), Current(status: "shipped"),
    ]
    static let wanted = ["open", "in_progress", "deferred", "closed", "blocked", "shipped"]

    /// One row per `current`, one cell per `wanted`.
    static let table: [[Expected]] = [
        // open
        [.nothing, .run(["update bd-12 --claim"]), .run(["defer bd-12"]), .run(["close bd-12"]),
         .run(["update bd-12 --status=blocked"]), .run(["update bd-12 --status=shipped"])],
        // in_progress, mine
        [.run(["unclaim bd-12"]), .nothing, .run(["defer bd-12"]), .run(["close bd-12"]),
         .run(["update bd-12 --status=blocked"]), .run(["update bd-12 --status=shipped"])],
        // in_progress, nobody's
        [.run(["update bd-12 --status=open"]), .nothing, .run(["defer bd-12"]), .run(["close bd-12"]),
         .run(["update bd-12 --status=blocked"]), .run(["update bd-12 --status=shipped"])],
        // in_progress, alice's
        [.ask(["unclaim bd-12 --force"]), .nothing, .ask(["defer bd-12"]), .ask(["close bd-12 --force"]),
         .run(["update bd-12 --status=blocked"]), .ask(["update bd-12 --status=shipped"])],
        // blocked
        [.run(["update bd-12 --status=open"]), .run(["update bd-12 --status=open", "update bd-12 --claim"]),
         .run(["defer bd-12"]), .run(["close bd-12"]), .nothing, .run(["update bd-12 --status=shipped"])],
        // deferred
        [.run(["undefer bd-12"]), .run(["undefer bd-12", "update bd-12 --claim"]), .nothing,
         .run(["close bd-12"]), .run(["update bd-12 --status=blocked"]), .run(["update bd-12 --status=shipped"])],
        // closed
        [.run(["reopen bd-12"]), .run(["reopen bd-12", "update bd-12 --claim"]), .run(["defer bd-12"]), .nothing,
         .run(["update bd-12 --status=blocked"]), .run(["update bd-12 --status=shipped"])],
        // custom wip
        [.run(["update bd-12 --status=open"]), .run(["update bd-12 --status=open", "update bd-12 --claim"]),
         .run(["defer bd-12"]), .run(["close bd-12"]), .run(["update bd-12 --status=blocked"]),
         .run(["update bd-12 --status=shipped"])],
        // custom done
        [.run(["update bd-12 --status=open"]), .run(["update bd-12 --status=open", "update bd-12 --claim"]),
         .run(["defer bd-12"]), .run(["close bd-12"]), .run(["update bd-12 --status=blocked"]), .nothing],
    ]

    static let cells: [(Int, Int)] = current.indices.flatMap { row in wanted.indices.map { (row, $0) } }

    @Test(arguments: cells)
    func statusPair(row: Int, column: Int) {
        let current = Self.current[row]
        let issue = Fixture.issue(current.status, assignee: current.assignee)
        let action = EditAction.status(Self.wanted[column])
        let reasons: Set<ConfirmationReason> = [.inProgressUnder("alice")]
        switch Self.table[row][column] {
        case .run(let lines):
            #expect(Fixture.decide(action, issue) == .allowed([]))
            #expect(Fixture.check(action, issue) == .run(lines.map(Self.step)))
        case .ask(let lines):
            #expect(Fixture.decide(action, issue) == .allowed(reasons))
            #expect(Fixture.check(action, issue, confirmed: reasons) == .run(lines.map(Self.step)))
        case .nothing:
            #expect(Fixture.decide(action, issue) == .nothing)
        }
    }

    static func step(_ line: String) -> BdStep { BdStep(line.split(separator: " ").map(String.init)) }

    @Test(arguments: ["open", "blocked", "deferred", "closed"])
    func claimingAnothersIssueIsRefused(status: String) {
        #expect(Fixture.decide(.status("in_progress"), Fixture.issue(status, assignee: "alice"))
            == .refused("Taken by alice"))
    }

    @Test(arguments: [EditAction.priority(2), .type("task"), .status("open"), .assignee(nil), .removeLabel("ios"),
                      .addLabel(" web ")])
    func presentValueIsNothing(action: EditAction) {
        #expect(Fixture.decide(action, Fixture.issue(), labels: ["web"]) == .nothing)
    }

    @Test(arguments: [(EditAction.status("closed"), "hooked", "task", "Its status is set by tools"),
                      (.status("closed"), "pinned", "task", "Its status is set by tools"),
                      (.assignee("me"), "hooked", "task", "Its assignee is set by tools"),
                      (.type("bug"), "open", "gate", "Its type is set by tools"),
                      (.type("event"), "open", "task", "event is a system type"),
                      (.status("hooked"), "open", "task", "hooked is set by tools"),
                      (.status("pinned"), "closed", "task", "pinned is set by tools"),
                      (.addLabel("a,b"), "open", "task", "Not a valid label"),
                      (.removeLabel(""), "open", "task", "Not a valid label")])
    func forbiddenEditsAreRefused(action: EditAction, status: String, type: String, text: String) {
        #expect(Fixture.decide(action, Fixture.issue(status, type: type)) == .refused(text))
    }

    @Test(arguments: [EditAction.status("closed"), .status("shipped")])
    func pinnedIssueIsNeverClosed(action: EditAction) {
        #expect(Fixture.decide(action, Fixture.issue(pinned: true))
            == .refused("Pinned issues cannot be closed from the app"))
    }

    @Test func pinnedIssueCanStillBeDeferred() {
        #expect(Fixture.decide(.status("deferred"), Fixture.issue(pinned: true)) == .allowed([]))
    }

    @Test func gateClosesOnlyWithoutReasons() {
        let gate = Fixture.issue(type: "gate")
        #expect(Fixture.check(.status("closed"), gate) == Fixture.run("close bd-12"))
        #expect(Fixture.decide(.status("closed"), gate, blockers: ["bd-3": "open"])
            == .refused("Gates cannot be force-closed"))
        #expect(Fixture.decide(.status("shipped"), gate, children: ["bd-4": "open"])
            == .refused("Gates cannot be force-closed"))
        #expect(Fixture.decide(.status("deferred"), gate, blockers: ["bd-3": "open"]) == .allowed([]))
    }

    @Test(arguments: [EditAction.status("closed"), .status("shipped")])
    func openBlockersAndChildrenAreReasonsToClose(action: EditAction) {
        let children = ["bd-4": "open", "bd-5": "closed", "bd-6": "shipped", "bd-8": "review"]
        #expect(Fixture.decide(action, Fixture.issue(), blockers: ["bd-3": "open"])
            == .allowed([.openBlocker("bd-3")]))
        #expect(Fixture.decide(action, Fixture.issue(), children: children)
            == .allowed([.openChild("bd-4"), .openChild("bd-6"), .openChild("bd-8")]))
        #expect(Fixture.decide(action, Fixture.issue("in_progress", assignee: "alice"), blockers: ["bd-3": "open"],
                               children: ["bd-4": "open"])
            == .allowed([.inProgressUnder("alice"), .openBlocker("bd-3"), .openChild("bd-4")]))
    }

    @Test func customDoneIsForcedForBlockersAndChildren() {
        let action = EditAction.status("shipped")
        #expect(Fixture.check(action, Fixture.issue(), blockers: ["bd-3": "open"], confirmed: [.openBlocker("bd-3")])
            == Fixture.run("update bd-12 --status=shipped --force"))
        #expect(Fixture.check(action, Fixture.issue(), children: ["bd-4": "shipped"],
                              confirmed: [.openChild("bd-4")])
            == Fixture.run("update bd-12 --status=shipped --force"))
    }

    static let unshown = "It also waits for something this app cannot show, so it can only be closed with bd"

    /// Without `--force` `bd` runs its own checks, hidden obstacles included.
    @Test(arguments: Fixture.Hidden.allCases)
    fileprivate func hiddenObstacleLeavesPlainCommandsToBd(hidden: Fixture.Hidden) {
        func check(_ status: String, _ issue: BeadsKit.Issue) -> EditCheck {
            EditRules.check(Fixture.edit(.status(status), seen: issue, confirmed: [.inProgressUnder("alice")]),
                            in: Fixture.board(issue, hidden: hidden))
        }
        let theirs = Fixture.issue("in_progress", assignee: "alice")
        #expect(check("closed", Fixture.issue()) == Fixture.run("close bd-12"))
        #expect(check("shipped", theirs) == Fixture.run("update bd-12 --status=shipped"))
        #expect(check("deferred", theirs) == Fixture.run("defer bd-12"))
        #expect(check("open", theirs) == Fixture.run("unclaim bd-12 --force"))
    }

    @Test(arguments: Fixture.Hidden.allCases)
    fileprivate func hiddenObstacleDoesNotMoveTheCard(hidden: Fixture.Hidden) {
        #expect(Fixture.board(Fixture.issue(), hidden: hidden).columns["bd-12"] == .ready)
    }

    @Test(arguments: Fixture.Hidden.allCases)
    fileprivate func hiddenObstacleIsNeverForced(hidden: Fixture.Hidden) {
        func decide(_ status: String, _ issue: BeadsKit.Issue, blockers: [String: String] = [:]) -> EditDecision {
            EditRules.decide(.status(status), on: issue,
                             in: Fixture.board(issue, blockers: blockers, hidden: hidden), actor: "me")
        }
        let theirs = Fixture.issue("in_progress", assignee: "alice")
        #expect(decide("closed", theirs) == .refused(Self.unshown))
        #expect(decide("closed", Fixture.issue(), blockers: ["bd-3": "open"]) == .refused(Self.unshown))
        #expect(decide("shipped", Fixture.issue(), blockers: ["bd-3": "open"]) == .refused(Self.unshown))

        let edit = Fixture.edit(.status("closed"), seen: theirs, confirmed: [.inProgressUnder("alice")])
        #expect(EditRules.check(edit, in: Fixture.board(theirs, hidden: hidden))
            == .drop(.notAllowed(Self.unshown)))
    }

    @Test(arguments: ["", " bob", "bob\n", "a\nb", String(repeating: "x", count: 101)])
    func unusableAssigneeIsRefused(name: String) {
        #expect(Fixture.decide(.assignee(name), Fixture.issue()) == .refused("Not a valid name"))
    }

    /// `bd` trims the value, so it would remove the label without the spaces instead.
    @Test(arguments: [" web", "web "])
    func labelThatBdWouldTrimIsNotRemoved(label: String) {
        #expect(Fixture.decide(.removeLabel(label), Fixture.issue(), labels: [label, "web"])
            == .refused("Not a valid label"))
    }

    /// `bd` reads label values as CSV.
    @Test(arguments: [(EditAction.addLabel("a\"b"), "--add-label=\"a\"\"b\""),
                      (.addLabel(" \"q\" "), "--add-label=\"\"\"q\"\"\""),
                      (.removeLabel("a\"b"), "--remove-label=\"a\"\"b\""),
                      (.addLabel("-x y 🚀"), "--add-label=-x y 🚀"),
                      (.addLabel("-x y \"z\" 🚀"), "--add-label=\"-x y \"\"z\"\" 🚀\"")])
    func labelValuesAreCSV(action: EditAction, argument: String) {
        let labels = action == .removeLabel("a\"b") ? ["a\"b"] : []
        let board = Fixture.board(Fixture.issue(), labels: labels)
        #expect(EditRules.check(Fixture.edit(action, seen: Fixture.issue()), in: board)
            == .run([BdStep(["update", "bd-12", argument])]))
    }

    @Test(arguments: [EditAction.status("open"), .status("deferred"), .status("blocked"), .priority(0)])
    func blockersDoNotMatterWhenNotClosing(action: EditAction) {
        #expect(Fixture.decide(action, Fixture.issue("review"), blockers: ["bd-3": "open"],
                               children: ["bd-4": "open"]) == .allowed([]))
    }

    @Test(arguments: [("bob", "update bd-12 --assignee=bob --force"), ("me", "update bd-12 --assignee=me --force"),
                      (nil, "update bd-12 --assignee= --force")] as [(String?, String)])
    func reassigningAnothersWorkAsks(name: String?, line: String) {
        let issue = Fixture.issue("in_progress", assignee: "alice")
        let reasons: Set<ConfirmationReason> = [.inProgressUnder("alice")]
        #expect(Fixture.decide(.assignee(name), issue) == .allowed(reasons))
        #expect(Fixture.check(.assignee(name), issue, confirmed: reasons)
            == .run([EditRulesDecisionTests.step(line)]))
    }

    @Test func otherEditsOfAnothersWorkDoNotAsk() {
        let issue = Fixture.issue("in_progress", assignee: "alice")
        #expect(Fixture.decide(.priority(0), issue) == .allowed([]))
        #expect(Fixture.decide(.addLabel("ios"), issue) == .allowed([]))
        #expect(Fixture.decide(.status("closed"), Fixture.issue("open", assignee: "alice")) == .allowed([]))
    }

    @Test(arguments: [(EditAction.priority(1), "update bd-12 --priority=1"),
                      (.type("bug"), "update bd-12 --type=bug"),
                      (.assignee("alice"), "update bd-12 --assignee=alice"),
                      (.addLabel(" ios "), "update bd-12 --add-label=ios"),
                      (.removeLabel("web"), "update bd-12 --remove-label=web")])
    func fieldCommands(action: EditAction, line: String) {
        let board = Fixture.board(Fixture.issue(), labels: ["web"])
        #expect(EditRules.check(Fixture.edit(action, seen: Fixture.issue()), in: board)
            == .run([EditRulesDecisionTests.step(line)]))
    }
}

@Suite struct EditRulesCheckTests {
    @Test(arguments: ["-x", "", "a b", "a;b"])
    func unsafeIDIsDropped(id: String) {
        let issue = Fixture.issue(id: id)
        #expect(EditRules.check(Fixture.edit(.priority(0), seen: issue, id: id), in: Fixture.board(issue))
            == .drop(.notAllowed("Invalid issue id")))
    }

    @Test func missingIssueIsGone() {
        let edit = Fixture.edit(.priority(0), seen: Fixture.issue(), id: "bd-99")
        #expect(EditRules.check(edit, in: Fixture.board(Fixture.issue())) == .drop(.gone))
    }

    @Test func wantedValueAlreadyThereIsDoneEvenAfterAForeignChange() {
        let edit = Fixture.edit(.priority(0), seen: Fixture.issue(priority: 2))
        #expect(EditRules.check(edit, in: Fixture.board(Fixture.issue(priority: 0))) == .done)
        let labelled = Fixture.board(Fixture.issue(), labels: ["ios"])
        #expect(EditRules.check(Fixture.edit(.addLabel(" ios "), seen: Fixture.issue()), in: labelled) == .done)
    }

    @Test func claimIsSatisfiedOnlyUnderTheActor() {
        let mine = Fixture.issue("in_progress", assignee: "me")
        let theirs = Fixture.issue("in_progress", assignee: "alice")
        #expect(EditRules.isSatisfied(.status("in_progress"), by: mine, labels: [], actor: "me"))
        #expect(!EditRules.isSatisfied(.status("in_progress"), by: theirs, labels: [], actor: "me"))
        #expect(EditRules.isSatisfied(.status("closed"), by: Fixture.issue("closed", assignee: "alice"), labels: [],
                                      actor: "me"))
    }

    @Test(arguments: [
        (EditAction.priority(1), Fixture.issue(), Fixture.issue(priority: 0), EditField.priority, "P0"),
        (.type("bug"), Fixture.issue(), Fixture.issue(type: "chore"), .type, "chore"),
        (.status("closed"), Fixture.issue(), Fixture.issue("deferred", assignee: "bob"), .status, "deferred"),
        (.status("closed"), Fixture.issue(), Fixture.issue(assignee: "bob"), .assignee, "bob"),
        (.assignee("me"), Fixture.issue(), Fixture.issue("closed"), .status, "closed"),
        (.assignee("me"), Fixture.issue(assignee: "bob"), Fixture.issue(), .assignee, "nobody"),
    ])
    func foreignChangeDropsTheEdit(action: EditAction, seen: BeadsKit.Issue, now: BeadsKit.Issue, field: EditField,
                                   value: String) {
        #expect(EditRules.check(Fixture.edit(action, seen: seen), in: Fixture.board(now))
            == .drop(.changed(field, now: value)))
    }

    @Test func unrelatedChangesDoNotConflict() {
        let now = Fixture.issue("closed", assignee: "bob", priority: 0, type: "bug")
        #expect(EditRules.check(Fixture.edit(.addLabel("ios"), seen: Fixture.issue()), in: Fixture.board(now))
            == Fixture.run("update bd-12 --add-label=ios"))
        #expect(EditRules.check(Fixture.edit(.priority(1), seen: Fixture.issue(priority: 0)), in: Fixture.board(now))
            == Fixture.run("update bd-12 --priority=1"))
    }

    @Test func refusalOnTheFreshBoardDropsTheEdit() {
        let issue = Fixture.issue(assignee: "alice")
        #expect(Fixture.check(.status("in_progress"), issue) == .drop(.notAllowed("Taken by alice")))
    }

    @Test(arguments: ["hooked", "pinned"])
    func toolStatusIsNeverSet(status: String) {
        #expect(Fixture.check(.status(status), Fixture.issue())
            == .drop(.notAllowed("\(status) is set by tools")))
    }

    @Test func sameStatusOnTheFreshBoardIsDone() {
        #expect(Fixture.check(.status("in_progress"), Fixture.issue("in_progress", assignee: "alice")) == .done)
    }

    /// `--force` follows what is found now, and only when all of it was in the dialog.
    @Test func confirmedReasonsAllowForce() {
        let blockers = ["bd-3": "open"]
        let close = EditAction.status("closed")
        let found: Set<ConfirmationReason> = [.openBlocker("bd-3")]
        #expect(Fixture.check(close, Fixture.issue(), blockers: blockers, confirmed: found)
            == Fixture.run("close bd-12 --force"))
        #expect(Fixture.check(close, Fixture.issue(), blockers: blockers,
                              confirmed: [.openBlocker("bd-3"), .openChild("bd-4")])
            == Fixture.run("close bd-12 --force"))
        #expect(Fixture.check(close, Fixture.issue(), confirmed: found) == Fixture.run("close bd-12"))
    }

    @Test func newReasonAfterConfirmationDropsTheEdit() {
        #expect(Fixture.check(.status("closed"), Fixture.issue(), blockers: ["bd-3": "open", "bd-7": "open"],
                              confirmed: [.openBlocker("bd-3")])
            == .drop(.needsConfirmation([.openBlocker("bd-7")])))
    }
}

@Suite struct EditRulesMessageTests {
    static let edit = Fixture.edit(.priority(1), seen: Fixture.issue())

    @Test(arguments: [
        (EditDropReason.changed(.priority, now: "P0"),
         "bd-12: priority is now P0 (changed by someone else). Your change was not applied."),
        (.changed(.type, now: "bug"),
         "bd-12: type is now bug (changed by someone else). Your change was not applied."),
        (.changed(.status, now: "closed"),
         "bd-12: status is now closed (changed by someone else). Your change was not applied."),
        (.changed(.assignee, now: "nobody"),
         "bd-12: assignee is now nobody (changed by someone else). Your change was not applied."),
        (.gone, "bd-12 no longer exists. Your change was not applied."),
        (.notAllowed("Taken by alice"), "bd-12: Taken by alice. Your change was not applied."),
        (.refusedByBd("no such issue"), "bd-12: beads refused the change: no such issue"),
        (.notWritten, "bd-12: beads did not apply the change."),
        (.needsConfirmation([.openBlocker("bd-7"), .openChild("bd-4"), .inProgressUnder("alice"),
                             .openBlocker("bd-3")]),
         "bd-12 changed in the meantime: alice is working on it; blocked by bd-3, bd-7; "
            + "1 child is still open: bd-4. Your change was not applied."),
    ])
    func dropped(reason: EditDropReason, text: String) {
        #expect(EditMessages.dropped(Self.edit, reason) == text)
    }

    @Test(arguments: [
        (ReadOnlyReason.schema(found: 66, supported: 74),
         "Read-only: this project uses beads schema 66, the app edits schema 74."),
        (.bdUnavailable("It crashed."), "Read-only: the bundled bd does not work. It crashed."),
        (.unsafeDatabase("a trigger"), "Read-only: this database contains a trigger, which could run code."),
        (.noWriteAccess, "Read-only: your SSH key has no write access to this repository."),
    ])
    func readOnly(reason: ReadOnlyReason, text: String) {
        #expect(EditMessages.readOnly(reason) == text)
    }

    @Test func droppedAllListsEveryEdit() {
        let actions: [EditAction] = [.priority(1), .status("closed"), .assignee(nil), .assignee("bob"),
                                     .addLabel(" ios "), .removeLabel("ios"), .type("bug")]
        let edits = actions.map { Fixture.edit($0, seen: Fixture.issue()) }
        #expect(EditMessages.droppedAll(edits, .noWriteAccess) == """
            7 changes were not saved. Read-only: your SSH key has no write access to this repository.
            • bd-12: priority P1
            • bd-12: status closed
            • bd-12: assignee nobody
            • bd-12: assignee bob
            • bd-12: add label ios
            • bd-12: remove label ios
            • bd-12: type bug
            """)
        #expect(EditMessages.droppedAll([Self.edit], .noWriteAccess) == """
            1 change was not saved. Read-only: your SSH key has no write access to this repository.
            • bd-12: priority P1
            """)
    }

    @Test func notSentShowsTheFirstLineOrEverything() {
        let failure = "Network error.\nssh: connect to host …"
        #expect(EditMessages.notSent(1, because: failure) == "1 change is not sent yet. Network error.")
        #expect(EditMessages.notSent(2, because: failure, inFull: true)
            == "2 changes are not sent yet. Network error.\nssh: connect to host …")
    }

    @Test func longListsAreCut() {
        let ids = (1...8).map { "bd-\($0)" }
        let reasons = Set(ids.map(ConfirmationReason.openChild))
        #expect(EditMessages.confirmation(.status("closed"), on: Fixture.issue(), reasons: reasons).message
            == "8 children are still open: bd-1, bd-2, bd-3, bd-4, bd-5 and 3 more.")
        let two = Set(ids.prefix(2).map(ConfirmationReason.openChild))
        #expect(EditMessages.confirmation(.status("closed"), on: Fixture.issue(), reasons: two).message
            == "2 children are still open: bd-1, bd-2.")
    }

    @Test(arguments: [(EditAction.status("closed"), "Close bd-12?"), (.status("open"), "Release bd-12?"),
                      (.status("deferred"), "Postpone bd-12?"), (.assignee("bob"), "Reassign bd-12?"),
                      (.status("shipped"), "Set bd-12 to shipped?"), (.priority(0), "Change bd-12?")])
    func confirmationTitles(action: EditAction, title: String) {
        let text = EditMessages.confirmation(action, on: Fixture.issue(), reasons: [.inProgressUnder("alice")])
        #expect(text.title == title)
        #expect(text.message == "alice is working on it.")
    }

    @Test func confirmationHasOneSentencePerKindOfReason() {
        let reasons: Set<ConfirmationReason> = [.openChild("bd-4"), .openBlocker("bd-3"), .inProgressUnder("alice")]
        #expect(EditMessages.confirmation(.status("closed"), on: Fixture.issue(), reasons: reasons).message
            == "alice is working on it. Blocked by bd-3. 1 child is still open: bd-4.")
    }
}
