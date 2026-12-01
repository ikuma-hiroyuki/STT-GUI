import AppKit
import Foundation
import STTCore

/// 実行の前に確認する内容
struct PendingRun {
    var title: String
    var message: String
    var button: String
    /// 上書きするので、元に戻せない
    var destructive: Bool
    var action: @MainActor () -> Void
}

/// 校正と文章構成のどちらの設定か
enum AIRole: CaseIterable {
    case proofreader, structurer
    var title: String { self == .proofreader ? "校正" : "文章構成" }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var settings: AppSettings
    @Published var items: [MediaItem] = []
    @Published var checked: Set<String> = []
    @Published var transcribePhases: [String: ItemPhase] = [:]
    @Published var engineStatus: EngineStatus?
    @Published var asrModels: [String] = []
    @Published var progress = JobProgress()
    @Published var logLines: [String] = []
    @Published var isRunning = false
    @Published var message: String?
    /// 「コピーしました」などの短いお知らせ
    @Published var notice: String?
    @Published var proofreadPhases: [String: ItemPhase] = [:]
    @Published var structurePhases: [String: ItemPhase] = [:]
    /// 文字起こしに大量の繰り返しがある項目
    @Published var repetitions: [String: Repetition] = [:]
    @Published var detections: [AIProvider: AIDetection] = [:]
    @Published var testResults: [AIRole: String] = [:]
    @Published var logins: [AIProvider: LoginState] = [:]
    /// 実行を始める前の確認ダイアログ
    @Published var pending: PendingRun?
    /// 完了済みも作り直す。保存せず、起動するたびにオフ
    @Published var redoTranscribe = false
    @Published var redoPost = false
    @Published var filter: ListFilter = .all
    @Published var query = ""
    /// 対応していない音声と動画。対象フォルダからの相対パス
    @Published var unsupported: [String] = []
    /// フォルダのドロップを受け付けなかった理由
    @Published var dropError: String?
    /// 前の結果は残っているが、最後の作り直しが失敗した理由
    @Published var transcribeRedoErrors: [String: String] = [:]
    @Published var proofreadRedoErrors: [String: String] = [:]
    @Published var structureRedoErrors: [String: String] = [:]
    /// 一覧の状態を読み直している間は、古い状態で実行しないようにする
    @Published var isLoadingPhases = false
    @Published var runningStage: Stage?
    /// アプリ全体の学習材料
    @Published var learning = LearningLibrary()
    /// 人が直した完成品がある項目
    @Published var handEdited: Set<String> = []
    /// 一覧で選んだ1件。実行の対象とは別
    @Published var selection: String?
    /// 結果の窓で編集中の項目
    @Published var editing: Set<ResultRef> = []
    /// 学習材料のファイルを読めなかった。壊れたファイルを上書きしないよう、この起動中は保存しない
    private(set) var learningSaveDisabled = false

    private let settingsStore = SettingsStore(url: SettingsStore.defaultURL)
    private let runner = ProcessRunner()
    private(set) var registry: EngineRegistry
    private var job: Task<Void, Never>?
    private var logHandle: FileHandle?
    private var refreshGeneration = 0
    private var detectGeneration = 0
    private let learningStore = LearningStore(url: LearningStore.defaultURL)
    /// 学習材料を読めなかった知らせ。一覧の読み込みで消えないよう、起動の後に出し、右側にも出し続ける
    private(set) var learningNotice: String?
    /// 後処理の確認の準備中。二重に始めないようにする
    private var preparingPost = false

    init() {
        let loaded = settingsStore.load()
        settings = loaded
        registry = Self.makeRegistry(loaded)
        do {
            let result = try learningStore.load()
            learning = result.library
            if let broken = result.broken {
                learningNotice = "学習材料のファイルを読めなかったため、名前を変えて残しました: \(broken.path)"
            }
        } catch {
            learningSaveDisabled = true
            learningNotice = "学習材料を読めません。この起動中は学習材料を保存しません: \(error.localizedDescription)"
        }
    }

    static var helpersDirectory: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers") }

    private static func makeRegistry(_ settings: AppSettings) -> EngineRegistry {
        EngineRegistry(locator: ToolLocator(overrides: settings.overrides), runner: ProcessRunner(),
                       helpers: helpersDirectory, userCommands: settings.userCommands)
    }

    var locator: ToolLocator { ToolLocator(overrides: settings.overrides) }
    var inputFolder: URL? { settings.inputFolder.map { URL(fileURLWithPath: $0) } }
    var outputFolder: URL? {
        settings.outputFolder.map { URL(fileURLWithPath: $0) } ?? inputFolder?.appendingPathComponent("STT-GUI出力")
    }

