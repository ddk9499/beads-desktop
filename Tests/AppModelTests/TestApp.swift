import BeadsKit
import Foundation

/// Swift Testing has an `Issue` as well.
typealias Issue = BeadsKit.Issue

/// The app without its windows: the real model, with a data folder and settings of its own, and fakes for everything
/// outside it. It knows one project, `o/r`, from an earlier run.
@MainActor
final class TestApp {
    let remote: FakeRemote
    let clock = FakeClock()
    let tools = FakeTools()
    let notifier = FakeNotifier()
    let boards = FakeBoardBuilder()
    let defaults: UserDefaults
    /// The questions of the main window.
    let dialogs = EditDialogs()
    private(set) var model: AppModel
    /// The project's id.
    let id: UUID
    /// The project's data folder.
    let projectFolder: URL
    private let folder: URL
    private let services: AppServices

    /// - Parameters:
    ///   - data: what is on the remote.
    ///   - name: the user's name in the project; `nil` = the app has not asked yet.
    init(_ data: BeadsData, name: String? = "me") throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "AppModelTests-\(UUID().uuidString)")
        let paths = AppPaths(root: folder, sshControlDir: folder.appending(path: "ssh"))
        try FileManager.default.createDirectory(at: paths.projectsDir, withIntermediateDirectories: true)

        var project = Project(remote: try RemoteURL.parse("git@github.com:o/r.git"), identity: SSHIdentity(privateKeyPath: nil))
        project.actorName = name
        id = project.id
        projectFolder = paths.projectDir(project.id)
        try ProjectsFile(url: paths.projectsFile).save([project])

        // Named by a path, the settings are in the test's folder and not among the user's.
        defaults = UserDefaults(suiteName: folder.appending(path: "settings").path)!
        remote = FakeRemote(data, paths: paths)

        // No real tool, whatever a test does.
        let missing = folder.appending(path: "missing")
        let env = ToolEnvironment(paths: paths, gitExecutable: missing, sshExecutable: missing, doltExecutable: missing)
        services = AppServices(
            environment: { env },
            makeSync: { [remote] _ in remote },
            makeSender: { [remote] _, _ in remote },
            checkGitAndDolt: { [tools] _ in try await tools.checkGitAndDolt() },
            bdInfo: { [tools] _ in try await tools.bdInfo() },
            gitName: { [tools] _ in await tools.gitName },
            notifier: notifier,
            defaults: defaults,
            now: { [clock] in clock.now },
            sleep: { [clock] in await clock.sleep($0) },
            buildBoard: { [boards] in await boards.build($0, $1) }
        )
        model = AppModel(services: services)
    }

    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Whether `projects.json` can be written. The projects' own folders always can.
    var canSaveProjects = true {
        didSet {
            try! FileManager.default.setAttributes([.posixPermissions: canSaveProjects ? 0o700 : 0o500], ofItemAtPath: folder.path)
        }
    }

    /// Starts the app and waits until it shows the project and has nothing left to do.
    func launch() async throws {
        try await start().finished()
        try await settle()
        remote.forgetEvents()
    }

    /// The app was quit, whatever it was doing, and is started again on the same data. A sync or send of the old one that
    /// is held at a gate still exists: that gate must stay closed.
    /// - Returns: the start; it is over when `bd` has been checked.
    @discardableResult
    func relaunch() -> Job {
        model = AppModel(services: services)
        return start()
    }

    private func start() -> Job { Job("the start") { [model] in await model.start() } }

    /// The user refreshes the project.
    func sync() async throws { try await Job("the sync") { [model, id] in await model.sync(id) }.finished() }

    /// Waits until everything is sent and synced.
    func settle() async throws {
        try await until("everything is sent and synced") {
            model.state(of: id).board != nil && queue.overlay.isEmpty && isIdle
        }
    }

    /// No sync or send is running or about to.
    var isIdle: Bool { model.syncTasks.isEmpty && model.sendTasks.isEmpty }

    /// The user's edits in the project.
    var queue: EditQueue { model.edits[id] ?? EditQueue() }
    var notices: [String] { queue.notices.map(\.text) }
    /// Whether edits are stored for the next launch.
    var hasStoredEdits: Bool {
        FileManager.default.fileExists(atPath: projectFolder.appending(path: "pending-edits.json").path)
    }

    var isEditable: Bool { model.editing(id, asking: dialogs).isEditable }

    /// The issue as the board shows it.
    func shown(_ issue: String) -> Issue? { model.state(of: id).board?.issuesByID[issue] }

    /// The user picks a new value for a shown issue.
    /// - Returns: the edit; it is over when it waits to be sent, was refused or was cancelled. That can take an answer
    ///   to a question.
    func edit(_ issue: String, _ action: EditAction, in window: EditDialogs? = nil) throws -> Job {
        guard let seen = shown(issue) else { throw NotShown(issue: issue) }
        return Job("the edit") { [model, id, dialogs] in
            await model.perform(action, on: seen, in: id, asking: window ?? dialogs)
        }
    }
}

/// Something that the app does in the background.
@MainActor
final class Job {
    private let name: String
    private var isOver = false

    init(_ name: String, _ work: @escaping @MainActor () async -> Void) {
        self.name = name
        Task {
            await work()
            isOver = true
        }
    }

    /// Waits for the end. Unlike `await` on a task it throws if the end does not come, so that a broken model fails its
    /// test and doesn't stop the whole run.
    func finished() async throws { try await until("\(name) is over") { isOver } }
}

extension EditDialogs {
    /// Waits until this window asks something.
    func nextQuestion() async throws -> Request {
        try await until("a question is asked") { current != nil }
        return current!
    }
}

struct NotShown: Error { let issue: String }
struct TimedOut: Error { let waitingUntil: String }

/// Waits for something that the app does in the background; throws if it does not happen.
@MainActor
func until(_ what: String, _ condition: () -> Bool) async throws {
    // Long, for a busy Mac: only a test that fails waits to the end.
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TimedOut(waitingUntil: what) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Time for something that must not happen.
func aMoment() async throws { try await Task.sleep(for: .milliseconds(50)) }

// MARK: - Data

func issue(_ id: String, status: String = "open", assignee: String? = nil, priority: Int = 2) -> Issue {
    Issue(id: id, title: "Title of \(id)", status: status, priority: priority, issueType: "task", assignee: assignee,
          createdBy: "me")
}

/// - Parameter blockers: issue → the one it waits for.
func beads(_ issues: Issue..., blockers: [String: String] = [:], schema: Int = 74) throws -> BeadsData {
    // `Dependency` can only be decoded.
    let dependencies = try JSONDecoder().decode([Dependency].self, from: JSONEncoder().encode(blockers.map {
        ["issue_id": $0.key, "depends_on_issue_id": $0.value, "type": Dependency.blocks]
    }))
    return BeadsData(commit: "", schemaVersion: schema, issues: issues, dependencies: dependencies, labels: [],
                     customStatuses: [])
}

extension BeadsData {
    /// The same data as the snapshot of this commit.
    func at(_ commit: String) -> BeadsData {
        BeadsData(commit: commit, schemaVersion: schemaVersion, issues: issues, dependencies: dependencies, labels: labels,
                  customStatuses: customStatuses)
    }
}
