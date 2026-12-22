import Foundation

public struct ProviderStatus: Codable, Equatable, Sendable, Identifiable {
    public var id: MusicSource { source }
    public let source: MusicSource
    public let loggedIn: Bool
    public let isVIP: Bool
    public let qrLoginSupport: Bool
    public let signerReady: Bool?
    public let detail: String?

    enum CodingKeys: String, CodingKey {
        case source
        case loggedIn = "logged_in"
        case isVIP = "is_vip"
        case qrLoginSupport = "qr_login_support"
        case signerReady = "signer_ready"
        case detail
    }
}

public struct QRLoginSession: Codable, Equatable, Sendable {
    public let source: MusicSource
    public let loginType: String?
    public let key: String
    public let qrURL: String?
    public let qrImage: String?

    enum CodingKeys: String, CodingKey {
        case source
        case loginType = "login_type"
        case key
        case qrURL = "qr_url"
        case qrImage = "qr_image"
    }
}

public struct QRLoginResult: Codable, Equatable, Sendable {
    public let status: String
    public let message: String?
}

public struct AggregatedFavorites: Codable, Equatable, Sendable {
    public let total: Int
    public let counts: [String: Int]
    public let errors: [String: String]
    public let tracks: [Track]

    public init(total: Int = 0, counts: [String: Int] = [:], errors: [String: String] = [:], tracks: [Track] = []) {
        self.total = total
        self.counts = counts
        self.errors = errors
        self.tracks = tracks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        self.counts = try c.decodeIfPresent([String: Int].self, forKey: .counts) ?? [:]
        self.errors = try c.decodeIfPresent([String: String].self, forKey: .errors) ?? [:]
        self.tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
    }
}

public enum SidecarError: Error, LocalizedError {
    case invalidURL
    case httpError(Int, String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Sidecar URL 无效"
        case .httpError(let code, let msg): return "Sidecar 错误 (\(code)): \(msg)"
        case .decodingError(let msg): return "Sidecar 响应解析失败: \(msg)"
        }
    }
}

