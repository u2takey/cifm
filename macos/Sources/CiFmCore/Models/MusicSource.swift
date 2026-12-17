import Foundation

public enum MusicSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case netease
    case qq
    case soda

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .soda: return "汽水音乐"
        }
    }

    public var shortBadge: String {
        switch self {
        case .netease: return "网易"
        case .qq: return "QQ"
        case .soda: return "汽水"
        }
    }

    public var accentHex: String {
        "#FFFFFF"
    }
}

public enum FeedbackAction: String, Codable, Sendable {
    case like
    case unlike
    case dislike
}
