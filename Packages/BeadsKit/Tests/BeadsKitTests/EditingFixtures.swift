import Foundation
import Testing
@testable import BeadsKit

/// Tools and throwaway remotes for tests of editing: `bd` and `dolt` from `Vendor/`, bare git repositories in a
/// temporary directory. The user's own bd, dolt and git settings are never read.
enum EditingFixtures {
    /// `Vendor/bd/bd` of this repository, or `BEADS_IT_BD`.
    static var bdURL: URL? {
        if let path = ProcessInfo.processInfo.environment["BEADS_IT_BD"] { return URL(filePath: path) }
        let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized
        let url = repo.appending(path: "Vendor/bd/bd")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }
    static var hasTools: Bool { bdURL != nil && Offline.hasDolt }

    static func makeEnv() throws -> (ToolEnvironment, URL) {
        let (env, root) = try Offline.makeEnv()
        return (ToolEnvironment(paths: env.paths, doltExecutable: env.doltExecutable, bdExecutable: bdURL), root)
    }

    /// A git remote with beads data written by a real `bd`: one issue per title, ids in the same order.
    static func makeRemote(in root: URL, env: ToolEnvironment, issues: [String]) async throws -> (url: String, ids: [String]) {
        let template = try await RemoteTemplates.shared.template(issues: issues)
        let repository = root.appending(path: "remote-\(UUID().uuidString.prefix(8)).git")
        try run(env.gitExecutable, ["clone", "--mirror", "--quiet", template.repository.path, repository.path],
                environment: gitEnvironment(author: "fixture"))
        return (url(of: repository), template.ids)
    }

    /// A bare repository with one empty commit on `main`: dolt refuses remotes without any branch.
    static func makeRepository(at repository: URL) throws {
        @discardableResult
        func git(_ arguments: [String]) throws -> String {
            try run(URL(filePath: "/usr/bin/git"), arguments, environment: gitEnvironment(author: "fixture"))
        }
        try git(["init", "--bare", "--quiet", "--initial-branch=main", repository.path])
        let tree = try git(["--git-dir", repository.path, "hash-object", "-w", "-t", "tree", "/dev/null"])
        let commit = try git(["--git-dir", repository.path, "commit-tree", tree, "-m", "init"])
        try git(["--git-dir", repository.path, "update-ref", "refs/heads/main", commit])
    }

    static func url(of repository: URL) -> String { "git+file://\(repository.path)" }

    static func repository(of url: String) -> URL { URL(filePath: String(url.dropFirst("git+file://".count))) }

    /// Every ref of the remote with its object id, to prove that nothing was pushed.
    static func refs(of url: String) throws -> String {
        try run(URL(filePath: "/usr/bin/git"), ["--git-dir", repository(of: url).path, "for-each-ref"],
                environment: gitEnvironment(author: "fixture"))
    }

    static func gitEnvironment(author: String) -> [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
         "GIT_TERMINAL_PROMPT": "0", "GIT_AUTHOR_NAME": author, "GIT_AUTHOR_EMAIL": "\(author)@example.invalid",
         "GIT_COMMITTER_NAME": author, "GIT_COMMITTER_EMAIL": "\(author)@example.invalid"]
    }

    struct ToolFailure: Error, CustomStringConvertible {
        let description: String
    }

    /// Runs a tool to its end and returns its trimmed stdout; throws its stderr if it fails.
    @discardableResult
    static func run(_ executable: URL, _ arguments: [String], in directory: URL? = nil,
                    environment: [String: String]) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        // A file, not a second pipe: nobody would drain it while stdout is being read.
        let errors = FileManager.default.temporaryDirectory.appending(path: "beadskit-stderr-\(UUID().uuidString)")
        try Data().write(to: errors)
        defer { try? FileManager.default.removeItem(at: errors) }
        let errorHandle = try FileHandle(forWritingTo: errors)
        defer { try? errorHandle.close() }
        process.standardError = errorHandle
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let reason = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
            throw ToolFailure(description: "\(executable.lastPathComponent) \(arguments.joined(separator: " ")): \(reason)")
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Another beads user of the same remote, working with plain `bd` commands as in a terminal.
    struct Agent {
        let name: String
        let workspace: URL
        private let home: URL

        /// Joins a remote that already has beads data. Everything stays below `dir/<name>`.
        init(cloning url: String, in dir: URL, name: String) throws {
            try self.init(in: dir, name: name)
            try bd("init", "--remote=\(url)", "--skip-hooks", "--skip-agents", "--non-interactive", "--role=maintainer")
        }

        /// The first user: creates the beads database and publishes it with the first `push()`.
        init(startingAt url: String, in dir: URL, name: String) throws {
            try self.init(in: dir, name: name)
            try bd("init", "--prefix=tt", "--skip-hooks", "--skip-agents", "--non-interactive", "--role=maintainer")
            try bd("dolt", "remote", "add", "origin", url)
        }

        private init(in dir: URL, name: String) throws {
            self.name = name
            workspace = dir.appending(path: "\(name)/workspace", directoryHint: .isDirectory)
            home = dir.appending(path: "\(name)/home", directoryHint: .isDirectory)
            for directory in [workspace, home] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
        }

        @discardableResult
        func bd(_ args: String...) throws -> String {
            let environment = EditingFixtures.gitEnvironment(author: name).merging([
                "HOME": home.path, "TMPDIR": FileManager.default.temporaryDirectory.path, "LANG": "en_US.UTF-8",
                "BD_NON_INTERACTIVE": "1", "BD_DISABLE_METRICS": "1", "DO_NOT_TRACK": "1",
            ]) { $1 }
            return try EditingFixtures.run(try #require(EditingFixtures.bdURL), ["--actor=\(name)"] + args,
                                           in: workspace, environment: environment)
        }

        func pull() throws { try bd("dolt", "pull") }
        func push() throws { try bd("dolt", "push") }
    }
}

/// `bd init` takes seconds, so each set of issues is written once per test run and then copied.
private actor RemoteTemplates {
    struct Template: Sendable {
        let repository: URL
        let ids: [String]
    }

    static let shared = RemoteTemplates()

    /// Shared by all suites, so it goes away with the process and not with a test.
    private static let directory: URL = {
        atexit { try? FileManager.default.removeItem(at: RemoteTemplates.directory) }
        return FileManager.default.temporaryDirectory.appending(path: "beadskit-remotes-\(getpid())")
    }()

    private var building: [[String]: Task<Template, any Error>] = [:]

    func template(issues: [String]) async throws -> Template {
        if let task = building[issues] { return try await task.value }
        let directory = Self.directory.appending(path: "\(building.count)")
        let task = Task {
            try await ProcessRunner.onBlockingThread { Result { try Self.build(issues: issues, in: directory) } }.get()
        }
        building[issues] = task
        return try await task.value
    }

    private static func build(issues: [String], in directory: URL) throws -> Template {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let repository = directory.appending(path: "remote.git")
        try EditingFixtures.makeRepository(at: repository)
        let founder = try EditingFixtures.Agent(startingAt: EditingFixtures.url(of: repository), in: directory, name: "founder")
        let ids = try issues.map { try founder.bd("create", $0, "--silent") }
        try founder.push()
        return Template(repository: repository, ids: ids)
    }
}

/// Waits without blocking a thread: what makes the file needs one.
func waitForFile(_ file: URL) async throws {
    let deadline = ContinuousClock.now + .seconds(180)
    while !FileManager.default.fileExists(atPath: file.path) {
        try #require(ContinuousClock.now < deadline, "\(file.lastPathComponent) did not appear")
        try await Task.sleep(for: .milliseconds(20))
    }
}
