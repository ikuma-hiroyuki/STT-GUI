import Foundation
import Testing
@testable import STTCore

private let asr = ModelRef(engine: "qwen", model: "m")

private final class FakeAI: AIAsking, @unchecked Sendable {
    let ref: ModelRef
    private let lock = NSLock()
    private var received: [String] = []
    var answer: @Sendable (Int) throws -> String
    var prompts: [String] { lock.withLock { received } }
    var effort: String?

    init(_ engine: String, _ answer: @escaping @Sendable (Int) throws -> String) {
        ref = ModelRef(engine: engine, model: "x")
        self.answer = answer
    }

    func ask(_ prompt: String) async throws -> String {
        let count = lock.withLock { received.append(prompt); return received.count }
        return try answer(count)
    }
}

private func corrector(_ engine: String = "codex") -> FakeAI {
    FakeAI(engine) { _ in #"{"corrections":[{"wrong":"器間","correct":"器官","evidence":"文脈"}]}"# }
}

private func splitter(_ engine: String = "claude") -> FakeAI {
    FakeAI(engine) { _ in #"{"paragraph_starts":[1,2]}"# }
}

private struct Setup {
    let input: URL
    let store: OutputStore

    init() throws {
        input = try makeTempDir()
        store = try OutputStore(root: try makeTempDir())
    }

    /// 文字起こし済みの項目を作る
    func item(_ title: String, text: String = "これは器間です。次の文です。", video: Bool = false) async throws -> MediaItem {
        let item = MediaItem(title: title, audio: try touch(input, "\(title).m4a"),
                             video: video ? try touch(input, "\(title).mp4") : nil)
        try transcribe(item, text: text)
        return item
    }

    func transcribe(_ item: MediaItem, text: String) throws {
        let transcript = Transcript(text: text, segments: [Segment(text: text, start: 0, end: 10)])
        try OutputStore.writeAtomically(JSONEncoder().encode(transcript), to: store.paths.segments(asr, item.title))
        try OutputStore.writeAtomically(Data((text + "\n").utf8), to: store.paths.transcript(asr, item.title))
    }

    func job(_ proofreader: AIAsking?, _ structurer: AIAsking?, ocr: SlideOCR? = nil,
             redo: Bool = false, learning: LearningHook? = nil) -> PostProcessJob {
        PostProcessJob(asr: asr, proofreader: proofreader, structurer: structurer, store: store, ocr: ocr, redo: redo,
                       learning: learning)
    }

    /// 人の直しのフォルダにある写し
    func backups() -> [String] {
        let folder = store.paths.handEditBackup("x", at: Date()).deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { try? read(folder.appendingPathComponent($0)) }
    }

    /// 人の直しのフォルダにある写しの場所
    func backupURLs() -> [URL] {
        let folder = store.paths.handEditBackup("x", at: Date()).deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.map { folder.appendingPathComponent($0) }
    }

    func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
}

private func failingOCR() -> SlideOCR {
    SlideOCR(ffmpeg: URL(fileURLWithPath: "/f/ffmpeg"), helper: URL(fileURLWithPath: "/h/ocr"),
             runner: FakeRunner { _ in CommandResult(exitCode: 1, stderr: Data("ng".utf8)) })
}

private func workingOCR(_ runner: FakeRunner) -> SlideOCR {
    runner.handler = { spec in
        if spec.executable.lastPathComponent == "ffmpeg" {
            try Data("p".utf8).write(to: URL(fileURLWithPath: String(format: spec.arguments.last!, 1)))
            return CommandResult(exitCode: 0)
        }
        return CommandResult(exitCode: 0, stdout: Data(#"{"file":"\#(spec.arguments[0])","lines":["器官のはなし"]}"#.utf8))
    }
    return SlideOCR(ffmpeg: URL(fileURLWithPath: "/f/ffmpeg"), helper: URL(fileURLWithPath: "/h/ocr"), runner: runner)
}

/// learn に渡された例を覚える
private final class Learned: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [[LearnedExample]] = []
    var calls: [[LearnedExample]] { lock.withLock { received } }

    func hook(proofread: [LearnedExample] = [], structure: [LearnedExample] = []) -> LearningHook {
        LearningHook(proofread: proofread, structure: structure, folder: "講義") { examples in
            self.lock.withLock { self.received.append(examples) }
        }
    }
}

private func example(_ kind: LearnedKind, _ before: String, _ after: String) -> LearnedExample {
    LearnedExample(kind: kind, before: before, after: after, title: "前の項目", folder: "講義", date: Date())
}

private func runBatch(_ job: PostProcessJob, _ items: [MediaItem]) async -> [String: ItemPhase] {
    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var phases: [String: ItemPhase] = [:]
    }
    let box = Box()
    await JobRunner().run(items: items, stage: .proofread, emit: { event in
        if case .item(let title, _, let phase) = event { box.lock.withLock { box.phases[title] = phase } }
    }) { try await job.process($0, emit: { _ in }) }
    return box.lock.withLock { box.phases }
}

@Suite struct PostProcessJobTests {
    @Test func 全件そろうまで開始できない() async throws {
        let items = [MediaItem(title: "a", audio: nil, video: nil), MediaItem(title: "b", audio: nil, video: nil)]
        #expect(await PostProcessJob.canStart(items: items, isTranscribed: { _ in true }))
        #expect(await PostProcessJob.canStart(items: items, isTranscribed: { $0.title == "a" }) == false)
        #expect(await PostProcessJob.canStart(items: [], isTranscribed: { _ in true }) == false)
    }

    @Test func 校正してから構成し元の文字起こしは変わらない() async throws {
        let s = try Setup()
        let item = try await s.item("001_a")
        let p = corrector(), st = splitter()
        #expect(try await s.job(p, st).process(item, emit: { _ in }) == .done)
        #expect(try s.read(s.store.paths.transcript(asr, "001_a")) == "これは器間です。次の文です。\n")
        #expect(try s.read(s.store.paths.proofread(asr, p.ref, "001_a")) == "これは器官です。次の文です。\n")
        #expect(try s.read(s.store.paths.structured(asr, p.ref, st.ref, "001_a")) == "これは器官です。\n\n次の文です。\n")
        let table = try s.read(s.store.paths.correctionTable(asr, p.ref))
        #expect(table.contains("001\t001_a\t00:00:00\t器間\t器官\t文脈\t"))
        #expect(st.prompts[0].contains("器官"))
    }

    @Test func 校正なしで構成できる() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let st = splitter()
        _ = try await s.job(nil, st).process(item, emit: { _ in })
        #expect(try s.read(s.store.paths.structured(asr, nil, st.ref, "a")) == "これは器間です。\n\n次の文です。\n")
    }

    @Test func 構成なしなら校正で終わり両方なしはエラー() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector()
        _ = try await s.job(p, nil).process(item, emit: { _ in })
        #expect(FileManager.default.fileExists(atPath: s.store.paths.work.appendingPathComponent("文章構成").path) == false)
        await #expect(throws: (any Error).self) { try await s.job(nil, nil).process(item, emit: { _ in }) }
    }

    @Test func 完了済みはAIを呼ばずCLIを変えると呼び直す() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector(), st = splitter()
        _ = try await s.job(p, st).process(item, emit: { _ in })
        #expect(try await s.job(p, st).process(item, emit: { _ in }) == .skipped)
        #expect(p.prompts.count == 1 && st.prompts.count == 1)
        let other = splitter("agy")
        _ = try await s.job(p, other).process(item, emit: { _ in })
        #expect(p.prompts.count == 1 && other.prompts.count == 1)
    }

    @Test func 構成まで終わると完成品に写し直下は二つのフォルダだけになる() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        _ = try await s.job(corrector(), splitter()).process(item, emit: { _ in })
        #expect(try s.read(s.store.paths.finished("a")) == "これは器官です。\n\n次の文です。\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.store.paths.root.path).sorted()
            == ["中間ファイル", "完成品"])
    }

    @Test func 構成なしなら校正の結果が完成品になる() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        _ = try await s.job(corrector(), nil).process(item, emit: { _ in })
        #expect(try s.read(s.store.paths.finished("a")) == "これは器官です。次の文です。\n")
    }

    @Test func 構成に失敗したら完成品を作らない() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let broken = FakeAI("claude") { _ in "読めない回答" }
        await #expect(throws: (any Error).self) {
            try await s.job(corrector(), broken).process(item, emit: { _ in })
        }
        #expect(FileManager.default.fileExists(atPath: s.store.paths.finished("a").path) == false)
    }

    @Test func 飛ばした項目は手直しを残し消えた完成品は作り直す() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector(), st = splitter()
        _ = try await s.job(p, st).process(item, emit: { _ in })
        let finished = s.store.paths.finished("a")
        try Data("手で直した\n".utf8).write(to: finished)
        #expect(try await s.job(p, st).process(item, emit: { _ in }) == .skipped)
        #expect(try s.read(finished) == "手で直した\n")
        try FileManager.default.removeItem(at: finished)
        #expect(try await s.job(p, st).process(item, emit: { _ in }) == .skipped)
        #expect(try s.read(finished) == "これは器官です。\n\n次の文です。\n")
    }

    @Test func 完成品は最後に実行した組み合わせの結果になる() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector()
        let finished = s.store.paths.finished("a")
        _ = try await s.job(p, splitter()).process(item, emit: { _ in })
        _ = try await s.job(p, nil).process(item, emit: { _ in })
        #expect(try s.read(finished) == "これは器官です。次の文です。\n")
        // 完了済みで飛ばしても、選んだ組み合わせの結果に戻る
        #expect(try await s.job(p, splitter()).process(item, emit: { _ in }) == .skipped)
        #expect(try s.read(finished) == "これは器官です。\n\n次の文です。\n")
    }

    @Test func やり直して新しい結果ができたら完成品を上書きする() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector(), st = splitter()
        _ = try await s.job(p, st).process(item, emit: { _ in })
        try Data("手で直した\n".utf8).write(to: s.store.paths.finished("a"))
        try s.transcribe(item, text: "別の器間です。次の文です。追加です。")
        _ = try await s.job(p, st).process(item, emit: { _ in })
        #expect(try s.read(s.store.paths.finished("a")).contains("別の器官です。"))
    }

    @Test func 段落番号が不正なら失敗にしてファイルを書かない() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let bad = FakeAI("claude") { _ in #"{"paragraph_starts":[99]}"# }
        await #expect(throws: (any Error).self) { try await s.job(nil, bad).process(item, emit: { _ in }) }
        let output = s.store.paths.structured(asr, nil, bad.ref, "a")
        #expect(FileManager.default.fileExists(atPath: output.path) == false)
        #expect(await s.store.lastRecord(output: output)?.state == .failed)
    }

    @Test func OCRが失敗しても用語なしで続けOCRなし完了になる() async throws {
        let s = try Setup()
        let item = try await s.item("a", video: true)
        let p = corrector(), st = splitter()
        let job = s.job(p, st, ocr: failingOCR())
        #expect(try await job.process(item, emit: { _ in }) == .doneWithoutOCR)
        #expect(p.prompts[0].contains("(なし)"))
        let record = await s.store.lastRecord(output: s.store.paths.proofread(asr, p.ref, "a"))
        #expect(record?.ocr == .failed)
        let phases = await job.phases(for: item)
        #expect(phases.proofread == .doneWithoutOCR && phases.structure == .doneWithoutOCR)
        // OCR失敗は未完了なので、次の実行でやり直す
        let runner = FakeRunner()
        let retry = s.job(p, st, ocr: workingOCR(runner))
        #expect(try await retry.process(item, emit: { _ in }) == .done)
        #expect(p.prompts.count == 2 && p.prompts[1].contains("器官のはなし"))
        let after = await retry.phases(for: item)
        #expect(after.proofread == .done && after.structure == .done)
    }

    @Test func OCRの結果は動画が変わらなければ再利用する() async throws {
        let s = try Setup()
        let item = try await s.item("a", video: true)
        let runner = FakeRunner()
        let ocr = workingOCR(runner)
        _ = try await s.job(corrector(), nil, ocr: ocr).process(item, emit: { _ in })
        let count = runner.calls.count
        _ = try await s.job(corrector("agy"), nil, ocr: ocr).process(item, emit: { _ in })
        #expect(runner.calls.count == count)
    }

    @Test func 文字起こしをやり直すと校正と構成が未完了になる() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector(), st = splitter()
        let job = s.job(p, st)
        _ = try await job.process(item, emit: { _ in })
        try s.transcribe(item, text: "新しい器間の文です。二つ目の文です。")
        let phases = await job.phases(for: item)
        #expect(phases.proofread == nil && phases.structure == nil)
        _ = try await job.process(item, emit: { _ in })
        #expect(p.prompts.count == 2 && st.prompts.count == 2)
    }

    @Test func 校正に失敗したら古い構成を完了と表示しない() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let st = splitter()
        _ = try await s.job(corrector(), st).process(item, emit: { _ in })
        try s.transcribe(item, text: "新しい器間の文です。二つ目の文です。")
        let failing = s.job(FakeAI("codex") { _ in throw AIError(failure: .other("ng")) }, st)
        await #expect(throws: (any Error).self) { try await failing.process(item, emit: { _ in }) }
        let phases = await failing.phases(for: item)
        #expect(phases.proofread == .failed("その他のエラー: ng"))
        #expect(phases.structure == nil)
    }

    @Test func やり直しても対応表の行は重複しない() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector()
        _ = try await s.job(p, nil).process(item, emit: { _ in })
        try s.transcribe(item, text: "また器間の話です。")
        _ = try await s.job(p, nil).process(item, emit: { _ in })
        #expect(try s.read(s.store.paths.correctionTable(asr, p.ref)).split(separator: "\n").count == 2)
    }

    @Test func 上限エラーで残りを実行しない() async throws {
        let s = try Setup()
        let items = [try await s.item("a"), try await s.item("b")]
        let p = FakeAI("codex") { _ in throw AIError(failure: .quota("x")) }
        let phases = await runBatch(s.job(p, nil), items)
        #expect(p.prompts.count == 1)
        #expect(phases["b"] == nil)
    }

    @Test func AIの失敗が3件続くと止まる() async throws {
        let s = try Setup()
        var items: [MediaItem] = []
        for n in 1...5 { items.append(try await s.item("\(n)")) }
        let p = FakeAI("codex") { _ in throw AIError(failure: .other("通信できません")) }
        _ = await runBatch(s.job(p, nil), items)
        #expect(p.prompts.count == 3)
    }

    @Test func 成功が挟まれば続き回答の解析の失敗も数える() async throws {
        let s = try Setup()
        var items: [MediaItem] = []
        for n in 1...6 { items.append(try await s.item("\(n)")) }
        let p = FakeAI("codex") { n in n % 3 == 0 ? #"{"corrections":[]}"# : "JSONではない" }
        _ = await runBatch(s.job(p, nil), items)
        #expect(p.prompts.count == 6)
    }

    @Test func 構成の失敗は校正の成功で打ち消されない() async throws {
        let s = try Setup()
        var items: [MediaItem] = []
        for n in 1...5 { items.append(try await s.item("\(n)")) }
        let st = FakeAI("claude") { _ in throw AIError(failure: .other("ng")) }
        _ = await runBatch(s.job(corrector(), st), items)
        #expect(st.prompts.count == 3)
    }

    @Test func エフォートを変えても完了のままで記録には残る() async throws {
        let s = try Setup()
        let item = try await s.item("001_a")
        let p = corrector()
        p.effort = "high"
        #expect(try await s.job(p, nil).process(item, emit: { _ in }) == .done)
        let output = s.store.paths.proofread(asr, p.ref, "001_a")
        let saved = try JSONDecoder().decode([String: StageRecord].self, from: Data(contentsOf: s.store.paths.manifest))
        #expect(saved.values.map(\.effort) == ["high"])
        p.effort = "low"
        #expect(try await s.job(p, nil).process(item, emit: { _ in }) == .skipped)
        #expect(p.prompts.count == 1)
        #expect(await s.store.lastRecord(output: output)?.effort == "high")
    }

    @Test func 作り直しは完了済みの校正と構成をやり直し完成品を上書きする() async throws {
        let s = try Setup()
        let item = try await s.item("001_a")
        let p = corrector(), st = splitter()
        #expect(try await s.job(p, st).process(item, emit: { _ in }) == .done)
        let finished = s.store.paths.finished("001_a")
        let original = try s.read(finished)
        try Data("手直し".utf8).write(to: finished)
        #expect(try await s.job(p, st).process(item, emit: { _ in }) == .skipped)
        #expect(try s.read(finished) == "手直し")
        #expect(try await s.job(p, st, redo: true).process(item, emit: { _ in }) == .done)
        #expect(p.prompts.count == 2 && st.prompts.count == 2)
        #expect(try s.read(finished) == original)
    }

    @Test func 作り直しはなしの工程を実行しない() async throws {
        let s = try Setup()
        let item = try await s.item("001_a")
        let p = corrector(), st = splitter()
        for (proofreader, structurer) in [(p as AIAsking?, nil as AIAsking?), (nil, st)] {
            _ = try await s.job(proofreader, structurer).process(item, emit: { _ in })
            #expect(try await s.job(proofreader, structurer, redo: true).process(item, emit: { _ in }) == .done)
        }
        #expect(p.prompts.count == 2)
        #expect(st.prompts.count == 2)
    }

    @Test func 校正の作り直しの失敗は前の結果と完了を残す() async throws {
        let s = try Setup()
        let item = try await s.item("001_a")
        let p = corrector(), st = splitter()
        _ = try await s.job(p, st).process(item, emit: { _ in })
        let output = s.store.paths.proofread(asr, p.ref, "001_a")
        let finished = s.store.paths.finished("001_a")
        let before = (try s.read(output), try s.read(finished))
        p.answer = { _ in throw AIError(failure: .other("通信できません")) }
        let job = s.job(p, st, redo: true)
        #expect(await runBatch(job, [item])["001_a"] != .done)
        #expect(try s.read(output) == before.0)
        #expect(try s.read(finished) == before.1)
        let phases = await job.phases(for: item)
        #expect(phases.proofread == .done && phases.structure == .done)
        let errors = await job.redoErrors(for: item)
        #expect(errors.proofread == "その他のエラー: 通信できません")
        #expect(errors.structure == nil)
        #expect(st.prompts.count == 1)
    }

    @Test func 構成の作り直しの失敗で校正が変わっていれば構成は失敗になる() async throws {
        let s = try Setup()
        let item = try await s.item("001_a")
        let p = corrector(), st = splitter()
        _ = try await s.job(p, st).process(item, emit: { _ in })
        let finished = s.store.paths.finished("001_a")
        let before = try s.read(finished)
        p.answer = { _ in #"{"corrections":[]}"# }
        st.answer = { _ in throw AIError(failure: .other("ng")) }
        let job = s.job(p, st, redo: true)
        await #expect(throws: AIError.self) { try await job.process(item, emit: { _ in }) }
        let phases = await job.phases(for: item)
        #expect(phases.proofread == .done)
        #expect(phases.structure == .failed("その他のエラー: ng"))
        #expect(await job.redoErrors(for: item).structure == nil)
        #expect(try s.read(finished) == before)
    }

    @Test func 後処理の作り直し失敗の表示も消せる() async throws {
        let s = try Setup()
        let item = try await s.item("001_a")
        let p = corrector(), st = splitter()
        _ = try await s.job(p, st).process(item, emit: { _ in })
        st.answer = { _ in throw AIError(failure: .other("ng")) }
        let job = s.job(p, st, redo: true)
        // 校正の内容が同じでも書き直すので、構成の前の結果は残らない。校正だけの失敗を作る
        p.answer = { _ in throw AIError(failure: .other("ng")) }
        _ = try? await job.process(item, emit: { _ in })
        #expect(await job.redoErrors(for: item).proofread != nil)
        try await job.dismissRedoErrors(for: item)
        #expect(await job.redoErrors(for: item).proofread == nil)
        let phases = await job.phases(for: item)
        #expect(phases.proofread == .done && phases.structure == .done)
    }

    @Test func 学んだ例を校正と構成の指示に入れる() async throws {
        let s = try Setup()
        let item = try await s.item("001_a")
        let p = corrector(), st = splitter()
        let learned = Learned()
        let hook = learned.hook(proofread: [example(.term, "心筋梗速", "心筋梗塞")],
                                structure: [example(.paragraph, "前の段落。次の段落。", "前の段落。\n\n次の段落。")])
        #expect(try await s.job(p, st, learning: hook).process(item, emit: { _ in }) == .done)
        #expect(p.prompts[0].contains("過去に人が直した例") && p.prompts[0].contains("心筋梗塞"))
        #expect(st.prompts[0].contains("人が段落を"))
        let saved = try JSONDecoder().decode([String: StageRecord].self, from: Data(contentsOf: s.store.paths.manifest))
        #expect(saved.values.map(\.examples) == [1, 1])
    }

    @Test func 例のない古いmanifestも読める() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector()
        _ = try await s.job(p, nil).process(item, emit: { _ in })
        var text = try s.read(s.store.paths.manifest)
        #expect(text.contains("\"examples\"") == false)
        text = text.replacingOccurrences(of: "\"effort\"", with: "\"unused\"")
        try Data(text.utf8).write(to: s.store.paths.manifest)
        let reopened = try OutputStore(root: s.store.paths.root)
        let record = await reopened.lastRecord(output: reopened.paths.proofread(asr, p.ref, "a"))
        #expect(record != nil && record?.examples == nil)
    }

    @Test func 例が増えても完了のまま() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector(), st = splitter()
        #expect(try await s.job(p, st).process(item, emit: { _ in }) == .done)
        let job = s.job(p, st, learning: Learned().hook(proofread: [example(.term, "器間", "器官")],
                                                         structure: [example(.paragraph, "a", "b")]))
        let phases = await job.phases(for: item)
        #expect(phases.proofread == .done && phases.structure == .done)
        #expect(try await job.process(item, emit: { _ in }) == .skipped)
        #expect(p.prompts.count == 1 && st.prompts.count == 1)
    }

    @Test func 設定を変えただけの実行でも人の直しは写して学ぶ() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let st = splitter()
        _ = try await s.job(corrector(), st).process(item, emit: { _ in })
        let finished = s.store.paths.finished("a")
        // アプリの外で直す(保存した版はない)
        try Data("これは器官です。\n\n次の文。\n".utf8).write(to: finished)
        let learned = Learned()
        let other = corrector("claude")
        #expect(try await s.job(other, st, learning: learned.hook()).process(item, emit: { _ in }) == .done)
        #expect(s.backups() == ["これは器官です。\n\n次の文。\n"])
        #expect(learned.calls.count == 1 && (learned.calls.first?.isEmpty == false))
        #expect(learned.calls.first?.allSatisfy { $0.title == "a" && $0.folder == "講義" } == true)
        #expect(try s.read(finished) == s.read(s.store.paths.structured(asr, other.ref, st.ref, "a")))
    }

    @Test func 上書きする前の完成品を写した場所をログに出す() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let st = splitter()
        _ = try await s.job(corrector(), st).process(item, emit: { _ in })
        try Data("手で直した\n".utf8).write(to: s.store.paths.finished("a"))
        let logs = LogLines()
        _ = try await s.job(corrector("claude"), st).process(item, emit: { logs.add($0) })
        let backup = try #require(s.backupURLs().first)
        #expect(logs.lines.contains { $0.contains("a") && $0.contains(backup.path) })
        // 写すものがなければ出さない
        let quiet = LogLines()
        _ = try await s.job(corrector(), st, redo: true).process(item, emit: { quiet.add($0) })
        #expect(quiet.lines.contains { $0.contains("人の直し") } == false)
    }

    @Test func 確認済みの直しは抜き出さない() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let st = splitter()
        _ = try await s.job(corrector(), st).process(item, emit: { _ in })
        try await s.store.saveFinished(title: "a", text: "これは器官です。\n\n次の文。\n")
        let learned = Learned()
        _ = try await s.job(corrector("claude"), st, learning: learned.hook()).process(item, emit: { _ in })
        #expect(learned.calls.isEmpty)
        #expect(s.backups() == ["これは器官です。\n\n次の文。\n"])
    }

    @Test func 保存後に外で直した分だけ学ぶ() async throws {
        let s = try Setup()
        // 二つの直しの前後の文字が重ならないよう、間を長くする
        let item = try await s.item("a", text: "これは器間です。今日は心臓の働きについて長く説明していきます。次の文です。")
        let st = FakeAI("claude") { _ in #"{"paragraph_starts":[1,2]}"# }
        _ = try await s.job(corrector(), st).process(item, emit: { _ in })
        let ai = try s.read(s.store.paths.finished("a"))
        #expect(ai == "これは器官です。\n\n今日は心臓の働きについて長く説明していきます。\n次の文です。\n")
        let saved = ai.replacingOccurrences(of: "次の文です。", with: "次の文。")
        try await s.store.saveFinished(title: "a", text: saved)
        // 保存した後に、アプリの外でさらに直す
        let edited = saved.replacingOccurrences(of: "器官です。", with: "器官です")
        try Data(edited.utf8).write(to: s.store.paths.finished("a"))
        let learned = Learned()
        _ = try await s.job(corrector("claude"), st, learning: learned.hook()).process(item, emit: { _ in })
        let examples = learned.calls.flatMap { $0 }
        #expect(examples.count == 1)
        #expect(examples.first?.kind == .punctuation)
        #expect(examples.first?.before.hasPrefix("これは器官です。") == true)
        // 完成品と、ほかにない保存した版の両方を写す
        #expect(Set(s.backups()) == [edited, saved])
    }

    @Test func 作り直す古い項目はAIどうしの違いを学ばない() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector(), st = splitter()
        _ = try await s.job(p, st).process(item, emit: { _ in })
        // 写した版ができる前の古い項目
        try FileManager.default.removeItem(at: s.store.paths.publishedCopy("a"))
        p.answer = { _ in #"{"corrections":[]}"# }
        let learned = Learned()
        #expect(try await s.job(p, st, redo: true, learning: learned.hook()).process(item, emit: { _ in }) == .done)
        #expect(learned.calls.isEmpty)
        // 人は直していないので、写しも残さない
        #expect(s.backups().isEmpty)
        #expect(try s.read(s.store.paths.finished("a")) == "これは器間です。\n\n次の文です。\n")
    }

    @Test func 信用できる写しがなければ人の直しを写して学ばない() async throws {
        let s = try Setup()
        let item = try await s.item("a")
        let p = corrector(), st = splitter()
        _ = try await s.job(p, st).process(item, emit: { _ in })
        let finished = s.store.paths.finished("a")
        try FileManager.default.removeItem(at: s.store.paths.publishedCopy("a"))
        try Data("手で直した\n".utf8).write(to: finished)
        // 元のファイルが完成品より新しいので、写したときのままか分からない
        let source = s.store.paths.structured(asr, p.ref, st.ref, "a")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: source.path)
        let learned = Learned()
        #expect(try await s.job(p, st, redo: true, learning: learned.hook()).process(item, emit: { _ in }) == .done)
        #expect(learned.calls.isEmpty)
        #expect(s.backups() == ["手で直した\n"])
        #expect(try s.read(finished) == "これは器官です。\n\n次の文です。\n")
    }
}

private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ event: JobEvent) {
        if case .log(let text) = event { lock.withLock { all.append(text) } }
    }
    var lines: [String] { lock.withLock { all } }
}
