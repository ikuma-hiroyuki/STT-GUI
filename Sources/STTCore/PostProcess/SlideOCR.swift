import Foundation

public struct Slide: Codable, Equatable, Sendable {
    public var time: Double
    public var lines: [String]

    public init(time: Double, lines: [String]) {
        self.time = time
        self.lines = lines
    }
}

/// 動画からスライドの切り替わりを取り出し、手元でOCRする
public struct SlideOCR: Sendable {
    private let tools: AudioTools
    private let helper: URL
    private let runner: CommandRunning

    public init(ffmpeg: URL, helper: URL, runner: CommandRunning) {
        tools = AudioTools(ffmpeg: ffmpeg, runner: runner)
        self.helper = helper
        self.runner = runner
    }

    /// フレームを撮る間隔(秒)
    static let interval = 5

    public func slides(video: URL, workDirectory: URL, timeout: TimeInterval = 3600,
                       log: @escaping @Sendable (String) -> Void) async throws -> [Slide] {
        let pattern = workDirectory.appendingPathComponent("frame_%05d.png").path
        // 場面転換の瞬間は演出や入力途中の画像になるため、一定の間隔で撮って後でまとめる
        try await tools.ffmpeg(["-y", "-i", video.path, "-vf", "fps=1/\(Self.interval)", pattern], timeout: timeout)
        var frames: [(time: Double, path: String)] = []
        while FileManager.default.fileExists(atPath: String(format: pattern, frames.count + 1)) {
            frames.append((Double(frames.count * Self.interval), String(format: pattern, frames.count + 1)))
        }
        guard !frames.isEmpty else { throw ASRError.failed("動画からスライドの画像を取り出せませんでした") }
        log("動画の画像を\(frames.count)枚読み取ります")

        var lines: [String: [String]] = [:]
        for start in stride(from: 0, to: frames.count, by: 100) {
            let batch = frames[start..<min(start + 100, frames.count)].map(\.path)
            let output = try await runner.run(
                CommandSpec(executable: helper, arguments: batch, timeout: timeout), onOutput: nil)
            guard output.exitCode == 0, !output.timedOut else {
                throw ASRError.failed("OCRに失敗しました: \(tail(output.stderr))")
            }
            lines.merge(Self.parseHelperOutput(String(decoding: output.stdout, as: UTF8.self))) { $1 }
        }
        guard !lines.isEmpty else { throw ASRError.failed("OCRの結果がありません") }
        return Self.merge(frames.map { Slide(time: $0.time, lines: lines[$0.path] ?? []) })
    }

    /// 似た内容が続くフレームを1枚のスライドにする。開始時刻は最初のもの、文字は最も多いもの。
    /// 文字のないフレームは無視する
    static func merge(_ frames: [Slide]) -> [Slide] {
        var slides: [Slide] = []
        for frame in frames where !frame.lines.isEmpty {
            guard let last = slides.last, similar(last.lines, frame.lines) else {
                slides.append(frame)
                continue
            }
            if frame.lines.joined().count > last.lines.joined().count {
                slides[slides.count - 1].lines = frame.lines
            }
        }
        return slides
    }

    /// 少ない方の2文字の並びが、多い方に6割以上含まれる(文字が増えていく途中も同じとみなす)
    private static func similar(_ a: [String], _ b: [String]) -> Bool {
        func bigrams(_ lines: [String]) -> Set<String> {
            let characters = Array(lines.joined().filter { !$0.isWhitespace })
            guard characters.count > 1 else { return Set(characters.map(String.init)) }
            return Set((0..<characters.count - 1).map { String(characters[$0...$0 + 1]) })
        }
        let x = bigrams(a), y = bigrams(b)
        let smaller = min(x.count, y.count)
        return smaller > 0 && Double(x.intersection(y).count) / Double(smaller) >= 0.6
    }

    public static func parseHelperOutput(_ text: String) -> [String: [String]] {
        struct Line: Decodable {
            var file: String
            var lines: [String]
        }
        var found: [String: [String]] = [:]
        for row in text.split(separator: "\n") {
            if let line = try? JSONDecoder().decode(Line.self, from: Data(row.utf8)) {
                found[line.file] = line.lines
            }
        }
        return found
    }

    /// 校正に渡す用語の候補
    public static func terms(_ slides: [Slide], limit: Int = 400) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for line in slides.flatMap(\.lines) {
            let term = line.trimmingCharacters(in: .whitespaces)
            if term.count >= 2 && seen.insert(term).inserted { terms.append(term) }
            if terms.count == limit { break }
        }
        return terms
    }
}
