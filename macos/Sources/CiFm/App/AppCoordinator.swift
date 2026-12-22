import AppKit
import CiFmCore
import Combine
import Foundation
import UniformTypeIdentifiers

public enum NotchState: Equatable {
    case compact
    case expanded
}

public enum ExpandedTab: String, CaseIterable {
    case favorites = "喜欢"
    case lyrics = "歌词"
    case playHistory = "历史"
    case skipHistory = "已跳过"
    case accounts = "账号"
    case stats = "统计"
}

@MainActor
public final class AppCoordinator: ObservableObject {
    @Published public var settings: AppSettings
    @Published public var notchState: NotchState = .compact
    @Published public var expandedTab: ExpandedTab = .playHistory

    @Published public var sidecarConnected: Bool = false
    @Published public var statuses: [ProviderStatus] = []
    @Published public var currentItem: PlayableItem?
    @Published public var currentLiked: Bool = false
    @Published public var isLoadingNext: Bool = false
    @Published public var statusMessage: String = "准备就绪"

    // Session previous-track stack
    @Published public private(set) var previousStack: [PlayableItem] = []

    // Lyrics
    @Published public var currentLyrics: [LyricLine] = []

    // Aggregated Favorites across NetEase / QQ / Soda
    @Published public var favoriteTracks: [Track] = []
    @Published public var favoriteCounts: [MusicSource: Int] = [:]
    @Published public var isLoadingFavorites: Bool = false
    @Published public var favoritesError: String?

    // Stats, History & Rules
    @Published public var sourceStats: [SourceStats] = []
    @Published public var effectiveWeights: [MusicSource: Double] = [:]
    @Published public var recentEvents: [PlayEvent] = []
    @Published public var skipEvents: [PlayEvent] = []
    @Published public var rules: [UserRule] = []
    @Published public var llmCacheCount: Int = 0
    @Published public var audioCacheBytes: Int64 = 0
    @Published public var audioCacheFileCount: Int = 0
    @Published public var circuitBreakerTripped: Bool = false

    // QR Login state
    @Published public var activeQRSession: QRLoginSession?
    @Published public var qrStatusText: String = ""

    public var onRequestOpenSettings: (() -> Void)?
    public var onToggleIsland: (() -> Void)?

    public let player = AudioPlayerEngine()
    public let sidecar: SidecarClient
    public let database: HistoryDatabase
    public let detector: DetectionPipeline
    public let mixer: RadioMixer
    public let audioCache = AudioCacheManager()
    public let hotKeys = GlobalHotKeyManager()
    private let processManager = SidecarProcessManager()

    private var currentEventId: Int64 = -1
    private var playTask: Task<Void, Never>?
    private var qrPollTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var scrobbleTask: Task<Void, Never>?
    private var cookieRefreshTask: Task<Void, Never>?

    public var canPlayPrevious: Bool { !previousStack.isEmpty }

    public var activeLyricText: String? {
        guard let idx = LyricsParser.activeIndex(in: currentLyrics, at: player.currentTimeSec) else {
            return nil
        }
        return currentLyrics[idx].text
    }

    public init() {
        var loaded = AppSettings.load()
        loaded.launchAtLogin = LaunchAtLoginManager.isEnabled
        self.settings = loaded
        self.sidecar = SidecarClient(baseURLString: loaded.sidecarURL)
        self.database = HistoryDatabase()
        self.database.finalizeStalePlayingEvents()
        self.detector = DetectionPipeline(database: database)
        self.mixer = RadioMixer(client: sidecar, database: database, detector: detector)

        bindPlayerCallbacks()
        applyGlobalHotKeys()
        restoreCachedFavorites()
        refreshStats()
    }

    public func bootstrap() async {
        statusMessage = "正在连接本地服务..."
        if settings.autoStartSidecar {
            sidecarConnected = await processManager.ensureRunning(client: sidecar, sidecarURL: settings.sidecarURL)
        } else {
            sidecarConnected = await sidecar.health()
        }

        if sidecarConnected {
            await refreshProviderStatuses()
            if settings.silentSodaCookieRefresh {
                await refreshSodaCookieSilentlyIfNeeded()
                startPeriodicCookieRefresh()
            }
            // Silently refresh persisted favorites cache in background if missing or stale (> 30 min)
            if shouldBackgroundRefreshFavorites() {
                Task { await self.loadFavorites(forceRefresh: true, silent: true) }
            }
            statusMessage = "已就绪"
        } else {
            statusMessage = "本地服务未连接"
        }
    }

