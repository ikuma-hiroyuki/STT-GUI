import Foundation
import Testing
@testable import STTCore

private let qwenModel = "mlx-community/Qwen3-ASR-1.7B-8bit"

/// Python と Qwen のモデルがそろった一時HOME
private func makeHome() throws -> (URL, PathOverrides) {
    let home = try makeTempDir()
    let python = try makeExecutable(home, "py/python")
    try touch(home, ".cache/huggingface/hub/models--mlx-community--Qwen3-ASR-1.7B-8bit/config.json")
    return (home, PathOverrides(values: ["python": python.path, "hfHome": home.appendingPathComponent(".cache/huggingface").path]))
}

private func transcribe(_ runner: FakeRunner, home: URL, overrides: PathOverrides) async throws -> Transcript {
    let engine = QwenEngine(locator: ToolLocator(home: home, overrides: overrides, environment: [:]), runner: runner)
    return try await engine.transcribe(audio: home.appendingPathComponent("a b.m4a"), model: qwenModel,
                                       workDirectory: try makeTempDir(), timeout: 900, log: { _ in })
}

/// パッケージの確認には成功を返し、本体の呼び出しだけを差し替える
private func engineRunner(_ run: @escaping @Sendable (CommandSpec) throws -> CommandResult) -> FakeRunner {
    FakeRunner { spec in spec.arguments.contains("-m") ? try run(spec) : CommandResult(exitCode: 0) }
}

@Suite struct MLXEngineTests {
    @Test func 実機の出力を読める() throws {
        let url = Bundle.module.url(forResource: "qwen-sample-90s", withExtension: "json", subdirectory: "Fixtures")!
        let t = try MLXOutput.parse(Data(contentsOf: url))
        #expect(t.segments.count == 3)
        #expect(t.segments[0].start == 0.0)
        #expect(t.segments[0].end == 28.728)
        #expect(t.text.hasPrefix("データの集め方の基本"))
    }

    @Test func sentences形式も読める() throws {
        let json = #"{"text":"ab","sentences":[{"text":"ab","start":0,"end":1,"duration":1,"tokens":[]}]}"#
        #expect(try MLXOutput.parse(Data(json.utf8)).segments == [Segment(text: "ab", start: 0, end: 1)])
    }

    @Test func 時刻がnullや欠落でも読め空の区間は捨てる() throws {
        let json = #"{"text":"ab","segments":[{"text":"a","start":null,"end":null},{"text":"  "},{"text":"b"}]}"#
        #expect(try MLXOutput.parse(Data(json.utf8)).segments == [Segment(text: "a"), Segment(text: "b")])
    }

    @Test func 空の結果はエラー() {
        #expect(throws: ASRError.self) { try MLXOutput.parse(Data(#"{"text":" ","segments":[]}"#.utf8)) }
    }

    @Test func Qwenの引数と環境が仕様どおり() async throws {
        let (home, overrides) = try makeHome()
        let runner = engineRunner { spec in
            let out = argument(spec, after: "--output-path")! + ".json"
            try Data(#"{"text":"a","segments":[{"text":"a","start":0,"end":1}]}"#.utf8).write(to: URL(fileURLWithPath: out))
            return CommandResult(exitCode: 0)
        }
        #expect(try await transcribe(runner, home: home, overrides: overrides).text == "a")
        let spec = runner.calls.last!
        #expect(spec.executable.path == overrides.values["python"])
        #expect(Array(spec.arguments.prefix(2)) == ["-m", "mlx_audio.stt.generate"])
        #expect(argument(spec, after: "--model") == qwenModel)
        #expect(argument(spec, after: "--audio")?.hasSuffix("a b.m4a") == true)
        #expect(argument(spec, after: "--format") == "json")
        #expect(argument(spec, after: "--language") == "Japanese")
        #expect(argument(spec, after: "--chunk-duration") == "30")
        #expect(spec.environment["HF_HUB_OFFLINE"] == "1")
        #expect(spec.environment["HF_HOME"] == overrides.values["hfHome"])
        #expect(spec.timeout == 900)
    }

    @Test func 出力がなければ失敗し標準エラーを伝える() async throws {
        let (home, overrides) = try makeHome()
        let runner = engineRunner { _ in CommandResult(exitCode: 0, stderr: Data("boom".utf8)) }
        await #expect { try await transcribe(runner, home: home, overrides: overrides) } throws: {
            $0.localizedDescription.contains("boom")
        }
    }

    @Test func 時間切れは失敗になる() async throws {
        let (home, overrides) = try makeHome()
        let runner = engineRunner { _ in CommandResult(exitCode: 143, timedOut: true) }
        await #expect { try await transcribe(runner, home: home, overrides: overrides) } throws: {
            $0.localizedDescription.contains("時間制限")
        }
    }

    @Test func 状態は理由つきで返る() async throws {
        let (home, overrides) = try makeHome()
        let locator = ToolLocator(home: home, overrides: overrides, environment: [:])
        let ok = QwenEngine(locator: locator, runner: FakeRunner())
        #expect(await ok.status(model: qwenModel) == .ready)
        #expect(await ok.status(model: "mlx-community/none") == .missing("モデルがキャッシュにありません"))
        let noPackage = QwenEngine(locator: locator, runner: FakeRunner { _ in CommandResult(exitCode: 1) })
        #expect(await noPackage.status(model: qwenModel) == .missing("mlx-audio の入ったPythonが見つかりません"))
        #expect(ok.models() == [qwenModel])
    }

    @Test func Whisperのモデルがなければ一覧は空() throws {
        let home = try makeTempDir()
        let engine = WhisperEngine(locator: ToolLocator(home: home, environment: [:]), runner: FakeRunner())
        #expect(engine.models() == [])
    }

    @Test func 指定した実行ファイルを優先する() throws {
        let home = try makeTempDir()
        let local = try makeExecutable(home, ".local/bin/codex")
        let custom = try makeExecutable(home, "x/codex")
        let plain = ToolLocator(home: home, overrides: PathOverrides(), environment: [:])
        #expect(plain.executable("codex")?.path == local.path)
        let specified = ToolLocator(home: home, overrides: PathOverrides(values: ["codex": custom.path]), environment: [:])
        #expect(specified.executable("codex")?.path == custom.path)
        #expect(plain.executable("no-such-tool-xyz") == nil)
    }
}