    /// 完成品の保存先。まだ作られていなければ nil
    var finishedFolder: URL? {
        guard let outputFolder else { return nil }
        let folder = OutputPaths(root: outputFolder).finished("_").deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }

    func openFinishedFolder() {
        guard let finishedFolder else { return }
        NSWorkspace.shared.open(finishedFolder)
    }

    var checkedItems: [MediaItem] { items.filter { checked.contains($0.id) } }
    var failedItems: [MediaItem] {
        items.filter { if case .failed = transcribePhases[$0.id] { return true } else { return false } }
    }

    func start() async {
        settings.asr = await registry.resolve(settings.asr)
        await refreshEngine()
        rescan()
        if let learningNotice {
            message = [message, learningNotice].compactMap { $0 }.joined(separator: "\n")
        }
        await detectCLIs()
    }

    // MARK: - 学習材料と結果の窓

    /// 学習材料を変えて保存する。ファイルに保存できなければ false(変えた内容はこの起動中だけ使う)
    @discardableResult
    func updateLearning(_ change: (inout LearningLibrary) -> Void) -> Bool {
        change(&learning)
        guard !learningSaveDisabled else {
            message = "学習材料のファイルを読めなかったため、この起動中は学習材料を保存しません"
            return false
        }
        do {
            try learningStore.save(learning)
            return true
        } catch {
            message = "学習材料を保存できません: \(error.localizedDescription)"
            return false
        }
    }

    /// 後処理で学んだ例を足す。項目ごとの入れ替えはしない
    private func learn(_ examples: [LearnedExample]) {
        updateLearning { $0.merge(examples) }
    }

    /// 指示に入れる学んだ例。使う工程の分だけ
    var activeExamples: (proofread: [LearnedExample], structure: [LearnedExample]) {
        (settings.proofreader == nil ? [] : learning.active(for: .proofread),
         settings.structurer == nil ? [] : learning.active(for: .structure))
    }

    /// 出力先の OutputStore。出力先がまだなければ nil。共有せず、呼ぶたびに作る
    func outputStore() -> OutputStore? {
        guard let outputFolder, FileManager.default.fileExists(atPath: outputFolder.path) else { return nil }
        return try? OutputStore(root: outputFolder)
    }

    /// 結果の窓で開く項目。今の出力先と対象フォルダを覚える
    func resultRef(_ title: String) -> ResultRef? {
        guard let outputFolder, let inputFolder else { return nil }
        return ResultRef(outputRoot: outputFolder.path, inputRoot: inputFolder.path, title: title)
    }

    private static let editingReason = "編集中の完成品があります。保存するか取り消してから開始してください"

    /// 対象のどれかを、今の出力先の結果の窓で編集中
    private func isEditing(_ targets: [MediaItem]) -> Bool {
        guard let outputFolder else { return false }
        return ResultRef.isEditing(editing, outputRoot: outputFolder.path, titles: targets.map(\.title))
    }

    // MARK: - AIのCLI

    /// AI ごとに、調べ終わった順に反映する
    func detectCLIs() async {
        detectGeneration += 1
        let generation = detectGeneration
        detections = [:]
        logins = [:]
        let detector = AIDetector(locator: locator, runner: runner)
        await withTaskGroup(of: Void.self) { group in
            for provider in AIProvider.allCases {
                group.addTask {
                    // ログインの確認を待たずに、検出の結果を先に反映する
                    let report = await detector.report(provider) { early in
                        await self.apply(early, for: provider, generation: generation)
                    }
                    await self.apply(report, for: provider, generation: generation)
                }
            }
        }
    }

    private func apply(_ report: AIReport, for provider: AIProvider, generation: Int) {
        // 後から始めた検出があれば、古い結果は捨てる
        guard generation == detectGeneration else { return }
        detections[provider] = report.detection
        logins[provider] = report.login
        detected(provider)
    }

    private func detected(_ provider: AIProvider) {
        let before = settings
        let initializes = provider == .codex && !settings.proofreadInitialized
        if initializes, case .found(_, _, let models) = detections[.codex], let model = models.first {
            settings.proofreader = ModelRef(engine: AIProvider.codex.rawValue, model: model.id)
            settings.structurer = settings.proofreader
            settings.proofreaderEffort = nil
            settings.structurerEffort = nil
            settings.structureSameAsProofread = true
            settings.proofreadInitialized = true
        }
        applyEfforts()
        guard settings != before else { return }
        save()
        if settings.proofreader != before.proofreader || settings.structurer != before.structurer {
            scheduleRefresh()
        }
    }

