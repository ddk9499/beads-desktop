import BeadsKit
import Foundation

/// What the self-check at launch found out about editing.
enum EditTools {
    case checking
    /// `gitName` is the Mac user's global git name, a candidate for the name in beads.
    case ready(any EditSending, schema: Int, gitName: String?)
    case failed(String)
}

extension SettingsKeys {
    /// The name in beads used last, in any project.
    static let lastActorName = "lastActorName"
}

/// Editing issues: asks what has to be asked, keeps the edits of each project in its `EditQueue`, on disk and on
/// the board, and sends them. All state lives on the main actor; only the sender works elsewhere.
extension AppModel {
    enum Editability {
        /// Not known yet: `bd` is still being checked, or the project has no data.
        case checking
        case editable
        case readOnly(ReadOnlyReason)
    }

    /// Before the second and the third attempt to check `bd`.
    private static let bdRetryPauses: [Duration] = [.seconds(2), .seconds(10)]
    private static let upgradeGuide =
        URL(string: "https://github.com/gastownhall/beads/blob/main/docs/getting-started/upgrading.md")

    func editability(of id: UUID) -> Editability {
        switch editTools {
        case .checking:
            return .checking
        case let .failed(problem):
            return .readOnly(.bdUnavailable(problem))
        case let .ready(_, schema, _):
            guard let data = states[id]?.data else { return .checking }
            if data.schemaVersion != schema {
                return .readOnly(.schema(found: data.schemaVersion, supported: schema))
            }
            return lockedProjects[id].map { .readOnly($0) } ?? .editable
        }
    }

    /// What the views of a project need; questions are asked in the window that `dialogs` belongs to.
    func editing(_ id: UUID, asking dialogs: EditDialogs) -> IssueEditing {
        var editing = IssueEditing(pendingIssueIDs: edits[id]?.pendingIssueIDs ?? [],
                                   actorName: project(id)?.actorName) { action, issue in
            Task { await self.perform(action, on: issue, in: id, asking: dialogs) }
        }
        switch editability(of: id) {
        case .editable:
            break
        case .checking:
            editing.readOnlyText = ""
        case let .readOnly(reason):
            editing.readOnlyText = EditMessages.readOnly(reason)
            // A schema newer than the app's needs an app update, not an upgrade of the project.
            if case let .schema(found, supported) = reason, found < supported {
                editing.readOnlyHelp = Self.upgradeGuide
            }
        }
        return editing
    }

    // MARK: - Launch

    /// Edits left from the last run. Loaded before any snapshot is shown, so the board never appears without them.
    func loadEdits(_ paths: AppPaths) {
        for project in projects {
            var queue = EditQueue()
            do {
                queue = EditQueue(try PendingEditsStore(projectDir: paths.projectDir(project.id)).load())
            } catch {
                let file = (error as? UnreadableEditsFile).map { " The file was kept as \($0.keptAs.lastPathComponent)." }
                queue.note("Unsent changes from an earlier run could not be read. They were not sent.\(file ?? "")")
            }
            edits[project.id] = queue
        }
    }

    /// Checks the bundled `bd`; editing stays off until it answered. Returns a problem to show, if any.
    func checkEditTools(_ env: ToolEnvironment) async -> String? {
        async let gitName = services.gitName(env)
        var problem: String?
        do {
            let schema = try await bdInfo(env).schema
            editTools = .ready(services.makeSender(env, schema), schema: schema, gitName: await gitName)
        } catch {
            editTools = .failed("\(error)")
            problem = "Editing is off. \(error)"
        }
        for project in projects { advanceEdits(project.id) }
        return problem
    }

    /// One failure doesn't show that `bd` is broken, and calling it broken drops the stored edits: after an update,
    /// for example, macOS checks the large binary before its first run, which can outlast the timeout.
    private func bdInfo(_ env: ToolEnvironment) async throws -> BdInfo {
        for pause in Self.bdRetryPauses {
            do {
                return try await services.bdInfo(env)
            } catch BdError.missing {
                throw BdError.missing
            } catch {
                try await services.sleep(pause)
            }
        }
        return try await services.bdInfo(env)
    }

    // MARK: - Making an edit

