import Foundation
import Testing
@testable import STTCore

private let exe = URL(fileURLWithPath: "/x/cli")

private func result(_ code: Int32, stdout: String = "", stderr: String = "", timedOut: Bool = false) -> CommandResult {
    CommandResult(exitCode: code, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8), timedOut: timedOut)
}

private func state(_ provider: AIProvider, _ answer: CommandResult) async -> (LoginState, [CommandSpec]) {
    let runner = FakeRunner { _ in answer }
    let detector = AIDetector(locator: ToolLocator(environment: [:]), runner: runner)
    return (await detector.loginState(provider, executable: exe), runner.calls)
}

@Suite struct LoginStatusTests {
    @Test func Claudeはauth_statusのloggedInだけを見る() async {
        let (value, calls) = await state(.claude, result(0, stdout: #"{"loggedIn":true,"email":"x@example.com"}"#))
        #expect(value == .loggedIn)
        #expect(calls.map(\.arguments) == [["auth", "status"]])
        #expect(calls[0].stdin == Data())
        #expect(calls[0].timeout == 60)
        #expect(await state(.claude, result(1, stdout: #"{"loggedIn":false}"#)).0 == .loggedOut)
        for answer in [result(0, stdout: "x@example.com"), result(1, stdout: "{}"),
                       result(143, stdout: #"{"loggedIn":false}"#, timedOut: true)] {
            #expect(await state(.claude, answer).0 == .unknown)
        }
        let failing = AIDetector(locator: ToolLocator(environment: [:]),
                                 runner: FakeRunner { _ in throw ASRError.failed("起動できない") })
        #expect(await failing.loginState(.claude, executable: exe) == .unknown)
    }

    @Test func Codexは終了コードと出力で判定する() async {
        let (value, calls) = await state(.codex, result(0, stderr: "Logged in using ChatGPT\n"))
        #expect(value == .loggedIn)
        #expect(calls.map(\.arguments) == [["login", "status"]])
        #expect(await state(.codex, result(1, stderr: "Not logged in\n")).0 == .loggedOut)
        #expect(await state(.codex, result(0, stdout: "Logged in using ChatGPT\n")).0 == .loggedIn)
        #expect(await state(.codex, result(1, stdout: "Not logged in\n")).0 == .loggedOut)
        for answer in [result(0, stderr: "Not logged in"), result(1, stderr: "Logged in using ChatGPT"),
                       result(1, stderr: "error: unknown subcommand"), result(0),
                       result(143, stderr: "Not logged in", timedOut: true)] {
            #expect(await state(.codex, answer).0 == .unknown)
        }
    }

    @Test func AGYは一覧の取得の失敗から判定する() {
        let notLoggedIn = [result(1, stderr: "Error: authentication required. Run 'agy' to log in, then retry."),
                           result(1, stderr: "not logged in"), result(1, stdout: "Not Signed In")]
        for answer in notLoggedIn { #expect(LoginState.agy(modelsResult: answer) == .loggedOut) }
        let unknown = [result(0, stdout: "g\tG\n"), result(1, stderr: "network error"),
                       result(143, stderr: "authentication required", timedOut: true),
                       result(0, stderr: "authentication required")]
        for answer in unknown { #expect(LoginState.agy(modelsResult: answer) == .unknown) }
    }

    @Test func ローカルは調べない() async {
        for provider in [AIProvider.ollama, .mlx] {
            let (value, calls) = await state(provider, result(0))
            #expect(value == .notRequired)
            #expect(calls.isEmpty)
        }
    }

    @Test func 未ログインのときだけ押せない理由を出す() {
        #expect(LoginState.loggedOut.blocker(for: .claude)
                == "Claude Codeにログインしていません。ターミナルで claude auth login を実行してから、「再確認」を押してください。")
        #expect(LoginState.loggedOut.blocker(for: .codex)
                == "Codexにログインしていません。ターミナルで codex login を実行してから、「再確認」を押してください。")
        #expect(LoginState.loggedOut.blocker(for: .agy)
                == "AGYにログインしていません。ターミナルで agy を起動してログインしてから、「再確認」を押してください。")
        for state in [LoginState.loggedIn, .unknown, .notRequired] {
            #expect(state.blocker(for: .claude) == nil)
        }
    }

    @Test func AGYの検出は一覧の取得を1回だけ行いログイン状態も返す() async throws {
        let home = try makeTempDir()
        let executable = try makeExecutable(home, ".local/bin/agy")
        let runner = FakeRunner { spec in
            spec.arguments == ["--version"] ? result(0, stdout: "1.5.20")
                : result(1, stderr: "Error: authentication required. Run 'agy' to log in, then retry.")
        }
        let detector = AIDetector(locator: ToolLocator(home: home, environment: [:]), runner: runner, home: home)
        let report = await detector.report(.agy)
        guard case .notFound = report.detection else { Issue.record("\(report.detection)"); return }
        #expect(report.login == .loggedOut)
        #expect(runner.calls.map(\.arguments) == [["--version"], ["models"]])
        _ = executable
    }

    @Test func 検出の結果にログイン状態を添える() async throws {
        let home = try makeTempDir()
        _ = try makeExecutable(home, ".local/bin/codex")
        let runner = FakeRunner { spec in
            switch spec.arguments {
            case ["--version"]: return result(0, stdout: "codex-cli 1.0")
            case ["login", "status"]: return result(1, stderr: "Not logged in")
            default: return result(0, stdout: #"{"models":[{"slug":"a","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]}]}"#)
            }
        }
        let detector = AIDetector(locator: ToolLocator(home: home, environment: [:]), runner: runner, home: home)
        let report = await detector.report(.codex)
        guard case .found = report.detection else { Issue.record("\(report.detection)"); return }
        #expect(report.login == .loggedOut)
        // CLI がなければ状態は分からない
        #expect(await detector.report(.claude).login == nil)
    }

    @Test func 一覧が取れなかったCLIはログインを調べない() async throws {
        for name in ["claude", "codex"] {
            let home = try makeTempDir()
            _ = try makeExecutable(home, ".local/bin/\(name)")
            let runner = FakeRunner { spec in
                spec.arguments == ["--version"] ? result(0, stdout: "1.0") : result(1)
            }
            let detector = AIDetector(locator: ToolLocator(home: home, environment: [:]), runner: runner, home: home)
            #expect(await detector.report(name == "claude" ? .claude : .codex).login == nil)
            #expect(runner.calls.count == 2)
        }
    }

    @Test func ログインの確認は空の作業フォルダで行い後で消す() async throws {
        final class Seen: @unchecked Sendable { var contents: [String]? }
        let seen = Seen()
        let runner = FakeRunner { spec in
            seen.contents = spec.currentDirectory.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }
            return result(0, stdout: #"{"loggedIn":true}"#)
        }
        let detector = AIDetector(locator: ToolLocator(environment: [:]), runner: runner)
        for provider in [AIProvider.claude, .codex] {
            seen.contents = nil
            _ = await detector.loginState(provider, executable: exe)
            #expect(seen.contents == [])
            let directory = try #require(runner.calls.last?.currentDirectory)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
        }
    }

    @Test func 検出の結果はログインの確認を待たずに渡す() async throws {
        let home = try makeTempDir()
        _ = try makeExecutable(home, ".local/bin/codex")
        let runner = FakeRunner { spec in
            switch spec.arguments {
            case ["--version"]: return result(0, stdout: "codex-cli 1.0")
            case ["login", "status"]: return result(0, stderr: "Logged in using ChatGPT")
            default: return result(0, stdout: #"{"models":[{"slug":"a","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]}]}"#)
            }
        }
        let detector = AIDetector(locator: ToolLocator(home: home, environment: [:]), runner: runner, home: home)
        final class Early: @unchecked Sendable { var reports: [(AIReport, Int)] = [] }
        let early = Early()
        let report = await detector.report(.codex) { early.reports.append(($0, runner.calls.count)) }
        #expect(early.reports.count == 1)
        #expect(early.reports.first?.1 == 2)
        #expect(early.reports.first?.0.login == nil)
        #expect(early.reports.first?.0.detection == report.detection)
        #expect(report.login == .loggedIn)
    }

    /// agy 1.5.20 を空の HOME で実行したときの実際の出力(2026-12-01)
    @Test func AGYの未ログインの実際の出力を未ログインと判定する() {
        let stderr = "Fetching available models...\nError: Please sign in to view available models. Launch the CLI without arguments to sign in.\n"
        #expect(LoginState.agy(modelsResult: result(1, stderr: stderr)) == .loggedOut)
    }

    @Test func プロキシの認証エラーは未ログインにしない() {
        #expect(LoginState.agy(modelsResult: result(1, stderr: "Error: Proxy Authentication Required (407)")) == .unknown)
        #expect(LoginState.agy(modelsResult: result(1, stderr: "proxy: authentication required\nError: authentication required. Run 'agy' to log in, then retry.")) == .loggedOut)
    }
}
