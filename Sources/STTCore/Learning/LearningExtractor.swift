import Foundation

/// 人が完成品に入れた直しを分類し、学ぶものを例にする
public enum LearningExtractor {
    private static let punctuationMarks = Set("、。，．,.？！?!・…「」『』")
    private static let sentenceEnds = Set("。？！?!")
    /// 例に付ける前後の文字数(改行を除く)
    private static let contextLength = 15
    /// これ以下の変わっていない文字しか挟まらない直しは、1つの組にする
    private static let groupGap = 6
    private static let rephrased = "言い回しの変更"
    /// 段落の例の、区切りの前と後それぞれの文の最大の文字数
    private static let paragraphSideLength = 100

    /// 直した版の文章での位置を添えたまとまり。位置は改行を除いた文字で数える
    private struct Located {
        var hunk: DiffHunk
        var newStart: Int
        var newEnd: Int
    }

    /// 改行を除いた文字と、それぞれの前にあった改行
    private struct Content {
        var chars: [Character] = []
        /// chars[i] の元の文章での位置
        var origin: [Int] = []
        /// chars[i] の前の改行の数。最後の要素は文末の改行の数
        var breaks: [Int] = []

        init(_ text: [Character]) {
            var pending = 0
            for (index, character) in text.enumerated() {
                if character.isNewline {
                    pending += 1
                } else {
                    chars.append(character)
                    origin.append(index)
                    breaks.append(pending)
                    pending = 0
                }
            }
            breaks.append(pending)
        }

        /// i 番目の文字の前にある改行の範囲(元の文章での位置)
        func gap(_ i: Int, textCount: Int) -> (Int, Int) {
            (i == 0 ? 0 : origin[i - 1] + 1, i == chars.count ? textCount : origin[i])
        }
    }

    /// 改行の位置で言葉の直しが変わらないよう、言葉の直しは改行を除いた文字で差分を取り、
    /// 改行の違いは変わっていない文字の間ごとに別に比べる
    public static func changes(ai: String, edited: String) -> [EditChange] {
        let old = Array(ai)
        let new = Array(edited)
        let oldContent = Content(old)
        let newContent = Content(new)
        var located: [Located] = []
        var shift = 0
        for hunk in TextDiff.hunks(from: String(oldContent.chars), to: String(newContent.chars)) {
            let newStart = min(max(hunk.start + shift, 0), newContent.chars.count)
            let newEnd = min(newStart + hunk.inserted.count, newContent.chars.count)
            located.append(Located(hunk: hunk, newStart: newStart, newEnd: newEnd))
            shift += hunk.inserted.count - (hunk.end - hunk.start)
        }

        var result: [(position: Int, change: EditChange)] = []
        for group in groups(located, content: oldContent) {
            if group.filter({ isWordEdit($0.hunk) }).count >= 2 {
                let first = group[0], last = group[group.count - 1]
                let (before, after) = withContext(old: oldContent.chars, new: newContent.chars,
                                                  start: first.hunk.start, end: last.hunk.end,
                                                  newStart: first.newStart, newEnd: last.newEnd)
                result.append((first.hunk.start, EditChange(kind: nil, before: before, after: after, reason: rephrased)))
            } else {
                result += group.map { ($0.hunk.start, classify($0, old: oldContent.chars, new: newContent.chars)) }
            }
        }

        // 言葉の直しに接する改行の違いは、その直しに含める
        var touched = Set<Int>()
        for item in located { touched.formUnion(item.hunk.start...item.hunk.end) }
        shift = 0
        var next = 0
        for i in 0...oldContent.chars.count where !touched.contains(i) {
            while next < located.count && located[next].hunk.end < i {
                shift += located[next].hunk.inserted.count - (located[next].hunk.end - located[next].hunk.start)
                next += 1
            }
            let j = i + shift
            guard newContent.breaks.indices.contains(j), oldContent.breaks[i] != newContent.breaks[j] else { continue }
            let (oldStart, oldEnd) = oldContent.gap(i, textCount: old.count)
            let (newStart, newEnd) = newContent.gap(j, textCount: new.count)
            let (before, oldLongest) = surroundingSentences(old, start: oldStart, end: oldEnd)
            let (after, newLongest) = surroundingSentences(new, start: newStart, end: newEnd)
            let blankLines = { (breaks: Int) in max(breaks - 1, 0) }
            if blankLines(oldContent.breaks[i]) != blankLines(newContent.breaks[j]) {
                let tooLong = max(oldLongest, newLongest) > paragraphSideLength
                result.append((i, EditChange(kind: tooLong ? nil : .paragraph, before: before, after: after,
                                             reason: tooLong ? "段落の前後の文が長すぎる" : nil)))
            } else {
                result.append((i, EditChange(kind: nil, before: before, after: after, reason: "改行だけ")))
            }
        }
        return result.sorted { $0.position < $1.position }.map(\.change)
    }

    public static func examples(_ changes: [EditChange], title: String, folder: String, date: Date) -> [LearnedExample] {
        changes.compactMap { change in
            guard let kind = change.kind else { return nil }
            return LearnedExample(kind: kind, before: change.before, after: change.after,
                                  title: title, folder: folder, date: date)
        }
    }

