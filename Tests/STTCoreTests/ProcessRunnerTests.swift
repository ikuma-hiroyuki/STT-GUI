import Foundation
import Testing
@testable import STTCore

private func sh(_ script: String, stdin: Data? = nil, timeout: TimeInterval? = nil) -> CommandSpec {
    var spec = CommandSpec(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script])
    spec.stdin = stdin
    spec.timeout = timeout
    return spec
}

private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

@Suite struct ProcessRunnerTests {
    let runner = ProcessRunner(killGrace: 0.5)

    @Test func 標準入力を渡して出力を受け取る() async throws {
        var spec = CommandSpec(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [])
        spec.stdin = Data("あ".utf8)
        let r = try await runner.run(spec, onOutput: nil)
        #expect(r.exitCode == 0)
        #expect(text(r.stdout) == "あ")
        #expect(r.timedOut == false)
    }

    @Test func 終了コードと作業フォルダと環境を渡す() async throws {
        let dir = try makeTempDir()
        var spec = sh("pwd -P; echo $STT_X; exit 3")
        spec.currentDirectory = dir
        spec.environment = ["STT_X": "y"]
        let r = try await runner.run(spec, onOutput: nil)
        #expect(r.exitCode == 3)
        #expect(text(r.stdout).hasSuffix("\(dir.lastPathComponent)\ny\n"))
    }

    @Test func PATHにhomebrewとlocalbinが入る() async throws {
        let path = text(try await runner.run(sh("echo $PATH"), onOutput: nil).stdout)
        #expect(path.contains("/opt/homebrew/bin"))
        #expect(path.contains("/.local/bin"))
        #expect(path.contains("/usr/bin"))
    }

    @Test func 実行できないファイルはエラー() async {
        let spec = CommandSpec(executable: URL(fileURLWithPath: "/nonexistent/x"), arguments: [])
        await #expect(throws: (any Error).self) { try await runner.run(spec, onOutput: nil) }
    }

    @Test func 大きな出力で詰まらない() async throws {
        let r = try await runner.run(sh("head -c 2000000 /dev/zero; head -c 2000000 /dev/zero >&2"), onOutput: nil)
        #expect(r.stdout.count == 2_000_000)
        #expect(r.stderr.count == 2_000_000)
    }

    @Test func 時間切れで止める() async throws {
        let start = Date()
        let r = try await runner.run(sh("sleep 30", timeout: 0.5), onOutput: nil)
        #expect(r.timedOut)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func SIGTERMを無視しても止める() async throws {
        let start = Date()
        let r = try await runner.run(sh("trap '' TERM; sleep 30", timeout: 0.5), onOutput: nil)
        #expect(r.timedOut)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func キャンセルで孫プロセスも止める() async throws {
        let pidFile = try makeTempDir().appendingPathComponent("pid")
        let spec = sh("sleep 30 & echo $! > '\(pidFile.path)'; wait")
        let task = Task { try await runner.run(spec, onOutput: nil) }
        var pid: pid_t = 0
        for _ in 0..<100 where pid == 0 {
            try await Task.sleep(for: .milliseconds(50))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        }
        #expect(pid > 0)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await Task.sleep(for: .milliseconds(500))
        #expect(kill(pid, 0) != 0)
    }

    @Test func 同時に起動してもEOFを待ち続けない() async throws {
        let start = Date()
        let sleeper = Task { try await runner.run(sh("sleep 5"), onOutput: nil) }
        try await withThrowingTaskGroup(of: String.self) { group in
            for i in 0..<10 {
                group.addTask {
                    var spec = CommandSpec(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [])
                    spec.stdin = Data("\(i)".utf8)
                    return text(try await runner.run(spec, onOutput: nil).stdout)
                }
            }
            var seen = Set<String>()
            for try await out in group { seen.insert(out) }
            #expect(seen.count == 10)
        }
        #expect(Date().timeIntervalSince(start) < 3)
        sleeper.cancel()
        _ = try? await sleeper.value
    }

    @Test func 孫がパイプを持ち続けても戻る() async throws {
        let start = Date()
        let r = try await runner.run(sh("sleep 30 & echo ok"), onOutput: nil)
        #expect(text(r.stdout) == "ok\n")
        #expect(r.exitCode == 0)
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func 入力を読まない子でも落ちない() async throws {
        var spec = CommandSpec(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
        spec.stdin = Data(count: 5_000_000)
        #expect(try await runner.run(spec, onOutput: nil).exitCode == 0)
    }
}
