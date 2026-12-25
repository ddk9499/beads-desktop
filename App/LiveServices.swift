import BeadsKit
import Foundation

extension AppServices {
    /// The real ones. Not part of the test target, so no test can reach the user's data, settings or notifications.
    static let live = AppServices(
        environment: { try bundledTools() },
        makeSync: { SyncService(env: $0) },
        makeSender: { EditSender(env: $0, schema: $1) },
        checkGitAndDolt: { env in
            async let git = GitClient(env: env).version()
            async let dolt = DoltClient(env: env).version()
            _ = try await (git, dolt)
        },
        bdInfo: { try await BdClient(env: $0).info() },
        gitName: { await ActorName.gitGlobal(env: $0) },
        notifier: Notifier.shared,
        defaults: .standard,
        now: { .now },
        sleep: { try await Task.sleep(for: $0) },
        buildBoard: { BoardIndex(EditOverlay.apply($0, to: $1)) }
    )

    private static func bundledTools() throws -> ToolEnvironment {
        let paths = try AppPaths.standard(bundleID: Bundle.main.bundleIdentifier ?? "uz.dkamaloff.beads")
        try paths.prepare()
        let helpers = Bundle.main.bundleURL.appending(path: "Contents/Helpers")
        let dolt = helpers.appending(path: "dolt")
        guard FileManager.default.isExecutableFile(atPath: dolt.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Bundled dolt binary is missing"])
        }
        // Without bd everything can still be shown; projects are read-only then.
        let bd = helpers.appending(path: "bd")
        return ToolEnvironment(paths: paths, doltExecutable: dolt,
                               bdExecutable: FileManager.default.isExecutableFile(atPath: bd.path) ? bd : nil)
    }
}

extension SyncService: ProjectSyncing {}
extension EditSender: EditSending {}
extension Notifier: ChangeNotifying {}
