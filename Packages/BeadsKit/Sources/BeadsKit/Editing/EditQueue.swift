import Foundation

public struct EditNotice: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let text: String
    public init(id: UUID = UUID(), text: String) { self.id = id; self.text = text }
}

/// Pending edits of one project and everything the UI shows about them. A value type without I/O: the app
/// drives it and persists `waiting`.
public struct EditQueue: Sendable {
    /// Not known to be on the remote; persisted.
    public private(set) var waiting: [PendingEdit]
    /// On the remote but not in the shown snapshot yet; memory only.
    public private(set) var saved: [IssueEdit] = []
    public private(set) var notices: [EditNotice] = []
    /// Ids handed out by `beginSend` and not finished; non-empty while a send is running.
    public private(set) var inFlight: Set<UUID> = []
    /// Last send error, until the next successful send.
    public private(set) var failure: String?
    public private(set) var nextAttempt: Date?

    public init(waiting: [PendingEdit] = []) { self.waiting = waiting }

    public var isSending: Bool { !inFlight.isEmpty }
    /// Edits to show on top of the snapshot, oldest first.
    public var overlay: [IssueEdit] { [] }
    public var pendingIssueIDs: Set<String> { [] }

    public mutating func add(_ edit: IssueEdit) {}
    /// Whether a send should start now.
    public func isDue(now: Date) -> Bool { false }
    /// Marks everything waiting as in flight and returns it; empty if a send is running.
    public mutating func beginSend() -> [PendingEdit] { [] }
    public mutating func willPush(_ ids: [UUID], commit: String) {}
    public mutating func finish(_ report: SendReport, now: Date) {}
    /// The app came to the front or the user pressed Retry.
    public mutating func retryNow() {}
    /// Drops everything that is not in flight (the user pressed Discard).
    public mutating func discard() {}
    /// Drops everything with one notice listing the edits.
    public mutating func dropAll(_ reason: ReadOnlyReason) {}
    /// A sync that started after these edits were saved has finished.
    public mutating func synced(_ ids: Set<UUID>) {}
    /// Adds a notice that is not about a sent edit, e.g. "bd-12: Taken by alice."
    public mutating func note(_ text: String) {}
    public mutating func dismissNotice(_ id: UUID) {}
}

/// `projects/<id>/pending-edits.json`.
public struct PendingEditsStore: Sendable {
    let url: URL
    public init(projectDir: URL) { url = projectDir.appending(path: "pending-edits.json") }
    public func load() -> [PendingEdit] { [] }
    public func save(_ edits: [PendingEdit]) throws {}
}
