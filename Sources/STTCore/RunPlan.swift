import Foundation

/// 一覧の1項目の状態
public struct ItemState: Sendable {
    public var transcribe: ItemPhase?
    public var proofread: ItemPhase?
    public var structure: ItemPhase?
    /// 文字起こしに大量の繰り返しがある
    public var repeated: Bool
    public var hasDuplicate: Bool
    public var transcribeRedoFailed: Bool
    public var postRedoFailed: Bool

    public init(transcribe: ItemPhase? = nil, proofread: ItemPhase? = nil, structure: ItemPhase? = nil,
                repeated: Bool = false, hasDuplicate: Bool = false, transcribeRedoFailed: Bool = false,
                postRedoFailed: Bool = false) {
        self.transcribe = transcribe
        self.proofread = proofread
        self.structure = structure
        self.repeated = repeated
        self.hasDuplicate = hasDuplicate
        self.transcribeRedoFailed = transcribeRedoFailed
        self.postRedoFailed = postRedoFailed
    }
}

/// 主ボタンの対象、表示、押せない理由
public struct RunButton: Equatable, Sendable {
    public var targets: [String]
    public var title: String
    public var blocker: String?

    public init(targets: [String], title: String, blocker: String?) {
        self.targets = targets
        self.title = title
        self.blocker = blocker
    }
}

public enum ListFilter: CaseIterable, Sendable {
    case all, todo, attention, failed

    public func matches(_ state: ItemState, proofreadEnabled: Bool, structureEnabled: Bool) -> Bool {
        let post = [proofreadEnabled ? state.proofread : .done, structureEnabled ? state.structure : .done]
        switch self {
        case .all:
            return true
        case .todo:
            return ([state.transcribe] + post).contains { !RunPlan.isDone($0) }
        case .attention:
            return state.repeated
        case .failed:
            if state.transcribeRedoFailed || state.postRedoFailed { return true }
            if [state.transcribe, state.proofread, state.structure].contains(where: RunPlan.isFailed) { return true }
            return state.proofread == .doneWithoutOCR || state.structure == .doneWithoutOCR
        }
    }
}

/// 画面の実行ボタンと一覧の判定
public enum RunPlan {
    static func isDone(_ phase: ItemPhase?) -> Bool {
        phase == .done || phase == .doneWithoutOCR
    }

    static func isFailed(_ phase: ItemPhase?) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    /// checked は、絞り込みで隠れた項目も含むチェックした全件
    public static func transcribe(checked: [(id: String, state: ItemState)], redo: Bool, isRunning: Bool,
                                  engineReady: Bool) -> RunButton {
        let targets = checked.filter { !$0.state.hasDuplicate && (redo || $0.state.transcribe != .done) }.map(\.id)
        let blocker: String?
        if isRunning {
            blocker = "実行中は開始できません。"
        } else if checked.isEmpty {
            blocker = "一覧で項目を選んでください。"
        } else if !engineReady {
            blocker = "選択中の音声認識は使えません。"
        } else if targets.isEmpty {
            blocker = "選んだ項目は文字起こし済みです。"
        } else {
            blocker = nil
        }
        return button(targets, blocker, ready: "\(targets.count)件を文字起こし", blocked: "文字起こしを開始")
    }

    public static func postProcess(checked: [(id: String, state: ItemState)], proofreadEnabled: Bool,
                                   structureEnabled: Bool, aiBlocker: String?, redo: Bool,
                                   isRunning: Bool) -> RunButton {
        // 構成を実行するなら構成、しないなら校正が最後の工程。OCRなしの完了はやり直す
        let targets = checked.filter {
            redo || (structureEnabled ? $0.state.structure : $0.state.proofread) != .done
        }.map(\.id)
        let waiting = checked.filter { $0.state.transcribe != .done }.count
        let blocker: String?
        if isRunning {
            blocker = "実行中は開始できません。"
        } else if checked.isEmpty {
            blocker = "一覧で項目を選んでください。"
        } else if !proofreadEnabled && !structureEnabled {
            blocker = "校正か文章構成のAIを選んでください。"
        } else if let aiBlocker {
            blocker = aiBlocker
        } else if waiting > 0 {
            blocker = "文字起こしがまだの項目が\(waiting)件あります。先に文字起こししてください。"
        } else if targets.isEmpty {
            blocker = "選んだ項目は完了済みです。作り直す場合は「完了済みも作り直す」を選んでください。"
        } else {
            blocker = nil
        }
        return button(targets, blocker, ready: "\(targets.count)件を校正・構成", blocked: "校正・構成を開始")
    }

    private static func button(_ targets: [String], _ blocker: String?, ready: String, blocked: String) -> RunButton {
        guard let blocker else { return RunButton(targets: targets, title: ready, blocker: nil) }
        return RunButton(targets: [], title: blocked, blocker: blocker)
    }

    /// 見出しのチェック。表示中がすべてチェック済みなら外し、違えば付ける。隠れた項目は変えない
    public static func toggleVisible(checked: Set<String>, visible: [String]) -> Set<String> {
        visible.allSatisfy(checked.contains) ? checked.subtracting(visible) : checked.union(visible)
    }

    /// 文字起こしを作り直すと上書きする件数
    public static func overwriteCount(transcribe states: [ItemState]) -> Int {
        states.filter { $0.transcribe == .done }.count
    }

    /// 後処理を作り直すと、実行する工程の結果を上書きする件数
    public static func overwriteCount(post states: [ItemState], proofreadEnabled: Bool, structureEnabled: Bool) -> Int {
        states.filter {
            (proofreadEnabled && isDone($0.proofread)) || (structureEnabled && isDone($0.structure))
        }.count
    }

    /// 後処理で完成品を書き直す(人の直しを上書きする)対象。並びは対象の順。
    /// 作り直しか、使う工程のどれかが完了でなければ書き直す。OCRなしの完了は、やり直すので完了に含めない
    public static func handEditedOverwrites(post targets: [(id: String, state: ItemState)], handEdited: Set<String>,
                                            redo: Bool, proofreadEnabled: Bool, structureEnabled: Bool) -> [String] {
        targets.filter { target in
            guard handEdited.contains(target.id) else { return false }
            return redo || (proofreadEnabled && target.state.proofread != .done)
                || (structureEnabled && target.state.structure != .done)
        }.map(\.id)
    }

    /// 対象のうち、成功しなかったもの。並びは対象の順
    public static func remaining(targets: [String], succeeded: [String]) -> [String] {
        let done = Set(succeeded)
        return targets.filter { !done.contains($0) }
    }
}
