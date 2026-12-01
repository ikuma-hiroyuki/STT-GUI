import STTCore
import SwiftUI

/// 実行ファイルのパスの指定と、ユーザー登録のコマンド
struct SettingsSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var paths: [String: String] = [:]
    @State private var commands: [UserCommand] = []
    @State private var draft = UserCommand(name: "", model: "", template: "")
    @State private var error: String?

    private static let keys: [(key: String, title: String)] = [
        ("python", "Python"), ("hfHome", "Hugging Face のキャッシュ"), ("ffmpeg", "ffmpeg"),
        ("sensevoiceBinary", "SenseVoice の実行ファイル"), ("codex", "codex"), ("claude", "claude"), ("agy", "agy"), ("ollama", "ollama"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("パスの指定(空欄なら自動で探します)").font(.headline)
            Grid(alignment: .leading) {
                ForEach(Self.keys, id: \.key) { item in
                    GridRow {
                        Text(item.title)
                        TextField("自動", text: Binding(
                            get: { paths[item.key] ?? "" }, set: { paths[item.key] = $0 }))
                    }
                }
            }
            Divider()
            Text("ユーザー登録のコマンド").font(.headline)
            Text("{input} {output_txt} {output_json} が実際のパスに置き換わります。シェルは使いません。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(commands, id: \.name) { command in
                HStack {
                    Text("\(command.name)(\(command.model)): \(command.template)")
                        .lineLimit(1).truncationMode(.middle).help(command.template)
                    Spacer()
                    Button("削除") { commands.removeAll { $0.name == command.name } }
                }
            }
            HStack {
                TextField("名前", text: $draft.name).frame(width: 130)
                TextField("モデル名", text: $draft.model).frame(width: 130)
                TextField("例: /path/to/tool --in {input} --out {output_txt}", text: $draft.template)
                Button("追加") { add() }
                    .disabled(draft.name.isEmpty || draft.model.isEmpty || draft.template.isEmpty)
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Button("学習材料を管理…") { openWindow(id: "learning") }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 720)
        .onAppear {
            paths = model.settings.overrides.values
            commands = model.settings.userCommands
        }
    }

    private func add() {
        if commands.contains(where: { $0.name == draft.name }) {
            error = "同じ名前のコマンドがあります"
            return
        }
        do {
            _ = try CommandTemplate.arguments(draft.template, values: [:])
        } catch {
            self.error = error.localizedDescription
            return
        }
        commands.append(draft)
        draft = UserCommand(name: "", model: "", template: "")
        error = nil
    }

    private func save() {
        model.settings.overrides.values = paths.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
        model.settings.userCommands = commands
        model.reloadEngines()
        dismiss()
    }
}
