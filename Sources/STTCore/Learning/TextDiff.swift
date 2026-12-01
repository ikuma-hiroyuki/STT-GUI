public enum DiffKind: Sendable { case same, inserted, removed }

/// 差分を表示するための、同じ種類の文字が続く断片
public struct DiffPiece: Equatable, Sendable {
    public var text: String
    public var kind: DiffKind

    public init(text: String, kind: DiffKind) {
        self.text = text
        self.kind = kind
    }
}

/// ひとまとまりの違い。start と end は元の文章での文字位置で、end は含まない
public struct DiffHunk: Equatable, Sendable {
    public var removed: String
    public var inserted: String
    public var start: Int
    public var end: Int

    public init(removed: String, inserted: String, start: Int, end: Int) {
        self.removed = removed
        self.inserted = inserted
        self.start = start
        self.end = end
    }
}

/// 文字単位の差分
public enum TextDiff {
    /// 違う箇所は、削除、挿入の順に並ぶ
    public static func pieces(from old: String, to new: String) -> [DiffPiece] {
        let before = Array(old)
        let after = Array(new)
        var removals = Set<Int>()
        var insertions = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removals.insert(offset)
            case .insert(let offset, _, _): insertions.insert(offset)
            }
        }

        var pieces: [DiffPiece] = []
        func append(_ character: Character, _ kind: DiffKind) {
            if pieces.last?.kind == kind {
                pieces[pieces.count - 1].text.append(character)
            } else {
                pieces.append(DiffPiece(text: String(character), kind: kind))
            }
        }
        var i = 0
        var j = 0
        while i < before.count || j < after.count {
            if removals.contains(i) {
                append(before[i], .removed)
                i += 1
            } else if insertions.contains(j) {
                append(after[j], .inserted)
                j += 1
            } else {
                append(before[i], .same)
                i += 1
                j += 1
            }
        }
        return pieces
    }

    /// 同じ文字が1文字も挟まらない違いを、1つにまとめる
    public static func hunks(from old: String, to new: String) -> [DiffHunk] {
        var hunks: [DiffHunk] = []
        var current: DiffHunk?
        var position = 0
        for piece in pieces(from: old, to: new) {
            if piece.kind == .same {
                if let hunk = current { hunks.append(hunk) }
                current = nil
                position += piece.text.count
                continue
            }
            var hunk = current ?? DiffHunk(removed: "", inserted: "", start: position, end: position)
            if piece.kind == .removed {
                hunk.removed += piece.text
                position += piece.text.count
                hunk.end = position
            } else {
                hunk.inserted += piece.text
            }
            current = hunk
        }
        if let hunk = current { hunks.append(hunk) }
        return hunks
    }
}
