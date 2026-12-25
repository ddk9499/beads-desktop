import Foundation

/// Shows edits before they are on the remote.
public enum EditOverlay {
    /// The data as it will look once `edits` are saved, applied in order. Edits of unknown issues are skipped.
    /// Linear in the size of the data: this runs on every click.
    public static func apply(_ edits: [IssueEdit], to data: BeadsData) -> BeadsData {
        guard !edits.isEmpty else { return data }
        let originals = states(of: edits, in: data)
        var states = originals
        for edit in edits { states[edit.issueID]?.apply(edit) }

        let issues = data.issues.map { states[$0.id]?.written(to: $0) ?? $0 }
        let kept = data.labels.filter { states[$0.issueID]?.labels.contains($0.label) ?? true }
        let added = states.flatMap { id, state in
            state.labels.subtracting(originals[id]?.labels ?? []).map { Label(issueID: id, label: $0) }
        }
        return BeadsData(commit: data.commit, schemaVersion: data.schemaVersion, issues: issues,
                         dependencies: data.dependencies, labels: kept + added, customStatuses: data.customStatuses,
                         tables: data.tables, skippedRows: data.skippedRows,
                         externallyBlocked: data.externallyBlocked)
    }

    /// The editable values of the issues named by `edits`; issues that `data` does not have are left out.
    fileprivate static func states(of edits: [IssueEdit], in data: BeadsData) -> [String: State] {
        let ids = Set(edits.map(\.issueID))
        var labels: [String: Set<String>] = [:]
        for label in data.labels where ids.contains(label.issueID) {
            labels[label.issueID, default: []].insert(label.label)
        }
        var states: [String: State] = [:]
        for issue in data.issues where ids.contains(issue.id) {
            states[issue.id] = State(issue, labels: labels[issue.id] ?? [])
        }
        return states
    }

    /// What an edit can touch in one issue.
    fileprivate struct State {
        var status: String
        var assignee: String?
        var priority: Int
        var type: String
        var labels: Set<String>
        var updatedAt: Date?
        var closedAt: Date?

        init(_ issue: Issue, labels: Set<String>) {
            status = issue.status
            assignee = issue.assignee
            priority = issue.priority
            type = issue.issueType
            self.labels = labels
            updatedAt = issue.updatedAt
            closedAt = issue.closedAt
        }

        mutating func apply(_ edit: IssueEdit) {
            switch edit.action {
            case .priority(let value): priority = value
            case .type(let value): type = value
            case .status(let value):
                // As `bd` does it: claiming takes the issue, releasing a claimed one gives it up.
                if value == "in_progress" {
                    assignee = edit.actor
                } else if value == "open", status == "in_progress" {
                    assignee = nil
                }
                closedAt = value == "closed" ? edit.createdAt : nil
                status = value
            case .assignee(let value): assignee = value
            case .addLabel(let label): labels.insert(label)
            case .removeLabel(let label): labels.remove(label)
            }
            updatedAt = edit.createdAt
        }

        /// Whether the values a user sets are equal. The dates follow from the edit itself and say nothing.
        func hasSameValues(as other: State) -> Bool {
            status == other.status && assignee == other.assignee && priority == other.priority
                && type == other.type && labels == other.labels
        }

        func written(to issue: Issue) -> Issue {
            Issue(id: issue.id, title: issue.title, status: status, priority: priority, issueType: type,
                  assignee: assignee, owner: issue.owner, createdBy: issue.createdBy, createdAt: issue.createdAt,
                  updatedAt: updatedAt, closedAt: closedAt, pinned: issue.pinned)
        }
    }
}

extension ChangeDetector {
    /// Other people's changes between two snapshots (both without pending edits).
    /// - Parameters:
    ///   - saved: own edits known to be on the remote since `old`.
    ///   - pending: own edits whose push may have landed anyway.
    public static func foreignChanges(from old: BeadsData, to new: BeadsData, saved: [IssueEdit],
                                      pending: [IssueEdit]) -> [IssueChange] {
        // A push carries all edits made until then, so per issue the longest run of pending edits, from the first one
        // on, that `new` contains has landed. Only the whole run counts: a later edit may overwrite an earlier one.
        // An issue that is gone contains nothing.
        let current = EditOverlay.states(of: pending, in: new)
        var replayed = current
        var unconfirmed: [String: [IssueEdit]] = [:]
        var landed: [IssueEdit] = []
        for edit in pending {
            guard let state = current[edit.issueID] else { continue }
            replayed[edit.issueID]?.apply(edit)
            unconfirmed[edit.issueID, default: []].append(edit)
            if replayed[edit.issueID]?.hasSameValues(as: state) == true {
                landed += unconfirmed.removeValue(forKey: edit.issueID) ?? []
            }
        }
        let baseline = EditOverlay.apply(saved + landed, to: old)
        return changes(from: BoardIndex(baseline), to: BoardIndex(new))
    }
}
