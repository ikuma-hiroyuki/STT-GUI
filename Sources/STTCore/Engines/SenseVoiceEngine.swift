import Foundation

/// transcribe.cpp で作った実行ファイルに、モデルと f32 の音声の区間を渡す
public struct SenseVoiceEngine: ASREngine {
    public let id = "sensevoice"
    public let displayName = "SenseVoice"
    private let locator: ToolLocator
    private let runner: CommandRunning

    public init(locator: ToolLocator, runner: CommandRunning) {
        self.locator = locator
        self.runner = runner
    }

    private var binary: URL {
        URL(fileURLWithPath: locator.overrides["sensevoiceBinary"] ?? "/private/tmp/kenko-sense")
    }

    private var defaultModel: String {
        locator.overrides["sensevoiceModel"] ?? locator.home.appendingPathComponent(
            "Library/Application Support/com.prakashjoshipax.VoiceInk/TranscribeCpp/sensevoice-small/SenseVoiceSmall-Q8_0.gguf").path
    }

    public func models() -> [String] { [defaultModel] }

    public func status(model: String) async -> EngineStatus {
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            return .missing("実行ファイルがありません: \(binary.path)")
        }
        guard FileManager.default.fileExists(atPath: model) else { return .missing("モデルファイルがありません") }
        guard locator.executable("ffmpeg") != nil else { return .missing("ffmpeg が見つかりません") }
        return .ready
    }

    public func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                           log: @escaping @Sendable (String) -> Void) async throws -> Transcript {
        guard let ffmpeg = locator.executable("ffmpeg") else { throw ASRError.notReady("ffmpeg が見つかりません") }
        let tools = AudioTools(ffmpeg: ffmpeg, runner: runner)
        let pcm = try await tools.pcm16kMono(from: audio, workDirectory: workDirectory, timeout: timeout)
        let pauses = try await tools.silenceMidpoints(of: audio, timeout: timeout).map { Int(($0 * 16000).rounded()) }
        let sampleCount = pcm.count / 4
        guard sampleCount > 0 else { throw ASRError.emptyResult }
        let boundaries = AudioTools.chunkBoundaries(sampleCount: sampleCount, pauses: pauses)

        var chunks: [String] = []
        for (index, (start, end)) in zip(boundaries, boundaries.dropFirst()).enumerated() {
            let url = workDirectory.appendingPathComponent("chunk\(index)")
            try pcm.subdata(in: (start * 4)..<(end * 4)).write(to: url)
            chunks.append(url.path)
        }
        log("音声を\(chunks.count)区間に分けました")
        let spec = CommandSpec(executable: binary, arguments: [model] + chunks, timeout: timeout)
        let result = try await runner.run(spec, onOutput: nil)
        if result.timedOut { throw ASRError.failed("SenseVoice が時間制限を超えました") }
        guard result.exitCode == 0 else { throw ASRError.failed("SenseVoice が失敗しました: \(tail(result.stderr))") }
        var lines = String(decoding: result.stdout, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        guard lines.count == chunks.count else {
            throw ASRError.failed("SenseVoice の出力が\(lines.count)行で、区間の数\(chunks.count)と合いません")
        }
        let segments = lines.enumerated().compactMap { index, line -> Segment? in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return Segment(text: line, start: Double(boundaries[index]) / 16000, end: Double(boundaries[index + 1]) / 16000)
        }
        guard !segments.isEmpty else { throw ASRError.emptyResult }
        return Transcript(text: segments.map(\.text).joined(), segments: segments)
    }
}
