import AppKit
import STTCore
import SwiftUI

enum ResultTab: String, CaseIterable, Identifiable {
    case transcript = "文字起こし"
    case proofread = "校正"
    case structured = "文章構成"
    case finished = "完成品"
    var id: Self { self }
}

/// 結果の窓に出す、各工程の内容
struct ResultContents: Sendable {
    var files: ResultFiles?
    var finishedURL: URL?
    var transcript: ResultText
    var proofread: ResultText
    /// 文字起こしとの違いに色を付けた校正。文字起こしがなければ nil
    var proofreadDiff: AttributedString?
    var corrections: [CorrectionRow] = []
    var structured: ResultText
    var finished: ResultText
    var aiKnown = false
    var handEdited = false
    var finishedDate: Date?

    static func unavailable(_ reason: String) -> ResultContents {
        ResultContents(transcript: .missing(reason), proofread: .missing(reason),
                       structured: .missing(reason), finished: .missing(reason))
    }

    /// 出力先から読む。出力先のフォルダがなければ作らない
    static func load(ref: ResultRef, fallback: (asr: ModelRef, proofreader: ModelRef?, structurer: ModelRef?)) async
        -> ResultContents {
        let root = URL(fileURLWithPath: ref.outputRoot)
        guard FileManager.default.fileExists(atPath: root.path) else {
            return .unavailable("出力先のフォルダがありません: \(ref.outputRoot)")
        }
        let store: OutputStore
        do {
            store = try OutputStore(root: root)
        } catch {
            return .unavailable("出力先を読めません: \(error.localizedDescription)")
        }
        let title = ref.title
        let source = await store.publishedSource(title: title)
        let files = ResultFiles.locate(paths: store.paths, title: title, publishedSource: source, fallback: fallback)
        let aiKnown = await store.aiVersion(title: title) != nil
        let handEdited = await store.isHandEdited(title: title)
        let finishedURL = store.paths.finished(title)
        // 長い文章の差分は時間がかかるので、画面の外で作る
        return await Task.detached(priority: .userInitiated) {
            let transcript = ResultText.read(files.transcript, notUsed: "", notYet: "文字起こしはまだありません")
            let proofread = ResultText.read(files.proofread, notUsed: "この結果の組み合わせでは校正をしていません",
                                            notYet: "校正はまだありません")
            let structured = ResultText.read(files.structured, notUsed: "この結果の組み合わせでは文章構成をしていません",
                                             notYet: "文章構成はまだありません")
            let finished = ResultText.read(finishedURL, notUsed: "",
                                           notYet: "完成品はまだありません。後処理を実行すると作られます")
            var diff: AttributedString?
            if let before = transcript.text, let after = proofread.text {
                diff = attributed(TextDiff.pieces(from: before, to: after))
            }
            let corrections = files.correctionTable.map { ResultFiles.corrections(table: $0, title: title) } ?? []
            let date = (try? FileManager.default.attributesOfItem(atPath: finishedURL.path))?[.modificationDate] as? Date
            return ResultContents(files: files, finishedURL: finishedURL, transcript: transcript, proofread: proofread,
                                  proofreadDiff: diff, corrections: corrections, structured: structured,
                                  finished: finished, aiKnown: aiKnown, handEdited: handEdited, finishedDate: date)
        }.value
    }

    /// 消した文字は打ち消し線とオレンジ、加えた文字は青
    private static func attributed(_ pieces: [DiffPiece]) -> AttributedString {
        var result = AttributedString()
        for piece in pieces {
            var part = AttributedString(piece.text)
            switch piece.kind {
            case .same: break
            case .removed:
                part.strikethroughStyle = .single
                part.foregroundColor = .orange
            case .inserted:
                part.foregroundColor = .blue
            }
            result += part
        }
        return result
    }
}

/// 窓を閉じた後も続く保存。アプリの終了の前に待つ
@MainActor
enum ResultSaves {
    private static var tasks: [UUID: Task<Void, Never>] = [:]

    static var isEmpty: Bool { tasks.isEmpty }

    static func track(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        // 同じ main actor の上なので、仕事が始まる前に登録が済む
        tasks[id] = Task { @MainActor in
            await work()
            tasks[id] = nil
        }
    }

