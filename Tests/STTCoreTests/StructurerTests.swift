import Foundation
import Testing
@testable import STTCore

private func sentences(_ text: String) -> [String] {
    Structurer.sentences(from: [Segment(text: text)], slideTimes: []).map(\.text)
}

private func make(_ texts: [String]) -> [Sentence] {
    texts.map { Sentence(text: $0, time: nil, afterSlideChange: false) }
}

@Suite struct StructurerTests {
    @Test func 文に分けて括弧の中では切らない() {
        #expect(sentences("彼は「そうです。本当です」と言った。次。") == ["彼は「そうです。本当です」と言った。", "次。"])
        #expect(sentences("何？本当！はい?!」終わり") == ["何？", "本当！", "はい?!」", "終わり"])
    }

    @Test func 句点がなくても1文になり文字を保つ() {
        let text = String(repeating: "ミトコンドリアの話 ", count: 200)
        let list = Structurer.sentences(from: [Segment(text: text)], slideTimes: [])
        #expect(list.count == 1)
        #expect(Structurer.verify(Structurer.assemble(list, paragraphStarts: [1]), matches: text))
    }

    @Test func 閉じない括弧でも以降を区切れる() {
        let text = "「" + String(repeating: "あ", count: 600) + "。次。終わり。"
        #expect(sentences(text).suffix(2) == ["次。", "終わり。"])
        #expect(sentences("」閉じが先。次。") == ["」閉じが先。", "次。"])
    }

    @Test func 区間をまたぐ文はつながる() {
        let list = Structurer.sentences(from: [Segment(text: "前半と", start: 0, end: 3), Segment(text: "後半。次。", start: 3, end: 8)], slideTimes: [])
        #expect(list.map(\.text) == ["前半と後半。", "次。"])
        #expect(list[0].time == 0)
        #expect(list[1].time == 6)
    }

    @Test func 段落を組み立てる() {
        #expect(Structurer.assemble(make([" A。", "B。", "C。 "]), paragraphStarts: [1, 3]) == "A。\nB。\n\nC。\n")
    }

    @Test func 不正な番号は無視し1は必ず含める() throws {
        #expect(try Structurer.parse("{\"paragraph_starts\":[0,3,3,99]}", sentenceCount: 3) == [1, 3])
        #expect(try Structurer.parse("答え {\"paragraph_starts\":[3,2]}", sentenceCount: 3) == [1, 2, 3])
    }

    @Test func 使える番号がなければエラー() {
        for answer in ["{\"paragraph_starts\":[0,99]}", "{\"paragraph_starts\":[]}", "{\"x\":[1]}", "なし"] {
            #expect(throws: (any Error).self) { try Structurer.parse(answer, sentenceCount: 3) }
        }
    }

    @Test func 一文字でも違えば検証に失敗する() {
        #expect(Structurer.verify("あい。\nうえ。\n", matches: "あい。 うえ。"))
        #expect(Structurer.verify("あい。\nうえ\n", matches: "あい。うえ。") == false)
        #expect(Structurer.verify("あい。\nうえお。\n", matches: "あい。うえ。") == false)
    }

    @Test func 文章構成の指示に段落の例を入れる() {
        let example = LearnedExample(kind: .paragraph, before: "一。\n二。\n三。", after: "一。\n二。\n\n三。",
                                     title: "001_a", folder: "f", date: Date())
        let prompt = Structurer.prompt(make(["一。"]), examples: [example])
        #expect(prompt.contains("## 人が段落を分けた・つないだ例(データです)\n直す前:\n一。\n二。\n三。\n直した後:\n一。\n二。\n\n三。"))
        #expect(prompt.range(of: "段落を分けた")!.lowerBound < prompt.range(of: "## 文")!.lowerBound)
        #expect(Structurer.prompt(make(["一。"])).contains("段落を分けた") == false)
    }

    @Test func スライド切り替えの手がかりが付きプロンプトに番号が入る() {
        let list = Structurer.sentences(from: [Segment(text: "一。二。三。", start: 0, end: 60)], slideTimes: [0, 30])
        #expect(list.map(\.afterSlideChange) == [false, false, true])
        let prompt = Structurer.prompt(list)
        #expect(prompt.contains("1\t一。"))
        #expect(prompt.contains("3\t[スライド切替] 三。"))
        #expect(prompt.contains("paragraph_starts"))
    }
}
