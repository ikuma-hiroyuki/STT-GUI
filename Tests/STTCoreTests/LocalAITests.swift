import Foundation
import Testing
@testable import STTCore

private let exe = URL(fileURLWithPath: "/x/bin")

private func invocation(_ provider: AIProvider, _ model: String) -> AIInvocation {
    AIClient.invocation(provider: provider, model: model, executable: exe, prompt: "質問",
                        workDirectory: URL(fileURLWithPath: "/w"))
}

@Suite struct LocalAITests {
    @Test func 並びは外部の3つの後にローカル() {
        #expect(AIProvider.allCases == [.codex, .claude, .agy, .ollama, .mlx])
        #expect(AIProvider.allCases.filter { $0.isLocal } == [.ollama, .mlx])
    }

    @Test func Ollamaの一覧はcloudを除く() {
        let output = """
        NAME                    ID      SIZE    MODIFIED
        lfm2.5:latest           abc     1.2 GB  2 days ago
        qwen4:30b-cloud         def     -       1 day ago
        gpt-oss:cloud           ghi     -       1 day ago
        hf.co/org/m-GGUF:Q4     jkl     4 GB    now
        """
        #expect(AIModels.ollama(listOutput: output).map(\.id) == ["lfm2.5:latest", "hf.co/org/m-GGUF:Q4"])
        #expect(AIModels.ollama(listOutput: "") == [])
    }

    @Test func Ollamaの引数は標準入力で渡す() {
        let i = invocation(.ollama, "lfm2.5:latest")
        #expect(i.spec.arguments == ["run", "lfm2.5:latest", "--nowordwrap"])
        #expect(i.spec.stdin == Data("質問".utf8))
        #expect(i.outputFile == nil)
    }

