import Foundation

public enum EngineStatus: Equatable, Sendable {
    case ready
    case missing(String)
    case unsupported(String)
}

public protocol ASREngine: Sendable {
    var id: String { get }
    var displayName: String { get }
    func models() -> [String]
    func status(model: String) async -> EngineStatus
    func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                    log: @escaping @Sendable (String) -> Void) async throws -> Transcript
}

public enum ASRError: Error, LocalizedError {
    case notReady(String)
    case failed(String)
    case emptyResult

    public var errorDescription: String? {
        switch self {
        case .notReady(let reason): return "エンジンを使えません: \(reason)"
        case .failed(let reason): return reason
        case .emptyResult: return "文字起こしの結果が空です"
        }
    }
}

extension ASREngine {
    /// エンジンの子プロセスを実行し、時間切れと異常終了をエラーにする
    func execute(_ spec: CommandSpec, runner: CommandRunning,
                 log: @escaping @Sendable (String) -> Void) async throws -> CommandResult {
        let result = try await runner.run(spec, onOutput: log)
        if result.timedOut { throw ASRError.failed("\(displayName) が時間制限を超えました") }
        guard result.exitCode == 0 else {
            throw ASRError.failed("\(displayName) が失敗しました(終了コード \(result.exitCode)): \(tail(result.stderr))")
        }
        return result
    }
}
