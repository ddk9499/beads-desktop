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
    public static func statusOptions(_ board: BoardIndex) -> [String] { [] }
    public static func typeOptions(_ board: BoardIndex) -> [String] { [] }
    public static func canEdit(_ field: EditField, of issue: Issue) -> Bool { false }
    /// Trimmed label, or `nil` if it is not a valid one.
    public static func normalizedLabel(_ raw: String) -> String? { nil }
    /// Status to set when the card is dropped on the column; `nil` = the column does not accept the card.
    public static func wantedStatus(dropping issue: Issue, on column: BoardColumn, in board: BoardIndex) -> String? { nil }
    public static func isSatisfied(_ action: EditAction, by issue: Issue, labels: [String], actor: String) -> Bool { false }
    public static func decide(_ action: EditAction, on issue: Issue, in board: BoardIndex, actor: String) -> EditDecision { .nothing }
    public static func check(_ edit: IssueEdit, in board: BoardIndex) -> EditCheck { .done }
}
