import Foundation

/// Sends pending edits of a project: refresh, check, apply with `bd`, check again, push. Never merges.
public actor EditSender {
    let env: ToolEnvironment
    /// Schema the bundled `bd` writes.
    let schema: Int

    public init(env: ToolEnvironment, schema: Int) {
        self.env = env
        self.schema = schema
    }

    /// - Parameter willPush: called before every push with the ids it contains and the commit being pushed. The
    ///   caller must have persisted them when it returns.
    public func send(_ edits: [PendingEdit], project: Project,
                     willPush: @Sendable ([UUID], String) async -> Void) async -> SendReport {
        SendReport(stop: .retryLater("not implemented"))
    }
}
