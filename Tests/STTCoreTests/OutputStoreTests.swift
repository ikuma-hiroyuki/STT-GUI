import Foundation
import Testing
@testable import STTCore

private let asr = ModelRef(engine: "qwen", model: "Q")
private let codex = ModelRef(engine: "codex", model: "gpt")
private let claude = ModelRef(engine: "claude", model: "sonnet")

private func record(_ stage: Stage = .transcribe, asr model: ModelRef = asr, structurer: ModelRef? = nil,
                    size: Int64 = 10, state: RecordState = .done, ocr: OCRState? = nil) -> StageRecord {
    StageRecord(title: "001_a", stage: stage, asr: model, structurer: structurer,
                input: FileStamp(size: size, modified: 100), state: state, seconds: 1, ocr: ocr)
}

@Suite struct OutputStoreTests {
    private func makeStore() throws -> (OutputStore, URL) {
        let root = try makeTempDir()
        return (try OutputStore(root: root), root)
    }

    private func write(_ url: URL, _ text: String = "本文") throws {
        try OutputStore.writeAtomically(Data(text.utf8), to: url)
    }

    @Test func 記録と出力がそろえば完了() async throws {
        let (store, _) = try makeStore()
        let output = store.paths.transcript(asr, "001_a")
        try write(output)
        #expect(await store.isComplete(output: output, expected: record()) == false)
        try await store.record(record(), output: output)
        var other = record()
        other.seconds = 99
        #expect(await store.isComplete(output: output, expected: other))
    }

