import Foundation

public struct EditNotice: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let text: String
    public init(id: UUID = UUID(), text: String) { self.id = id; self.text = text }
}

/// What a restart of the app must not forget.
public struct StoredEdits: Equatable, Sendable {
    /// Not known to be on the remote.
    public var waiting: [PendingEdit]
    /// On the remote but not in the shown snapshot yet. Without them the next sync would take the user's own changes for
    /// somebody else's.
    public var saved: [IssueEdit]

    public init(waiting: [PendingEdit] = [], saved: [IssueEdit] = []) {
        self.waiting = waiting
        self.saved = saved
    }

    public var isEmpty: Bool { waiting.isEmpty && saved.isEmpty }
}

/// Pending edits of one project and everything the UI shows about them. A value type without I/O: the app
/// drives it and persists `stored`.
public struct EditQueue: Sendable {
    private static let firstRetryDelay: TimeInterval = 30
    private static let longestRetryDelay: TimeInterval = 600

    /// Not known to be on the remote.
    public private(set) var waiting: [PendingEdit]
    /// On the remote but not in the shown snapshot yet.
    public private(set) var saved: [IssueEdit]
    public private(set) var notices: [EditNotice] = []
    /// Ids handed out by `beginSend` and not finished; non-empty while a send is running.
    public private(set) var inFlight: Set<UUID> = []
    /// Last send error, until the next successful send.
    public private(set) var failure: String?
    public private(set) var nextAttempt: Date?
    /// Failed sends in a row; sets the delay before the next one.
    private var failureCount = 0

    public init(_ stored: StoredEdits = StoredEdits()) {
        waiting = stored.waiting
        saved = stored.saved
    }

    public var stored: StoredEdits { StoredEdits(waiting: waiting, saved: saved) }
    public var isSending: Bool { !inFlight.isEmpty }
    /// Edits to show on top of the snapshot, oldest first.
    public var overlay: [IssueEdit] { saved + waiting.map(\.edit) }
    public var pendingIssueIDs: Set<String> { Set(waiting.map(\.edit.issueID)) }

    public mutating func add(_ edit: IssueEdit) {
        waiting.append(PendingEdit(edit: edit))
        nextAttempt = nil
    }

    /// Whether a send should start now.
    public func isDue(now: Date) -> Bool {
        !isSending && !waiting.isEmpty && nextAttempt.map { $0 <= now } != false
    }

    /// Marks everything waiting as in flight and returns it; empty if a send is running.
    public mutating func beginSend() -> [PendingEdit] {
        guard !isSending else { return [] }
        inFlight = Set(waiting.map(\.edit.id))
        return waiting
    }

    public mutating func willPush(_ ids: [UUID], commit: String) {
        let pushed = Set(ids)
        for index in waiting.indices where pushed.contains(waiting[index].edit.id) {
            waiting[index].attemptedCommit = commit
        }
    }

    public mutating func finish(_ report: SendReport, now: Date) {
        // Only what this send was given: edits added meanwhile have no say in it.
        var left: [PendingEdit] = []
        for pending in waiting {
            switch inFlight.contains(pending.edit.id) ? report.outcomes[pending.edit.id] : nil {
            case .saved: saved.append(pending.edit)
            case .dropped(let reason): note(EditMessages.dropped(pending.edit, reason))
            case nil: left.append(pending)
            }
        }
        waiting = left
        inFlight = []
        switch report.stop {
        case .retryLater(let message) where !waiting.isEmpty:
            failureCount += 1
            failure = message
            let doubled = Self.firstRetryDelay * pow(2, Double(failureCount - 1))
            nextAttempt = now + min(doubled, Self.longestRetryDelay)
        case .readOnly(let reason):
            dropAll(reason)
        case .retryLater, nil: // nothing to retry means no banner either
            clearFailure()
        }
    }

    /// The app came to the front or the user pressed Retry.
    public mutating func retryNow() { nextAttempt = nil }

    /// Drops everything that is not in flight (the user pressed Discard).
    public mutating func discard() {
        waiting.removeAll { !inFlight.contains($0.edit.id) }
        clearFailure()
    }

    /// Drops everything that is not in flight, with one notice listing the edits. Edits in flight may already be
    /// on the remote, so `finish` settles them; after a send that ended without `.readOnly`, call this again for
    /// those it left waiting.
    public mutating func dropAll(_ reason: ReadOnlyReason) {
        let dropped = waiting.filter { !inFlight.contains($0.edit.id) }
        if !dropped.isEmpty { note(EditMessages.droppedAll(dropped.map(\.edit), reason)) }
        discard()
    }

    /// A sync that started after these edits were saved has finished.
    public mutating func synced(_ ids: Set<UUID>) { saved.removeAll { ids.contains($0.id) } }

    /// Adds a notice that is not about a sent edit, e.g. "bd-12: Taken by alice."
    public mutating func note(_ text: String) { notices.append(EditNotice(text: text)) }

    public mutating func dismissNotice(_ id: UUID) { notices.removeAll { $0.id == id } }

    private mutating func clearFailure() {
        failure = nil
        failureCount = 0
        nextAttempt = nil
    }
}

/// The stored edits could not be read; they are not lost, but they will not be sent.
public struct UnreadableEditsFile: Error, Sendable {
    public let keptAs: URL
}

/// `projects/<id>/pending-edits.json`.
public struct PendingEditsStore: Sendable {
    private static let version = 1

    /// Read first, so that a file of another version is not judged by this version's shape.
    private struct Header: Decodable { let version: Int }
    /// `saved` came later. The version stayed: another one would make older versions of the app set the file aside and
    /// tell the user that edits were not sent.
    private struct File: Codable { let version: Int; let edits: [PendingEdit]; let saved: [IssueEdit]? }

    let url: URL
    public init(projectDir: URL) { url = projectDir.appending(path: "pending-edits.json") }

    /// A file this version can't read is set aside rather than overwritten by the next `save`, and reported
    /// once by throwing `UnreadableEditsFile`, so that the user learns about the edits in it.
    public func load() throws -> StoredEdits {
        guard FileManager.default.fileExists(atPath: url.path) else { return StoredEdits() }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            if try decoder.decode(Header.self, from: data).version == Self.version {
                let file = try decoder.decode(File.self, from: data)
                return StoredEdits(waiting: file.edits, saved: file.saved ?? [])
            }
        } catch {
            // Damaged: set aside below, like a file of another version.
        }
        let aside = url.deletingLastPathComponent().appending(path: "pending-edits.unreadable.json")
        // rename(2) replaces an older file in one step.
        // If even the rename fails, the file is still where it was: report that path.
        throw UnreadableEditsFile(keptAs: rename(url.path, aside.path) == 0 ? aside : url)
    }

    public func save(_ edits: StoredEdits) throws {
        let fm = FileManager.default
        guard !edits.isEmpty else {
            do { try fm.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
            return
        }
        let data = try JSONEncoder().encode(File(version: Self.version, edits: edits.waiting, saved: edits.saved))
        // Written next to the target and renamed over it: atomic. Created with its mode, so never readable by others.
        let staging = url.appendingPathExtension("tmp")
        try? fm.removeItem(at: staging)
        let descriptor = open(staging.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw Self.lastError() }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(staging.path, url.path) == 0 else { throw Self.lastError() }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
