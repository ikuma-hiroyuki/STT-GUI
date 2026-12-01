import CoreGraphics
import Foundation

/// 画面にドロップされたフォルダの検査
public enum FolderDrop {
    public enum Target: Sendable { case input, output }

    public struct Rejection: Error, Equatable, Sendable {
        public var message: String
    }

    /// isConfirming は、実行前の確認の画面を開いている間。確認した対象と違う場所に実行しないようにする
    public static func check(_ urls: [URL], as target: Target, input: URL?, isRunning: Bool,
                             isConfirming: Bool = false) -> Result<URL, Rejection> {
        func reject(_ message: String) -> Result<URL, Rejection> { .failure(Rejection(message: message)) }
        if isRunning { return reject("実行中はフォルダを変更できません。停止してから指定してください。") }
        if isConfirming { return reject("確認の画面を閉じてから指定してください。") }
        if target == .output && input == nil { return reject("先に対象フォルダを指定してください。") }
        guard urls.count == 1, let url = urls.first else { return reject("フォルダを1つだけドロップしてください。") }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return reject("ファイルは指定できません。フォルダをドロップしてください。")
        }
        if target == .output, let input, canonical(url) == canonical(input) {
            return reject("対象フォルダと同じ場所は、出力先にできません。")
        }
        return .success(url)
    }

    /// 画面に重ねる受け皿の寸法。表示と判定で同じ値を使う
    public static let zoneMargin: CGFloat = 24
    public static let zoneSpacing: CGFloat = 20
    public static let zoneNoteHeight: CGFloat = 40

    /// 重ねた2つの受け皿のどちらに落としたか。受け皿の外なら nil
    public static func zone(at point: CGPoint, in size: CGSize) -> Target? {
        let width = (size.width - zoneMargin * 2 - zoneSpacing) / 2
        let bottom = size.height - zoneMargin - zoneNoteHeight
        guard point.y >= zoneMargin, point.y < bottom else { return nil }
        if point.x >= zoneMargin && point.x < zoneMargin + width { return .input }
        let right = size.width - zoneMargin
        if point.x >= right - width && point.x < right { return .output }
        return nil
    }

    /// シンボリックリンク、末尾の /、文字の合成の違いを揃える
    private static func canonical(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.precomposedStringWithCanonicalMapping
    }
}

/// ドラッグが画面のどこに重なっているか
public struct DropHover: Sendable {
    /// 重なっていなければ nil
    public private(set) var location: CGPoint?
    private var dropped = false

    public init() {}

    public mutating func enter(_ point: CGPoint) {
        dropped = false
        location = point
    }

    /// SwiftUI は落とした後にも位置の更新を呼ぶ。受け取ると受け皿が出直し、終了の通知がないので残る
    public mutating func update(_ point: CGPoint) {
        if !dropped { location = point }
    }

    public mutating func exit() {
        location = nil
    }

    public mutating func drop() {
        dropped = true
        location = nil
    }
}
