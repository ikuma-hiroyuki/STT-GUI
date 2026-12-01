import Darwin
import Foundation

public struct CommandSpec: Sendable {
    public var executable: URL
    public var arguments: [String]
    /// 基本の環境に上書きする値
    public var environment: [String: String]
    public var currentDirectory: URL?
    public var stdin: Data?
    public var timeout: TimeInterval?

    public init(executable: URL, arguments: [String], environment: [String: String] = [:],
                currentDirectory: URL? = nil, stdin: Data? = nil, timeout: TimeInterval? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
        self.stdin = stdin
        self.timeout = timeout
    }
}

public struct CommandResult: Sendable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: Data = Data(), stderr: Data = Data(), timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public protocol CommandRunning: Sendable {
    func run(_ spec: CommandSpec, onOutput: (@Sendable (String) -> Void)?) async throws -> CommandResult
}

/// 子プロセスを独立したプロセスグループで起動し、停止と時間切れではグループごと止める
public struct ProcessRunner: CommandRunning {
    private let killGrace: TimeInterval

    public init(killGrace: TimeInterval = 5) {
        self.killGrace = killGrace
    }

    public func run(_ spec: CommandSpec, onOutput: (@Sendable (String) -> Void)?) async throws -> CommandResult {
        try Task.checkCancellation()
        let cancel = CancelFlag()
        let grace = killGrace
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(with: Result {
                        try Self.execute(spec, killGrace: grace, cancel: cancel, onOutput: onOutput)
                    })
                }
            }
        } onCancel: {
            cancel.set()
        }
    }

    static func baseEnvironment(_ current: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = current
        let home = env["HOME"] ?? NSHomeDirectory()
        var path = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        for entry in (env["PATH"] ?? "").split(separator: ":").map(String.init) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        where !path.contains(entry) {
            path.append(entry)
        }
        env["PATH"] = path.joined(separator: ":")
        return env
    }

    private static func execute(_ spec: CommandSpec, killGrace: TimeInterval, cancel: CancelFlag,
                                onOutput: (@Sendable (String) -> Void)?) throws -> CommandResult {
        var inPipe: [Int32] = [-1, -1], outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        defer {
            for fd in inPipe + outPipe + errPipe where fd >= 0 { close(fd) }
        }
        guard pipe(&inPipe) == 0, pipe(&outPipe) == 0, pipe(&errPipe) == 0 else { throw posixError(errno) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        if let directory = spec.currentDirectory {
            posix_spawn_file_actions_addchdir(&actions, directory.path)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        posix_spawnattr_setsigmask(&attributes, &emptyMask)
        posix_spawnattr_setpgroup(&attributes, 0)
        // CLOEXEC_DEFAULT: 同時に起動した別の子へパイプが漏れて EOF が来なくなるのを防ぐ
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK))

        let argv = ([spec.executable.path] + spec.arguments).map { strdup($0) } + [nil]
        let envp = baseEnvironment().merging(spec.environment) { $1 }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv + envp { free(pointer) }
        }

        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, spec.executable.path, &actions, &attributes, argv, envp)
        guard spawned == 0 else { throw posixError(spawned) }

        func closeFD(_ fd: inout Int32) {
            if fd >= 0 { close(fd) }
            fd = -1
        }
        closeFD(&inPipe[0])
        closeFD(&outPipe[1])
        closeFD(&errPipe[1])
        for fd in [inPipe[1], outPipe[0], errPipe[0]] {
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        }
        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)

        let input = spec.stdin ?? Data()
        var written = 0
        if input.isEmpty { closeFD(&inPipe[1]) }

        var out = Data(), err = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)

        func drain(_ fd: inout Int32, into data: inout Data) {
            while fd >= 0 {
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    data.append(contentsOf: buffer[0..<count])
                    onOutput?(String(decoding: buffer[0..<count], as: UTF8.self))
                } else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                    return
                } else {
                    closeFD(&fd)
                }
            }
        }

        let deadline = spec.timeout.map { Date().addingTimeInterval($0) }
        var status: Int32 = 0
        var exitedAt: Date?
        var terminatedAt: Date?
        var sentKill = false
        var timedOut = false
        var cancelled = false

        while true {
            var fds = [
                pollfd(fd: inPipe[1], events: Int16(POLLOUT), revents: 0),
                pollfd(fd: outPipe[0], events: Int16(POLLIN), revents: 0),
                pollfd(fd: errPipe[0], events: Int16(POLLIN), revents: 0),
            ]
            _ = poll(&fds, nfds_t(fds.count), 20)

            if inPipe[1] >= 0 && fds[0].revents != 0 {
                let count = input.withUnsafeBytes {
                    write(inPipe[1], $0.baseAddress!.advanced(by: written), input.count - written)
                }
                if count > 0 { written += count }
                let broken = count < 0 && errno != EAGAIN && errno != EINTR
                if written >= input.count || broken { closeFD(&inPipe[1]) }
            }
            drain(&outPipe[0], into: &out)
            drain(&errPipe[0], into: &err)

            if exitedAt == nil && waitpid(pid, &status, WNOHANG) == pid {
                exitedAt = Date()
            }

            if terminatedAt == nil {
                if cancel.isSet {
                    cancelled = true
                } else if let deadline, exitedAt == nil, Date() >= deadline {
                    timedOut = true
                }
                if cancelled || timedOut {
                    terminatedAt = Date()
                    kill(-pid, SIGTERM)
                }
            }
            if let terminatedAt, !sentKill, Date().timeIntervalSince(terminatedAt) >= killGrace {
                sentKill = true
                kill(-pid, SIGKILL)
            }

            if let exitedAt {
                // 停止中は、グループが空になるか SIGKILL を送るまで待つ
                if terminatedAt != nil && !sentKill && kill(-pid, 0) == 0 { continue }
                if outPipe[0] < 0 && errPipe[0] < 0 { break }
                // 孫がパイプを持ち続けている
                if Date().timeIntervalSince(exitedAt) >= 2 {
                    kill(-pid, SIGKILL)
                    drain(&outPipe[0], into: &out)
                    drain(&errPipe[0], into: &err)
                    break
                }
            }
        }

        if cancelled { throw CancellationError() }
        let signal = status & 0x7f
        let code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        return CommandResult(exitCode: code, stdout: out, stderr: err, timedOut: timedOut)
    }

    private static func posixError(_ code: Int32) -> Error {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))])
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
