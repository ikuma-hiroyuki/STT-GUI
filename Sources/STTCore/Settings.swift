import Foundation

public struct UserCommand: Codable, Equatable, Sendable {
    public var name: String
    public var model: String
    public var template: String

    public init(name: String, model: String, template: String) {
        self.name = name
        self.model = model
        self.template = template
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var inputFolder: String?
    public var outputFolder: String?
    public var asr = ModelRef(engine: "qwen", model: QwenEngine.defaultModel)
    /// engine は codex / claude / agy。nil は「なし」
    public var proofreader: ModelRef?
    public var structurer: ModelRef?
    public var proofreaderEffort: String?
    public var structurerEffort: String?
    /// 文章構成を校正と同じ設定にする。校正が「なし」の間は効かない
    public var structureSameAsProofread = true
    public var overrides = PathOverrides()
    public var userCommands: [UserCommand] = []
    /// 初回だけ校正と構成に Codex の既定モデルを入れる
    public var proofreadInitialized = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputFolder = try c.decodeIfPresent(String.self, forKey: .inputFolder)
        outputFolder = try c.decodeIfPresent(String.self, forKey: .outputFolder)
        asr = try c.decodeIfPresent(ModelRef.self, forKey: .asr) ?? asr
        proofreader = try c.decodeIfPresent(ModelRef.self, forKey: .proofreader)
        structurer = try c.decodeIfPresent(ModelRef.self, forKey: .structurer)
        proofreaderEffort = try c.decodeIfPresent(String.self, forKey: .proofreaderEffort)
        structurerEffort = try c.decodeIfPresent(String.self, forKey: .structurerEffort)
        // 項目がない古い設定は、読み込んだ時点の内容で決める。後から計算し直さない
        structureSameAsProofread = try c.decodeIfPresent(Bool.self, forKey: .structureSameAsProofread)
            ?? (proofreader == structurer)
        // 以前の「既定」は中身が分からないので、未選択にする
        if proofreader?.model == "default" { proofreader?.model = "" }
        if structurer?.model == "default" { structurer?.model = "" }
        overrides = try c.decodeIfPresent(PathOverrides.self, forKey: .overrides) ?? overrides
        userCommands = try c.decodeIfPresent([UserCommand].self, forKey: .userCommands) ?? []
        proofreadInitialized = try c.decodeIfPresent(Bool.self, forKey: .proofreadInitialized) ?? false
    }

    public var usesSameStructure: Bool { structureSameAsProofread && proofreader != nil }

    public mutating func syncStructure() {
        // 校正がない間に構成の設定があれば別の設定とみなし、後で校正を選んでも置き換えない
        if proofreader == nil && structurer != nil { structureSameAsProofread = false }
        guard usesSameStructure else { return }
        structurer = proofreader
        structurerEffort = proofreaderEffort
    }
}

public struct SettingsStore: Sendable {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("STT-GUI/settings.json")
    }

    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return settings
    }

    public func save(_ settings: AppSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try OutputStore.writeAtomically(encoder.encode(settings), to: url)
    }
}
