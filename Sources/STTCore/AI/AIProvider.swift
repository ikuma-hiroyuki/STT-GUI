import Foundation

/// 校正と文章構成に使うCLI。画面の並びは宣言の順
public enum AIProvider: String, CaseIterable, Codable, Sendable {
    case codex, claude, agy, ollama, mlx

    /// 手元のMacで動くもの。文章は外部に送られない
    public var isLocal: Bool { self == .ollama || self == .mlx }

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .agy: return "AGY"
        case .ollama: return "Ollama(ローカル)"
        case .mlx: return "MLX-LM(ローカル)"
        }
    }

    /// 文章の送信先
    public var destination: String {
        switch self {
        case .codex: return "OpenAI"
        case .claude: return "Anthropic"
        case .agy: return "Google"
        case .ollama, .mlx: return "手元のMac"
        }
    }
}

extension AIModels {
    /// Hugging Face のキャッシュにある、会話に使える文章生成モデル
    static func mlx(locator: ToolLocator) -> [MLXModel] {
        let excluded = ["asr", "whisper", "tts", "embed", "rerank"]
        return locator.mlxModels(engine: "mlx", containing: "--").filter { model in
            let name = model.id.lowercased()
            if let hub = model.hubCache {
                return !excluded.contains { name.contains($0) } && hasChatTemplate(hub: hub, id: model.id)
            }
            return true // 画面で指定したモデル本体のフォルダ
        }
    }

    private static func hasChatTemplate(hub: URL, id: String) -> Bool {
        let snapshots = hub.appendingPathComponent("models--" + id.replacingOccurrences(of: "/", with: "--"))
            .appendingPathComponent("snapshots")
        let revisions = (try? FileManager.default.contentsOfDirectory(atPath: snapshots.path)) ?? []
        return revisions.contains { revision in
            let directory = snapshots.appendingPathComponent(revision)
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("chat_template.jinja").path) {
                return true
            }
            let config = try? String(contentsOf: directory.appendingPathComponent("tokenizer_config.json"), encoding: .utf8)
            return config?.contains("chat_template") == true
        }
    }
}

public enum AIDetection: Equatable, Sendable {
    case found(version: String, executable: URL, models: [AIModelOption])
    case notFound(String)
}

public struct AIDetector: Sendable {
    private let locator: ToolLocator
    private let runner: CommandRunning
    private let home: URL

    public init(locator: ToolLocator, runner: CommandRunning,
                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.locator = locator
        self.runner = runner
        self.home = home
    }

    /// モデルを読むために子プロセスへ渡す環境
    public func environment(for provider: AIProvider, model: String) -> [String: String] {
        guard provider == .mlx else { return [:] }
        return AIModels.mlx(locator: locator).first { $0.id == model }?.environment ?? ["HF_HUB_OFFLINE": "1"]
    }

    /// onDetected には、ログインの確認が続く場合に、検出の結果を先に渡す。確認が長引いても検出は反映できる
    public func report(_ provider: AIProvider,
                       onDetected: (@Sendable (AIReport) async -> Void)? = nil) async -> AIReport {
        var agyModels: CommandResult?
        let detection = await detect(provider, agyModels: &agyModels)
        if provider.isLocal { return AIReport(detection: detection, login: .notRequired) }
        // AGY は一覧の取得の結果を使い、コマンドを重ねない
        if provider == .agy {
            let installed = locator.executable(provider.rawValue) != nil
            let login = agyModels.map { LoginState.agy(modelsResult: $0) } ?? .unknown
            return AIReport(detection: detection, login: installed ? login : nil)
        }
        // 一覧が取れない CLI は後処理を実行できないので、ログインは調べない。知らない引数を渡すのも避ける
        guard case .found(_, let executable, _) = detection else { return AIReport(detection: detection, login: nil) }
        await onDetected?(AIReport(detection: detection, login: nil))
        return AIReport(detection: detection, login: await loginState(provider, executable: executable))
    }

    public func detect(_ provider: AIProvider) async -> AIDetection {
        var unused: CommandResult?
        return await detect(provider, agyModels: &unused)
    }

