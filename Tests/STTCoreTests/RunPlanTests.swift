import Foundation
import Testing
@testable import STTCore

private func state(_ transcribe: ItemPhase? = .done, proofread: ItemPhase? = nil, structure: ItemPhase? = nil,
                   repeated: Bool = false, duplicate: Bool = false, transcribeRedoFailed: Bool = false,
                   postRedoFailed: Bool = false) -> ItemState {
    ItemState(transcribe: transcribe, proofread: proofread, structure: structure, repeated: repeated,
              hasDuplicate: duplicate, transcribeRedoFailed: transcribeRedoFailed, postRedoFailed: postRedoFailed)
}

private func transcribe(_ checked: [(String, ItemState)], redo: Bool = false, running: Bool = false,
                        ready: Bool = true) -> RunButton {
    RunPlan.transcribe(checked: checked, redo: redo, isRunning: running, engineReady: ready)
}

private func post(_ checked: [(String, ItemState)], proofread: Bool = true, structure: Bool = true,
                  blocker: String? = nil, redo: Bool = false, running: Bool = false) -> RunButton {
    RunPlan.postProcess(checked: checked, proofreadEnabled: proofread, structureEnabled: structure,
                        aiBlocker: blocker, redo: redo, isRunning: running)
}

private func blocked(_ title: String, _ reason: String) -> RunButton {
    RunButton(targets: [], title: title, blocker: reason)
}

@Suite struct RunPlanTests {
    @Test func 文字起こしの対象は未完了か作り直しで重複は除く() {
        let checked = [("a", state(.done)), ("b", state(nil)), ("c", state(.failed("x"))),
                       ("d", state(nil, duplicate: true))]
        #expect(transcribe(checked) == RunButton(targets: ["b", "c"], title: "2件を文字起こし", blocker: nil))
        #expect(transcribe(checked, redo: true).targets == ["a", "b", "c"])
    }

    @Test func 文字起こしを押せない理由は上から順に出す() {
        let title = "文字起こしを開始"
        #expect(transcribe([], running: true, ready: false) == blocked(title, "実行中は開始できません。"))
        #expect(transcribe([], ready: false) == blocked(title, "一覧で項目を選んでください。"))
        #expect(transcribe([("a", state(.done))], ready: false) == blocked(title, "選択中の音声認識は使えません。"))
        #expect(transcribe([("a", state(.done))]) == blocked(title, "選んだ項目は文字起こし済みです。"))
    }

