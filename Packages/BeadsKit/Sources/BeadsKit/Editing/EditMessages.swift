import Foundation

/// User-facing texts for edits (English, like the rest of the UI).
public enum EditMessages {
    public static func dropped(_ edit: IssueEdit, _ reason: EditDropReason) -> String { "" }
    /// One notice for edits dropped together because the project became read-only.
    public static func droppedAll(_ edits: [IssueEdit], _ reason: ReadOnlyReason) -> String { "" }
    public static func readOnly(_ reason: ReadOnlyReason) -> String { "" }
    /// Title and message of the confirmation dialog.
    public static func confirmation(_ action: EditAction, on issue: Issue,
                                    reasons: Set<ConfirmationReason>) -> (title: String, message: String) { ("", "") }
}