public actor SidecarClient {
    private var baseURL: URL
    private let session: URLSession

    public init(baseURLString: String = "http://127.0.0.1:18321") {
        self.baseURL = URL(string: baseURLString) ?? URL(string: "http://127.0.0.1:18321")!
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config)
    }

    public func updateBaseURL(_ urlString: String) {
        if let url = URL(string: urlString) {
            self.baseURL = url
        }
    }

    public func currentBaseURL() -> URL {
        baseURL
    }

    public func health() async -> Bool {
        guard let url = URL(string: "/health", relativeTo: baseURL) else { return false }
        do {
            let (_, resp) = try await session.data(from: url)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func fetchStatuses() async throws -> [ProviderStatus] {
        struct Resp: Decodable { let providers: [ProviderStatus] }
        let res: Resp = try await request(method: "GET", path: "/api/v1/providers/status")
        return res.providers
    }

    public func setCookie(source: MusicSource, cookie: String) async throws -> ProviderStatus {
        struct Body: Encodable { let cookie: String }
        struct Resp: Decodable { let status: ProviderStatus }
        let res: Resp = try await request(
            method: "POST",
            path: "/api/v1/providers/\(source.rawValue)/cookie",
            body: Body(cookie: cookie)
        )
        return res.status
    }

    public func createQRLogin(source: MusicSource, loginType: String? = nil) async throws -> QRLoginSession {
        var query: [URLQueryItem] = []
        if let loginType, !loginType.isEmpty {
            query.append(URLQueryItem(name: "type", value: loginType))
        }
        return try await request(
            method: "POST",
            path: "/api/v1/providers/\(source.rawValue)/login/qr",
            query: query
        )
    }

    public func checkQRLogin(source: MusicSource, key: String, loginType: String? = nil) async throws -> QRLoginResult {
        var query: [URLQueryItem] = []
        if let loginType, !loginType.isEmpty {
            query.append(URLQueryItem(name: "type", value: loginType))
        }
        let escapedKey = Self.encodePathSegment(key)
        return try await request(
            method: "GET",
            path: "/api/v1/providers/\(source.rawValue)/login/qr/\(escapedKey)",
            query: query
        )
    }

    public func fetchFeed(source: MusicSource, mode: String? = nil, limit: Int = 15) async throws -> [Track] {
        struct Resp: Decodable { let tracks: [Track] }
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let mode, !mode.isEmpty {
            query.append(URLQueryItem(name: "mode", value: mode))
        }
        let res: Resp = try await request(
            method: "GET",
            path: "/api/v1/providers/\(source.rawValue)/feed",
            query: query
        )
        return res.tracks
    }

    public func fetchAggregatedFavorites(sources: [MusicSource]? = nil, refresh: Bool = false) async throws -> AggregatedFavorites {
        var query: [URLQueryItem] = []
        if let sources, !sources.isEmpty {
            query.append(URLQueryItem(name: "sources", value: sources.map(\.rawValue).joined(separator: ",")))
        }
        if refresh {
            query.append(URLQueryItem(name: "refresh", value: "1"))
        }
        return try await request(
            method: "GET",
            path: "/api/v1/favorites",
            query: query
        )
    }

    public func getStream(source: MusicSource, trackId: String, quality: String? = nil) async throws -> StreamInfo {
        var query: [URLQueryItem] = []
        if let quality, !quality.isEmpty {
            query.append(URLQueryItem(name: "quality", value: quality))
        }
        let escapedID = Self.encodePathSegment(trackId)
        return try await request(
            method: "GET",
            path: "/api/v1/providers/\(source.rawValue)/stream/\(escapedID)",
            query: query
        )
    }

    public func getLyrics(source: MusicSource, trackId: String) async throws -> String {
        struct Resp: Decodable { let lyrics: String? }
        let escapedID = Self.encodePathSegment(trackId)
        let res: Resp = try await request(
            method: "GET",
            path: "/api/v1/providers/\(source.rawValue)/lyrics/\(escapedID)"
        )
        return res.lyrics ?? ""
    }

    public func sendFeedback(source: MusicSource, trackId: String, action: FeedbackAction) async throws {
        struct Body: Encodable {
            let track_id: String
            let action: FeedbackAction
        }
        struct Resp: Decodable { let ok: Bool }
        let _: Resp = try await request(
            method: "POST",
            path: "/api/v1/providers/\(source.rawValue)/feedback",
            body: Body(track_id: trackId, action: action)
        )
    }

    public func scrobble(source: MusicSource, trackId: String, playedSec: Int) async throws {
        struct Body: Encodable {
            let track_id: String
            let played_sec: Int
        }
        struct Resp: Decodable { let ok: Bool }
        let _: Resp = try await request(
            method: "POST",
            path: "/api/v1/providers/\(source.rawValue)/scrobble",
            body: Body(track_id: trackId, played_sec: playedSec)
        )
    }

    public func search(source: MusicSource, keyword: String, limit: Int = 5) async throws -> [Track] {
        struct Resp: Decodable { let tracks: [Track] }
        let query = [
            URLQueryItem(name: "q", value: keyword),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        let res: Resp = try await request(
            method: "GET",
            path: "/api/v1/providers/\(source.rawValue)/search",
            query: query
        )
        return res.tracks
    }

    private func request<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = []
    ) async throws -> T {
        try await performRequest(method: method, path: path, query: query, bodyData: nil)
    }

    private func request<T: Decodable, B: Encodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: B
    ) async throws -> T {
        let data = try JSONEncoder().encode(body)
        return try await performRequest(method: method, path: path, query: query, bodyData: data)
    }

    private func performRequest<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem],
        bodyData: Data?
    ) async throws -> T {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw SidecarError.invalidURL
        }
        // Use percentEncodedPath directly because callers encode dynamic segments via encodePathSegment.
        comps.percentEncodedPath = path
        if !query.isEmpty {
            comps.queryItems = query
        }
        guard let url = comps.url else {
            throw SidecarError.invalidURL
        }

        var req = URLRequest(url: url)
        req.httpMethod = method
        if let bodyData {
            req.httpBody = bodyData
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let errMsg = Self.extractError(from: data) ?? String(data: data, encoding: .utf8) ?? "HTTP \(status)"
            throw SidecarError.httpError(status, errMsg)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SidecarError.decodingError(error.localizedDescription)
        }
    }

    private static let pathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#%")
        return set
    }()

    static func encodePathSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? segment
    }

    private static func extractError(from data: Data) -> String? {
        struct ErrResp: Decodable { let error: String? }
        return (try? JSONDecoder().decode(ErrResp.self, from: data))?.error
    }
}
