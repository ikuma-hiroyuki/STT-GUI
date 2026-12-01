import Foundation

/// 音声認識が同じ語句を大量に繰り返した箇所
public struct Repetition: Equatable, Sendable {
    public var phrase: String
    public var count: Int

    public init(phrase: String, count: Int) {
        self.phrase = phrase
        self.count = count
    }

    // 実データでは異常が500回以上、普通の話し言葉は11回以下だった
    private static let minimumCount = 30
    private static let minimumLength = 100
    private static let maximumPhraseLength = 50

    /// 空白と句読点を除いて、同じ語句が連続する最も長い箇所を返す。大量でなければ nil
    public static func detect(in text: String) -> Repetition? {
        let characters = text.filter { !$0.isWhitespace && !$0.isPunctuation }.map { $0 }
        var found: Repetition?
        var longest = 0
        for period in 1...maximumPhraseLength where period < characters.count {
            var matched = 0
            for index in period...characters.count {
                if index < characters.count && characters[index] == characters[index - period] {
                    matched += 1
                    continue
                }
                let length = matched + period
                let count = length / period
                if count >= minimumCount && length >= minimumLength && length > longest {
                    let start = index - length
                    found = Repetition(phrase: String(characters[start..<start + period]), count: count)
                    longest = length
                }
                matched = 0
            }
        }
        return found
    }
}
