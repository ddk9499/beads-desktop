import BeadsKit
import Foundation
import Observation
import SwiftUI

@MainActor @Observable
final class AppModel {
    /// Per-project UI state. Data and errors are independent: a failed refresh keeps showing the last snapshot.
    struct ProjectState {
        /// The last snapshot as it was read, without the user's own edits.
        var data: BeadsData?
        /// What the views show: `data` with the user's edits on top.
        var board: BoardIndex?
        /// Number of the rebuild that made `board`.
        var boardRevision = 0
        var snapshot: URL?
        var isSyncing = false
        var error: String?
    }

    /// Result of the "Check access" step in the Add Project sheet.
    struct AccessCheck {
        var account: Result<String, Error>
        var data: Result<String?, Error>
    }

    struct RecentChange: Hashable {
        let kind: IssueChange.Kind
        let at: Date
    }

    struct FocusRequest: Equatable {
        let project: UUID
        let issue: String?
    }

    private(set) var projects: [Project] = []
    private(set) var states: [UUID: ProjectState] = [:]
    /// Issues changed by recent refreshes, per project: issue id → (what, when). Drives card highlights.
    private(set) var recentChanges: [UUID: [String: RecentChange]] = [:]
    /// Set when something (a notification click) asks to show a project/issue; views consume and clear it.
    var focusRequest: FocusRequest?
    /// Fatal setup problem (no data folder / no bundled dolt): nothing can work.
    private(set) var setupError: String?
    /// Non-fatal: git or dolt failed their self-check; cached data is still shown.
    private(set) var toolWarning: String?

    /// How long a changed card stays highlighted.
    static let highlightDuration: TimeInterval = 10 * 60

    @ObservationIgnored private var scheduler: PollScheduler
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// One running sync per project; later callers await the same task (coalescing happens here, so a change
    /// set is computed and notified exactly once).
    @ObservationIgnored private(set) var syncTasks: [UUID: Task<Void, Never>] = [:]
    /// Last successful sync per project (memory only: persisting it would rewrite projects.json on every poll).
    private(set) var lastSync: [UUID: Date] = [:]
    @ObservationIgnored private var lastBoardRevision = 0

    // Editing: driven by AppModel+Editing.swift, but an extension can't hold stored properties.

    /// The user's edits. Every project in the list has a queue; a removed one has none.
    var edits: [UUID: EditQueue] = [:]
    var editTools = EditTools.checking
    /// Projects that turned out read-only during a send; remembered until the app restarts.
    var lockedProjects: [UUID: ReadOnlyReason] = [:]
    /// The running send of a project, at most one.
    @ObservationIgnored var sendTasks: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored let services: AppServices
    @ObservationIgnored private var service: (any ProjectSyncing)?
    @ObservationIgnored private var projectsFile: ProjectsFile?
    @ObservationIgnored private(set) var env: ToolEnvironment?

    init(services: AppServices) {
        self.services = services
        scheduler = PollScheduler(interval: services.pollInterval)
        // Before anything async: a click on a notification may be what launched the app.
        services.notifier.onOpen = { [weak self] project, issue in
            self?.focusRequest = FocusRequest(project: project, issue: issue)
        }
    }

    func start() async {
        do {
            let env = try services.environment()
            self.env = env
            service = services.makeSync(env)
            projectsFile = ProjectsFile(url: env.paths.projectsFile)
            projects = try projectsFile?.load() ?? []
            loadEdits(env.paths)
        } catch {
            setupError = "\(error)"
            return
        }

        // Show cached data and start refreshing right away; nothing below waits for the network.
        for project in projects {
            Task { await loadCachedThenSync(project.id) }
        }
        startPolling()
        Task { await services.notifier.requestAuthorizationIfNeeded() }
        if let service { await service.removeOrphans(keeping: Set(projects.map(\.id))) }
        await checkTools()
    }

    /// Self-check of git, dolt and bd. A failure is reported but doesn't stop cached data from showing.
    private func checkTools() async {
        guard let env else { return }
        async let editingProblem = checkEditTools(env)
        do {
            try await services.checkGitAndDolt(env)
            toolWarning = nil
        } catch {
            toolWarning = "\(error)"
        }
        // Later than the others if bd needs another try.
        if let problem = await editingProblem {
            toolWarning = [toolWarning, problem].compactMap(\.self).joined(separator: "\n")
        }
    }

