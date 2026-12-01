import Foundation

public enum Stage: String, Codable, Sendable { case transcribe, proofread, structure }
public enum RecordState: String, Codable, Sendable { case done, failed }
/// 後処理でスライドのOCRを使えたか
public enum OCRState: String, Codable, Sendable { case used, failed, noVideo }

public struct FileStamp: Codable, Equatable, Sendable {
    public var size: Int64
    public var modified: Double

    public init(size: Int64, modified: Double) {
        self.size = size
        self.modified = modified
    }

    public static func of(_ url: URL) throws -> FileStamp {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return FileStamp(size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                         modified: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }
}

public struct StageRecord: Codable, Equatable, Sendable {
    public var title: String
    public var stage: Stage
    public var asr: ModelRef
    public var proofreader: ModelRef?
    public var structurer: ModelRef?
    /// 文字起こしは元の音声か動画、後処理は直前の工程の出力
    public var input: FileStamp
    public var state: RecordState
    public var error: String?
    public var seconds: Double
    public var ocr: OCRState?
    /// 実行したエフォート。確認用で、完了の判定には使わない
    public var effort: String?
    /// 完了済みの作り直しが失敗した理由。前の結果は残っている
    public var redoError: String?
    /// 指示に入れた、人の直しから学んだ例の数。確認用で、完了の判定には使わない
    public var examples: Int?

    public init(title: String, stage: Stage, asr: ModelRef, proofreader: ModelRef? = nil, structurer: ModelRef? = nil,
                input: FileStamp, state: RecordState = .done, error: String? = nil, seconds: Double = 0,
                ocr: OCRState? = nil, effort: String? = nil, redoError: String? = nil, examples: Int? = nil) {
        self.title = title
        self.stage = stage
        self.asr = asr
        self.proofreader = proofreader
        self.structurer = structurer
        self.input = input
        self.state = state
        self.error = error
        self.seconds = seconds
        self.ocr = ocr
        self.effort = effort
        self.redoError = redoError
        self.examples = examples
    }
}

public struct OutputPaths: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// 完成品以外はすべてここに置く。出力先の直下は、これと完成品の2つだけにする
    public var work: URL { root.appendingPathComponent("中間ファイル") }
    public var logs: URL { url("ログ") }

    private func url(_ components: String...) -> URL {
        components.reduce(work) { $0.appendingPathComponent($1) }
    }

    public func finished(_ title: String) -> URL {
        root.appendingPathComponent("完成品").appendingPathComponent("\(title).txt")
    }

    public func transcript(_ asr: ModelRef, _ title: String) -> URL {
        url("文字起こし", asr.folderName, "\(title).txt")
    }

    public func segments(_ asr: ModelRef, _ title: String) -> URL {
        url("文字起こし", asr.folderName, "\(title).segments.json")
    }

    public func ocr(_ title: String) -> URL {
        url("OCR", "\(title).json")
    }

    public func proofread(_ asr: ModelRef, _ ai: ModelRef, _ title: String) -> URL {
        url("校正", asr.folderName, ai.folderName, "\(title).txt")
    }

    public func proofreadSegments(_ asr: ModelRef, _ ai: ModelRef, _ title: String) -> URL {
        url("校正", asr.folderName, ai.folderName, "\(title).segments.json")
    }

    public func correctionTable(_ asr: ModelRef, _ ai: ModelRef) -> URL {
        url("校正", asr.folderName, ai.folderName, "対応表.tsv")
    }

    public func structured(_ asr: ModelRef, _ proofreader: ModelRef?, _ structurer: ModelRef, _ title: String) -> URL {
        let combination = "\(proofreader?.folderName ?? "校正なし")__\(structurer.folderName)"
        return url("文章構成", asr.folderName, combination, "\(title).txt")
    }

    public var manifest: URL { url("manifest.json") }
    var published: URL { url("published.json") }

    /// 完成品に最後に写したAIの本文。人の直しかどうかはこれと比べる
    public func publishedCopy(_ title: String) -> URL {
        url("写した版", "\(title).txt")
    }

    /// AIの版が分からないまま完成品を保存した印。あるあいだは元のファイルを信じない
    func unknownBaselineMark(_ title: String) -> URL {
        url("写した版", "\(title).unknown")
    }

    /// 上書きする前の人の直しを残す場所。日時は現地時刻
    public func handEditBackup(_ title: String, at date: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return url("人の直し", "\(title)_\(formatter.string(from: date)).txt")
    }

