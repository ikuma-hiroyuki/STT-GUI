import Foundation
import Testing
@testable import STTCore

@Suite struct LearningExtractorTests {
    @Test func 例の句点の削除は句読点() {
        let c = LearningExtractor.changes(ai: "最も効果的な増やし方は。\n有酸素運動を行うことです。",
                                          edited: "最も効果的な増やし方は有酸素運動を行うことです。")
        #expect(c.map(\.kind) == [.punctuation])
        #expect(c[0].before == "最も効果的な増やし方は。有酸素運動を行うことです。")
        #expect(c[0].after == "最も効果的な増やし方は有酸素運動を行うことです。")
    }
    @Test func 句点を足すのも句読点() {
        #expect(LearningExtractor.changes(ai: "秘訣ミトコンドリア", edited: "秘訣。\nミトコンドリア").map(\.kind) == [.punctuation])
    }
    @Test func 短い削除はつなぎの言葉() {
        #expect(LearningExtractor.changes(ai: "それはえー、有酸素", edited: "それは有酸素").map(\.kind) == [.filler])
    }
    @Test func 漢字の置き換えは用語() {
        #expect(LearningExtractor.changes(ai: "適度な短時間も", edited: "適度な断食も").map(\.kind) == [.term])
    }
    @Test func ひらがなだけの置き換えと長い書き換えは学ばない() {
        #expect(LearningExtractor.changes(ai: "大事なんですね。", edited: "大事です。").map(\.kind) == [nil])
        let long = String(repeating: "漢", count: 40)
        #expect(LearningExtractor.changes(ai: long, edited: "字").map(\.kind) == [nil])
    }
    @Test func 空行の追加は段落で改行だけは学ばない() {
        #expect(LearningExtractor.changes(ai: "A。\nB。\n", edited: "A。\n\nB。\n").map(\.kind) == [.paragraph])
        #expect(LearningExtractor.changes(ai: "A。\nB。\n", edited: "A。B。\n").map(\.kind) == [nil])
    }
    @Test func 段落の例は前後の行を改行のまま並べる() {
        let c = LearningExtractor.changes(ai: "A。\nB。\n", edited: "A。\n\nB。\n")
        #expect(c[0].before == "A。\nB。")
        #expect(c[0].after == "A。\n\nB。")
    }
    @Test func 段落の例は区切りの前後の文だけを取る() {
        // 校正だけの出力は全文が1行になる
        let ai = "一文目です。二文目です。三文目です。四文目です。"
        let edited = "一文目です。二文目です。\n\n三文目です。四文目です。"
        let c = LearningExtractor.changes(ai: ai, edited: edited)
        #expect(c.map(\.kind) == [.paragraph])
        #expect(c[0].before == "二文目です。三文目です。")
        #expect(c[0].after == "二文目です。\n\n三文目です。")
        // 閉じかぎの後の区切りでも、前の文を取る
        let quoted = LearningExtractor.changes(ai: "前置き。「引用です。」続き。", edited: "前置き。「引用です。」\n\n続き。")
        #expect(quoted.first?.before == "「引用です。」続き。")
    }

    @Test func 段落の前後の文が長ければ学ばない() {
        let long = String(repeating: "長", count: 101) + "。"
        let c = LearningExtractor.changes(ai: "短い。" + long, edited: "短い。\n\n" + long)
        #expect(c.map(\.kind) == [nil])
        #expect(c.first?.reason != nil)
        let fits = String(repeating: "長", count: 99) + "。"
        #expect(LearningExtractor.changes(ai: "短い。" + fits, edited: "短い。\n\n" + fits).map(\.kind) == [.paragraph])
    }

