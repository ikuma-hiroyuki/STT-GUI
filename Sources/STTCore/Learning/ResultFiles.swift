import Foundation

/// 1つの項目の、各工程の結果のファイルの場所。ファイルがあるかは確かめない
public struct ResultFiles: Equatable, Sendable {
    public let transcript: URL
    public let proofread: URL?
    public let structured: URL?
    public let correctionTable: URL?

    /// 完成品の元になった出力の場所から組み合わせを決める。分からなければ今の設定の場所
    public static func locate(paths: OutputPaths, title: String, publishedSource: URL?,
                              fallback: (asr: ModelRef, proofreader: ModelRef?, structurer: ModelRef?)) -> ResultFiles {
        if let publishedSource, let files = files(paths: paths, title: title, source: publishedSource) {
            return files
        }
        let (asr, proofreader, structurer) = fallback
        return ResultFiles(
            transcript: paths.transcript(asr, title),
            proofread: proofreader.map { paths.proofread(asr, $0, title) },
            structured: structurer.map { paths.structured(asr, proofreader, $0, title) },
            correctionTable: proofreader.map { paths.correctionTable(asr, $0) })
    }

    /// 元が校正か文章構成の出力でなければ nil。
    /// フォルダ名からモデルには戻せないので、名前のまま場所を組み立てる
    private static func files(paths: OutputPaths, title: String, source: URL) -> ResultFiles? {
        let work = paths.work.standardizedFileURL.path + "/"
        let path = source.standardizedFileURL.path
        guard path.hasPrefix(work) else { return nil }
        // 工程 / 音声認識 / AI(文章構成は「校正__構成」) / ファイル名
        let components = path.dropFirst(work.count).split(separator: "/").map(String.init)
        guard components.count == 4 else { return nil }
        let (stage, asr, ai) = (components[0], components[1], components[2])

        func file(_ folders: String...) -> URL {
            folders.reduce(paths.work) { $0.appendingPathComponent($1) }.appendingPathComponent("\(title).txt")
        }

        let proofread: URL?
        let structured: URL?
        switch stage {
        case "校正":
            proofread = source
            structured = nil
        case "文章構成":
            guard let separator = ai.range(of: "__") else { return nil }
            let proofreader = String(ai[..<separator.lowerBound])
            proofread = proofreader == "校正なし" ? nil : file("校正", asr, proofreader)
            structured = source
        default:
            return nil
        }
        return ResultFiles(
            transcript: file("文字起こし", asr),
            proofread: proofread,
            structured: structured,
            correctionTable: proofread?.deletingLastPathComponent().appendingPathComponent("対応表.tsv"))
    }

    /// 対応表のその項目の行。読めなければ空
    public static func corrections(table: URL, title: String) -> [CorrectionRow] {
        guard let text = try? String(contentsOf: table, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            // 空欄の列があるので、省かずに分ける。見出しの行はタイトルが一致しない
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count == 7, columns[1] == title else { return nil }
            return CorrectionRow(videoNumber: columns[0], title: columns[1], time: seconds(columns[2]),
                                 wrong: columns[3], correct: columns[4], evidence: columns[5], note: columns[6])
        }
    }

    /// 対応表の行を、本文に反映した直しと、反映しなかった直し(「未反映(理由)」の行)とその理由に分ける。
    /// 反映した行の備考にはAIの補足が入るので、「未反映(…)」の形の行だけを反映しなかった直しにする
    public static func splitCorrections(_ rows: [CorrectionRow])
        -> (applied: [CorrectionRow], rejected: [(row: CorrectionRow, reason: String)]) {
        var applied: [CorrectionRow] = []
        var rejected: [(row: CorrectionRow, reason: String)] = []
        for row in rows {
            if row.note.hasPrefix("未反映(") && row.note.hasSuffix(")") {
                rejected.append((row, String(row.note.dropFirst("未反映(".count).dropLast())))
            } else {
                applied.append(row)
            }
        }
        return (applied, rejected)
    }

    /// "hh:mm:ss" を秒にする。空欄や読めない値は nil
    private static func seconds(_ label: String) -> Double? {
        let parts = label.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Double(parts[0] * 3600 + parts[1] * 60 + parts[2])
    }
}
