import Foundation

/// AGY(Gemini)に音声ファイルを読ませて書き起こさせる。音声は Google に送られる。
/// m4a は読めないので mp3 にしてから渡す
public struct AGYEngine: ASREngine {
    public let id = "agy"
    public let displayName = "AGY(Gemini・音声をGoogleに送信)"
    private let locator: ToolLocator
    private let runner: CommandRunning

    public init(locator: ToolLocator, runner: CommandRunning) {
        self.locator = locator
        self.runner = runner
    }

    /// AGY の既定のモデルを使う
    public func models() -> [String] { ["default"] }

    public func status(model: String) async -> EngineStatus {
        guard locator.executable("agy") != nil else { return .missing("agy が見つかりません") }
        guard locator.executable("ffmpeg") != nil else { return .missing("ffmpeg が見つかりません") }
        return .ready
    }

    static let prompt = """
        このフォルダの audio.mp3 は日本語の音声です。コマンドや外部の文字起こしツールは使わず、\
        read_file でファイルを読み込んであなた自身が聞き取り、最初から最後まで省略せずに全文を書き起こしてください。\
        要約や見出しは付けず、話の区切りで段落を分けてください。\
        書き起こした本文だけを <transcript> と </transcript> の間に出力してください。\
        聞けない場合はタグを付けずに理由を書いてください。
        """

    public func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                           log: @escaping @Sendable (String) -> Void) async throws -> Transcript {
        guard let agy = locator.executable("agy") else { throw ASRError.notReady("agy が見つかりません") }
        guard let ffmpeg = locator.executable("ffmpeg") else { throw ASRError.notReady("ffmpeg が見つかりません") }
        let mp3 = workDirectory.appendingPathComponent("audio.mp3")
        try await AudioTools(ffmpeg: ffmpeg, runner: runner).ffmpeg(
            ["-y", "-i", audio.path, "-vn", "-ac", "1", "-ar", "16000", "-c:a", "libmp3lame", "-b:a", "32k", mp3.path],
            timeout: timeout)

        log("AGY に音声を送って書き起こします")
        let spec = CommandSpec(executable: agy,
                               arguments: ["-p", Self.prompt, "--output-format", "text", "--sandbox", "--disable-slash-commands"]
                                   + (model == "default" ? [] : ["--model", model]),
                               currentDirectory: workDirectory, stdin: Data(), timeout: timeout)
        let result = try await runner.run(spec, onOutput: nil)
        let answer = String(decoding: result.stdout, as: UTF8.self)
        // 利用上限と認証の失敗は AIError にして、残りの項目を止める
        if let failure = AIClient.classify(result: result, answer: answer) { throw AIError(failure: failure) }
        return try Self.parse(answer)
    }

    /// 終了コードが0でも聞けなかった旨の文だけが返ることがあるので、タグの両方を必須にする
    static func parse(_ answer: String) throws -> Transcript {
        guard let open = answer.range(of: "<transcript>"),
              let close = answer.range(of: "</transcript>", range: open.upperBound..<answer.endIndex) else {
            // モデルが形式を読めないなら、残りの項目も同じく失敗するので止める
            if let line = answer.split(whereSeparator: \.isNewline)
                .first(where: { $0.range(of: "not supported by the current model", options: .caseInsensitive) != nil }) {
                throw UnsupportedAudio(detail: line.trimmingCharacters(in: .whitespaces))
            }
            throw ASRError.failed("AGY の回答に書き起こしがありません(途中で切れた可能性があります): "
                + answer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        }
        let segments = answer[open.upperBound..<close.lowerBound]
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { Segment(text: $0) }
        guard !segments.isEmpty else { throw ASRError.emptyResult }
        return Transcript(text: segments.map(\.text).joined(), segments: segments)
    }
}

/// AGY のモデルが音声の形式を読めない。どの項目も同じく失敗するので、残りを止める
struct UnsupportedAudio: Error, LocalizedError, HaltingError {
    let detail: String
    var haltsBatch: Bool { true }
    var errorDescription: String? { "AGY のモデルがこの音声の形式を読めません: \(detail.prefix(300))" }
}
