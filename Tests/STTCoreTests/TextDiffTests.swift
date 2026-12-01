import Testing
@testable import STTCore

@Suite struct TextDiffTests {
    @Test func 句点と改行の削除をひとまとまりにする() {
        let hunks = TextDiff.hunks(from: "増やし方は。\n有酸素", to: "増やし方は有酸素")
        #expect(hunks == [DiffHunk(removed: "。\n", inserted: "", start: 5, end: 7)])
    }
    @Test func 一文字以上離れた違いは別のまとまり() {
        #expect(TextDiff.hunks(from: "高酸化と好酸化", to: "抗酸化と抗酸化").count == 2)
    }
    @Test func 表示用の断片は元に戻せる() {
        let pieces = TextDiff.pieces(from: "秘訣ミト", to: "秘訣。ミト")
        #expect(pieces == [DiffPiece(text: "秘訣", kind: .same), DiffPiece(text: "。", kind: .inserted),
                           DiffPiece(text: "ミト", kind: .same)])
        #expect(pieces.filter { $0.kind != .inserted }.map(\.text).joined() == "秘訣ミト")
    }
    @Test func 同じなら空() { #expect(TextDiff.hunks(from: "あ", to: "あ").isEmpty) }
}
