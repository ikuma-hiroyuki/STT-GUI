import AppKit
import STTCore
import SwiftUI

private enum LearningFilter: String, CaseIterable, Identifiable {
    case all = "すべて"
    case proofread = "校正"
    case structure = "文章構成"
    var id: Self { self }

    func includes(_ example: LearnedExample) -> Bool {
        switch self {
        case .all: true
        case .proofread: example.kind.stage == .proofread
        case .structure: example.kind.stage == .structure
        }
    }
}

/// 人の直しから学んだ例を確かめ、使うかどうか、削除、指示に渡す上限を変える
struct LearningWindow: View {
    private static let limitRange = 1...200

    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var filter: LearningFilter = .all
    /// この窓での変更を保存できなかった理由
    @State private var saveError: String?

    /// 新しい順。指示に渡す例を選ぶ順と同じ
    private var rows: [LearnedExample] {
        model.learning.examples.filter(filter.includes).sorted { $0.date > $1.date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            explanation
            notices
            controls
            table
            footer
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 420)
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("人の直しから学んだ例").font(.title2.bold())
            Text("""
                完成品を直して保存すると、学ぶと選んだ違いがここに加わります。次の校正と文章構成では「過去に人が直した例」としてAIに渡します。\
                どのフォルダの処理にも使います。外部のAIを使うと、この例も一緒に送ります。\
                人が直した完成品を後処理で上書きする前に、自動で抜き出した例も含まれます。実行中に変えた内容は、次の実行から効きます。
                """)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var notices: some View {
        if let notice = model.learningNotice {
            warning(notice)
        }
        if model.learningSaveDisabled {
            warning("この起動中は、使うかどうか、削除、上限を変えられません。")
        }
        if let saveError {
            warning(saveError)
        }
    }

    private func warning(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var controls: some View {
        HStack {
            Picker("絞り込み", selection: $filter) {
                ForEach(LearningFilter.allCases) { item in
                    Text("\(item.rawValue) \(model.learning.examples.filter(item.includes).count)").tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            Text("指示に渡す例の上限")
            TextField("指示に渡す例の上限", value: limit, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 60)
                .disabled(model.learningSaveDisabled)
            Text("件(1〜200)").foregroundStyle(.secondary)
        }
        .help("新しい順に渡します。校正と文章構成で別々に数えます")
    }

    private var limit: Binding<Int> {
        Binding(
            get: { model.learning.limit },
            set: { value in
                let clamped = min(max(value, Self.limitRange.lowerBound), Self.limitRange.upperBound)
                guard clamped != model.learning.limit else { return }
                update { $0.limit = clamped }
            })
    }

    private var table: some View {
        Table(rows) {
            TableColumn("使う") { example in
                Toggle("使う", isOn: Binding(
                    get: { example.enabled },
                    set: { on in update { $0.setEnabled(on, id: example.id) } }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(model.learningSaveDisabled)
            }
            .width(36)
            TableColumn("種類") { example in
                Text(example.kind.title)
            }
            .width(90)
            TableColumn("直す前 → 直した後") { example in
                difference(example)
            }
            .width(min: 260, ideal: 460)
            TableColumn("直した項目") { example in
                Text(example.title).lineLimit(1).truncationMode(.middle).help("\(example.title)\n\(example.folder)")
            }
            .width(min: 80, ideal: 120)
            TableColumn("日付") { example in
                Text(example.date.formatted(date: .numeric, time: .omitted))
            }
            .width(80)
            TableColumn("削除") { example in
                Button("削除") { update { $0.remove(id: example.id) } }
                    .buttonStyle(.link)
                    .disabled(model.learningSaveDisabled)
            }
            .width(40)
        }
        .overlay {
            if rows.isEmpty {
                Text("例はまだありません").foregroundStyle(.secondary)
            }
        }
    }

    private func difference(_ example: LearnedExample) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            excerpt(example.before, color: .orange)
            Text("→").foregroundStyle(.secondary)
            excerpt(example.after, color: .blue)
        }
        .padding(.vertical, 2)
    }

    /// 改行は見える印にする
    private func excerpt(_ text: String, color: Color) -> some View {
        Text(text.replacingOccurrences(of: "\n", with: "⏎"))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.22)))
            .textSelection(.enabled)
    }

    private var footer: some View {
        HStack {
            Text("保存場所: \(LearningStore.defaultURL.path)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(LearningStore.defaultURL.path)
            Button("Finderで表示") { revealStorage() }
            Spacer()
            Button("閉じる") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    /// まだ保存していなければ、保存先のフォルダを開く。何も作らない
    private func revealStorage() {
        let url = LearningStore.defaultURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private func update(_ change: (inout LearningLibrary) -> Void) {
        if model.updateLearning(change) {
            saveError = nil
        } else {
            saveError = "\(model.message ?? "学習材料を保存できません")(変えた内容はこの起動中だけ使います)"
        }
    }
}
