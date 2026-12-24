import Foundation

/// Where a working copy clones from and pushes to.
public struct DoltRemote: Hashable, Sendable {
    /// As dolt expects it, e.g. `git+ssh://git@github.com/owner/repo.git`.
    public let url: String
    public let host: String
    public let identity: SSHIdentity

    public init(url: String, host: String, identity: SSHIdentity) {
        self.url = url
        self.host = host
        self.identity = identity
    }

    public init(_ project: Project) {
        self.init(url: "git+\(project.remote.gitURL)", host: project.remote.host, identity: project.identity)
    }
}

public enum WorkingCopyError: Error, Hashable, Sendable {
    /// Someone else pushed first.
    case rejected
    case readOnly(ReadOnlyReason)
    /// Network, ssh or tool failure, with a user-facing text.
    case failed(String)
}

/// The hidden beads workspace of one project (`projects/<id>/workspace/`). `dolt` does all network work and the
/// checks; `bd` only edits the local database. Callers serialize access.
public struct WorkingCopy: Sendable {
    let env: ToolEnvironment
    let remote: DoltRemote
    public let workspace: URL

    public init(env: ToolEnvironment, projectDir: URL, remote: DoltRemote) {
        self.env = env
        self.remote = remote
        workspace = projectDir.appending(path: "workspace", directoryHint: .isDirectory)
    }

    /// Dolt database directory inside the workspace.
    public var database: URL { workspace }

    /// Makes the copy equal to the remote's `main`: fetch + hard reset, or a new clone.
    public func refresh() async throws { throw WorkingCopyError.failed("not implemented") }
    /// Throws `.readOnly` unless the database is safe for `bd` and has exactly this schema.
    public func inspect(schema: Int) async throws { throw WorkingCopyError.failed("not implemented") }
    /// Hash of the local HEAD commit.
    public func head() async throws -> String { throw WorkingCopyError.failed("not implemented") }
    public func reset(to commit: String) async throws { throw WorkingCopyError.failed("not implemented") }
    /// Whether the last fetched remote `main` contains the commit.
    public func remoteContains(_ commit: String) async throws -> Bool { throw WorkingCopyError.failed("not implemented") }
    public func push() async throws { throw WorkingCopyError.failed("not implemented") }
    public func delete() {}
}
