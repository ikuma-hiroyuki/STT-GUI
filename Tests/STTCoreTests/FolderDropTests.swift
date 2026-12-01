import Foundation
import Testing
@testable import STTCore

@Suite struct FolderDropTests {
    private func folder(_ root: URL, _ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func message(_ urls: [URL], as target: FolderDrop.Target, input: URL?, running: Bool = false) -> String? {
        if case .failure(let rejection) = FolderDrop.check(urls, as: target, input: input, isRunning: running) {
            return rejection.message
        }
        return nil
    }

    @Test func フォルダ1つは受け付ける() throws {
        let root = try makeTempDir()
        let input = try folder(root, "in"), output = try folder(root, "out")
        #expect(FolderDrop.check([input], as: .input, input: nil, isRunning: false) == .success(input))
        #expect(FolderDrop.check([output], as: .output, input: input, isRunning: false) == .success(output))
        // 対象の中のフォルダは出力先にできる
        let inner = try folder(input, "STT-GUI出力")
        #expect(FolderDrop.check([inner], as: .output, input: input, isRunning: false) == .success(inner))
    }

    @Test func 受け付けない理由は順に判定する() throws {
        let root = try makeTempDir()
        let input = try folder(root, "in")
        let file = try touch(root, "a.txt")
        #expect(message([file, input], as: .output, input: nil, running: true)
                == "実行中はフォルダを変更できません。停止してから指定してください。")
        #expect(message([file, input], as: .output, input: nil) == "先に対象フォルダを指定してください。")
        #expect(message([file, input], as: .input, input: nil) == "フォルダを1つだけドロップしてください。")
        #expect(message([], as: .input, input: nil) == "フォルダを1つだけドロップしてください。")
        #expect(message([file], as: .input, input: nil) == "ファイルは指定できません。フォルダをドロップしてください。")
        #expect(message([input], as: .output, input: input) == "対象フォルダと同じ場所は、出力先にできません。")
    }

    @Test func 別の表記の同じ場所も断る() throws {
        let root = try makeTempDir()
        let input = try folder(root, "対象フォルダ")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: input)
        let slash = URL(fileURLWithPath: input.path + "/", isDirectory: true)
        let expected = "対象フォルダと同じ場所は、出力先にできません。"
        #expect(message([slash], as: .output, input: input) == expected)
        #expect(message([link], as: .output, input: input) == expected)
        #expect(message([input], as: .output, input: link) == expected)
    }

    @Test func 確認の画面を開いている間は受け付けない() throws {
        let root = try makeTempDir()
        let expected: Result<URL, FolderDrop.Rejection> = .failure(.init(message: "確認の画面を閉じてから指定してください。"))
        for target in [FolderDrop.Target.input, .output] {
            #expect(FolderDrop.check([root], as: target, input: nil, isRunning: false, isConfirming: true) == expected)
        }
    }

    @Test func 受け皿は落とした位置で決める() {
        let size = CGSize(width: 1080, height: 660)
        func zone(_ x: Double, _ y: Double) -> FolderDrop.Target? {
            FolderDrop.zone(at: CGPoint(x: x, y: y), in: size)
        }
        // 余白は24、受け皿の間は20、下の説明の分は40
        #expect(zone(270, 300) == .input)
        #expect(zone(810, 300) == .output)
        #expect(zone(24, 24) == .input)
        #expect(zone(529, 595) == .input)
        #expect(zone(551, 24) == .output)
        #expect(zone(1055, 595) == .output)
        for (x, y) in [(10.0, 300.0), (540, 300), (1070, 300), (270, 10), (270, 620), (810, 650)] {
            #expect(zone(x, y) == nil)
        }
    }

    /// SwiftUI は performDrop の後にも dropUpdated を呼ぶ(2026-12-01 に模擬と実機の録画で確認)
    @Test func ドロップの後に届く位置の更新は重なりとみなさない() {
        var hover = DropHover()
        hover.enter(CGPoint(x: 1, y: 1))
        hover.update(CGPoint(x: 2, y: 2))
        #expect(hover.location == CGPoint(x: 2, y: 2))
        hover.drop()
        #expect(hover.location == nil)
        hover.update(CGPoint(x: 2, y: 2))
        #expect(hover.location == nil)
        // 次のドラッグが入れば、また重なりを追う
        hover.enter(CGPoint(x: 3, y: 3))
        hover.update(CGPoint(x: 4, y: 4))
        #expect(hover.location == CGPoint(x: 4, y: 4))
        hover.exit()
        #expect(hover.location == nil)
    }
}