    @Test func MLXの引数とオフライン指定() async throws {
        #expect(invocation(.mlx, "org/m").spec.arguments ==
                ["-m", "mlx_lm", "generate", "--model", "org/m", "--prompt", "-", "--max-tokens", "4096", "--verbose", "False"])
        let runner = FakeRunner { _ in CommandResult(exitCode: 0, stdout: Data("答".utf8)) }
        let client = AIClient(provider: .mlx, model: "org/m", executable: exe, runner: runner,
                              environment: ["HF_HUB_OFFLINE": "1"])
        #expect(try await client.ask("q") == "答")
        #expect(runner.calls[0].environment["HF_HUB_OFFLINE"] == "1")
        #expect(runner.calls[0].timeout == 1800)
        let cloud = AIClient(provider: .codex, model: "m", executable: exe, runner: runner)
        _ = try? await cloud.ask("q")
        #expect(runner.calls[1].timeout == 600)
    }

    @Test func MLXは会話用のモデルだけを一覧にする() async throws {
        let home = try makeTempDir()
        let python = try makeExecutable(home, "python")
        let hub = ".cache/huggingface/hub"
        try touch(home, "\(hub)/models--org--chat-4bit/snapshots/a/chat_template.jinja")
        try touch(home, "\(hub)/models--org--chat2/snapshots/a/tokenizer_config.json", #"{"chat_template":"x"}"#)
        try touch(home, "\(hub)/models--org--base/snapshots/a/tokenizer_config.json", "{}")
        try touch(home, "\(hub)/models--org--Qwen3-ASR-x/snapshots/a/chat_template.jinja")
        let locator = ToolLocator(home: home, overrides: PathOverrides(values: ["python": python.path]), environment: [:])
        let detector = AIDetector(locator: locator, runner: FakeRunner(), home: home)
        #expect(await detector.detect(.mlx) == .found(version: "mlx-lm", executable: python,
            models: ["org/chat-4bit", "org/chat2"].map { AIModelOption(id: $0, label: $0, efforts: [], defaultEffort: nil) }))
        #expect(detector.environment(for: .mlx, model: "org/chat2")["HF_HUB_OFFLINE"] == "1")
        #expect(detector.environment(for: .codex, model: "m") == [:])
    }

    @Test func MLXがなければ理由を出す() async throws {
        let home = try makeTempDir()
        let detector = AIDetector(locator: ToolLocator(home: home, environment: [:]),
                                  runner: FakeRunner { _ in CommandResult(exitCode: 1) }, home: home)
        guard case .notFound(let reason) = await detector.detect(.mlx) else { Issue.record("検出された"); return }
        #expect(reason.contains("mlx-lm"))
    }

    @Test func ローカルは手元で処理で確認の文に含めない() {
        #expect(PostProcessNotice.message(proofreader: .ollama, structurer: .mlx) == nil)
        #expect(PostProcessNotice.message(proofreader: .codex, structurer: .codex)
                == "Codex(OpenAI)へ、文字起こしの全文とスライドのOCR結果が送信されます。")
        #expect(PostProcessNotice.message(proofreader: .ollama, structurer: .claude)
                == "Claude Code(Anthropic)へ、校正後の全文とスライドの切り替わりの有無が送信されます。")
        #expect(PostProcessNotice.message(proofreader: nil, structurer: .claude)
                == "Claude Code(Anthropic)へ、文字起こしの全文とスライドの切り替わりの有無が送信されます。")
        #expect(PostProcessNotice.message(proofreader: .codex, structurer: .claude)?.split(separator: "\n").count == 2)
    }

    @Test func 思考の出力があっても回答のJSONを読める() throws {
        let think = "<think>{まず考える}</think>\n{\"a\":1}"
        #expect(String(decoding: try AIClient.extractJSON(think), as: UTF8.self) == "{\"a\":1}")
        let ollama = "Thinking...\n{案}\n...done thinking.\n\n回答: {\"a\":2} です"
        #expect(String(decoding: try AIClient.extractJSON(ollama), as: UTF8.self) == "{\"a\":2}")
    }

    @Test func Ollamaのエラーは本文を出す() {
        let result = CommandResult(exitCode: 1, stderr: Data("Error: model 'x' not found".utf8))
        #expect(AIClient.classify(result: result, answer: "")?.message.contains("model 'x' not found") == true)
    }

    @Test func 作り直しの上書きは送信先に関係なく確認する() {
        let overwrite = "完了済みの3件の校正・構成と完成品を上書きします。校正・構成のファイルを手で直した内容は元に戻せません。"
        #expect(PostProcessNotice.message(proofreader: .ollama, structurer: .mlx, overwriteCount: 3) == overwrite)
        #expect(PostProcessNotice.message(proofreader: .ollama, structurer: .mlx, overwriteCount: 0) == nil)
        #expect(PostProcessNotice.message(proofreader: .codex, structurer: .codex, overwriteCount: 3)
                == "Codex(OpenAI)へ、文字起こしの全文とスライドのOCR結果が送信されます。\n" + overwrite)
    }

    @Test func 外部に送るとき例の件数を書く() {
        let examples = "人が直した例3件も送ります。"
        #expect(PostProcessNotice.message(proofreader: .codex, structurer: .claude, exampleCount: 3)
                == "Codex(OpenAI)へ、文字起こしの全文とスライドのOCR結果が送信されます。\n"
                + "Claude Code(Anthropic)へ、校正後の全文とスライドの切り替わりの有無が送信されます。\n" + examples)
        #expect(PostProcessNotice.message(proofreader: .ollama, structurer: .claude, exampleCount: 3)
                == "Claude Code(Anthropic)へ、校正後の全文とスライドの切り替わりの有無が送信されます。\n" + examples)
        #expect(PostProcessNotice.message(proofreader: .codex, structurer: nil, exampleCount: 0)
                == "Codex(OpenAI)へ、文字起こしの全文とスライドのOCR結果が送信されます。")
        #expect(PostProcessNotice.message(proofreader: .ollama, structurer: .mlx, exampleCount: 3) == nil)
    }

    @Test func 人が直した完成品の名前を5件まで書く() {
        let tail = "。直した版は「中間ファイル/人の直し」に写して残します。アプリの外で直した分のうち、学べる直し(句読点・用語・つなぎの言葉・段落)は学習材料に加えます。"
        #expect(PostProcessNotice.message(proofreader: nil, structurer: nil, handEdited: ["A", "B", "C", "D", "E"])
                == "人が直した完成品を上書きします: A、B、C、D、E" + tail)
        #expect(PostProcessNotice.message(proofreader: nil, structurer: nil, handEdited: ["A", "B", "C", "D", "E", "F"])
                == "人が直した完成品を上書きします: A、B、C、D、E(ほか1件)" + tail)
        #expect(PostProcessNotice.message(proofreader: .codex, structurer: nil, overwriteCount: 2,
                                          handEdited: ["A"], exampleCount: 4)
                == "Codex(OpenAI)へ、文字起こしの全文とスライドのOCR結果が送信されます。\n"
                + "人が直した例4件も送ります。\n"
                + "完了済みの2件の校正・構成と完成品を上書きします。校正・構成のファイルを手で直した内容は元に戻せません。\n"
                + "人が直した完成品を上書きします: A" + tail)
    }

    @Test func 手元だけでも人の直しがあれば確認する() {
        #expect(PostProcessNotice.message(proofreader: .ollama, structurer: .mlx, handEdited: ["A"], exampleCount: 3)
                == "人が直した完成品を上書きします: A。直した版は「中間ファイル/人の直し」に写して残します。アプリの外で直した分のうち、学べる直し(句読点・用語・つなぎの言葉・段落)は学習材料に加えます。")
    }
}
