import Foundation
import Testing
@testable import STTCore

private let claudeLine = #"{"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"account":{"email":"x@example.com"},"models":[{"value":"default","resolvedModel":"c-o","displayName":"Default"},{"value":"sonnet","resolvedModel":"claude-sonnet-5-5","displayName":"Sonnet 5.5","supportsEffort":true,"supportedEffortLevels":["low","high"]},{"value":"claude-haiku-4-5-20251001","displayName":"Haiku 4.5"}]}}}"#

private func ok(_ stdout: String) -> CommandResult {
    CommandResult(exitCode: 0, stdout: Data(stdout.utf8))
}

private func detector(_ name: String,
                      _ handler: @escaping @Sendable (CommandSpec) throws -> CommandResult) throws -> (AIDetector, FakeRunner, URL) {
    let home = try makeTempDir()
    let executable = try makeExecutable(home, ".local/bin/\(name)")
    let runner = FakeRunner(handler)
    return (AIDetector(locator: ToolLocator(home: home, environment: [:]), runner: runner, home: home), runner, executable)
}

@Suite struct ModelCatalogTests {
    @Test func Claudeの応答はmodelsだけを読みdefaultを除く() {
        #expect(AIModels.claude(initializeOutput: "noise\n" + claudeLine + "\n") == [
            AIModelOption(id: "sonnet", label: "sonnet(Sonnet 5.5)", efforts: ["low", "high"], defaultEffort: nil),
            AIModelOption(id: "claude-haiku-4-5-20251001", label: "claude-haiku-4-5-20251001(Haiku 4.5)", efforts: [], defaultEffort: nil)])
        #expect(AIModels.claude(initializeOutput: "{}") == [])
    }

    @Test func Codexは表示するモデルだけで設定のモデルを先頭にする() {
        let catalog = Data(#"{"models":[{"slug":"a","visibility":"list","default_reasoning_level":"low","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"}]},{"slug":"h","visibility":"hide"},{"slug":"b","visibility":"list","default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"}]}]}"#.utf8)
        let options = AIModels.codex(catalog: catalog, configTOML: "model = \"b\"\n")
        #expect(options.map(\.id) == ["b", "a"])
        #expect(options[1] == AIModelOption(id: "a", label: "a", efforts: ["low", "high"], defaultEffort: "low"))
        // 最初のセクションより後の指定と、一覧にない指定は無視する
        #expect(AIModels.codex(catalog: catalog, configTOML: "model = \"zzz\"\n[x]\nmodel = \"b\"").map(\.id) == ["a", "b"])
        #expect(AIModels.codex(catalog: nil, configTOML: nil) == [])
    }

    @Test func AGYとOllamaはエフォートなしでdefaultを足さない() {
        #expect(AIModels.agy(modelsOutput: "Fetching available models...\ng-high\tG (High)\n")
                == [AIModelOption(id: "g-high", label: "g-high", efforts: [], defaultEffort: nil)])
        #expect(AIModels.agy(modelsOutput: "") == [])
        #expect(AIModels.ollama(listOutput: "NAME ID\nm:latest abc\n")
                == [AIModelOption(id: "m:latest", label: "m:latest", efforts: [], defaultEffort: nil)])
    }

    @Test func Claudeの検出は隔離の指定と問い合わせを渡す() async throws {
        let (detector, runner, executable) = try detector("claude") { spec in
            spec.arguments == ["--version"] ? ok("2.1.332\n") : ok(claudeLine + "\n")
        }
        let detection = await detector.detect(.claude)
        guard case .found(let version, let found, let models) = detection else { Issue.record("\(detection)"); return }
        #expect(version == "2.1.332")
        #expect(found == executable)
        #expect(models.map(\.id) == ["sonnet", "claude-haiku-4-5-20251001"])
        #expect(AIModels.claudeListArguments == ["-p", "--tools", "", "--setting-sources", "", "--safe-mode",
            "--no-session-persistence", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"])
        #expect(runner.calls[1].arguments == AIModels.claudeListArguments)
        #expect(AIModels.claudeListRequest
                == Data((#"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n").utf8))
        #expect(runner.calls[1].stdin == AIModels.claudeListRequest)
        #expect(runner.calls[1].currentDirectory != nil)
        #expect(runner.calls[1].timeout == 60)
    }

    @Test func Codexの検出はdebugModelsを呼ぶ() async throws {
        let (detector, runner, executable) = try detector("codex") { spec in
            spec.arguments == ["--version"] ? ok("codex-cli 1.0\n")
                : ok(#"{"models":[{"slug":"a","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]}]}"#)
        }
        #expect(await detector.detect(.codex) == .found(version: "codex-cli 1.0", executable: executable,
            models: [AIModelOption(id: "a", label: "a", efforts: ["low"], defaultEffort: nil)]))
        #expect(runner.calls[1].arguments == ["debug", "models"])
        #expect(runner.calls[1].timeout == 60)
    }

    @Test func 一覧が取れなければ理由を返し出力を含めない() async throws {
        for name in ["claude", "codex"] {
            for code in [Int32(0), Int32(1)] {
                let (detector, _, _) = try detector(name) { spec in
                    spec.arguments == ["--version"] ? ok("1.0")
                        : CommandResult(exitCode: code, stdout: Data("x@example.com".utf8), stderr: Data("x@example.com".utf8))
                }
                let detection = await detector.detect(name == "claude" ? .claude : .codex)
                guard case .notFound(let reason) = detection else { Issue.record("\(detection)"); return }
                #expect(reason.hasPrefix("モデル一覧を取得できません"))
                #expect(!reason.contains("example.com"))
            }
        }
    }

    /// エフォートの項目だけ名前が変わると、指定なしで実行できてしまうので、形式の変更とみなす
    @Test func どのモデルもエフォートを返さない一覧は取得の失敗にする() async throws {
        let lists = [
            "claude": #"{"type":"control_response","response":{"response":{"models":[{"value":"sonnet","effortLevels":["low"]}]}}}"#,
            "codex": #"{"models":[{"slug":"a","visibility":"list","reasoning_levels":[{"effort":"low"}]}]}"#]
        for (name, list) in lists {
            let (detector, _, _) = try detector(name) { spec in
                spec.arguments == ["--version"] ? ok("1.0") : ok(list)
            }
            let detection = await detector.detect(name == "claude" ? .claude : .codex)
            guard case .notFound(let reason) = detection else { Issue.record("\(detection)"); return }
            #expect(reason.hasPrefix("モデル一覧を取得できません"))
        }
    }

    @Test func エフォートは対応していれば保ち違えば初期値に戻す() {
        let codex = AIModelOption(id: "a", label: "a", efforts: ["low", "high"], defaultEffort: "low")
        let claude = AIModelOption(id: "s", label: "s", efforts: ["low", "high"], defaultEffort: nil)
        let none = AIModelOption(id: "n", label: "n", efforts: [], defaultEffort: nil)
        #expect(EffortRule.resolve("high", for: codex) == "high")
        #expect(EffortRule.resolve("max", for: codex) == "low")
        #expect(EffortRule.resolve("max", for: claude) == nil)
        #expect(EffortRule.resolve("high", for: none) == nil)
    }

    @Test func 一覧が分からないときは保存したエフォートを変えない() {
        let codex = AIModelOption(id: "a", label: "a", efforts: ["low", "high"], defaultEffort: "low")
        #expect(EffortRule.apply(model: "a", current: "high", options: nil) == "high")
        #expect(EffortRule.apply(model: "x", current: "high", options: [codex]) == "high")
        #expect(EffortRule.apply(model: "a", current: "max", options: [codex]) == "low")
    }

    @Test func 一覧にないモデルと未選択のエフォートは実行できない() {
        let claude = AIModelOption(id: "s", label: "s", efforts: ["low", "high"], defaultEffort: nil)
        let none = AIModelOption(id: "n")
        #expect(EffortRule.blocker(model: "default", effort: nil, options: [claude]) == "モデルを選んでください。")
        #expect(EffortRule.blocker(model: "", effort: nil, options: [claude]) == "モデルを選んでください。")
        #expect(EffortRule.blocker(model: "s", effort: nil, options: [claude]) == "エフォートを選んでください。")
        #expect(EffortRule.blocker(model: "s", effort: "max", options: [claude]) == "エフォートを選んでください。")
        #expect(EffortRule.blocker(model: "s", effort: "low", options: [claude]) == nil)
        #expect(EffortRule.blocker(model: "n", effort: nil, options: [none]) == nil)
    }
}
