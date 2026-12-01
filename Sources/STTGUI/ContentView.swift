import STTCore
import SwiftUI

/// ドラッグしたフォルダが重なっている場所
enum DropArea: Hashable {
    case content, headerInput, headerOutput
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var showsSettings = false
    @State private var targeted: Set<DropArea> = []
    @State private var showsZones = false
    @State private var hover = DropHover()
    @State private var contentSize = CGSize.zero

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(model: model, showsSettings: $showsSettings, setTargeted: setTargeted, finishDrop: finishDrop)
            Divider()
            if let error = model.dropError {
                dropErrorBanner(error)
            }
            HStack(spacing: 0) {
                ItemListView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                InspectorView(model: model)
                    .frame(width: InspectorView.width)
            }
            .overlay {
                // 対象が未選択のときは、一覧の場所そのものが受け皿になる
                if showsZones && !model.isRunning && model.inputFolder != nil { dropZones }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
            // 上の2つの欄より下の受け口は、これ1つだけにする。ドラッグ中に現れる受け口は常にある受け口の
            // 奥に作られ、macOS は手前を選ぶので、受け皿ごとに受け口を置くと落とせない
            .onDrop(of: [.fileURL], delegate: ContentDrop(change: changeHover, perform: dropOnContent))
        }
        .frame(minWidth: 1080, minHeight: 720)
        .task { await model.start() }
        // 別の場所へ重なりが移る一瞬で受け皿が点滅しないよう、少し待ってから消す
        .task(id: targeted.isEmpty) {
            if !targeted.isEmpty {
                showsZones = true
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { showsZones = false }
        }
        .sheet(isPresented: $showsSettings) { SettingsSheet(model: model) }
        .alert(model.pending?.title ?? "", isPresented: Binding(
            get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }
        ), presenting: model.pending) { pending in
            Button(pending.button, role: pending.destructive ? .destructive : nil) { pending.action() }
            Button("キャンセル", role: .cancel) {}
        } message: { pending in
            Text(pending.message)
        }
    }

    private func setTargeted(_ area: DropArea, _ on: Bool) {
        if on { targeted.insert(area) } else { targeted.remove(area) }
    }

    private func finishDrop() {
        targeted = []
        showsZones = false
    }

    private func changeHover(_ change: (inout DropHover) -> Void) {
        change(&hover)
        setTargeted(.content, hover.location != nil)
    }

    /// 上の欄より下に落とした。受け付けないなら nil
    private func dropTarget(at point: CGPoint) -> FolderDrop.Target? {
        // 実行中は、理由を出すために受ける
        if model.isRunning { return .input }
        // 対象が未選択なら、右側を除く一覧の場所が受け皿
        if model.inputFolder == nil { return point.x < contentSize.width - InspectorView.width ? .input : nil }
        return FolderDrop.zone(at: point, in: contentSize)
    }

    private func dropOnContent(_ providers: [NSItemProvider], at point: CGPoint) -> Bool {
        let target = dropTarget(at: point)
        changeHover { $0.drop() }
        finishDrop()
        guard let target else { return false }
        Task {
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.url(from: provider) { urls.append(url) }
            }
            model.drop(urls, as: target)
        }
        return true
    }

    private static func url(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private func dropErrorBanner(_ error: String) -> some View {
        HStack {
            Text(error).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            Button("閉じる") { model.dropError = nil }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.red.opacity(0.1))
    }

    private var dropZones: some View {
        VStack(spacing: 0) {
            HStack(spacing: FolderDrop.zoneSpacing) {
                dropZone(.input, title: "対象フォルダにする", text: "文字起こしする音声や動画のフォルダ",
                         note: "出力先は、その中の「STT-GUI出力」に戻り、\n一覧の選択は解除されます。")
                dropZone(.output, title: "出力先にする", text: "完成品と中間ファイルを保存するフォルダ",
                         note: "対象フォルダは変わりません。")
            }
            Text("どちらかにフォルダを1つドロップします。上の欄にも直接ドロップできます。画面の外に出すと取り消せます。")
                .foregroundStyle(.secondary)
                .frame(height: FolderDrop.zoneNoteHeight)
        }
        .padding(FolderDrop.zoneMargin)
        .background(.regularMaterial)
    }

    private func dropZone(_ target: FolderDrop.Target, title: String, text: String, note: String) -> some View {
        let active = hover.location.flatMap { FolderDrop.zone(at: $0, in: contentSize) } == target
        return VStack(spacing: 10) {
            Text(title).font(.title2.bold())
            Text(text)
            Text(note).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(active ? Color.blue.opacity(0.15) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(active ? Color.blue : Color.secondary, style: StrokeStyle(lineWidth: 2, dash: [8, 6])))
    }
}

/// 重なりの変化を知らせ、落とされたものを渡す
private struct ContentDrop: DropDelegate {
    let change: ((inout DropHover) -> Void) -> Void
    let perform: ([NSItemProvider], CGPoint) -> Bool

    func dropEntered(info: DropInfo) {
        change { $0.enter(info.location) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        change { $0.update(info.location) }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        change { $0.exit() }
    }

    func performDrop(info: DropInfo) -> Bool {
        perform(info.itemProviders(for: [.fileURL]), info.location)
    }
}
