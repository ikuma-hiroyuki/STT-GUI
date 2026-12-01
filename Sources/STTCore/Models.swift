import Foundation

/// タイトル(拡張子を除いたファイル名)ごとにまとめた処理対象
public struct MediaItem: Identifiable, Equatable, Sendable {
    public var id: String { title }
    public let title: String
    public let videoNumber: String
    public let audio: URL?
    public let video: URL?
    /// 同じタイトルの音声か動画が複数ある。処理対象外にする
    public let hasDuplicate: Bool

    public init(title: String, videoNumber: String? = nil, audio: URL?, video: URL?, hasDuplicate: Bool = false) {
        self.title = title
        self.videoNumber = videoNumber ?? Self.number(of: title)
        self.audio = audio
        self.video = video
        self.hasDuplicate = hasDuplicate
    }

    static func number(of title: String) -> String {
        let digits = title.prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? title : String(digits)
    }
}

public struct Segment: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double?
    public var end: Double?

    public init(text: String, start: Double? = nil, end: Double? = nil) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct Transcript: Codable, Equatable, Sendable {
    public var text: String
    public var segments: [Segment]

    public init(text: String, segments: [Segment]) {
        self.text = text
        self.segments = segments
    }
}

/// 音声認識エンジン、またはAIのCLIと、そのモデルの組
public struct ModelRef: Codable, Hashable, Sendable {
    public var engine: String
    public var model: String

    public init(engine: String, model: String) {
        self.engine = engine
        self.model = model
    }

    /// 出力フォルダ名に使う名前。別のモデルが同じ名前にならないようにする
    public var folderName: String {
        var name = model.replacingOccurrences(of: "/", with: "--")
        // フォルダやファイルのパス、長すぎる名前は、末尾の名前と全体のハッシュにする
        if model.hasPrefix("/") || name.utf8.count > 80 {
            let last = model.split(separator: "/").last.map(String.init) ?? model
            name = "\(last.prefix(40))-\(Self.hash(model))"
        }
        return "\(engine)_\(name)"
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }

    /// 起動をまたいで同じ値になるハッシュ(FNV-1a)
    private static func hash(_ text: String) -> String {
        let value = text.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return String(format: "%08x", value)
    }
}
