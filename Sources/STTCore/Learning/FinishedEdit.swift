import Foundation

/// 結果の窓のタブに出す本文。出せなければ理由
public enum ResultText: Equatable, Sendable {
    case text(String)
    case missing(String)

    public var text: String? {
        if case .text(let text) = self { return text }
        return nil
    }

    /// url が nil なら notUsed、ファイルがなければ notYet を理由にする。読めないファイルでも落ちない
    public static func read(_ url: URL?, notUsed: String, notYet: String) -> ResultText {
        guard let url else { return .missing(notUsed) }
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing(notYet) }
        guard let data = try? Data(contentsOf: url) else { return .missing("ファイルを読めません: \(url.path)") }
        guard let text = String(data: data, encoding: .utf8) else {
            return .missing("UTF-8の文章として読めません: \(url.path)")
        }
        return .text(text)
    }
}

/// 結果の窓で完成品を直すときの、画面に依らない処理
public enum FinishedEdit {
    /// 保存の前に見せる一覧で、初めにチェックを付ける行(学ぶ種類の直し)
    public static func learnableRows(_ changes: [EditChange]) -> Set<Int> {
        Set(changes.indices.filter { changes[$0].kind != nil })
    }

    /// 保存の前に見せる一覧で初めにチェックを付ける行。学べる行のうち、前にアプリで保存した版(saved)にも
    /// 前後を含めて同じ直しがある行は、そのときの確認で選び終えているので外す(R9 と同じ見分け方)
    public static func initiallyChecked(_ changes: [EditChange], ai: String, saved: String?) -> Set<Int> {
        let rows = learnableRows(changes)
        guard let saved else { return rows }
        let confirmed = LearningExtractor.changes(ai: ai, edited: saved)
        return rows.filter { index in
            !confirmed.contains { $0.before == changes[index].before && $0.after == changes[index].after }
        }
    }

    /// 保存の前に見せた一覧のうち、チェックした行だけを例にする。同じ直しが2行あっても行ごとに扱う
    public static func examples(_ changes: [EditChange], checked: Set<Int>, title: String, folder: String,
                                date: Date) -> [LearnedExample] {
        let chosen = changes.indices.filter { checked.contains($0) }.map { changes[$0] }
        return LearningExtractor.examples(chosen, title: title, folder: folder, date: date)
    }

    /// 編集を始めたときの中身(なかったなら nil)から、ファイルが変わったか。読めなければ変わったとみなす
    public static func hasChanged(_ url: URL, since original: Data?) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return original != nil }
        guard let current = try? Data(contentsOf: url) else { return true }
        return current != original
    }
}
