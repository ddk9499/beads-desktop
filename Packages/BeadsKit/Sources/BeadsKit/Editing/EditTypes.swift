import Foundation

/// One change to one issue, as the user asked for it.
public enum EditAction: Hashable, Codable, Sendable {
    case priority(Int)
    case type(String)
    case status(String)
    /// `nil` = nobody.
    case assignee(String?)
    case addLabel(String)
    case removeLabel(String)

    public var field: EditField {
        switch self {
        case .priority: .priority
        case .type: .type
        case .status: .status
        case .assignee: .assignee
        case .addLabel, .removeLabel: .labels
        }
    }
}

public enum EditField: String, Hashable, Codable, Sendable, CaseIterable {
    case priority, type, status, assignee, labels
}

/// A reason to ask the user before an edit runs. One value per blocker/child, so "everything found now was
/// in the dialog the user confirmed" is a plain subset check.
public enum ConfirmationReason: Hashable, Codable, Sendable {
    case inProgressUnder(String)
    case openBlocker(String)
    case openChild(String)
}

/// The values the user was looking at when they made an edit.
public struct SeenValues: Hashable, Codable, Sendable {
    public let status: String
    public let assignee: String?
    public let priority: Int
    public let type: String

    public init(_ issue: Issue) {
        status = issue.status
        assignee = issue.assignee
        priority = issue.priority
        type = issue.issueType
    }
}

public struct IssueEdit: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let issueID: String
    public let action: EditAction
    public let seen: SeenValues
    public let confirmed: Set<ConfirmationReason>
    /// The user's name in beads for this project (`bd --actor`).
    public let actor: String
    public let createdAt: Date

    public init(id: UUID = UUID(), issueID: String, action: EditAction, seen: SeenValues,
                confirmed: Set<ConfirmationReason> = [], actor: String, createdAt: Date = .now) {
        self.id = id
        self.issueID = issueID
        self.action = action
        self.seen = seen
        self.confirmed = confirmed
        self.actor = actor
        self.createdAt = createdAt
    }
}

/// An edit that is not known to be on the remote yet.
public struct PendingEdit: Hashable, Codable, Sendable {
    public let edit: IssueEdit
    /// Dolt commit of the last push that included this edit. If the remote contains it, the edit has landed even
    /// though the push looked failed (for example, it timed out).
    public var attemptedCommit: String?

    public init(edit: IssueEdit, attemptedCommit: String? = nil) {
        self.edit = edit
        self.attemptedCommit = attemptedCommit
    }
}

/// Why a project cannot be edited.
public enum ReadOnlyReason: Hashable, Codable, Sendable {
    case schema(found: Int, supported: Int)
    case bdUnavailable(String)
    /// Any SQL in the database that `bd` did not create; the text says what was found.
    case unsafeDatabase(String)
    case noWriteAccess
}

public enum EditDropReason: Hashable, Sendable {
    /// The issue no longer exists.
    case gone
    /// Someone else changed a field the edit depends on; `now` is its current value.
    case changed(EditField, now: String)
    /// Not possible in the issue's current state, e.g. "Taken by alice".
    case notAllowed(String)
    /// New reasons to ask appeared after the user confirmed.
    case needsConfirmation(Set<ConfirmationReason>)
    /// `bd` refused, with its own words.
    case refusedByBd(String)
    /// The command succeeded but the value is not there.
    case notWritten
    case projectReadOnly(ReadOnlyReason)
}

public enum EditOutcome: Hashable, Sendable {
    /// The value is on the remote.
    case saved
    case dropped(EditDropReason)
}

/// Why sending stopped before every edit got an outcome.
public enum SendStop: Hashable, Sendable {
    /// Offline, timeout, too many rejections…: try again later.
    case retryLater(String)
    case readOnly(ReadOnlyReason)
}

/// Edits without an outcome stay pending.
public struct SendReport: Hashable, Sendable {
    public var outcomes: [UUID: EditOutcome]
    public var stop: SendStop?

    public init(outcomes: [UUID: EditOutcome] = [:], stop: SendStop? = nil) {
        self.outcomes = outcomes
        self.stop = stop
    }
}

/// One `bd` command line without global flags; `arguments[0]` is the subcommand.
public struct BdStep: Hashable, Sendable {
    public let arguments: [String]
    public init(_ arguments: [String]) { self.arguments = arguments }
}
