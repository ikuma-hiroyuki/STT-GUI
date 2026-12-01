// 画像ファイルを Apple Vision でローカルOCRし、1画像1行のJSONを標準出力へ書く。
// 使い方: ocr <画像>...
import Foundation
import Vision

for path in CommandLine.arguments.dropFirst() {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["ja-JP", "en-US"]
    request.usesLanguageCorrection = true
    var lines = [String]()
    do {
        try VNImageRequestHandler(url: URL(fileURLWithPath: path)).perform([request])
        lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    } catch {
        FileHandle.standardError.write("\(path): \(error)\n".data(using: .utf8)!)
    }
    let data = try JSONSerialization.data(withJSONObject: ["file": path, "lines": lines])
    print(String(data: data, encoding: .utf8)!)
}
