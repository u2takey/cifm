import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class HistoryDatabase: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.u2takey.cifm.sqlite", qos: .userInitiated)

    public init(databaseURL: URL? = nil) {
        let url = databaseURL ?? Self.defaultDatabaseURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if sqlite3_open(url.path, &db) == SQLITE_OK {
            exec("PRAGMA journal_mode=WAL;")
            exec("PRAGMA synchronous=NORMAL;")
            createTables()
        } else if let opened = db {
            sqlite3_close(opened)
            self.db = nil
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public static func defaultDatabaseURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("CiFm/history.sqlite")
    }

    private func createTables() {
        exec("""
        CREATE TABLE IF NOT EXISTS play_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            recommended_source TEXT NOT NULL,
            playback_source TEXT NOT NULL,
            track_id TEXT NOT NULL,
            playback_track_id TEXT NOT NULL,
            track_name TEXT NOT NULL,
            artist_name TEXT NOT NULL,
            album_name TEXT NOT NULL DEFAULT '',
            cover_url TEXT,
            duration_sec INTEGER NOT NULL DEFAULT 0,
            listened_sec INTEGER NOT NULL DEFAULT 0,
            started_at REAL NOT NULL,
            ended_at REAL,
            outcome TEXT NOT NULL,
            liked INTEGER NOT NULL DEFAULT 0,
            disliked INTEGER NOT NULL DEFAULT 0,
            decision_score INTEGER NOT NULL DEFAULT 0,
            decision_source TEXT NOT NULL DEFAULT 'heuristic',
            content_category TEXT NOT NULL DEFAULT 'human',
            skip_reasons TEXT NOT NULL DEFAULT '[]',
            dedup_fingerprint TEXT NOT NULL DEFAULT ''
        );
        CREATE INDEX IF NOT EXISTS idx_play_events_started_at ON play_events(started_at DESC);
        CREATE INDEX IF NOT EXISTS idx_play_events_fingerprint ON play_events(dedup_fingerprint);

        CREATE TABLE IF NOT EXISTS user_rules (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            target_type TEXT NOT NULL,
            target_value TEXT NOT NULL,
            display_label TEXT NOT NULL,
            rule_type TEXT NOT NULL,
            note TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL,
            UNIQUE(target_type, target_value)
        );

        CREATE TABLE IF NOT EXISTS llm_cache (
            track_key TEXT PRIMARY KEY,
            artist_name TEXT NOT NULL,
            is_ai INTEGER NOT NULL,
            category TEXT NOT NULL,
            confidence INTEGER NOT NULL,
            reason TEXT NOT NULL,
            model TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_llm_cache_artist ON llm_cache(artist_name);

        CREATE TABLE IF NOT EXISTS favorites_cache (
            cache_key TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        """)
    }

    private func exec(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    // MARK: - Play Events

    @discardableResult
    public func insertPlayEvent(
        recommendedTrack: Track,
        playbackTrack: Track,
        outcome: PlayOutcome,
        decision: SkipDecision
    ) -> Int64 {
        queue.sync {
            guard let db else { return -1 }
            let sql = """
            INSERT INTO play_events (
                recommended_source, playback_source, track_id, playback_track_id,
                track_name, artist_name, album_name, cover_url,
                duration_sec, listened_sec, started_at, ended_at,
                outcome, liked, disliked, decision_score, decision_source,
                content_category, skip_reasons, dedup_fingerprint
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, 0, 0, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return -1 }
            defer { sqlite3_finalize(stmt) }

            let now = Date().timeIntervalSince1970
            let reasonsJSON = (try? String(data: JSONEncoder().encode(decision.reasons), encoding: .utf8)) ?? "[]"

            bindText(stmt, 1, recommendedTrack.source.rawValue)
            bindText(stmt, 2, playbackTrack.source.rawValue)
            bindText(stmt, 3, recommendedTrack.id)
            bindText(stmt, 4, playbackTrack.id)
            bindText(stmt, 5, recommendedTrack.name)
            bindText(stmt, 6, recommendedTrack.artist)
            bindText(stmt, 7, recommendedTrack.album ?? "")
            bindOptionalText(stmt, 8, recommendedTrack.coverURLString ?? playbackTrack.coverURLString)
            sqlite3_bind_int(stmt, 9, Int32(max(recommendedTrack.durationSec, playbackTrack.durationSec)))
            sqlite3_bind_double(stmt, 10, now)
            if outcome == .playing {
                sqlite3_bind_null(stmt, 11)
            } else {
                sqlite3_bind_double(stmt, 11, now)
            }
            bindText(stmt, 12, outcome.rawValue)
            sqlite3_bind_int(stmt, 13, Int32(decision.score))
            bindText(stmt, 14, decision.source.rawValue)
            bindText(stmt, 15, decision.category.rawValue)
            bindText(stmt, 16, reasonsJSON)
            bindText(stmt, 17, recommendedTrack.dedupFingerprint)

            if sqlite3_step(stmt) == SQLITE_DONE {
                return sqlite3_last_insert_rowid(db)
            }
            return -1
        }
    }

    public func finishPlayEvent(id: Int64, outcome: PlayOutcome, listenedSec: Int) {
        guard id > 0 else { return }
        queue.sync {
            guard let db else { return }
            let sql = "UPDATE play_events SET outcome = ?, listened_sec = ?, ended_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, outcome.rawValue)
            sqlite3_bind_int(stmt, 2, Int32(max(0, listenedSec)))
            sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 4, id)
            sqlite3_step(stmt)
        }
    }

    /// Cleans up any stale `playing` rows left over from previous sessions / crashes / force quits.
    public func finalizeStalePlayingEvents() {
        queue.sync {
            guard let db else { return }
            let now = Date().timeIntervalSince1970
            let sql = "UPDATE play_events SET outcome = 'manual_skip', ended_at = COALESCE(ended_at, ?) WHERE outcome = 'playing';"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, now)
            sqlite3_step(stmt)
        }
    }

    public func updateFeedback(eventId: Int64, liked: Bool? = nil, disliked: Bool? = nil) {
        guard eventId > 0 else { return }
        queue.sync {
            guard let db else { return }
            if let liked {
                let sql = "UPDATE play_events SET liked = ? WHERE id = ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_int(stmt, 1, liked ? 1 : 0)
                    sqlite3_bind_int64(stmt, 2, eventId)
                    sqlite3_step(stmt)
                    sqlite3_finalize(stmt)
                }
            }
            if let disliked {
                let sql = "UPDATE play_events SET disliked = ? WHERE id = ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_int(stmt, 1, disliked ? 1 : 0)
                    sqlite3_bind_int64(stmt, 2, eventId)
                    sqlite3_step(stmt)
                    sqlite3_finalize(stmt)
                }
            }
        }
    }

    public func recentFingerprints(days: Int = 7) -> Set<String> {
        queue.sync {
            guard let db else { return [] }
            let cutoff = Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970
            let sql = "SELECT DISTINCT dedup_fingerprint FROM play_events WHERE started_at >= ? AND dedup_fingerprint != '';"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoff)
            var result: Set<String> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let text = readText(stmt, 0) {
                    result.insert(text)
                }
            }
            return result
        }
    }

    public func fetchRecentEvents(limit: Int = 60) -> [PlayEvent] {
        queue.sync {
            guard let db else { return [] }
            let sql = """
            SELECT id, recommended_source, playback_source, track_id, playback_track_id,
                   track_name, artist_name, album_name, cover_url, duration_sec, listened_sec,
                   started_at, ended_at, outcome, liked, disliked, decision_score,
                   decision_source, content_category, skip_reasons, dedup_fingerprint
            FROM play_events
            ORDER BY started_at DESC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))

            var events: [PlayEvent] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let recSrc = MusicSource(rawValue: readText(stmt, 1) ?? "") ?? .netease
                let playSrc = MusicSource(rawValue: readText(stmt, 2) ?? "") ?? recSrc
                let endedAt: Date? = sqlite3_column_type(stmt, 12) == SQLITE_NULL
                    ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))
                let reasonsStr = readText(stmt, 19) ?? "[]"
                let reasons = (try? JSONDecoder().decode([String].self, from: Data(reasonsStr.utf8))) ?? []

                events.append(PlayEvent(
                    id: sqlite3_column_int64(stmt, 0),
                    recommendedSource: recSrc,
                    playbackSource: playSrc,
                    trackId: readText(stmt, 3) ?? "",
                    playbackTrackId: readText(stmt, 4) ?? "",
                    trackName: readText(stmt, 5) ?? "",
                    artistName: readText(stmt, 6) ?? "",
                    albumName: readText(stmt, 7) ?? "",
                    coverURLString: readText(stmt, 8),
                    durationSec: Int(sqlite3_column_int(stmt, 9)),
                    listenedSec: Int(sqlite3_column_int(stmt, 10)),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
                    endedAt: endedAt,
                    outcome: PlayOutcome(rawValue: readText(stmt, 13) ?? "") ?? .playing,
                    liked: sqlite3_column_int(stmt, 14) != 0,
                    disliked: sqlite3_column_int(stmt, 15) != 0,
                    decisionScore: Int(sqlite3_column_int(stmt, 16)),
                    decisionSource: DecisionSource(rawValue: readText(stmt, 17) ?? "") ?? .heuristic,
                    contentCategory: AIContentCategory(rawValue: readText(stmt, 18) ?? "") ?? .human,
                    skipReasons: reasons,
                    dedupFingerprint: readText(stmt, 20) ?? ""
                ))
            }
            return events
        }
    }

    /// Aggregates per-source performance over the last `days` days (attributed to `recommended_source`).
    public func fetchSourceStats(days: Int = 14) -> [SourceStats] {
        queue.sync {
            guard let db else { return MusicSource.allCases.map { SourceStats(source: $0) } }
            let cutoff = Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970
            let sql = """
            SELECT recommended_source,
                   COUNT(*),
                   SUM(CASE WHEN outcome = 'completed' THEN 1 ELSE 0 END),
                   SUM(CASE WHEN liked = 1 THEN 1 ELSE 0 END),
                   SUM(CASE WHEN disliked = 1 OR outcome = 'disliked' THEN 1 ELSE 0 END),
                   SUM(CASE WHEN outcome IN ('auto_skip_ai', 'manual_skip_ai') THEN 1 ELSE 0 END),
                   SUM(CASE WHEN outcome = 'manual_skip' THEN 1 ELSE 0 END)
            FROM play_events
            WHERE started_at >= ?
            GROUP BY recommended_source;
            """
            var stmt: OpaquePointer?
            var map: [MusicSource: SourceStats] = [:]
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, cutoff)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let src = MusicSource(rawValue: readText(stmt, 0) ?? "") {
                        map[src] = SourceStats(
                            source: src,
                            totalTracks: Int(sqlite3_column_int(stmt, 1)),
                            completedCount: Int(sqlite3_column_int(stmt, 2)),
                            likedCount: Int(sqlite3_column_int(stmt, 3)),
                            dislikedCount: Int(sqlite3_column_int(stmt, 4)),
                            aiSkippedCount: Int(sqlite3_column_int(stmt, 5)),
                            manualSkippedCount: Int(sqlite3_column_int(stmt, 6))
                        )
                    }
                }
                sqlite3_finalize(stmt)
            }
            return MusicSource.allCases.map { map[$0] ?? SourceStats(source: $0) }
        }
    }

    // MARK: - User Rules (Whitelist / Blacklist)

    public func upsertRule(
        targetType: RuleTargetType,
        targetValue: String,
        displayLabel: String,
        ruleType: RuleListType,
        note: String = ""
    ) {
        queue.sync {
            guard let db else { return }
            let sql = """
            INSERT INTO user_rules (target_type, target_value, display_label, rule_type, note, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(target_type, target_value) DO UPDATE SET
                display_label = excluded.display_label,
                rule_type = excluded.rule_type,
                note = excluded.note;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, targetType.rawValue)
            bindText(stmt, 2, targetValue.lowercased())
            bindText(stmt, 3, displayLabel)
            bindText(stmt, 4, ruleType.rawValue)
            bindText(stmt, 5, note)
            sqlite3_bind_double(stmt, 6, Date().timeIntervalSince1970)
            sqlite3_step(stmt)
        }
    }

    public func matchRule(for track: Track) -> UserRule? {
        queue.sync {
            guard let db else { return nil }
            let sql = "SELECT id, target_type, target_value, display_label, rule_type, note, created_at FROM user_rules;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }

            let trackKey = track.uniqueKey.lowercased()
            let artistKey = track.primaryArtistName.lowercased()
            let fullText = "\(track.name) \(track.artist) \(track.album ?? "")".lowercased()

            var matched: [UserRule] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let tType = RuleTargetType(rawValue: readText(stmt, 1) ?? ""),
                      let rType = RuleListType(rawValue: readText(stmt, 4) ?? "") else { continue }
                let val = (readText(stmt, 2) ?? "").lowercased()
                let isHit: Bool
                switch tType {
                case .track: isHit = (val == trackKey || val == track.dedupFingerprint)
                case .artist: isHit = (!artistKey.isEmpty && val == artistKey)
                case .keyword: isHit = (!val.isEmpty && fullText.contains(val))
                }
                if isHit {
                    matched.append(UserRule(
                        id: sqlite3_column_int64(stmt, 0),
                        targetType: tType,
                        targetValue: val,
                        displayLabel: readText(stmt, 3) ?? val,
                        ruleType: rType,
                        note: readText(stmt, 5) ?? "",
                        createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
                    ))
                }
            }
            return matched.first(where: { $0.ruleType == .whitelist }) ?? matched.first
        }
    }

    public func exportRulesJSON() -> String {
        struct ExportItem: Codable {
            let targetType: RuleTargetType
            let targetValue: String
            let displayLabel: String
            let ruleType: RuleListType
            let note: String
        }
        let items = fetchRules().map {
            ExportItem(
                targetType: $0.targetType,
                targetValue: $0.targetValue,
                displayLabel: $0.displayLabel,
                ruleType: $0.ruleType,
                note: $0.note
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    public func importRulesJSON(_ jsonString: String) -> Int {
        struct ImportItem: Codable {
            let targetType: RuleTargetType
            let targetValue: String
            let displayLabel: String?
            let ruleType: RuleListType
            let note: String?
        }
        guard let data = jsonString.data(using: .utf8),
              let items = try? JSONDecoder().decode([ImportItem].self, from: data) else {
            return 0
        }
        var count = 0
        for item in items where !item.targetValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            upsertRule(
                targetType: item.targetType,
                targetValue: item.targetValue,
                displayLabel: item.displayLabel ?? item.targetValue,
                ruleType: item.ruleType,
                note: item.note ?? "JSON 导入"
            )
            count += 1
        }
        return count
    }

    // MARK: - LLM Cache

    public func getLLMCache(trackKey: String) -> LLMCacheEntry? {
        queue.sync {
            guard let db else { return nil }
            let sql = "SELECT track_key, artist_name, is_ai, category, confidence, reason, model, created_at FROM llm_cache WHERE track_key = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, trackKey)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return LLMCacheEntry(
                trackKey: readText(stmt, 0) ?? trackKey,
                artistName: readText(stmt, 1) ?? "",
                isAI: sqlite3_column_int(stmt, 2) != 0,
                category: AIContentCategory(rawValue: readText(stmt, 3) ?? "") ?? .unknown,
                confidence: Int(sqlite3_column_int(stmt, 4)),
                reason: readText(stmt, 5) ?? "",
                model: readText(stmt, 6) ?? "",
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
            )
        }
    }

    public func saveLLMCache(_ entry: LLMCacheEntry) {
        queue.sync {
            guard let db else { return }
            let sql = """
            INSERT OR REPLACE INTO llm_cache (track_key, artist_name, is_ai, category, confidence, reason, model, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, entry.trackKey)
            bindText(stmt, 2, entry.artistName.lowercased())
            sqlite3_bind_int(stmt, 3, entry.isAI ? 1 : 0)
            bindText(stmt, 4, entry.category.rawValue)
            sqlite3_bind_int(stmt, 5, Int32(entry.confidence))
            bindText(stmt, 6, entry.reason)
            bindText(stmt, 7, entry.model)
            sqlite3_bind_double(stmt, 8, entry.createdAt.timeIntervalSince1970)
            sqlite3_step(stmt)
        }
    }

    public func countLLMAITracks(artistName: String, minConfidence: Int = 75) -> Int {
        let key = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return 0 }
        return queue.sync {
            guard let db else { return 0 }
            let sql = "SELECT COUNT(*) FROM llm_cache WHERE artist_name = ? AND is_ai = 1 AND confidence >= ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, key)
            sqlite3_bind_int(stmt, 2, Int32(minConfidence))
            return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
        }
    }

    public func fetchSkipEvents(limit: Int = 60) -> [PlayEvent] {
        queue.sync {
            guard let db else { return [] }
            let sql = """
            SELECT id, recommended_source, playback_source, track_id, playback_track_id,
                   track_name, artist_name, album_name, cover_url, duration_sec, listened_sec,
                   started_at, ended_at, outcome, liked, disliked, decision_score,
                   decision_source, content_category, skip_reasons, dedup_fingerprint
            FROM play_events
            WHERE outcome IN ('auto_skip_ai', 'manual_skip_ai')
            ORDER BY started_at DESC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))

            var events: [PlayEvent] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let recSrc = MusicSource(rawValue: readText(stmt, 1) ?? "") ?? .netease
                let playSrc = MusicSource(rawValue: readText(stmt, 2) ?? "") ?? recSrc
                let endedAt: Date? = sqlite3_column_type(stmt, 12) == SQLITE_NULL
                    ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))
                let reasonsStr = readText(stmt, 19) ?? "[]"
                let reasons = (try? JSONDecoder().decode([String].self, from: Data(reasonsStr.utf8))) ?? []

                events.append(PlayEvent(
                    id: sqlite3_column_int64(stmt, 0),
                    recommendedSource: recSrc,
                    playbackSource: playSrc,
                    trackId: readText(stmt, 3) ?? "",
                    playbackTrackId: readText(stmt, 4) ?? "",
                    trackName: readText(stmt, 5) ?? "",
                    artistName: readText(stmt, 6) ?? "",
                    albumName: readText(stmt, 7) ?? "",
                    coverURLString: readText(stmt, 8),
                    durationSec: Int(sqlite3_column_int(stmt, 9)),
                    listenedSec: Int(sqlite3_column_int(stmt, 10)),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
                    endedAt: endedAt,
                    outcome: PlayOutcome(rawValue: readText(stmt, 13) ?? "") ?? .autoSkipAI,
                    liked: sqlite3_column_int(stmt, 14) != 0,
                    disliked: sqlite3_column_int(stmt, 15) != 0,
                    decisionScore: Int(sqlite3_column_int(stmt, 16)),
                    decisionSource: DecisionSource(rawValue: readText(stmt, 17) ?? "") ?? .heuristic,
                    contentCategory: AIContentCategory(rawValue: readText(stmt, 18) ?? "") ?? .unknown,
                    skipReasons: reasons,
                    dedupFingerprint: readText(stmt, 20) ?? ""
                ))
            }
            return events
        }
    }

    public func fetchRules() -> [UserRule] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT id, target_type, target_value, display_label, rule_type, note, created_at FROM user_rules ORDER BY created_at DESC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [UserRule] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let tType = RuleTargetType(rawValue: readText(stmt, 1) ?? ""),
                      let rType = RuleListType(rawValue: readText(stmt, 4) ?? "") else { continue }
                out.append(UserRule(
                    id: sqlite3_column_int64(stmt, 0),
                    targetType: tType,
                    targetValue: readText(stmt, 2) ?? "",
                    displayLabel: readText(stmt, 3) ?? "",
                    ruleType: rType,
                    note: readText(stmt, 5) ?? "",
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
                ))
            }
            return out
        }
    }

    public func deleteRule(id: Int64) {
        queue.sync {
            guard let db else { return }
            let sql = "DELETE FROM user_rules WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    public func countLLMCache() -> Int {
        queue.sync {
            guard let db else { return 0 }
            let sql = "SELECT COUNT(*) FROM llm_cache;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
        }
    }

    public func clearLLMCache() {
        queue.sync {
            exec("DELETE FROM llm_cache;")
        }
    }

    // MARK: - Persistent Favorites Cache

    public func saveFavoritesSnapshot(_ snapshot: AggregatedFavorites) {
        guard let data = try? JSONEncoder().encode(snapshot),
              let json = String(data: data, encoding: .utf8) else { return }
        queue.sync {
            guard let db else { return }
            let sql = """
            INSERT OR REPLACE INTO favorites_cache (cache_key, payload, updated_at)
            VALUES ('all', ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, json)
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
            sqlite3_step(stmt)
        }
    }

    public func loadFavoritesSnapshot() -> (snapshot: AggregatedFavorites, updatedAt: Date)? {
        queue.sync {
            guard let db else { return nil }
            let sql = "SELECT payload, updated_at FROM favorites_cache WHERE cache_key = 'all';"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW,
                  let payload = readText(stmt, 0),
                  let data = payload.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(AggregatedFavorites.self, from: data) else {
                return nil
            }
            let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
            return (decoded, updatedAt)
        }
    }

    public func clearFavoritesSnapshot() {
        queue.sync {
            exec("DELETE FROM favorites_cache;")
        }
    }

    // MARK: - Helpers

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, SQLITE_TRANSIENT)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let value { bindText(stmt, idx, value) } else { sqlite3_bind_null(stmt, idx) }
    }

    private func readText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: cStr)
    }
}
