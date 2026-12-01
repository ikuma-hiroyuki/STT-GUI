import Foundation
import Testing
@testable import STTCore

private let rate = 16000

private func run(_ engine: ASREngine, model: String, audio: URL = URL(fileURLWithPath: "/in/a b.m4a")) async throws -> Transcript {
    try await engine.transcribe(audio: audio, model: model, workDirectory: try makeTempDir(), timeout: 900, log: { _ in })
}

private func ok(_ stdout: String = "", stderr: String = "") -> CommandResult {
    CommandResult(exitCode: 0, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))
}

private struct Stub: ASREngine {
    let id: String
    let displayName = "stub"
    let result: EngineStatus
    func models() -> [String] { ["ja-JP"] }
    func status(model: String) async -> EngineStatus { result }
    func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                    log: @escaping @Sendable (String) -> Void) async throws -> Transcript { throw ASRError.emptyResult }
}

@Suite struct ExtraEngineTests {
    // MARK: 無音での区切り

    @Test func 区切りは18から29秒の無音を使う() {
        let pauses = [10 * rate, 20 * rate, 25 * rate, 29 * rate + 1, 45 * rate]
        #expect(AudioTools.chunkBoundaries(sampleCount: 60 * rate, pauses: pauses) == [0, 25 * rate, 45 * rate, 60 * rate])
    }

    @Test func 無音がなければ28秒() {
        #expect(AudioTools.chunkBoundaries(sampleCount: 40 * rate, pauses: []) == [0, 28 * rate, 40 * rate])
    }

    @Test func 三十秒以下は区切らない() {
        #expect(AudioTools.chunkBoundaries(sampleCount: 30 * rate, pauses: [20 * rate]) == [0, 30 * rate])
    }

    @Test func 無音の中央を秒で返す() async throws {
        let log = "[silencedetect] silence_start: 1\n[silencedetect] silence_end: 3.5 | silence_duration: 1.0\n"
        let tools = AudioTools(ffmpeg: URL(fileURLWithPath: "/f/ffmpeg"), runner: FakeRunner { _ in ok(stderr: log) })
        #expect(try await tools.silenceMidpoints(of: URL(fileURLWithPath: "/a.m4a")) == [3.0])
    }

    // MARK: コマンドの雛形

    @Test func 雛形は空白を含むパスを1引数にする() throws {
        let args = try CommandTemplate.arguments(#"tool --in {input} --label "a b" --out={output_txt} 'x y'"#,
                                                 values: ["input": "/p q/a.m4a", "output_txt": "/o/r.txt"])
        #expect(args == ["tool", "--in", "/p q/a.m4a", "--label", "a b", "--out=/o/r.txt", "x y"])
    }

    @Test func inputがない雛形や閉じない引用符はエラー() {
        #expect(throws: (any Error).self) { try CommandTemplate.arguments("tool", values: [:]) }
        #expect(throws: (any Error).self) { try CommandTemplate.arguments("tool \"{input}", values: ["input": "a"]) }
    }

    @Test func ユーザーコマンドはtxtだけの出力を時刻なし1区間にする() async throws {
        let home = try makeTempDir()
        let tool = try makeExecutable(home, "tool")
        let runner = FakeRunner { spec in
            try Data("結果の文\n".utf8).write(to: URL(fileURLWithPath: spec.arguments[1]))
            return ok()
        }
        let engine = UserCommandEngine(command: UserCommand(name: "my", model: "m1", template: "\(tool.path) {input} {output_txt}"),
                                       locator: ToolLocator(home: home, environment: [:]), runner: runner)
        #expect(engine.id == "user:my")
        #expect(engine.models() == ["m1"])
        #expect(await engine.status(model: "m1") == .ready)
        let t = try await run(engine, model: "m1")
        #expect(t == Transcript(text: "結果の文", segments: [Segment(text: "結果の文")]))
        #expect(runner.calls[0].arguments[0] == "/in/a b.m4a")
    }