    /// agyModels には、AGY の一覧の取得の結果を返す
    private func detect(_ provider: AIProvider, agyModels: inout CommandResult?) async -> AIDetection {
        if provider == .mlx {
            let runtime = PythonRuntime(locator: locator, runner: runner, package: "mlx_lm")
            guard let python = await runtime.python() else { return .notFound("mlx-lm の入ったPythonが見つかりません") }
            let models = AIModels.mlx(locator: locator).map { AIModelOption(id: $0.id) }
            guard !models.isEmpty else { return .notFound("文章生成のモデルがキャッシュにありません") }
            return .found(version: "mlx-lm", executable: python, models: models)
        }
        guard let executable = locator.executable(provider.rawValue) else {
            return .notFound("実行ファイルが見つかりません")
        }
        guard let result = succeeded(await run(executable, ["--version"])) else {
            return .notFound("--version が失敗しました: \(executable.path)")
        }
        let version = text(result)
        let models: [AIModelOption]
        switch provider {
        case .codex:
            let result = await run(executable, ["debug", "models"])
            let config = home.appendingPathComponent(".codex/config.toml")
            models = AIModels.codex(catalog: succeeded(result)?.stdout,
                                    configTOML: try? String(contentsOf: config, encoding: .utf8))
            if !hasEfforts(models) { return listFailure(result) }
        case .claude:
            let result = await claudeList(executable)
            models = AIModels.claude(initializeOutput: text(succeeded(result)))
            if !hasEfforts(models) { return listFailure(result) }
        case .agy:
            let result = await run(executable, ["models"])
            agyModels = result
            models = AIModels.agy(modelsOutput: text(succeeded(result)))
            if models.isEmpty { return listFailure(result) }
        case .ollama:
            let result = await run(executable, ["list"])
            models = AIModels.ollama(listOutput: text(succeeded(result)))
            if models.isEmpty { return listFailure(result) }
        case .mlx:
            return .notFound("モデル一覧を取得できません")
        }
        return .found(version: version, executable: executable, models: models)
    }

    /// claude と codex は、一部を除くモデルがエフォートを返す。1つもなければ形式が変わっている。
    /// そのまま使うと、保存したエフォートが消えて指定なしで実行される
    private func hasEfforts(_ models: [AIModelOption]) -> Bool {
        models.contains { !$0.efforts.isEmpty }
    }

    /// CLI がプロジェクトの設定を読まないよう、空のフォルダで実行する
    private func claudeList(_ executable: URL) async -> CommandResult? {
        await runIsolated(executable, AIModels.claudeListArguments, stdin: AIModels.claudeListRequest)
    }

    func runIsolated(_ executable: URL, _ arguments: [String], stdin: Data = Data()) async -> CommandResult? {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("stt-gui-cli-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: work) }
        return await run(executable, arguments, stdin: stdin, directory: work)
    }

    /// 出力にはアカウントの情報が含まれることがあるので、理由に入れない
    private func listFailure(_ result: CommandResult?) -> AIDetection {
        let detail: String
        if let result {
            if result.timedOut {
                detail = "時間内に応答がありません"
            } else if result.exitCode != 0 {
                detail = "終了コード \(result.exitCode)"
            } else {
                detail = "使えるモデルがありません。CLIの更新で形式が変わった可能性があります"
            }
        } else {
            detail = "実行できません"
        }
        return .notFound("モデル一覧を取得できません(\(detail))")
    }

    func run(_ executable: URL, _ arguments: [String], stdin: Data = Data(),
                     directory: URL? = nil) async -> CommandResult? {
        let spec = CommandSpec(executable: executable, arguments: arguments, currentDirectory: directory,
                               stdin: stdin, timeout: 60)
        return try? await runner.run(spec, onOutput: nil)
    }

    private func succeeded(_ result: CommandResult?) -> CommandResult? {
        result.flatMap { $0.exitCode == 0 && !$0.timedOut ? $0 : nil }
    }

    private func text(_ result: CommandResult?) -> String {
        String(decoding: result?.stdout ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
