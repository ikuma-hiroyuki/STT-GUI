import Foundation
import Testing
@testable import STTCore

private let exe = URL(fileURLWithPath: "/x/cli")
private let work = URL(fileURLWithPath: "/w")

private func invocation(_ provider: AIProvider, _ model: String) -> AIInvocation {
    AIClient.invocation(provider: provider, model: model, executable: exe, prompt: "質問", workDirectory: work)
}

private func result(_ code: Int32, stdout: String = "", stderr: String = "", timedOut: Bool = false) -> CommandResult {
    CommandResult(exitCode: code, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8), timedOut: timedOut)
}

@Suite struct AIClientTests {
    @Test func Codexの引数() {
        let i = invocation(.codex, "gpt-6.1-sol")
        #expect(i.spec.arguments == ["exec", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules",
                                     "-s", "read-only", "-m", "gpt-6.1-sol", "--color", "never", "-o", i.outputFile!.path, "-"])
        #expect(i.spec.stdin == Data("質問".utf8))
        #expect(i.spec.currentDirectory == work)
    }

    @Test func Claudeの引数() {
        let base = ["-p", "--tools", "", "--setting-sources", "", "--safe-mode", "--no-session-persistence", "--output-format", "text"]
        #expect(invocation(.claude, "sonnet").spec.arguments == base + ["--model", "sonnet"])
        #expect(invocation(.claude, "default").spec.arguments == base)
        #expect(invocation(.claude, "default").spec.stdin == Data("質問".utf8))
        #expect(invocation(.claude, "default").outputFile == nil)
    }

    @Test func AGYの引数() {
        let base = ["-p", "質問", "--output-format", "text", "--sandbox", "--disable-slash-commands"]
        #expect(invocation(.agy, "default").spec.arguments == base)
        #expect(invocation(.agy, "g").spec.arguments == base + ["--model", "g"])
    }

    @Test func エフォートはclaudeとcodexにだけ渡す() {
        func arguments(_ provider: AIProvider, _ effort: String?) -> [String] {
            AIClient.invocation(provider: provider, model: "m", executable: exe, prompt: "質問",
                                workDirectory: work, effort: effort).spec.arguments
        }
        let claude = AIClient.invocation(provider: .claude, model: "m", executable: exe, prompt: "質問",
                                         workDirectory: work, effort: "high").spec
        #expect(argument(claude, after: "--effort") == "high")
        let codex = AIClient.invocation(provider: .codex, model: "m", executable: exe, prompt: "質問",
                                        workDirectory: work, effort: "high").spec
        #expect(argument(codex, after: "-c") == "model_reasoning_effort=\"high\"")
        #expect(codex.arguments.last == "-")
        for provider in [AIProvider.claude, .codex] {
            #expect(!arguments(provider, nil).contains("--effort"))
            #expect(!arguments(provider, nil).contains("-c"))
        }
        // 出力先のパスは呼び出しごとに変わらないので、そのまま比べられる
        for provider in [AIProvider.agy, .ollama, .mlx] {
            #expect(arguments(provider, "high") == arguments(provider, nil))
        }
    }

    @Test func クライアントは選んだエフォートで呼ぶ() async throws {
        let runner = FakeRunner { _ in result(0, stdout: "答") }
        let client = AIClient(provider: .claude, model: "sonnet", executable: exe, runner: runner, effort: "low")
        #expect(client.effort == "low")
        _ = try await client.ask("q")
        #expect(argument(runner.calls[0], after: "--effort") == "low")
    }

    @Test func 成功時の認証期限の警告はエラーにしない() {
        let warning = "Warning: this sign-in ends between 2026-12-02 and 2026-12-05 (in 2 days at the earliest). Run claude auth login before then, or use claude setup-token for unattended jobs."
        #expect(AIClient.classify(result: result(0, stderr: warning), answer: "ok") == nil)
    }

    @Test func 利用上限を分類し解除までの時間を伝える() {
        let stderr = "error: Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 101h18m40s.\nAGY_ERROR: {\"status\":\"RESOURCE_EXHAUSTED\",\"error_code\":429}"
        let failure = AIClient.classify(result: result(3, stderr: stderr), answer: "")
        guard case .quota = failure else { Issue.record("quota ではない: \(String(describing: failure))"); return }
        #expect(failure?.message.contains("101h18m40s") == true)
    }

    @Test func 使えないモデルは本文を出す() {
        let stderr = "hook: SessionStart\nERROR: {\"type\":\"error\",\"status\":400,\"error\":{\"message\":\"The 'gpt-6.2-sol' model is not supported when using Codex with a ChatGPT account.\"}}"
        let failure = AIClient.classify(result: result(1, stderr: stderr), answer: "")
        guard case .other = failure else { Issue.record("other ではない: \(String(describing: failure))"); return }
        #expect(failure?.message.contains("is not supported") == true)
    }

    @Test func 認証エラーを分類する() {
        let failure = AIClient.classify(result: result(1, stdout: "Not logged in. Run claude auth login"), answer: "Not logged in. Run claude auth login")
        guard case .auth = failure else { Issue.record("auth ではない: \(String(describing: failure))"); return }
    }

    @Test func 送った文章の語では分類しない() {
        let stderr = "user\n429件の認証 login quota auth の話\nERROR: model is not supported"
        guard case .other = AIClient.classify(result: result(1, stderr: stderr), answer: "") else {
            Issue.record("本文の語で分類した")
            return
        }
    }

    @Test func 回答が空なら失敗し時間切れは区別する() {
        #expect(AIClient.classify(result: result(0), answer: "  \n") != nil)
        #expect(AIClient.classify(result: result(143, timedOut: true), answer: "") == .timeout)
    }

    @Test func 前後の文章があってもJSONを取り出す() throws {
        #expect(String(decoding: try AIClient.extractJSON("はい\n```json\n{\"a\":1}\n```"), as: UTF8.self) == "{\"a\":1}")
        #expect(throws: (any Error).self) { try AIClient.extractJSON("JSONはありません") }
    }

    @Test func Codexは出力ファイルから回答を読み空の作業フォルダは消す() async throws {
        let runner = FakeRunner { spec in
            try Data("回答".utf8).write(to: URL(fileURLWithPath: argument(spec, after: "-o")!))
            return result(0, stdout: "途中経過")
        }
        let client = AIClient(provider: .codex, model: "m", executable: exe, runner: runner)
        #expect(try await client.ask("q") == "回答")
        #expect(client.ref == ModelRef(engine: "codex", model: "m"))
        #expect(runner.calls[0].timeout == 600)
        #expect(FileManager.default.fileExists(atPath: runner.calls[0].currentDirectory!.path) == false)
    }

    @Test func 時間切れは1回だけ再試行() async {
        let runner = FakeRunner { _ in result(143, timedOut: true) }
        let client = AIClient(provider: .claude, model: "default", executable: exe, runner: runner)
        await #expect(throws: AIError.self) { try await client.ask("q") }
        #expect(runner.calls.count == 2)
    }

    @Test func 上限と認証は一括実行を止めるエラーになる() async {
        for (stderr, halts) in [("error: quota reached", true), ("error: not logged in", true), ("error: boom", false)] {
            let client = AIClient(provider: .claude, model: "default", executable: exe,
                                  runner: FakeRunner { _ in result(1, stderr: stderr) })
            await #expect { try await client.ask("q") } throws: { ($0 as? AIError)?.haltsBatch == halts }
        }
    }

    @Test func 実行ファイルがなければ未検出() async throws {
        let home = try makeTempDir()
        let locator = ToolLocator(home: home, overrides: PathOverrides(values: ["agy": "/nonexistent"]), environment: [:])
        let detection = await AIDetector(locator: locator, runner: FakeRunner(), home: home).detect(.agy)
        guard case .notFound = detection else { Issue.record("\(detection)"); return }
    }
}