    static func waitAll() async {
        while let task = tasks.values.first { await task.value }
    }
}

/// 保存の前に見せる、学ぶ直しの確認。ここに出した本文をそのまま保存する
struct PendingSave: Identifiable {
    let id = UUID()
    /// 保存する本文(確認を出したときの写し)
    let text: String
    /// その本文から計算した直し。チェックは行の位置で覚える
    let changes: [EditChange]
    var checked: Set<Int>
    let overwrite: Bool
    /// 前にアプリで保存したときに確認した直しがあり、初めはチェックを外している
    let hasDecidedRows: Bool
}

/// 1つの結果の窓の状態。保存は窓を閉じた後も続くので、窓の外の物として持つ
@MainActor
final class ResultSession: ObservableObject {
    struct Banner {
        var text: String
        var isError: Bool
    }

    let ref: ResultRef
    private let model: AppModel

    @Published var contents: ResultContents?
    @Published private(set) var isEditing = false
    @Published private(set) var isStarting = false
    /// 保存を押してから終わるまで(計算、確認、書き込み)。二重に保存しないようにする
    @Published private(set) var isSaving = false
    /// 書き込み中。窓を閉じても最後まで続ける
    @Published private(set) var isWriting = false
    @Published private(set) var isReverting = false
    @Published var draft = "" {
        didSet { if isEditing && draft != oldValue { scheduleChanges(delay: true) } }
    }
    /// AIの版との違いの下見。入力が止まってから更新する。学ぶかは保存のときに選ぶ
    @Published private(set) var changes: [EditChange] = []
    @Published private(set) var isComputing = false
    @Published var pendingSave: PendingSave?
    @Published var conflict = false
    @Published var banner: Banner?

    /// 編集を始めたときの完成品の中身と、AIの版。保存までこれを使う
    private var original: Data?
    private(set) var aiBaseline: String?
    /// 前にアプリで保存した版。その直しは保存のときに確認済み
    private var savedBaseline: String?
    private var changeTask: Task<Void, Never>?
    /// 保存の計算の世代。閉じながらの保存や取り消しで古い計算の結果を捨てる
    private var saveGeneration = 0
    private var loadGeneration = 0
    private var closed = false

    init(ref: ResultRef, model: AppModel) {
        self.ref = ref
        self.model = model
    }

    var learnableCount: Int { changes.filter { $0.kind != nil }.count }

    func reload() {
        loadGeneration += 1
        let generation = loadGeneration
        let settings = model.settings
        let ref = ref
        Task {
            let loaded = await ResultContents.load(
                ref: ref, fallback: (settings.asr, settings.proofreader, settings.structurer))
            guard generation == loadGeneration else { return }
            contents = loaded
        }
    }

    // MARK: - 編集

    func beginEditing() {
        guard !isEditing, !isStarting, !isSaving, !model.isRunning else { return }
        // 読み込みの間に実行を始めないよう、先に編集中にする
        model.editing.insert(ref)
        isStarting = true
        let ref = ref
        Task {
            let result = await Self.readForEditing(ref)
            isStarting = false
            guard !closed else { return }
            switch result {
            case .failure(let message):
                endEditing()
                banner = Banner(text: message.text, isError: true)
            case .success(let read):
                original = read.data
                aiBaseline = read.ai
                savedBaseline = read.saved
                changes = []
                draft = read.text
                isEditing = true
                banner = nil
                scheduleChanges(delay: false)
            }
        }
    }

    private struct EditingStart: Sendable {
        var data: Data
        var text: String
        var ai: String?
        var saved: String?
    }

    private struct Failure: Error {
        var text: String
    }

    private static func readForEditing(_ ref: ResultRef) async -> Result<EditingStart, Failure> {
        let root = URL(fileURLWithPath: ref.outputRoot)
        guard FileManager.default.fileExists(atPath: root.path), let store = try? OutputStore(root: root) else {
            return .failure(Failure(text: "出力先のフォルダを読めません: \(ref.outputRoot)"))
        }
        let url = store.paths.finished(ref.title)
        guard let data = try? Data(contentsOf: url) else {
            return .failure(Failure(text: "完成品を読めません: \(url.path)"))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return .failure(Failure(text: "完成品をUTF-8の文章として読めないため、直せません: \(url.path)"))
        }
        return .success(EditingStart(data: data, text: text, ai: await store.aiVersion(title: ref.title),
                                     saved: await store.savedCopy(title: ref.title)))
    }