    /// Starts an edit the user asked for. `issue` is what they were looking at: a value that somebody changed
    /// since, while a menu or a dialog was open, is never overwritten.
    func perform(_ action: EditAction, on issue: Issue, in id: UUID, asking dialogs: EditDialogs) async {
        var confirmed: Set<ConfirmationReason> = []
        // Every answer starts the checks over: meanwhile the board, the name or the project may have changed.
        while true {
            switch editability(of: id) {
            case .editable:
                break
            case .checking:
                return
            case let .readOnly(reason):
                note("Your change to \(issue.id) was not saved. \(EditMessages.readOnly(reason))", in: id)
                return
            }
            guard let board = states[id]?.board else { return }
            // The name comes first: whether to ask or to refuse depends on whose issue it is.
            guard let actor = project(id)?.actorName else {
                guard await settleName(for: id, asking: dialogs) else { return }
                continue
            }

            let edit = IssueEdit(issueID: issue.id, action: action, seen: SeenValues(issue), confirmed: confirmed,
                                 actor: actor)
            switch EditRules.check(edit, in: board) {
            case .done:
                return
            case .run:
                changeEdits(id) { $0.add(edit) }
                advanceEdits(id)
                return
            case .drop(.needsConfirmation):
                // Asks with every reason there is now, not only the new ones.
                guard let current = board.issuesByID[issue.id],
                      case let .allowed(reasons) = EditRules.decide(action, on: current, in: board, actor: actor),
                      await confirm(action, on: current, because: reasons, in: id, asking: dialogs) else { return }
                confirmed = reasons
            case let .drop(.notAllowed(text)):
                note("\(issue.id): \(text).", in: id)
                return
            case let .drop(reason):
                note(EditMessages.dropped(edit, reason), in: id)
                return
            }
        }
    }

    private func confirm(_ action: EditAction, on issue: Issue, because reasons: Set<ConfirmationReason>, in id: UUID,
                         asking dialogs: EditDialogs) async -> Bool {
        let (title, message) = EditMessages.confirmation(action, on: issue, reasons: reasons)
        // "Close bd-12?" → "Close"
        let verb = title.prefix { $0 != " " }
        return await dialogs.confirm(title: title, message: message, button: String(verb), project: id)
    }

    // MARK: - The user's name

    /// Finds the user's name for a project that has none yet. `false` if it still has none.
    private func settleName(for id: UUID, asking dialogs: EditDialogs) async -> Bool {
        guard let data = states[id]?.data else { return false }
        if let name = ActorName.automatic(candidate: nameCandidate, in: data) {
            return useName(name, in: id)
        }
        return await askName(for: id, asking: dialogs)
    }

    /// Asks which name to use in a project; also opened from the sidebar. `false` if there is no new name.
    @discardableResult
    func askName(for id: UUID, asking dialogs: EditDialogs) async -> Bool {
        guard let project = project(id) else { return false }
        let name = await dialogs.askName(project: project, choices: states[id]?.data.map(ActorName.namesInUse) ?? [],
                                         suggestion: project.actorName ?? nameCandidate ?? "")
        guard let name else { return false }
        return useName(name, in: id)
    }

    private var nameCandidate: String? {
        if let last = services.defaults.string(forKey: SettingsKeys.lastActorName) { return last }
        guard case let .ready(_, _, gitName) = editTools else { return nil }
        return gitName
    }

    /// `false` if it can't be saved; a notice says so.
    private func useName(_ name: String, in id: UUID) -> Bool {
        do {
            try update(id) { $0.actorName = name }
        } catch {
            note("Your name was not changed. \(error)", in: id)
            return false
        }
        services.defaults.set(name, forKey: SettingsKeys.lastActorName)
        return true
    }

    // MARK: - The queue

    /// The only way to change the queue: keeps the file and the board in step with it. Does nothing for a removed
    /// project, so a send that ends late can't bring its data back.
    private func changeEdits(_ id: UUID, rebuildsBoard: Bool = true, _ change: (inout EditQueue) -> Void) {
        guard let before = edits[id] else { return }
        var queue = before
        change(&queue)
        if queue.stored != before.stored, let env {
            do {
                try PendingEditsStore(projectDir: env.paths.projectDir(id)).save(queue.stored)
            } catch where queue.waiting == before.waiting.filter({ !queue.saved.contains($0.edit) }) {
                // Only edits that are on the remote are out of date in the file: the next start finds that out.
            } catch {
                // Said once, not after every step of a send.
                let text = "Unsent changes can't be stored on this Mac and are lost if you quit now. \(error.localizedDescription)"
                if !queue.notices.contains(where: { $0.text == text }) { queue.note(text) }
            }
        }
        edits[id] = queue
        if rebuildsBoard, queue.overlay != before.overlay { rebuildBoard(id) }
    }

