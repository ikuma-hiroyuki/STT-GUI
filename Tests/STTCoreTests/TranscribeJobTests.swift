import Foundation
import Testing
@testable import STTCore

private final class FakeEngine: ASREngine, @unchecked Sendable {
    let id = "qwen"
    let displayName = "偽"
    private let lock = NSLock()
    private var received: [(URL, TimeInterval)] = []
    var failingNames: Set<String> = []
    var cancel = false
    var text: String?
    var calls: [(URL, TimeInterval)] { lock.withLock { received } }

    func models() -> [String] { ["m1", "m2"] }
    func status(model: String) async -> EngineStatus { .ready }
    func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                    log: @escaping @Sendable (String) -> Void) async throws -> Transcript {
        lock.withLock { received.append((audio, timeout)) }
        if cancel { throw CancellationError() }
        if failingNames.contains(audio.deletingPathExtension().lastPathComponent) { throw ASRError.failed("壊れている") }
        let result = text ?? "本文\(model)"
        return Transcript(text: result, segments: [Segment(text: result, start: 0, end: 1)])
    }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [JobEvent] = []
    func add(_ e: JobEvent) { lock.withLock { all.append(e) } }
    var logs: [String] {
        lock.withLock { all.compactMap { if case .log(let text) = $0 { return text } else { return nil } } }
    }
    var progress: JobProgress? {
        lock.withLock { all.compactMap { if case .progress(let p) = $0 { return p } else { return nil } }.last }
    }
    func phases(_ title: String) -> [ItemPhase] {
        lock.withLock { all.compactMap { if case .item(let t, _, let p) = $0, t == title { return p } else { return nil } } }
    }
}

private struct Halt: HaltingError { var haltsBatch = true }

private struct Setup {
    let input: URL
    let store: OutputStore
    let engine = FakeEngine()
    let runner: FakeRunner

    init(duration: String = "60") throws {
        input = try makeTempDir()
        store = try OutputStore(root: try makeTempDir())
        runner = FakeRunner { spec in
            if spec.executable.lastPathComponent == "ffprobe" {
                return CommandResult(exitCode: 0, stdout: Data("\(duration)\n".utf8))
            }
            try Data("audio".utf8).write(to: URL(fileURLWithPath: spec.arguments.last!))
            return CommandResult(exitCode: 0)
        }
    }

    func job(_ model: String = "m1") -> TranscribeJob {
        TranscribeJob(engine: engine, model: model, store: store,
                      audio: AudioTools(ffmpeg: URL(fileURLWithPath: "/f/ffmpeg"), runner: runner))
    }

    func items(_ names: [String]) throws -> [MediaItem] {
        try names.map { MediaItem(title: $0, audio: try touch(input, "\($0).m4a"), video: nil) }
    }

    func run(_ items: [MediaItem], model: String = "m1") async -> Events {
        let events = Events()
        let job = job(model)
        await JobRunner().run(items: items, stage: .transcribe, emit: { events.add($0) }) { item in
            try await job.process(item, log: { _ in }) ? .done : .skipped
        }
        return events
    }
}

