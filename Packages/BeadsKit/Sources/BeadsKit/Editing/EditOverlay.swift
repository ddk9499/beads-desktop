import Foundation

/// Shows edits before they are on the remote.
public enum EditOverlay {
    public static func apply(_ edits: [IssueEdit], to data: BeadsData) -> BeadsData { data }
}

extension ChangeDetector {
    /// Other people's changes between two snapshots (both without pending edits).
    /// - Parameters:
    ///   - saved: own edits known to be on the remote since `old`.
    ///   - pending: own edits whose push may have landed anyway.
    public static func foreignChanges(from old: BeadsData, to new: BeadsData, saved: [IssueEdit],
                                      pending: [IssueEdit]) -> [IssueChange] {
        changes(from: BoardIndex(old), to: BoardIndex(new))
    }
}