    /// 一覧が分かるモデルだけ、非対応のエフォートを初期値に戻す
    private func applyEfforts() {
        for role in AIRole.allCases {
            guard let ref = ref(role), let provider = provider(role) else { continue }
            var options: [AIModelOption]?
            if case .found(_, _, let models) = detections[provider] { options = models }
            let value = EffortRule.apply(model: ref.model, current: effort(role), options: options)
            if role == .proofreader { settings.proofreaderEffort = value } else { settings.structurerEffort = value }
        }
        settings.syncStructure()
    }

    func ref(_ role: AIRole) -> ModelRef? {
        role == .proofreader ? settings.proofreader : settings.structurer
    }

    func provider(_ role: AIRole) -> AIProvider? {
        ref(role).flatMap { AIProvider(rawValue: $0.engine) }
    }

    func modelOptions(_ role: AIRole) -> [AIModelOption] {
        guard let provider = provider(role), case .found(_, _, let models) = detections[provider] else { return [] }
        return models
    }

    func effort(_ role: AIRole) -> String? {
        role == .proofreader ? settings.proofreaderEffort : settings.structurerEffort
    }

    /// エフォートは完了の判定に使わないので、一覧は読み直さない
    func selectEffort(_ effort: String?, for role: AIRole) {
        guard effort != self.effort(role) else { return }
        if role == .proofreader { settings.proofreaderEffort = effort } else { settings.structurerEffort = effort }
        settings.syncStructure()
        testResults = [:]
        save()
    }

    func setSameStructure(_ same: Bool) {
        settings.structureSameAsProofread = same
        settings.syncStructure()
        testResults[.structurer] = nil
        save()
        scheduleRefresh()
    }

    /// MLX-LM のモデルの場所を指定する。nil で解除
    func setMLXLocation(_ path: String?) {
        settings.overrides.values["model.mlx"] = path
        reloadEngines()
    }

