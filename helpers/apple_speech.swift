// Apple Speech (SpeechAnalyzer) で日本語の音声ファイルを文字起こしし、
// {"text":..., "segments":[{"text","start","end"}]} のJSONを書き出す。
// 使い方: apple_speech <音声> <出力.json>  /  apple_speech --check
import AVFoundation
import CoreMedia
import Foundation
import Speech

@main struct Run {
    static func main() async throws {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")) else {
            throw NSError(domain: "Japanese SpeechTranscriber unavailable", code: 1)
        }
        // --check: 日本語に対応していれば終了コード0
        if CommandLine.arguments.dropFirst() == ["--check"] { return }
        let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedTranscriptionWithAlternatives)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
        async let collected: [[String: Any]] = {
            var segments = [[String: Any]]()
            for try await hit in transcriber.results where hit.isFinal {
                segments.append([
                    "text": String(hit.text.characters),
                    "start": hit.range.start.seconds,
                    "end": hit.range.end.seconds,
                ])
            }
            return segments
        }()
        if let end = try await analyzer.analyzeSequence(from: audio) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let segments = try await collected
        let text = segments.compactMap { $0["text"] as? String }.joined()
        let data = try JSONSerialization.data(withJSONObject: ["text": text, "segments": segments])
        try data.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    }
}
