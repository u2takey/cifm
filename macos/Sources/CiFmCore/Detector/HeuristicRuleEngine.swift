import Foundation

public struct HeuristicRuleEngine: Sendable {
    public init() {}

    private static let explicitAIRegex: NSRegularExpression = {
        let pattern = #"(?i)(?:^|[\s\(\[（【\-_/·])(aigc|suno|udio|mureka|海绵音乐|天工音乐|网易天音|ai翻唱|ai演唱|ai生成|ai作曲|ai作词|ai歌手|ai版|ai音乐|ai\s*cover|虚拟歌手)(?:$|[\s\)\]）】\-_/·])|(?i)ai翻唱|ai生成|ai演唱|suno\s*ai|mureka"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    private static let explicitAICoverRegex: NSRegularExpression = {
        let pattern = #"(?i)(ai翻唱|ai\s*cover|ai演唱|翻唱|改编版|重新编曲版)"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    private static let coverVibeRegex: NSRegularExpression = {
        let pattern = #"[\(（](?:[^)）]{0,16}(?:氛围版|朋克[^)）]{0,6}版|后朋克[^)）]{0,8}版|吉他弹唱[^)）]{0,6}版|重新编曲版|烟嗓版|治愈版|深情版|伤感版|emo版|dj版|慢摇版|降调版|加速版|变速版|翻唱|女声版|男声版|民谣版|国风版|民族版|电子版|摇滚版|怀旧版|宿舍版|晚安版|微醺版|纯享版))[\)）]"#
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

    public func evaluate(track: Track, settings: AppSettings) -> SkipDecision {
        var score = 0
        var hits: [RuleHit] = []
        var coverEvidence = 0

        func addHit(_ id: String, _ label: String, _ delta: Int) {
            score += delta
            hits.append(RuleHit(ruleId: id, label: label, delta: delta))
        }

        let combinedMeta = "\(track.name) \(track.artist) \(track.album ?? "")"
        if matches(Self.explicitAIRegex, in: combinedMeta) {
            addHit("explicit_ai_keyword", "标题或歌手含 AI 标识", 75)
        }
        if matches(Self.explicitAICoverRegex, in: combinedMeta) {
            coverEvidence += 2
        }
        if matches(Self.coverVibeRegex, in: track.name) {
            addHit("ai_cover_vibe_suffix", "AI 风格翻唱/氛围版命名", 35)
            coverEvidence += 2
        }
        if matches(Self.aiSlopArtistRegex, in: track.artist) {
            addHit("ai_slop_artist", "疑似批量 AI 音乐账号", 40)
        }
        // Check extra metadata (lyricist / composer / label / publisher) when available
        if let extra = track.extra, !extra.isEmpty {
            let extraJoined = extra.values.joined(separator: " ")
            if matches(Self.aiLabelRegex, in: extraJoined) {
                addHit("ai_metadata_credit", "词曲或发行信息含 AI 工具标识", 65)
            }
        }
        // Very short or suspiciously uniform durations (e.g. Suno 2:00 / 4:00 exact) when combined with other signals
        if score > 0 && (track.durationSec == 120 || track.durationSec == 240) {
            addHit("exact_generator_duration", "时长符合常见 AI 生成器默认长度", 15)
        }

        let clampedScore = max(0, min(100, score))
        let category: AIContentCategory
        if clampedScore >= settings.heuristicVerifyThreshold {
            category = coverEvidence >= 2 ? .aiCover : .aiOriginal
        } else {
            category = .human
        }

        let reasons = hits.map(\.label)

        if clampedScore >= settings.heuristicSkipThreshold {
            let shouldSkip = settings.shouldSkip(category: category)
            return SkipDecision(
                trackKey: track.uniqueKey,
                action: shouldSkip ? .skip : .allow,
                score: clampedScore,
                category: category,
                allowedByPolicy: !shouldSkip,
                source: .heuristic,
                reasons: shouldSkip ? reasons : ["\(category.displayName)（已按策略放行）"] + reasons,
                hits: hits
            )
        }

        if clampedScore >= settings.heuristicVerifyThreshold {
            return SkipDecision(
                trackKey: track.uniqueKey,
                action: .needsVerification,
                score: clampedScore,
                category: category,
                source: .heuristic,
                reasons: reasons,
                hits: hits
            )
        }

        return SkipDecision(
            trackKey: track.uniqueKey,
            action: .allow,
            score: clampedScore,
            category: .human,
            source: .heuristic,
            reasons: reasons,
            hits: hits
        )
    }

    private func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}
