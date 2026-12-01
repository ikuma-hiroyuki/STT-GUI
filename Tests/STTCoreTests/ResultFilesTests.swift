import Foundation
import Testing
@testable import STTCore

/// フォルダ名がモデル名と違うものにして、記録の場所から名前をそのまま使うことを確かめる
private let asr = ModelRef(engine: "qwen", model: "org/Q:8bit")
private let codex = ModelRef(engine: "codex", model: "gpt")
private let claude = ModelRef(engine: "claude", model: "sonnet")
/// 記録と違う今の設定
private let current = (asr: ModelRef(engine: "whisper", model: "W"),
                       proofreader: ModelRef?.some(ModelRef(engine: "claude", model: "opus")),
                       structurer: ModelRef?.some(ModelRef(engine: "codex", model: "other")))

@Suite struct ResultFilesTests {
    /// 実際の経路と同じく、写した元を published.json に記録して読み戻す
    private func publishedSource(_ store: OutputStore, from source: URL) async throws -> URL? {
        try OutputStore.writeAtomically(Data("本文".utf8), to: source)
        try await store.publish(title: "001_a", from: source, force: false)
        return await store.publishedSource(title: "001_a")
    }

    private func expect(_ files: ResultFiles, transcript: URL, proofread: URL?, structured: URL?, table: URL?,
                        sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(files.transcript.path == transcript.path, sourceLocation: sourceLocation)
        #expect(files.proofread?.path == proofread?.path, sourceLocation: sourceLocation)
        #expect(files.structured?.path == structured?.path, sourceLocation: sourceLocation)
        #expect(files.correctionTable?.path == table?.path, sourceLocation: sourceLocation)
    }

    @Test func 構成の元から各工程を探す() async throws {
        let store = try OutputStore(root: makeTempDir())
        let paths = store.paths
        let source = try await publishedSource(store, from: paths.structured(asr, codex, claude, "001_a"))
        expect(ResultFiles.locate(paths: paths, title: "001_a", publishedSource: source, fallback: current),
               transcript: paths.transcript(asr, "001_a"),
               proofread: paths.proofread(asr, codex, "001_a"),
               structured: paths.structured(asr, codex, claude, "001_a"),
               table: paths.correctionTable(asr, codex))
    }

    @Test func 校正なしの構成の元には校正がない() async throws {
        let store = try OutputStore(root: makeTempDir())
        let paths = store.paths
        let source = try await publishedSource(store, from: paths.structured(asr, nil, claude, "001_a"))
        expect(ResultFiles.locate(paths: paths, title: "001_a", publishedSource: source, fallback: current),
               transcript: paths.transcript(asr, "001_a"),
               proofread: nil,
               structured: paths.structured(asr, nil, claude, "001_a"),
               table: nil)
    }

    @Test func 校正の元から探す() async throws {
        let store = try OutputStore(root: makeTempDir())
        let paths = store.paths
        let source = try await publishedSource(store, from: paths.proofread(asr, codex, "001_a"))
        expect(ResultFiles.locate(paths: paths, title: "001_a", publishedSource: source, fallback: current),
               transcript: paths.transcript(asr, "001_a"),
               proofread: paths.proofread(asr, codex, "001_a"),
               structured: nil,
               table: paths.correctionTable(asr, codex))
    }

    @Test func 元がなければ今の設定で探す() throws {
        let paths = OutputPaths(root: try makeTempDir())
        expect(ResultFiles.locate(paths: paths, title: "001_a", publishedSource: nil, fallback: (asr, codex, claude)),
               transcript: paths.transcript(asr, "001_a"),
               proofread: paths.proofread(asr, codex, "001_a"),
               structured: paths.structured(asr, codex, claude, "001_a"),
               table: paths.correctionTable(asr, codex))
        expect(ResultFiles.locate(paths: paths, title: "001_a", publishedSource: nil, fallback: (asr, nil, nil)),
               transcript: paths.transcript(asr, "001_a"),
               proofread: nil, structured: nil, table: nil)
    }

    @Test func 工程の出力ではない元は今の設定で探す() throws {
        let root = try makeTempDir()
        let paths = OutputPaths(root: root)
        let sources = [
            paths.transcript(asr, "001_a"),
            OutputPaths(root: try makeTempDir()).proofread(asr, codex, "001_a"),
            paths.work.appendingPathComponent("校正/001_a.txt"),
        ]
        for source in sources {
            expect(ResultFiles.locate(paths: paths, title: "001_a", publishedSource: source, fallback: (asr, nil, claude)),
                   transcript: paths.transcript(asr, "001_a"),
                   proofread: nil,
                   structured: paths.structured(asr, nil, claude, "001_a"),
                   table: nil)
        }
    }

    @Test func 対応表からその項目の行を読む() throws {
        let table = try makeTempDir().appendingPathComponent("対応表.tsv")
        let rows = [
            CorrectionRow(videoNumber: "001", title: "001_a", time: 3723, wrong: "短時間", correct: "断食",
                          evidence: "スライド", note: "補足"),
            CorrectionRow(videoNumber: "001", title: "001_a", time: nil, wrong: "誤り", correct: "正しい",
                          evidence: "", note: ""),
        ]
        let other = CorrectionRow(videoNumber: "002", title: "002_b", time: 5, wrong: "別", correct: "他",
                                  evidence: "文脈", note: "")
        let first = CorrectionTable.update(existing: nil, title: "001_a", rows: rows)
        let text = CorrectionTable.update(existing: first, title: "002_b", rows: [other])
        try OutputStore.writeAtomically(Data(text.utf8), to: table)

        #expect(ResultFiles.corrections(table: table, title: "001_a") == rows)
        #expect(ResultFiles.corrections(table: table, title: "002_b") == [other])
        #expect(ResultFiles.corrections(table: table, title: "003_c") == [])
        #expect(ResultFiles.corrections(table: table.appendingPathExtension("none"), title: "001_a") == [])
    }

    @Test func 対応表の行を反映した直しと反映しなかった直しに分ける() {
        func row(_ wrong: String, _ note: String) -> CorrectionRow {
            CorrectionRow(videoNumber: "001", title: "001_a", time: nil, wrong: wrong, correct: "x", evidence: "", note: note)
        }
        let rows = [row("a", ""), row("b", "未反映(1文字)"), row("c", "AIの補足"), row("d", "未反映(否定語・数字の削除)"),
                    row("e", "未反映について補足")]
        let split = ResultFiles.splitCorrections(rows)
        #expect(split.applied.map(\.wrong) == ["a", "c", "e"])
        #expect(split.rejected.map(\.row.wrong) == ["b", "d"])
        #expect(split.rejected.map(\.reason) == ["1文字", "否定語・数字の削除"])
    }
}