    public func shutdown() {
        if currentEventId > 0 {
            let listened = Int(player.currentTimeSec)
            let outcome: PlayOutcome = (player.durationSec > 0 && player.currentTimeSec >= player.durationSec * 0.85) ? .completed : .manualSkip
            database.finishPlayEvent(id: currentEventId, outcome: outcome, listenedSec: listened)
            currentEventId = -1
        }
        playTask?.cancel()
        qrPollTask?.cancel()
        lyricsTask?.cancel()
        prefetchTask?.cancel()
        scrobbleTask?.cancel()
        cookieRefreshTask?.cancel()
        hotKeys.unregister()
        player.stop()
        processManager.stop()
    }

    public func refreshProviderStatuses() async {
        do {
            let list = try await sidecar.fetchStatuses()
            self.statuses = list
            self.sidecarConnected = true
            await mixer.updateActiveSources(list)
            self.effectiveWeights = await mixer.effectiveWeights(settings: settings)
        } catch {
            self.sidecarConnected = false
            self.statusMessage = error.localizedDescription
        }
    }

    public func refreshStats() {
        self.sourceStats = database.fetchSourceStats(days: 14)
        self.recentEvents = database.fetchRecentEvents(limit: 60)
        self.skipEvents = database.fetchSkipEvents(limit: 60)
        self.rules = database.fetchRules()
        self.llmCacheCount = database.countLLMCache()
        Task {
            self.effectiveWeights = await mixer.effectiveWeights(settings: settings)
            self.audioCacheBytes = await audioCache.usageBytes()
            self.audioCacheFileCount = await audioCache.fileCount()
            self.circuitBreakerTripped = mixer.circuitBreaker.isTripped
        }
    }

    public func updateSettings(_ updated: AppSettings) {
        let prevHotKeys = settings.globalHotkeysEnabled
        let prevLaunch = settings.launchAtLogin
        let prevChannel = settings.radioChannel
        let prevSources = settings.enabledSources
        let prevQuality = settings.audioQuality
        let prevCookieRefresh = settings.silentSodaCookieRefresh

        var normalized = updated
        if normalized.heuristicVerifyThreshold >= normalized.heuristicSkipThreshold {
            normalized.heuristicVerifyThreshold = max(10, normalized.heuristicSkipThreshold - 5)
        }

        self.settings = normalized
        normalized.save()

        if prevHotKeys != normalized.globalHotkeysEnabled {
            applyGlobalHotKeys()
        }
        if prevLaunch != normalized.launchAtLogin {
            LaunchAtLoginManager.setEnabled(normalized.launchAtLogin)
        }
        if prevCookieRefresh != normalized.silentSodaCookieRefresh {
            if normalized.silentSodaCookieRefresh {
                startPeriodicCookieRefresh()
            } else {
                cookieRefreshTask?.cancel()
                cookieRefreshTask = nil
            }
        }
        Task {
            await sidecar.updateBaseURL(normalized.sidecarURL)
            await detector.invalidateCache()
            if prevChannel != normalized.radioChannel || prevSources != normalized.enabledSources || prevQuality != normalized.audioQuality {
                await mixer.clearQueue()
            }
            self.effectiveWeights = await mixer.effectiveWeights(settings: normalized)
        }
    }

    public func selectChannel(_ channel: RadioChannelMode) {
        guard settings.radioChannel != channel else { return }
        var updated = settings
        updated.radioChannel = channel
        updateSettings(updated)
        statusMessage = "已切换频道：\(channel.displayName)"
        if currentItem != nil {
            playNext(reason: .manualSkip)
        }
    }

    public func setWeightBias(for source: MusicSource, value: Double) {
        var updated = settings
        updated.sourceWeightBias[source.rawValue] = max(0.2, min(2.0, value))
        updateSettings(updated)
    }

