import BeadsKit
import SwiftUI

/// Everything the views need to edit issues of the shown project. `ProjectView` supplies it; the default is
/// read-only, so a view without it shows plain text.
struct IssueEditing {
    /// `nil` = editing is possible. Otherwise one line for the inspector.
    var readOnlyText: String?
    /// Shown as "How to upgrade a project…" next to the text.
    var readOnlyHelp: URL?
    /// Issues with changes that are not on the remote yet.
    var pendingIssueIDs: Set<String> = []
    /// The user's name in beads; `nil` until the first edit in this project.
    var actorName: String?
    /// Starts an edit: asks for a name or a confirmation if needed, then shows the change at once.
    var perform: @MainActor (EditAction, Issue) -> Void = { _, _ in }

    var isEditable: Bool { readOnlyText == nil }

    static let unavailable = IssueEditing(readOnlyText: "")
}

extension EnvironmentValues {
    @Entry var issueEditing = IssueEditing.unavailable
}
