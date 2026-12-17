import Foundation

public struct LLMVerificationResult: Sendable {
    public let isAI: Bool
    public let category: AIContentCategory
    public let confidence: Int
    public let reason: String
}

public struct LLMVerifier: Sendable {
    public init() {}

    public func verify(
        track: Track,
        heuristicDecision: SkipDecision,
        settings: AppSettings
    ) async throws -> LLMVerificationResult {
        let base = settings.llmBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw URLError(.badURL)
        }

        let prompt = """
        判断以下音乐是否为 AI 生成歌曲（如 Suno/Udio 原创或 AI 翻唱/批量氛围版）。只返回严格 JSON：
        {"is_ai": true/false, "category": "human"|"ai_original"|"ai_cover", "confidence": 0-100, "reason": "不超过20字理由"}

        平台: \(track.source.displayName)
        歌名: \(track.name)
        歌手: \(track.artist)
        专辑: \(track.album ?? "未知")
        时长: \(track.durationSec)秒
        本地规则命中: \(heuristicDecision.reasons.joined(separator: "、"))
        """

        let body: [String: Any] = [
            "model": settings.llmModel,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": "你是音乐元数据审核助手，严格输出 JSON，不输出多余解释。"],
                ["role": "user", "content": prompt]
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(settings.llmAPIKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        struct ChatResp: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String }
                let message: Message
            }
            let choices: [Choice]
        }
        let chat = try JSONDecoder().decode(ChatResp.self, from: data)
        let content = chat.choices.first?.message.content ?? ""
        let jsonText = Self.extractJSON(from: content)

        struct Parsed: Decodable {
            let is_ai: Bool
            let category: String?
            let confidence: Int
            let reason: String?
        }
        let parsed = try JSONDecoder().decode(Parsed.self, from: Data(jsonText.utf8))
        let cat = AIContentCategory(rawValue: parsed.category ?? "") ?? (parsed.is_ai ? .aiOriginal : .human)
        return LLMVerificationResult(
            isAI: parsed.is_ai,
            category: cat,
            confidence: max(0, min(100, parsed.confidence)),
            reason: parsed.reason ?? ""
        )
    }

    public func testConnection(settings: AppSettings) async throws -> String {
        let base = settings.llmBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw URLError(.badURL)
        }
        let body: [String: Any] = [
            "model": settings.llmModel,
            "max_tokens": 16,
            "messages": [
                ["role": "user", "content": "回复OK"]
            ]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !settings.llmAPIKey.isEmpty {
            req.setValue("Bearer \(settings.llmAPIKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "LLMVerifier", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode): \(msg.prefix(120))"])
        }
        return "连接成功（模型：\(settings.llmModel)）"
    }

    private static func extractJSON(from raw: String) -> String {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}") else { return raw }
        return String(raw[start...end])
    }
}