@Suite struct TranscribeJobTests {
    @Test func 保存して2回目は飛ばす() async throws {
        let s = try Setup()
        let items = try s.items(["a"])
        _ = await s.run(items)
        let ref = ModelRef(engine: "qwen", model: "m1")
        #expect(try String(contentsOf: s.store.paths.transcript(ref, "a"), encoding: .utf8) == "本文m1\n")
        let saved = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: s.store.paths.segments(ref, "a")))
        #expect(saved.segments.count == 1)
        let second = await s.run(items)
        #expect(s.engine.calls.count == 1)
        #expect(second.progress?.done == 1)
        #expect(await s.job().isComplete(items[0]))
    }

    @Test func 保存済みの文字起こしの繰り返しを知らせ本文は書き換えない() async throws {
        let s = try Setup()
        let items = try s.items(["a"])
        _ = await s.run(items)
        #expect(await s.job().repetition(for: items[0]) == nil)
        // 以前に作った出力にも効くよう、保存済みのファイルから判定する
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "a")
        let text = String(repeating: "ねえ、", count: 200) + "\n"
        try Data(text.utf8).write(to: output)
        #expect(await s.job().repetition(for: items[0]) == Repetition(phrase: "ねえ", count: 200))
        #expect(try String(contentsOf: output, encoding: .utf8) == text)
    }

    @Test func 繰り返しがあればログで知らせ本文はそのまま保存する() async throws {
        let s = try Setup()
        let text = String(repeating: "ねえ、", count: 200)
        s.engine.text = text
        let items = try s.items(["a"])
        let log = Events()
        _ = try await s.job().process(items[0]) { log.add(.log($0)) }
        #expect(log.logs.filter { $0.hasPrefix("要確認") } == ["要確認: a の文字起こしで「ねえ」が200回続いています"])
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "a")
        #expect(try String(contentsOf: output, encoding: .utf8) == text + "\n")
    }

    @Test func モデルを変えると別フォルダで再実行する() async throws {
        let s = try Setup()
        let items = try s.items(["a"])
        _ = await s.run(items)
        #expect(await s.job("m2").isComplete(items[0]) == false)
        _ = await s.run(items, model: "m2")
        #expect(s.engine.calls.count == 2)
        for model in ["m1", "m2"] {
            let url = s.store.paths.transcript(ModelRef(engine: "qwen", model: model), "a")
            #expect(try String(contentsOf: url, encoding: .utf8) == "本文\(model)\n")
        }
    }

    @Test func 失敗しても次の項目に進み失敗を記録する() async throws {
        let s = try Setup()
        s.engine.failingNames = ["b"]
        let items = try s.items(["a", "b", "c"])
        let events = await s.run(items)
        #expect(events.progress?.done == 2)
        #expect(events.progress?.failed == 1)
        #expect(events.progress?.current == nil)
        #expect(events.phases("b").last == .failed("壊れている"))
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "b")
        #expect(await s.store.lastRecord(output: output)?.state == .failed)
    }

    @Test func キャンセルすると失敗にせず後ろも実行しない() async throws {
        let s = try Setup()
        s.engine.cancel = true
        let items = try s.items(["a", "b"])
        let events = await s.run(items)
        #expect(s.engine.calls.count == 1)
        #expect(events.phases("a").last == .pending)
        #expect(events.progress?.failed == 0)
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "a")
        #expect(await s.store.lastRecord(output: output) == nil)
        #expect(FileManager.default.fileExists(atPath: output.path) == false)
    }

    @Test func 時間制限は15分と長さの3倍の大きい方() async throws {
        #expect(TranscribeJob.timeout(forDuration: 60) == 900)
        #expect(TranscribeJob.timeout(forDuration: 600) == 1800)
        #expect(TranscribeJob.timeout(forDuration: nil) == 3600)
        let s = try Setup(duration: "600")
        _ = await s.run(try s.items(["a"]))
        #expect(s.engine.calls.first?.1 == 1800)
    }

    @Test func 重複の項目は失敗になる() async throws {
        let s = try Setup()
        let item = MediaItem(title: "a", audio: try touch(s.input, "a.m4a"), video: nil, hasDuplicate: true)
        let events = await s.run([item])
        #expect(events.progress?.failed == 1)
        #expect(s.engine.calls.isEmpty)
    }

    @Test func 全体に及ぶ失敗は残りを実行しない() async throws {
        let s = try Setup()
        let events = Events()
        let counter = Events()
        await JobRunner().run(items: try s.items(["a", "b", "c"]), stage: .proofread, emit: { events.add($0) }) { item in
            counter.add(.log(item.title))
            throw Halt()
        }
        #expect(events.progress?.failed == 1)
        #expect(events.progress?.done == 0)
        #expect(events.phases("b").isEmpty)
    }

    @Test func 動画のみなら音声を抽出してから渡し作業フォルダは消す() async throws {
        let s = try Setup()
        let item = MediaItem(title: "v", audio: nil, video: try touch(s.input, "v.mp4"))
        _ = await s.run([item])
        let audio = try #require(s.engine.calls.first?.0)
        #expect(audio.pathExtension == "m4a")
        #expect(FileManager.default.fileExists(atPath: audio.deletingLastPathComponent().path) == false)
        #expect(s.runner.calls.contains { $0.arguments.contains("-vn") && $0.timeout == 900 })
    }

    @Test func 作り直しは完了済みも実行して上書きする() async throws {
        let s = try Setup()
        let item = try s.items(["a"])[0]
        #expect(try await s.job().process(item, log: { _ in }))
        #expect(try await s.job().process(item, redo: false, log: { _ in }) == false)
        #expect(s.engine.calls.count == 1)
        s.engine.text = "新しい本文"
        #expect(try await s.job().process(item, redo: true, log: { _ in }))
        #expect(s.engine.calls.count == 2)
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "a")
        #expect(try String(contentsOf: output, encoding: .utf8) == "新しい本文\n")
    }

    @Test func 作り直しの失敗は前の結果を完了のまま残し理由を記録する() async throws {
        let s = try Setup()
        let item = try s.items(["a"])[0]
        _ = try await s.job().process(item, log: { _ in })
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "a")
        #expect(await s.job().redoError(for: item) == nil)
        s.engine.failingNames = ["a"]
        await #expect(throws: ASRError.self) { try await s.job().process(item, redo: true, log: { _ in }) }
        #expect(try String(contentsOf: output, encoding: .utf8) == "本文m1\n")
        #expect(await s.job().isComplete(item))
        #expect(await s.store.lastRecord(output: output)?.state == .done)
        #expect(await s.job().redoError(for: item) == "壊れている")
        // 再起動しても残る
        let reopened = try OutputStore(root: s.store.paths.root)
        #expect(await reopened.lastRecord(output: output)?.redoError == "壊れている")
        s.engine.failingNames = []
        _ = try await s.job().process(item, redo: true, log: { _ in })
        #expect(await s.job().redoError(for: item) == nil)
    }

    @Test func 未完了の項目の失敗は失敗として記録する() async throws {
        let s = try Setup()
        let item = try s.items(["a"])[0]
        s.engine.failingNames = ["a"]
        await #expect(throws: ASRError.self) { try await s.job().process(item, redo: true, log: { _ in }) }
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "a")
        #expect(await s.store.lastRecord(output: output)?.state == .failed)
        #expect(await s.store.lastRecord(output: output)?.redoError == nil)
    }

    @Test func 作り直しの停止では記録を変えない() async throws {
        let s = try Setup()
        let item = try s.items(["a"])[0]
        _ = try await s.job().process(item, log: { _ in })
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "a")
        let before = await s.store.lastRecord(output: output)
        s.engine.cancel = true
        await #expect(throws: CancellationError.self) { try await s.job().process(item, redo: true, log: { _ in }) }
        #expect(await s.store.lastRecord(output: output) == before)
    }

    @Test func 一括実行は成功した項目を返す() async throws {
        let s = try Setup()
        let items = try s.items(["a", "b", "c"])
        func run(_ step: @escaping @Sendable (MediaItem) async throws -> StepOutcome) async -> [String] {
            await JobRunner().run(items: items, stage: .transcribe, emit: { _ in }, step: step)
        }
        #expect(await run { item in
            if item.title == "b" { throw ASRError.failed("ng") }
            return item.title == "c" ? .skipped : .done
        } == ["a", "c"])
        #expect(await run { item in
            if item.title == "b" { throw Halt() }
            return .done
        } == ["a"])
        #expect(await run { item in
            if item.title == "b" { throw CancellationError() }
            return .done
        } == ["a"])
        #expect(RunPlan.remaining(targets: ["a", "b", "c"], succeeded: ["a"]) == ["b", "c"])
        #expect(RunPlan.remaining(targets: ["a"], succeeded: ["a"]) == [])
    }

    @Test func 作り直し失敗の表示は消せて結果は完了のまま() async throws {
        let s = try Setup()
        let item = try s.items(["a"])[0]
        _ = try await s.job().process(item, log: { _ in })
        s.engine.failingNames = ["a"]
        _ = try? await s.job().process(item, redo: true, log: { _ in })
        #expect(await s.job().redoError(for: item) != nil)
        try await s.job().dismissRedoError(for: item)
        #expect(await s.job().redoError(for: item) == nil)
        #expect(await s.job().isComplete(item))
        let output = s.store.paths.transcript(ModelRef(engine: "qwen", model: "m1"), "a")
        let reopened = try OutputStore(root: s.store.paths.root)
        #expect(await reopened.lastRecord(output: output)?.redoError == nil)
        #expect(await reopened.lastRecord(output: output)?.state == .done)
    }
}
