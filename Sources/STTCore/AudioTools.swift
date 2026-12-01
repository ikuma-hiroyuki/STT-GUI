import Foundation

/// ffmpeg と ffprobe の呼び出し
public struct AudioTools: Sendable {
    public let ffmpeg: URL
    let runner: CommandRunning

    public init(ffmpeg: URL, runner: CommandRunning) {
        self.ffmpeg = ffmpeg
        self.runner = runner
    }

    public func extractAudio(from video: URL, to output: URL, timeout: TimeInterval? = nil) async throws {
        try await ffmpeg(["-y", "-i", video.path, "-vn", "-c:a", "aac", output.path], timeout: timeout)
    }

    /// 16kHzモノラルの f32le に変換する
    public func pcm16kMono(from audio: URL, workDirectory: URL, timeout: TimeInterval? = nil) async throws -> Data {
        let output = workDirectory.appendingPathComponent("pcm.f32")
        try await ffmpeg(["-y", "-i", audio.path, "-ac", "1", "-ar", "16000", "-f", "f32le", output.path], timeout: timeout)
        return try Data(contentsOf: output)
    }

    /// 無音の中央の時刻(秒)
    public func silenceMidpoints(of audio: URL, timeout: TimeInterval? = nil) async throws -> [Double] {
        let result = try await ffmpeg(["-i", audio.path, "-af", "silencedetect=noise=-35dB:d=0.20", "-f", "null", "-"],
                                      timeout: timeout, logLevel: "info")
        return String(decoding: result.stderr, as: UTF8.self)
            .matches(of: #/silence_end: ([0-9.]+) \| silence_duration: ([0-9.]+)/#)
            .compactMap { match in
                guard let end = Double(match.1), let length = Double(match.2) else { return nil }
                return end - length / 2
            }
    }

    /// 30秒以下の区間に分ける。18〜29秒の最後の無音で区切り、なければ28秒
    public static func chunkBoundaries(sampleCount: Int, pauses: [Int], rate: Int = 16000) -> [Int] {
        var boundaries = [0]
        while sampleCount - boundaries.last! > 30 * rate {
            let start = boundaries.last!
            let end = pauses.filter { $0 >= start + 18 * rate && $0 <= start + 29 * rate }.max() ?? start + 28 * rate
            boundaries.append(end)
        }
        boundaries.append(sampleCount)
        return boundaries
    }

    /// 長さ(秒)。調べられなければ nil
    public func duration(of media: URL) async throws -> Double? {
        let ffprobe = ffmpeg.deletingLastPathComponent().appendingPathComponent("ffprobe")
        let spec = CommandSpec(executable: ffprobe, arguments: [
            "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", media.path,
        ], timeout: 60)
        do {
            let result = try await runner.run(spec, onOutput: nil)
            return Double(String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    @discardableResult
    func ffmpeg(_ arguments: [String], timeout: TimeInterval?, logLevel: String = "error") async throws -> CommandResult {
        let spec = CommandSpec(executable: ffmpeg,
                               arguments: ["-nostdin", "-hide_banner", "-loglevel", logLevel] + arguments,
                               timeout: timeout)
        let result = try await runner.run(spec, onOutput: nil)
        if result.timedOut { throw ASRError.failed("ffmpeg が時間制限を超えました") }
        guard result.exitCode == 0 else { throw ASRError.failed("ffmpeg に失敗しました: \(tail(result.stderr))") }
        return result
    }
}

/// エラー表示に使う出力の末尾
func tail(_ data: Data, lines: Int = 8) -> String {
    String(decoding: data, as: UTF8.self)
        .split(separator: "\n", omittingEmptySubsequences: true)
        .suffix(lines)
        .joined(separator: "\n")
}
