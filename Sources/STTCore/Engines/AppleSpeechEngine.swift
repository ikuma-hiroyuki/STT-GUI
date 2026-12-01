import Foundation

/// macOS に内蔵の文字起こし。モデルは macOS が管理するので、何も入れなくても使える
public struct AppleSpeechEngine: ASREngine {
    public static let model = "ja-JP"
    public let id = "apple"
    public let displayName = "Apple Speech"
    private let helper: URL
    private let runner: CommandRunning

    public init(helper: URL, runner: CommandRunning) {
        self.helper = helper
        self.runner = runner
    }

    public func models() -> [String] { [Self.model] }

    public func status(model: String) async -> EngineStatus {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            return .missing("補助ツール apple_speech がありません")
        }
        let spec = CommandSpec(executable: helper, arguments: ["--check"], timeout: 60)
        guard let result = try? await runner.run(spec, onOutput: nil), result.exitCode == 0, !result.timedOut else {
            return .unsupported("このMacでは日本語の Apple Speech を使えません")
        }
        return .ready
    }

    public func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                           log: @escaping @Sendable (String) -> Void) async throws -> Transcript {
        let output = workDirectory.appendingPathComponent("apple.json")
        let spec = CommandSpec(executable: helper, arguments: [audio.path, output.path], timeout: timeout)
        let result = try await execute(spec, runner: runner, log: log)
        guard let data = try? Data(contentsOf: output) else {
            throw ASRError.failed("Apple Speech の出力がありません: \(tail(result.stderr))")
        }
        return try MLXOutput.parse(data)
    }
}
