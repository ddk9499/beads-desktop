import BeadsKit
import Foundation

/// Everything outside the app model that it works with: tools, network, notifications, settings and time.
/// The app passes `.live`; the tests pass their own.
@MainActor
struct AppServices {
    /// The data folder and the bundled tools, ready to use. Without them the app can't work.
    let environment: () throws -> ToolEnvironment
    let makeSync: (ToolEnvironment) -> any ProjectSyncing
    let makeSender: (ToolEnvironment, _ schema: Int) -> any EditSending
    /// Throws if git or dolt doesn't work.
    let checkGitAndDolt: @Sendable (ToolEnvironment) async throws -> Void
    /// Throws if `bd` doesn't work.
    let bdInfo: @Sendable (ToolEnvironment) async throws -> BdInfo
    /// The Mac user's global git name.
    let gitName: @Sendable (ToolEnvironment) async -> String?
    let notifier: any ChangeNotifying
    let defaults: UserDefaults
    let now: () -> Date
    let sleep: @Sendable (Duration) async throws -> Void
    /// Makes what the views show: the data with the user's edits on top. Called away from the main actor.
    let buildBoard: @Sendable ([IssueEdit], BeadsData) async -> BoardIndex

    /// Poll interval in seconds from Settings; 0 = manual only.
    var pollInterval: TimeInterval { defaults.object(forKey: SettingsKeys.pollSeconds) as? Double ?? 30 }
}

/// Keeps the local snapshots of the projects; see `SyncService`.
protocol ProjectSyncing: Sendable {
    func loadCached(_ project: Project) async throws -> (BeadsData, URL)?
    func sync(_ project: Project) async throws -> SyncOutcome
    func remove(_ projectID: UUID) async
    func removeOrphans(keeping ids: Set<UUID>) async
}

/// Brings edits to the remote; see `EditSender`.
protocol EditSending: Sendable {
    func send(_ edits: [PendingEdit], project: Project,
              willPush: @Sendable ([UUID], String) async -> Void) async -> SendReport
}

/// Tells the user about changes made by others; see `Notifier`.
@MainActor
protocol ChangeNotifying: AnyObject {
    /// Called with (project id, issue id) when the user clicks a notification.
    var onOpen: ((UUID, String?) -> Void)? { get set }
    func requestAuthorizationIfNeeded() async
    func post(_ changes: [IssueChange], project: Project)
}
