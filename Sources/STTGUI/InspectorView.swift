import STTCore
import SwiftUI

/// 右側。工程ごとに、設定、切り替え、主ボタン、押せない理由をまとめる
struct InspectorView: View {
    static let width: CGFloat = 316

    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var showsModelMenu = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                transcribeSection
                Divider()
                postSection
            }
        }
    }

    // MARK: - 文字起こし

    private var transcribeSection: some View {
        let button = model.transcribeButton
        let overwrite = model.redoTranscribe
            ? RunPlan.overwriteCount(transcribe: model.items(button.targets).map(model.itemState)) : 0
        return VStack(alignment: .leading, spacing: 8) {
            Text("文字起こし").font(.headline)
            Group {
                field("認識") {
                    Picker("音声認識エンジン", selection: Binding(
                        get: { model.settings.asr.engine }, set: { model.selectEngine($0) })) {
                        ForEach(model.registry.engines, id: \.id) { Text($0.displayName).tag($0.id) }
                    }
                }
                field("モデル") {
                    Picker("音声認識モデル", selection: Binding(
                        get: { model.settings.asr.model }, set: { model.selectModel($0) })) {
                        ForEach(asrChoices, id: \.self) { Text($0.isEmpty ? "モデルが見つかりません" : $0).tag($0) }
                    }
                }
            }
            .disabled(model.isRunning)
            HStack(alignment: .firstTextBaseline) {
                StatusLabel(status: model.engineStatus).frame(maxWidth: .infinity, alignment: .leading)
                Button(showsModelMenu ? "モデルの管理を閉じる" : "モデルの管理") { showsModelMenu.toggle() }
                    .buttonStyle(.link)
            }
            if showsModelMenu { modelMenu }
            Toggle("完了済みも作り直す", isOn: $model.redoTranscribe).disabled(model.isRunning)
            primaryButton(button) { model.requestTranscribe(model.items(button.targets), redo: model.redoTranscribe) }
            note(button.blocker,
                 warning: overwrite > 0 ? "完了済みの文字起こしを上書きします。開始前に確認します。" : nil)
        }
        .padding(16)
    }

    private var asrChoices: [String] {
        model.asrModels.contains(model.settings.asr.model) ? model.asrModels : model.asrModels + [model.settings.asr.model]
    }

    private var modelMenu: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.modelLocationKey != nil {
                Button("モデルの場所を指定…") { model.chooseModelLocation() }
                    .help("音声認識モデルが保存されている場所を選びます")
                if let location = model.modelLocation {
                    Button("指定を解除") { model.setModelLocation(nil) }
                        .help("指定をやめて、自動で探します")
                    Text(location).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(location).textSelection(.enabled)
                }
            }
            Button("モデル導入の指示をコピー") { model.copyModelSetupPrompt() }
                .help("実行時点で最適な音声認識モデルをAIに調べてもらい、標準の場所に保存する手順を示してもらうための指示文を、クリップボードにコピーします。アプリは外部に何も送りません")
            if let notice = model.notice {
                Text(notice).font(.caption).foregroundStyle(.green)
            }
        }
        .disabled(model.isRunning)
    }

    // MARK: - 校正と文章構成

    private var postSection: some View {
        let button = model.postButton
        let overwrite = model.redoPost
            ? RunPlan.overwriteCount(post: model.items(button.targets).map(model.itemState),
                                     proofreadEnabled: model.settings.proofreader != nil,
                                     structureEnabled: model.settings.structurer != nil) : 0
        return VStack(alignment: .leading, spacing: 8) {
            Text("校正と文章構成").font(.headline)
            roleHeader(.proofreader)
            roleFields(.proofreader)
            HStack {
                Text("文章構成").font(.subheadline.bold()).frame(maxWidth: .infinity, alignment: .leading)
                if !model.settings.usesSameStructure { testButton(.structurer) }
            }
            .padding(.top, 6)
            Toggle("校正と同じ設定を使う", isOn: Binding(
                get: { model.settings.usesSameStructure }, set: { model.setSameStructure($0) }))
                .disabled(model.isRunning || model.settings.proofreader == nil)
            if !model.settings.usesSameStructure {
                testResult(.structurer)
                roleFields(.structurer)
            }
            destination
            learningBox
            Toggle("完了済みも作り直す(校正と構成)", isOn: $model.redoPost).disabled(model.isRunning)
            primaryButton(button) { model.requestPostProcess(model.items(button.targets), redo: model.redoPost) }
            note(button.blocker,
                 warning: overwrite > 0 ? "完了済みの校正・構成と完成品を上書きします。開始前に確認します。" : nil)
        }
        .padding(16)
    }

    private func roleHeader(_ role: AIRole) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(role.title).font(.subheadline.bold()).frame(maxWidth: .infinity, alignment: .leading)
                testButton(role)
            }
            testResult(role)
        }
    }

    @ViewBuilder
    private func testButton(_ role: AIRole) -> some View {
        if let provider = model.provider(role) {
            Button("接続テスト") { model.testConnection(role) }
                .controlSize(.small)
                .disabled(model.isRunning || model.aiBlocker(role) != nil || model.testResults[role] == "確認中…")
                .help(model.aiBlocker(role)
                      ?? (provider.isLocal ? "短いテスト文でモデルが動くかを確かめます" : "短いテスト文だけを送り、認証と利用上限を確かめます"))
        }
    }

    @ViewBuilder
    private func testResult(_ role: AIRole) -> some View {
        if let result = model.testResults[role] {
            Text("接続テスト: \(result)").font(.caption).lineLimit(3)
                .foregroundStyle(result == "OK" ? Color.green : result == "確認中…" ? Color.secondary : Color.red)
                .help(result).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func roleFields(_ role: AIRole) -> some View {
        field("AI") {
            Picker("\(role.title)のAI", selection: Binding(
                get: { model.provider(role) }, set: { model.selectProvider($0, for: role) })) {
                ForEach(AIProvider.allCases, id: \.self) { Text($0.displayName).tag(AIProvider?.some($0)) }
                Text("なし").tag(AIProvider?.none)
            }
        }
        .disabled(model.isRunning)
        if let provider = model.provider(role) {
            let options = model.modelOptions(role)
            let current = model.ref(role)?.model ?? ""
            field("モデル") {
                Picker("\(role.title)のモデル", selection: Binding(
                    get: { current }, set: { model.selectAIModel($0, for: role) })) {
                    if current.isEmpty {
                        Text("選択してください").tag("")
                    } else if !options.contains(where: { $0.id == current }) {
                        Text(options.isEmpty ? current : "\(current)(一覧にありません)").tag(current)
                    }
                    ForEach(options, id: \.id) { Text($0.label).tag($0.id) }
                }
            }
            .disabled(model.isRunning)
            if let option = options.first(where: { $0.id == current }), !option.efforts.isEmpty {
                field("エフォート") {
                    Picker("\(role.title)のエフォート", selection: Binding(
                        get: { model.effort(role) ?? "" },
                        set: { model.selectEffort($0.isEmpty ? nil : $0, for: role) })) {
                        if model.effort(role) == nil { Text("選択してください").tag("") }
                        ForEach(option.efforts, id: \.self) { Text($0).tag($0) }
                    }
                }
                .disabled(model.isRunning)
            }
            statusRow(provider)
            if provider == .mlx {
                HStack {
                    Button("場所を指定…") { model.chooseMLXLocation() }
                        .help("文章生成のモデルが保存されている場所を選びます")
                    if let location = model.settings.overrides.values["model.mlx"] {
                        Button("解除") { model.setMLXLocation(nil) }
                            .help("指定をやめて、自動で探します: \(location)")
                    }
                }
                .controlSize(.small)
                .disabled(model.isRunning)
            }
        }
    }

    private func statusRow(_ provider: AIProvider) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                switch model.detections[provider] {
                case .found(let version, let executable, _):
                    Text("● 検出").foregroundStyle(.green).help("\(version)\n\(executable.path)")
                case .notFound(let reason):
                    Text("● 使えません: \(reason)").foregroundStyle(.red).lineLimit(3).help(reason)
                case nil:
                    Text("確認中…").foregroundStyle(.secondary)
                }
                switch model.logins[provider] {
                case .loggedOut:
                    Text("● 未ログイン").foregroundStyle(.red).help(LoginState.loggedOut.blocker(for: provider) ?? "")
                case .unknown:
                    Text("ログイン状態は未確認").foregroundStyle(.secondary)
                default:
                    EmptyView()
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("再確認") { Task { await model.detectCLIs() } }
                .controlSize(.small)
                .disabled(model.isRunning || model.detections[provider] == nil)
                .help("CLIの有無、モデル一覧、ログインの状態を調べ直します")
        }
    }

    /// 送信先の説明は1か所にまとめる
    @ViewBuilder
    private var destination: some View {
        let providers = AIRole.allCases.compactMap { model.provider($0) }
        let external = providers.filter { !$0.isLocal }
            .reduce(into: [String]()) { list, provider in
                if !list.contains(provider.destination) { list.append(provider.destination) }
            }
        if !providers.isEmpty {
            destinationText(external)
                .font(.callout)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                .help(providers.contains(.ollama)
                      ? "Ollama で長い文章を扱うには OLLAMA_CONTEXT_LENGTH を大きくしてください。短いと入力が途中で切れます" : "")
        }
    }

    private var learningBox: some View {
        let examples = model.activeExamples
        return VStack(alignment: .leading, spacing: 4) {
            Text("人の直しから学んだ例: 校正に \(examples.proofread.count)件、文章構成に \(examples.structure.count)件を渡します")
                .fixedSize(horizontal: false, vertical: true)
            if let notice = model.learningNotice {
                Text(notice).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Button("学習材料を管理…") { openWindow(id: "learning") }
                .buttonStyle(.link)
        }
        .font(.callout)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
    }

    private func destinationText(_ external: [String]) -> Text {
        guard !external.isEmpty else { return Text("文章は手元のMacで処理します。外部には送りません。") }
        let names = Text("\(external.joined(separator: "、"))(外部サービス)").bold()
        return Text("文章とスライドの読み取り結果を \(names)に送ります。開始前に確認します。")
    }

    // MARK: - 部品

    private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            content().labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func primaryButton(_ button: RunButton, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(button.title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(button.blocker != nil)
    }

    @ViewBuilder
    private func note(_ blocker: String?, warning: String?) -> some View {
        if let blocker {
            Text(blocker).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let warning {
            Text(warning).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StatusLabel: View {
    let status: EngineStatus?

    var body: some View {
        Group {
            switch status {
            case .ready: Text("✓ 使用可").foregroundStyle(.green)
            case .missing(let reason): Text("● 未検出: \(reason)").foregroundStyle(.red).help(reason)
            case .unsupported(let reason): Text("● ランタイム未対応: \(reason)").foregroundStyle(.orange).help(reason)
            case nil: Text("確認中…").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}
