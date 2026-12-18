import XCTest
@testable import CiFmCore

final class CiFmCoreTests: XCTestCase {
    func testDedupFingerprintNormalizesAcrossPlatforms() {
        let qq = Track(source: .qq, id: "001", name: "晴天 (Live)", artist: "周杰伦", durationSec: 269)
        let netease = Track(source: .netease, id: "186016", name: "晴天", artist: "周杰伦 / Jay Chou", durationSec: 270)
        XCTAssertEqual(qq.dedupFingerprint, netease.dedupFingerprint)
    }

    func testHeuristicDetectsExplicitAITrack() {
        let engine = HeuristicRuleEngine()
        let track = Track(source: .soda, id: "999", name: "晚风告白 (AI翻唱 氛围版)", artist: "Suno音乐实验室", durationSec: 120)
        let decision = engine.evaluate(track: track, settings: .default)
        XCTAssertEqual(decision.action, .skip)
        XCTAssertEqual(decision.category, .aiCover)
    }

    func testDualSourceStatsAttribution() {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("cifm-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let db = HistoryDatabase(databaseURL: tmpURL)
        let recTrack = Track(source: .qq, id: "qq1", name: "晴天", artist: "周杰伦", durationSec: 269)
        let playTrack = Track(source: .netease, id: "ne1", name: "晴天", artist: "周杰伦", durationSec: 269)
        let decision = SkipDecision(trackKey: recTrack.uniqueKey, action: .allow, score: 0, category: .human, source: .heuristic, reasons: [])

        let eventId = db.insertPlayEvent(recommendedTrack: recTrack, playbackTrack: playTrack, outcome: .playing, decision: decision)
        db.updateFeedback(eventId: eventId, liked: true)
        db.finishPlayEvent(id: eventId, outcome: .completed, listenedSec: 269)

        let events = db.fetchRecentEvents(limit: 5)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].recommendedSource, .qq)
        XCTAssertEqual(events[0].playbackSource, .netease)
        XCTAssertTrue(events[0].liked)

