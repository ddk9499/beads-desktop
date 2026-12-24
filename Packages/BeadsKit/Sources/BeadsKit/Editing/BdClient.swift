import Foundation

public struct BdInfo: Hashable, Sendable {
    public let version: String
    /// Schema this `bd` writes (`latest_schema_migration`).
    public let schema: Int
    public init(version: String, schema: Int) { self.version = version; self.schema = schema }
}

public enum BdError: Error, Hashable, Sendable, CustomStringConvertible {
    case missing
    /// `bd` exited with an error; `message` is the reason without warnings.
    case failed(String)

    public var description: String {
        switch self {
        case .missing: "The bundled bd is missing."
        case let .failed(message): message
        }
    }
}

/// Runs the bundled `bd`: always sandboxed, without network, with a private home.
public struct BdClient: Sendable {
    let env: ToolEnvironment
    public init(env: ToolEnvironment) { self.env = env }

    public func info() async throws -> BdInfo { throw BdError.missing }
    /// `bd init` in an empty directory.
    public func initWorkspace(at workspace: URL) async throws { throw BdError.missing }
    public func run(_ step: BdStep, actor: String, in workspace: URL) async throws { throw BdError.missing }
}
