import Foundation
@testable import BeadsKit

/// A throwaway ssh server that serves one bare repository as `/o/r.git`, to test the app's own ssh options.
///
/// It listens on 127.0.0.1 only, accepts one key made for it, and a forced command runs nothing but
/// `git-upload-pack` and `git-receive-pack` for that repository. Without a command it greets like GitHub.
final class LoopbackSSH {
    let port: Int
    let identity: SSHIdentity
    private let directory: URL
    private let server: Process
    /// The server lives as long as this pipe is open.
    private let lifeline: Pipe
    private let exited = DispatchSemaphore(value: 0)
    /// Environment of the last `trust`, needed to close its shared connection.
    private var client: ToolEnvironment?

    /// Whether sshd can run here at all (it needs the system's sshd and permission to listen).
    static let isAvailable: Bool = {
        let root = FileManager.default.temporaryDirectory.appending(path: "beadskit-ssh-probe-\(getpid())")
        defer { try? FileManager.default.removeItem(at: root) }
        guard let server = try? LoopbackSSH(serving: root.appending(path: "none.git"), in: root) else { return false }
        server.stop()
        return true
    }()

    struct StartFailure: Error { let log: String }

    init(serving repository: URL, in root: URL) throws {
        directory = root.appending(path: "ssh-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let hostKey = directory.appending(path: "host"), clientKey = directory.appending(path: "client")
        for key in [hostKey, clientKey] {
            try EditingFixtures.run(URL(filePath: "/usr/bin/ssh-keygen"),
                                    ["-q", "-t", "ed25519", "-N", "", "-C", "beadskit-test", "-f", key.path], environment: [:])
        }
        identity = SSHIdentity(privateKeyPath: clientKey.path)
        port = try Self.freePort()

        let command = directory.appending(path: "forced-command.sh")
        try """
        #!/bin/sh
        export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
        case "$SSH_ORIGINAL_COMMAND" in
          "git-upload-pack '/o/r.git'")
            exec /usr/bin/git upload-pack '\(repository.path)' ;;
          "git-receive-pack '/o/r.git'")
            if [ -e '\(directory.path)/read-only' ]; then
              echo "ERROR: Permission to o/r.git denied to u." >&2
              exit 1
            fi
            exec /usr/bin/git receive-pack '\(repository.path)' ;;
          "")
            echo "Hi u! You've successfully authenticated, but GitHub does not provide shell access." >&2
            exit 1 ;;
        esac
        echo "refused: $SSH_ORIGINAL_COMMAND" >&2
        exit 1

        """.write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)

        let config = directory.appending(path: "sshd_config")
        try """
        ListenAddress 127.0.0.1
        Port \(port)
        HostKey \(hostKey.path)
        PidFile none
        AllowUsers \(NSUserName())
        AuthorizedKeysFile \(clientKey.path).pub
        AuthenticationMethods publickey
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        UsePAM no
        StrictModes no
        PermitUserRC no
        PermitTTY no
        DisableForwarding yes
        ForceCommand \(command.path)
        PerSourcePenalties no
        LogLevel VERBOSE

        """.write(to: config, atomically: true, encoding: .utf8)

        // The shell stops exactly the sshd it started when the pipe closes: in `stop()`, and also if the test process
        // dies without calling it.
        lifeline = Pipe()
        server = Process()
        server.executableURL = URL(filePath: "/bin/sh")
        server.arguments = ["-c", #"/usr/sbin/sshd -D -f "$1" -E "$2" & read -r _; kill $!; wait"#, "sh", config.path, Self.log(in: directory).path]
        server.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        server.standardInput = lifeline
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        // Not `waitUntilExit()`: it can hang on another thread than the one that called `run()`.
        server.terminationHandler = { [exited] _ in exited.signal() }
        try server.run()

        let deadline = Date.now.addingTimeInterval(5)
        while !Self.isListening(port) {
            guard Date.now < deadline else {
                let log = (try? String(contentsOf: Self.log(in: directory), encoding: .utf8)) ?? ""
                stop()
                throw StartFailure(log: log)
            }
            usleep(20_000)
        }
    }

    deinit { stop() }

    /// `Project.remote` for the served repository.
    var remote: RemoteURL { RemoteURL(user: NSUserName(), host: "127.0.0.1", port: port, owner: "o", repo: "r") }

    /// Adds the host key to the app's own known_hosts; call it after `AppPaths.prepare()`.
    func trust(in env: ToolEnvironment) throws {
        client = env
        let key = try String(contentsOf: directory.appending(path: "host.pub"), encoding: .utf8)
            .split(separator: " ").prefix(2).joined(separator: " ")
        let file = try FileHandle(forWritingTo: env.paths.knownHostsFile)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data("[127.0.0.1]:\(port) \(key)\n".utf8))
    }

    /// Refuse pushes with GitHub's words for a key without write access.
    func refuseWrites() throws {
        try Data().write(to: directory.appending(path: "read-only"))
    }

    /// Number of logins so far: commands that share a connection do not add to it.
    var loginCount: Int {
        let log = (try? String(contentsOf: Self.log(in: directory), encoding: .utf8)) ?? ""
        return log.components(separatedBy: "Accepted publickey").count - 1
    }

    /// Closes the shared connection first: its session would outlive the listener and keep serving.
    func stop() {
        guard server.isRunning else { return }
        if let client {
            _ = try? EditingFixtures.run(
                client.sshExecutable,
                client.sshOptions(identity, host: remote.host) + ["-O", "exit", "-p", "\(port)", "\(remote.user)@\(remote.host)"],
                environment: client.gitEnvironment(identity, host: remote.host))
        }
        try? lifeline.fileHandleForWriting.close()
        exited.wait()
    }

    private static func log(in directory: URL) -> URL { directory.appending(path: "sshd.log") }

    // MARK: - Ports

    /// A port that was free a moment ago.
    static func freePort() throws -> Int {
        let listener = try LoopbackListener()
        defer { listener.close() }
        return listener.port
    }

    private static func isListening(_ port: Int) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        return LoopbackListener.withAddress(port: port) { connect(descriptor, $0, $1) } == 0
    }
}

/// A TCP socket on 127.0.0.1 that accepts nothing by itself, to see whether anybody tried to connect.
struct LoopbackListener {
    let port: Int
    private let descriptor: Int32

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        let bound = Self.withAddress(port: 0) { bind(descriptor, $0, $1) }
        guard descriptor >= 0, bound == 0, listen(descriptor, 16) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        port = Int(UInt16(bigEndian: address.sin_port))
        self.descriptor = descriptor
    }

    func close() { Darwin.close(descriptor) }

    /// Whether a connection is waiting to be accepted.
    func hasVisitor() -> Bool {
        var request = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&request, 1, 200) > 0
    }

    static func withAddress<T>(port: Int, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
}