    /// 入力が続けば前の計算を取り消し、止まってから画面の外で違いを計算する
    private func scheduleChanges(delay: Bool) {
        changeTask?.cancel()
        guard let ai = aiBaseline else {
            changes = []
            isComputing = false
            return
        }
        let text = draft
        isComputing = true
        changeTask = Task {
            if delay {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            let result = await Task.detached(priority: .userInitiated) {
                LearningExtractor.changes(ai: ai, edited: text)
            }.value
            // 計算の途中で次の入力があれば、古い結果は捨てる
            guard !Task.isCancelled else { return }
            changes = result
            isComputing = false
        }
    }

    func cancelEditing() {
        saveGeneration += 1
        changeTask?.cancel()
        changeTask = nil
        isComputing = false
        changes = []
        pendingSave = nil
        isSaving = false
        original = nil
        aiBaseline = nil
        savedBaseline = nil
        conflict = false
        endEditing()
        draft = ""
    }

    /// 何度呼んでもよい
    private func endEditing() {
        isEditing = false
        model.editing.remove(ref)
    }

    /// 窓が閉じた。書き込み中なら書き込みの終わりに編集を終える
    func windowClosed() {
        closed = true
        guard !isWriting else { return }
        cancelEditing()
    }

    // MARK: - 保存

    /// 保存する本文の写しから画面の外で直しを計算し、学ぶ直しがあれば確認を出す。なければそのまま保存する
    func save(overwrite: Bool = false) {
        guard isEditing, !isSaving, !model.isRunning else { return }
        isSaving = true
        saveGeneration += 1
        let generation = saveGeneration
        changeTask?.cancel()
        isComputing = false
        let text = draft
        guard let ai = aiBaseline else {
            startWrite(text: text, examples: [], overwrite: overwrite, closing: false)
            return
        }
        let saved = savedBaseline
        Task {
            let (computed, checked) = await Task.detached(priority: .userInitiated) {
                let computed = LearningExtractor.changes(ai: ai, edited: text)
                return (computed, FinishedEdit.initiallyChecked(computed, ai: ai, saved: saved))
            }.value
            // 計算の間に窓を閉じたり、閉じながらの保存を始めたりしたら、この計算は使わない
            guard !closed, isEditing, !isWriting, generation == saveGeneration else { return }
            let rows = FinishedEdit.learnableRows(computed)
            if rows.isEmpty {
                startWrite(text: text, examples: [], overwrite: overwrite, closing: false)
            } else {
                pendingSave = PendingSave(text: text, changes: computed, checked: checked, overwrite: overwrite,
                                          hasDecidedRows: checked != rows)
            }
        }
    }

    /// 確認でチェックした直しだけを学び、確認に出した本文を保存する
    func confirmSave() {
        guard let pending = pendingSave else { return }
        pendingSave = nil
        let examples = FinishedEdit.examples(pending.changes, checked: pending.checked, title: ref.title,
                                             folder: ref.inputRoot, date: Date())
        startWrite(text: pending.text, examples: examples, overwrite: pending.overwrite, closing: false)
    }

    /// 確認で「戻る」。保存せずに編集に戻る
    func backToEditing() {
        saveGeneration += 1
        pendingSave = nil
        isSaving = false
        scheduleChanges(delay: false)
    }

    /// 窓を閉じながらの保存。確認を出せないので、直しは学ばない
    func saveWithoutLearning() {
        guard isEditing, !isWriting else { return }
        guard !model.isRunning else {
            keepAside(draft, reason: "実行中のため保存できませんでした")
            return
        }
        pendingSave = nil
        isSaving = true
        saveGeneration += 1
        changeTask?.cancel()
        startWrite(text: draft, examples: [], overwrite: false, closing: true)
    }

    private func startWrite(text: String, examples: [LearnedExample], overwrite: Bool, closing: Bool) {
        isWriting = true
        let original = original
        let aiKnown = aiBaseline != nil
        ResultSaves.track {
            await self.write(text: text, examples: examples, aiKnown: aiKnown, since: original,
                             overwrite: overwrite, closing: closing)
        }
    }

    /// closing は窓を閉じながらの保存。もう尋ねられないので、保存できなければ直した本文を別に残す
    private func write(text: String, examples: [LearnedExample], aiKnown: Bool, since start: Data?,
                       overwrite: Bool, closing: Bool) async {
        let root = URL(fileURLWithPath: ref.outputRoot)
        do {
            guard !model.isRunning else { throw Failure(text: "実行中のため保存できませんでした") }
            guard FileManager.default.fileExists(atPath: root.path) else {
                throw Failure(text: "出力先のフォルダがありません: \(ref.outputRoot)")
            }
            let store = try OutputStore(root: root)
            let url = store.paths.finished(ref.title)
            if FinishedEdit.hasChanged(url, since: start) {
                if !overwrite {
                    guard !closing && !closed else {
                        throw Failure(text: "直し始めた後で完成品がほかで変わっていたため、上書きしませんでした")
                    }
                    // 上書きを選んだら、計算し直した確認をもう一度出す
                    isWriting = false
                    isSaving = false
                    conflict = true
                    scheduleChanges(delay: false)
                    return
                }
                // ほかで変わった完成品は、上書きする前に写して残す
                if let current = try? Data(contentsOf: url) {
                    try OutputStore.writeAtomically(current, to: store.paths.uniqueHandEditBackup(ref.title))
                }
            }
            try await store.saveFinished(title: ref.title, text: text)
        } catch {
            isWriting = false
            isSaving = false
            let reason = (error as? Failure)?.text ?? "完成品を保存できません: \(error.localizedDescription)"
            if closing || closed {
                keepAside(text, reason: reason)
            } else {
                banner = Banner(text: reason, isError: true)
                scheduleChanges(delay: false)
            }
            return
        }

        let note: String
        if closing {
            note = aiKnown ? "保存しました。窓を閉じながら保存したため、直しは学んでいません。" : "保存しました。"
        } else if examples.isEmpty {
            note = aiKnown ? "保存しました。学習材料に加えた直しはありません。"
                : "保存しました。AIの版が分からないため、学習材料には加えていません。"
        } else if model.updateLearning({ $0.merge(examples) }) {
            note = "保存しました。\(examples.count)件を学習材料に加えました。"
        } else {
            note = "保存しました。学習材料のファイルに保存できないため、\(examples.count)件の直しはこの起動中だけ使います。"
        }
        isWriting = false
        isSaving = false
        changes = []
        original = nil
        aiBaseline = nil
        savedBaseline = nil
        endEditing()
        draft = ""
        if closed {
            model.message = "「\(ref.title)」の完成品を\(note)"
        } else {
            banner = Banner(text: note, isError: false)
        }
        await model.refreshPhases()
        if !closed { reload() }
    }

    /// 窓を閉じた後で保存できなかった本文を、人の直しのフォルダに残して知らせる
    private func keepAside(_ text: String, reason: String) {
        let place = OutputPaths(root: URL(fileURLWithPath: ref.outputRoot)).uniqueHandEditBackup(ref.title)
        let kept: String
        do {
            try OutputStore.writeAtomically(Data(text.utf8), to: place)
            kept = "直した本文は \(place.path) に残しました。"
        } catch {
            kept = "直した本文も残せませんでした: \(error.localizedDescription)"
        }
        model.message = "「\(ref.title)」の完成品: \(reason)。\(kept)"
        cancelEditing()
    }

    // MARK: - AIの版に戻す

    func revert() {
        guard !isEditing, !isReverting, !model.isRunning else { return }
        isReverting = true
        let root = URL(fileURLWithPath: ref.outputRoot)
        let title = ref.title
        Task {
            do {
                guard FileManager.default.fileExists(atPath: root.path) else {
                    throw Failure(text: "出力先のフォルダがありません: \(root.path)")
                }
                try await OutputStore(root: root).revertFinished(title: title)
                banner = Banner(text: "AIの版に戻しました。", isError: false)
            } catch {
                let reason = (error as? Failure)?.text ?? error.localizedDescription
                banner = Banner(text: "AIの版に戻せません: \(reason)", isError: true)
            }
            isReverting = false
            await model.refreshPhases()
            reload()
        }
    }
}

// MARK: - 画面

struct ResultWindow: View {
    @ObservedObject var model: AppModel
    @StateObject private var session: ResultSession
    @State private var tab: ResultTab = .finished
    @State private var confirmsRevert = false

