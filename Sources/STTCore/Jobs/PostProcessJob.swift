import Foundation

/// 同じAIの工程が続けて失敗した回数
private final class FailureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Stage: Int] = [:]

    func succeeded(_ stage: Stage) {
        lock.withLock { counts[stage] = 0 }
    }

    func failed(_ stage: Stage) -> Int {
        lock.withLock {
            counts[stage, default: 0] += 1
            return counts[stage]!
        }
    }
}

/// 人の直しから学んだ例を後処理に渡し、新しく見つけた直しを受け取る
public struct LearningHook: Sendable {
    /// 校正の指示に入れる例
    public var proofread: [LearnedExample]
    /// 文章構成の指示に入れる例
    public var structure: [LearnedExample]
    /// 処理する対象フォルダの名前。新しい例に付ける
    public var folder: String
    /// 人が直した完成品を上書きする前に、その直しから作った例を渡す
    public var learn: @Sendable ([LearnedExample]) async -> Void

    public init(proofread: [LearnedExample], structure: [LearnedExample], folder: String,
                learn: @escaping @Sendable ([LearnedExample]) async -> Void) {
        self.proofread = proofread
        self.structure = structure
        self.folder = folder
        self.learn = learn
    }
}

/// OCR → 校正 → 文章構成
public struct PostProcessJob: Sendable {
    private struct OCRCache: Codable {
        var video: FileStamp
        var slides: [Slide]
    }

    private let asr: ModelRef
    private let proofreader: AIAsking?
    private let structurer: AIAsking?
    private let store: OutputStore
    private let ocr: SlideOCR?
    /// 完了済みの工程もやり直す
    private let redo: Bool
    private let learning: LearningHook?
    private let failures = FailureCounter()

    public init(asr: ModelRef, proofreader: AIAsking?, structurer: AIAsking?, store: OutputStore, ocr: SlideOCR?,
                redo: Bool = false, learning: LearningHook? = nil) {
        self.redo = redo
        self.learning = learning
        self.asr = asr
        self.proofreader = proofreader
        self.structurer = structurer
        self.store = store
        self.ocr = ocr
    }

    public static func canStart(items: [MediaItem], isTranscribed: (MediaItem) async -> Bool) async -> Bool {
        for item in items {
            if await !isTranscribed(item) { return false }
        }
        return !items.isEmpty
    }

    private func proofreadOutput(_ item: MediaItem) -> URL? {
        proofreader.map { store.paths.proofread(asr, $0.ref, item.title) }
    }

    private func structureOutput(_ item: MediaItem) -> URL? {
        structurer.map { store.paths.structured(asr, proofreader?.ref, $0.ref, item.title) }
    }

    /// 入力がまだなければ nil
    private func proofreadRecord(_ item: MediaItem) -> StageRecord? {
        guard let proofreader,
              let input = try? FileStamp.of(store.paths.segments(asr, item.title)) else { return nil }
        return StageRecord(title: item.title, stage: .proofread, asr: asr, proofreader: proofreader.ref, input: input,
                           effort: proofreader.effort)
    }

    private func structureRecord(_ item: MediaItem) -> StageRecord? {
        guard let structurer else { return nil }
        let source = proofreadOutput(item) ?? store.paths.transcript(asr, item.title)
        guard let input = try? FileStamp.of(source) else { return nil }
        return StageRecord(title: item.title, stage: .structure, asr: asr, proofreader: proofreader?.ref,
                           structurer: structurer.ref, input: input, effort: structurer.effort)
    }

    private func isComplete(_ output: URL?, _ record: StageRecord?) async -> Bool {
        guard let output, let record else { return false }
        return await store.isComplete(output: output, expected: record)
    }

    private func phase(_ output: URL?, _ record: StageRecord?) async -> ItemPhase? {
        guard let output else { return nil }
        guard let last = await store.lastRecord(output: output) else { return nil }
        if last.state == .failed { return .failed(last.error ?? "失敗") }
        guard let record, await store.matches(output: output, expected: record) else { return nil }
        return last.ocr == .failed ? .doneWithoutOCR : .done
    }

    /// 一覧に出す状態
    public func phases(for item: MediaItem) async -> (proofread: ItemPhase?, structure: ItemPhase?) {
        let proofread = await phase(proofreadOutput(item), proofreadRecord(item))
        var structure = await phase(structureOutput(item), structureRecord(item))
        // 校正が未完了や失敗なら、残っている校正ファイルから作った構成は古い
        if proofreader != nil && proofread != .done && proofread != .doneWithoutOCR
            && (structure == .done || structure == .doneWithoutOCR) {
            structure = nil
        }
        return (proofread, structure)
    }