    public func toggleSourceEnabled(_ source: MusicSource) {
        var updated = settings
        if updated.enabledSources.contains(source) {
            guard updated.enabledSources.count > 1 else { return }
            updated.enabledSources.removeAll { $0 == source }
        } else {
            updated.enabledSources.append(source)
        }
        updateSettings(updated)
    }

    public func toggleAutoSkip() {
        var updated = settings
        updated.autoSkipAIEnabled.toggle()
        updateSettings(updated)
        statusMessage = updated.autoSkipAIEnabled ? "已开启 AI 自动过滤" : "已暂停 AI 自动过滤"
    }

    public func resetCircuitBreaker() {
        Task {
            await mixer.resetCircuitBreaker()
            self.circuitBreakerTripped = false
            self.statusMessage = "已重置连续跳过熔断"
        }
    }

    public func openSettings() {
        onRequestOpenSettings?()
    }

    // MARK: - Rules, Audio Cache & LLM Cache

    public func addRule(targetType: RuleTargetType, value: String, ruleType: RuleListType, note: String = "") {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        database.upsertRule(
            targetType: targetType,
            targetValue: trimmed,
            displayLabel: trimmed,
            ruleType: ruleType,
            note: note
        )
        Task { await detector.invalidateCache() }
        refreshStats()
    }

    public func deleteRule(id: Int64) {
        database.deleteRule(id: id)
        Task { await detector.invalidateCache() }
        refreshStats()
    }

    public func whitelistArtist(from event: PlayEvent) {
        let artist = event.artistName.components(separatedBy: CharacterSet(charactersIn: ",、/&")).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? event.artistName
        addRule(targetType: .artist, value: artist, ruleType: .whitelist, note: "从 AI 跳过记录加白名单")
        statusMessage = "已将「\(artist)」加入白名单"
    }

    public func exportRulesToFile() -> String {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "cifm-rules.json"
        guard panel.runModal() == .OK, let url = panel.url else { return "" }
        let json = database.exportRulesJSON()
        do {
            try json.write(to: url, atomically: true, encoding: .utf8)
            return "已导出 \(rules.count) 条规则"
        } catch {
            return "导出失败: \(error.localizedDescription)"
        }
    }

