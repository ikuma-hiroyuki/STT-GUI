import Foundation
import Testing
@testable import STTCore

@Suite struct AGYEngineTests {
    /// agy の標準出力・標準エラー・終了コードを決めて、エンジンと記録を返す
    private func engine(stdout: String, stderr: String = "", exitCode: Int32 = 0) throws -> (AGYEngine, FakeRunner) {
        let home = try makeTempDir()
        let agy = try makeExecutable(home, "agy")
        let ffmpeg = try makeExecutable(home, "ffmpeg")
        let runner = FakeRunner { spec in
            if spec.executable.lastPathComponent == "agy" {
                return CommandResult(exitCode: exitCode, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))
            }
            return CommandResult(exitCode: 0)
        }
        let locator = ToolLocator(home: home, overrides: PathOverrides(values: ["agy": agy.path, "ffmpeg": ffmpeg.path]),
                                  environment: [:])
        return (AGYEngine(locator: locator, runner: runner), runner)
    }

    private func transcribe(_ engine: AGYEngine, work: URL? = nil) async throws -> Transcript {
        try await engine.transcribe(audio: URL(fileURLWithPath: "/in/a b.m4a"), model: "default",
                                    workDirectory: try work ?? makeTempDir(), timeout: 900, log: { _ in })
    }

    @Test func 段落ごとに時刻なしの区間にする() async throws {
        let (engine, runner) = try engine(stdout: "前置き\n<transcript>\n一段落目。\n\n二段落目。\n</transcript>\n")
        #expect(engine.id == "agy")
        #expect(engine.models() == ["default"])
        #expect(await engine.status(model: "default") == .ready)
        let work = try makeTempDir()
        let t = try await transcribe(engine, work: work)
        #expect(t == Transcript(text: "一段落目。二段落目。", segments: [Segment(text: "一段落目。"), Segment(text: "二段落目。")]))

        // m4a は読めないので、作業フォルダに mp3 を作ってから渡す
        let convert = runner.calls[0]
        #expect(convert.executable.lastPathComponent == "ffmpeg")
        #expect(convert.arguments.contains("/in/a b.m4a"))
        #expect(convert.arguments.last == work.appendingPathComponent("audio.mp3").path)
        let call = runner.calls[1]
        #expect(call.currentDirectory == work)
        #expect(call.arguments.contains("--sandbox"))
        #expect(call.arguments.contains("--disable-slash-commands"))
        #expect(!call.arguments.contains("--model"))
        #expect(argument(call, after: "-p")?.contains("audio.mp3") == true)
    }

    @Test func タグがなければ失敗にする() async throws {
        let (engine, _) = try engine(stdout: "音声を受け取れません。")
        await #expect(throws: ASRError.self) { try await transcribe(engine) }
    }

    @Test func 聞けないだけなら残りを止めない() async throws {
        let (engine, _) = try engine(stdout: "音声を受け取れません。")
        do {
            _ = try await transcribe(engine)
            Issue.record("失敗しない")
        } catch {
            #expect((error as? HaltingError)?.haltsBatch != true)
        }
    }

    @Test func モデルが形式を読めなければ残りを止める() async throws {
        let (engine, _) = try engine(stdout: """
            音声を受け取れません。
            `binary file type "audio/mpeg" is not supported by the current model` というエラーが返りました。
            """)
        do {
            _ = try await transcribe(engine)
            Issue.record("失敗しない")
        } catch {
            #expect((error as? HaltingError)?.haltsBatch == true)
            #expect(error.localizedDescription.contains("audio/mpeg"))
        }
    }

    @Test func 閉じるタグがなければ途中で切れたとして失敗にする() async throws {
        let (engine, _) = try engine(stdout: "<transcript>途中まで")
        await #expect(throws: ASRError.self) { try await transcribe(engine) }
    }

    @Test func タグの中が空なら結果なし() async throws {
        let (engine, _) = try engine(stdout: "<transcript>\n</transcript>")
        await #expect(throws: ASRError.self) { try await transcribe(engine) }
    }

    @Test func 利用上限なら残りを止める() async throws {
        let (engine, _) = try engine(stdout: "", stderr: "AGY_ERROR: 429 RESOURCE_EXHAUSTED", exitCode: 1)
        do {
            _ = try await transcribe(engine)
            Issue.record("失敗しない")
        } catch let error as AIError {
            #expect(error.haltsBatch)
        }
    }

    @Test func agyがなければ未検出() async throws {
        let home = try makeTempDir()
        let engine = AGYEngine(locator: ToolLocator(home: home, overrides: PathOverrides(values: ["agy": "/none/agy"]),
                                                    environment: [:]), runner: FakeRunner())
        guard case .missing = await engine.status(model: "default") else { Issue.record("未検出でない"); return }
    }
}