    // MARK: - Polling

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self, services] in
            while !Task.isCancelled {
                let interval = services.pollInterval
                try? await services.sleep(.seconds(interval > 0 ? min(interval, 15) : 15))
                guard let self else { return }
                self.scheduler.interval = services.pollInterval
                self.syncDue(minAge: nil)
                for project in self.projects { self.advanceEdits(project.id) }
            }
        }
    }

    /// Starts (without waiting) syncs for projects the scheduler says are due.
    private func syncDue(minAge: TimeInterval?) {
        let ids = projects.map(\.id), busy = Set(syncTasks.keys), now = services.now()
        var due = Set(scheduler.due(ids, now: now, minAge: minAge, busy: busy))
        // Saved edits wait for a sync that finds them on the remote. If the one after the send failed, it is
        // repeated, in manual mode too.
        due.formUnion(ids.filter {
            edits[$0]?.saved.isEmpty == false && !busy.contains($0) && (scheduler.retryAt($0) ?? .distantPast) <= now
        })
        for id in due { startSync(id) }
    }

    /// App came to the front: refresh anything not synced in the last few seconds (not in manual mode), and
    /// send what still waits.
    func appDidBecomeActive() {
        scheduler.interval = services.pollInterval
        syncDue(minAge: 10)
        for project in projects { retryEdits(project.id) }
    }

    func state(of id: UUID) -> ProjectState { states[id] ?? ProjectState() }

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    // MARK: - Projects

    func addProject(address: String, keyPath: String?) async throws -> Project {
        let remote = try RemoteURL.parse(address)
        if let existing = projects.first(where: { $0.remote == remote }) {
            try changeKey(of: existing.id, to: keyPath)
            return existing
        }
        let project = Project(remote: remote, identity: SSHIdentity(privateKeyPath: keyPath))
        try save(projects + [project])
        edits[project.id] = EditQueue()
        Task { await sync(project.id) }
        return project
    }

    /// Uses another SSH key from now on, and tries again what the old one may not have been allowed to do.
    func changeKey(of id: UUID, to keyPath: String?) throws {
        let identity = SSHIdentity(privateKeyPath: keyPath)
        guard let project = project(id), project.identity != identity else { return }
        try update(id) { $0.identity = identity }
        if lockedProjects[id] == .noWriteAccess { lockedProjects[id] = nil }
        retryEdits(id)
        startFreshSync(id)
    }

    /// Removes the project from the list now; its running sync and send are cancelled and awaited before its
    /// data folder is deleted, so nothing is recreated afterwards. If the list can't be saved, everything stays as it is.
    func removeProject(_ id: UUID) {
        guard let project = project(id) else { return }
        do {
            try save(projects.filter { $0.id != id })
        } catch {
            note("\(project.displayName) was not removed. \(error)", in: id)
            return
        }
        states[id] = nil
        recentChanges[id] = nil
        lastSync[id] = nil
        scheduler.forget(id)
        let running = syncTasks[id]
        running?.cancel()
        let sending = forgetEdits(id)
        Task {
            await running?.value
            await sending?.value
            await service?.remove(id)
        }
    }

    /// The user has dragged projects to another place; the parameters are those of `onMove`. If the list can't be saved,
    /// the order stays as it is.
    func moveProjects(from offsets: IndexSet, to destination: Int) {
        var changed = projects
        changed.move(fromOffsets: offsets, toOffset: destination)
        guard changed != projects else { return }
        do {
            try save(changed)
        } catch {
            for project in offsets.map({ projects[$0] }) {
                note("\(project.displayName) was not moved. \(error)", in: project.id)
            }
        }
    }

    func checkAccess(address: String, keyPath: String?) async throws -> AccessCheck {
        guard let env else { throw CocoaError(.featureUnsupported) }
        let remote = try RemoteURL.parse(address)
        let identity = SSHIdentity(privateKeyPath: keyPath)
        async let account = Result { try await SSHProbe(env: env).account(on: remote, identity: identity) }
        async let data = Result { try await GitClient(env: env).remoteDataRef(remote, identity: identity) }
        return await AccessCheck(account: account, data: data)
    }

    // MARK: - Sync

    func loadCachedThenSync(_ id: UUID) async {
        guard let service, let project = project(id) else { return }
        // Looked at again after reading: a sync may have been faster, and its data is newer.
        if state(of: id).data == nil, let (data, url) = try? await service.loadCached(project),
           state(of: id).data == nil {
            await apply(data, snapshot: url, to: id)
        }
        await sync(id)
    }

    func syncAll() async {
        await withTaskGroup(of: Void.self) { group in
            for project in projects { group.addTask { await self.sync(project.id) } }
        }
    }

    /// Syncs a project; concurrent calls for the same project share one run.
    func sync(_ id: UUID) async { await startSync(id).value }

    /// A sync and a send of one project never overlap: a snapshot fetched while a push lands could contain an edit
    /// that doesn't count as saved yet. So this run waits for a send that is under way (and shows as syncing
    /// meanwhile), and no send starts until it is over.
    @discardableResult
    func startSync(_ id: UUID) -> Task<Void, Never> {
        if let running = syncTasks[id] { return running }
        let task = Task {
            await sendTasks[id]?.value
            await performSync(id)
            states[id]?.isSyncing = false
            syncTasks[id] = nil
            advanceEdits(id)
        }
        syncTasks[id] = task
        if project(id) != nil { states[id, default: ProjectState()].isSyncing = true }
        return task
    }

    /// A sync that looks at the remote after this call. One that is already running may have looked before.
    func startFreshSync(_ id: UUID) {
        Task {
            await syncTasks[id]?.value
            if project(id) != nil { startSync(id) }
        }
    }

    private func performSync(_ id: UUID) async {
        guard let service, let project = project(id) else { return }
        // On the remote before this run looks at it, so whatever it finds contains them.
        let saved = edits[id]?.saved ?? []
        do {
            switch try await service.sync(project) {
            case .unchanged:
                let shown = state(of: id)
                if let data = shown.data, let url = shown.snapshot {
                    if !saved.isEmpty { await apply(data, snapshot: url, synced: saved, to: id) }
                } else if let (data, url) = try await service.loadCached(project) {
                    await apply(data, snapshot: url, synced: saved, to: id)
                }
            case let .updated(data, snapshot, refID):
                let previous = state(of: id).data
                let waiting = edits[id]?.waiting.map(\.edit) ?? []
                // Before the edits in it are forgotten: the next start shows this snapshot, or the older one with the edits.
                // If it can't be saved, this sync has failed, and the next one finds the same snapshot again.
                try update(id) {
                    $0.lastCommit = data.commit
                    $0.lastRefID = refID
                }
                await apply(data, snapshot: snapshot, synced: saved, to: id)
                if let previous {
                    let changes = await Task.detached(priority: .userInitiated) {
                        ChangeDetector.foreignChanges(from: previous, to: data, saved: saved, pending: waiting)
                    }.value
                    noteChanges(changes, project: id)
                }
            }
            guard self.project(id) != nil else { return }
            lastSync[id] = services.now()
            states[id]?.error = nil
            scheduler.record(id, success: true, now: services.now())
        } catch is CancellationError {
            return
        } catch ProcessError.cancelled {
            return
        } catch {
            // Removed meanwhile, or the error is the old key's and another sync follows.
            guard self.project(id)?.identity == project.identity else { return }
            states[id, default: ProjectState()].error = "\(error)"
            scheduler.record(id, success: false, now: services.now())
        }
    }

    private func noteChanges(_ changes: [IssueChange], project id: UUID) {
        guard !changes.isEmpty, let project = project(id) else { return }
        let now = services.now()
        var recent = (recentChanges[id] ?? [:]).filter { now.timeIntervalSince($0.value.at) < Self.highlightDuration }
        for change in changes where recent[change.issue.id] == nil || change.kind != .reassigned {
            recent[change.issue.id] = RecentChange(kind: change.kind, at: now)
        }
        recentChanges[id] = recent
        services.notifier.post(changes, project: project)
    }

    /// Takes over a snapshot and forgets the edits it is known to contain in one step, so the board never
    /// shows one without the other.
    private func apply(_ data: BeadsData, snapshot: URL, synced: [IssueEdit] = [], to id: UUID) async {
        guard project(id) != nil else { return }
        states[id, default: ProjectState()].data = data
        states[id]?.snapshot = snapshot
        forgetSynced(synced, in: id)
        await rebuildBoard(id)?.value
    }

    /// Starts rebuilding the board from the last snapshot and the user's edits. A rebuild that finishes late
    /// never replaces a newer one.
    @discardableResult
    func rebuildBoard(_ id: UUID) -> Task<Void, Never>? {
        guard let data = states[id]?.data else { return nil }
        let overlay = edits[id]?.overlay ?? []
        lastBoardRevision += 1
        let revision = lastBoardRevision
        return Task {
            let board = await Task.detached(priority: .userInitiated) { [build = services.buildBoard] in
                await build(overlay, data)
            }.value
            guard let shown = states[id]?.boardRevision, revision > shown else { return }
            states[id]?.board = board
            states[id]?.boardRevision = revision
        }
    }

    // MARK: - Detail

    func detail(_ issueID: String, project id: UUID) async throws -> IssueDetail? {
        let state = state(of: id)
        guard let env, let snapshot = state.snapshot, let data = state.data else { return nil }
        return try await BeadsReader(dolt: DoltClient(env: env))
            .detail(issueID: issueID, snapshot: snapshot, tables: data.tables)
    }

    // MARK: - Persistence

    /// Applies a change and writes projects.json only if something actually changed.
    func update(_ id: UUID, _ change: (inout Project) -> Void) throws {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        var changed = projects
        change(&changed[i])
        guard changed != projects else { return }
        try save(changed)
    }

    /// The only way to change the list. What can't be saved is not done either, so the app never works with a list that
    /// the next start doesn't know.
    private func save(_ changed: [Project]) throws {
        do { try projectsFile?.save(changed) } catch { throw UnsavedProjects(reason: error.localizedDescription) }
        projects = changed
    }
}

struct UnsavedProjects: Error, CustomStringConvertible {
    let reason: String
    var description: String { "The list of projects can't be saved on this Mac. \(reason)" }
}

private extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
