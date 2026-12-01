import Foundation
import Testing
@testable import STTCore

private func transcript(_ parts: [(String, Double?)]) -> Transcript {
    Transcript(text: parts.map(\.0).joined(), segments: parts.map { Segment(text: $0.0, start: $0.1) })
}

private func apply(_ list: [(String, String)], _ parts: [(String, Double?)]) -> ProofreadResult {
    Proofreader.apply(list.map { Correction(wrong: $0.0, correct: $0.1, evidence: "文脈") }, to: transcript(parts),
                      videoNumber: "001", title: "001_a")
}

@Suite struct ProofreaderTests {
    @Test func 全出現を置き換えて区間の時刻を記録する() {
        let r = apply([("ミトコンドリヤ", "ミトコンドリア")], [("ミトコンドリヤは。", 0), ("ミトコンドリヤです。", 30)])
        #expect(r.text == "ミトコンドリアは。ミトコンドリアです。")
        #expect(r.segments.map(\.text) == ["ミトコンドリアは。", "ミトコンドリアです。"])
        #expect(r.rows.map(\.time) == [0, 30])
        #expect(r.rows[0].videoNumber == "001" && r.rows[0].evidence == "文脈")
    }

    @Test func 長い修正を優先し置き換え後は再置換しない() {
        #expect(apply([("酸素", "X線"), ("酸素呼吸", "酸化的呼吸")], [("酸素呼吸", 0)]).text == "酸化的呼吸")
        #expect(apply([("甲乙", "丙丁"), ("丙丁", "戊己")], [("甲乙", 0)]).text == "丙丁")
    }

    @Test func 区間をまたぐ誤認識も置き換える() {
        let r = apply([("エーティーピー", "ATP")], [("エーティー", 0), ("ピーは。", 30)])
        #expect(r.text == "ATPは。")
        #expect(r.segments.map(\.text) == ["ATP", "は。"])
        #expect(r.rows.map(\.time) == [0])
    }

    @Test func 反映しない条件() {
        let r = apply([("菌", "金"), ("細胞", "細胞"), ("最近", "最近類"), ("存在しない", "別")], [("最近の細胞と菌", 0)])
        #expect(r.text == "最近の細胞と菌")
        #expect(r.rows.count == 4)
        #expect(r.rows.allSatisfy { $0.note.hasPrefix("未反映") && $0.time == nil })
        #expect(r.rows.map(\.note) == ["未反映(1文字)", "未反映(同じ表記)", "未反映(正しい表記が誤認識を含む)", "未反映(該当なし)"])
    }

    @Test func 正しい表記が空の修正は話した内容を消すので反映しない() {
        let r = apply([("えーと", ""), ("あのね", "  "), ("まあ、", "\u{3000}")], [("えーと、あのね。まあ、はい。", 0)])
        #expect(r.text == "えーと、あのね。まあ、はい。")
        #expect(r.rows.map(\.note) == ["未反映(削除になる)", "未反映(削除になる)", "未反映(削除になる)"])
    }

    @Test func 長い修正と文をまたぐ修正は反映しない() {
        let long = String(repeating: "あ", count: 31)
        let r = apply([(long, "い"), ("です", "でした。"), ("ます\n", "ます")], [(long + "です。ます\n", 0)])
        #expect(r.text == long + "です。ます\n")
        #expect(r.rows.map(\.note) == ["未反映(長すぎる)", "未反映(文の区切りを含む)", "未反映(文の区切りを含む)"])
    }

    @Test func 同じ誤認識は最初の指定を使い備考を残す() {
        let r = Proofreader.apply([Correction(wrong: "器間", correct: "器官", note: "注"), Correction(wrong: "器間", correct: "期間")],
                                  to: transcript([("器間", nil)]), videoNumber: "1", title: "t")
        #expect(r.text == "器官")
        #expect(r.rows.count == 1 && r.rows[0].note == "注" && r.rows[0].time == nil)
    }

    @Test func 区間がなければ全文を1区間にする() {
        let r = Proofreader.apply([Correction(wrong: "器間", correct: "器官")], to: Transcript(text: "器間だ", segments: []),
                                  videoNumber: "1", title: "t")
        #expect(r.text == "器官だ")
    }

