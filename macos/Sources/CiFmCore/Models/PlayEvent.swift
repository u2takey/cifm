import Foundation

public enum PlayOutcome: String, Codable, Equatable, Sendable {
    case playing
    case completed
    case manualSkip = "manual_skip"
    case autoSkipAI = "auto_skip_ai"
    case manualSkipAI = "manual_skip_ai"
    case disliked

    public var displayLabel: String {
        switch self {
        case .playing: return "播放中"
        case .completed: return "已完播"
        case .manualSkip: return "手动切歌"
        case .autoSkipAI: return "自动跳过 AI"
        case .manualSkipAI: return "手动标记 AI"
        case .disliked: return "已点踩"
        }
    }
}

public struct PlayEvent: Identifiable, Codable, Equatable, Sendable {
    public let id: Int64
    public let recommendedSource: MusicSource
    public let playbackSource: MusicSource
    public let trackId: String
    public let playbackTrackId: String
    public let trackName: String
    public let artistName: String
    public let albumName: String
    public let coverURLString: String?
    public let durationSec: Int
    public let listenedSec: Int
    public let startedAt: Date
    public let endedAt: Date?
    public let outcome: PlayOutcome
    public let liked: Bool
    public let disliked: Bool
    public let decisionScore: Int
    public let decisionSource: DecisionSource
    public let contentCategory: AIContentCategory
    public let skipReasons: [String]
    public let dedupFingerprint: String

    public init(
        id: Int64,
        recommendedSource: MusicSource,
        playbackSource: MusicSource,
        trackId: String,
        playbackTrackId: String,
        trackName: String,
        artistName: String,
        albumName: String,
        coverURLString: String?,
        durationSec: Int,
        listenedSec: Int,
        startedAt: Date,
        endedAt: Date?,
        outcome: PlayOutcome,
        liked: Bool,
        disliked: Bool,
        decisionScore: Int,
        decisionSource: DecisionSource,
        contentCategory: AIContentCategory,
        skipReasons: [String],
        dedupFingerprint: String
    ) {
        self.id = id
        self.recommendedSource = recommendedSource
        self.playbackSource = playbackSource
        self.trackId = trackId
        self.playbackTrackId = playbackTrackId
        self.trackName = trackName
        self.artistName = artistName
        self.albumName = albumName
        self.coverURLString = coverURLString
        self.durationSec = durationSec
        self.listenedSec = listenedSec
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.liked = liked
        self.disliked = disliked
        self.decisionScore = decisionScore
        self.decisionSource = decisionSource
        self.contentCategory = contentCategory
        self.skipReasons = skipReasons
        self.dedupFingerprint = dedupFingerprint
    }
}

public struct SourceStats: Equatable, Sendable, Identifiable {
    public var id: MusicSource { source }
    public let source: MusicSource
    public let totalTracks: Int
    public let completedCount: Int
    public let likedCount: Int
    public let dislikedCount: Int
    public let aiSkippedCount: Int
    public let manualSkippedCount: Int

    public init(
        source: MusicSource,
        totalTracks: Int = 0,
        completedCount: Int = 0,
        likedCount: Int = 0,
        dislikedCount: Int = 0,
        aiSkippedCount: Int = 0,
        manualSkippedCount: Int = 0
    ) {
        self.source = source
        self.totalTracks = totalTracks
        self.completedCount = completedCount
        self.likedCount = likedCount
        self.dislikedCount = dislikedCount
        self.aiSkippedCount = aiSkippedCount
        self.manualSkippedCount = manualSkippedCount
    }

    public var completionRate: Double {
        guard totalTracks > 0 else { return 0 }
        return Double(completedCount) / Double(totalTracks)
    }

    public var likeRate: Double {
        guard totalTracks > 0 else { return 0 }
        return Double(likedCount) / Double(totalTracks)
    }

    public var aiRate: Double {
        guard totalTracks > 0 else { return 0 }
        return Double(aiSkippedCount) / Double(totalTracks)
    }

    /// Dynamic feed weighting score in [0.15, 1.0].
    public var dynamicWeightScore: Double {
        guard totalTracks >= 3 else { return 0.5 }
        let raw = 0.45
            + completionRate * 0.35
            + likeRate * 0.40
            - Double(dislikedCount) / Double(totalTracks) * 0.35
            - aiRate * 0.25
        return max(0.15, min(1.0, raw))
    }
}

public enum RuleTargetType: String, Codable, CaseIterable, Sendable {
    case artist
    case track
    case keyword
}

public enum RuleListType: String, Codable, CaseIterable, Sendable {
    case whitelist
    case blacklist
}

public struct UserRule: Identifiable, Codable, Equatable, Sendable {
    public let id: Int64
    public let targetType: RuleTargetType
    public let targetValue: String
    public let displayLabel: String
    public let ruleType: RuleListType
    public let note: String
    public let createdAt: Date

    public init(
        id: Int64,
        targetType: RuleTargetType,
        targetValue: String,
        displayLabel: String,
        ruleType: RuleListType,
        note: String,
        createdAt: Date
    ) {
        self.id = id
        self.targetType = targetType
        self.targetValue = targetValue
        self.displayLabel = displayLabel
        self.ruleType = ruleType
        self.note = note
        self.createdAt = createdAt
    }
}

public struct LLMCacheEntry: Codable, Equatable, Sendable {
    public let trackKey: String
    public let artistName: String
    public let isAI: Bool
    public let category: AIContentCategory
    public let confidence: Int
    public let reason: String
    public let model: String
    public let createdAt: Date

    public init(
        trackKey: String,
        artistName: String,
        isAI: Bool,
        category: AIContentCategory,
        confidence: Int,
        reason: String,
        model: String,
        createdAt: Date = Date()
    ) {
        self.trackKey = trackKey
        self.artistName = artistName
        self.isAI = isAI
        self.category = category
        self.confidence = confidence
        self.reason = reason
        self.model = model
        self.createdAt = createdAt
    }
}
