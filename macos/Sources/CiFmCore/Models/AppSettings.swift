import Foundation

public enum RadioChannelMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case mixed
    case favorites
    case daily
    case singleNetease
    case singleQQ
    case singleSoda

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mixed: return "随心混排"
        case .favorites: return "我喜欢的音乐"
        case .daily: return "每日推荐"
        case .singleNetease: return "仅网易云"
        case .singleQQ: return "仅 QQ"
        case .singleSoda: return "仅汽水"
        }
    }

    public var feedModeParam: String? {
        switch self {
        case .mixed, .singleNetease, .singleQQ, .singleSoda: return nil
        case .favorites: return "favorites"
        case .daily: return "daily"
        }
    }

    public var pinnedSource: MusicSource? {
        switch self {
        case .singleNetease: return .netease
        case .singleQQ: return .qq
        case .singleSoda: return .soda
        default: return nil
        }
    }
}

public enum AudioQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    case high
    case lossless

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "标准 (128k)"
        case .high: return "极高 (320k)"
        case .lossless: return "无损 (FLAC)"
        }
    }

    public var apiParam: String? {
        switch self {
        case .standard: return "standard"
        case .high: return "highest"
        case .lossless: return "lossless"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var sidecarURL: String
    public var autoStartSidecar: Bool
    public var dynamicWeighting: Bool
    public var autoFallbackOnPreview: Bool

    // Radio & Playback
    public var radioChannel: RadioChannelMode
    public var audioQuality: AudioQuality
    public var hoverToExpand: Bool
    public var showCompactLyrics: Bool
    public var globalHotkeysEnabled: Bool
    public var launchAtLogin: Bool
    public var localCacheMaxMB: Int
    public var primaryLikeSyncSource: MusicSource?
    public var enabledSources: [MusicSource]
    public var sourceWeightBias: [String: Double]
    public var silentSodaCookieRefresh: Bool

    // AI detection & skip policy
    public var autoSkipAIEnabled: Bool
    public var skipAIOriginal: Bool
    public var skipAICover: Bool
    public var autoDislikeOnManualAI: Bool
    public var heuristicSkipThreshold: Int
    public var heuristicVerifyThreshold: Int
    public var maxConsecutiveAISkips: Int

    // Optional OpenAI-compatible LLM verifier for gray-zone tracks
    public var llmEnabled: Bool
    public var llmBaseURL: String
    public var llmAPIKey: String
    public var llmModel: String
    public var llmConfidenceThreshold: Int

    public static let `default` = AppSettings(
        sidecarURL: "http://127.0.0.1:18321",
        autoStartSidecar: true,
        dynamicWeighting: true,
        autoFallbackOnPreview: true,
        radioChannel: .mixed,
        audioQuality: .high,
        hoverToExpand: true,
        showCompactLyrics: false,
        globalHotkeysEnabled: true,
        launchAtLogin: false,
        localCacheMaxMB: 500,
        primaryLikeSyncSource: nil,
        enabledSources: MusicSource.allCases,
        sourceWeightBias: [
            MusicSource.netease.rawValue: 1.0,
            MusicSource.qq.rawValue: 1.0,
            MusicSource.soda.rawValue: 1.0
        ],
        silentSodaCookieRefresh: true,
        autoSkipAIEnabled: true,
        skipAIOriginal: true,
        skipAICover: true,
        autoDislikeOnManualAI: false,
        heuristicSkipThreshold: 70,
        heuristicVerifyThreshold: 30,
        maxConsecutiveAISkips: 5,
        llmEnabled: false,
        llmBaseURL: "https://api.deepseek.com/v1",
        llmAPIKey: "",
        llmModel: "deepseek-chat",
        llmConfidenceThreshold: 75
    )

    public init(
        sidecarURL: String,
        autoStartSidecar: Bool,
        dynamicWeighting: Bool,
        autoFallbackOnPreview: Bool,
        radioChannel: RadioChannelMode,
        audioQuality: AudioQuality,
        hoverToExpand: Bool,
        showCompactLyrics: Bool,
        globalHotkeysEnabled: Bool,
        launchAtLogin: Bool,
        localCacheMaxMB: Int,
        primaryLikeSyncSource: MusicSource?,
        enabledSources: [MusicSource],
        sourceWeightBias: [String: Double],
        silentSodaCookieRefresh: Bool,
        autoSkipAIEnabled: Bool,
        skipAIOriginal: Bool,
        skipAICover: Bool,
        autoDislikeOnManualAI: Bool,
        heuristicSkipThreshold: Int,
        heuristicVerifyThreshold: Int,
        maxConsecutiveAISkips: Int,
        llmEnabled: Bool,
        llmBaseURL: String,
        llmAPIKey: String,
        llmModel: String,
        llmConfidenceThreshold: Int
    ) {
        self.sidecarURL = sidecarURL
        self.autoStartSidecar = autoStartSidecar
        self.dynamicWeighting = dynamicWeighting
        self.autoFallbackOnPreview = autoFallbackOnPreview
        self.radioChannel = radioChannel
        self.audioQuality = audioQuality
        self.hoverToExpand = hoverToExpand
        self.showCompactLyrics = showCompactLyrics
        self.globalHotkeysEnabled = globalHotkeysEnabled
        self.launchAtLogin = launchAtLogin
        self.localCacheMaxMB = localCacheMaxMB
        self.primaryLikeSyncSource = primaryLikeSyncSource
        self.enabledSources = enabledSources
        self.sourceWeightBias = sourceWeightBias
        self.silentSodaCookieRefresh = silentSodaCookieRefresh
        self.autoSkipAIEnabled = autoSkipAIEnabled
        self.skipAIOriginal = skipAIOriginal
        self.skipAICover = skipAICover
        self.autoDislikeOnManualAI = autoDislikeOnManualAI
        self.heuristicSkipThreshold = heuristicSkipThreshold
        self.heuristicVerifyThreshold = heuristicVerifyThreshold
        self.maxConsecutiveAISkips = maxConsecutiveAISkips
        self.llmEnabled = llmEnabled
        self.llmBaseURL = llmBaseURL
        self.llmAPIKey = llmAPIKey
        self.llmModel = llmModel
        self.llmConfidenceThreshold = llmConfidenceThreshold
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.default
        self.sidecarURL = try c.decodeIfPresent(String.self, forKey: .sidecarURL) ?? d.sidecarURL
        self.autoStartSidecar = try c.decodeIfPresent(Bool.self, forKey: .autoStartSidecar) ?? d.autoStartSidecar
        self.dynamicWeighting = try c.decodeIfPresent(Bool.self, forKey: .dynamicWeighting) ?? d.dynamicWeighting
        self.autoFallbackOnPreview = try c.decodeIfPresent(Bool.self, forKey: .autoFallbackOnPreview) ?? d.autoFallbackOnPreview
        self.radioChannel = try c.decodeIfPresent(RadioChannelMode.self, forKey: .radioChannel) ?? d.radioChannel
        self.audioQuality = try c.decodeIfPresent(AudioQuality.self, forKey: .audioQuality) ?? d.audioQuality
        self.hoverToExpand = try c.decodeIfPresent(Bool.self, forKey: .hoverToExpand) ?? d.hoverToExpand
        self.showCompactLyrics = try c.decodeIfPresent(Bool.self, forKey: .showCompactLyrics) ?? d.showCompactLyrics
        self.globalHotkeysEnabled = try c.decodeIfPresent(Bool.self, forKey: .globalHotkeysEnabled) ?? d.globalHotkeysEnabled
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        self.localCacheMaxMB = try c.decodeIfPresent(Int.self, forKey: .localCacheMaxMB) ?? d.localCacheMaxMB
        self.primaryLikeSyncSource = try c.decodeIfPresent(MusicSource.self, forKey: .primaryLikeSyncSource)
        self.enabledSources = try c.decodeIfPresent([MusicSource].self, forKey: .enabledSources) ?? d.enabledSources
        self.sourceWeightBias = try c.decodeIfPresent([String: Double].self, forKey: .sourceWeightBias) ?? d.sourceWeightBias
        self.silentSodaCookieRefresh = try c.decodeIfPresent(Bool.self, forKey: .silentSodaCookieRefresh) ?? d.silentSodaCookieRefresh
        self.autoSkipAIEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSkipAIEnabled) ?? d.autoSkipAIEnabled
        self.skipAIOriginal = try c.decodeIfPresent(Bool.self, forKey: .skipAIOriginal) ?? d.skipAIOriginal
        self.skipAICover = try c.decodeIfPresent(Bool.self, forKey: .skipAICover) ?? d.skipAICover
        self.autoDislikeOnManualAI = try c.decodeIfPresent(Bool.self, forKey: .autoDislikeOnManualAI) ?? d.autoDislikeOnManualAI
        self.heuristicSkipThreshold = try c.decodeIfPresent(Int.self, forKey: .heuristicSkipThreshold) ?? d.heuristicSkipThreshold
        self.heuristicVerifyThreshold = try c.decodeIfPresent(Int.self, forKey: .heuristicVerifyThreshold) ?? d.heuristicVerifyThreshold
        self.maxConsecutiveAISkips = try c.decodeIfPresent(Int.self, forKey: .maxConsecutiveAISkips) ?? d.maxConsecutiveAISkips
        self.llmEnabled = try c.decodeIfPresent(Bool.self, forKey: .llmEnabled) ?? d.llmEnabled
        self.llmBaseURL = try c.decodeIfPresent(String.self, forKey: .llmBaseURL) ?? d.llmBaseURL
        self.llmAPIKey = try c.decodeIfPresent(String.self, forKey: .llmAPIKey) ?? d.llmAPIKey
        self.llmModel = try c.decodeIfPresent(String.self, forKey: .llmModel) ?? d.llmModel
        self.llmConfidenceThreshold = try c.decodeIfPresent(Int.self, forKey: .llmConfidenceThreshold) ?? d.llmConfidenceThreshold
    }

    public func weightBias(for source: MusicSource) -> Double {
        max(0.2, min(2.0, sourceWeightBias[source.rawValue] ?? 1.0))
    }

    public var isLLMConfigured: Bool {
        llmEnabled &&
        !llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !llmModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (!llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || llmBaseURL.contains("127.0.0.1") || llmBaseURL.contains("localhost"))
    }

    public func shouldSkip(category: AIContentCategory) -> Bool {
        guard autoSkipAIEnabled else { return false }
        switch category {
        case .human: return false
        case .aiOriginal: return skipAIOriginal
        case .aiCover: return skipAICover
        case .unknown: return skipAIOriginal || skipAICover
        }
    }

    private static let storageKey = "com.u2takey.cifm.settings.v1"

    public static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
