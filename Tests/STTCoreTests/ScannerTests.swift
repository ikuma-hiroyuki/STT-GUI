import Foundation
import Testing
@testable import STTCore

@Suite struct ScannerTests {
    @Test func 音声と動画を同じタイトルでまとめる() throws {
        let root = try makeTempDir()
        try touch(root, "音声/001_a.m4a")
        try touch(root, "動画/001_a.mp4")
        let items = try MediaScanner.scan(folder: root, excluding: nil)
        #expect(items.count == 1)
        #expect(items[0].title == "001_a")
        #expect(items[0].videoNumber == "001")
        #expect(items[0].audio?.pathExtension == "m4a")
        #expect(items[0].video?.pathExtension == "mp4")
        #expect(items[0].hasDuplicate == false)
    }

    @Test func 数字がないタイトルは全体が番号になる() throws {
        let root = try makeTempDir()
        try touch(root, "intro.mp3")
        #expect(try MediaScanner.scan(folder: root, excluding: nil)[0].videoNumber == "intro")
    }

    @Test func 出力先フォルダは除外する() throws {
        let root = try makeTempDir()
        try touch(root, "STT-GUI出力/x.m4a")
        try touch(root, "y.m4a")
        let items = try MediaScanner.scan(folder: root, excluding: root.appendingPathComponent("STT-GUI出力"))
        #expect(items.map(\.title) == ["y"])
    }

    @Test func 同じタイトルの音声が2つあれば重複になる() throws {
        let root = try makeTempDir()
        try touch(root, "a/x.m4a")
        try touch(root, "b/x.wav")
        let items = try MediaScanner.scan(folder: root, excluding: nil)
        #expect(items.count == 1)
        #expect(items[0].hasDuplicate)
    }

    @Test func NFCとNFDの名前は同じ項目になる() throws {
        let root = try makeTempDir()
        try touch(root, "音声/\u{30AC}.m4a")
        try touch(root, "動画/\u{30AB}\u{3099}.mp4")
        let items = try MediaScanner.scan(folder: root, excluding: nil)
        #expect(items.count == 1)
        #expect(items[0].audio != nil && items[0].video != nil)
    }

    @Test func 対象外の拡張子と隠しファイルは無視する() throws {
        let root = try makeTempDir()
        try touch(root, "memo.txt")
        try touch(root, ".hidden.m4a")
        #expect(try MediaScanner.scan(folder: root, excluding: nil).isEmpty)
    }

    @Test func タイトルは番号順に並ぶ() throws {
        let root = try makeTempDir()
        for n in ["10_c.m4a", "2_b.m4a", "1_a.m4a"] { try touch(root, n) }
        #expect(try MediaScanner.scan(folder: root, excluding: nil).map(\.title) == ["1_a", "2_b", "10_c"])
    }

    @Test func 別のモデルは別のフォルダになる() {
        func name(_ model: String) -> String { ModelRef(engine: "qwen", model: model).folderName }
        let all = [name("orgA/X"), name("orgB/X"), name("X"), name("/Users/a/models/X"), name("/Volumes/b/X")]
        #expect(Set(all).count == all.count)
        #expect(all.allSatisfy { !$0.contains("/") })
        #expect(name("/Users/a/models/X") == name("/Users/a/models/X"))
        #expect(name("/very/" + String(repeating: "long/", count: 80) + "X").utf8.count < 100)
    }

    @Test func 大文字小文字だけが違う名前は1つの項目になる() throws {
        let root = try makeTempDir()
        try touch(root, "音声/Intro.m4a")
        try touch(root, "動画/intro.mp4")
        let items = try MediaScanner.scan(folder: root, excluding: nil)
        #expect(items.count == 1)
        #expect(items.first?.title == "Intro")
        #expect(items.first?.audio != nil && items.first?.video != nil)
    }

    @Test func folderNameはスラッシュを除く() {
        let ref = ModelRef(engine: "qwen", model: "mlx-community/Qwen3-ASR-1.7B-8bit")
        #expect(ref.folderName == "qwen_mlx-community--Qwen3-ASR-1.7B-8bit")
        #expect(ModelRef(engine: "user:abc", model: "m:1").folderName == "user-abc_m-1")
    }

    @Test func 対象外の音声と動画を相対パスで返す() throws {
        let root = try makeTempDir()
        for name in ["a.m4a", "b.ogg", "sub/c.avi", "d.txt", "e.srt", ".hidden.ogg", "STT-GUI出力/f.ogg"] {
            try touch(root, name)
        }
        let result = try MediaScanner.scanAll(folder: root, excluding: root.appendingPathComponent("STT-GUI出力"),
                                              isMedia: { ["ogg", "avi"].contains($0) })
        #expect(result.items.map(\.title) == ["a"])
        #expect(result.unsupported == ["b.ogg", "sub/c.avi"])
    }

    @Test func 対象外だけでも件数が分かり対応形式だけなら空() throws {
        let supported = try makeTempDir()
        try touch(supported, "a.m4a")
        try touch(supported, "b.mp4")
        #expect(try MediaScanner.scanAll(folder: supported, excluding: nil).unsupported == [])
        let others = try makeTempDir()
        try touch(others, "2.ogg")
        try touch(others, "10.OPUS")
        let result = try MediaScanner.scanAll(folder: others, excluding: nil, isMedia: { ["ogg", "opus"].contains($0) })
        #expect(result.items == [])
        #expect(result.unsupported == ["2.ogg", "10.OPUS"])
    }

    @Test func 対象外の判定は拡張子ごとに1回だけ調べる() throws {
        let root = try makeTempDir()
        for name in ["a.zzz", "b.ZZZ", "c.yyy", "d.yyy", "e.m4a"] { try touch(root, name) }
        var asked: [String] = []
        let result = try MediaScanner.scanAll(folder: root, excluding: nil) { ext in
            asked.append(ext)
            return ext == "zzz"
        }
        #expect(result.unsupported == ["a.zzz", "b.ZZZ"])
        #expect(asked.sorted() == ["yyy", "zzz"])
    }

    @Test func macOSの型の情報で音声と動画を見分ける() {
        #expect(MediaScanner.isMedia("avi"))
        #expect(!MediaScanner.isMedia("txt"))
        #expect(!MediaScanner.isMedia(""))
    }
}
