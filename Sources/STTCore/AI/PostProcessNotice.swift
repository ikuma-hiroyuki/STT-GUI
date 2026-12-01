import Foundation

/// 後処理の前に確認する、外部へ送る内容。すべて手元で処理するなら nil
public enum PostProcessNotice {
    /// overwriteCount は、作り直しで上書きする完了済みの件数。
    /// handEdited は上書きする人が直した完成品の名前、exampleCount は指示に入れる学んだ例の数
    public static func message(proofreader: AIProvider?, structurer: AIProvider?, overwriteCount: Int = 0,
                               handEdited: [String] = [], exampleCount: Int = 0) -> String? {
        var lines: [String] = []
        if let proofreader, !proofreader.isLocal {
            lines.append("\(proofreader.displayName)(\(proofreader.destination))へ、文字起こしの全文とスライドのOCR結果が送信されます。")
        }
        // 校正と同じ外部サービスなら、上の行でまとめて確認する
        if let structurer, !structurer.isLocal, structurer != proofreader {
            let content = proofreader == nil ? "文字起こしの全文" : "校正後の全文"
            lines.append("\(structurer.displayName)(\(structurer.destination))へ、\(content)とスライドの切り替わりの有無が送信されます。")
        }
        // ここまでの行は、外部へ送るときだけある
        if !lines.isEmpty && exampleCount > 0 {
            lines.append("人が直した例\(exampleCount)件も送ります。")
        }
        if overwriteCount > 0 {
            lines.append("完了済みの\(overwriteCount)件の校正・構成と完成品を上書きします。校正・構成のファイルを手で直した内容は元に戻せません。")
        }
        if !handEdited.isEmpty {
            let names = handEdited.prefix(5).joined(separator: "、")
            let rest = handEdited.count > 5 ? "(ほか\(handEdited.count - 5)件)" : ""
            lines.append("人が直した完成品を上書きします: \(names)\(rest)。直した版は「中間ファイル/人の直し」に写して残します。アプリの外で直した分のうち、学べる直し(句読点・用語・つなぎの言葉・段落)は学習材料に加えます。")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
