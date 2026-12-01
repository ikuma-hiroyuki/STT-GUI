import STTCore
import SwiftUI

private enum Column {
    static let transcribe: CGFloat = 108
    static let post: CGFloat = 108
}

/// 項目の一覧と、下の帯
struct ItemListView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var showsUnsupported = false
    @State private var showsLog = false

    var body: some View {
        VStack(spacing: 0) {
            if model.inputFolder == nil {
                emptyState
            } else {
                toolbar
                notices
                columnHeader
                Divider()
                list
                retryBanner
                redoFailureBanner
                if model.isRunning { runningBar }
                Divider()
                footer
                if showsLog { logView }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder").font(.system(size: 40)).foregroundStyle(.blue).accessibilityHidden(true)
            Text("音声や動画のフォルダを、ここにドロップ").font(.title2.bold())
            Text("出力先は、そのフォルダの中の「STT-GUI出力」になります。").foregroundStyle(.secondary)
            Button("フォルダを選ぶ…") { model.chooseFolder(isOutput: false) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 2, dash: [8, 6])))
        .padding(24)
    }

    private var toolbar: some View {
        HStack {
            Picker("表示する項目", selection: $model.filter) {
                ForEach(ListFilter.allCases, id: \.self) { filter in
                    Text("\(name(filter)) \(model.count(filter))").tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            TextField("タイトルを検索", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func name(_ filter: ListFilter) -> String {
        switch filter {
        case .all: return "すべて"
        case .todo: return "未処理"
        case .attention: return "要確認"
        case .failed: return "失敗"
        }
    }

    @ViewBuilder
    private var notices: some View {
        if model.message != nil || !model.unsupported.isEmpty {
            HStack {
                if let message = model.message {
                    Text(message).foregroundStyle(.red)
                }
                Spacer()
                if !model.unsupported.isEmpty {
                    Button("対象外の音声・動画 \(model.unsupported.count)件") { showsUnsupported = true }
                        .foregroundStyle(.orange)
                        .help("対応していない形式なので、一覧に出していません")
                        .popover(isPresented: $showsUnsupported) { unsupportedList }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 6)
        }
    }

    private var unsupportedList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(model.unsupported, id: \.self) { Text($0).textSelection(.enabled) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 420, height: min(CGFloat(model.unsupported.count) * 22 + 24, 320))
    }

    private var columnHeader: some View {
        let visible = model.visibleItems
        let allChecked = !visible.isEmpty && visible.allSatisfy { model.checked.contains($0.id) }
        return HStack(spacing: 8) {
            Toggle("表示中をすべて選択", isOn: Binding(get: { allChecked }, set: { _ in model.toggleVisible() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(model.isRunning || visible.isEmpty)
            Text(model.checked.isEmpty ? "タイトル" : "\(model.checked.count)件を選択中")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("文字起こし").frame(width: Column.transcribe, alignment: .leading)
            Text("校正").frame(width: Column.post, alignment: .leading)
            Text("構成").frame(width: Column.post, alignment: .leading)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private var list: some View {
        let visible = model.visibleItems
        return List(visible, selection: $model.selection) { item in row(item) }
            // ダブルクリックでも結果を開く
            .contextMenu(forSelectionType: String.self, menu: { _ in }, primaryAction: { ids in
                if let id = ids.first { openResult(id) }
            })
            // 絞り込みや検索で隠れた行は、選択を解除する
            .onChange(of: visible.map(\.id)) { _, ids in
                if let selection = model.selection, !ids.contains(selection) { model.selection = nil }
            }
            .overlay {
                if visible.isEmpty && !model.items.isEmpty {
                    Text("条件に合う項目はありません。表示を「すべて」に戻すか、検索の文字を消してください。")
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .frame(minHeight: 200)
    }

    private func row(_ item: MediaItem) -> some View {
        let transcribe = transcribeCell(item)
        var proofread = cell(model.proofreadPhases[item.id], redoError: model.proofreadRedoErrors[item.id])
        var structure = cell(model.structurePhases[item.id], redoError: model.structureRedoErrors[item.id])
        // 人の直しは完成品のもとになる最後の工程の欄に出す
        if model.handEdited.contains(item.id) {
            if model.settings.structurer != nil { structure.markHandEdited() } else { proofread.markHandEdited() }
        }
        let details = [("文字起こし", transcribe), ("校正", proofread), ("構成", structure)]
            .compactMap { name, cell in cell.detail.map { "\(name): \($0)" } }
        return HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { model.checked.contains(item.id) },
                set: { on in if on { model.checked.insert(item.id) } else { model.checked.remove(item.id) } }
            )) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
            }
            .toggleStyle(.checkbox)
            .disabled(model.isRunning)
            .frame(maxWidth: .infinity, alignment: .leading)
            StageCell(name: "文字起こし", cell: transcribe).frame(width: Column.transcribe, alignment: .leading)
            StageCell(name: "校正", cell: proofread).frame(width: Column.post, alignment: .leading)
            StageCell(name: "構成", cell: structure).frame(width: Column.post, alignment: .leading)
            if model.selection == item.id {
                Button("結果を開く") { openResult(item.id) }.controlSize(.small)
            }
        }
        .help(details.isEmpty ? item.title : details.joined(separator: "\n"))
    }

    private func openResult(_ title: String) {
        guard let ref = model.resultRef(title) else { return }
        openWindow(id: "result", value: ref)
    }

    private func transcribeCell(_ item: MediaItem) -> Cell {
        let phase = model.transcribePhases[item.id]
        if phase == .done, model.transcribeRedoErrors[item.id] == nil, let found = model.repetitions[item.id] {
            return Cell(text: "! 要確認", color: .orange,
                        detail: "「\(found.phrase)」が\(found.count)回続いています。後処理でAIに送る前に、文字起こしを確認してください")
        }
        return cell(phase, redoError: model.transcribeRedoErrors[item.id])
    }

    private func cell(_ phase: ItemPhase?, redoError: String?) -> Cell {
        if let redoError {
            return Cell(text: "! 作り直し失敗", color: .orange, detail: "前の結果は残っています。\(redoError)")
        }
        switch phase {
        case nil, .pending: return Cell(text: "—", color: .secondary, label: "未処理")
        case .running(let detail): return Cell(text: "● 処理中", color: .blue, detail: detail)
        case .done: return Cell(text: "✓ 完了", color: .green)
        case .doneWithoutOCR:
            return Cell(text: "! OCRなし", color: .orange, detail: "OCRなしで完了しました。「失敗」の表示から再試行できます")
        case .failed(let reason): return Cell(text: "× 失敗", color: .red, detail: reason)
        }
    }

    @ViewBuilder
    private var retryBanner: some View {
        let transcribe = model.transcribeRetryItems
        let post = model.postProcessRetryItems
        if model.filter == .failed && !(transcribe.isEmpty && post.isEmpty) {
            banner("失敗した項目が\(Set((transcribe + post).map(\.id)).count)件あります") {
                if !transcribe.isEmpty {
                    Button(post.isEmpty ? "失敗を再試行" : "文字起こしの失敗を再試行") {
                        model.requestTranscribe(transcribe, redo: false)
                    }
                    .disabled(model.isRunning || model.isLoadingPhases || model.engineStatus != .ready)
                }
                if !post.isEmpty {
                    Button(transcribe.isEmpty ? "失敗を再試行" : "後処理の失敗を再試行") {
                        model.requestPostProcess(post, redo: false)
                    }
                    .disabled(model.isRunning || model.isLoadingPhases || model.postAIBlocker != nil)
                    .help(model.postAIBlocker ?? "失敗した項目と、OCRなしで完了した項目をやり直します")
                }
            }
        }
    }

    @ViewBuilder
    private var redoFailureBanner: some View {
        let transcribe = model.transcribeRedoFailedItems
        let post = model.postRedoFailedItems
        if !(transcribe.isEmpty && post.isEmpty) {
            banner("作り直しに失敗した項目が\(Set((transcribe + post).map(\.id)).count)件あります。前の結果は残っています。") {
                Button("表示") { model.filter = .failed }
                Button("閉じる") { model.dismissRedoFailures() }
                    .disabled(model.isRunning || model.isLoadingPhases)
                    .help("前の結果をそのまま使い、「作り直し失敗」の表示を消します")
                if !transcribe.isEmpty {
                    Button(post.isEmpty ? "作り直しを再試行" : "文字起こしの作り直しを再試行") {
                        model.requestTranscribe(transcribe, redo: true)
                    }
                    .disabled(model.isRunning || model.isLoadingPhases || model.engineStatus != .ready)
                }
                if !post.isEmpty {
                    Button(transcribe.isEmpty ? "作り直しを再試行" : "校正・構成の作り直しを再試行") {
                        model.requestPostProcess(post, redo: true)
                    }
                    .disabled(model.isRunning || model.isLoadingPhases || model.postAIBlocker != nil)
                    .help(model.postAIBlocker ?? "失敗した項目だけを作り直します")
                }
            }
        }
    }

    private func banner(_ text: String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack {
            Text(text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            buttons().fixedSize()
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.red.opacity(0.1))
    }

    private var runningBar: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text("\(model.runningStage == .transcribe ? "文字起こし中" : "後処理中") \(model.progress.done) / \(model.progress.total)件")
                        .bold()
                    Text(detail(at: context.date))
                        .foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("停止") { model.stop() }
                }
                ProgressView(value: Double(model.progress.done + model.progress.failed),
                             total: Double(max(model.progress.total, 1)))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func detail(at now: Date) -> String {
        var parts: [String] = []
        if model.progress.failed > 0 { parts.append("失敗 \(model.progress.failed)") }
        if let current = model.progress.current, let started = model.progress.currentStartedAt {
            parts.append("処理中: \(current) (経過 \(clock(now.timeIntervalSince(started))))")
            if let remaining = model.progress.estimatedRemaining { parts.append("残り約 \(clock(remaining))") }
        }
        return parts.joined(separator: "  ")
    }

    private func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }

    private var footer: some View {
        HStack {
            Button(showsLog ? "ログを隠す" : "ログを表示") { showsLog.toggle() }
            // ログを閉じていても、停止の理由などに気づけるようにする
            Text(showsLog ? "" : model.logLines.last ?? "")
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .help(model.logLines.last ?? "")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("再読み込み") { model.rescan() }.disabled(model.isRunning)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(model.logLines.enumerated()), id: \.offset) { index, line in
                        Text(line).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).id(index)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { proxy.scrollTo(model.logLines.count - 1, anchor: .bottom) }
            .onChange(of: model.logLines.count) { _, count in proxy.scrollTo(count - 1, anchor: .bottom) }
        }
        .frame(height: 120)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct Cell {
    var text: String
    var color: Color
    /// 行に重ねると読める説明
    var detail: String?
    /// 読み上げる言葉。省くと、記号を除いた表示
    var label: String?

    var spoken: String {
        label ?? String(text.drop { "✓!×● ".contains($0) })
    }

    mutating func markHandEdited() {
        let spoken = spoken
        text += "・直しあり"
        label = spoken + "・直しあり"
        detail = [detail, "完成品に人の直しがあります"].compactMap { $0 }.joined(separator: "。")
    }
}

private struct StageCell: View {
    let name: String
    let cell: Cell

    var body: some View {
        Text(cell.text)
            .font(.callout)
            .foregroundStyle(cell.color)
            .lineLimit(1)
            .accessibilityLabel("\(name): \(cell.spoken)")
    }
}
