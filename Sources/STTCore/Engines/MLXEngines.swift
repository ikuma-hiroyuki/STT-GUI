import Foundation

/// mlx-audio と mlx-whisper が出力する JSON
public enum MLXOutput {
    private struct Item: Decodable {
        var text: String
        var start: Double?
        var end: Double?
    }

    private struct Body: Decodable {
        var text: String?
        var segments: [Item]?
        var sentences: [Item]?
    }

    public static func parse(_ data: Data) throws -> Transcript {
        let body = try JSONDecoder().decode(Body.self, from: data)
        var segments = (body.sentences ?? body.segments ?? [])
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { Segment(text: $0.text, start: $0.start, end: $0.end) }
        let whole = (body.text ?? segments.map(\.text).joined()).trimmingCharacters(in: .whitespacesAndNewlines)
        if segments.isEmpty && !whole.isEmpty { segments = [Segment(text: whole)] }
        guard !segments.isEmpty else { throw ASRError.emptyResult }
        return Transcript(text: whole.isEmpty ? segments.map(\.text).joined() : whole, segments: segments)
    }
}

/// Python のパッケージで動くエンジンに共通の検出
struct PythonRuntime: Sendable {
    let locator: ToolLocator
    let runner: CommandRunning
    let package: String

    /// import すると GPU の初期化まで走るため、存在だけを調べる
    func python() async -> URL? {
        for candidate in locator.pythonCandidates() {
            let spec = CommandSpec(
                executable: candidate,
                arguments: ["-I", "-c", "import importlib.util,sys;sys.exit(0 if importlib.util.find_spec('\(package)') else 1)"],
                timeout: 60)
            if let result = try? await runner.run(spec, onOutput: nil), result.exitCode == 0 { return candidate }
        }
        return nil
    }
}

/// Qwen と Whisper に共通のモデルの扱い
struct MLXCatalog: Sendable {
    let locator: ToolLocator
    let engine: String
    let runtime: PythonRuntime
    let packageName: String
    let accepts: @Sendable (String) -> Bool
    let nameFilter: String

    func available() -> [MLXModel] {
        let custom = locator.customModels(engine: engine, containing: nameFilter)
        return locator.mlxModels(engine: engine, containing: nameFilter)
            .filter { model in custom.contains(model) || accepts(model.id) }
    }

    func model(_ id: String) -> MLXModel? {
        available().first { $0.id == id }
    }

    private var missingModel: String {
        if locator.overrides["model.\(engine)"] != nil && locator.customModels(engine: engine, containing: nameFilter).isEmpty {
            return "指定した場所にモデルがありません"
        }
        return "モデルがキャッシュにありません"
    }

    func status(_ id: String) async -> EngineStatus {
        guard await runtime.python() != nil else { return .missing("\(packageName) の入ったPythonが見つかりません") }
        return model(id) == nil ? .missing(missingModel) : .ready
    }

    func prepare(_ id: String) async throws -> (python: URL, model: MLXModel) {
        guard let python = await runtime.python() else {
            throw ASRError.notReady("\(packageName) の入ったPythonが見つかりません")
        }
        guard let model = model(id) else { throw ASRError.notReady(missingModel) }
        return (python, model)
    }
}

public struct QwenEngine: ASREngine {
    public static let defaultModel = "mlx-community/Qwen3-ASR-1.7B-8bit"
    public let id = "qwen"
    public let displayName = "Qwen3-ASR"
    private let runner: CommandRunning
    private let catalog: MLXCatalog

    public init(locator: ToolLocator, runner: CommandRunning) {
        self.runner = runner
        catalog = MLXCatalog(locator: locator, engine: "qwen",
                             runtime: PythonRuntime(locator: locator, runner: runner, package: "mlx_audio"),
                             packageName: "mlx-audio", accepts: { _ in true }, nameFilter: "Qwen3-ASR")
    }

    public func models() -> [String] {
        let found = catalog.available().map(\.id)
        guard !found.isEmpty else { return [Self.defaultModel] }
        // 指定した場所のモデルがあれば先頭のまま。なければ既定のモデルを先頭にする
        if catalog.locator.overrides["model.qwen"] != nil { return found }
        return found.filter { $0 == Self.defaultModel } + found.filter { $0 != Self.defaultModel }
    }

    public func status(model: String) async -> EngineStatus {
        await catalog.status(model)
    }

    public func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                           log: @escaping @Sendable (String) -> Void) async throws -> Transcript {
        let (python, found) = try await catalog.prepare(model)
        let output = workDirectory.appendingPathComponent("out")
        let spec = CommandSpec(
            executable: python,
            arguments: ["-m", "mlx_audio.stt.generate", "--model", model, "--audio", audio.path,
                        "--output-path", output.path, "--format", "json",
                        "--language", "Japanese", "--chunk-duration", "30"],
            environment: found.environment, currentDirectory: workDirectory, timeout: timeout)
        let result = try await execute(spec, runner: runner, log: log)
        guard let data = try? Data(contentsOf: output.appendingPathExtension("json")) else {
            throw ASRError.failed("Qwen3-ASR の出力がありません: \(tail(result.stderr))")
        }
        return try MLXOutput.parse(data)
    }
}

public struct WhisperEngine: ASREngine {
    public let id = "whisper"
    public let displayName = "Whisper"
    private let runner: CommandRunning
    private let catalog: MLXCatalog

    private static let script = """
    import json, sys
    import mlx_whisper
    result = mlx_whisper.transcribe(sys.argv[1], path_or_hf_repo=sys.argv[2], language='ja', condition_on_previous_text=False, verbose=None)
    segments = [{'text': s['text'], 'start': s['start'], 'end': s['end']} for s in result['segments']]
    with open(sys.argv[3], 'w', encoding='utf-8') as f:
        json.dump({'text': result['text'], 'segments': segments}, f, ensure_ascii=False)
    """

    public init(locator: ToolLocator, runner: CommandRunning) {
        self.runner = runner
        // mlx 形式でないモデルは mlx-whisper で読めない
        catalog = MLXCatalog(locator: locator, engine: "whisper",
                             runtime: PythonRuntime(locator: locator, runner: runner, package: "mlx_whisper"),
                             packageName: "mlx-whisper", accepts: { $0.localizedCaseInsensitiveContains("mlx") },
                             nameFilter: "whisper")
    }

    public func models() -> [String] {
        catalog.available().map(\.id)
    }

    public func status(model: String) async -> EngineStatus {
        await catalog.status(model)
    }

    public func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                           log: @escaping @Sendable (String) -> Void) async throws -> Transcript {
        let (python, found) = try await catalog.prepare(model)
        let output = workDirectory.appendingPathComponent("out.json")
        // path_or_hf_repo はリポジトリ名もフォルダも受け付ける
        let spec = CommandSpec(executable: python, arguments: ["-c", Self.script, audio.path, model, output.path],
                               environment: found.environment, currentDirectory: workDirectory, timeout: timeout)
        let result = try await execute(spec, runner: runner, log: log)
        guard let data = try? Data(contentsOf: output) else {
            throw ASRError.failed("Whisper の出力がありません: \(tail(result.stderr))")
        }
        return try MLXOutput.parse(data)
    }
}
