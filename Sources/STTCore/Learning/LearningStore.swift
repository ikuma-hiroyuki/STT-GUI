import Foundation

/// アプリ全体でためる学習材料
public struct LearningLibrary: Codable, Equatable, Sendable {
    public var examples: [LearnedExample] = []
    /// AIの1つの段階に足す例の上限
    public var limit: Int = 30

    public init() {}

    /// 同じ直しは1件にまとめ、使うかどうかは保つ。何も消さない
    public mutating func merge(_ new: [LearnedExample]) {
        for example in new {
            if let i = examples.firstIndex(where: {
                $0.kind == example.kind && $0.before == example.before && $0.after == example.after
            }) {
                examples[i].date = example.date
                examples[i].title = example.title
                examples[i].folder = example.folder
            } else {
                examples.append(example)
            }
        }
    }

    public func active(for stage: Stage) -> [LearnedExample] {
        Array(examples.filter { $0.enabled && $0.kind.stage == stage }
            .sorted { $0.date > $1.date }
            .prefix(max(0, limit)))
    }

    /// 外部のAIへ送る例の数。校正のAIが外部なら校正の例、構成のAIが外部なら構成の例を数える
    public static func externalCount(proofread: [LearnedExample], structure: [LearnedExample],
                                     proofreader: AIProvider?, structurer: AIProvider?) -> Int {
        (proofreader.map { $0.isLocal ? 0 : proofread.count } ?? 0)
            + (structurer.map { $0.isLocal ? 0 : structure.count } ?? 0)
    }

    public mutating func remove(id: UUID) {
        examples.removeAll { $0.id == id }
    }

    public mutating func setEnabled(_ on: Bool, id: UUID) {
        guard let i = examples.firstIndex(where: { $0.id == id }) else { return }
        examples[i].enabled = on
    }
}

public struct LearningStore: Sendable {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var defaultURL: URL {
        SettingsStore.defaultURL.deletingLastPathComponent().appendingPathComponent("学習材料.json")
    }

    /// 読めないファイルは名前を変えて残し、空を返す。broken は名前を変えた先(利用者に知らせるため)
    public func load() throws -> (library: LearningLibrary, broken: URL?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (LearningLibrary(), nil) }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return (try decoder.decode(LearningLibrary.self, from: Data(contentsOf: url)), nil)
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let broken = url.deletingLastPathComponent()
                .appendingPathComponent("\(url.lastPathComponent).broken-\(stamp)")
            try FileManager.default.moveItem(at: url, to: broken)
            return (LearningLibrary(), broken)
        }
    }

    public func save(_ library: LearningLibrary) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try OutputStore.writeAtomically(encoder.encode(library), to: url)
    }
}
