import Foundation

public enum DecisionAction: String, Codable, Equatable, Sendable {
    case allow
    case skip
    case needsVerification
}

public enum AIContentCategory: String, Codable, Equatable, Sendable {
    case human = "human"
    case aiOriginal = "ai_original"
    case aiCover = "ai_cover"
    case unknown = "unknown"

    public var displayName: String {
        switch self {
        case .human: return "真人音乐"
        case .aiOriginal: return "AI 原创"
        case .aiCover: return "AI 翻唱"
        case .unknown: return "AI 歌曲"
        }
    }
}

public enum DecisionSource: String, Codable, Equatable, Sendable {
    case whitelist
    case blacklist
    case heuristic
    case llm
    case artistCache
    case manual

    public var displayBadge: String {
        switch self {
        case .whitelist: return "白名单"
        case .blacklist: return "黑名单"
        case .heuristic: return "本地规则"
        case .llm: return "LLM 复核"
        case .artistCache: return "歌手缓存"
        case .manual: return "手动标记"
        }
    }
}

public struct RuleHit: Codable, Equatable, Sendable {
    public let ruleId: String
    public let label: String
    public let delta: Int

    public init(ruleId: String, label: String, delta: Int) {
        self.ruleId = ruleId
        self.label = label
        self.delta = delta
    }
}

public struct SkipDecision: Codable, Equatable, Sendable {
    public let trackKey: String
    public let action: DecisionAction
    public let score: Int
    public let category: AIContentCategory
    public let allowedByPolicy: Bool
    public let source: DecisionSource
    public let reasons: [String]
    public let hits: [RuleHit]
    public let timestamp: Date

    public init(
        trackKey: String,
        action: DecisionAction,
        score: Int,
        category: AIContentCategory = .unknown,
        allowedByPolicy: Bool = false,
        source: DecisionSource,
        reasons: [String],
        hits: [RuleHit] = [],
        timestamp: Date = Date()
    ) {
        self.trackKey = trackKey
        self.action = action
        self.score = max(0, min(100, score))
        self.category = category
        self.allowedByPolicy = allowedByPolicy
        self.source = source
        self.reasons = reasons
        self.hits = hits
        self.timestamp = timestamp
    }

    public var summaryReason: String {
        if reasons.isEmpty {
            return action == .skip ? "命中 \(category.displayName) 阈值 (\(score)分)" : "正常放行"
        }
        return reasons.joined(separator: " · ")
    }
}