    /// 前の結果は残っているが、最後の作り直しが失敗した工程の理由
    public func redoErrors(for item: MediaItem) async -> (proofread: String?, structure: String?) {
        let phases = await phases(for: item)
        func error(_ phase: ItemPhase?, _ output: URL?) async -> String? {
            guard phase == .done || phase == .doneWithoutOCR, let output else { return nil }
            return await store.lastRecord(output: output)?.redoError
        }
        return (await error(phases.proofread, proofreadOutput(item)),
                await error(phases.structure, structureOutput(item)))
    }

    public func dismissRedoErrors(for item: MediaItem) async throws {
        for output in [proofreadOutput(item), structureOutput(item)].compactMap({ $0 }) {
            try await store.clearRedoFailure(output: output)
        }
    }

    public func process(_ item: MediaItem, emit: @escaping @Sendable (JobEvent) -> Void) async throws -> StepOutcome {
        guard proofreader != nil || structurer != nil else {
            throw ASRError.failed("校正と文章構成の両方が「なし」です")
        }
        // どの工程も出力を書き換える前に、人の直しと比べる相手を確定する(R7)
        try await store.captureBaseline(title: item.title)
        let proofreadDone = await isComplete(proofreadOutput(item), proofreadRecord(item))
        let needsProofread = proofreader != nil && (redo || !proofreadDone)
        var needsStructure = false
        if structurer != nil {
            let done = await isComplete(structureOutput(item), structureRecord(item))
            needsStructure = redo || needsProofread || !done
        }
        // 選んだ後処理の最後の出力が完成品になる
        let finished = structureOutput(item) ?? proofreadOutput(item)!
        guard needsProofread || needsStructure else {
            try await store.publish(title: item.title, from: finished, force: false)
            return .skipped
        }

        let (slides, ocrState) = try await readSlides(item, emit: emit)
        if needsProofread { try await proofread(item, slides: slides, ocrState: ocrState, emit: emit) }
        if needsStructure { try await structure(item, slides: slides, ocrState: ocrState, emit: emit) }
        // 上書きすると保存した版が消えるので、先に学ぶ。学べなくても上書きの前の写しは publish が残す
        await learnHandEdits(item.title)
        if let backup = try await store.publish(title: item.title, from: finished, force: true) {
            emit(.log("\(item.title): 完成品を上書きする前に、人の直しを \(backup.path) に写して残しました"))
        }
        return ocrState == .failed ? .doneWithoutOCR : .done
    }

    /// 人が直した完成品の直しを例にして渡す。AIの版を信用できなければ学ばない。
    /// アプリで保存した版の直しは保存のときに確認済みなので、その後に加えた直しだけを渡す(R9)
    private func learnHandEdits(_ title: String) async {
        guard let learning, await store.isHandEdited(title: title),
              let ai = await store.aiVersion(title: title),
              let finished = try? String(contentsOf: store.paths.finished(title), encoding: .utf8) else { return }
        let saved = await store.savedCopy(title: title)
        guard finished != saved else { return }
        var changes = LearningExtractor.changes(ai: ai, edited: finished)
        if let saved {
            let confirmed = LearningExtractor.changes(ai: ai, edited: saved)
            changes.removeAll { change in
                confirmed.contains { $0.before == change.before && $0.after == change.after }
            }
        }
        let examples = LearningExtractor.examples(changes, title: title, folder: learning.folder, date: Date())
        guard !examples.isEmpty else { return }
        await learning.learn(examples)
    }

