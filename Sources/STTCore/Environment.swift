import Foundation

/// 設定で指定した実行ファイルやモデルのパス
public struct PathOverrides: Codable, Equatable, Sendable {
    /// キー: ffmpeg python hfHome codex claude agy sensevoiceBinary sensevoiceModel
    public var values: [String: String]

    public init(values: [String: String] = [:]) {
        self.values = values
    }

    public subscript(_ key: String) -> String? {
        values[key].flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Python で動くエンジンのモデルと、それを読むための環境
public struct MLXModel: Equatable, Sendable {
    /// リポジトリ名。モデル本体のフォルダを指定した場合はそのパス
    public var id: String
    public var hfHome: URL?
    public var hubCache: URL?

    public init(id: String, hfHome: URL? = nil, hubCache: URL? = nil) {
        self.id = id
        self.hfHome = hfHome
        self.hubCache = hubCache
    }

    /// 外部へ取りに行かないための環境
    var environment: [String: String] {
        var values = ["HF_HUB_OFFLINE": "1"]
        if let hfHome { values["HF_HOME"] = hfHome.path }
        if let hubCache { values["HF_HUB_CACHE"] = hubCache.path }
        return values
    }
}

/// このMacにある実行ファイル、Python、モデルキャッシュを探す
public struct ToolLocator: Sendable {
    public let home: URL
    public let overrides: PathOverrides
    private let environment: [String: String]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, overrides: PathOverrides = PathOverrides(),
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.home = home
        self.overrides = overrides
        self.environment = environment
    }

    /// 指定があればそれだけを使う。なければ ~/.local/bin、Homebrew、PATH の順
    public func executable(_ name: String) -> URL? {
        if let path = overrides[name] {
            return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        let directories = [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin"]
            + (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return directories.lazy
            .map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// /private/tmp の環境は再起動で消えるため、候補の一つとして扱う
    public func pythonCandidates() -> [URL] {
        var paths: [String] = []
        if let path = overrides["python"] { paths.append(path) }
        paths.append("/private/tmp/kenko-qwen/bin/python")
        let uv = home.appendingPathComponent(".cache/uv/environments-v2")
        let environments = (try? FileManager.default.contentsOfDirectory(atPath: uv.path)) ?? []
        paths += environments.sorted().map { uv.appendingPathComponent($0).appendingPathComponent("bin/python").path }
        paths.append("/opt/homebrew/bin/python3")
        return paths.filter { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public func hfHomeCandidates() -> [URL] {
        var paths: [String] = []
        if let path = overrides["hfHome"] { paths.append(path) }
        if let path = environment["HF_HOME"], !path.isEmpty { paths.append(path) }
        paths.append(home.appendingPathComponent(".cache/huggingface").path)
        paths.append("/private/tmp/kenko-hf")
        var seen = Set<String>()
        return paths
            .filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0 + "/hub") }
            .map { URL(fileURLWithPath: $0) }
    }

    /// 画面で指定した場所のモデル。モデル本体、キャッシュ、hub のどれでもよい
    public func customModels(engine: String, containing text: String) -> [MLXModel] {
        guard let path = overrides["model.\(engine)"] else { return [] }
        let location = URL(fileURLWithPath: path)
        let manager = FileManager.default
        if manager.fileExists(atPath: location.appendingPathComponent("config.json").path) {
            return [MLXModel(id: location.path)]
        }
        var isDirectory: ObjCBool = false
        let hub = location.appendingPathComponent("hub")
        if manager.fileExists(atPath: hub.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return Self.models(inHub: hub, containing: text).map { MLXModel(id: $0, hfHome: location, hubCache: hub) }
        }
        return Self.models(inHub: location, containing: text).map { MLXModel(id: $0, hubCache: location) }
    }

    /// 指定した場所のモデルを先に、続けて自動で見つけたもの
    public func mlxModels(engine: String, containing text: String) -> [MLXModel] {
        var result = customModels(engine: engine, containing: text)
        for found in findHFModels(containing: text) where !result.contains(where: { $0.id == found.modelID }) {
            result.append(MLXModel(id: found.modelID, hfHome: found.hfHome,
                                   hubCache: found.hfHome.appendingPathComponent("hub")))
        }
        return result
    }

    private static func models(inHub hub: URL, containing text: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: hub.path)) ?? []).sorted()
            .filter { $0.hasPrefix("models--") && $0.localizedCaseInsensitiveContains(text) }
            .map { $0.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/") }
    }

    /// 名前に指定の文字列を含むモデル。同じモデルは先に見つかったキャッシュを使う
    public func findHFModels(containing text: String) -> [(hfHome: URL, modelID: String)] {
        var seen = Set<String>()
        var found: [(URL, String)] = []
        for hfHome in hfHomeCandidates() {
            for id in Self.models(inHub: hfHome.appendingPathComponent("hub"), containing: text)
            where seen.insert(id).inserted {
                found.append((hfHome, id))
            }
        }
        return found
    }
}