    @Test func AIの回答を読む() throws {
        let answer = "結果です。\n```json\n{\"corrections\":[{\"wrong\":\"a\",\"correct\":\"b\",\"evidence\":\"スライド\"}]}\n```"
        #expect(try Proofreader.parse(answer) == [Correction(wrong: "a", correct: "b", evidence: "スライド")])
        #expect(try Proofreader.parse("{\"corrections\":[]}") == [])
        #expect(throws: (any Error).self) { try Proofreader.parse("{\"other\":1}") }
    }

    @Test func 再実行すると対応表の行が置き換わる() {
        func row(_ number: String, _ title: String, _ wrong: String) -> CorrectionRow {
            CorrectionRow(videoNumber: number, title: title, time: 3725, wrong: wrong, correct: "正", evidence: "", note: "a\tb\nc")
        }
        let first = CorrectionTable.update(existing: nil, title: "002_b", rows: [row("002", "002_b", "x")])
        let second = CorrectionTable.update(existing: first, title: "001_a", rows: [row("001", "001_a", "y")])
        let third = CorrectionTable.update(existing: second, title: "002_b", rows: [row("002", "002_b", "z")])
        #expect(third == CorrectionTable.header + "\n001\t001_a\t01:02:05\ty\t正\t\ta b c\n002\t002_b\t01:02:05\tz\t正\t\ta b c\n")
        #expect(CorrectionTable.update(existing: third, title: "002_b", rows: []).contains("002_b") == false)
    }

