import Foundation

public enum EditDecision: Hashable, Sendable {
    /// The issue already has the value.
    case nothing
    /// Shown to the user, e.g. "Taken by alice".
    case refused(String)
    /// Allowed; ask first when the set is not empty.
    case allowed(Set<ConfirmationReason>)
}

public enum EditCheck: Hashable, Sendable {
    case done
    case drop(EditDropReason)
    case run([BdStep])
}

/// What can be edited, when to ask, and which `bd` commands do it. Pure: used by the views on the board the user
/// sees and by `EditSender` on the fresh working copy.
public enum EditRules {
    private static let coreTypes = ["task", "bug", "feature", "chore", "epic", "decision", "spike", "story",
                                    "milestone"]
    private static let systemTypes: Set<String> = ["message", "molecule", "gate", "event"]
    private static let builtInStatuses = ["open", "in_progress", "blocked", "deferred", "closed"]
    /// Set by tools only; an issue that has one keeps its status and assignee.
    private static let toolStatuses: Set<String> = ["hooked", "pinned"]

    public static func statusOptions(_ board: BoardIndex) -> [String] {
        let custom = Set(board.data.customStatuses.map(\.name))
            .subtracting(builtInStatuses).subtracting(toolStatuses)
        return builtInStatuses + custom.sorted()
    }

    public static func typeOptions(_ board: BoardIndex) -> [String] {
        coreTypes + board.typeOptions.filter { !coreTypes.contains($0) && !systemTypes.contains($0) }
    }

