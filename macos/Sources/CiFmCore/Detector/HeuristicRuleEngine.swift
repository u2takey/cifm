import Foundation

public struct HeuristicRuleEngine: Sendable {
    public init() {}

    // Explicit AI original / generator identifiers
    private static let explicitAIRegex: NSRegularExpression = {
        let pattern = #"(?i)(?:^|[\s\(\[（【\-_/·])(aigc|suno|udio|mureka|海绵音乐|天工音乐|网易天音|ai翻唱|ai演唱|ai生成|ai作曲|ai作词|ai歌手|ai版|ai音乐|ai\s*cover|虚拟歌手)(?:$|[\s\)\]）】\-_/·])|(?i)ai翻唱|ai生成|ai演唱|suno\s*ai|mureka"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    // Explicit AI cover keywords
    private static let explicitAICoverRegex: NSRegularExpression = {
        let pattern = #"(?i)(ai翻唱|ai\s*cover|ai演唱|翻唱|改编版|重新编曲版|重编版)"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    // High-frequency AI slop / batch cover / vibe suffix templates seen in Qishui feed
    private static let coverVibeRegex: NSRegularExpression = {
        let pattern = #"[\(（](?:[^)）]{0,20}(?:氛围版|朋克[^)）]{0,8}版|后朋克[^)）]{0,10}版|吉他弹唱[^)）]{0,6}版|重新编曲版|重编版|烟嗓版|治愈版|深情版|伤感版|emo版|dj[^)）]{0,6}版|慢摇版|降调版|加速版|变速版|翻唱|女声版|男声版|萌娃版|民谣版|国风版|民族版|电子版|摇滚版|怀旧版|宿舍版|晚安版|微醺版|纯享版|安可[^)）]{0,8}版|演唱会[^)）]{0,8}版|对唱版))[\)）]"#
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    private static let aiSlopArtistRegex: NSRegularExpression = {
        let pattern = #"(?i)(ai音乐|ai歌手|suno|udio|mureka|音乐实验室|热歌工厂|bgm精选|助眠音乐馆|海绵音乐|天工ai|ai电台)"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    private static let aiLabelRegex: NSRegularExpression = {
        let pattern = #"(?i)(aigc|suno|udio|mureka|海绵|天工|昆仑万维|ai\s*studio|智能作曲)"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    private static let placeholderCredits: Set<String> = [
        "/", "-", "--", "—", "无", "暂无", "未知", "佚名", "unknown", "none", "n/a", "null"
    ]

    public func evaluate(track: Track, settings: AppSettings, now: Date = Date()) -> SkipDecision {
        var score = 0
        var hits: [RuleHit] = []
        var coverEvidence = 0

        func addHit(_ id: String, _ label: String, _ delta: Int) {
            score += delta
            hits.append(RuleHit(ruleId: id, label: label, delta: delta))
        }

        let extra = track.extra ?? [:]

        // 1. Explicit AI keywords in title / artist / album
        let combinedMeta = "\(track.name) \(track.artist) \(track.album ?? "")"
        if matches(Self.explicitAIRegex, in: combinedMeta) {
            addHit("explicit_ai_keyword", "标题或歌手含 AI 标识", 75)
        }
        if matches(Self.explicitAICoverRegex, in: combinedMeta) {
            coverEvidence += 2
        }

        // 2. Ingestion pipeline timestamp offset (`% 86400 == 2`) for recent releases (Qishui AI batch upload fingerprint)
        let nowTs = Int64(now.timeIntervalSince1970)
        let twoYearsSeconds: Int64 = 2 * 365 * 86400
        let releaseDate = extra["release_date"].flatMap(Int64.init)
        let isRecent2Years: Bool
        if let rel = releaseDate, rel > 0 {
            isRecent2Years = (nowTs - rel) <= twoYearsSeconds && rel <= (nowTs + 30 * 86400)
            let mod = ((rel % 86400) + 86400) % 86400
            if mod == 2 && isRecent2Years {
                addHit("channel_ts_offset", "疑似 AI 批量入库渠道特征", 30)
            }
        } else {
            isRecent2Years = false
        }

        // 3. Songwriter credits analysis (when platform provides song_maker_team, e.g. Qishui)
        let hasSongMakerTeam = extra["has_song_maker_team"] == "1"
        let rawComposers = (extra["composers"] ?? "").split(separator: "|").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let rawLyricists = (extra["lyricists"] ?? "").split(separator: "|").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        let validComposers = rawComposers.filter { !Self.placeholderCredits.contains($0.lowercased()) }
        let validLyricists = rawLyricists.filter { !Self.placeholderCredits.contains($0.lowercased()) }
        let hasPlaceholderLyricist = rawLyricists.contains { Self.placeholderCredits.contains($0.lowercased()) }
        let hasPlaceholderComposer = rawComposers.contains { Self.placeholderCredits.contains($0.lowercased()) }

        if hasSongMakerTeam {
            if rawComposers.isEmpty && rawLyricists.isEmpty {
                addHit("credits_empty", "词曲署名缺失", 30)
            } else if validComposers.isEmpty && validLyricists.isEmpty {
                addHit("credits_empty", "词曲署名缺失", 30)
            } else if hasPlaceholderLyricist || hasPlaceholderComposer {
                addHit("credits_placeholder", "词曲署名为占位符(\"/\")", 28)
                coverEvidence += 1
            }
        }

        // 4. Newly registered Soda artist ID + credit ownership + audition info analysis
        let primaryArtistId = track.artistId.flatMap(Int64.init) ?? 0
        let isSodaTrack = track.source == .soda
        let isNewArtistAccount = isSodaTrack && primaryArtistId >= 7_450_000_000_000_000_000
        let hasAuditionInfo = extra["has_audition_info"] == "1"
        let countCollected = extra["count_collected"].flatMap(Int.init) ?? 0
        let countComment = extra["count_comment"].flatMap(Int.init) ?? 0

        let artistNamesLower = Set(
            track.artist
                .components(separatedBy: CharacterSet(charactersIn: ",、/&"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let primaryArtistLower = track.primaryArtistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let allSelfCredited = !primaryArtistLower.isEmpty
            && !validComposers.isEmpty
            && !validLyricists.isEmpty
            && validComposers.allSatisfy { artistNamesLower.contains($0.lowercased()) }
            && validLyricists.allSatisfy { artistNamesLower.contains($0.lowercased()) }

        let creditsAreDifferentPeople = !validComposers.isEmpty
            && !validLyricists.isEmpty
            && validComposers.allSatisfy { !artistNamesLower.contains($0.lowercased()) }
            && validLyricists.allSatisfy { !artistNamesLower.contains($0.lowercased()) }

        if isNewArtistAccount && allSelfCredited && !hasAuditionInfo && isRecent2Years {
            addHit("new_self_credited_artist", "新注册单人全包账号且无官方试听片段", 25)
        } else if isNewArtistAccount && !hasAuditionInfo && isRecent2Years && countComment < 40 {
            addHit("new_artist_no_audition", "近期新注册账号且无官方试听片段", 18)
        }

        if isNewArtistAccount && !hasAuditionInfo && creditsAreDifferentPeople {
            coverEvidence += 1
        }

        // 5. AI-style cover / vibe template suffix
        if matches(Self.coverVibeRegex, in: track.name) {
            addHit("ai_cover_vibe_suffix", "AI 风格翻唱/氛围版命名", 35)
            coverEvidence += 2
        }

        // 6. Qishui `sim_id` similarity cluster age gap (strong hidden cover/remix fingerprint)
        if isSodaTrack, let tid = Int64(track.id), let simId = extra["sim_id"].flatMap(Int64.init), simId > 0 {
            let gap = Double(tid - simId) / 1e15
            if gap >= 10.0 {
                coverEvidence += 2
            }
        }

        // 7. Abnormal engagement signal (high push/collect, very low organic discussion on recent song)
        let sixMonthsSeconds: Int64 = 180 * 86400
        if isSodaTrack,
           let rel = releaseDate, rel > 0, (nowTs - rel) <= sixMonthsSeconds,
           !hasAuditionInfo,
           countCollected >= 500,
           countComment <= 35 {
            addHit("abnormal_engagement", "新歌高收藏低评论互动异常", 15)
        }

        // 8. Suspicious artist name / metadata credits / generator duration
        if matches(Self.aiSlopArtistRegex, in: track.artist) {
            addHit("ai_slop_artist", "疑似批量 AI 音乐账号", 40)
        }
        if !extra.isEmpty {
            let extraJoined = extra.values.joined(separator: " ")
            if matches(Self.aiLabelRegex, in: extraJoined) {
                addHit("ai_metadata_credit", "词曲或发行信息含 AI 工具标识", 65)
            }
        }
        if score > 0 && (track.durationSec == 120 || track.durationSec == 240) {
            addHit("exact_generator_duration", "时长符合常见 AI 生成器默认长度", 15)
        }

        // 9. Protective negative signals (real/established human catalog)
        if let rel = releaseDate, rel > 0 {
            let releaseYear = Calendar.current.component(.year, from: Date(timeIntervalSince1970: TimeInterval(rel)))
            if releaseYear <= 2022 {
                addHit("classic_release_year", "2022 年前发行曲目", -45)
            }
        }
        if isSodaTrack && primaryArtistId > 0 && primaryArtistId < 7_000_000_000_000_000_000 {
            addHit("legacy_artist_id", "老牌认证艺人账号", -25)
        }
        if isSodaTrack && hasAuditionInfo && creditsAreDifferentPeople && countCollected >= 30_000 {
            addHit("established_catalog", "完整词曲与高热度版权曲目", -35)
        }

        let clampedScore = max(0, min(100, score))
        let isLikelyCover = coverEvidence >= 2
        let category: AIContentCategory
        if clampedScore >= settings.heuristicVerifyThreshold {
            category = isLikelyCover ? .aiCover : .aiOriginal
        } else {
            category = .human
        }

        var positiveReasons = hits
            .filter { $0.delta > 0 }
            .sorted { $0.delta > $1.delta }
            .map(\.label)

        if clampedScore >= settings.heuristicSkipThreshold {
            let shouldSkip = settings.shouldSkip(category: category)
            if !shouldSkip {
                positiveReasons.insert("\(category.displayName)（已按策略放行）", at: 0)
            }
            return SkipDecision(
                trackKey: track.uniqueKey,
                action: shouldSkip ? .skip : .allow,
                score: clampedScore,
                category: category,
                allowedByPolicy: !shouldSkip,
                source: .heuristic,
                reasons: positiveReasons,
                hits: hits
            )
        }

        if clampedScore >= settings.heuristicVerifyThreshold {
            if isLikelyCover && !settings.skipAICover && coverEvidence >= 3 {
                positiveReasons.insert("疑似 AI 翻唱（已按策略放行）", at: 0)
                return SkipDecision(
                    trackKey: track.uniqueKey,
                    action: .allow,
                    score: clampedScore,
                    category: category,
                    allowedByPolicy: true,
                    source: .heuristic,
                    reasons: positiveReasons,
                    hits: hits
                )
            }
            if !settings.skipAIOriginal && !settings.skipAICover {
                return SkipDecision(
                    trackKey: track.uniqueKey,
                    action: .allow,
                    score: clampedScore,
                    category: category,
                    allowedByPolicy: true,
                    source: .heuristic,
                    reasons: positiveReasons,
                    hits: hits
                )
            }
            return SkipDecision(
                trackKey: track.uniqueKey,
                action: .needsVerification,
                score: clampedScore,
                category: category,
                source: .heuristic,
                reasons: positiveReasons,
                hits: hits
            )
        }

        return SkipDecision(
            trackKey: track.uniqueKey,
            action: .allow,
            score: clampedScore,
            category: .human,
            source: .heuristic,
            reasons: positiveReasons,
            hits: hits
        )
    }

    private func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}
