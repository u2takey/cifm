import Foundation

public actor DetectionPipeline {
    private let database: HistoryDatabase
    private let heuristics: HeuristicRuleEngine
    private let llmVerifier: LLMVerifier

    private var memoryCache: [String: SkipDecision] = [:]
    private var inFlight: [String: Task<SkipDecision, Never>] = [:]

    public init(
        database: HistoryDatabase,
        heuristics: HeuristicRuleEngine = HeuristicRuleEngine(),
        llmVerifier: LLMVerifier = LLMVerifier()
    ) {
        self.database = database
        self.heuristics = heuristics
        self.llmVerifier = llmVerifier
    }

    public func evaluateFast(track: Track, settings: AppSettings) -> SkipDecision {
        // L0: User whitelist / blacklist
        if let rule = database.matchRule(for: track) {
            switch rule.ruleType {
            case .whitelist:
                return SkipDecision(
                    trackKey: track.uniqueKey,
                    action: .allow,
                    score: 0,
                    category: .human,
                    source: .whitelist,
                    reasons: ["命中白名单（\(rule.displayLabel)）"]
                )
            case .blacklist:
                return SkipDecision(
                    trackKey: track.uniqueKey,
                    action: .skip,
                    score: 100,
                    category: .unknown,
                    source: .blacklist,
                    reasons: ["命中黑名单（\(rule.displayLabel)）"]
                )
            }
        }

        if let cached = memoryCache[track.uniqueKey] {
            return cached
        }

        // L1: Heuristic rules
        let l1 = heuristics.evaluate(track: track, settings: settings)
        if l1.action == .skip || l1.action == .allow {
            memoryCache[track.uniqueKey] = l1
            return l1
        }

        // Persisted LLM cache
        if let cachedLLM = database.getLLMCache(trackKey: track.uniqueKey) {
            let decision = decisionFromLLMCache(cachedLLM, heuristic: l1, settings: settings)
            memoryCache[track.uniqueKey] = decision
            return decision
        }

        // Artist-level learning cache
        if database.countLLMAITracks(
            artistName: track.primaryArtistName,
            minConfidence: settings.llmConfidenceThreshold
        ) >= 2 {
            let cat = l1.category == .human ? .aiOriginal : l1.category
            let shouldSkip = settings.shouldSkip(category: cat)
            let decision = SkipDecision(
                trackKey: track.uniqueKey,
                action: shouldSkip ? .skip : .allow,
                score: max(l1.score, 85),
                category: cat,
                allowedByPolicy: !shouldSkip,
                source: .artistCache,
                reasons: ["同歌手已多次被核验为 AI 账号"] + l1.reasons.prefix(2),
                hits: l1.hits
            )
            memoryCache[track.uniqueKey] = decision
            return decision
        }

        return l1
    }

    public func evaluateFull(track: Track, settings: AppSettings) async -> SkipDecision {
        let fast = evaluateFast(track: track, settings: settings)
        guard fast.action == .needsVerification else { return fast }

        guard settings.isLLMConfigured else {
            return SkipDecision(
                trackKey: track.uniqueKey,
                action: .allow,
                score: fast.score,
                category: fast.category,
                source: .heuristic,
                reasons: fast.reasons,
                hits: fast.hits
            )
        }

        if let existing = inFlight[track.uniqueKey] {
            return await existing.value
        }

        let task = Task<SkipDecision, Never> { [llmVerifier, database] in
            do {
                let res = try await llmVerifier.verify(track: track, heuristicDecision: fast, settings: settings)
                let entry = LLMCacheEntry(
                    trackKey: track.uniqueKey,
                    artistName: track.primaryArtistName,
                    isAI: res.isAI,
                    category: res.category,
                    confidence: res.confidence,
                    reason: res.reason,
                    model: settings.llmModel
                )
                database.saveLLMCache(entry)
                return self.decisionFromLLMCache(entry, heuristic: fast, settings: settings)
            } catch {
                return SkipDecision(
                    trackKey: track.uniqueKey,
                    action: .allow,
                    score: fast.score,
                    category: fast.category,
                    source: .heuristic,
                    reasons: fast.reasons,
                    hits: fast.hits
                )
            }
        }

        inFlight[track.uniqueKey] = task
        let resolved = await task.value
        inFlight[track.uniqueKey] = nil
        memoryCache[track.uniqueKey] = resolved
        return resolved
    }

    public func invalidateCache(trackKey: String? = nil) {
        if let trackKey {
            memoryCache.removeValue(forKey: trackKey)
        } else {
            memoryCache.removeAll()
        }
    }

    public func testLLMConnection(settings: AppSettings) async throws -> String {
        try await llmVerifier.testConnection(settings: settings)
    }

    private func decisionFromLLMCache(
        _ entry: LLMCacheEntry,
        heuristic: SkipDecision,
        settings: AppSettings
    ) -> SkipDecision {
        let cat = entry.category != .unknown ? entry.category : (entry.isAI ? .aiOriginal : .human)
        let isConfirmedAI = entry.isAI && entry.confidence >= settings.llmConfidenceThreshold
        let shouldSkip = isConfirmedAI && settings.shouldSkip(category: cat)
        var reasons: [String] = []
        if isConfirmedAI && !shouldSkip {
            reasons.append("\(cat.displayName)（已按策略放行）")
        }
        if !entry.reason.isEmpty {
            reasons.append("AI 核验：\(entry.reason)")
        }
        reasons.append(contentsOf: heuristic.reasons.prefix(2))
        return SkipDecision(
            trackKey: entry.trackKey,
            action: shouldSkip ? .skip : .allow,
            score: isConfirmedAI ? max(entry.confidence, heuristic.score) : min(heuristic.score, 100 - entry.confidence),
            category: cat,
            allowedByPolicy: isConfirmedAI && !shouldSkip,
            source: .llm,
            reasons: reasons,
            hits: heuristic.hits
        )
    }
}
