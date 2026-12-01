import Foundation
import UniformTypeIdentifiers

public struct ScanResult: Equatable, Sendable {
    public var items: [MediaItem]
    /// macOS が音声か動画と判定するが、対応していないファイル。対象フォルダからの相対パス
    public var unsupported: [String]
}

public enum MediaScanner {
    static let audioExtensions: Set<String> = ["m4a", "mp3", "wav", "aac", "flac", "aiff"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm"]

    public static func scan(folder: URL, excluding: URL?) throws -> [MediaItem] {
        try scanAll(folder: folder, excluding: excluding).items
    }

    /// isMedia は、対応していない拡張子が音声か動画かを判定する。拡張子ごとに1回だけ呼ぶ
    public static func scanAll(folder: URL, excluding: URL?,
                               isMedia: (String) -> Bool = MediaScanner.isMedia) throws -> ScanResult {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: folder.path])
        }
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return ScanResult(items: [], unsupported: []) }

        let excluded = excluding.map(canonical)
        var audio: [String: [URL]] = [:]
        var video: [String: [URL]] = [:]
        var unsupported: [String] = []
        var judged: [String: Bool] = [:]
        let base = canonical(folder) + "/"
        for case let url as URL in walker {
            if let excluded, canonical(url) == excluded {
                walker.skipDescendants()
                continue
            }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let ext = url.pathExtension.lowercased()
            let title = url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
            // 大文字小文字を区別しないディスクでは出力先が同じになるので、まとめる
            let key = title.lowercased()
            if audioExtensions.contains(ext) {
                audio[key, default: []].append(url)
            } else if videoExtensions.contains(ext) {
                video[key, default: []].append(url)
            } else {
                let media = judged[ext] ?? isMedia(ext)
                judged[ext] = media
                guard media else { continue }
                let path = canonical(url)
                unsupported.append(path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent)
            }
        }

        let items = Set(audio.keys).union(video.keys)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { key in
                let a = audio[key, default: []].sorted { $0.path < $1.path }
                let v = video[key, default: []].sorted { $0.path < $1.path }
                // 表示と出力の名前は、音声があれば音声のファイル名を使う
                let title = (a.first ?? v.first)!.deletingPathExtension().lastPathComponent
                    .precomposedStringWithCanonicalMapping
                return MediaItem(title: title, audio: a.first, video: v.first,
                                 hasDuplicate: a.count > 1 || v.count > 1)
            }
        return ScanResult(items: items,
                          unsupported: unsupported.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    public static func isMedia(_ ext: String) -> Bool {
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie)
    }

    private static func canonical(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.precomposedStringWithCanonicalMapping
    }
}