    func chooseMLXLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.prompt = "指定"
        panel.message = "モデル本体のフォルダ、Hugging Face のキャッシュ、または hub フォルダを選んでください"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setMLXLocation(url.path)
    }

    private func set(_ ref: ModelRef?, for role: AIRole) {
        if role == .proofreader { settings.proofreader = ref } else { settings.structurer = ref }
        settings.proofreadInitialized = true
        applyEfforts()
        testResults = [:]
        save()
        scheduleRefresh()
    }

    func selectProvider(_ provider: AIProvider?, for role: AIRole) {
        guard provider != self.provider(role) else { return }
        // 別の AI のエフォートは引き継がない
        if role == .proofreader { settings.proofreaderEffort = nil } else { settings.structurerEffort = nil }
        guard let provider else { return set(nil, for: role) }
        var model = ""
        // Codex は設定ファイルのモデルが一覧の先頭になる。ほかは選んでもらう
        if provider == .codex, case .found(_, _, let models) = detections[provider], let first = models.first {
            model = first.id
        }
        set(ModelRef(engine: provider.rawValue, model: model), for: role)
    }

    func selectAIModel(_ model: String, for role: AIRole) {
        guard var ref = ref(role), ref.model != model else { return }
        ref.model = model
        set(ref, for: role)
    }

    /// その工程の AI で実行できない理由。実行できれば nil
    func aiBlocker(_ role: AIRole) -> String? {
        guard let ref = ref(role) else { return nil }
        guard let provider = AIProvider(rawValue: ref.engine) else { return "AIを選び直してください。" }
        let login = logins[provider]?.blocker(for: provider)
        switch detections[provider] {
        case nil:
            return "モデル一覧を確認中です。"
        case .notFound(let reason):
            // AGY は未ログインだと一覧を取れないので、ログインの理由を先に出す
            return provider == .agy ? login ?? reason : reason
        case .found(_, _, let models):
            return login ?? EffortRule.blocker(model: ref.model, effort: effort(role), options: models)
        }
    }

    var postAIBlocker: String? {
        AIRole.allCases.lazy.compactMap { self.aiBlocker($0) }.first
    }

    private func client(_ role: AIRole) -> AIClient? {
        guard let ref = ref(role), let provider = AIProvider(rawValue: ref.engine),
              case .found(_, let executable, _) = detections[provider] else { return nil }
        let environment = AIDetector(locator: locator, runner: runner).environment(for: provider, model: ref.model)
        return AIClient(provider: provider, model: ref.model, executable: executable, runner: runner,
                        environment: environment, effort: effort(role))
    }

    /// 短いテスト文だけを送り、認証と利用上限を確かめる
    func testConnection(_ role: AIRole) {
        guard aiBlocker(role) == nil, let client = client(role) else { return }
        let tested = client.ref
        testResults[role] = "確認中…"
        Task {
            let result: String
            do {
                _ = try await client.ask("「OK」とだけ答えてください。")
                result = "OK"
            } catch {
                result = error.localizedDescription
            }
            if ref(role) == tested {
                testResults[role] = result
                appendLog("接続テスト(\(role.title) \(tested.engine) \(tested.model)): \(result)")
            }
        }
    }

    // MARK: - 実行の条件

    func itemState(_ item: MediaItem) -> ItemState {
        ItemState(transcribe: transcribePhases[item.id], proofread: proofreadPhases[item.id],
                  structure: structurePhases[item.id],
                  repeated: transcribePhases[item.id] == .done && repetitions[item.id] != nil,
                  hasDuplicate: item.hasDuplicate,
                  transcribeRedoFailed: transcribeRedoErrors[item.id] != nil,
                  postRedoFailed: proofreadRedoErrors[item.id] != nil || structureRedoErrors[item.id] != nil)
    }

    private var checkedStates: [(id: String, state: ItemState)] {
        checkedItems.map { ($0.id, itemState($0)) }
    }

    private static let loadingReason = "一覧の状態を確認中です。"

    var transcribeButton: RunButton {
        let button = RunPlan.transcribe(checked: checkedStates, redo: redoTranscribe, isRunning: isRunning,
                                        engineReady: engineStatus == .ready)
        return waitingForPhases(button, title: "文字起こしを開始")
    }

    var postButton: RunButton {
        let button = RunPlan.postProcess(checked: checkedStates, proofreadEnabled: settings.proofreader != nil,
                                         structureEnabled: settings.structurer != nil, aiBlocker: postAIBlocker,
                                         redo: redoPost, isRunning: isRunning)
        return waitingForPhases(button, title: "校正・構成を開始")
    }

    private func waitingForPhases(_ button: RunButton, title: String) -> RunButton {
        guard isLoadingPhases, !isRunning else { return button }
        return RunButton(targets: [], title: title, blocker: Self.loadingReason)
    }

    func items(_ ids: [String]) -> [MediaItem] {
        let wanted = Set(ids)
        return items.filter { wanted.contains($0.id) }
    }

    func count(_ filter: ListFilter) -> Int {
        items.filter { matches(filter, $0) }.count
    }

    private func matches(_ filter: ListFilter, _ item: MediaItem) -> Bool {
        filter.matches(itemState(item), proofreadEnabled: settings.proofreader != nil,
                       structureEnabled: settings.structurer != nil)
    }

    var visibleItems: [MediaItem] {
        items.filter { matches(filter, $0) && (query.isEmpty || $0.title.localizedStandardContains(query)) }
    }

    func toggleVisible() {
        checked = RunPlan.toggleVisible(checked: checked, visible: visibleItems.map(\.id))
    }

    var transcribeRetryItems: [MediaItem] {
        failedItems.filter { !$0.hasDuplicate }
    }

    var transcribeRedoFailedItems: [MediaItem] {
        items.filter { transcribeRedoErrors[$0.id] != nil }
    }

    var postRedoFailedItems: [MediaItem] {
        items.filter { proofreadRedoErrors[$0.id] != nil || structureRedoErrors[$0.id] != nil }
    }

    /// 前の結果でよい場合に、作り直し失敗の表示を消す。結果と完了の記録は変えない
    func dismissRedoFailures() {
        guard !isRunning, !isLoadingPhases, let outputFolder else { return }
        let transcribed = transcribeRedoFailedItems
        let processed = postRedoFailedItems
        isLoadingPhases = true
        Task {
            do {
                let store = try OutputStore(root: outputFolder)
                if let job = transcribeJob(store: store) {
                    for item in transcribed { try await job.dismissRedoError(for: item) }
                }
                let job = postProcessJob(store: store, proofreader: settings.proofreader.map(RefOnly.init),
                                         structurer: settings.structurer.map(RefOnly.init))
                for item in processed { try await job.dismissRedoErrors(for: item) }
            } catch {
                message = "表示を消せません: \(error.localizedDescription)"
            }
            await refreshPhases()
        }
    }

    // MARK: - 後処理

    var postProcessRetryItems: [MediaItem] {
        items.filter { item in
            guard transcribePhases[item.id] == .done else { return false }
            return [proofreadPhases[item.id], structurePhases[item.id]].contains {
                switch $0 {
                case .failed, .doneWithoutOCR: return true
                default: return false
                }
            }
        }
    }

    /// 外部サービスへ送る内容と、作り直しで上書きする内容を、毎回確認する
    func requestPostProcess(_ targets: [MediaItem], redo: Bool) {
        guard !isRunning, !isLoadingPhases, !preparingPost, postAIBlocker == nil, !targets.isEmpty else { return }
        guard !isEditing(targets) else {
            message = Self.editingReason
            return
        }
        let output = outputFolder
        preparingPost = true
        Task {
            let edited = await handEditedOverwrites(targets, redo: redo)
            preparingPost = false
            // 調べている間に状態が変わったら始めない
            guard !isRunning, !isLoadingPhases, pending == nil, outputFolder == output, postAIBlocker == nil else { return }
            confirmPostProcess(targets, redo: redo, handEdited: edited)
        }
    }

    /// 完成品を書き直す対象のうち、人が直したもの。別のアプリで直したかもしれないので、ファイルから判定し直す
    private func handEditedOverwrites(_ targets: [MediaItem], redo: Bool) async -> [String] {
        guard let store = outputStore() else { return [] }
        var edited: Set<String> = []
        for item in targets {
            if await store.isHandEdited(title: item.title) { edited.insert(item.id) }
        }
        return RunPlan.handEditedOverwrites(post: targets.map { ($0.id, itemState($0)) }, handEdited: edited,
                                            redo: redo, proofreadEnabled: settings.proofreader != nil,
                                            structureEnabled: settings.structurer != nil)
    }

    private func confirmPostProcess(_ targets: [MediaItem], redo: Bool, handEdited edited: [String]) {
        // 確認した例をそのまま渡す
        let examples = activeExamples
        let overwrite = redo ? RunPlan.overwriteCount(post: targets.map(itemState),
                                                      proofreadEnabled: settings.proofreader != nil,
                                                      structureEnabled: settings.structurer != nil) : 0
        let providers = (provider(.proofreader), provider(.structurer))
        let external = PostProcessNotice.message(proofreader: providers.0, structurer: providers.1) != nil
        let exampleCount = LearningLibrary.externalCount(proofread: examples.proofread, structure: examples.structure,
                                                         proofreader: providers.0, structurer: providers.1)
        guard let message = PostProcessNotice.message(proofreader: providers.0, structurer: providers.1,
                                                      overwriteCount: overwrite, handEdited: edited,
                                                      exampleCount: exampleCount)
        else {
            // すべて手元で処理し、上書きもしないので、確認は要らない
            return postProcess(targets, redo: redo, examples: examples)
        }
        let suspicious = targets.filter { repetitions[$0.id] != nil }.count
        let warning = suspicious == 0 ? "" : "\n要確認(同じ語句の大量の繰り返し)の項目が\(suspicious)件含まれています"
        pending = PendingRun(
            title: external ? "外部サービスへ送信して後処理を始めますか?"
                : overwrite > 0 ? "完了済みの結果を上書きして後処理を始めますか?" : "人が直した完成品を上書きして後処理を始めますか?",
            message: "\(message)\(warning)\n対象: \(targets.count)件",
            button: external ? "送信して開始" : "上書きして開始",
            destructive: overwrite > 0 || !edited.isEmpty,
            action: { [weak self] in self?.postProcess(targets, redo: redo, examples: examples) })
    }

    private func postProcessJob(store: OutputStore, proofreader: AIAsking?, structurer: AIAsking?,
                                redo: Bool = false, learning: LearningHook? = nil) -> PostProcessJob {
        let helper = Self.helpersDirectory.appendingPathComponent("ocr")
        var ocr: SlideOCR?
        if let ffmpeg = locator.executable("ffmpeg"), FileManager.default.isExecutableFile(atPath: helper.path) {
            ocr = SlideOCR(ffmpeg: ffmpeg, helper: helper, runner: runner)
        }
        return PostProcessJob(asr: settings.asr, proofreader: proofreader, structurer: structurer, store: store, ocr: ocr,
                              redo: redo, learning: learning)
    }

    private func postProcess(_ targets: [MediaItem], redo: Bool,
                             examples: (proofread: [LearnedExample], structure: [LearnedExample])) {
        guard !isRunning, postAIBlocker == nil, !targets.isEmpty, let outputFolder, let inputFolder else { return }
        // 確認の間に結果の窓で編集を始めたかもしれないので、始める直前にも確かめる
        guard !isEditing(targets) else {
            message = Self.editingReason
            return
        }
        do {
            let store = try OutputStore(root: outputFolder)
            guard let transcription = transcribeJob(store: store) else { return }
            let hook = LearningHook(proofread: examples.proofread, structure: examples.structure,
                                    folder: inputFolder.path) { [weak self] new in await self?.learn(new) }
            let job = postProcessJob(store: store, proofreader: client(.proofreader), structurer: client(.structurer),
                                     redo: redo, learning: hook)
            isRunning = true
            Task {
                // 対象の全件が文字起こし済みのときだけ始める
                let ready = await PostProcessJob.canStart(items: targets) { await transcription.isComplete($0) }
                isRunning = false
                guard ready else {
                    message = "対象の中に、文字起こしが終わっていない項目があります"
                    await refreshPhases()
                    return
                }
                let events = AsyncStream.makeStream(of: JobEvent.self)
                runJob(targets, stage: .proofread, redo: redo, events: events) { item, _ in
                    try await job.process(item, emit: { events.continuation.yield($0) })
                }
            }
        } catch {
            message = "出力先を使えません: \(error.localizedDescription)"
        }
    }

    func save() {
        do { try settingsStore.save(settings) } catch { message = "設定を保存できません: \(error.localizedDescription)" }
    }

    // MARK: - フォルダと一覧

    func chooseFolder(isOutput: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "選択"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // クリックで選んでも、ドロップと同じ検査をする
        drop([url], as: isOutput ? .output : .input)
    }

    private func setFolder(_ path: String, isOutput: Bool) {
        if isOutput {
            settings.outputFolder = path
        } else {
            settings.inputFolder = path
            settings.outputFolder = nil
            checked = []
        }
        save()
        rescan()
    }

    func drop(_ urls: [URL], as target: FolderDrop.Target) {
        switch FolderDrop.check(urls, as: target, input: inputFolder, isRunning: isRunning,
                                isConfirming: pending != nil) {
        case .success(let url):
            dropError = nil
            setFolder(url.path, isOutput: target == .output)
        case .failure(let rejection):
            dropError = rejection.message
        }
    }

    func rescan() {
        guard let inputFolder else { return }
        do {
            let result = try MediaScanner.scanAll(folder: inputFolder, excluding: outputFolder)
            items = result.items
            unsupported = result.unsupported
            checked.formIntersection(items.map(\.id))
            message = items.isEmpty ? "音声も動画も見つかりません" : nil
        } catch {
            items = []
            unsupported = []
            message = "フォルダを読めません: \(error.localizedDescription)"
        }
        logHandle = nil
        scheduleRefresh()
    }

    /// 読み直しが終わるまで、実行ボタンを押せないようにする
    private func scheduleRefresh() {
        isLoadingPhases = true
        Task { await refreshPhases() }
    }

    /// マニフェストから一覧の状態を作る
    func refreshPhases() async {
        isLoadingPhases = true
        refreshGeneration += 1
        let generation = refreshGeneration
        var phases: [String: ItemPhase] = [:]
        var proofread: [String: ItemPhase] = [:]
        var structure: [String: ItemPhase] = [:]
        var repeated: [String: Repetition] = [:]
        var transcribeRedo: [String: String] = [:]
        var proofreadRedo: [String: String] = [:]
        var structureRedo: [String: String] = [:]
        var edited: Set<String> = []
        if let outputFolder, FileManager.default.fileExists(atPath: outputFolder.path),
           let store = try? OutputStore(root: outputFolder), let job = transcribeJob(store: store) {
            for item in items {
                if item.hasDuplicate {
                    phases[item.id] = .failed("同じタイトルの音声か動画が複数あります")
                } else if await job.isComplete(item) {
                    phases[item.id] = .done
                    repeated[item.id] = await job.repetition(for: item)
                    transcribeRedo[item.id] = await job.redoError(for: item)
                } else if let record = await store.lastRecord(output: store.paths.transcript(settings.asr, item.title)),
                          record.state == .failed {
                    phases[item.id] = .failed(record.error ?? "失敗")
                }
            }
        }
        if let outputFolder, FileManager.default.fileExists(atPath: outputFolder.path),
           let store = try? OutputStore(root: outputFolder) {
            // 状態の確認はAIを呼ばないので、参照だけを持つ代役を渡す
            let job = postProcessJob(store: store, proofreader: settings.proofreader.map(RefOnly.init),
                                     structurer: settings.structurer.map(RefOnly.init))
            for item in items {
                if await store.isHandEdited(title: item.title) { edited.insert(item.id) }
            }
            for item in items where phases[item.id] == .done {
                let state = await job.phases(for: item)
                proofread[item.id] = state.proofread
                structure[item.id] = state.structure
                if state.proofread != nil || state.structure != nil {
                    let errors = await job.redoErrors(for: item)
                    proofreadRedo[item.id] = errors.proofread
                    structureRedo[item.id] = errors.structure
                }
            }
        }
        // 後から始めた読み直しがあれば、そちらに任せる
        guard generation == refreshGeneration else { return }
        isLoadingPhases = false
        guard !isRunning else { return }
        transcribeRedoErrors = transcribeRedo
        proofreadRedoErrors = proofreadRedo
        structureRedoErrors = structureRedo
        transcribePhases = phases
        proofreadPhases = proofread
        structurePhases = structure
        repetitions = repeated
        handEdited = edited
    }

    // MARK: - エンジン

    func selectEngine(_ id: String) {
        guard let engine = registry.engine(id: id) else { return }
        settings.asr = ModelRef(engine: id, model: engine.models().first ?? "")
        engineChanged()
    }

    func selectModel(_ model: String) {
        settings.asr.model = model
        engineChanged()
    }

    private func engineChanged() {
        save()
        isLoadingPhases = true
        engineStatus = nil
        Task {
            await refreshEngine()
            await refreshPhases()
        }
    }

    func refreshEngine() async {
        let ref = settings.asr
        guard let engine = registry.engine(id: ref.engine) else { return }
        asrModels = engine.models()
        engineStatus = nil
        let status = await engine.status(model: ref.model)
        if ref == settings.asr { engineStatus = status }
    }

    private var audioTools: AudioTools? {
        locator.executable("ffmpeg").map { AudioTools(ffmpeg: $0, runner: runner) }
    }

    private func transcribeJob(store: OutputStore) -> TranscribeJob? {
        guard let engine = registry.engine(id: settings.asr.engine) else { return nil }
        // 完了判定には ffmpeg を使わないので、未検出でも作れるようにする
        let tools = audioTools ?? AudioTools(ffmpeg: URL(fileURLWithPath: "/usr/bin/false"), runner: runner)
        return TranscribeJob(engine: engine, model: settings.asr.model, store: store, audio: tools)
    }

    // MARK: - モデルの場所と詳細設定

    /// 選択中のエンジンのモデルの場所を指定するキー。指定できないエンジンは nil
    var modelLocationKey: String? {
        switch settings.asr.engine {
        case "qwen", "whisper": return "model.\(settings.asr.engine)"
        case "sensevoice": return "sensevoiceModel"
        default: return nil
        }
    }

    var modelLocation: String? {
        modelLocationKey.flatMap { settings.overrides[$0] }
    }

    func chooseModelLocation() {
        guard let key = modelLocationKey else { return }
        let isFile = key == "sensevoiceModel"
        let panel = NSOpenPanel()
        panel.canChooseDirectories = !isFile
        panel.canChooseFiles = isFile
        panel.showsHiddenFiles = true
        panel.prompt = "指定"
        panel.message = isFile
            ? "SenseVoice のモデルファイル(GGUF)を選んでください"
            : "モデル本体のフォルダ、Hugging Face のキャッシュ、または hub フォルダを選んでください"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setModelLocation(url.path)
    }

    func setModelLocation(_ path: String?) {
        guard let key = modelLocationKey else { return }
        settings.overrides.values[key] = path
        reloadEngines()
    }

    /// 設定を反映してエンジンを作り直す。選択中のモデルが一覧になければ先頭にする
    func reloadEngines() {
        registry = Self.makeRegistry(settings)
        if let engine = registry.engine(id: settings.asr.engine) {
            let models = engine.models()
            if !models.contains(settings.asr.model), let first = models.first { settings.asr.model = first }
        } else {
            settings.asr = ModelRef(engine: "qwen", model: QwenEngine.defaultModel)
        }
        save()
        isLoadingPhases = true
        Task {
            await refreshEngine()
            await refreshPhases()
            await detectCLIs()
        }
    }

    /// AIに貼り付ける指示文をクリップボードにコピーする。外部には何も送らない
    func copyModelSetupPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ModelSetupPrompt.text(system: .current()), forType: .string)
        notice = "指示文をコピーしました。AIに貼り付けて使ってください"
        Task {
            try? await Task.sleep(for: .seconds(4))
            notice = nil
        }
    }

    // MARK: - 実行

    /// 完了済みを作り直すときは、確認してから始める
    func requestTranscribe(_ targets: [MediaItem], redo: Bool) {
        guard !isRunning, !isLoadingPhases, !targets.isEmpty else { return }
        let overwrite = redo ? RunPlan.overwriteCount(transcribe: targets.map(itemState)) : 0
        guard overwrite > 0 else { return transcribe(targets, redo: redo) }
        pending = PendingRun(
            title: "完了済みの\(overwrite)件も文字起こしし直しますか?",
            message: "今の文字起こしは上書きします。手で直した内容は元に戻せません。作り直した項目の校正と構成は「未処理」になります。",
            button: "上書きして開始", destructive: true,
            action: { [weak self] in self?.transcribe(targets, redo: redo) })
    }

    private func transcribe(_ targets: [MediaItem], redo: Bool) {
        guard !isRunning, !targets.isEmpty, let outputFolder else { return }
        guard audioTools != nil else {
            message = "ffmpeg が見つかりません"
            return
        }
        guard engineStatus == .ready else {
            message = "選択中の音声認識エンジンは使えません"
            return
        }
        do {
            let store = try OutputStore(root: outputFolder)
            guard let work = transcribeJob(store: store) else { return }
            runJob(targets, stage: .transcribe, redo: redo) { item, log in
                let processed = try await work.process(item, redo: redo, log: log)
                // 完了の表示より先に反映する
                let found = await work.repetition(for: item)
                await MainActor.run { self.repetitions[item.id] = found }
                return processed ? .done : .skipped
            }
        } catch {
            message = "出力先を使えません: \(error.localizedDescription)"
        }
    }

    private func runJob(_ targets: [MediaItem], stage: Stage, redo: Bool,
                events: (stream: AsyncStream<JobEvent>, continuation: AsyncStream<JobEvent>.Continuation)
                    = AsyncStream.makeStream(of: JobEvent.self),
                step: @escaping @Sendable (MediaItem, @escaping @Sendable (String) -> Void) async throws -> StepOutcome) {
        isRunning = true
        runningStage = stage
        message = nil
        progress = JobProgress(total: targets.count)
        refreshGeneration += 1
        isLoadingPhases = false
        let (stream, continuation) = events
        job = Task {
            let consumer = Task { for await event in stream { self.handle(event) } }
            let log: @Sendable (String) -> Void = { continuation.yield(.log($0)) }
            let succeeded = await JobRunner().run(items: targets, stage: stage, emit: { continuation.yield($0) }) { item in
                try await step(item, log)
            }
            continuation.finish()
            await consumer.value
            // 作り直しは一覧が「完了」のままなので、残りを選び直して分かるようにする
            if redo {
                let remaining = RunPlan.remaining(targets: targets.map(\.id), succeeded: succeeded)
                if !remaining.isEmpty {
                    self.checked = Set(remaining)
                    self.appendLog("残り\(remaining.count)件を選択しました")
                }
            }
            self.isRunning = false
            self.runningStage = nil
            await self.refreshPhases()
        }
    }

    func stop() {
        job?.cancel()
    }

    /// 終了前に子プロセスを止める
    func stopAndWait() async {
        job?.cancel()
        await job?.value
    }

    func handle(_ event: JobEvent) {
        switch event {
        case .item(let title, let stage, let phase):
            let value = phase == .pending ? nil : phase
            if case .running = phase { clearRedoError(title, stage) }
            switch stage {
            case .transcribe:
                transcribePhases[title] = value
            case .proofread, .structure:
                // 一括実行の枠の通知は工程が分からないので、失敗は工程側の通知を使う
                if stage == .proofread && settings.proofreader == nil { return }
                if case .failed = phase, (proofreadPhases[title].isFailure || structurePhases[title].isFailure) { return }
                if stage == .proofread { proofreadPhases[title] = value } else { structurePhases[title] = value }
            }
        case .progress(let value):
            progress = value
        case .log(let text):
            appendLog(text)
        }
    }

    /// 実行し直している工程の、前の失敗の表示を消す。結果は実行の後に読み直す
    private func clearRedoError(_ title: String, _ stage: Stage) {
        switch stage {
        case .transcribe: transcribeRedoErrors[title] = nil
        case .proofread: proofreadRedoErrors[title] = nil
        case .structure: structureRedoErrors[title] = nil
        }
    }

    func appendLog(_ text: String) {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return }
        logLines.append(contentsOf: lines)
        if logLines.count > 1000 { logLines.removeFirst(logLines.count - 1000) }
        writeLog(lines.joined(separator: "\n") + "\n")
    }

    private func writeLog(_ text: String) {
        guard let outputFolder, FileManager.default.fileExists(atPath: outputFolder.path) else { return }
        if logHandle == nil {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let directory = OutputPaths(root: outputFolder).logs
            let url = directory.appendingPathComponent("\(formatter.string(from: Date())).log")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            logHandle = try? FileHandle(forWritingTo: url)
        }
        try? logHandle?.write(contentsOf: Data(text.utf8))
    }
}

private struct RefOnly: AIAsking {
    let ref: ModelRef
    func ask(_ prompt: String) async throws -> String { throw CancellationError() }
}

private extension Optional where Wrapped == ItemPhase {
    var isFailure: Bool {
        if case .some(.failed) = self { return true }
        return false
    }
}