    private static let runningHelp = "後処理などの実行中は、完成品を書き換えられません。実行が終わってから操作してください"

    init(model: AppModel, ref: ResultRef) {
        self.model = model
        _session = StateObject(wrappedValue: ResultSession(ref: ref, model: model))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let banner = session.banner {
                bannerView(banner)
            }
            Divider()
            if let contents = session.contents {
                content(contents)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 720, minHeight: 420)
        .navigationTitle(session.ref.title)
        .onAppear { session.reload() }
        .onDisappear { session.windowClosed() }
        .onChange(of: model.isRunning) { _, running in
            if !running { session.reload() }
        }
        // 閉じながらでは学ぶ直しの確認を出せないので、学ばずに保存する
        .dismissalConfirmationDialog("編集中の完成品を保存しますか?",
                                     shouldPresent: session.isEditing && !session.isWriting) {
            if !model.isRunning {
                Button("学ばずに保存して閉じる") { session.saveWithoutLearning() }
            }
            Button("保存しない", role: .destructive) { session.cancelEditing() }
            Button("編集を続ける", role: .cancel) {}
        } message: {
            Text(model.isRunning ? "実行中は保存できません。保存しないで閉じるか、編集を続けてください。"
                 : "閉じながら保存すると、直しは学びません。直しを学ぶには、編集を続けて「保存」を押してください。保存しないで閉じると、直した内容は失われます。")
        }
        .sheet(item: $session.pendingSave) { _ in
            saveSheet
        }
        .alert("完成品がほかで変わっています", isPresented: $session.conflict) {
            Button("上書きして保存", role: .destructive) { session.save(overwrite: true) }
            Button("自分の直しを捨てて読み直す") {
                session.cancelEditing()
                session.reload()
            }
            Button("編集を続ける", role: .cancel) {}
        } message: {
            Text("直し始めた後で、完成品のファイルがほかのアプリか後処理で書き換わりました。上書きする場合、今の完成品は「中間ファイル/人の直し」に写して残します。")
        }
        .confirmationDialog("AIの版に戻しますか?", isPresented: $confirmsRevert) {
            Button("AIの版に戻す", role: .destructive) { session.revert() }
        } message: {
            Text("完成品をAIの版で書き換えます。今の完成品は「中間ファイル/人の直し」に写して残します。学習材料は消しません。")
        }
    }