    @Test func 全文の書き換えでも落ちない() {
        // 全文で差分を取るので、大きすぎると遅い。落ちないことだけを確かめる
        let ai = String(repeating: "あいうえお。\n", count: 300)
        let edited = String(repeating: "かきくけこ。\n", count: 300)
        _ = LearningExtractor.changes(ai: ai, edited: edited)
    }
    @Test func 学ぶものだけを例にする() {
        let c = [EditChange(kind: .term, before: "a", after: "b", reason: nil),
                 EditChange(kind: nil, before: "c", after: "d", reason: "言い回しの変更")]
        let e = LearningExtractor.examples(c, title: "002_x", folder: "/f", date: Date(timeIntervalSince1970: 0))
        #expect(e.count == 1 && e[0].enabled && e[0].kind == .term && e[0].title == "002_x")
    }
    @Test func 否定語や数字の削除は学ばない() {
        #expect(LearningExtractor.changes(ai: "効果はない", edited: "効果は").map(\.kind) == [nil])
        #expect(LearningExtractor.changes(ai: "3回", edited: "回").map(\.kind) == [nil])
        #expect(LearningExtractor.changes(ai: "効果はなく、", edited: "効果は、").map(\.kind) == [nil])
        #expect(LearningExtractor.changes(ai: "不可能", edited: "可能").map(\.kind) == [nil])
    }
    @Test func 否定語が削除の境界をまたぐ直しや数字がつながる直しは学ばない() {
        #expect(LearningExtractor.changes(ai: "それはできませんでした", edited: "それはできました").map(\.kind) == [nil])
        // 句点の直しは別の直しとして学び、「ませ」が消える削除は学ばない
        #expect(LearningExtractor.changes(ai: "それはでき、ませんでした", edited: "それはでき。ました").map(\.kind)
            == [.punctuation, nil])
        #expect(LearningExtractor.changes(ai: "参加は2えー3人", edited: "参加は23人").map(\.kind) == [nil])
        #expect(LearningExtractor.changes(ai: "それはえー、有酸素", edited: "それは有酸素").map(\.kind) == [.filler])
    }
    @Test func 意味の変わる削除を見分ける() {
        #expect(DeletionGuard.changesMeaning(before: "できませんでした", after: "できました"))
        #expect(DeletionGuard.changesMeaning(before: "でき、ませんでした", after: "でき。ました"))
        #expect(DeletionGuard.changesMeaning(before: "2えー3人", after: "23人"))
        #expect(!DeletionGuard.changesMeaning(before: "はえー、有", after: "は有"))
        #expect(!DeletionGuard.changesMeaning(before: "紹介しますえっと一つ目", after: "紹介します。一つ目"))
        #expect(!DeletionGuard.changesMeaning(before: "食事ですうーん、タンパク質", after: "食事です。タンパク質"))
    }
    @Test func 数字や否定の置き換えは用語にしない() {
        #expect(LearningExtractor.changes(ai: "毎日3回", edited: "毎日5回").map(\.kind) == [nil])
        #expect(LearningExtractor.changes(ai: "設定が無効", edited: "設定が有効").map(\.kind) == [nil])
    }
    @Test func 同じ文で近い直し2件は学ばない() {
        #expect(LearningExtractor.changes(ai: "高酸化と好酸化", edited: "抗酸化と抗酸化").map(\.kind) == [nil])
    }
    @Test func 離れた用語の直し2件は学ぶ() {
        let c = LearningExtractor.changes(ai: "高酸化の食品を毎日たくさん食べると好酸化",
                                          edited: "抗酸化の食品を毎日たくさん食べると抗酸化")
        #expect(c.map(\.kind) == [.term, .term])
    }
    @Test func 文が違えば近くても別に学ぶ() {
        let c = LearningExtractor.changes(ai: "高酸化。好酸化", edited: "抗酸化。抗酸化")
        #expect(c.map(\.kind) == [.term, .term])
    }
    @Test func 行をまたいでも位置と前後の文字は正しい() {
        let c = LearningExtractor.changes(ai: "高酸化の話。\n適度な短時間も", edited: "抗酸化の話。\n適度な断食も")
        #expect(c.map(\.kind) == [.term, .term])
        #expect(c[1].before == "高酸化の話。適度な短時間も")
        #expect(c[1].after == "高酸化の話。適度な断食も")
    }
    @Test func 改行を動かしただけなら学ばない() {
        let a = "最も効果的な増やし方は\n有酸素運動を行うことです。"
        let b = "最も効果的な増やし方は有酸素\n運動を行うことです。"
        #expect(LearningExtractor.changes(ai: a, edited: b).map(\.kind) == [nil, nil])
        #expect(LearningExtractor.changes(ai: b, edited: a).map(\.kind) == [nil, nil])
        #expect(LearningExtractor.changes(ai: "最も効果的な増やし方は有\n酸素運動", edited: "最も効果的な増やし方は\n有酸素運動")
            .allSatisfy { $0.kind == nil })
        #expect(LearningExtractor.changes(ai: "それは\nえー有酸素", edited: "それはえー\n有酸素").allSatisfy { $0.kind == nil })
        #expect(LearningExtractor.changes(ai: "それはえー\n有酸素", edited: "それは\nえー有酸素").allSatisfy { $0.kind == nil })
        #expect(LearningExtractor.changes(ai: "ab\ncd", edited: "abc\nd").allSatisfy { $0.kind == nil })
        #expect(LearningExtractor.changes(ai: "abc\nd", edited: "ab\ncd").allSatisfy { $0.kind == nil })
    }
    @Test func 句点と改行の入れ替えは学ばない() {
        #expect(LearningExtractor.changes(ai: "効果です。\n次", edited: "効果です\n。次").allSatisfy { $0.kind == nil })
        #expect(LearningExtractor.changes(ai: "効果です\n。次", edited: "効果です。\n次").allSatisfy { $0.kind == nil })
    }
    @Test func 改行1つをどこへ動かしても足しても消しても学ばない() {
        let sentence = Array("最も効果的な増やし方は、有酸素運動を行うことです。")
        func withBreak(at index: Int?) -> String {
            guard let index else { return String(sentence) }
            return String(sentence[..<index]) + "\n" + String(sentence[index...])
        }
        let positions: [Int?] = [nil] + Array(0...sentence.count)
        for from in positions {
            for to in positions {
                let learned = LearningExtractor.changes(ai: withBreak(at: from), edited: withBreak(at: to))
                    .compactMap(\.kind)
                #expect(learned.isEmpty, "\(String(describing: from)) → \(String(describing: to)): \(learned)")
            }
        }
    }
    @Test func 言葉の直しと改行の違いが並ぶ() {
        let c = LearningExtractor.changes(ai: "適度な短時間も\nよい。\nA。\nB。", edited: "適度な断食も\nよい。\nA。\n\nB。")
        #expect(c.map(\.kind) == [.term, .paragraph])
        #expect(c[1].before == "A。\nB。" && c[1].after == "A。\n\nB。")
    }
    @Test func 行が動いた直しは学ばない() {
        #expect(LearningExtractor.changes(ai: "A。\nB。\nC。", edited: "B。\nC。\nD。").map(\.kind) == [nil, nil])
    }
    @Test func 種類ごとの段階と名前() {
        #expect(LearnedKind.paragraph.stage == .structure)
        #expect(LearnedKind.term.stage == .proofread)
        #expect(LearnedKind.allCases.map(\.title) == ["句読点", "用語", "つなぎの言葉", "段落の区切り"])
    }
}

@Suite struct DeletionGuardTests {
    @Test func 否定語と数字は危ない() {
        for text in ["ない", "ませ", "なかっ", "なく", "なし", "ず", "ぬ", "不", "非", "未", "無", "7", "７", "三", "百"] {
            #expect(DeletionGuard.isRisky(text), "\(text)")
        }
    }
    @Test func つなぎの言葉は危なくない() {
        for text in ["えー、", "あの", "まあ", "ね", ""] {
            #expect(!DeletionGuard.isRisky(text), "\(text)")
        }
    }
}
