/// 消すと意味が変わるおそれのある文字(否定語と数字)を見分ける
public enum DeletionGuard {
    private static let negations = ["ない", "ませ", "なかっ", "なく", "なし", "ず", "ぬ", "不", "非", "未", "無"]
    static let digits = Set("0123456789０１２３４５６７８９一二三四五六七八九十百千万")

    public static func isRisky(_ removed: String) -> Bool {
        negations.contains { removed.contains($0) } || removed.contains { digits.contains($0) }
    }

    /// 直す前と後の全体で、否定語の数か数字の並びが変わるか。
    /// 否定語は句読点と空白を除いて数える(「でき、ませんでした」の「ませ」を見落とさない)。
    /// 数字は連続した並びごとに比べる(「2えー3人」→「23人」は 2 と 3 が 23 になる)
    public static func changesMeaning(before: String, after: String) -> Bool {
        func words(_ text: String) -> String { text.filter { !$0.isPunctuation && !$0.isWhitespace } }
        func count(_ term: String, in text: String) -> Int { text.components(separatedBy: term).count - 1 }
        func digitRuns(_ text: String) -> [String] {
            text.split(whereSeparator: { !digits.contains($0) }).map(String.init)
        }
        let (wordsBefore, wordsAfter) = (words(before), words(after))
        return negations.contains { count($0, in: wordsBefore) != count($0, in: wordsAfter) }
            || digitRuns(before) != digitRuns(after)
    }
}
