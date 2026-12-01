import Foundation
import Testing
@testable import STTCore

@Suite struct RepetitionTests {
    @Test func 末尾の大量の繰り返しを検出する() {
        let text = "今日は腸内環境の話をします。" + String(repeating: "ねえ、", count: 2000)
        #expect(Repetition.detect(in: text) == Repetition(phrase: "ねえ", count: 2000))
    }

    @Test func 一文字の繰り返しを検出する() {
        let text = "それでは始めます。" + String(repeating: "う", count: 8000)
        #expect(Repetition.detect(in: text) == Repetition(phrase: "う", count: 8000))
    }

    @Test func 途中の長い語句の繰り返しを検出する() {
        let text = "まず結論です。" + String(repeating: "細胞内に酸素が過剰に蓄積し、", count: 500) + "以上です。"
        #expect(Repetition.detect(in: text) == Repetition(phrase: "細胞内に酸素が過剰に蓄積し", count: 500))
    }

    @Test func 句読点や改行が揺れていても検出する() {
        let text = String(repeating: "うん、うん。\n", count: 40)
        #expect(Repetition.detect(in: text) == Repetition(phrase: "うん", count: 80))
    }

    @Test(arguments: [
        "",
        "はい、はい、はい。わかりました。",
        "それはもう、ははははは、笑ってしまいますね。",
        "そうそうそうそう、ねえ、ねえ、聞いてください。",
        "あのー、まあまあ、いやいやいや、そんなことはないです。",
        String(repeating: "うん、", count: 11),
        String(repeating: "あ", count: 40),
    ])
    func 話し言葉の短い繰り返しは検出しない(_ text: String) {
        #expect(Repetition.detect(in: text) == nil)
    }

    @Test func 三十回の繰り返しから検出する() {
        #expect(Repetition.detect(in: String(repeating: "ですよね", count: 29)) == nil)
        #expect(Repetition.detect(in: String(repeating: "ですよね", count: 30))
            == Repetition(phrase: "ですよね", count: 30))
    }

    @Test func 実際の文字起こしは検出しない() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/qwen-sample-90s.json")
        let transcript = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: url))
        #expect(Repetition.detect(in: transcript.text) == nil)
    }
}