        let stats = db.fetchSourceStats(days: 14)
        let qqStat = stats.first(where: { $0.source == .qq })
        XCTAssertEqual(qqStat?.totalTracks, 1)
        XCTAssertEqual(qqStat?.completedCount, 1)
        XCTAssertEqual(qqStat?.likedCount, 1)
    }

    func testSodaLocalCookieReaderReadsRealOrMissingCleanly() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent-\(UUID().uuidString)")
        XCTAssertThrowsError(try SodaLocalCookieReader.readCookieHeader(from: missing))
    }

    func testSidecarPathSegmentEncodingAvoidsSlashAndDoubleEncoding() {
        let encoded = SidecarClient.encodePathSegment("a/b+c?d#e%20f")
        XCTAssertFalse(encoded.contains("/"))
        XCTAssertFalse(encoded.contains("?"))
        XCTAssertFalse(encoded.contains("#"))
        XCTAssertTrue(encoded.contains("%2F"))
        XCTAssertTrue(encoded.contains("%2520"))
    }

    func testLyricsParserParsesTimestampsAndActiveLine() {
        let raw = """
        [00:01.50]第一句歌词
        [00:05.00][00:10.00]副歌重复
        """
        let lines = LyricsParser.parse(raw)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].text, "第一句歌词")
        XCTAssertEqual(lines[1].timeSec, 5.0, accuracy: 0.01)
        XCTAssertEqual(lines[2].timeSec, 10.0, accuracy: 0.01)
        XCTAssertEqual(LyricsParser.activeIndex(in: lines, at: 6.0), 1)
    }

    func testLyricsParserParsesVerbatimLRCWithTrailingTimestamps() {
        let raw = """
        [ti:茫]
        [ar:李润祺]
        [00:15.100]风[00:15.400]吹[00:15.700]过[00:16.200]
        [01:04.120]怎[01:04.400]么[01:04.680]还[01:05.000]不[01:05.320]清[01:05.600]醒[01:06.100]
        [02:10.00]<02:10.20>最后一<02:11.00>句
        """
        let lines = LyricsParser.parse(raw)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].text, "风吹过")
        XCTAssertEqual(lines[0].timeSec, 15.1, accuracy: 0.01)
        XCTAssertEqual(lines[1].text, "怎么还不清醒")
        XCTAssertEqual(lines[1].timeSec, 64.12, accuracy: 0.01)
        XCTAssertEqual(lines[2].text, "最后一句")
        XCTAssertEqual(LyricsParser.activeIndex(in: lines, at: 64.5), 1)
    }

    func testCircuitBreakerTripsAndResets() {
        let cb = CircuitBreaker()
        XCTAssertFalse(cb.isTripped)
        XCTAssertFalse(cb.recordSkip(maxConsecutive: 3))
        XCTAssertFalse(cb.recordSkip(maxConsecutive: 3))
        XCTAssertTrue(cb.recordSkip(maxConsecutive: 3))
        XCTAssertTrue(cb.isTripped)
        cb.recordHumanTrack()
        XCTAssertFalse(cb.isTripped)
    }

    func testFetchSkipEventsQueriesDirectlyBeyondRecentHumanEvents() {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("cifm-skip-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let db = HistoryDatabase(databaseURL: tmpURL)
        let aiTrack = Track(source: .soda, id: "ai1", name: "AI Song", artist: "SunoBot", durationSec: 120)
        let aiDecision = SkipDecision(trackKey: aiTrack.uniqueKey, action: .skip, score: 90, category: .aiOriginal, source: .heuristic, reasons: ["AI"])
        db.insertPlayEvent(recommendedTrack: aiTrack, playbackTrack: aiTrack, outcome: .autoSkipAI, decision: aiDecision)

        let humanTrack = Track(source: .netease, id: "h1", name: "Human Song", artist: "Singer", durationSec: 200)
        let humanDecision = SkipDecision(trackKey: humanTrack.uniqueKey, action: .allow, score: 0, category: .human, source: .heuristic, reasons: [])
        for _ in 0..<200 {
            db.insertPlayEvent(recommendedTrack: humanTrack, playbackTrack: humanTrack, outcome: .completed, decision: humanDecision)
        }

        let skips = db.fetchSkipEvents(limit: 10)
        XCTAssertEqual(skips.count, 1)
        XCTAssertEqual(skips[0].trackId, "ai1")
    }

    func testDetectionPipelineWhitelistOverridesBlacklistAndRespectsConfidenceThreshold() async {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("cifm-pipeline-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let db = HistoryDatabase(databaseURL: tmpURL)
        let pipeline = DetectionPipeline(database: db)

        // Artist with 2 cached AI tracks at confidence 80
        db.saveLLMCache(LLMCacheEntry(trackKey: "soda:1", artistName: "GreyArtist", isAI: true, category: .aiOriginal, confidence: 80, reason: "ai", model: "test"))
        db.saveLLMCache(LLMCacheEntry(trackKey: "soda:2", artistName: "GreyArtist", isAI: true, category: .aiOriginal, confidence: 80, reason: "ai", model: "test"))

        let greyTrack = Track(source: .soda, id: "3", name: "夜曲 (氛围版)", artist: "GreyArtist", durationSec: 180)

        var strictSettings = AppSettings.default
        strictSettings.llmConfidenceThreshold = 90
        let dStrict = await pipeline.evaluateFast(track: greyTrack, settings: strictSettings)
        XCTAssertEqual(dStrict.action, .needsVerification)

        await pipeline.invalidateCache()
        var normalSettings = AppSettings.default
        normalSettings.llmConfidenceThreshold = 75
        let dNormal = await pipeline.evaluateFast(track: greyTrack, settings: normalSettings)
        XCTAssertEqual(dNormal.action, .skip)
        XCTAssertEqual(dNormal.source, .artistCache)

        // Whitelist overrides everything
        db.upsertRule(targetType: .artist, targetValue: "GreyArtist", displayLabel: "GreyArtist", ruleType: .whitelist)
        let dWhitelist = await pipeline.evaluateFast(track: greyTrack, settings: normalSettings)
        XCTAssertEqual(dWhitelist.action, .allow)
        XCTAssertEqual(dWhitelist.source, .whitelist)
    }
}
