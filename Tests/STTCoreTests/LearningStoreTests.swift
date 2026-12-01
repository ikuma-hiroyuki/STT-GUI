import Foundation
import Testing
@testable import STTCore

/// 保存は秒までなので、日付は整数秒で作る
private func example(_ kind: LearnedKind = .term, _ before: String, _ after: String, _ seconds: TimeInterval,
                     title: String = "回", enabled: Bool = true) -> LearnedExample {
    LearnedExample(kind: kind, before: before, after: after, title: title, folder: "/f/\(title)",
                   date: Date(timeIntervalSince1970: seconds), enabled: enabled)
}

@Suite struct LearningStoreTests {
    @Test func 同じ例はまとめて使うかどうかを保つ() throws {
        var library = LearningLibrary()
        let first = example(.term, "せいど", "精度", 1, title: "古い回")
        library.merge([first])
        library.setEnabled(false, id: first.id)
        library.merge([example(.term, "せいど", "精度", 2, title: "新しい回")])

        #expect(library.examples.count == 1)
        let merged = try #require(library.examples.first)
        #expect(merged.id == first.id)
        #expect(!merged.enabled)
        #expect(merged.date == Date(timeIntervalSince1970: 2))
        #expect(merged.title == "新しい回")
        #expect(merged.folder == "/f/新しい回")
    }

    @Test func 保存し直しても前の例は消えない() throws {
        let store = LearningStore(url: try makeTempDir().appendingPathComponent("学習材料.json"))
        let a = example(.term, "a", "A", 1)
        let b = example(.term, "b", "B", 2)
        var library = LearningLibrary()
        library.merge([a])
        try store.save(library)
        library = try store.load().library
        library.merge([b])
        try store.save(library)

        #expect(try store.load().library.examples == [a, b])

        library.remove(id: a.id)
        #expect(library.examples == [b])
    }

    @Test func 工程ごとに新しい順に上限まで() {
        var library = LearningLibrary()
        library.limit = 2
        library.merge([
            example(.term, "a", "A", 1),
            example(.punctuation, "b", "b、", 3),
            example(.filler, "えーと", "", 2),
            example(.paragraph, "前。後", "前。\n\n後", 4),
            example(.term, "d", "D", 5, enabled: false),
        ])

        #expect(library.active(for: .proofread).map(\.date.timeIntervalSince1970) == [3, 2])
        #expect(library.active(for: .structure).map(\.kind) == [.paragraph])
    }

    @Test func 負の上限は例を渡さない() {
        var library = LearningLibrary()
        library.limit = -1
        library.merge([example(.term, "a", "A", 1)])

        #expect(library.active(for: .proofread).isEmpty)
    }

    @Test func 読み書きできる() throws {
        let url = try makeTempDir().appendingPathComponent("下の階層/学習材料.json")
        let store = LearningStore(url: url)
        let empty = try store.load()
        #expect(empty.library == LearningLibrary())
        #expect(empty.broken == nil)

        var library = LearningLibrary()
        library.limit = 5
        library.merge([example(.term, "a", "A", 1), example(.paragraph, "b", "B", 2, enabled: false)])
        try store.save(library)

        let loaded = try store.load()
        #expect(loaded.library == library)
        #expect(loaded.broken == nil)
    }

    @Test func 壊れたファイルは名前を変えて残す() throws {
        let dir = try makeTempDir()
        let url = try touch(dir, "学習材料.json", "{broken")

        let loaded = try LearningStore(url: url).load()

        #expect(loaded.library == LearningLibrary())
        let broken = try #require(loaded.broken)
        #expect(broken.lastPathComponent.hasPrefix("学習材料.json.broken-"))
        #expect(try String(contentsOf: broken, encoding: .utf8) == "{broken")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 1)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func 外部に送る例は外部のAIの段階の分だけ数える() {
        let proofread = [example(.term, "a", "A", 1), example(.term, "b", "B", 2)]
        let structure = [example(.paragraph, "c", "C", 3)]
        func count(_ proofreader: AIProvider?, _ structurer: AIProvider?) -> Int {
            LearningLibrary.externalCount(proofread: proofread, structure: structure,
                                          proofreader: proofreader, structurer: structurer)
        }
        #expect(count(.codex, .claude) == 3)
        #expect(count(.codex, .ollama) == 2)
        #expect(count(.mlx, .claude) == 1)
        #expect(count(.ollama, .mlx) == 0)
        #expect(count(nil, .codex) == 1)
        #expect(count(nil, nil) == 0)
    }
}
