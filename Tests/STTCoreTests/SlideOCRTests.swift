import Foundation
import Testing
@testable import STTCore

@Suite struct SlideOCRTests {
    @Test func 似た内容が続くフレームは1枚にまとめ文字の多い方を残す() {
        let frames = [
            Slide(time: 0, lines: []),
            Slide(time: 5, lines: ["ミトコンドリアの起"]),
            Slide(time: 10, lines: ["ミトコンドリアの起源", "20億年前"]),
            Slide(time: 15, lines: []),
            Slide(time: 20, lines: ["ミトコンドリアの起源", "20億年前"]),
            Slide(time: 25, lines: ["電子伝達系の仕組み", "ATP合成"]),
        ]
        #expect(SlideOCR.merge(frames) == [
            Slide(time: 5, lines: ["ミトコンドリアの起源", "20億年前"]),
            Slide(time: 25, lines: ["電子伝達系の仕組み", "ATP合成"]),
        ])
    }

    @Test func ヘルパー出力を読む() {
        let out = #"{"file":"/a/1.png","lines":["ATP","解糖系"]}"# + "\nnoise\n" + #"{"lines":[],"file":"/a/2.png"}"#
        #expect(SlideOCR.parseHelperOutput(out) == ["/a/1.png": ["ATP", "解糖系"], "/a/2.png": []])
    }

    @Test func 用語は重複と1文字を除き出現順で上限まで() {
        let slides = [Slide(time: 0, lines: [" ATP ", "あ", "解糖系"]), Slide(time: 1, lines: ["ATP", "電子伝達系"])]
        #expect(SlideOCR.terms(slides) == ["ATP", "解糖系", "電子伝達系"])
        #expect(SlideOCR.terms(slides, limit: 2) == ["ATP", "解糖系"])
    }

    @Test func 五秒ごとに撮ってOCRする() async throws {
        let work = try makeTempDir()
        let runner = FakeRunner { spec in
            if spec.executable.lastPathComponent == "ffmpeg" {
                let pattern = spec.arguments.last!
                for i in 1...3 { try Data("p".utf8).write(to: URL(fileURLWithPath: String(format: pattern, i))) }
                return CommandResult(exitCode: 0)
            }
            let texts = ["frame_00001.png": "解糖系", "frame_00002.png": "解糖系", "frame_00003.png": "電子伝達"]
            let out = spec.arguments.map { #"{"file":"\#($0)","lines":["\#(texts[URL(fileURLWithPath: $0).lastPathComponent]!)"]}"# }
            return CommandResult(exitCode: 0, stdout: Data(out.joined(separator: "\n").utf8))
        }
        let ocr = SlideOCR(ffmpeg: URL(fileURLWithPath: "/f/ffmpeg"), helper: URL(fileURLWithPath: "/h/ocr"), runner: runner)
        let slides = try await ocr.slides(video: URL(fileURLWithPath: "/v.mp4"), workDirectory: work, log: { _ in })
        #expect(slides == [Slide(time: 0, lines: ["解糖系"]), Slide(time: 10, lines: ["電子伝達"])])
        #expect(argument(runner.calls[0], after: "-vf") == "fps=1/5")
        #expect(runner.calls.count == 2)
    }

    @Test func フレームが取れなければエラー() async throws {
        let ocr = SlideOCR(ffmpeg: URL(fileURLWithPath: "/f/ffmpeg"), helper: URL(fileURLWithPath: "/h/ocr"), runner: FakeRunner())
        let work = try makeTempDir()
        await #expect(throws: (any Error).self) {
            try await ocr.slides(video: URL(fileURLWithPath: "/v.mp4"), workDirectory: work, log: { _ in })
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STT_LIVE_VIDEO"] != nil))
    func 実機の動画を読む() async throws {
        let env = ProcessInfo.processInfo.environment
        let ocr = SlideOCR(ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"),
                           helper: URL(fileURLWithPath: env["STT_LIVE_OCR"]!), runner: ProcessRunner())
        let slides = try await ocr.slides(video: URL(fileURLWithPath: env["STT_LIVE_VIDEO"]!),
                                          workDirectory: try makeTempDir(), log: { _ in })
        for slide in slides { print(String(format: "LIVE %.2f %d行 %@", slide.time, slide.lines.count, slide.lines.prefix(4).joined(separator: " / "))) }
        print("LIVE slides=\(slides.count) terms=\(SlideOCR.terms(slides).count)")
        #expect(slides.count > 3)
    }
}
