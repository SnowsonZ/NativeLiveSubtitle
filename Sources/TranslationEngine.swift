import Foundation

struct LLMTranslationConfig: Sendable, Equatable {
    let baseURL: String
    let model: String
    let apiKey: String
}

/// Lightweight, HTTP/2 keep-alive OpenAI-compatible translator with rolling 2-sentence context.
/// Works seamlessly with local llama-server / Ollama / MLX-LM and cloud APIs (Gemini Flash-Lite, DeepSeek, OpenAI).
actor OpenAICompatibleTranslator {
    private let session: URLSession
    private var recentHistory: [(source: String, target: String)] = []
    private let maxHistoryCount = 2

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 6.0
        cfg.timeoutIntervalForResource = 8.0
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    func resetContext() {
        recentHistory.removeAll()
    }

    func translate(
        text: String,
        sourceLang: AppLanguage,
        targetLang: AppLanguage,
        config: LLMTranslationConfig,
        recordHistory: Bool
    ) async throws -> (text: String, latencyMs: Double) {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return ("", 0) }

        var trimmedBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !trimmedBase.contains("://") {
            let isLocal = trimmedBase.hasPrefix("localhost") || trimmedBase.hasPrefix("127.") || trimmedBase.hasPrefix("0.0.0.0")
            trimmedBase = (isLocal ? "http" : "https") + "://" + trimmedBase
        }
        let endpointStr = trimmedBase.hasSuffix("/chat/completions") ? trimmedBase : "\(trimmedBase)/chat/completions"
        guard let url = URL(string: endpointStr) else {
            throw NSError(domain: "LLMTranslator", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的 API 地址：\(endpointStr)"])
        }

        let modelName = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelName.isEmpty else {
            throw NSError(domain: "LLMTranslator", code: -2, userInfo: [NSLocalizedDescriptionKey: "请填写模型名称"])
        }

        var systemPrompt = """
        You are a real-time live subtitle translator translating from \(sourceLang.englishPromptName) to natural, idiomatic \(targetLang.englishPromptName).
        Rules:
        - Output ONLY the translated subtitle line, with zero explanations, notes, quotes, or markdown.
        - Keep phrasing concise, conversational, and faithful to the speaker's tone.
        - Preserve proper nouns and technical terms naturally.
        """

        if !recentHistory.isEmpty {
            let ctxLines = recentHistory.map { "Prev: \($0.source) => \($0.target)" }.joined(separator: "\n")
            systemPrompt += "\nRecent subtitle context for pronoun/term consistency:\n\(ctxLines)"
        }

        var payload: [String: Any] = [
            "model": modelName,
            "temperature": 0.1,
            "max_tokens": 180,
            "stream": false,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": cleanText]
            ]
        ]

        // Disable thinking tokens on Qwen3 / Ollama models if supported so latency stays low
        if modelName.lowercased().contains("qwen3") {
            payload["think"] = false
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let t0 = CFAbsoluteTimeGetCurrent()
        let (data, response) = try await session.data(for: req)
        let latencyMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "LLMTranslator", code: -3, userInfo: [NSLocalizedDescriptionKey: "未收到有效 HTTP 响应"])
        }
        guard (200...299).contains(http.statusCode) else {
            let bodySnippet = String(data: data.prefix(240), encoding: .utf8) ?? ""
            throw NSError(domain: "LLMTranslator", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "API 返回 HTTP \(http.statusCode)：\(bodySnippet)"
            ])
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw NSError(domain: "LLMTranslator", code: -4, userInfo: [NSLocalizedDescriptionKey: "无法解析模型返回结果"])
        }

        let cleanedOutput = Self.stripThinkingAndQuotes(content)
        if recordHistory && !cleanedOutput.isEmpty {
            recentHistory.append((cleanText, cleanedOutput))
            if recentHistory.count > maxHistoryCount {
                recentHistory.removeFirst()
            }
        }
        return (cleanedOutput, latencyMs)
    }

    private static func stripThinkingAndQuotes(_ raw: String) -> String {
        var s = raw
        // Strip <think>...</think> blocks if a reasoning model emits them
        if let start = s.range(of: "<think>"), let end = s.range(of: "</think>") {
            if start.lowerBound < end.upperBound {
                s.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("“") && s.hasSuffix("”")) {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }
}
