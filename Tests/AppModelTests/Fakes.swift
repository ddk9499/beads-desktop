import BeadsKit
import Foundation

/// Holds everybody who comes to it until it is opened.
@MainActor
final class Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// A repository that exists only in memory, with the sync and the send that reach it.
@MainActor
final class FakeRemote {
    enum Event: Equatable {
        case syncBegan, syncEnded, syncCancelled
        case sendBegan(edits: Int), pushed, sendEnded, sendCancelled
        case folderRemoved
    }

    /// What is on the remote. Setting it is a push by somebody else.
    var data: BeadsData { didSet { version += 1 } }
    /// What was done, in order.
    private(set) var events: [Event] = []

    /// Holds syncs that have already looked at the remote.
    var syncGate: Gate?
    /// Holds sends before they do anything.
    var sendGate: Gate?
    /// Holds sends whose push has arrived.
    var pushedGate: Gate?
    /// Lets every sync fail.
    var syncProblem: (any Error)?
    /// Stops every send before it does anything.
    var sendStop: SendStop?
    /// Keys (`nil` = the default one) that may read but not write.
    var readOnlyKeys: Set<String?> = []
    /// Keys that may not even read.
    var refusedKeys: Set<String?> = []

    private let paths: AppPaths
    private var version = 1
    private var pushedCommits: Set<String> = []
    /// Downloaded snapshots by commit. They outlive the app, like the real ones on disk.
    private var snapshots: [String: BeadsData] = [:]

    init(_ data: BeadsData, paths: AppPaths) {
        self.data = data
        self.paths = paths
    }

    func forgetEvents() { events = [] }

    private var commit: String { "commit-\(version)" }
    private func snapshotURL(_ commit: String) -> URL { URL(filePath: "/snapshots/\(commit)") }
}

extension FakeRemote: ProjectSyncing {
    func loadCached(_ project: Project) async throws -> (BeadsData, URL)? {
        guard let commit = project.lastCommit, let data = snapshots[commit] else { return nil }
        return (data, snapshotURL(commit))
    }

    /// Like the real one it stops when the caller is cancelled, but not at once: git needs a moment to end.
    func sync(_ project: Project) async throws -> SyncOutcome {
        events.append(.syncBegan)
        let found = data.at(commit)
        await syncGate?.pass()
        guard !Task.isCancelled else {
            events.append(.syncCancelled)
            throw CancellationError()
        }
        events.append(.syncEnded)
        if let syncProblem { throw syncProblem }
        if refusedKeys.contains(project.identity.privateKeyPath) { throw RemoteError.repositoryNotFound }
        if found.commit == project.lastCommit, snapshots[found.commit] != nil { return .unchanged(commit: found.commit) }
        snapshots[found.commit] = found
        try? FileManager.default.createDirectory(at: paths.projectDir(project.id), withIntermediateDirectories: false)
        return .updated(found, snapshot: snapshotURL(found.commit), refID: found.commit)
    }

    func remove(_ projectID: UUID) async {
        events.append(.folderRemoved)
        try? FileManager.default.removeItem(at: paths.projectDir(projectID))
    }

    func removeOrphans(keeping ids: Set<UUID>) async {}
}

/// Judges edits by the same rules as the real sender, but writes them without `bd`.
extension FakeRemote: EditSending {
    func send(_ edits: [PendingEdit], project: Project,
              willPush: @Sendable ([UUID], String) async -> Void) async -> SendReport {
        events.append(.sendBegan(edits: edits.count))
        await sendGate?.pass()
        let key = project.identity.privateKeyPath
        let problem: SendStop? = refusedKeys.contains(key) ? .retryLater("Repository not found")
            : readOnlyKeys.contains(key) ? .readOnly(.noWriteAccess) : nil
        if let stop = sendStop ?? problem {
            events.append(.sendEnded)
            return SendReport(stop: stop)
        }

        var report = SendReport()
        var changed = data
        var pushed: [UUID] = []
        for pending in edits {
            let edit = pending.edit
            if let commit = pending.attemptedCommit, pushedCommits.contains(commit) {
                report.outcomes[edit.id] = .saved
                continue
            }
            switch EditRules.check(edit, in: BoardIndex(changed)) {
            case .done:
                report.outcomes[edit.id] = .saved
            case let .drop(reason):
                report.outcomes[edit.id] = .dropped(reason)
            case .run:
                changed = EditOverlay.apply([edit], to: changed)
                report.outcomes[edit.id] = .saved
                pushed.append(edit.id)
            }
        }
        if !pushed.isEmpty {
            await willPush(pushed, "commit-\(version + 1)")
            guard !Task.isCancelled else {
                events.append(.sendCancelled)
                return SendReport(stop: .retryLater("Sending was stopped."))
            }
            data = changed
            pushedCommits.insert(commit)
            events.append(.pushed)
            await pushedGate?.pass()
        }
        events.append(.sendEnded)
        return report
    }
}

/// `bd`, git and dolt as far as the self-check at launch sees them.
@MainActor
final class FakeTools {
    /// Errors of the next checks of `bd`, one each. After them it works.
    var bdProblems: [any Error] = []
    private(set) var bdChecks = 0
    var gitProblem: (any Error)?
    var gitName: String?

    func forgetChecks() { bdChecks = 0 }

    func bdInfo() throws -> BdInfo {
        bdChecks += 1
        if !bdProblems.isEmpty { throw bdProblems.removeFirst() }
        return BdInfo(version: "1.4.2", schema: 74)
    }

    func checkGitAndDolt() throws {
        if let gitProblem { throw gitProblem }
    }
}

@MainActor
final class FakeNotifier: ChangeNotifying {
    var onOpen: ((UUID, String?) -> Void)?
    private(set) var hasAskedForPermission = false
    private(set) var posted: [IssueChange] = []

    func requestAuthorizationIfNeeded() async { hasAskedForPermission = true }
    func post(_ changes: [IssueChange], project: Project) { posted += changes }
}

/// Time that passes only when a test says so.
@MainActor
final class FakeClock {
    private(set) var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var pauses: [(length: Duration, end: CheckedContinuation<Void, Never>)] = []

    /// A pause that no test ends lasts until the test process quits.
    func sleep(_ length: Duration) async {
        await withCheckedContinuation { pauses.append((length, $0)) }
    }

    /// Time passes, but nobody who waits for it notices yet: the Mac was asleep, for example.
    func advance(by seconds: TimeInterval) { now += seconds }

    /// Waits until the app makes a pause of this length, and lets it pass.
    func endPause(of seconds: Int) async throws {
        let length = Duration.seconds(seconds)
        try await until("the app pauses for \(seconds) s") { pauses.contains { $0.length == length } }
        now += TimeInterval(seconds)
        let ended = pauses.filter { $0.length == length }
        pauses.removeAll { $0.length == length }
        ended.forEach { $0.end.resume() }
    }
}

/// Makes boards like the app does, but can hold some of them.
@MainActor
final class FakeBoardBuilder {
    /// Holds boards that show this many edits.
    var gates: [Int: Gate] = [:]

    func build(_ edits: [IssueEdit], _ data: BeadsData) async -> BoardIndex {
        await gates[edits.count]?.pass()
        return BoardIndex(EditOverlay.apply(edits, to: data))
    }
}