    @Test func 後処理の対象は最後の工程が未完了か作り直し() {
        let checked = [("a", state(proofread: .done, structure: .done)),
                       ("b", state(proofread: .done)),
                       ("c", state(proofread: .done, structure: .doneWithoutOCR))]
        #expect(post(checked) == RunButton(targets: ["b", "c"], title: "2件を校正・構成", blocker: nil))
        #expect(post(checked, redo: true).targets == ["a", "b", "c"])
        // 構成がなしなら校正が最後の工程
        #expect(post(checked, structure: false).blocker
                == "選んだ項目は完了済みです。作り直す場合は「完了済みも作り直す」を選んでください。")
    }

    @Test func 後処理を押せない理由は上から順に出す() {
        let title = "校正・構成を開始"
        let pending = [("a", state(nil)), ("b", state(.failed("x"))), ("c", state(.done))]
        #expect(post([], proofread: false, structure: false, blocker: "理由", running: true)
                == blocked(title, "実行中は開始できません。"))
        #expect(post([], proofread: false, structure: false, blocker: "理由") == blocked(title, "一覧で項目を選んでください。"))
        #expect(post(pending, proofread: false, structure: false, blocker: "理由")
                == blocked(title, "校正か文章構成のAIを選んでください。"))
        #expect(post(pending, blocker: "理由") == blocked(title, "理由"))
        #expect(post(pending) == blocked(title, "文字起こしがまだの項目が2件あります。先に文字起こししてください。"))
        #expect(post([("a", state(proofread: .done, structure: .done))])
                == blocked(title, "選んだ項目は完了済みです。作り直す場合は「完了済みも作り直す」を選んでください。"))
    }

    @Test func 絞り込みで隠れた項目も対象に数える() {
        // checked は画面の表示に関係なく、チェックした全件を渡す
        let checked = [("a", state(nil)), ("b", state(nil, repeated: true))]
        #expect(!ListFilter.attention.matches(checked[0].1, proofreadEnabled: true, structureEnabled: true))
        #expect(transcribe(checked).targets == ["a", "b"])
    }

    @Test func 絞り込み() {
        func matches(_ filter: ListFilter, _ s: ItemState, proofread: Bool = true, structure: Bool = true) -> Bool {
            filter.matches(s, proofreadEnabled: proofread, structureEnabled: structure)
        }
        #expect(ListFilter.allCases == [.all, .todo, .attention, .failed])
        #expect(matches(.all, state(nil)))
        // 未処理: 有効な工程のどれかが終わっていない
        #expect(matches(.todo, state(nil), proofread: false, structure: false))
        #expect(!matches(.todo, state(), proofread: false, structure: false))
        #expect(matches(.todo, state()))
        #expect(!matches(.todo, state(proofread: .done, structure: .doneWithoutOCR)))
        #expect(matches(.todo, state(proofread: .done)))
        #expect(!matches(.todo, state(proofread: .done), structure: false))
        #expect(matches(.attention, state(repeated: true)))
        #expect(!matches(.attention, state()))
        #expect(matches(.failed, state(.failed("x"))))
        #expect(matches(.failed, state(proofread: .failed("x"))))
        #expect(matches(.failed, state(proofread: .done, structure: .doneWithoutOCR)))
        #expect(matches(.failed, state(transcribeRedoFailed: true)))
        #expect(matches(.failed, state(postRedoFailed: true)))
        #expect(!matches(.failed, state(proofread: .done, structure: .done)))
    }

    @Test func 見出しのチェックは表示中の項目だけを変える() {
        #expect(RunPlan.toggleVisible(checked: ["隠"], visible: ["a", "b"]) == ["隠", "a", "b"])
        #expect(RunPlan.toggleVisible(checked: ["隠", "a"], visible: ["a", "b"]) == ["隠", "a", "b"])
        #expect(RunPlan.toggleVisible(checked: ["隠", "a", "b"], visible: ["a", "b"]) == ["隠"])
        #expect(RunPlan.toggleVisible(checked: ["隠"], visible: []) == ["隠"])
    }

    @Test func 上書きの確認が要る件数() {
        let states = [state(.done, proofread: .done, structure: .done), state(.done, proofread: .doneWithoutOCR),
                      state(nil), state(.failed("x"))]
        #expect(RunPlan.overwriteCount(transcribe: states) == 2)
        #expect(RunPlan.overwriteCount(post: states, proofreadEnabled: true, structureEnabled: true) == 2)
        #expect(RunPlan.overwriteCount(post: states, proofreadEnabled: false, structureEnabled: true) == 1)
        #expect(RunPlan.overwriteCount(post: states, proofreadEnabled: false, structureEnabled: false) == 0)
    }

    @Test func 人の直しを上書きするのは完成品を書き直す項目だけ() {
        let targets: [(id: String, state: ItemState)] = [
            ("完了", state(proofread: .done, structure: .done)),
            ("構成がまだ", state(proofread: .done)),
            ("OCRなし", state(proofread: .done, structure: .doneWithoutOCR)),
            ("直しなし", state(proofread: .done)),
        ]
        let edited: Set = ["完了", "構成がまだ", "OCRなし"]
        func overwrites(redo: Bool = false, proofread: Bool = true, structure: Bool = true) -> [String] {
            RunPlan.handEditedOverwrites(post: targets, handEdited: edited, redo: redo,
                                         proofreadEnabled: proofread, structureEnabled: structure)
        }
        // OCRなしの完了は、やり直して完成品を書き直す
        #expect(overwrites() == ["構成がまだ", "OCRなし"])
        #expect(overwrites(redo: true) == ["完了", "構成がまだ", "OCRなし"])
        // 構成がなしなら、校正が完了の項目は書き直さない
        #expect(overwrites(structure: false).isEmpty)
    }

    @Test func 編集中の照合は同じ出力先で対象に含まれる項目だけ() {
        let editing: Set = [ResultRef(outputRoot: "/out", inputRoot: "/in", title: "a"),
                            ResultRef(outputRoot: "/別", inputRoot: "/in", title: "b")]
        #expect(ResultRef.isEditing(editing, outputRoot: "/out", titles: ["a", "c"]))
        #expect(!ResultRef.isEditing(editing, outputRoot: "/out", titles: ["b", "c"]))
        #expect(!ResultRef.isEditing(editing, outputRoot: "/別", titles: ["a"]))
    }
}
