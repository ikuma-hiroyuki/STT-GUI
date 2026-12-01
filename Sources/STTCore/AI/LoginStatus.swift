import Foundation

/// CLI のログイン状態。出力にはアカウントの情報が含まれるので、状態だけを外に出す
public enum LoginState: Equatable, Sendable {
    case loggedIn, loggedOut, unknown, notRequired

    /// AGY には状態を調べるコマンドがないので、一覧の取得が認証の理由で失敗したかを見る
    public static func agy(modelsResult result: CommandResult) -> LoginState {
        guard result.exitCode != 0, !result.timedOut else { return .unknown }
        // プロキシの認証の失敗は、AGY のログインとは別なので除く
        let text = String(decoding: result.stderr + Data("\n".utf8) + result.stdout, as: UTF8.self).lowercased()
            .split(separator: "\n").filter { !$0.contains("proxy") }.joined(separator: "\n")
        // "please sign in" は未ログインの一覧の取得で実際に出る言葉。ほかは CLI の本体にある言葉
        let signs = ["please sign in", "authentication required", "not logged in", "not signed in"]
        return signs.contains { text.contains($0) } ? .loggedOut : .unknown
    }

    /// 未ログインのときだけ、後処理を押せない理由
    public func blocker(for provider: AIProvider) -> String? {
        guard self == .loggedOut else { return nil }
        let action: String
        switch provider {
        case .claude: action = "ターミナルで claude auth login を実行してから"
        case .codex: action = "ターミナルで codex login を実行してから"
        case .agy: action = "ターミナルで agy を起動してログインしてから"
        case .ollama, .mlx: return nil
        }
        return "\(provider.displayName)にログインしていません。\(action)、「再確認」を押してください。"
    }
}

/// 検出の結果と、調べられた場合のログイン状態
public struct AIReport: Equatable, Sendable {
    public var detection: AIDetection
    /// CLI が見つからなければ nil
    public var login: LoginState?
}

extension AIDetector {
    /// claude と codex の状態を調べる。調べられなければ unknown
    public func loginState(_ provider: AIProvider, executable: URL) async -> LoginState {
        switch provider {
        case .claude:
            guard let result = await runIsolated(executable, ["auth", "status"]), !result.timedOut else { return .unknown }
            struct Status: Decodable { var loggedIn: Bool }
            guard let status = try? JSONDecoder().decode(Status.self, from: result.stdout) else { return .unknown }
            return status.loggedIn ? .loggedIn : .loggedOut
        case .codex:
            guard let result = await runIsolated(executable, ["login", "status"]), !result.timedOut else { return .unknown }
            let text = String(decoding: result.stderr + result.stdout, as: UTF8.self)
            if result.exitCode == 0 { return text.contains("Logged in") ? .loggedIn : .unknown }
            return text.contains("Not logged in") ? .loggedOut : .unknown
        case .agy:
            return await run(executable, ["models"]).map { LoginState.agy(modelsResult: $0) } ?? .unknown
        case .ollama, .mlx:
            return .notRequired
        }
    }
}