    @Test func ユーザーコマンドはjson出力を優先し実行ファイルがなければ未検出() async throws {
        let home = try makeTempDir()
        let tool = try makeExecutable(home, "tool")
        let runner = FakeRunner { spec in
            try Data(#"{"segments":[{"text":"j","start":1,"end":2}]}"#.utf8).write(to: URL(fileURLWithPath: spec.arguments[1]))
            return ok()
        }
        let locator = ToolLocator(home: home, environment: [:])
        let engine = UserCommandEngine(command: UserCommand(name: "j", model: "m", template: "\(tool.path) {input} {output_json}"),
                                       locator: locator, runner: runner)
        #expect(try await run(engine, model: "m").segments == [Segment(text: "j", start: 1, end: 2)])
        let missing = UserCommandEngine(command: UserCommand(name: "x", model: "m", template: "/none {input}"),
                                        locator: locator, runner: runner)
        guard case .missing = await missing.status(model: "m") else { Issue.record("未検出でない"); return }
    }

    // MARK: SenseVoice

    private func senseVoice(lines: String) throws -> (SenseVoiceEngine, FakeRunner, String) {
        let home = try makeTempDir()
        let binary = try makeExecutable(home, "kenko-sense")
        let gguf = try touch(home, "S.gguf")
        let ffmpeg = try makeExecutable(home, "ffmpeg")
        let runner = FakeRunner { spec in
            if spec.executable.lastPathComponent == "kenko-sense" { return ok(lines) }
            if spec.arguments.contains("f32le") {
                try Data(count: 40 * rate * 4).write(to: URL(fileURLWithPath: spec.arguments.last!))
            }
            return ok()
        }
        let overrides = PathOverrides(values: ["sensevoiceBinary": binary.path, "sensevoiceModel": gguf.path, "ffmpeg": ffmpeg.path])
        return (SenseVoiceEngine(locator: ToolLocator(home: home, overrides: overrides, environment: [:]), runner: runner), runner, gguf.path)
    }

    @Test func SenseVoiceは区間の時刻を区切り位置から付ける() async throws {
        let (engine, runner, gguf) = try senseVoice(lines: "一\n二\n")
        #expect(engine.models() == [gguf])
        #expect(await engine.status(model: gguf) == .ready)
        let t = try await run(engine, model: gguf)
        #expect(t.segments == [Segment(text: "一", start: 0, end: 28), Segment(text: "二", start: 28, end: 40)])
        #expect(t.text == "一二")
        let call = try #require(runner.calls.last)
        #expect(call.arguments.count == 3 && call.arguments[0] == gguf)
    }

    @Test func SenseVoiceの行数が合わなければ失敗() async throws {
        let (engine, _, gguf) = try senseVoice(lines: "一\n")
        await #expect(throws: (any Error).self) { try await run(engine, model: gguf) }
    }

    // MARK: Apple Speech と切り替え

    @Test func AppleSpeechは補助ツールで状態を確かめて実行する() async throws {
        let home = try makeTempDir()
        let helper = try makeExecutable(home, "apple_speech")
        let runner = FakeRunner { spec in
            if spec.arguments != ["--check"] {
                try Data(#"{"text":"a","segments":[{"text":"a","start":0,"end":1}]}"#.utf8).write(to: URL(fileURLWithPath: spec.arguments[1]))
            }
            return ok()
        }
        let engine = AppleSpeechEngine(helper: helper, runner: runner)
        #expect(await engine.status(model: "ja-JP") == .ready)
        #expect(try await run(engine, model: "ja-JP").text == "a")
        let unsupported = AppleSpeechEngine(helper: helper, runner: FakeRunner { _ in CommandResult(exitCode: 1) })
        guard case .unsupported = await unsupported.status(model: "ja-JP") else { Issue.record("未対応でない"); return }
        guard case .missing = await AppleSpeechEngine(helper: home.appendingPathComponent("no"), runner: runner).status(model: "ja-JP")
        else { Issue.record("未検出でない"); return }
    }

    @Test func QwenがなければAppleに切り替える() async {
        let fallback = EngineRegistry(engines: [Stub(id: "qwen", result: .missing("x")), Stub(id: "apple", result: .ready)])
        #expect(await fallback.resolve(AppSettings().asr) == ModelRef(engine: "apple", model: "ja-JP"))
        let none = EngineRegistry(engines: [Stub(id: "qwen", result: .missing("x")), Stub(id: "apple", result: .missing("y"))])
        #expect(await none.resolve(ModelRef(engine: "gone", model: "m")) == AppSettings().asr)
    }

    @Test func 登録には全エンジンとユーザーコマンドが並ぶ() throws {
        let registry = EngineRegistry(locator: ToolLocator(home: try makeTempDir(), environment: [:]), runner: FakeRunner(),
                                      helpers: URL(fileURLWithPath: "/h"),
                                      userCommands: [UserCommand(name: "my", model: "m", template: "t {input}")])
        #expect(registry.engines.map(\.id) == ["qwen", "whisper", "apple", "sensevoice", "agy", "user:my"])
    }

    // MARK: モデルの場所の指定

    private func locator(_ override: URL) throws -> ToolLocator {
        ToolLocator(home: try makeTempDir(), overrides: PathOverrides(values: ["model.qwen": override.path]), environment: [:])
    }

    @Test func 指定したモデル本体のフォルダを使う() async throws {
        let root = try makeTempDir()
        try touch(root, "MyQwen/config.json")
        let model = root.appendingPathComponent("MyQwen")
        let locator = try locator(model)
        #expect(locator.mlxModels(engine: "qwen", containing: "Qwen3-ASR").first == MLXModel(id: model.path))
        let runner = FakeRunner { spec in
            if let out = argument(spec, after: "--output-path") {
                try Data(#"{"text":"a"}"#.utf8).write(to: URL(fileURLWithPath: out + ".json"))
            }
            return ok()
        }
        let python = try makeExecutable(root, "python")
        var overrides = locator.overrides
        overrides.values["python"] = python.path
        let engine = QwenEngine(locator: ToolLocator(home: root, overrides: overrides, environment: [:]), runner: runner)
        #expect(engine.models().first == model.path)
        #expect(await engine.status(model: model.path) == .ready)
        _ = try await run(engine, model: model.path)
        let call = try #require(runner.calls.last)
        #expect(argument(call, after: "--model") == model.path)
        #expect(call.environment["HF_HUB_OFFLINE"] == "1")
        #expect(call.environment["HF_HOME"] == nil)
    }

    @Test func 指定したキャッシュとhubのモデルを先に並べる() throws {
        let root = try makeTempDir()
        try touch(root, "cache/hub/models--org--Qwen3-ASR-custom/x")
        try touch(root, "anyname/models--org--Qwen3-ASR-other/x")
        let cache = root.appendingPathComponent("cache")
        let first = try locator(cache).mlxModels(engine: "qwen", containing: "Qwen3-ASR").first
        #expect(first == MLXModel(id: "org/Qwen3-ASR-custom", hfHome: cache, hubCache: cache.appendingPathComponent("hub")))
        let hub = root.appendingPathComponent("anyname")
        let second = try locator(hub).mlxModels(engine: "qwen", containing: "Qwen3-ASR").first
        #expect(second == MLXModel(id: "org/Qwen3-ASR-other", hubCache: hub))
    }

    @Test func 指定した場所にモデルがなければ理由を出す() async throws {
        let empty = try makeTempDir()
        let engine = QwenEngine(locator: try locator(empty), runner: FakeRunner())
        if case .missing(let reason) = await engine.status(model: "org/none") {
            #expect(reason.contains("指定した場所") || reason.contains("Python"))
        } else {
            Issue.record("未検出でない")
        }
    }

    @Test func Whisperはmlxのモデルだけを自動検出し日本語で実行する() async throws {
        let home = try makeTempDir()
        try touch(home, ".cache/huggingface/hub/models--mlx-community--whisper-large-v3-mlx/x")
        try touch(home, ".cache/huggingface/hub/models--openai--whisper-large-v3/x")
        let python = try makeExecutable(home, "python")
        let runner = FakeRunner { spec in
            if spec.arguments.first == "-c" {
                try Data(#"{"text":"w","segments":[{"text":"w","start":0,"end":1}]}"#.utf8)
                    .write(to: URL(fileURLWithPath: spec.arguments.last!))
            }
            return ok()
        }
        let engine = WhisperEngine(locator: ToolLocator(home: home, overrides: PathOverrides(values: ["python": python.path]),
                                                        environment: [:]), runner: runner)
        #expect(engine.models() == ["mlx-community/whisper-large-v3-mlx"])
        #expect(try await run(engine, model: engine.models()[0]).text == "w")
        let script = try #require(runner.calls.last).arguments[1]
        #expect(script.contains("language='ja'") && script.contains("condition_on_previous_text=False"))
    }

    // MARK: 指示文

    @Test func 指示文に実行方式と保存先と調査の指示が入る() {
        let text = ModelSetupPrompt.text(system: SystemInfo(osVersion: "26.6", chip: "Apple M9", memoryGB: 32))
        for word in ["mlx-audio", "mlx-whisper", "SenseVoice", "~/.cache/huggingface", "実行時点", "出典", "26.6", "Apple M9", "32GB", "確認"] {
            #expect(text.contains(word), "\(word)")
        }
        #expect(text.contains("/Users/") == false)
        #expect(SystemInfo.current().memoryGB > 0)
    }
}

/// 実機のエンジンで1件を文字起こしする。環境変数があるときだけ実行する
@Suite struct LiveEngineTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STT_LIVE_AUDIO"] != nil))
    func 実機の追加エンジン() async throws {
        let env = ProcessInfo.processInfo.environment
        let registry = EngineRegistry(locator: ToolLocator(), runner: ProcessRunner(),
                                      helpers: URL(fileURLWithPath: env["STT_LIVE_HELPERS"]!))
        for engine in registry.engines {
            let model = engine.models()[0]
            let status = await engine.status(model: model)
            print("LIVE \(engine.id) \(status) \(model)")
            guard status == .ready, engine.id != "qwen" else { continue }
            let started = Date()
            do {
                let result = try await engine.transcribe(
                    audio: URL(fileURLWithPath: env["STT_LIVE_AUDIO"]!), model: model,
                    workDirectory: try makeTempDir(), timeout: 1800, log: { _ in })
                print("LIVE \(engine.id) \(Int(Date().timeIntervalSince(started)))秒 区間\(result.segments.count) 文字\(result.text.count) 末尾\(result.segments.last?.end ?? -1) \(result.text.prefix(60))")
            } catch {
                Issue.record("\(engine.id): \(error.localizedDescription)")
            }
        }
    }
}