    // MARK: 上の帯

    private var header: some View {
        HStack {
            Picker("", selection: $tab) {
                ForEach(ResultTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            Button("Finderで表示") {
                if let url = fileURL(tab) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .disabled(fileURL(tab) == nil)
        }
        .padding(10)
    }

    /// そのタブのファイル。なければ nil
    private func fileURL(_ tab: ResultTab) -> URL? {
        guard let contents = session.contents else { return nil }
        let url: URL? = switch tab {
        case .transcript: contents.files?.transcript
        case .proofread: contents.files?.proofread
        case .structured: contents.files?.structured
        case .finished: contents.finishedURL
        }
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private func bannerView(_ banner: ResultSession.Banner) -> some View {
        HStack(alignment: .top) {
            Text(banner.text)
                .foregroundStyle(banner.isError ? .red : .primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                session.banner = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("閉じる")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(banner.isError ? Color.red.opacity(0.08) : Color.accentColor.opacity(0.08))
    }

    // MARK: 本文

    @ViewBuilder
    private func content(_ contents: ResultContents) -> some View {
        switch tab {
        case .transcript:
            readOnly(contents.transcript)
        case .structured:
            readOnly(contents.structured)
        case .proofread:
            HStack(spacing: 0) {
                proofreadBody(contents)
                Divider()
                sidePane { corrections(contents) }
            }
        case .finished:
            HStack(spacing: 0) {
                finishedBody(contents)
                Divider()
                sidePane { session.isEditing ? AnyView(learningPane) : AnyView(finishedNote(contents)) }
            }
        }
    }

    @ViewBuilder
    private func readOnly(_ text: ResultText) -> some View {
        switch text {
        case .text(let body):
            textView(Text(body))
        case .missing(let reason):
            missing(reason)
        }
    }

    private func textView(_ text: Text) -> some View {
        ScrollView {
            text
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func missing(_ reason: String) -> some View {
        VStack(spacing: 6) {
            Text("まだありません").font(.headline)
            Text(reason).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sidePane<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(width: 280)
        .font(.callout)
    }

    // MARK: 校正

    @ViewBuilder
    private func proofreadBody(_ contents: ResultContents) -> some View {
        switch contents.proofread {
        case .missing(let reason):
            missing(reason)
        case .text(let body):
            if let diff = contents.proofreadDiff {
                textView(Text(diff))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text("文字起こしを読めないため、違いに色を付けていません")
                        .font(.callout).foregroundStyle(.secondary).padding([.horizontal, .top], 12)
                    textView(Text(body))
                }
            }
        }
    }

    @ViewBuilder
    private func corrections(_ contents: ResultContents) -> some View {
        let split = ResultFiles.splitCorrections(contents.corrections)
        Text("AIの直し \(split.applied.count)件").font(.headline)
        if contents.proofread.text != nil && contents.proofreadDiff != nil {
            HStack(spacing: 8) {
                Text("消した文字").strikethrough().foregroundStyle(.orange)
                Text("加えた文字").foregroundStyle(.blue)
            }
            .font(.caption)
        }
        if split.applied.isEmpty {
            Text(contents.files?.correctionTable == nil ? "対応表がありません"
                 : split.rejected.isEmpty ? "対応表にこの項目の直しはありません" : "本文に反映した直しはありません")
                .foregroundStyle(.secondary)
        }
        ForEach(Array(split.applied.enumerated()), id: \.offset) { _, row in
            VStack(alignment: .leading, spacing: 2) {
                if let time = row.time {
                    Text(Self.timeLabel(time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text("\(row.wrong) → \(row.correct)")
                if !row.evidence.isEmpty {
                    Text(row.evidence).font(.caption).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            Divider()
        }
        if !split.rejected.isEmpty {
            Text("反映しなかった直し \(split.rejected.count)件").font(.headline).padding(.top, 8)
            Text("AIが挙げましたが、本文には入れていません。").font(.caption).foregroundStyle(.secondary)
            ForEach(Array(split.rejected.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(item.row.wrong) → \(item.row.correct)").strikethrough()
                    Text("理由: \(item.reason)").font(.caption)
                }
                .foregroundStyle(.secondary)
                .opacity(0.7)
                .textSelection(.enabled)
                Divider()
            }
        }
    }

    private static func timeLabel(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    // MARK: 完成品

    @ViewBuilder
    private func finishedBody(_ contents: ResultContents) -> some View {
        if session.isEditing {
            VStack(spacing: 0) {
                HStack {
                    Text("編集中").font(.headline)
                    Spacer()
                    Button("取り消す") { session.cancelEditing() }
                        .disabled(session.isSaving)
                    Button("保存") { session.save() }
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(session.isSaving || model.isRunning)
                        .help(model.isRunning ? Self.runningHelp : "完成品を書き換えます。学習に使う直しは、押した後の確認で選びます")
                }
                .padding(10)
                TextEditor(text: $session.draft)
                    .font(.body)
                    .disabled(session.isSaving)
                    .padding(.horizontal, 6)
            }
        } else {
            switch contents.finished {
            case .missing(let reason):
                missing(reason)
            case .text(let body):
                VStack(spacing: 0) {
                    HStack {
                        Text(versionLabel(contents)).font(.headline)
                        Spacer()
                        if contents.handEdited {
                            Button("AIの版に戻す…") { confirmsRevert = true }
                                .disabled(model.isRunning || session.isReverting)
                                .help(model.isRunning ? Self.runningHelp : "完成品をAIの版で書き換えます")
                        }
                        Button("直す") { session.beginEditing() }
                            .disabled(model.isRunning || session.isStarting || session.isSaving || session.isReverting)
                            .help(model.isRunning ? Self.runningHelp : "完成品を直します。保存すると直しを学びます")
                    }
                    .padding(10)
                    textView(Text(body))
                }
            }
        }
    }

    private func versionLabel(_ contents: ResultContents) -> String {
        if contents.handEdited {
            guard let date = contents.finishedDate else { return "人が直した版" }
            return "人が直した版・\(date.formatted(date: .numeric, time: .shortened))"
        }
        return contents.aiKnown ? "AIの版を写したもの" : "AIの版と比べられません"
    }

    @ViewBuilder
    private func finishedNote(_ contents: ResultContents) -> some View {
        if contents.finished.text == nil {
            Text("完成品ができると、ここで読んで直せます。").foregroundStyle(.secondary)
        } else if contents.handEdited {
            Text("人が直した版").font(.headline)
            Text("後処理で完成品を作り直すときは、始める前に確認します。上書きする前に、この版から直しを学び、「中間ファイル/人の直し」に写して残します。")
            Text("「AIの版に戻す…」で、AIの版を写し直せます。学習材料は消しません。").foregroundStyle(.secondary)
        } else if contents.aiKnown {
            Text("AIの版を写したもの").font(.headline)
            Text("後処理で作り直すと、新しいAIの版で上書きします。")
            Text("「直す」で直して保存すると、AIの版との違いから直しを学びます。").foregroundStyle(.secondary)
        } else {
            Text("AIの版と比べられません").font(.headline)
            Text("完成品のもとになったAIの版が分からないため、直して保存はできますが、直しを学びません。")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var learningPane: some View {
        HStack {
            Text("学べる直し \(session.learnableCount)件").font(.headline)
            if session.isComputing { ProgressView().controlSize(.small) }
        }
        if session.aiBaseline == nil {
            Text("完成品のもとになったAIの版が分からないため、保存はできますが、直しを学びません。")
                .foregroundStyle(.secondary)
        } else if session.changes.isEmpty && !session.isComputing {
            Text("AIの版との違いはありません。").foregroundStyle(.secondary)
        }
        ForEach(Array(session.changes.enumerated()), id: \.offset) { _, change in
            changeRow(change)
            Divider()
        }
        if session.aiBaseline != nil {
            Text("学習に使うかは保存のときに選びます。改行だけの直しや、近くで言葉を2つ以上変えた言い回しの変更は学びません。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func changeRow(_ change: EditChange) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(Self.visible(change.before)) → \(Self.visible(change.after))")
                .textSelection(.enabled)
            if let kind = change.kind {
                Text("学べる直し(\(kind.title))").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("学びません: \(change.reason ?? "学ぶ種類に当たりません")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 保存の前の確認。ここに出した直しと本文だけを使う
    @ViewBuilder
    private var saveSheet: some View {
        if let pending = session.pendingSave {
            VStack(alignment: .leading, spacing: 10) {
                Text("保存すると学ぶ直し \(pending.checked.count)件").font(.headline)
                Text("チェックした直しを学習材料に加え、後の校正と文章構成でAIに例として渡します。")
                    .font(.callout).foregroundStyle(.secondary)
                if pending.hasDecidedRows {
                    Text("前にこのアプリで保存したときに選んだ直しは、選び直さないよう初めはチェックを外しています。学ばせたいときはチェックしてください。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                List {
                    ForEach(Array(pending.changes.enumerated()), id: \.offset) { index, change in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Self.visible(change.before)) → \(Self.visible(change.after))")
                            if let kind = change.kind {
                                Toggle("学習に使う(\(kind.title))", isOn: Binding(
                                    get: { session.pendingSave?.checked.contains(index) ?? false },
                                    set: { on in
                                        if on {
                                            session.pendingSave?.checked.insert(index)
                                        } else {
                                            session.pendingSave?.checked.remove(index)
                                        }
                                    }))
                                .toggleStyle(.checkbox)
                            } else {
                                Text("学びません: \(change.reason ?? "学ぶ種類に当たりません")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(minHeight: 220)
                HStack {
                    Spacer()
                    Button("戻る") { session.backToEditing() }
                        .keyboardShortcut(.cancelAction)
                    Button("保存") { session.confirmSave() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .frame(width: 520, height: 420)
            .interactiveDismissDisabled()
        }
    }

    /// 改行を見える印にする
    private static func visible(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: "⏎")
    }
}