    @Test func 句読点だけの直しを受け付ける() {
        #expect(apply([("増やし方は。有酸素", "増やし方は有酸素")], [("筋肉の増やし方は。有酸素運動", 0)]).text
            == "筋肉の増やし方は有酸素運動")
        #expect(apply([("秘訣ミト", "秘訣。ミト")], [("健康の秘訣ミトコンドリア", 0)]).text == "健康の秘訣。ミトコンドリア")
        let once = apply([("秘訣", "秘訣。")], [("健康の秘訣", 0)])
        #expect(once.text == "健康の秘訣。")
        #expect(once.rows.map(\.note) == [""])
        let twice = apply([("秘訣", "秘訣。")], [("秘訣と", 0), ("秘訣", 30)])
        #expect(twice.text == "秘訣と秘訣")
        #expect(twice.rows.map(\.note) == ["未反映(目印がない)"])
        let digits = apply([("3、4回", "34回")], [("3、4回です", 0)])
        #expect(digits.text == "3、4回です")
        #expect(digits.rows.map(\.note) == ["未反映(数字の区切り)"])
        #expect(apply([("一二回", "一、二回")], [("一二回", 0)]).rows.map(\.note) == ["未反映(数字の区切り)"])
        #expect(apply([("1、2", "1。2")], [("1、2", 0)]).rows.map(\.note) == ["未反映(数字の区切り)"])
        let both = apply([("点は。", "点は、")], [("一つ目の点は。二つ目の点は。", 0)])
        #expect(both.text == "一つ目の点は、二つ目の点は、")
        #expect(both.rows.count == 2)
    }

    @Test func つなぎの言葉を消して句読点を直す() {
        #expect(apply([("紹介しますえっと一つ目", "紹介します。一つ目")], [("今日は紹介しますえっと一つ目は", 0)]).text
            == "今日は紹介します。一つ目は")
        #expect(apply([("食事ですうーん、タンパク質", "食事です。タンパク質")], [("大事なのは食事ですうーん、タンパク質を", 0)]).text
            == "大事なのは食事です。タンパク質を")
        // 句読点を足すだけで後ろに変わらない文字がないので、本文に1回のときだけ反映する
        #expect(apply([("はえー", "は。")], [("それはえー", 0)]).text == "それは。")
        #expect(apply([("はえー", "は。")], [("それはえー", 0), ("これはえー", 9)]).rows.map(\.note) == ["未反映(目印がない)"])
        // 数字にはさまれた句読点は、消した後の隣の文字で見る
        #expect(apply([("3、えー4", "34")], [("3、えー4", 0)]).rows.map(\.note) == ["未反映(数字の区切り)"])
        #expect(apply([("3えー、4", "3、4")], [("3えー、4", 0)]).text == "3、4")
    }

    @Test func 否定語や数字を消す句読点の直しは捨てる() {
        let r = apply([("効果はない。次", "効果は。次"), ("毎日3回、朝", "毎日回。朝"), ("あえーい", "あ、い"),
                       ("はあいうえおかき、有", "は。有")],
                      [("効果はない。次に毎日3回、朝", 0)])
        #expect(r.text == "効果はない。次に毎日3回、朝")
        #expect(r.rows.map(\.note) == ["未反映(否定語・数字の削除)", "未反映(否定語・数字の削除)", "未反映(長い削除になる)",
                                       "未反映(該当なし)"])
    }

    @Test func 句読点と言葉を一度に変える直しは捨てる() {
        #expect(apply([("です", "でした。")], [("です", 0)]).rows.map(\.note) == ["未反映(文の区切りを含む)"])
        #expect(apply([("ですか？", "ですか。")], [("ですか？", 0)]).rows.map(\.note) == ["未反映(文の区切りを含む)"])
    }

    @Test func 短い削除を受け付け長い削除は捨てる() {
        #expect(apply([("はえー、有", "は有")], [("それはえー、有酸素", 0)]).text == "それは有酸素")
        let r = apply([("はあいうえおかき有", "は有"), ("えーと", "")], [("それはあいうえおかき有酸素えーと", 0)])
        #expect(r.text == "それはあいうえおかき有酸素えーと")
        #expect(r.rows.map(\.note) == ["未反映(長い削除になる)", "未反映(削除になる)"])
    }

    @Test func 否定語と数字の削除は捨てる() {
        let r = apply([("効果はない", "効果は"), ("3回", "回"), ("はえー、有", "は有"), ("しなくない", "しない")],
                      [("効果はない、3回、はえー、有酸素、しなくない", 0)])
        #expect(r.text == "効果はない、3回、は有酸素、しなくない")
        #expect(r.rows.map(\.note) == ["", "未反映(否定語・数字の削除)", "未反映(否定語・数字の削除)",
                                       "未反映(否定語・数字の削除)"])
    }

    @Test func 否定語が削除の境界をまたぐ直しや数字がつながる直しは捨てる() {
        let r = apply([("できませんでした", "できました"), ("でき、ませんでした", "でき。ました"), ("2えー3人", "23人")],
                      [("できませんでした。でき、ませんでした。2えー3人", 0)])
        #expect(r.text == "できませんでした。でき、ませんでした。2えー3人")
        #expect(r.rows.map(\.note) == ["未反映(否定語・数字の削除)", "未反映(否定語・数字の削除)", "未反映(否定語・数字の削除)"])
    }

    @Test func 本文の前後を見て数字の区切りを守る() {
        for (wrong, correct, body) in [("、3人", "3人", "参加は2、3人"), ("2、", "2", "参加は2、3人"),
                                       ("3人", "、3人", "参加は23人"), ("、000円", "000円", "3、000円")] {
            let r = apply([(wrong, correct)], [(body, 0)])
            #expect(r.text == body, "\(wrong)")
            #expect(r.rows.map(\.note) == ["未反映(数字の区切り)"], "\(wrong)")
        }
    }

    @Test func 本文の前後を見て否定語と数字を守る() {
        for (wrong, correct, body, reason) in [
            ("せんでし", "し", "それはできませんでした", "否定語・数字の削除"),
            ("せん、えー", "、", "できません、えー", "否定語・数字の削除"),
            ("えー3", "3", "参加は2えー3人", "否定語・数字の削除"),
            ("2えー", "2", "参加は2えー3人", "否定語・数字の削除"),
            ("、えー3", "3", "参加は2、えー3人", "数字の区切り"),
            ("えー、3", "3", "参加は2えー、3人", "数字の区切り"),
        ] {
            let r = apply([(wrong, correct)], [(body, 0)])
            #expect(r.text == body, "\(wrong)")
            #expect(r.rows.map(\.note) == ["未反映(\(reason))"], "\(wrong)")
        }
        // 近くに否定語があっても、直しで数が変わらなければ反映する
        #expect(apply([("ないえー", "ない")], [("できないえー、次", 0)]).text == "できない、次")
    }

    @Test func 一つずつは安全でも合わせて数字がつながる直しは両方とも捨てる() {
        let body = "参加者は2、えー3人でした。"
        let r = apply([("2、", "2"), ("えー3", "3")], [(body, 0)])
        #expect(r.text == body)
        #expect(r.rows.map(\.note) == ["未反映(否定語・数字の削除)", "未反映(否定語・数字の削除)"])
        // 順番を入れ替えても同じ
        let swapped = apply([("えー3", "3"), ("2、", "2")], [(body, 0)])
        #expect(swapped.text == body)
        #expect(swapped.rows.allSatisfy { $0.note.hasPrefix("未反映") })
        // 片方だけなら、これまでどおり反映する
        #expect(apply([("えー3", "3")], [(body, 0)]).text == "参加者は2、3人でした。")
    }

    @Test func 合わせると数字の間の句読点が変わる直しは両方とも捨てる() {
        // 「2、えー3」を「2。3」にする直しを一度に出せば捨てるので、分けて出しても捨てる
        let body = "参加者は2、えー3人でした。"
        let r = apply([("は2、", "は2。"), ("えー3", "3")], [(body, 0)])
        #expect(r.text == body)
        #expect(r.rows.map(\.note) == ["未反映(数字の区切り)", "未反映(数字の区切り)"])
        let other = "参加は2、えー。3人"
        let removed = apply([("2、", "2"), ("えー。", "。")], [(other, 0)])
        #expect(removed.text == other)
        #expect(removed.rows.map(\.note) == ["未反映(数字の区切り)", "未反映(数字の区切り)"])
    }

    @Test func 近くの直しが合わさっても意味が変わらなければ両方反映する() {
        let r = apply([("えーそれ", "それ"), ("、あー大", "、大")], [("えーそれは、あー大事です。", 0)])
        #expect(r.text == "それは、大事です。")
        #expect(r.rows.map(\.note) == ["", ""])
        // 用語の置き換えは比べない
        let term = apply([("えー3", "3"), ("2件", "二件")], [("2件、えー3人", 0)])
        #expect(term.text == "二件、3人")
    }

    @Test func 前に句読点を足すだけの直しは本文に1回のときだけ反映する() {
        #expect(apply([("秘訣", "。秘訣")], [("健康の秘訣は", 0)]).text == "健康の。秘訣は")
        let r = apply([("秘訣", "。秘訣")], [("健康の秘訣は秘訣", 0)])
        #expect(r.text == "健康の秘訣は秘訣")
        #expect(r.rows.map(\.note) == ["未反映(目印がない)"])
    }

    @Test func 例を指示に入れる() {
        let example = LearnedExample(kind: .punctuation, before: "運動の増やし方は。有酸素", after: "運動の増やし方は、有酸素",
                                     title: "001_a", folder: "f", date: Date())
        let p = Proofreader.prompt(transcript: transcript([("こんにちは", 0)]), terms: [], examples: [example])
        #expect(p.contains("過去に人が直した例"))
        #expect(p.contains("- 種類: 句読点 / 直す前: 運動の増やし方は。有酸素 / 直した後: 運動の増やし方は、有酸素"))
        let examplesAt = p.range(of: "過去に人が直した例")!.lowerBound
        #expect(examplesAt < p.range(of: "## スライドに出てくる文字")!.lowerBound)
        #expect(Proofreader.prompt(transcript: transcript([("こんにちは", 0)]), terms: []).contains("過去に人が直した例") == false)
    }

    @Test func 指示がつなぎの言葉を消すよう求める() {
        let p = Proofreader.prompt(transcript: transcript([("こんにちは", 0)]), terms: [])
        #expect(p.contains("つなぎの言葉は消す"))
        #expect(p.contains("句読点を足す・消すときは、句読点だけを変え、前後の文字を1文字以上含める。"))
        #expect(p.contains("句点や改行を含めない") == false)
    }

    @Test func プロンプトに区間の時刻と用語が入る() {
        let p = Proofreader.prompt(transcript: transcript([("こんにちは", 30)]), terms: ["酸化的リン酸化"])
        #expect(p.contains("[00:00:30] こんにちは"))
        #expect(p.contains("酸化的リン酸化"))
        #expect(p.contains("\"corrections\""))
    }
}
