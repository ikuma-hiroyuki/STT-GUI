import Foundation

public struct TranscribeJob: Sendable {
    private let engine: ASREngine
    private let model: String
    private let store: OutputStore
    private let audio: AudioTools

    public init(engine: ASREngine, model: String, store: OutputStore, audio: AudioTools) {
        self.engine = engine
        self.model = model
        self.store = store
        self.audio = audio
    }

    private var ref: ModelRef { ModelRef(engine: engine.id, model: model) }

    /// 15分と、音声の長さの3倍の大きい方。長さが分からなければ1時間
    static func timeout(forDuration duration: Double?) -> TimeInterval {
        guard let duration else { return 3600 }
        return max(900, duration * 3)
    }

    public func expectedRecord(for item: MediaItem) throws -> StageRecord {
        guard let source = item.audio ?? item.video else { throw ASRError.failed("音声も動画もありません") }
        return StageRecord(title: item.title, stage: .transcribe, asr: ref, input: try FileStamp.of(source))
    }

    public func isComplete(_ item: MediaItem) async -> Bool {
        guard !item.hasDuplicate, let expected = try? expectedRecord(for: item),
              await store.isComplete(output: store.paths.transcript(ref, item.title), expected: expected)
        else { return false }
        // 後処理の入力になる区間ファイルもそろっていること
        return ((try? FileStamp.of(store.paths.segments(ref, item.title)).size) ?? 0) > 0
    }

    /// 保存済みの文字起こしに大量の繰り返しがあれば返す。ファイルは読むだけ
    public func repetition(for item: MediaItem) async -> Repetition? {
        guard let text = try? String(contentsOf: store.paths.transcript(ref, item.title), encoding: .utf8)
        else { return nil }
        return Repetition.detect(in: text)
    }

    /// 前の結果は残っているが、最後の作り直しが失敗した理由
    public func redoError(for item: MediaItem) async -> String? {
        guard await isComplete(item) else { return nil }
        return await store.lastRecord(output: store.paths.transcript(ref, item.title))?.redoError
    }

    public func dismissRedoError(for item: MediaItem) async throws {
        try await store.clearRedoFailure(output: store.paths.transcript(ref, item.title))
    }

    /// 完了済みで作り直しでなければ false
    public func process(_ item: MediaItem, redo: Bool = false,
                        log: @escaping @Sendable (String) -> Void) async throws -> Bool {
        let complete = await isComplete(item)
        if complete && !redo { return false }
        if item.hasDuplicate { throw ASRError.failed("同じタイトルの音声か動画が複数あります") }
        var record = try expectedRecord(for: item)
        let output = store.paths.transcript(ref, item.title)
        let started = Date()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("stt-gui-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }

        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let source = (item.audio ?? item.video)!
            let limit = Self.timeout(forDuration: try await audio.duration(of: source))
            var input = source
            if item.audio == nil {
                input = work.appendingPathComponent("audio.m4a")
                log("動画から音声を取り出します: \(item.title)")
                try await audio.extractAudio(from: source, to: input, timeout: limit)
            }
            let transcript = try await engine.transcribe(
                audio: input, model: model, workDirectory: work, timeout: limit, log: log)
            try Task.checkCancellation()
            try OutputStore.writeAtomically(JSONEncoder().encode(transcript), to: store.paths.segments(ref, item.title))
            try OutputStore.writeAtomically(Data((transcript.text + "\n").utf8), to: output)
            record.seconds = Date().timeIntervalSince(started)
            try await store.record(record, output: output)
            if let found = Repetition.detect(in: transcript.text) {
                log("要確認: \(item.title) の文字起こしで「\(found.phrase)」が\(found.count)回続いています")
            }
            return true
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if complete {
                try? await store.noteRedoFailure(output: output, message: error.localizedDescription)
                throw error
            }
            record.state = .failed
            record.error = error.localizedDescription
            record.seconds = Date().timeIntervalSince(started)
            try? await store.record(record, output: output)
            throw error
        }
    }
}