    /// 同じ文の中で、変わっていない文字が groupGap 文字以下しか挟まらないまとまりをつなぐ。
    /// 文の区切りには、AIの版の改行も使う
    private static func groups(_ located: [Located], content: Content) -> [[Located]] {
        var groups: [[Located]] = []
        for item in located {
            if let previous = groups.last?.last {
                let gap = content.chars[previous.hunk.end..<item.hunk.start]
                let hasBreak = content.breaks[previous.hunk.end...item.hunk.start].contains { $0 > 0 }
                if gap.count <= groupGap && !hasBreak && !gap.contains(where: { sentenceEnds.contains($0) }) {
                    groups[groups.count - 1].append(item)
                    continue
                }
            }
            groups.append([item])
        }
        return groups
    }

    /// 句読点・空白・改行だけではない直しか
    private static func isWordEdit(_ hunk: DiffHunk) -> Bool {
        func strip(_ text: String) -> String {
            text.filter { !$0.isWhitespace && !punctuationMarks.contains($0) }
        }
        return strip(hunk.removed) != strip(hunk.inserted)
    }

    private static func classify(_ item: Located, old: [Character], new: [Character]) -> EditChange {
        let hunk = item.hunk
        let removed = hunk.removed.filter { !$0.isNewline }
        let inserted = hunk.inserted.filter { !$0.isNewline }
        let (before, after) = withContext(old: old, new: new, start: hunk.start, end: hunk.end,
                                          newStart: item.newStart, newEnd: item.newEnd)
        func change(_ kind: LearnedKind?, reason: String? = nil) -> EditChange {
            EditChange(kind: kind, before: before, after: after, reason: reason)
        }

        // 1. 空白だけの直し(改行の違いは changes で別に見る)
        if removed.allSatisfy(\.isWhitespace) && inserted.allSatisfy(\.isWhitespace) {
            return change(nil, reason: "空白だけ")
        }
        // 2. 句読点を除くと同じ
        let words = { (text: String) in text.filter { !punctuationMarks.contains($0) } }
        if words(removed) == words(inserted) { return change(.punctuation) }
        // 前後の文字を含めて、否定語の数や数字の並びが変わる直しは学ばない
        let meaningChanged = DeletionGuard.changesMeaning(before: before, after: after)
        // 3. 短い削除(否定語や数字は消しても学ばない)
        if inserted.isEmpty && removed.count <= 6 && !removed.contains(where: { sentenceEnds.contains($0) })
            && !DeletionGuard.isRisky(removed) && !meaningChanged {
            return change(.filler)
        }
        // 4. 短い置き換え。ひらがなだけなら言い回しとみなし、否定語や数字が変わるものは学ばない
        let isShortWord = { (text: String) in
            (1...30).contains(text.count) && !text.contains(where: { punctuationMarks.contains($0) })
        }
        let hasNonHiragana = { (text: String) in
            text.contains { ($0.isLetter || $0.isNumber) && !isHiragana($0) }
        }
        if isShortWord(removed) && isShortWord(inserted) && (hasNonHiragana(removed) || hasNonHiragana(inserted))
            && !DeletionGuard.isRisky(removed) && !DeletionGuard.isRisky(inserted) && !meaningChanged {
            return change(.term)
        }
        // 5. それ以外
        return change(nil, reason: rephrased)
    }

    /// 区切りの直前の文の終わりに付く文字。これを越えてから前の文の終わりを探す
    private static let sentenceTail = Set("。？！?!」』)）")

    /// 範囲(改行の区切り)の前の文から後の文までと、前と後の文の長いほうの文字数。
    /// 前は前の文の終わりか改行まで、後は次の文の終わりか改行までにする。範囲の改行はそのまま含める
    private static func surroundingSentences(_ text: [Character], start: Int, end: Int) -> (String, Int) {
        var lineStart = start, lineEnd = end
        while lineStart > 0 && (sentenceTail.contains(text[lineStart - 1]) || text[lineStart - 1] == " ") {
            lineStart -= 1
        }
        while lineStart > 0 && !text[lineStart - 1].isNewline && !sentenceEnds.contains(text[lineStart - 1]) {
            lineStart -= 1
        }
        while lineEnd < text.count && !text[lineEnd].isNewline {
            lineEnd += 1
            if sentenceEnds.contains(text[lineEnd - 1]) { break }
        }
        return (String(text[lineStart..<lineEnd]), max(start - lineStart, lineEnd - end))
    }

    /// AIの版の前後 contextLength 文字を付け、改行を除いた直す前と直した後
    private static func withContext(old: [Character], new: [Character], start: Int, end: Int,
                                    newStart: Int, newEnd: Int) -> (String, String) {
        var prefix: [Character] = []
        var index = start
        while index > 0 && prefix.count < contextLength {
            index -= 1
            if !old[index].isNewline { prefix.insert(old[index], at: 0) }
        }
        var suffix: [Character] = []
        index = end
        while index < old.count && suffix.count < contextLength {
            if !old[index].isNewline { suffix.append(old[index]) }
            index += 1
        }
        let removed = old[start..<end].filter { !$0.isNewline }
        let inserted = new[newStart..<newEnd].filter { !$0.isNewline }
        return (String(prefix + removed + suffix), String(prefix + inserted + suffix))
    }

    private static func isHiragana(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) }
    }
}
