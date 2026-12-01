import Foundation

public enum AIFailure: Equatable, Sendable {
    case auth(String)
    case quota(String)
    case timeout
    case other(String)

    public var message: String {
        switch self {
        case .auth(let detail): return "認証エラー: \(detail)"
        case .quota(let detail): return "利用上限: \(detail)"
        case .timeout: return "時間制限を超えました"
        case .other(let detail): return "その他のエラー: \(detail)"
        }
    }
}

public struct AIError: Error, LocalizedError, HaltingError {
    public let failure: AIFailure
    public var haltsBatch: Bool

    public init(failure: AIFailure) {
        self.failure = failure
        switch failure {
        case .auth, .quota: haltsBatch = true
        case .timeout, .other: haltsBatch = false
        }
    }

    public var errorDescription: String? { failure.message }
}

public struct AIInvocation: Sendable {
    public var spec: CommandSpec
    /// 回答がファイルに書かれる場合の場所。nil なら標準出力
    public var outputFile: URL?
}

public protocol AIAsking: Sendable {
    var ref: ModelRef { get }
    var effort: String? { get }
    func ask(_ prompt: String) async throws -> String
}

extension AIAsking {
    public var effort: String? { nil }
}

/// CLIを非対話で1回呼ぶ
public struct AIClient: AIAsking {
    private let provider: AIProvider
    private let model: String
    private let executable: URL
    private let runner: CommandRunning
    private let timeout: TimeInterval
    private let environment: [String: String]
    public let effort: String?

    /// timeout を省くと、外部のCLIは10分、手元のモデルは30分
    public init(provider: AIProvider, model: String, executable: URL, runner: CommandRunning,
                timeout: TimeInterval? = nil, environment: [String: String] = [:], effort: String? = nil) {
        self.environment = environment
        self.effort = effort
        self.provider = provider
        self.model = model
        self.executable = executable
        self.runner = runner
        self.timeout = timeout ?? (provider.isLocal ? 1800 : 600)
    }

    public var ref: ModelRef { ModelRef(engine: provider.rawValue, model: model) }

    /// 普段の設定(指示ファイル、フック、MCP)を読み込まない指定を付ける
    public static func invocation(provider: AIProvider, model: String, executable: URL, prompt: String,
                                  workDirectory: URL, effort: String? = nil) -> AIInvocation {
        var spec = CommandSpec(executable: executable, arguments: [], currentDirectory: workDirectory)
        var outputFile: URL?
        let modelOption = model == "default" ? [] : ["--model", model]
        switch provider {
        case .codex:
            let output = workDirectory.appendingPathComponent("answer.txt")
            spec.arguments = ["exec", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules",
                              "-s", "read-only", "-m", model, "--color", "never", "-o", output.path]
                + (effort.map { ["-c", "model_reasoning_effort=\"\($0)\""] } ?? []) + ["-"]
            spec.stdin = Data(prompt.utf8)
            outputFile = output
        case .claude:
            spec.arguments = ["-p"] + AIModels.claudeIsolationArguments + ["--output-format", "text"] + modelOption
                + (effort.map { ["--effort", $0] } ?? [])
            spec.stdin = Data(prompt.utf8)
        case .agy:
            spec.arguments = ["-p", prompt, "--output-format", "text", "--sandbox", "--disable-slash-commands"] + modelOption
            spec.stdin = Data()
        case .ollama:
            spec.arguments = ["run", model, "--nowordwrap"]
            spec.stdin = Data(prompt.utf8)
        case .mlx:
            spec.arguments = ["-m", "mlx_lm", "generate", "--model", model, "--prompt", "-",
                              "--max-tokens", "4096", "--verbose", "False"]
            spec.stdin = Data(prompt.utf8)
        }
        return AIInvocation(spec: spec, outputFile: outputFile)
    }

    /// 成功なら nil。終了コードが0で回答があれば、警告が出ていても成功とする
    public static func classify(result: CommandResult, answer: String) -> AIFailure? {
        if result.timedOut { return .timeout }
        let empty = answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if result.exitCode == 0 && !empty { return nil }

        // Codexは送った本文も出力するため、CLIのエラー行だけを調べる
        let lines = [result.stderr, result.stdout]
            .flatMap { String(decoding: $0, as: UTF8.self).split(separator: "\n").map(String.init) }
        var errors = lines.filter {
            $0.hasPrefix("ERROR") || $0.hasPrefix("error:") || $0.hasPrefix("Error:") || $0.hasPrefix("AGY_ERROR:")
        }
        if errors.isEmpty { errors = Array(lines.suffix(5)) }
        let text = errors.joined(separator: "\n")
        let detail = String((errors.last ?? "回答が空です(終了コード \(result.exitCode))").prefix(400))

        func matches(_ pattern: String) -> Bool {
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if matches(#"\b429\b|quota|RESOURCE_EXHAUSTED|rate limit|usage limit"#) {
            let reset = text.range(of: #"Resets in [0-9hms]+"#, options: .regularExpression).map { String(text[$0]) }
            return .quota(reset ?? detail)
        }
        if matches(#"\b40[13]\b|unauthorized|not logged in|\blogin\b|authentication|\bauth\b"#) {
            return .auth(detail)
        }
        return .other(detail)
    }

    /// 最初の { から最後の } まで。ローカルモデルの思考の出力は除く
    public static func extractJSON(_ answer: String) throws -> Data {
        var text = Substring(answer)
        for marker in ["</think>", "...done thinking."] {
            if let range = text.range(of: marker, options: .backwards) { text = text[range.upperBound...] }
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            throw AIError(failure: .other("回答にJSONがありません: \(text.prefix(200))"))
        }
        return Data(text[start...end].utf8)
    }

    /// 時間切れのときだけ1回再試行する
    public func ask(_ prompt: String) async throws -> String {
        do {
            return try await attempt(prompt)
        } catch let error as AIError where error.failure == .timeout {
            return try await attempt(prompt)
        }
    }

    private func attempt(_ prompt: String) async throws -> String {
        // CLIがプロジェクトのファイルを読み書きしないよう、毎回空のフォルダで実行する
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("stt-gui-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var invocation = Self.invocation(provider: provider, model: model, executable: executable,
                                         prompt: prompt, workDirectory: work, effort: effort)
        invocation.spec.timeout = timeout
        invocation.spec.environment = environment
        let result = try await runner.run(invocation.spec, onOutput: nil)
        let answer = invocation.outputFile.map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
            ?? String(decoding: result.stdout, as: UTF8.self)
        if let failure = Self.classify(result: result, answer: answer) { throw AIError(failure: failure) }
        return answer
    }
}