    /// Other people to choose from besides `me`: everyone who created or was given an issue, and the current assignee in
    /// any case.
    public static func assigneeOptions(_ board: BoardIndex, for issue: Issue, me: String?) -> [String] {
        board.people.union([issue.assignee].compactMap(\.self)).subtracting([me].compactMap(\.self))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func canEdit(_ field: EditField, of issue: Issue) -> Bool {
        switch field {
        case .status, .assignee: !toolStatuses.contains(issue.status)
        case .type: !systemTypes.contains(issue.issueType)
        case .priority, .labels: true
        }
    }

    /// Trimmed label, or `nil` if it is not a valid one.
    public static func normalizedLabel(_ raw: String) -> String? {
        let label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // `bd` splits on commas. Only real control characters: format ones join emoji.
        let isForbidden = label.contains { $0 == "," || $0.isNewline }
            || label.unicodeScalars.contains { $0.properties.generalCategory == .control }
        return label.isEmpty || isForbidden ? nil : label
    }

    /// Status to set when the card is dropped on the column; `nil` = the column does not accept the card.
    public static func wantedStatus(dropping issue: Issue, on column: BoardColumn, in board: BoardIndex) -> String? {
        let current = board.columns[issue.id]
        guard column != current, canEdit(.status, of: issue) else { return nil }
        switch column {
        case .backlog: return "deferred"
        case .ready: return current == .blocked && !board.blockers(of: issue).isEmpty ? nil : "open"
        case .inProgress: return "in_progress"
        case .blocked: return nil
        case .done: return "closed"
        }
    }

    public static func isSatisfied(_ action: EditAction, by issue: Issue, labels: [String], actor: String) -> Bool {
        switch action {
        case .priority(let priority): issue.priority == priority
        case .type(let type): issue.issueType == type
        // A claim is only done when the issue is ours.
        case .status(let status): issue.status == status && (status != "in_progress" || issue.assignee == actor)
        case .assignee(let name): issue.assignee == name
        case .addLabel(let label): labels.contains(normalizedLabel(label) ?? label)
        case .removeLabel(let label): !labels.contains(label)
        }
    }

    public static func decide(_ action: EditAction, on issue: Issue, in board: BoardIndex, actor: String) -> EditDecision {
        guard canEdit(action.field, of: issue) else {
            return .refused("Its \(action.field.rawValue) is set by tools")
        }
        switch action {
        case .type(let type) where systemTypes.contains(type):
            return .refused("\(type) is a system type")
        case .status(let status) where toolStatuses.contains(status):
            return .refused("\(status) is set by tools")
        // `bd` trims the value it removes: a label with stray spaces would take another one with it.
        case .addLabel(let label) where normalizedLabel(label) == nil,
             .removeLabel(let label) where normalizedLabel(label) != label:
            return .refused("Not a valid label")
        case .assignee(let name?) where ActorName.normalized(name) != name:
            return .refused("Not a valid name")
        default:
            break
        }
        // Choosing the current status does nothing, even where a claim would not count as done (`isSatisfied`).
        if case .status(let status) = action, status == issue.status { return .nothing }
        if isSatisfied(action, by: issue, labels: board.labels[issue.id] ?? [], actor: actor) { return .nothing }
        if case .status("in_progress") = action, let holder = issue.assignee, holder != actor {
            return .refused("Taken by \(holder)")
        }
        let reasons = reasons(for: action, on: issue, in: board, actor: actor)
        // Both would need `--force`, which is never used on them.
        if isClosing(action, in: board) {
            if issue.pinned { return .refused("Pinned issues cannot be closed from the app") }
            if issue.issueType == "gate", !reasons.isEmpty { return .refused("Gates cannot be force-closed") }
            // `--force` would also switch off checks the user could not confirm.
            if board.hasUnshownObstacle(issue),
               steps(for: action, on: issue, in: board, reasons: reasons)
                   .contains(where: { $0.arguments.contains("--force") }) {
                return .refused("It also waits for something this app cannot show, so it can only be closed with bd")
            }
        }
        return .allowed(reasons)
    }

    public static func check(_ edit: IssueEdit, in board: BoardIndex) -> EditCheck {
        // A leading `-` would be read as a flag.
        guard BeadsReader.isSafeIssueID(edit.issueID), !edit.issueID.hasPrefix("-") else {
            return .drop(.notAllowed("Invalid issue id"))
        }
        guard let issue = board.issuesByID[edit.issueID] else { return .drop(.gone) }
        if isSatisfied(edit.action, by: issue, labels: board.labels[issue.id] ?? [], actor: edit.actor) { return .done }
        if let conflict = conflict(edit, with: issue) { return .drop(conflict) }

        switch decide(edit.action, on: issue, in: board, actor: edit.actor) {
        case .nothing:
            return .done
        case .refused(let text):
            return .drop(.notAllowed(text))
        case .allowed(let reasons):
            let unconfirmed = reasons.subtracting(edit.confirmed)
            guard unconfirmed.isEmpty else { return .drop(.needsConfirmation(unconfirmed)) }
            return .run(steps(for: edit.action, on: issue, in: board, reasons: reasons))
        }
    }

    /// Someone else changed a field the edit depends on.
    private static func conflict(_ edit: IssueEdit, with issue: Issue) -> EditDropReason? {
        let seen = edit.seen
        switch edit.action.field {
        case .priority:
            return issue.priority == seen.priority ? nil : .changed(.priority, now: "P\(issue.priority)")
        case .type:
            return issue.issueType == seen.type ? nil : .changed(.type, now: issue.issueType)
        case .status, .assignee:
            if issue.status != seen.status { return .changed(.status, now: issue.status) }
            return issue.assignee == seen.assignee ? nil : .changed(.assignee, now: issue.assignee ?? "nobody")
        case .labels:
            return nil
        }
    }

    private static func isClosing(_ action: EditAction, in board: BoardIndex) -> Bool {
        guard case .status(let status) = action else { return false }
        return isDone(status, in: board)
    }

    private static func isDone(_ status: String, in board: BoardIndex) -> Bool {
        status == "closed" || board.customCategories[status] == "done"
    }

    private static func reasons(for action: EditAction, on issue: Issue, in board: BoardIndex,
                                actor: String) -> Set<ConfirmationReason> {
        let closing = isClosing(action, in: board)
        let takesWorkAway = switch action {
        case .status(let status): closing || status == "open" || status == "deferred"
        case .assignee: true
        case .priority, .type, .addLabel, .removeLabel: false
        }

        var reasons: Set<ConfirmationReason> = []
        if takesWorkAway, issue.status == "in_progress", let holder = issue.assignee, holder != actor {
            reasons.insert(.inProgressUnder(holder))
        }
        if closing {
            reasons.formUnion(board.blockers(of: issue).map(ConfirmationReason.openBlocker))
            // As `bd` counts them: a custom "done" status does not finish a child.
            reasons.formUnion(board.children(of: issue.id)
                .filter { $0.status != "closed" }
                .map { .openChild($0.id) })
        }
        return reasons
    }

    /// The `bd` commands for an edit. `--force` switches off all of `bd`'s checks, so it goes only on the commands
    /// that refuse for a reason the user confirmed (`defer` and `claim` have nothing to force).
    private static func steps(for action: EditAction, on issue: Issue, in board: BoardIndex,
                              reasons: Set<ConfirmationReason>) -> [BdStep] {
        let id = issue.id
        let forced = !reasons.isEmpty
        // `bd` does not refuse a custom "done" status for the holder alone.
        let hasUnfinishedWork = reasons.contains {
            switch $0 {
            case .openBlocker, .openChild: true
            case .inProgressUnder: false
            }
        }
        func step(_ arguments: String..., mayForce: Bool = false) -> BdStep {
            BdStep(arguments + (mayForce && forced ? ["--force"] : []))
        }

        switch action {
        case .priority(let priority): return [step("update", id, "--priority=\(priority)")]
        case .type(let type): return [step("update", id, "--type=\(type)")]
        case .assignee(let name): return [step("update", id, "--assignee=\(name ?? "")", mayForce: true)]
        case .addLabel(let label):
            return [step("update", id, "--add-label=\(csv(normalizedLabel(label) ?? label))")]
        case .removeLabel(let label): return [step("update", id, "--remove-label=\(csv(label))")]
        case .status(let status):
            // `undefer` also drops the "defer until" date; `unclaim` also clears the assignee.
            let toOpen = switch issue.status {
            case "in_progress" where issue.assignee != nil: step("unclaim", id, mayForce: true)
            case "deferred": step("undefer", id)
            case "closed": step("reopen", id)
            default: step("update", id, "--status=open")
            }
            switch status {
            case "open": return [toOpen]
            // `bd` refuses to claim blocked, deferred and closed issues.
            case "in_progress": return (issue.status == "open" ? [] : [toOpen]) + [step("update", id, "--claim")]
            case "deferred": return [step("defer", id)]
            case "closed": return [step("close", id, mayForce: true)]
            default:
                let mayForce = isDone(status, in: board) && hasUnfinishedWork
                return [step("update", id, "--status=\(status)", mayForce: mayForce)]
            }
        }
    }

    /// `bd` reads label values as CSV, where a quote has to be quoted.
    private static func csv(_ value: String) -> String {
        value.contains("\"") ? "\"\(value.replacing("\"", with: "\"\""))\"" : value
    }
}
