import Foundation

/// CLI から取得した、選べるモデル
public struct AIModelOption: Equatable, Sendable {
    public var id: String
    public var label: String
    /// 空ならエフォートを指定できない
    public var efforts: [String]
    public var defaultEffort: String?

    public init(id: String, label: String? = nil, efforts: [String] = [], defaultEffort: String? = nil) {
        self.id = id
        self.label = label ?? id
        self.efforts = efforts
        self.defaultEffort = defaultEffort
    }
}

/// 保存したエフォートと、一覧のモデルを突き合わせる
public enum EffortRule {
    /// 対応していれば保つ。違えば、モデルの初期値(なければ未選択)に戻す
    public static func resolve(_ current: String?, for option: AIModelOption?) -> String? {
        guard let option, !option.efforts.isEmpty else { return nil }
        if let current, option.efforts.contains(current) { return current }
        return option.defaultEffort.flatMap { option.efforts.contains($0) ? $0 : nil }
    }

    /// 一覧が分からないときと、一覧にないモデルは、判断できないので変えない
    public static func apply(model: String, current: String?, options: [AIModelOption]?) -> String? {
        guard let option = options?.first(where: { $0.id == model }) else { return current }
        return resolve(current, for: option)
    }

    /// 実行できない理由。実行できれば nil
    public static func blocker(model: String, effort: String?, options: [AIModelOption]) -> String? {
        guard let option = options.first(where: { $0.id == model }) else { return "モデルを選んでください。" }
        if option.efforts.isEmpty { return nil }
        return effort.map(option.efforts.contains) == true ? nil : "エフォートを選んでください。"
    }
}

public enum AIModels {
    /// 普段の設定(指示ファイル、フック、MCP)を読み込ませない指定
    static let claudeIsolationArguments = ["--tools", "", "--setting-sources", "", "--safe-mode", "--no-session-persistence"]

    /// 一覧の問い合わせ。利用者の発言は送らないので、モデルは呼ばれない
    public static let claudeListArguments = ["-p"] + claudeIsolationArguments
        + ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
    public static let claudeListRequest =
        Data((#"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n").utf8)

    /// 応答にはアカウントの情報も含まれるので、models だけを読む
    public static func claude(initializeOutput: String) -> [AIModelOption] {
        struct Line: Decodable {
            struct Outer: Decodable {
                struct Inner: Decodable { var models: [Model] }
                var response: Inner
            }
            struct Model: Decodable {
                var value: String
                var displayName: String?
                var supportsEffort: Bool?
                var supportedEffortLevels: [String]?
            }
            var type: String
            var response: Outer
        }
        for text in initializeOutput.split(separator: "\n") {
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(text.utf8)),
                  line.type == "control_response" else { continue }
            return line.response.response.models.filter { $0.value != "default" }.map { model in
                AIModelOption(id: model.value,
                              label: model.displayName.map { "\(model.value)(\($0))" },
                              efforts: model.supportsEffort == true ? model.supportedEffortLevels ?? [] : [])
            }
        }
        return []
    }

    /// `codex debug models` の出力。設定ファイルで指定しているモデルを先頭にする
    public static func codex(catalog: Data?, configTOML: String?) -> [AIModelOption] {
        struct Catalog: Decodable {
            struct Model: Decodable {
                struct Level: Decodable { var effort: String }
                var slug: String
                var visibility: String?
                var default_reasoning_level: String?
                var supported_reasoning_levels: [Level]?
            }
            var models: [Model]
        }
        var options = (catalog.flatMap { try? JSONDecoder().decode(Catalog.self, from: $0) }?.models ?? [])
            .filter { $0.visibility == "list" }
            .map { AIModelOption(id: $0.slug, efforts: $0.supported_reasoning_levels?.map(\.effort) ?? [],
                                 defaultEffort: $0.default_reasoning_level) }
        // 最初のセクションより前の model = "..." が既定の指定
        for line in (configTOML ?? "").split(separator: "\n") {
            if line.hasPrefix("[") { break }
            guard let match = String(line).wholeMatch(of: #/\s*model\s*=\s*"([^"]+)".*/#),
                  let index = options.firstIndex(where: { $0.id == String(match.1) }) else { continue }
            options.insert(options.remove(at: index), at: 0)
        }
        return options
    }

    /// `agy models` の出力。各行は「ID<タブ>表示名」で、案内の行は空白を含むので除く
    public static func agy(modelsOutput: String) -> [AIModelOption] {
        modelsOutput.split(separator: "\n")
            .map { ($0.split(separator: "\t").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains(" ") }
            .map { AIModelOption(id: $0) }
    }

    /// `ollama list` の出力。名前が cloud で終わるモデルは外部で動くので除く
    public static func ollama(listOutput: String) -> [AIModelOption] {
        listOutput.split(separator: "\n").dropFirst()
            .compactMap { $0.split(whereSeparator: \.isWhitespace).first.map(String.init) }
            .filter { !$0.lowercased().hasSuffix("cloud") }
            .map { AIModelOption(id: $0) }
    }
}
