import Foundation

public struct EngineRegistry: Sendable {
    public let engines: [ASREngine]

    public init(engines: [ASREngine]) {
        self.engines = engines
    }

    public init(locator: ToolLocator, runner: CommandRunning, helpers: URL, userCommands: [UserCommand] = []) {
        var engines: [ASREngine] = [
            QwenEngine(locator: locator, runner: runner),
            WhisperEngine(locator: locator, runner: runner),
            AppleSpeechEngine(helper: helpers.appendingPathComponent("apple_speech"), runner: runner),
            SenseVoiceEngine(locator: locator, runner: runner),
            AGYEngine(locator: locator, runner: runner),
        ]
        var seen = Set<String>()
        engines += userCommands.filter { seen.insert($0.name).inserted }
            .map { UserCommandEngine(command: $0, locator: locator, runner: runner) }
        self.engines = engines
    }

    public func engine(id: String) -> ASREngine? {
        engines.first { $0.id == id }
    }

    /// 保存した設定 → Qwen3-ASR の既定 → Apple Speech の順で、使えるものを選ぶ。
    /// どれも使えなければ Qwen3-ASR の既定にする
    public func resolve(_ saved: ModelRef) async -> ModelRef {
        let qwen = ModelRef(engine: "qwen", model: QwenEngine.defaultModel)
        let apple = ModelRef(engine: "apple", model: AppleSpeechEngine.model)
        for candidate in [saved, qwen, apple] {
            if let engine = engine(id: candidate.engine), await engine.status(model: candidate.model) == .ready {
                return candidate
            }
        }
        return qwen
    }
}
