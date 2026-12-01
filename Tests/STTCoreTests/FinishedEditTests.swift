import Foundation
import Testing
@testable import STTCore

@Suite struct FinishedEditTests {
    @Test func 本文がなければ理由を返す() throws {
        let dir = try makeTempDir()
        let file = dir.appendingPathComponent("a.txt")
        #expect(ResultText.read(nil, notUsed: "使わない", notYet: "まだ") == .missing("使わない"))
        #expect(ResultText.read(file, notUsed: "使わない", notYet: "まだ") == .missing("まだ"))

        try Data("本文".utf8).write(to: file)
        #expect(ResultText.read(file, notUsed: "使わない", notYet: "まだ") == .text("本文"))
        #expect(ResultText.read(file, notUsed: "", notYet: "").text == "本文")
    }

    @Test func 読めない本文は理由を返す() throws {
        let dir = try makeTempDir()
        let broken = dir.appendingPathComponent("b.txt")
        try Data([0xFF, 0xFE, 0xFF]).write(to: broken)
        guard case .missing(let reason) = ResultText.read(broken, notUsed: "", notYet: "") else {
            Issue.record("UTF-8でない本文を読めたことになった")
            return
        }
        #expect(reason.contains("UTF-8"))
        // フォルダはファイルとして読めない
        guard case .missing = ResultText.read(dir, notUsed: "", notYet: "") else {
            Issue.record("フォルダを読めたことになった")
            return
        }
    }

    @Test func チェックした行だけを例にする() {
        let term = EditChange(kind: .term, before: "ミトコンドリ", after: "ミトコンドリア", reason: nil)
        let comma = EditChange(kind: .punctuation, before: "秘訣ミト", after: "秘訣。ミト", reason: nil)
        let breakOnly = EditChange(kind: nil, before: "a", after: "a\n", reason: "改行だけ")
        let all = [term, comma, breakOnly]
        #expect(FinishedEdit.learnableRows(all) == [0, 1])

        let date = Date(timeIntervalSince1970: 0)
        // 学ばない行にチェックが入っていても例にしない
        let examples = FinishedEdit.examples(all, checked: [0, 2], title: "001_a", folder: "/in", date: date)
        #expect(examples.map(\.kind) == [.term])
        #expect(examples.first?.before == "ミトコンドリ")
        #expect(examples.first?.title == "001_a")
        #expect(examples.first?.folder == "/in")
        #expect(examples.first?.date == date)
        #expect(FinishedEdit.examples(all, checked: [], title: "t", folder: "/in", date: date).isEmpty)
    }

    @Test func 中身が同じでも文脈の違う直しは行ごとに選ぶ() {
        let first = EditChange(kind: .punctuation, before: "秘訣ミト", after: "秘訣、ミト", reason: nil)
        let second = EditChange(kind: .punctuation, before: "会議資料", after: "会議、資料", reason: nil)
        let examples = FinishedEdit.examples([first, second], checked: [1], title: "t", folder: "/in", date: Date())
        #expect(examples.map(\.before) == ["会議資料"])
    }

    @Test func まったく同じ直しが2行あっても行ごとに選ぶ() {
        let change = EditChange(kind: .punctuation, before: "秘訣ミト", after: "秘訣、ミト", reason: nil)
        let examples = FinishedEdit.examples([change, change], checked: [0], title: "t", folder: "/in", date: Date())
        #expect(examples.count == 1)
    }

    @Test func 編集を始めた後の変化を見つける() throws {
        let dir = try makeTempDir()
        let file = dir.appendingPathComponent("完成品.txt")
        // なかったファイル
        #expect(!FinishedEdit.hasChanged(file, since: nil))
        try Data("元".utf8).write(to: file)
        #expect(FinishedEdit.hasChanged(file, since: nil))

        let original = Data("元".utf8)
        #expect(!FinishedEdit.hasChanged(file, since: original))
        try Data("ほかで直した".utf8).write(to: file)
        #expect(FinishedEdit.hasChanged(file, since: original))
        try FileManager.default.removeItem(at: file)
        #expect(FinishedEdit.hasChanged(file, since: original))
    }

    @Test func 前に保存した版で確認済みの直しは初めにチェックしない() {
        // 二つの直しの前後の文字が重ならないよう、間を長くする
        let ai = "これは器間です。今日は心臓の働きについて長く説明していきます。次の文です。"
        let saved = ai.replacingOccurrences(of: "器間", with: "器官")
        let edited = saved.replacingOccurrences(of: "次の文です。", with: "次の文、です。")
        let changes = LearningExtractor.changes(ai: ai, edited: edited)
        #expect(changes.map(\.kind) == [.term, .punctuation])
        #expect(FinishedEdit.learnableRows(changes) == [0, 1])
        #expect(FinishedEdit.initiallyChecked(changes, ai: ai, saved: saved) == [1])
        // 保存した版がなければ、学べる行はすべてチェックする
        #expect(FinishedEdit.initiallyChecked(changes, ai: ai, saved: nil) == [0, 1])
        // 前の保存と前後の文字が違えば、同じ直しとはみなさない
        let otherSaved = saved.replacingOccurrences(of: "これは", with: "それは")
        #expect(FinishedEdit.initiallyChecked(changes, ai: ai, saved: otherSaved) == [0, 1])
    }
}
