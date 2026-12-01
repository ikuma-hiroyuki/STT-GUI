import Foundation

/// 結果の窓が指す項目。開いた時点の出力先と対象フォルダを覚える
public struct ResultRef: Codable, Hashable, Sendable {
    public var outputRoot: String
    public var inputRoot: String
    public var title: String

    public init(outputRoot: String, inputRoot: String, title: String) {
        self.outputRoot = outputRoot
        self.inputRoot = inputRoot
        self.title = title
    }

    /// 編集中の項目のうち、この出力先で対象に含まれるものがあるか
    public static func isEditing(_ editing: Set<ResultRef>, outputRoot: String, titles: [String]) -> Bool {
        let wanted = Set(titles)
        return editing.contains { $0.outputRoot == outputRoot && wanted.contains($0.title) }
    }
}
