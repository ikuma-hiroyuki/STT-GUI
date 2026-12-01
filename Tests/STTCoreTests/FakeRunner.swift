import Foundation
@testable import STTCore

/// 呼び出しを記録し、指定した結果を返す子プロセスの代役
final class FakeRunner: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CommandSpec] = []
    var handler: @Sendable (CommandSpec) throws -> CommandResult

    init(_ handler: @escaping @Sendable (CommandSpec) throws -> CommandResult = { _ in CommandResult(exitCode: 0) }) {
        self.handler = handler
    }

    var calls: [CommandSpec] { lock.withLock { recorded } }

    func run(_ spec: CommandSpec, onOutput: (@Sendable (String) -> Void)?) async throws -> CommandResult {
        lock.withLock { recorded.append(spec) }
        return try handler(spec)
    }
}

func makeExecutable(_ root: URL, _ relative: String) throws -> URL {
    let url = try touch(root, relative, "#!/bin/sh\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

/// 引数の直後の値
func argument(_ spec: CommandSpec, after flag: String) -> String? {
    guard let i = spec.arguments.firstIndex(of: flag), i + 1 < spec.arguments.count else { return nil }
    return spec.arguments[i + 1]
}