    private func readSlides(_ item: MediaItem,
                            emit: @escaping @Sendable (JobEvent) -> Void) async throws -> ([Slide], OCRState) {
        guard let video = item.video else { return ([], .noVideo) }
        let cache = store.paths.ocr(item.title)
        do {
            let stamp = try FileStamp.of(video)
            if let data = try? Data(contentsOf: cache),
               let saved = try? JSONDecoder().decode(OCRCache.self, from: data), saved.video == stamp {
                return (saved.slides, .used)
            }
            guard let ocr else { throw ASRError.failed("ffmpeg かOCRの補助ツールが見つかりません") }
            emit(.item(item.title, proofreader == nil ? .structure : .proofread, .running("スライドを読み取り中")))
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("stt-gui-ocr-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            let slides = try await ocr.slides(video: video, workDirectory: work, log: { emit(.log($0)) })
            try OutputStore.writeAtomically(JSONEncoder().encode(OCRCache(video: stamp, slides: slides)), to: cache)
            return (slides, .used)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            emit(.log("警告: \(item.title) のOCRに失敗しました。スライドの情報なしで続けます: \(error.localizedDescription)"))
            return ([], .failed)
        }
    }

    private func loadTranscript(_ url: URL) throws -> Transcript {
        try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: url))
    }

    /// AIの呼び出しと回答の解析。3件続けて失敗したら一括実行を止める
    private func askAI<T>(_ ai: AIAsking, stage: Stage, prompt: String, parse: (String) throws -> T) async throws -> T {
        do {
            let value = try parse(try await ai.ask(prompt))
            failures.succeeded(stage)
            return value
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            var failure = error as? AIError ?? AIError(failure: .other(error.localizedDescription))
            if failures.failed(stage) >= 3 { failure.haltsBatch = true }
            throw failure
        }
    }

    /// 失敗を記録して投げ直す。停止のときは記録しない
    private func recording(_ record: StageRecord, output: URL, emit: @escaping @Sendable (JobEvent) -> Void,
                           ocrState: OCRState, body: () async throws -> Void) async throws {
        var record = record
        record.ocr = ocrState
        let started = Date()
        do {
            try await body()
            record.seconds = Date().timeIntervalSince(started)
            try await store.record(record, output: output)
            emit(.item(record.title, record.stage, ocrState == .failed ? .doneWithoutOCR : .done))
        } catch {
            if error is CancellationError || Task.isCancelled {
                emit(.item(record.title, record.stage, .pending))
                throw CancellationError()
            }
            // 前の結果が今の入力から作ったものなら、完了のまま失敗の理由だけを残す
            if await store.matches(output: output, expected: record) {
                try? await store.noteRedoFailure(output: output, message: error.localizedDescription)
            } else {
                record.state = .failed
                record.error = error.localizedDescription
                record.seconds = Date().timeIntervalSince(started)
                try? await store.record(record, output: output)
            }
            emit(.item(record.title, record.stage, .failed(error.localizedDescription)))
            throw error
        }
    }

    private func proofread(_ item: MediaItem, slides: [Slide], ocrState: OCRState,
                           emit: @escaping @Sendable (JobEvent) -> Void) async throws {
        guard let proofreader, var record = proofreadRecord(item), let output = proofreadOutput(item) else {
            throw ASRError.failed("文字起こしがありません")
        }
        let examples = learning?.proofread ?? []
        record.examples = learning.map { _ in examples.count }
        emit(.item(item.title, .proofread, .running("校正中")))
        try await recording(record, output: output, emit: emit, ocrState: ocrState) {
            let transcript = try loadTranscript(store.paths.segments(asr, item.title))
            let prompt = Proofreader.prompt(transcript: transcript, terms: SlideOCR.terms(slides), examples: examples)
            let corrections = try await askAI(proofreader, stage: .proofread, prompt: prompt, parse: Proofreader.parse)
            try Task.checkCancellation()
            let result = Proofreader.apply(corrections, to: transcript, videoNumber: item.videoNumber, title: item.title)

            let table = store.paths.correctionTable(asr, proofreader.ref)
            let existing = try? String(contentsOf: table, encoding: .utf8)
            let updated = CorrectionTable.update(existing: existing, title: item.title, rows: result.rows)
            try OutputStore.writeAtomically(Data(updated.utf8), to: table)
            let segments = Transcript(text: result.text, segments: result.segments)
            try OutputStore.writeAtomically(JSONEncoder().encode(segments),
                                            to: store.paths.proofreadSegments(asr, proofreader.ref, item.title))
            try OutputStore.writeAtomically(Data((result.text + "\n").utf8), to: output)
        }
    }

    private func structure(_ item: MediaItem, slides: [Slide], ocrState: OCRState,
                           emit: @escaping @Sendable (JobEvent) -> Void) async throws {
        guard let structurer, var record = structureRecord(item), let output = structureOutput(item) else {
            throw ASRError.failed("構成する文章がありません")
        }
        let examples = learning?.structure ?? []
        record.examples = learning.map { _ in examples.count }
        emit(.item(item.title, .structure, .running("文章構成中")))
        try await recording(record, output: output, emit: emit, ocrState: ocrState) {
            let segmentsURL = proofreader.map { store.paths.proofreadSegments(asr, $0.ref, item.title) }
                ?? store.paths.segments(asr, item.title)
            let transcript = try loadTranscript(segmentsURL)
            let segments = transcript.segments.isEmpty ? [Segment(text: transcript.text)] : transcript.segments
            let sentences = Structurer.sentences(from: segments, slideTimes: slides.map(\.time))
            let starts = try await askAI(structurer, stage: .structure, prompt: Structurer.prompt(sentences, examples: examples)) {
                try Structurer.parse($0, sentenceCount: sentences.count)
            }
            try Task.checkCancellation()
            let assembled = Structurer.assemble(sentences, paragraphStarts: starts)
            let source = proofreadOutput(item) ?? store.paths.transcript(asr, item.title)
            let original = try String(contentsOf: source, encoding: .utf8)
            guard Structurer.verify(assembled, matches: original) else {
                throw ASRError.failed("構成後の文章が元の文章と一致しないため、書き出しませんでした")
            }
            try OutputStore.writeAtomically(Data(assembled.utf8), to: output)
        }
    }
}