    /// 今の日時の人の直しの写しの場所。同じ秒に写しても前の写しを上書きしないよう、あれば番号を付ける
    public func uniqueHandEditBackup(_ title: String) -> URL {
        let base = handEditBackup(title, at: Date())
        var candidate = base
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = base.deletingPathExtension().lastPathComponent + "_\(number)"
            candidate = base.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension("txt")
            number += 1
        }
        return candidate
    }

    /// アプリで保存した完成品の本文
    func savedCopy(_ title: String) -> URL {
        url("保存した版", "\(title).txt")
    }
}

/// 出力先のマニフェストを管理し、完了判定を行う
public actor OutputStore {
    public nonisolated let paths: OutputPaths
    private var records: [String: StageRecord] = [:]
    /// 読めない manifest.json がある。最初に書くときに退避する
    private var unreadableManifest = false

    public init(root: URL) throws {
        paths = OutputPaths(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: paths.manifest.path) else { return }
        let data = try Data(contentsOf: paths.manifest)
        do {
            records = try JSONDecoder().decode([String: StageRecord].self, from: data)
        } catch {
            unreadableManifest = true
        }
    }

    /// 一時ファイルに書いてから置き換える
    public static func writeAtomically(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// OCRに失敗した結果は、出力があっても未完了とする
    public func isComplete(output: URL, expected: StageRecord) -> Bool {
        matches(output: output, expected: expected) && records[key(output)]?.ocr != .failed
    }

    /// 同じ条件で作った出力があるか(OCRの成否は問わない)
    public func matches(output: URL, expected: StageRecord) -> Bool {
        guard let record = records[key(output)],
              record.state == .done,
              record.title == expected.title, record.stage == expected.stage,
              record.asr == expected.asr, record.proofreader == expected.proofreader,
              record.structurer == expected.structurer, record.input == expected.input,
              let size = try? FileStamp.of(output).size, size > 0
        else { return false }
        return true
    }

    public func record(_ record: StageRecord, output: URL) throws {
        if unreadableManifest {
            // 別の用途のファイルかもしれないので、消さずに名前を変えて残す
            let stamp = Int(Date().timeIntervalSince1970)
            try FileManager.default.moveItem(
                at: paths.manifest, to: paths.work.appendingPathComponent("manifest.json.broken-\(stamp)"))
            unreadableManifest = false
        }
        records[key(output)] = record
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.writeAtomically(encoder.encode(records), to: paths.manifest)
    }

    /// 完了済みの作り直しが失敗した。前の成功の記録は残し、理由だけを足す
    public func noteRedoFailure(output: URL, message: String) throws {
        guard var record = records[key(output)] else { return }
        record.redoError = message
        try self.record(record, output: output)
    }

    /// 作り直しの失敗の表示を消す。前の成功の記録はそのまま
    public func clearRedoFailure(output: URL) throws {
        guard var record = records[key(output)], record.redoError != nil else { return }
        record.redoError = nil
        try self.record(record, output: output)
    }

    /// 後処理の最後の出力を完成品に写し、写した版にも同じ本文を書く。
    /// force でなければ、同じ出力を写し済みの完成品と、人の直しかもしれない完成品には触らない。
    /// force で人の直しかもしれない完成品を上書きするときは、先に人の直しのフォルダに写し、その場所を返す
    @discardableResult
    public func publish(title: String, from source: URL, force: Bool) throws -> URL? {
        let destination = paths.finished(title)
        var sources = readPublished() ?? [:]
        if !force && sources[title] == key(source) && FileManager.default.fileExists(atPath: destination.path) {
            return nil
        }
        // 書き換える前に判定する。完成品を書くと日時が変わり、元のファイルを信じてよいかの判定が変わる
        let new = try Data(contentsOf: source)
        // 読めない完成品は、ないものとして扱わない(読めない人の直しを上書きしない)
        let current = try readIfExists(destination)
        let ai = aiData(title: title)
        var backup: URL?
        if let current {
            let mayBeHandEdited = ai.map { $0 != current } ?? (current != new)
            if mayBeHandEdited {
                guard force else { return nil }
                let place = uniqueBackup(title)
                try Self.writeAtomically(current, to: place)
                backup = place
            }
        }
        if force, let saved = try backUpSavedCopy(title, besides: [current, new, ai]) {
            backup = backup ?? saved
        }
        try Self.writeAtomically(new, to: destination)
        try Self.writeAtomically(new, to: paths.publishedCopy(title))
        try removeIfExists(paths.unknownBaselineMark(title))
        sources[title] = key(source)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.writeAtomically(encoder.encode(sources), to: paths.published)
        if force { try removeSavedCopy(title) }
        return backup
    }

    /// 写した版がない項目で、元のファイルを信じてよければ写した版を作る。工程が出力を書き換える前に呼ぶ
    public func captureBaseline(title: String) throws {
        guard !FileManager.default.fileExists(atPath: paths.publishedCopy(title).path),
              let data = trustedSourceData(title: title) else { return }
        try Self.writeAtomically(data, to: paths.publishedCopy(title))
    }

    /// 完成品のもとになったAIの本文。分からなければ nil
    public func aiVersion(title: String) -> String? {
        aiData(title: title).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// 完成品とAIの本文がどちらもあり、中身が違う
    public func isHandEdited(title: String) -> Bool {
        guard let ai = aiData(title: title), let current = try? Data(contentsOf: paths.finished(title)) else { return false }
        return ai != current
    }

    /// published.json に記録した、完成品の元のファイル
    public func publishedSource(title: String) -> URL? {
        guard let recorded = readPublished()?[title] else { return nil }
        return recorded.hasPrefix("/") ? URL(fileURLWithPath: recorded) : paths.work.appendingPathComponent(recorded)
    }

    /// 完成品を書き、保存した版にも同じ本文を書く。写した版は変えない。
    /// AIの版が分からなければ、その印を残す。完成品を書くと日時が新しくなり、信じてよくない元のファイルが
    /// AIの版に見えてしまうため
    public func saveFinished(title: String, text: String) throws {
        let data = Data(text.utf8)
        if aiData(title: title) == nil {
            try Self.writeAtomically(Data(), to: paths.unknownBaselineMark(title))
        }
        try Self.writeAtomically(data, to: paths.finished(title))
        try Self.writeAtomically(data, to: paths.savedCopy(title))
    }

    public func savedCopy(title: String) -> String? {
        (try? Data(contentsOf: paths.savedCopy(title))).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// AIの本文を完成品に書く。今の完成品がAIの版と違えば、先に人の直しのフォルダに写す
    public func revertFinished(title: String) throws {
        guard let ai = aiData(title: title) else { throw ASRError.failed("AIの版が見つかりません: \(title)") }
        let current = try readIfExists(paths.finished(title))
        if let current, current != ai {
            try Self.writeAtomically(current, to: uniqueBackup(title))
        }
        try backUpSavedCopy(title, besides: [current, ai])
        try Self.writeAtomically(ai, to: paths.finished(title))
        try removeSavedCopy(title)
    }

    private func readPublished() -> [String: String]? {
        try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: paths.published))
    }

    /// 写した版。なければ、信じてよい元のファイル
    private func aiData(title: String) -> Data? {
        if let copy = try? Data(contentsOf: paths.publishedCopy(title)) { return copy }
        return trustedSourceData(title: title)
    }

    /// 元のファイルが完成品より新しくなければ、写したときのままとみなす。
    /// AIの版が分からないまま保存した印があれば、日時に依らず信じない
    private func trustedSourceData(title: String) -> Data? {
        guard !FileManager.default.fileExists(atPath: paths.unknownBaselineMark(title).path),
              let source = publishedSource(title: title),
              let sourceDate = modificationDate(source),
              let finishedDate = modificationDate(paths.finished(title)),
              sourceDate <= finishedDate
        else { return nil }
        return try? Data(contentsOf: source)
    }

    private func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// 同じ秒に写しても前の写しを上書きしない
    private func uniqueBackup(_ title: String) -> URL {
        paths.uniqueHandEditBackup(title)
    }

    private func readIfExists(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    /// 保存した版を消す前に、ほかのどこにもない本文なら人の直しのフォルダに写し、その場所を返す
    @discardableResult
    private func backUpSavedCopy(_ title: String, besides known: [Data?]) throws -> URL? {
        guard let saved = try readIfExists(paths.savedCopy(title)), !known.contains(saved) else { return nil }
        let place = uniqueBackup(title)
        try Self.writeAtomically(saved, to: place)
        return place
    }

    private func removeSavedCopy(_ title: String) throws {
        try removeIfExists(paths.savedCopy(title))
    }

    private func removeIfExists(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    public func lastRecord(output: URL) -> StageRecord? {
        records[key(output)]
    }

    private func key(_ output: URL) -> String {
        let root = paths.work.standardizedFileURL.path + "/"
        let path = output.standardizedFileURL.path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }
}
