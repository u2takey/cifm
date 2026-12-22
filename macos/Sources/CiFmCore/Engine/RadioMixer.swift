import Foundation

/// Aggregates feeds across NetEase / QQ / Soda with dynamic weighting + user bias,
/// cross-platform deduplication, pre-playback AI filtering + circuit breaker,
/// background next-track prefetching, and preview fallback.
public actor RadioMixer {
    private let client: SidecarClient
    private let database: HistoryDatabase
    private let detector: DetectionPipeline
    public nonisolated let circuitBreaker = CircuitBreaker()

    private var candidateQueue: [Track] = []
    private var seenFingerprints: Set<String> = []
    private var activeSources: [MusicSource] = []
    private var vipSources: Set<MusicSource> = []
    private var prefetchedItem: PlayableItem?
    private var isPrefetching: Bool = false

    public init(
        client: SidecarClient,
        database: HistoryDatabase,
        detector: DetectionPipeline
    ) {
        self.client = client
        self.database = database
        self.detector = detector
        self.seenFingerprints = database.recentFingerprints(days: 7)
    }

    public func updateActiveSources(_ statuses: [ProviderStatus]) {
        let loggedIn = statuses.filter(\.loggedIn).map(\.source)
        self.activeSources = loggedIn.isEmpty ? [.soda] : loggedIn
        self.vipSources = Set(statuses.filter { $0.loggedIn && $0.isVIP }.map(\.source))
    }

    public func currentVIPSources() -> Set<MusicSource> {
        vipSources
    }

    /// Flattens and deduplicates favorites across NetEase / QQ / Soda.
    /// When the same song is favorited on multiple platforms, prefers a VIP platform copy.
    public static func flattenAndDeduplicateFavorites(
        _ tracks: [Track],
        vipSources: Set<MusicSource> = []
    ) -> [Track] {
        var indexByFP: [String: Int] = [:]
        var result: [Track] = []
        result.reserveCapacity(tracks.count)

        for track in tracks {
            let fp = track.dedupFingerprint
            let key = fp.isEmpty ? track.uniqueKey : fp
            if let existingIdx = indexByFP[key] {
                let existing = result[existingIdx]
                // Prefer a VIP source copy over a non-VIP copy to minimize preview fallbacks.
                if !vipSources.contains(existing.source) && vipSources.contains(track.source) {
                    result[existingIdx] = track
                }
            } else {
                indexByFP[key] = result.count
                result.append(track)
            }
        }
        return result
    }

    /// Seeds the playback queue with the flattened favorites pool (optionally excluding the currently starting track).
    public func seedFavoritesQueue(excluding current: Track? = nil, tracks: [Track], shuffled: Bool = true) {
        let deduped = Self.flattenAndDeduplicateFavorites(tracks, vipSources: vipSources)
        let currentFP = current?.dedupFingerprint
        var pool = deduped.filter { t in
            guard let current else { return true }
            if t.uniqueKey == current.uniqueKey { return false }
            if let currentFP, !currentFP.isEmpty, t.dedupFingerprint == currentFP { return false }
            return true
        }
        if shuffled {
            pool.shuffle()
        }
        self.candidateQueue = pool
        self.prefetchedItem = nil
    }

    public func clearQueue() {
        candidateQueue.removeAll()
        prefetchedItem = nil
    }

    public func resetCircuitBreaker() {
        circuitBreaker.reset()
    }

    /// Computes normalized effective weights for currently enabled sources (used in Stats UI too).
    public func effectiveWeights(settings: AppSettings) -> [MusicSource: Double] {
        let sources = resolvedSources(settings: settings)
        return computeWeights(for: sources, settings: settings)
    }

    /// Background prefetch so switching to the next track is instantaneous.
    public func prefetchNext(settings: AppSettings) async {
        guard prefetchedItem == nil, !isPrefetching else { return }
        isPrefetching = true
        defer { isPrefetching = false }
        if let item = try? await fetchAndResolveNext(settings: settings) {
            prefetchedItem = item
        }
    }

    /// Returns the next verified, playable track (instant if already prefetched).
    public func nextPlayable(settings: AppSettings) async throws -> PlayableItem {
        if let ready = prefetchedItem {
            prefetchedItem = nil
            return ready
        }
        return try await fetchAndResolveNext(settings: settings)
    }

    /// Resolves a specific track directly (e.g. replaying from Play History).
    public func resolveSpecificTrack(_ track: Track, settings: AppSettings) async -> PlayableItem? {
        let decision = await detector.evaluateFull(track: track, settings: settings)
        return await resolvePlayableItem(track: track, decision: decision, settings: settings)
    }

    private func fetchAndResolveNext(settings: AppSettings) async throws -> PlayableItem {
        if candidateQueue.count < 5 {
            await refillCandidates(settings: settings)
        }

        var attempts = 0
        while attempts < 20 {
            attempts += 1
            if candidateQueue.isEmpty {
                await refillCandidates(settings: settings)
                if candidateQueue.isEmpty {
                    throw SidecarError.httpError(503, "暂无可用推荐曲目，请先登录至少一个音乐平台")
                }
            }

            let candidate = candidateQueue.removeFirst()

            // In "My Favorites" mode, trust the user's own liked songs and bypass AI auto-skip.
            let decision: SkipDecision
            if settings.radioChannel == .favorites {
                decision = SkipDecision(
                    trackKey: candidate.uniqueKey,
                    action: .allow,
                    score: 0,
                    category: .human,
                    source: .whitelist,
                    reasons: ["我喜欢的音乐"]
                )
            } else {
                // Pre-playback AI detection with circuit-breaker protection
                decision = await detector.evaluateFull(track: candidate, settings: settings)
                if decision.action == .skip && !circuitBreaker.isTripped {
                    database.insertPlayEvent(
                        recommendedTrack: candidate,
                        playbackTrack: candidate,
                        outcome: .autoSkipAI,
                        decision: decision
                    )
                    _ = circuitBreaker.recordSkip(maxConsecutive: settings.maxConsecutiveAISkips)
                    continue
                }
            }

            if let playable = await resolvePlayableItem(track: candidate, decision: decision, settings: settings) {
                if decision.action != .skip {
                    circuitBreaker.recordHumanTrack()
                }
                return playable
            }
        }

        throw SidecarError.httpError(502, "连续多首曲目无法解析播放流，请检查账号登录态或网络")
    }

    private func resolvedSources(settings: AppSettings) -> [MusicSource] {
        if let pinned = settings.radioChannel.pinnedSource {
            return [pinned]
        }
        let enabled = Set(settings.enabledSources)
        let filtered = activeSources.filter { enabled.contains($0) }
        if !filtered.isEmpty {
            return filtered
        }
        return activeSources.isEmpty ? [.soda] : activeSources
    }

    private func refillCandidates(settings: AppSettings) async {
        let sources = resolvedSources(settings: settings)

        // Favorites mode: flatten all favorited tracks across enabled platforms, dedupe (preferring VIP), and shuffle evenly.
        if settings.radioChannel == .favorites {
            let sourceSet = Set(sources)
            if let cached = database.loadFavoritesSnapshot() {
                let matching = cached.snapshot.tracks.filter { sourceSet.contains($0.source) }
                if !matching.isEmpty {
                    var flattened = Self.flattenAndDeduplicateFavorites(matching, vipSources: vipSources)
                    flattened.shuffle()
                    candidateQueue.append(contentsOf: flattened)
                    return
                }
            }
            if let agg = try? await client.fetchAggregatedFavorites(sources: sources) {
                if sources.count == MusicSource.allCases.count {
                    database.saveFavoritesSnapshot(agg)
                }
                var flattened = Self.flattenAndDeduplicateFavorites(agg.tracks, vipSources: vipSources)
                flattened.shuffle()
                candidateQueue.append(contentsOf: flattened)
            }
            return
        }

        let weights = computeWeights(for: sources, settings: settings)
        let feedMode = settings.radioChannel.feedModeParam

        var fetchedBySource: [MusicSource: [Track]] = [:]
        await withTaskGroup(of: (MusicSource, [Track]).self) { group in
            for src in sources {
                let quota = max(4, Int(round(weights[src, default: 0.33] * 18.0)))
                group.addTask {
                    let tracks = (try? await self.client.fetchFeed(source: src, mode: feedMode, limit: quota)) ?? []
                    return (src, tracks)
                }
            }
            for await (src, tracks) in group {
                fetchedBySource[src] = tracks
            }
        }

        var indices: [MusicSource: Int] = [:]
        var merged: [Track] = []
        let sortedSources = sources.sorted { (weights[$0] ?? 0) > (weights[$1] ?? 0) }

        var progressed = true
        while progressed {
            progressed = false
            for src in sortedSources {
                let list = fetchedBySource[src] ?? []
                let idx = indices[src] ?? 0
                if idx < list.count {
                    progressed = true
                    indices[src] = idx + 1
                    let track = list[idx]
                    let fp = track.dedupFingerprint
                    if !fp.isEmpty && seenFingerprints.contains(fp) {
                        continue
                    }
                    if !fp.isEmpty {
                        seenFingerprints.insert(fp)
                    }
                    merged.append(track)
                }
            }
        }

        if merged.isEmpty {
            seenFingerprints.removeAll()
            for src in sortedSources {
                for track in fetchedBySource[src] ?? [] {
                    let fp = track.dedupFingerprint
                    if !fp.isEmpty && seenFingerprints.contains(fp) { continue }
                    if !fp.isEmpty { seenFingerprints.insert(fp) }
                    merged.append(track)
                }
            }
        }

        candidateQueue.append(contentsOf: merged)
    }

    private func computeWeights(for sources: [MusicSource], settings: AppSettings) -> [MusicSource: Double] {
        guard !sources.isEmpty else { return [:] }
        if sources.count == 1 {
            return [sources[0]: 1.0]
        }

        let stats = Dictionary(uniqueKeysWithValues: database.fetchSourceStats(days: 14).map { ($0.source, $0) })
        var rawScores: [MusicSource: Double] = [:]
        var total = 0.0
        for src in sources {
            let base = settings.dynamicWeighting ? (stats[src]?.dynamicWeightScore ?? 0.5) : 0.5
            let bias = settings.weightBias(for: src)
            let score = max(0.05, base * bias)
            rawScores[src] = score
            total += score
        }
        guard total > 0 else {
            let eq = 1.0 / Double(sources.count)
            return Dictionary(uniqueKeysWithValues: sources.map { ($0, eq) })
        }
        return rawScores.mapValues { $0 / total }
    }

    private func resolvePlayableItem(
        track: Track,
        decision: SkipDecision,
        settings: AppSettings
    ) async -> PlayableItem? {
        let baseURL = await client.currentBaseURL()
        let qualityParam = settings.audioQuality.apiParam

        // 1. Try primary source first
        if let info = try? await client.getStream(source: track.source, trackId: track.id, quality: qualityParam),
           let url = info.playableURL(sidecarBaseURL: baseURL) {
            let isShortPreview = info.isPreview ||
                (track.durationSec >= 90 && (info.durationSec ?? 0) > 0 && (info.durationSec ?? 0) < Double(track.durationSec) * 0.55)

            if !isShortPreview || !settings.autoFallbackOnPreview {
                return PlayableItem(
                    recommendedTrack: track,
                    playbackTrack: track,
                    streamInfo: info,
                    playableURL: url,
                    decision: decision
                )
            }
        }

        // 2. Fallback: search other active sources for the same song
        guard settings.autoFallbackOnPreview else { return nil }
        let query = "\(track.name) \(track.primaryArtistName)"
        let fallbackSources = activeSources.filter { $0 != track.source }

        for altSource in fallbackSources {
            guard let results = try? await client.search(source: altSource, keyword: query, limit: 5) else {
                continue
            }
            let targetTitle = track.dedupFingerprint.split(separator: "|", maxSplits: 1).first.map(String.init) ?? ""
            let matchedTrack = results.first(where: { $0.dedupFingerprint == track.dedupFingerprint })
                ?? results.first(where: {
                    let candTitle = $0.dedupFingerprint.split(separator: "|", maxSplits: 1).first.map(String.init) ?? ""
                    return !targetTitle.isEmpty && candTitle == targetTitle
                })
            if let match = matchedTrack,
               let altInfo = try? await client.getStream(source: altSource, trackId: match.id, quality: qualityParam),
               !altInfo.isPreview,
               let altURL = altInfo.playableURL(sidecarBaseURL: baseURL) {
                return PlayableItem(
                    recommendedTrack: track,
                    playbackTrack: match,
                    streamInfo: altInfo,
                    playableURL: altURL,
                    decision: decision
                )
            }
        }

        return nil
    }
}
