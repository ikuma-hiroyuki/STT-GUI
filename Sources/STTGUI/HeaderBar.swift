import STTCore
import SwiftUI

/// 対象フォルダと出力先。クリックで選び、ドロップでも指定できる
struct HeaderBar: View {
    @ObservedObject var model: AppModel
    @Binding var showsSettings: Bool
    let setTargeted: (DropArea, Bool) -> Void
    let finishDrop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            well(.headerInput, target: .input, title: "対象フォルダ(ドロップ可)", icon: "folder",
                 label: model.inputFolder?.lastPathComponent ?? "未選択", url: model.inputFolder)
                .frame(maxWidth: 260)
            well(.headerOutput, target: .output, title: "出力先(ドロップ可)", icon: "square.and.arrow.down.on.square",
                 label: outputLabel, url: model.outputFolder)
                .frame(maxWidth: 320)
            if model.inputFolder != nil {
                Text("\(model.items.count)件").foregroundStyle(.secondary).fixedSize()
            }
            Spacer()
            Button("完成品フォルダを開く") { model.openFinishedFolder() }
                .disabled(model.finishedFolder == nil)
                .help(model.finishedFolder.map { "Finderで開きます: \($0.path)" }
                      ?? "完成品はまだありません。後処理が終わると作られます")
            Button("詳細設定…") { showsSettings = true }
                .disabled(model.isRunning)
                .help("実行ファイルのパスと、ユーザー登録のコマンドを設定します")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var outputLabel: String {
        guard let output = model.outputFolder, let input = model.inputFolder else {
            return "対象を指定すると決まります"
        }
        // 対象の中なら、対象の名前から書く
        if output.path.hasPrefix(input.path + "/") {
            return input.lastPathComponent + output.path.dropFirst(input.path.count)
        }
        return (output.path as NSString).abbreviatingWithTildeInPath
    }

    private func well(_ area: DropArea, target: FolderDrop.Target, title: String, icon: String, label: String,
                      url: URL?) -> some View {
        Button {
            model.chooseFolder(isOutput: target == .output)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.title3).foregroundStyle(.blue).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Text(label).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .help(url.map { "\($0.path)\nクリックで選択。フォルダをここにドロップしても指定できます" }
              ?? "クリックで選択。フォルダをここにドロップしても指定できます")
        // 押せないときもドロップは受けて、理由を出す
        .disabled(model.isRunning || (target == .output && model.inputFolder == nil))
        .dropDestination(for: URL.self) { urls, _ in
            finishDrop()
            model.drop(urls, as: target)
            return true
        } isTargeted: { setTargeted(area, $0) }
    }
}