    /// エフォートと作り直しの失敗の項目がない、以前の版が書いた manifest
    @Test func 旧形式の記録は読めて完了のまま() async throws {
        let root = try makeTempDir()
        let paths = OutputPaths(root: root)
        let outputs = [paths.transcript(asr, "001_a"), paths.proofread(asr, codex, "001_a"),
                       paths.structured(asr, codex, claude, "001_a")]
        for output in outputs { try write(output) }
        let manifest = #"""
        {
          "文字起こし/qwen_Q/001_a.txt": {"asr":{"engine":"qwen","model":"Q"},"input":{"modified":100,"size":10},"seconds":1,"stage":"transcribe","state":"done","title":"001_a"},
          "校正/qwen_Q/codex_gpt/001_a.txt": {"asr":{"engine":"qwen","model":"Q"},"input":{"modified":100,"size":10},"ocr":"used","proofreader":{"engine":"codex","model":"gpt"},"seconds":1,"stage":"proofread","state":"done","title":"001_a"},
          "文章構成/qwen_Q/codex_gpt__claude_sonnet/001_a.txt": {"asr":{"engine":"qwen","model":"Q"},"input":{"modified":100,"size":10},"ocr":"used","proofreader":{"engine":"codex","model":"gpt"},"seconds":1,"stage":"structure","state":"done","structurer":{"engine":"claude","model":"sonnet"},"title":"001_a"}
        }
        """#
        try write(paths.manifest, manifest)
        let store = try OutputStore(root: root)
        let stages: [(Stage, ModelRef?, ModelRef?)] = [(.transcribe, nil, nil), (.proofread, codex, nil),
                                                       (.structure, codex, claude)]
        for (output, (stage, proofreader, structurer)) in zip(outputs, stages) {
            let last = await store.lastRecord(output: output)
            #expect(last != nil)
            #expect(last?.effort == nil && last?.redoError == nil)
            let expected = StageRecord(title: "001_a", stage: stage, asr: asr, proofreader: proofreader,
                                       structurer: structurer, input: FileStamp(size: 10, modified: 100), effort: "high")
            #expect(await store.matches(output: output, expected: expected))
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: paths.work.path)
        #expect(!files.contains { $0.hasPrefix("manifest.json.broken") })
    }

    @Test func モデルを切り替えると未完了() async throws {
        let (store, _) = try makeStore()
        let output = store.paths.transcript(asr, "001_a")
        try write(output)
        try await store.record(record(), output: output)
        #expect(await store.isComplete(output: output, expected: record(asr: ModelRef(engine: "qwen", model: "R"))) == false)
    }

    @Test func 元ファイルが変わると未完了() async throws {
        let (store, _) = try makeStore()
        let output = store.paths.transcript(asr, "001_a")
        try write(output)
        try await store.record(record(), output: output)
        #expect(await store.isComplete(output: output, expected: record(size: 11)) == false)
    }

    @Test func 空の出力と消えた出力は未完了() async throws {
        let (store, _) = try makeStore()
        let output = store.paths.transcript(asr, "001_a")
        try write(output, "")
        try await store.record(record(), output: output)
        #expect(await store.isComplete(output: output, expected: record()) == false)
        try FileManager.default.removeItem(at: output)
        #expect(await store.isComplete(output: output, expected: record()) == false)
    }

    @Test func 失敗の記録とOCR失敗の記録は未完了() async throws {
        let (store, _) = try makeStore()
        let output = store.paths.transcript(asr, "001_a")
        try write(output)
        try await store.record(record(state: .failed), output: output)
        #expect(await store.isComplete(output: output, expected: record()) == false)
        try await store.record(record(ocr: .failed), output: output)
        #expect(await store.isComplete(output: output, expected: record()) == false)
        try await store.record(record(ocr: .used), output: output)
        #expect(await store.isComplete(output: output, expected: record()))
    }

    @Test func CLIを切り替えると後処理は未完了() async throws {
        let (store, _) = try makeStore()
        let output = store.paths.structured(asr, nil, claude, "001_a")
        try write(output)
        try await store.record(record(.structure, structurer: claude), output: output)
        #expect(await store.isComplete(output: output, expected: record(.structure, structurer: codex)) == false)
    }

    @Test func 再読み込みしても記録が残る() async throws {
        let (store, root) = try makeStore()
        let output = store.paths.transcript(asr, "001_a")
        try write(output)
        try await store.record(record(), output: output)
        let reopened = try OutputStore(root: root)
        #expect(await reopened.isComplete(output: output, expected: record()))
        #expect(await reopened.lastRecord(output: output)?.title == "001_a")
    }

    @Test func 壊れたマニフェストは退避して続ける() async throws {
        let root = try makeTempDir()
        let work = root.appendingPathComponent("中間ファイル")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try touch(work, "manifest.json", "{broken")
        let store = try OutputStore(root: root)
        #expect(await store.lastRecord(output: store.paths.transcript(asr, "001_a")) == nil)
        // 出力先に選んだだけでは、既存のファイルに触らない
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path) == ["manifest.json"])
        try await store.record(record(), output: store.paths.transcript(asr, "001_a"))
        let names = try FileManager.default.contentsOfDirectory(atPath: work.path)
        let backup = try #require(names.first { $0.hasPrefix("manifest.json.broken-") })
        #expect(try String(contentsOf: work.appendingPathComponent(backup), encoding: .utf8) == "{broken")
    }

    @Test func 出力パスが設計書どおり() throws {
        let paths = OutputPaths(root: URL(fileURLWithPath: "/o"))
        func rel(_ url: URL) -> String { String(url.path.dropFirst(3)) }
        #expect(rel(paths.transcript(asr, "001_a")) == "中間ファイル/文字起こし/qwen_Q/001_a.txt")
        #expect(rel(paths.segments(asr, "001_a")) == "中間ファイル/文字起こし/qwen_Q/001_a.segments.json")
        #expect(rel(paths.ocr("001_a")) == "中間ファイル/OCR/001_a.json")
        #expect(rel(paths.proofread(asr, codex, "001_a")) == "中間ファイル/校正/qwen_Q/codex_gpt/001_a.txt")
        #expect(rel(paths.proofreadSegments(asr, codex, "001_a")) == "中間ファイル/校正/qwen_Q/codex_gpt/001_a.segments.json")
        #expect(rel(paths.correctionTable(asr, codex)) == "中間ファイル/校正/qwen_Q/codex_gpt/対応表.tsv")
        #expect(rel(paths.structured(asr, codex, claude, "001_a")) == "中間ファイル/文章構成/qwen_Q/codex_gpt__claude_sonnet/001_a.txt")
        #expect(rel(paths.structured(asr, nil, claude, "001_a")) == "中間ファイル/文章構成/qwen_Q/校正なし__claude_sonnet/001_a.txt")
        #expect(rel(paths.manifest) == "中間ファイル/manifest.json")
        #expect(rel(paths.logs) == "中間ファイル/ログ")
        #expect(rel(paths.finished("001_a")) == "完成品/001_a.txt")
    }

    @Test func 記録のキーは中間ファイルからの相対パス() async throws {
        let (store, _) = try makeStore()
        let output = store.paths.transcript(asr, "001_a")
        try write(output)
        try await store.record(record(), output: output)
        let saved = try JSONDecoder().decode([String: StageRecord].self, from: Data(contentsOf: store.paths.manifest))
        #expect(Array(saved.keys) == ["文字起こし/qwen_Q/001_a.txt"])
    }

    // MARK: - 完成品の写しと人の直し

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func setModified(_ url: URL, _ seconds: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)],
                                              ofItemAtPath: url.path)
    }

    /// 写した版がない古い出力先。published.json と元のファイルと完成品だけがある
    private func makeLegacy(source sourceText: String = "AIの本文", finished finishedText: String = "AIの本文",
                            sourceModified: Double = 1000, finishedModified: Double = 1000) throws -> (OutputStore, URL) {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, sourceText)
        try write(store.paths.finished("001_a"), finishedText)
        try write(store.paths.published, #"{"001_a": "校正/qwen_Q/codex_gpt/001_a.txt"}"#)
        try setModified(source, sourceModified)
        try setModified(store.paths.finished("001_a"), finishedModified)
        return (store, source)
    }

    @Test func 写しの置き場所() throws {
        let paths = OutputPaths(root: URL(fileURLWithPath: "/o"))
        func rel(_ url: URL) -> String { String(url.path.dropFirst(3)) }
        #expect(rel(paths.publishedCopy("001_a")) == "中間ファイル/写した版/001_a.txt")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        #expect(rel(paths.handEditBackup("001_a", at: date)) == "中間ファイル/人の直し/001_a_\(formatter.string(from: date)).txt")
    }

    @Test func 写すと写した版も書く() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        #expect(try read(store.paths.publishedCopy("001_a")) == "AIの本文")
        #expect(try read(store.paths.finished("001_a")) == "AIの本文")
        #expect(await store.isHandEdited(title: "001_a") == false)
        #expect(await store.publishedSource(title: "001_a")?.standardizedFileURL.path == source.standardizedFileURL.path)
    }

    @Test func 完成品を直すと人の直しになる() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        try await store.saveFinished(title: "001_a", text: "人が直した本文")
        #expect(await store.isHandEdited(title: "001_a"))
        #expect(await store.aiVersion(title: "001_a") == "AIの本文")
        #expect(try read(store.paths.finished("001_a")) == "人が直した本文")
        #expect(await store.savedCopy(title: "001_a") == "人が直した本文")
    }

    /// 合成した濁点と1文字の濁点は String では同じとみなされるが、人の直しとして扱う
    @Test func 見た目が同じでも中身が違えば人の直し() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "が")
        try await store.publish(title: "001_a", from: source, force: false)
        try await store.saveFinished(title: "001_a", text: "か\u{3099}")
        #expect(await store.isHandEdited(title: "001_a"))
    }

    @Test func 人の直しを上書きする前に写す() async throws {
        let (store, _) = try makeStore()
        let first = store.paths.proofread(asr, codex, "001_a")
        let second = store.paths.structured(asr, codex, claude, "001_a")
        try write(first, "AIの本文")
        try write(second, "新しいAIの本文")
        try await store.publish(title: "001_a", from: first, force: false)
        try await store.saveFinished(title: "001_a", text: "人が直した本文")
        let backup = try #require(try await store.publish(title: "001_a", from: second, force: true))
        #expect(try read(backup) == "人が直した本文")
        #expect(backup.deletingLastPathComponent().lastPathComponent == "人の直し")
        #expect(try read(store.paths.finished("001_a")) == "新しいAIの本文")
        #expect(await store.isHandEdited(title: "001_a") == false)
        #expect(await store.savedCopy(title: "001_a") == nil)
    }

    @Test func 人の直しでなければ写さない() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        try write(source, "作り直したAIの本文")
        #expect(try await store.publish(title: "001_a", from: source, force: true) == nil)
        #expect(FileManager.default.fileExists(atPath: store.paths.work.appendingPathComponent("人の直し").path) == false)
        #expect(try read(store.paths.finished("001_a")) == "作り直したAIの本文")
        #expect(try read(store.paths.publishedCopy("001_a")) == "作り直したAIの本文")
    }

    @Test func 同じ秒に続けて写しても上書きしない() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        try await store.saveFinished(title: "001_a", text: "1回目の直し")
        let first = try #require(try await store.publish(title: "001_a", from: source, force: true))
        try await store.saveFinished(title: "001_a", text: "2回目の直し")
        let second = try #require(try await store.publish(title: "001_a", from: source, force: true))
        #expect(first != second)
        #expect(try read(first) == "1回目の直し")
        #expect(try read(second) == "2回目の直し")
    }

    @Test func 写した版がない古い出力先は元のファイルを使う() async throws {
        let (store, source) = try makeLegacy()
        #expect(await store.aiVersion(title: "001_a") == "AIの本文")
        #expect(await store.isHandEdited(title: "001_a") == false)
        #expect(await store.publishedSource(title: "001_a")?.standardizedFileURL.path == source.standardizedFileURL.path)
        // 写した版は勝手に作らない
        #expect(FileManager.default.fileExists(atPath: store.paths.publishedCopy("001_a").path) == false)
    }

    @Test func 元のファイルが完成品より新しければAIの版は分からない() async throws {
        let (store, _) = try makeLegacy(source: "書き換わったAIの本文", sourceModified: 2000, finishedModified: 1000)
        #expect(await store.aiVersion(title: "001_a") == nil)
        #expect(await store.isHandEdited(title: "001_a") == false)
    }

    @Test func 完成品がないか記録が読めなければAIの版は分からない() async throws {
        let (store, _) = try makeLegacy()
        try write(store.paths.published, "{broken")
        #expect(await store.aiVersion(title: "001_a") == nil)
        #expect(await store.publishedSource(title: "001_a") == nil)
        let (other, _) = try makeLegacy()
        try FileManager.default.removeItem(at: other.paths.finished("001_a"))
        #expect(await other.aiVersion(title: "001_a") == nil)
    }

    @Test func 写した版がない項目は書き換え前に確定する() async throws {
        let (store, _) = try makeLegacy(finished: "人が直した本文", sourceModified: 1000, finishedModified: 1500)
        try await store.captureBaseline(title: "001_a")
        #expect(try read(store.paths.publishedCopy("001_a")) == "AIの本文")
        #expect(await store.isHandEdited(title: "001_a"))
        // 元のファイルが書き換わっても、確定した写した版は変えない
        try write(store.paths.proofread(asr, codex, "001_a"), "書き換わったAIの本文")
        try await store.captureBaseline(title: "001_a")
        #expect(try read(store.paths.publishedCopy("001_a")) == "AIの本文")
        #expect(await store.aiVersion(title: "001_a") == "AIの本文")

        let (newer, _) = try makeLegacy(sourceModified: 2000, finishedModified: 1000)
        try await newer.captureBaseline(title: "001_a")
        #expect(FileManager.default.fileExists(atPath: newer.paths.publishedCopy("001_a").path) == false)
    }

    @Test func AIの版に戻す() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        try await store.saveFinished(title: "001_a", text: "人が直した本文")
        try await store.revertFinished(title: "001_a")
        #expect(await store.isHandEdited(title: "001_a") == false)
        #expect(try read(store.paths.finished("001_a")) == "AIの本文")
        #expect(await store.savedCopy(title: "001_a") == nil)
    }

    @Test func AIの版が分からなければ戻さない() async throws {
        let (store, _) = try makeLegacy(source: "書き換わったAIの本文", finished: "人が直した本文",
                                        sourceModified: 2000, finishedModified: 1000)
        await #expect(throws: (any Error).self) { try await store.revertFinished(title: "001_a") }
        #expect(try read(store.paths.finished("001_a")) == "人が直した本文")
    }

    @Test func 何も作らない公開は人の直しを残す() async throws {
        let (store, _) = try makeStore()
        let first = store.paths.proofread(asr, codex, "001_a")
        let second = store.paths.structured(asr, codex, claude, "001_a")
        try write(first, "AIの本文")
        try write(second, "別のAIの本文")
        try await store.publish(title: "001_a", from: first, force: false)
        try await store.saveFinished(title: "001_a", text: "人が直した本文")
        #expect(try await store.publish(title: "001_a", from: second, force: false) == nil)
        #expect(try read(store.paths.finished("001_a")) == "人が直した本文")
        #expect(await store.isHandEdited(title: "001_a"))
        #expect(await store.publishedSource(title: "001_a")?.standardizedFileURL.path == first.standardizedFileURL.path)
        #expect(try read(store.paths.publishedCopy("001_a")) == "AIの本文")
    }

    @Test func AIの版が分からない完成品は違う中身で上書きしない() async throws {
        let (store, _) = try makeLegacy(source: "書き換わったAIの本文", finished: "人が直したかもしれない本文",
                                        sourceModified: 2000, finishedModified: 1000)
        let published = try read(store.paths.published)
        let other = store.paths.structured(asr, codex, claude, "001_a")
        try write(other, "別のAIの本文")
        #expect(try await store.publish(title: "001_a", from: other, force: false) == nil)
        #expect(try read(store.paths.finished("001_a")) == "人が直したかもしれない本文")
        #expect(try read(store.paths.published) == published)
        #expect(FileManager.default.fileExists(atPath: store.paths.publishedCopy("001_a").path) == false)

        let backup = try #require(try await store.publish(title: "001_a", from: other, force: true))
        #expect(try read(backup) == "人が直したかもしれない本文")
        #expect(try read(store.paths.finished("001_a")) == "別のAIの本文")
        #expect(try read(store.paths.publishedCopy("001_a")) == "別のAIの本文")
    }

    @Test func 完成品が消えても保存した版の直しを写してから消す() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        try await store.saveFinished(title: "001_a", text: "人が直した本文")
        try FileManager.default.removeItem(at: store.paths.finished("001_a"))
        try write(source, "作り直したAIの本文")
        let backup = try #require(try await store.publish(title: "001_a", from: source, force: true))
        #expect(try read(backup) == "人が直した本文")
        #expect(await store.savedCopy(title: "001_a") == nil)
        #expect(try read(store.paths.finished("001_a")) == "作り直したAIの本文")
    }

    @Test func 完成品がAIの版に戻っていても保存した版の直しを写す() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        try await store.saveFinished(title: "001_a", text: "人が直した本文")
        try write(store.paths.finished("001_a"), "AIの本文")
        try write(source, "作り直したAIの本文")
        let backup = try #require(try await store.publish(title: "001_a", from: source, force: true))
        #expect(try read(backup) == "人が直した本文")
    }

    @Test func 保存した版がほかにある本文なら写さない() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        try await store.saveFinished(title: "001_a", text: "AIの本文")
        try write(source, "作り直したAIの本文")
        #expect(try await store.publish(title: "001_a", from: source, force: true) == nil)
        #expect(FileManager.default.fileExists(atPath: store.paths.work.appendingPathComponent("人の直し").path) == false)
        #expect(await store.savedCopy(title: "001_a") == nil)
    }

    @Test func 戻すときも保存した版にしかない直しは写す() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        try await store.saveFinished(title: "001_a", text: "アプリで直した本文")
        try write(store.paths.finished("001_a"), "別のエディタで直した本文")
        try await store.revertFinished(title: "001_a")
        let folder = store.paths.work.appendingPathComponent("人の直し")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        // 今の完成品と、保存した版にしかない直しの両方を写す
        #expect(names.count == 2)
        #expect(Set(try names.map { try read(folder.appendingPathComponent($0)) }) == ["アプリで直した本文", "別のエディタで直した本文"])
        #expect(await store.savedCopy(title: "001_a") == nil)
        #expect(try read(store.paths.finished("001_a")) == "AIの本文")
    }

    @Test func 読めない完成品があれば写さずに失敗する() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        let finished = store.paths.finished("001_a")
        try write(finished, "読めない人の直し")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: finished.path)
        await #expect(throws: (any Error).self) { try await store.publish(title: "001_a", from: source, force: false) }
        await #expect(throws: (any Error).self) { try await store.publish(title: "001_a", from: source, force: true) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: finished.path)
        #expect(try read(finished) == "読めない人の直し")
        #expect(FileManager.default.fileExists(atPath: store.paths.publishedCopy("001_a").path) == false)
    }

    @Test func AIの版が分からなくても同じ中身なら写さず書く() async throws {
        let (store, _) = try makeLegacy(source: "書き換わったAIの本文", finished: "同じ本文",
                                        sourceModified: 2000, finishedModified: 1000)
        let other = store.paths.structured(asr, codex, claude, "001_a")
        try write(other, "同じ本文")
        #expect(try await store.publish(title: "001_a", from: other, force: true) == nil)
        #expect(try read(store.paths.publishedCopy("001_a")) == "同じ本文")
        #expect(await store.publishedSource(title: "001_a")?.standardizedFileURL.path == other.standardizedFileURL.path)
    }

    @Test func 戻す前に今の完成品を写して残す() async throws {
        let (store, _) = try makeStore()
        let source = store.paths.proofread(asr, codex, "001_a")
        try write(source, "AIの本文")
        try await store.publish(title: "001_a", from: source, force: false)
        // アプリの外で直した(保存した版はない)
        try write(store.paths.finished("001_a"), "外で直した本文")
        try await store.revertFinished(title: "001_a")
        let folder = store.paths.work.appendingPathComponent("人の直し")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.count == 1)
        #expect(try read(folder.appendingPathComponent(names[0])) == "外で直した本文")
        #expect(try read(store.paths.finished("001_a")) == "AIの本文")
        // AIの版のままなら写さない
        try await store.revertFinished(title: "001_a")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    }

    @Test func 人の直しの写しの名前は同じ秒でも重ならない() throws {
        let paths = OutputPaths(root: try makeTempDir())
        let first = paths.uniqueHandEditBackup("001_a")
        try write(first, "1回目")
        let second = paths.uniqueHandEditBackup("001_a")
        #expect(first != second)
        #expect(FileManager.default.fileExists(atPath: second.path) == false)
        #expect(second.deletingLastPathComponent() == first.deletingLastPathComponent())
    }

    @Test func 信用できない元のファイルは保存してもAIの版にならない() async throws {
        let (store, _) = try makeLegacy(source: "書き換わったAIの本文", finished: "人が直したかもしれない本文",
                                        sourceModified: 2000, finishedModified: 1000)
        #expect(await store.aiVersion(title: "001_a") == nil)
        // 保存すると完成品のほうが新しくなるが、元のファイルを信じてよいことにはならない
        try await store.saveFinished(title: "001_a", text: "アプリで直した本文")
        #expect(await store.aiVersion(title: "001_a") == nil)
        #expect(await store.isHandEdited(title: "001_a") == false)
        try await store.captureBaseline(title: "001_a")
        #expect(FileManager.default.fileExists(atPath: store.paths.publishedCopy("001_a").path) == false)
        // 後でまた直しても同じ
        try write(store.paths.finished("001_a"), "外でさらに直した本文")
        #expect(await store.aiVersion(title: "001_a") == nil)

        // 上書きの確認をしない公開は、人の直しかもしれない完成品を上書きしない
        let other = store.paths.structured(asr, codex, claude, "001_a")
        try write(other, "別のAIの本文")
        #expect(try await store.publish(title: "001_a", from: other, force: false) == nil)
        #expect(try read(store.paths.finished("001_a")) == "外でさらに直した本文")
        // 上書きするときは写して残し、新しい写した版を信じる
        let backup = try #require(try await store.publish(title: "001_a", from: other, force: true))
        #expect(try read(backup) == "外でさらに直した本文")
        #expect(await store.aiVersion(title: "001_a") == "別のAIの本文")
        #expect(await store.isHandEdited(title: "001_a") == false)
    }

    @Test func AIの版が分かる項目の保存は印を残さない() async throws {
        let (store, _) = try makeLegacy(finished: "AIの本文", sourceModified: 1000, finishedModified: 1000)
        try await store.saveFinished(title: "001_a", text: "人が直した本文")
        #expect(await store.aiVersion(title: "001_a") == "AIの本文")
        #expect(await store.isHandEdited(title: "001_a"))
    }
}
