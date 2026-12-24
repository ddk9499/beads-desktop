import Foundation

/// The user's name in beads for one project.
public enum ActorName {
    /// Trimmed name, or `nil` if it can't be used.
    public static func normalized(_ raw: String) -> String? { nil }
    /// Creators and assignees, most frequent first.
    public static func namesInUse(_ data: BeadsData) -> [String] { [] }
    /// `candidate` if it already occurs in the project's data, otherwise `nil` (= ask the user).
    public static func automatic(candidate: String?, in data: BeadsData) -> String? { nil }
    /// The Mac user's global git name (`git config --global user.name`), if any.
    public static func gitGlobal(env: ToolEnvironment) async -> String? { nil }
}
