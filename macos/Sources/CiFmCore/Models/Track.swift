import Foundation

public struct Track: Codable, Equatable, Sendable, Identifiable {
    public let source: MusicSource
    public let id: String
    public let name: String
    public let artist: String
    public let artistId: String?
    public let album: String?
    public let durationSec: Int
    public let coverURLString: String?
    public let link: String?
    public let isVIP: Bool
    public let extra: [String: String]?

    enum CodingKeys: String, CodingKey {
        case source
        case id
        case name
        case artist
        case artistId = "artist_id"
        case album
        case durationSec = "duration_sec"
        case coverURLString = "cover_url"
        case link
        case isVIP = "is_vip"
        case extra
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.source = try c.decode(MusicSource.self, forKey: .source)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        self.artistId = try c.decodeIfPresent(String.self, forKey: .artistId)
        self.album = try c.decodeIfPresent(String.self, forKey: .album)
        self.durationSec = try c.decodeIfPresent(Int.self, forKey: .durationSec) ?? 0
        self.coverURLString = try c.decodeIfPresent(String.self, forKey: .coverURLString)
        self.link = try c.decodeIfPresent(String.self, forKey: .link)
        self.isVIP = try c.decodeIfPresent(Bool.self, forKey: .isVIP) ?? false
        self.extra = try c.decodeIfPresent([String: String].self, forKey: .extra)
    }

    public init(
        source: MusicSource,
        id: String,
        name: String,
        artist: String,
        artistId: String? = nil,
        album: String? = nil,
        durationSec: Int = 0,
        coverURLString: String? = nil,
        link: String? = nil,
        isVIP: Bool = false,
        extra: [String: String]? = nil
    ) {
        self.source = source
        self.id = id
        self.name = name
        self.artist = artist
        self.artistId = artistId
        self.album = album
        self.durationSec = durationSec
        self.coverURLString = coverURLString
        self.link = link
        self.isVIP = isVIP
        self.extra = extra
    }

    public var uniqueKey: String {
        "\(source.rawValue):\(id)"
    }

    public var coverURL: URL? {
        coverURLString.flatMap(URL.init(string:))
    }

    public var primaryArtistName: String {
        let separators = CharacterSet(charactersIn: ",、/&")
        let first = artist.components(separatedBy: separators).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return first.isEmpty ? artist : first
    }

    /// Normalized cross-platform fingerprint for deduplication across NetEase / QQ / Soda.
    public var dedupFingerprint: String {
        let normTitle = Self.normalizeText(name)
        let normArtist = Self.normalizeText(primaryArtistName)
        return "\(normTitle)|\(normArtist)"
    }

    private static func normalizeText(_ input: String) -> String {
        var s = input.lowercased()
        // Strip bracketed version annotations like (Live), （伴奏）, [feat. xxx]
        let patterns = [
            #"\([^)]*\)"#,
            #"（[^）]*）"#,
            #"\[[^\]]*\]"#,
            #"【[^】]*】"#
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p) {
                let range = NSRange(s.startIndex..., in: s)
                s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "")
            }
        }
        let allowed = CharacterSet.alphanumerics
        let scalars = s.unicodeScalars.filter { allowed.contains($0) || $0.value >= 0x4E00 }
        return String(String.UnicodeScalarView(scalars))
    }
}

public struct StreamInfo: Codable, Equatable, Sendable {
    public let source: MusicSource
    public let trackId: String
    public let url: String
    public let format: String?
    public let quality: String?
    public let bitrate: Int?
    public let durationSec: Double?
    public let isPreview: Bool
    public let needsDecrypt: Bool
    public let proxyAudioPath: String?

    enum CodingKeys: String, CodingKey {
        case source
        case trackId = "track_id"
        case url
        case format
        case quality
        case bitrate
        case durationSec = "duration_sec"
        case isPreview = "is_preview"
        case needsDecrypt = "needs_decrypt"
        case proxyAudioPath = "proxy_audio_path"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.source = try c.decode(MusicSource.self, forKey: .source)
        self.trackId = try c.decode(String.self, forKey: .trackId)
        self.url = try c.decode(String.self, forKey: .url)
        self.format = try c.decodeIfPresent(String.self, forKey: .format)
        self.quality = try c.decodeIfPresent(String.self, forKey: .quality)
        self.bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate)
        self.durationSec = try c.decodeIfPresent(Double.self, forKey: .durationSec)
        self.isPreview = try c.decodeIfPresent(Bool.self, forKey: .isPreview) ?? false
        self.needsDecrypt = try c.decodeIfPresent(Bool.self, forKey: .needsDecrypt) ?? false
        self.proxyAudioPath = try c.decodeIfPresent(String.self, forKey: .proxyAudioPath)
    }

    public func playableURL(sidecarBaseURL: URL) -> URL? {
        if needsDecrypt, let proxyPath = proxyAudioPath, !proxyPath.isEmpty {
            return URL(string: proxyPath, relativeTo: sidecarBaseURL)?.absoluteURL
        }
        return URL(string: url)
    }
}

/// A resolved item ready for playback, tracking both recommendation source and actual playback source.
public struct PlayableItem: Equatable, Sendable, Identifiable {
    public var id: String { "\(recommendedTrack.uniqueKey)->\(playbackTrack.uniqueKey)" }
    public let recommendedTrack: Track
    public let playbackTrack: Track
    public let streamInfo: StreamInfo
    public let playableURL: URL
    public let decision: SkipDecision

    public var isFallback: Bool {
        recommendedTrack.source != playbackTrack.source
    }

    public init(
        recommendedTrack: Track,
        playbackTrack: Track,
        streamInfo: StreamInfo,
        playableURL: URL,
        decision: SkipDecision
    ) {
        self.recommendedTrack = recommendedTrack
        self.playbackTrack = playbackTrack
        self.streamInfo = streamInfo
        self.playableURL = playableURL
        self.decision = decision
    }
}
