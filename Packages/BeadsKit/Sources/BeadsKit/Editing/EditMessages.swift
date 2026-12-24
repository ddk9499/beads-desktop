import Foundation

/// User-facing texts for edits (English, like the rest of the UI).
public enum EditMessages {
    public static func dropped(_ edit: IssueEdit, _ reason: EditDropReason) -> String {
        let id = edit.issueID
        let notApplied = "Your change was not applied."
        return switch reason {
        case .gone: "\(id) no longer exists. \(notApplied)"
        case .changed(let field, let now):
            "\(id): \(field.rawValue) is now \(now) (changed by someone else). \(notApplied)"
        case .notAllowed(let text): "\(id): \(text). \(notApplied)"
        case .needsConfirmation(let reasons):
            "\(id) changed in the meantime: \(phrases(reasons).map(\.text).joined(separator: "; ")). \(notApplied)"
        case .refusedByBd(let text): "\(id): beads refused the change: \(text)"
        case .notWritten: "\(id): beads did not apply the change."
        case .projectReadOnly(let why): "\(id): your change was not saved. \(readOnly(why))"
        }
    }

    /// One notice for edits dropped together because the project became read-only.
    public static func droppedAll(_ edits: [IssueEdit], _ reason: ReadOnlyReason) -> String {
        let count = edits.count == 1 ? "1 change was" : "\(edits.count) changes were"
        let lines = edits.map { "• \($0.issueID): \(summary($0.action))" }
        return (["\(count) not saved. \(readOnly(reason))"] + lines).joined(separator: "\n")
    }

    public static func readOnly(_ reason: ReadOnlyReason) -> String {
        switch reason {
        case .schema(let found, let supported):
            "Read-only: this project uses beads schema \(found), the app edits schema \(supported)."
        case .bdUnavailable(let detail): "Read-only: the bundled bd does not work. \(detail)"
        case .unsafeDatabase(let detail): "Read-only: this database contains \(detail), which could run code."
        case .noWriteAccess: "Read-only: your SSH key has no write access to this repository."
        }
    }

    /// Title and message of the confirmation dialog.
    public static func confirmation(_ action: EditAction, on issue: Issue,
                                    reasons: Set<ConfirmationReason>) -> (title: String, message: String) {
        let id = issue.id
        let title = switch action {
        case .status("closed"): "Close \(id)?"
        case .status("open"): "Release \(id)?"
        case .status("deferred"): "Postpone \(id)?"
        case .status(let status): "Set \(id) to \(status)?"
        case .assignee: "Reassign \(id)?"
        // These never have reasons to ask.
        case .priority, .type, .addLabel, .removeLabel: "Change \(id)?"
        }
        // Names stay as written. Only the first letter otherwise: `capitalized` would rewrite ids.
        let sentences = phrases(reasons).map { phrase in
            let text = phrase.text
            return (phrase.startsWithName ? text : text.prefix(1).uppercased() + text.dropFirst()) + "."
        }
        return (title, sentences.joined(separator: " "))
    }

    /// One phrase per kind of reason: the holder, then blockers, then children.
    private static func phrases(_ reasons: Set<ConfirmationReason>) -> [(text: String, startsWithName: Bool)] {
        var holders: [String] = [], blockers: [String] = [], children: [String] = []
        for reason in reasons {
            switch reason {
            case .inProgressUnder(let name): holders.append(name)
            case .openBlocker(let id): blockers.append(id)
            case .openChild(let id): children.append(id)
            }
        }

        var phrases = holders.sorted().map { (text: "\($0) is working on it", startsWithName: true) }
        if !blockers.isEmpty { phrases.append((text: "blocked by \(list(blockers))", startsWithName: false)) }
        if !children.isEmpty {
            let count = children.count == 1 ? "1 child is" : "\(children.count) children are"
            phrases.append((text: "\(count) still open: \(list(children))", startsWithName: false))
        }
        return phrases
    }

    /// Sorted ids, cut after five.
    private static func list(_ ids: [String]) -> String {
        let shown = ids.sorted().prefix(5).joined(separator: ", ")
        return ids.count > 5 ? "\(shown) and \(ids.count - 5) more" : shown
    }

    private static func summary(_ action: EditAction) -> String {
        switch action {
        case .priority(let priority): "priority P\(priority)"
        case .type(let type): "type \(type)"
        case .status(let status): "status \(status)"
        case .assignee(let name): "assignee \(name ?? "nobody")"
        case .addLabel(let label): "add label \(EditRules.normalizedLabel(label) ?? label)"
        case .removeLabel(let label): "remove label \(label)"
        }
    }
}
