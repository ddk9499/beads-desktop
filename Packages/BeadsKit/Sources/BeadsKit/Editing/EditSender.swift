import Foundation

/// Sends pending edits of a project: refresh, check, apply with `bd`, check again, push. Never merges.
///
/// Nothing here has to survive a crash: the copy is made equal to the remote before every round, and what was pushed is
/// recognised by its commit (`PendingEdit.attemptedCommit`). So every failure may simply end the send.
public actor EditSender {
    private static let maxRounds = 3

    let env: ToolEnvironment
    /// Schema the bundled `bd` writes.
    let schema: Int
    private let remote: @Sendable (Project) -> DoltRemote

    public init(env: ToolEnvironment, schema: Int) {
        self.init(env: env, schema: schema) { DoltRemote($0) }
    }

    /// - Parameter remote: where the edits of a project go; tests use a repository on this Mac.
    init(env: ToolEnvironment, schema: Int, remote: @escaping @Sendable (Project) -> DoltRemote) {
        self.env = env
        self.schema = schema
        self.remote = remote
    }

    /// - Parameter willPush: called before every push with the ids it contains and the commit being pushed. The
    ///   caller must have persisted them when it returns.
    /// - Returns: an outcome for every edit, or the reason to stop. Only what is known for sure has an outcome: `.saved`
    ///   edits are on the remote, `.dropped` ones are not.
    public func send(_ edits: [PendingEdit], project: Project,
                     willPush: @Sendable ([UUID], String) async -> Void) async -> SendReport {
        guard !edits.isEmpty else { return SendReport() }
        let copy = WorkingCopy(env: env, projectDir: env.paths.projectDir(project.id), remote: remote(project))
        /// Edits by the commit that may have carried them to the remote.
        var attempts: [String: [UUID]] = [:]
        for pending in edits {
            if let commit = pending.attemptedCommit { attempts[commit, default: []].append(pending.edit.id) }
        }

        var report = SendReport()
        do {
            for _ in 1...Self.maxRounds {
                try await copy.refresh()
                // Before the check: an edit that has landed is saved, even if the project became read-only since.
                for (commit, ids) in attempts {
                    guard try await copy.remoteContains(commit) else { continue }
                    for id in ids { report.outcomes[id] = .saved }
                    attempts[commit] = nil
                }
                let left = edits.map(\.edit).filter { report.outcomes[$0.id] == nil }
                guard !left.isEmpty else { return report }

                try await copy.inspect(schema: schema)
                let round = try await apply(left, to: copy)
                if let commit = round.commit {
                    let ids = left.map(\.id).filter { round.outcomes[$0] == .saved }
                    attempts[commit] = ids
                    await willPush(ids, commit)
                    try Task.checkCancellation()
                    do { try await copy.push() } catch WorkingCopyError.rejected { continue }
                    await copy.compact()
                }
                // Not earlier: until now `.saved` meant saved in the copy, and another round may judge differently.
                report.outcomes.merge(round.outcomes) { $1 }
                return report
            }
            report.stop = .retryLater("Others keep changing this project. Will try again.")
        } catch {
            report.stop = Self.stop(after: error)
        }
        return report
    }

    private static func stop(after error: any Error) -> SendStop {
        switch error {
        case let WorkingCopyError.readOnly(reason): .readOnly(reason)
        case let WorkingCopyError.failed(text): .retryLater(text)
        case BdError.missing: .readOnly(.bdUnavailable(BdError.missing.description))
        case is CancellationError: .retryLater("Sending was stopped.")
        default: .retryLater("\(error)")
        }
    }

    // MARK: - One round

    /// Applies the edits in order to a copy that equals the remote.
    /// - Returns: what holds once `commit` is on the remote; `nil` = nothing to push, it holds already.
    private func apply(_ edits: [IssueEdit],
                       to copy: WorkingCopy) async throws -> (outcomes: [UUID: EditOutcome], commit: String?) {
        var head = try await copy.head()
        var board = try await readBoard(of: copy)
        var outcomes: [UUID: EditOutcome] = [:]
        var bdHasRun = false
        for edit in edits {
            switch EditRules.check(edit, in: board) {
            case .done:
                outcomes[edit.id] = .saved
            case let .drop(reason):
                outcomes[edit.id] = .dropped(reason)
            case let .run(steps):
                bdHasRun = true
                let refusal = try await run(steps, of: edit, in: copy)
                // The data decides: `bd` may succeed without doing anything, and complain after doing all of it.
                let (newHead, isCommitted) = try await commitState(of: copy)
                let newBoard = try await readBoard(of: copy)
                if Self.isSatisfied(edit, in: newBoard) {
                    // Nobody would get this value, and resetting a later edit would remove it here, too.
                    guard isCommitted else { throw WorkingCopyError.failed("bd was interrupted while it saved a change.") }
                    (head, board) = (newHead, newBoard)
                    outcomes[edit.id] = .saved
                } else {
                    try await copy.reset(to: head)
                    if refusal != nil { try await requireWorkingBd(actor: edit.actor, in: copy) }
                    outcomes[edit.id] = .dropped(refusal.map { .refusedByBd($0) } ?? .notWritten)
                }
            }
        }
        if bdHasRun { try await inspectAfterEdits(copy) }
        // Compared with the remote itself: what is only in the copy must not count as saved.
        return (outcomes, try await copy.remoteContains(head) ? nil : head)
    }

    /// Runs the commands of an edit up to the first that fails, and returns the reason `bd` gave for it.
    private func run(_ steps: [BdStep], of edit: IssueEdit, in copy: WorkingCopy) async throws -> String? {
        do {
            for step in steps { try await BdClient(env: env).run(step, actor: edit.actor, in: copy.workspace) }
            return nil
        } catch let BdError.failed(message) {
            return message
        }
    }

    /// Not every error of `bd` is about the edit: it ends in the same way if it cannot open the copy or start at all, and
    /// that would cost the user one edit after the other. So after an error `bd` has to show that it works.
    private func requireWorkingBd(actor: String, in copy: WorkingCopy) async throws {
        do {
            // Changes nothing, but opens the database as an edit does: `show` and `list` skip some of the checks.
            try await BdClient(env: env).run(BdStep(["info"]), actor: actor, in: copy.workspace)
        } catch let BdError.failed(message) {
            copy.delete()
            throw WorkingCopyError.failed("The bundled bd does not work: \(message)")
        }
    }

    /// The last net before other people's `bd` sees the data. A copy that falls into it is of no use any more.
    private func inspectAfterEdits(_ copy: WorkingCopy) async throws {
        do {
            try await copy.inspect(schema: schema)
        } catch let WorkingCopyError.readOnly(reason) {
            copy.delete()
            throw WorkingCopyError.readOnly(reason)
        }
    }

    private static func isSatisfied(_ edit: IssueEdit, in board: BoardIndex) -> Bool {
        guard let issue = board.issuesByID[edit.issueID] else { return false }
        return EditRules.isSatisfied(edit.action, by: issue, labels: board.labels[issue.id] ?? [], actor: edit.actor)
    }

    private func readBoard(of copy: WorkingCopy) async throws -> BoardIndex {
        BoardIndex(try await BeadsReader(dolt: DoltClient(env: env)).read(snapshot: copy.database, commit: "working copy"))
    }

    /// The last commit, and whether everything an edit can change is in it. Some `bd` commands write first and commit
    /// afterwards; a value in between can be read, but a push does not send it.
    private func commitState(of copy: WorkingCopy) async throws -> (head: String, isCommitted: Bool) {
        struct State: Decodable { let head: String; let uncommitted: Int }
        let rows = try await DoltClient(env: env).query(["""
            SELECT DOLT_HASHOF('HEAD') AS head,
                   (SELECT COUNT(*) FROM dolt_status WHERE table_name IN ('issues', 'labels')) AS uncommitted
            """], in: copy.database)
        guard let state = try JSONDecoder().decode([State].self, from: rows[0]).first else {
            throw DoltError.malformedOutput("no commit")
        }
        return (state.head, state.uncommitted == 0)
    }
}