    /// A snapshot that contains these edits has been taken over. The caller rebuilds the board.
    func forgetSynced(_ saved: [IssueEdit], in id: UUID) {
        changeEdits(id, rebuildsBoard: false) { $0.synced(Set(saved.map(\.id))) }
    }

    func note(_ text: String, in id: UUID) { changeEdits(id) { $0.note(text) } }

    func dismissNotice(_ notice: UUID, in id: UUID) { changeEdits(id) { $0.dismissNotice(notice) } }

    /// Sends what is due, or drops it if the project turned out read-only. Called whenever something that decides
    /// this has changed, and by the polling loop for retries.
    func advanceEdits(_ id: UUID) {
        // A running send may still save its edits, and a running sync may find another schema. Both call this
        // again when they end.
        guard sendTasks[id] == nil, syncTasks[id] == nil, let queue = edits[id], !queue.waiting.isEmpty else { return }
        switch editability(of: id) {
        case .checking: break
        case .editable: if queue.isDue(now: services.now()) { startSend(id) }
        case let .readOnly(reason): changeEdits(id) { $0.dropAll(reason) }
        }
    }

    /// The user pressed Retry, or the app came to the front.
    func retryEdits(_ id: UUID) {
        guard edits[id]?.waiting.isEmpty == false else { return }
        changeEdits(id) { $0.retryNow() }
        advanceEdits(id)
    }

    func discardEdits(_ id: UUID) {
        changeEdits(id) { $0.discard() }
        // A push that looked failed may have arrived: show what is really on the remote.
        startFreshSync(id)
    }

    /// Removes a project; asks first if edits would be lost.
    func removeProject(_ id: UUID, asking dialogs: EditDialogs) async {
        if let project = project(id), let unsent = edits[id]?.waiting.count, unsent > 0 {
            let changes = unsent == 1 ? "1 unsent change" : "\(unsent) unsent changes"
            guard await dialogs.confirm(title: "Remove \(project.displayName) and discard \(changes)?",
                                        message: "What was not sent yet exists only on this Mac.",
                                        button: "Remove", project: id) else { return }
        }
        removeProject(id)
    }

    /// Forgets the edits of a removed project and stops its send. The caller waits for the returned task before it
    /// deletes files.
    func forgetEdits(_ id: UUID) -> Task<Void, Never>? {
        edits[id] = nil
        lockedProjects[id] = nil
        sendTasks[id]?.cancel()
        return sendTasks[id]
    }

    // MARK: - Sending

    /// Only called by `advanceEdits`, which makes sure that no sync or other send of the project is running.
    private func startSend(_ id: UUID) {
        guard let project = project(id), case let .ready(sender, _, _) = editTools else { return }
        var batch: [PendingEdit] = []
        changeEdits(id) { batch = $0.beginSend() }
        sendTasks[id] = Task {
            let report = await sender.send(batch, project: project) { ids, commit in
                // On disk before the push starts: after a quit or a timeout this tells whether the push arrived.
                await self.changeEdits(id) { $0.willPush(ids, commit: commit) }
            }
            sendTasks[id] = nil
            finishSend(report, of: id, sentWith: project.identity)
        }
    }

    private func finishSend(_ report: SendReport, of id: UUID, sentWith identity: SSHIdentity) {
        guard edits[id] != nil else { return } // removed meanwhile
        var report = report
        // What stopped it may be the old key's fault. Without a reason to stop, the rest is sent again at once.
        if project(id)?.identity != identity { report.stop = nil }
        changeEdits(id) { $0.finish(report, now: services.now()) }
        var needsSync = !report.outcomes.isEmpty
        if case let .readOnly(reason) = report.stop {
            needsSync = true
            switch reason {
            case .noWriteAccess, .unsafeDatabase: lockedProjects[id] = reason
            case let .bdUnavailable(problem): editTools = .failed(problem)
            case .schema: break // follows from the next snapshot
            }
        }
        // Not only for saved edits: after a dropped one, the board still lacks the change that stood in its way.
        if needsSync { startSync(id) }
        // Edits made during the send go next; after the sync, if there is one.
        advanceEdits(id)
    }
}
