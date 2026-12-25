import Foundation

/// The user's name in beads for one project.
public enum ActorName {
    private static let longestName = 100
    /// Not `CharacterSet.controlCharacters`: that one also holds the joiner inside many emoji.
    private static let refused: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]

    /// Trimmed name, or `nil` if it can't be used.
    public static func normalized(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...longestName).contains(name.count),
              !name.unicodeScalars.contains(where: { refused.contains($0.properties.generalCategory) })
        else { return nil }
        return name
    }

    /// Creators and assignees, most frequent first.
    public static func namesInUse(_ data: BeadsData) -> [String] {
        var uses: [String: Int] = [:]
        // The data comes from the repository: offer only names that can be used exactly as they are.
        for name in data.issues.flatMap({ [$0.createdBy, $0.assignee] }).compactMap({ $0 })
        where normalized(name) == name {
            uses[name, default: 0] += 1
        }
        return uses.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// `candidate` if it already occurs in the project's data, otherwise `nil` (= ask the user).
    public static func automatic(candidate: String?, in data: BeadsData) -> String? {
        guard let name = candidate.flatMap(normalized), namesInUse(data).contains(name) else { return nil }
        return name
    }

    /// The Mac user's global git name (`git config --global user.name`), if any.
    public static func gitGlobal(env: ToolEnvironment) async -> String? {
        await gitGlobal(env: env, home: URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory))
    }

    static func gitGlobal(env: ToolEnvironment, home: URL) async -> String? {
        var environment = env.baseEnvironment()
        environment["HOME"] = home.path
        // `--includes`: off by default with `--global`, but the user's terminal git follows them.
        let output = try? await ProcessRunner.run(env.gitExecutable,
                                                  ["config", "--global", "--includes", "--get", "user.name"],
                                                  environment: environment, timeout: 10)
        guard let output, output.status == 0 else { return nil }
        return normalized(output.stdoutString)
    }
}
