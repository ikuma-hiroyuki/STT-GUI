import Foundation

/// 学ぶ直しの種類
public enum LearnedKind: String, Codable, Sendable, CaseIterable {
    case punctuation, term, filler, paragraph

    /// この例を足すAIの段階
    public var stage: Stage { self == .paragraph ? .structure : .proofread }

    public var title: String {
        switch self {
        case .punctuation: "句読点"
        case .term: "用語"
        case .filler: "つなぎの言葉"
        case .paragraph: "段落の区切り"
        }
    }
}

/// AIの指示に足す、直しの例
public struct LearnedExample: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: LearnedKind
    public var before: String
    public var after: String
    /// 直しを取った完成品の名前
    public var title: String
    public var folder: String
    public var date: Date
    public var enabled: Bool

    public init(id: UUID = UUID(), kind: LearnedKind, before: String, after: String,
                title: String, folder: String, date: Date, enabled: Bool = true) {
        self.id = id
        self.kind = kind
        self.before = before
        self.after = after
        self.title = title
        self.folder = folder
        self.date = date
        self.enabled = enabled
    }
}

/// 人が完成品に入れた直し1件。kind が nil なら学ばない
public struct EditChange: Equatable, Sendable {
    public var kind: LearnedKind?
    public var before: String
    public var after: String
    /// 学ばない理由(「改行だけ」「言い回しの変更」など)
    public var reason: String?

    public init(kind: LearnedKind?, before: String, after: String, reason: String?) {
        self.kind = kind
        self.before = before
        self.after = after
        self.reason = reason
    }
}