    public func importRulesFromFile() -> String {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return "" }
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            let count = database.importRulesJSON(content)
            Task { await detector.invalidateCache() }
            refreshStats()
            return "已导入 \(count) 条规则"
        } catch {
            return "导入失败: \(error.localizedDescription)"
        }
    }

    public func clearLLMCache() {
        database.clearLLMCache()
        Task { await detector.invalidateCache() }
        refreshStats()
    }

    public func clearAudioCache() {
        Task {
            await audioCache.clearAll()
            refreshStats()
            statusMessage = "已清空本地音频缓存"
        }
    }

    public func testLLMConnection() async -> (ok: Bool, message: String) {
        do {
            let msg = try await detector.testLLMConnection(settings: settings)
            return (true, msg)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Playback Controls

    public func togglePlayPause() {
        if currentItem == nil {
            playNext(reason: .manualSkip)
        } else {
            player.togglePlayPause()
        }
    }

    public func playPrevious() {
        guard let prev = previousStack.popLast() else { return }
        if currentEventId > 0 {
            database.finishPlayEvent(id: currentEventId, outcome: .manualSkip, listenedSec: Int(player.currentTimeSec))
            currentEventId = -1
        }
        startPlaying(item: prev, pushCurrentToStack: false)
    }

    public func replayEvent(_ event: PlayEvent) {
        guard !isLoadingNext else { return }
        isLoadingNext = true
        statusMessage = "正在加载「\(event.trackName)」..."
        let track = Track(
            source: event.playbackSource,
            id: event.playbackTrackId.isEmpty ? event.trackId : event.playbackTrackId,
            name: event.trackName,
            artist: event.artistName,
            album: event.albumName,
            durationSec: event.durationSec,
            coverURLString: event.coverURLString
        )
        Task {
            defer { isLoadingNext = false }
            if let playable = await mixer.resolveSpecificTrack(track, settings: settings) {
                startPlaying(item: playable, pushCurrentToStack: true)
            } else {
                statusMessage = "无法重播「\(event.trackName)」"
            }
        }
    }

    // MARK: - Aggregated Favorites ("我喜欢的音乐")

    private func restoreCachedFavorites() {
        guard let cached = database.loadFavoritesSnapshot() else { return }
        applyFavoritesSnapshot(cached.snapshot, vipSources: [])
    }

    private func shouldBackgroundRefreshFavorites() -> Bool {
        guard let cached = database.loadFavoritesSnapshot() else { return true }
        return Date().timeIntervalSince(cached.updatedAt) > 30 * 60
    }

    private func applyFavoritesSnapshot(_ agg: AggregatedFavorites, vipSources: Set<MusicSource>) {
        let flattened = RadioMixer.flattenAndDeduplicateFavorites(agg.tracks, vipSources: vipSources)
        var counts: [MusicSource: Int] = [:]
        for src in MusicSource.allCases {
            if let c = agg.counts[src.rawValue] {
                counts[src] = c
            }
        }
        self.favoriteCounts = counts
        self.favoriteTracks = flattened
        if flattened.isEmpty && !agg.errors.isEmpty {
            self.favoritesError = agg.errors.values.joined(separator: "；")
        } else {
            self.favoritesError = nil
        }
    }

    public func loadFavorites(forceRefresh: Bool = false, silent: Bool = false) async {
        guard !isLoadingFavorites else { return }
        if !forceRefresh && !favoriteTracks.isEmpty { return }

        if !silent {
            isLoadingFavorites = true
            favoritesError = nil
        }
        defer {
            if !silent { isLoadingFavorites = false }
        }

        do {
            let agg = try await sidecar.fetchAggregatedFavorites(refresh: forceRefresh)
            let vips = await mixer.currentVIPSources()
            if !agg.tracks.isEmpty {
                database.saveFavoritesSnapshot(agg)
            }
            applyFavoritesSnapshot(agg, vipSources: vips)
        } catch {
            if !silent {
                self.favoritesError = error.localizedDescription
            }
        }
    }

    public func playAllFavoritesShuffled(from pool: [Track]? = nil) {
        guard !isLoadingNext else { return }

        if settings.radioChannel != .favorites {
            var updated = settings
            updated.radioChannel = .favorites
            updateSettings(updated)
        }

        let tracksToPlay = pool ?? favoriteTracks
        isLoadingNext = true
        statusMessage = "正在打平随机播放我喜欢的音乐..."

        Task {
            defer { isLoadingNext = false }
            var effectivePool = tracksToPlay
            if effectivePool.isEmpty {
                await loadFavorites(forceRefresh: false)
                effectivePool = self.favoriteTracks
            }
            guard !effectivePool.isEmpty else {
                statusMessage = "未获取到收藏歌曲，请先登录音乐平台"
                return
            }

            await mixer.seedFavoritesQueue(excluding: nil, tracks: effectivePool, shuffled: true)
            do {
                let next = try await mixer.nextPlayable(settings: settings)
                startPlaying(item: next, pushCurrentToStack: true)
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    public func playFavoriteTrack(_ track: Track, in pool: [Track]) {
        guard !isLoadingNext else { return }

        if settings.radioChannel != .favorites {
            var updated = settings
            updated.radioChannel = .favorites
            updateSettings(updated)
        }

        isLoadingNext = true
        statusMessage = "正在播放「\(track.name)」..."

        Task {
            defer { isLoadingNext = false }
            await mixer.seedFavoritesQueue(excluding: track, tracks: pool, shuffled: true)
            if let playable = await mixer.resolveSpecificTrack(track, settings: settings) {
                startPlaying(item: playable, pushCurrentToStack: true)
            } else {
                statusMessage = "无法播放「\(track.name)」，已自动尝试下一首"
                if let next = try? await mixer.nextPlayable(settings: settings) {
                    startPlaying(item: next, pushCurrentToStack: true)
                }
            }
        }
    }

    public func playNext(reason: PlayOutcome = .manualSkip) {
        guard !isLoadingNext else { return }

        finishCurrentPlayEvent(outcome: reason)

        isLoadingNext = true
        currentLiked = false
        statusMessage = "正在切歌..."

        Task {
            defer { isLoadingNext = false }
            do {
                let next = try await mixer.nextPlayable(settings: settings)
                startPlaying(item: next, pushCurrentToStack: true)
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func finishCurrentPlayEvent(outcome: PlayOutcome) {
        guard currentEventId > 0 else { return }
        let listened = Int(player.currentTimeSec)
        database.finishPlayEvent(id: currentEventId, outcome: outcome, listenedSec: listened)
        currentEventId = -1

        // Report final listening duration to NetEase when user listened >= 15s (or completed).
        if let item = currentItem,
           item.playbackTrack.source == .netease,
           (outcome == .completed || listened >= 15) {
            let trackId = item.playbackTrack.id
            let duration = max(listened, item.recommendedTrack.durationSec)
            let reportedSec = outcome == .completed ? duration : listened
            Task {
                try? await sidecar.scrobble(source: .netease, trackId: trackId, playedSec: reportedSec)
            }
        }
    }

    private func startPlaying(item: PlayableItem, pushCurrentToStack: Bool) {
        finishCurrentPlayEvent(outcome: .manualSkip)
        if pushCurrentToStack, let existing = currentItem {
            previousStack.append(existing)
            if previousStack.count > 30 {
                previousStack.removeFirst()
            }
        }

        self.currentItem = item
        self.currentLiked = (settings.radioChannel == .favorites || item.recommendedTrack.extra?["feed_mode"] == "favorites")
        self.currentLyrics = []
        self.currentEventId = database.insertPlayEvent(
            recommendedTrack: item.recommendedTrack,
            playbackTrack: item.playbackTrack,
            outcome: .playing,
            decision: item.decision
        )
        self.circuitBreakerTripped = mixer.circuitBreaker.isTripped

        let cacheKey = "\(item.playbackTrack.source.rawValue)_\(item.playbackTrack.id)"
        let remoteURL = item.playableURL
        let coverURL = item.recommendedTrack.coverURL ?? item.playbackTrack.coverURL

        playTask?.cancel()
        playTask = Task {
            let playURL: URL
            if let cached = await audioCache.cachedFileURL(for: cacheKey) {
                playURL = cached
            } else {
                playURL = remoteURL
                let maxMB = settings.localCacheMaxMB
                let fmt = item.streamInfo.format
                Task.detached { [audioCache] in
                    await audioCache.cacheInBackground(remoteURL: remoteURL, key: cacheKey, format: fmt, maxMB: maxMB)
                }
            }
            guard !Task.isCancelled else { return }

            player.play(
                url: playURL,
                title: item.recommendedTrack.name,
                artist: item.recommendedTrack.artist,
                album: item.recommendedTrack.album,
                coverURL: coverURL,
                durationHint: item.recommendedTrack.durationSec
            )
        }

        if item.isFallback {
            statusMessage = "\(item.recommendedTrack.source.shortBadge)推荐 · \(item.playbackTrack.source.shortBadge)换源"
        } else if circuitBreakerTripped {
            statusMessage = "AI 连续跳过已熔断，暂放行当前曲目"
        } else {
            statusMessage = ""
        }

        fetchLyrics(for: item)
        scheduleScrobble(for: item, eventId: currentEventId)
        schedulePrefetch()
        refreshStats()
    }

    private func scheduleScrobble(for item: PlayableItem, eventId: Int64) {
        scrobbleTask?.cancel()
        let source = item.playbackTrack.source
        let trackId = item.playbackTrack.id
        scrobbleTask = Task {
            // Wait 5s so immediate skips don't pollute upstream "Recently Played".
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, self.currentEventId == eventId else { return }
            let played = max(5, Int(self.player.currentTimeSec))
            try? await sidecar.scrobble(source: source, trackId: trackId, playedSec: played)
        }
    }

    private func fetchLyrics(for item: PlayableItem) {
        lyricsTask?.cancel()
        lyricsTask = Task {
            let raw = (try? await sidecar.getLyrics(source: item.playbackTrack.source, trackId: item.playbackTrack.id)) ?? ""
            guard !Task.isCancelled else { return }
            let parsed = LyricsParser.parse(raw)
            if !parsed.isEmpty {
                self.currentLyrics = parsed
            } else if item.recommendedTrack.source != item.playbackTrack.source {
                let altRaw = (try? await sidecar.getLyrics(source: item.recommendedTrack.source, trackId: item.recommendedTrack.id)) ?? ""
                guard !Task.isCancelled else { return }
                self.currentLyrics = LyricsParser.parse(altRaw)
            }
        }
    }

    private func schedulePrefetch() {
        prefetchTask?.cancel()
        let currentSettings = settings
        prefetchTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await mixer.prefetchNext(settings: currentSettings)
        }
    }

    // MARK: - Feedback (Playback Source + Optional Primary Source Like Sync)

    public func toggleLike() {
        guard let item = currentItem else { return }
        let targetLiked = !currentLiked
        currentLiked = targetLiked
        if currentEventId > 0 {
            database.updateFeedback(eventId: currentEventId, liked: targetLiked)
        }
        let action: FeedbackAction = targetLiked ? .like : .unlike
        let targetSource = item.playbackTrack.source
        let targetTrackId = item.playbackTrack.id
        let primarySync = settings.primaryLikeSyncSource

        Task {
            do {
                try await sidecar.sendFeedback(source: targetSource, trackId: targetTrackId, action: action)
                var msg = targetLiked
                    ? "已喜欢（同步至\(targetSource.shortBadge)）"
                    : "已取消喜欢（同步至\(targetSource.shortBadge)）"

                // Cross-platform primary-source favorite sync (exact fingerprint match only)
                if targetLiked, let primary = primarySync, primary != targetSource {
                    let query = "\(item.recommendedTrack.name) \(item.recommendedTrack.primaryArtistName)"
                    if let results = try? await sidecar.search(source: primary, keyword: query, limit: 5),
                       let match = results.first(where: { $0.dedupFingerprint == item.recommendedTrack.dedupFingerprint }) {
                        try? await sidecar.sendFeedback(source: primary, trackId: match.id, action: .like)
                        msg = "已喜欢（同步\(targetSource.shortBadge) + \(primary.shortBadge)）"
                    }
                }
                statusMessage = msg
                refreshStats()
                Task { await self.loadFavorites(forceRefresh: true, silent: true) }
            } catch {
                statusMessage = "同步\(targetSource.shortBadge)失败: \(error.localizedDescription)"
            }
        }
    }

    public func dislikeAndSkip() {
        guard let item = currentItem else { return }
        if currentEventId > 0 {
            database.updateFeedback(eventId: currentEventId, disliked: true)
        }
        let targetSource = item.playbackTrack.source
        let targetTrackId = item.playbackTrack.id

        playNext(reason: .disliked)
        Task {
            do {
                try await sidecar.sendFeedback(source: targetSource, trackId: targetTrackId, action: .dislike)
                statusMessage = "已点踩（已同步至\(targetSource.shortBadge)）"
            } catch {
                statusMessage = "同步\(targetSource.shortBadge)点踩失败: \(error.localizedDescription)"
            }
        }
    }

    public func markCurrentAsAIAndSkip() {
        guard let item = currentItem else { return }
        let artist = item.recommendedTrack.primaryArtistName
        database.upsertRule(
            targetType: .artist,
            targetValue: artist,
            displayLabel: artist,
            ruleType: .blacklist,
            note: "手动标记 AI 音乐"
        )
        Task {
            await detector.invalidateCache()
            if settings.autoDislikeOnManualAI {
                try? await sidecar.sendFeedback(
                    source: item.playbackTrack.source,
                    trackId: item.playbackTrack.id,
                    action: .dislike
                )
            }
        }
        statusMessage = "已将「\(artist)」加入 AI 黑名单"
        playNext(reason: .manualSkipAI)
    }

    // MARK: - Accounts, QR Login & Silent Soda Cookie Refresh

    public func startQRLogin(source: MusicSource, loginType: String? = nil) {
        qrPollTask?.cancel()
        qrStatusText = "正在生成二维码..."
        qrPollTask = Task {
            do {
                let sess = try await sidecar.createQRLogin(source: source, loginType: loginType)
                guard !Task.isCancelled else { return }
                self.activeQRSession = sess
                self.qrStatusText = "请使用手机扫码登录 \(source.displayName)"
                await pollQRLoginLoop(session: sess)
            } catch {
                guard !Task.isCancelled else { return }
                self.qrStatusText = "生成二维码失败: \(error.localizedDescription)"
            }
        }
    }

    public func cancelQRLogin() {
        qrPollTask?.cancel()
        activeQRSession = nil
        qrStatusText = ""
    }

    public func importCookie(source: MusicSource, cookie: String) async -> String {
        do {
            let st = try await sidecar.setCookie(source: source, cookie: cookie)
            await refreshProviderStatuses()
            await mixer.clearQueue()
            Task { await self.loadFavorites(forceRefresh: true, silent: true) }
            return st.detail ?? "Cookie 已保存"
        } catch {
            return "导入失败: \(error.localizedDescription)"
        }
    }

    public func importLocalSodaSession() async -> String {
        do {
            let (cookieHeader, count) = try SodaLocalCookieReader.readCookieHeader()
            let st = try await sidecar.setCookie(source: .soda, cookie: cookieHeader)
            await refreshProviderStatuses()
            await mixer.clearQueue()
            statusMessage = "已一键导入本机汽水登录态（\(count) 条 Cookie）"
            return st.detail ?? statusMessage
        } catch {
            statusMessage = error.localizedDescription
            return error.localizedDescription
        }
    }

    private func refreshSodaCookieSilentlyIfNeeded() async {
        let sodaStatus = statuses.first(where: { $0.source == .soda })
        if sodaStatus?.loggedIn == true && sodaStatus?.isVIP == true {
            return
        }
        if let (cookieHeader, _) = try? SodaLocalCookieReader.readCookieHeader() {
            _ = try? await sidecar.setCookie(source: .soda, cookie: cookieHeader)
            await refreshProviderStatuses()
        }
    }

    private func startPeriodicCookieRefresh() {
        cookieRefreshTask?.cancel()
        cookieRefreshTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
                guard !Task.isCancelled, settings.silentSodaCookieRefresh else { continue }
                if let (cookieHeader, _) = try? SodaLocalCookieReader.readCookieHeader() {
                    _ = try? await sidecar.setCookie(source: .soda, cookie: cookieHeader)
                    await refreshProviderStatuses()
                }
            }
        }
    }

    private func pollQRLoginLoop(session: QRLoginSession) async {
        for _ in 0..<90 {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            do {
                let res = try await sidecar.checkQRLogin(
                    source: session.source,
                    key: session.key,
                    loginType: session.loginType
                )
                guard !Task.isCancelled else { return }
                switch res.status {
                case "waiting":
                    self.qrStatusText = "等待扫码..."
                case "scanned":
                    self.qrStatusText = "已扫码，请在手机上确认登录"
                case "confirmed":
                    self.qrStatusText = "\(session.source.displayName) 登录成功！"
                    self.activeQRSession = nil
                    await self.refreshProviderStatuses()
                    await self.mixer.clearQueue()
                    return
                case "expired":
                    self.qrStatusText = "二维码已过期，请重新点击扫码"
                    return
                default:
                    self.qrStatusText = res.message ?? "登录状态异常"
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.qrStatusText = "轮询失败: \(error.localizedDescription)"
            }
        }
    }

    private func applyGlobalHotKeys() {
        hotKeys.register(enabled: settings.globalHotkeysEnabled) { [weak self] action in
            guard let self else { return }
            switch action {
            case .playPause:
                self.togglePlayPause()
            case .nextTrack:
                self.playNext(reason: .manualSkip)
            case .previousTrack:
                self.playPrevious()
            case .toggleLike:
                self.toggleLike()
            case .markAI:
                self.markCurrentAsAIAndSkip()
            case .toggleIsland:
                if let cb = self.onToggleIsland {
                    cb()
                } else {
                    self.notchState = (self.notchState == .compact) ? .expanded : .compact
                }
            }
        }
    }

    private func bindPlayerCallbacks() {
        player.onTrackFinished = { [weak self] in
            self?.playNext(reason: .completed)
        }
        player.onPlaybackFailed = { [weak self] _ in
            self?.statusMessage = "当前流播放异常，自动切下一首..."
            self?.playNext(reason: .manualSkip)
        }
        player.onRemotePlayPause = { [weak self] in
            self?.togglePlayPause()
        }
        player.onRemoteNext = { [weak self] in
            self?.playNext(reason: .manualSkip)
        }
        player.onRemotePrevious = { [weak self] in
            self?.playPrevious()
        }
    }
}
