import Foundation

struct LLMTranslationConfig: Sendable, Equatable {
    let endpoint: URL
    let model: String
    let apiKey: String

    static func endpoint(for baseURL: String) -> URL? {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return nil }

        let hasScheme = base.contains("://")
        guard var components = URLComponents(string: hasScheme ? base : "https://\(base)"),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }

        let isLoopback = Self.isLoopbackHost(host)
        let scheme = hasScheme ? components.scheme?.lowercased() : (isLoopback ? "http" : "https")
        guard scheme == "https" || (scheme == "http" && isLoopback) else { return nil }

        components.scheme = scheme
        components.host = host
        if (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80) {
            components.port = nil
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path.hasSuffix("/chat/completions") ? path : path + "/chat/completions"
        return components.url
    }

    var isLocalEndpoint: Bool {
        guard let host = endpoint.host?.lowercased() else { return false }
        return Self.isLoopbackHost(host)
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        if host == "localhost" || host == "[::1]" || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }
}

private final class TranslationSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Lightweight, HTTP/2 keep-alive OpenAI-compatible translator with rolling 3-sentence context.
/// Works seamlessly with local llama-server / Ollama / MLX-LM and cloud APIs (Gemini Flash-Lite, DeepSeek, OpenAI).
actor OpenAICompatibleTranslator {
    private struct HistoryScope: Equatable {
        let endpoint: URL
        let contextID: UUID
    }

    private struct HistoryEntry {
        let seq: UInt64
        let source: String
        let target: String
    }

    private let session: URLSession
    private var historyScope: HistoryScope?
    private var recentHistory: [HistoryEntry] = []
    private var nextHistorySeq: UInt64 = 0
    private let maxHistoryCount = 3

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.0
        cfg.timeoutIntervalForResource = 8.0
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg, delegate: TranslationSessionDelegate(), delegateQueue: nil)
    }

    private func prepareRequest(
        cleanText: String,
        sourceLang: AppLanguage,
        targetLang: AppLanguage,
        config: LLMTranslationConfig,
        contextID: UUID?,
        stream: Bool
    ) throws -> (request: URLRequest, scope: HistoryScope?, seq: UInt64) {
        let modelName = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelName.isEmpty else {
            throw NSError(domain: "LLMTranslator", code: -2, userInfo: [NSLocalizedDescriptionKey: "请填写模型名称"])
        }

        let scope = contextID.map { HistoryScope(endpoint: config.endpoint, contextID: $0) }
        if let scope, scope != historyScope {
            historyScope = scope
            recentHistory.removeAll()
            nextHistorySeq = 0
        }
        nextHistorySeq &+= 1
        let seq = nextHistorySeq

        let history: [(source: String, target: String)] = (scope != nil) ? recentHistory.map { (source: $0.source, target: $0.target) } : []
        let lowerModel = modelName.lowercased()
        let isHYMT = lowerModel.contains("hy-mt") || lowerModel.contains("hunyuan")
        let isTranslateGemma = lowerModel.contains("translategemma")

        let messages: [[String: String]]
        if isHYMT {
            messages = Self.buildHYMTMessages(
                text: cleanText,
                sourceLang: sourceLang,
                targetLang: targetLang,
                history: history
            )
        } else if isTranslateGemma {
            messages = Self.buildTranslateGemmaMessages(
                text: cleanText,
                targetLang: targetLang,
                history: history
            )
        } else {
            // Keep system prompt 100% static so local servers (llama-server / Ollama / MLX)
            // can reuse the KV cache prefix across every subtitle turn.
            let staticSystemPrompt = """
            You are a real-time live subtitle translator translating from \(sourceLang.englishPromptName) to natural, idiomatic \(targetLang.englishPromptName).
            Rules:
            - Output ONLY the translated subtitle line, with zero explanations, notes, quotes, or markdown.
            - Keep phrasing concise, conversational, and faithful to the speaker's tone.
            - Maintain consistent terminology and pronouns with prior turns.
            """
            var built: [[String: String]] = [["role": "system", "content": staticSystemPrompt]]
            for turn in history {
                built.append(["role": "user", "content": turn.source])
                built.append(["role": "assistant", "content": turn.target])
            }
            built.append(["role": "user", "content": cleanText])
            messages = built
        }

        var payload: [String: Any] = [
            "model": modelName,
            "temperature": 0.1,
            "max_tokens": 128,
            "stream": stream,
            "messages": messages
        ]

        if isHYMT {
            payload["top_p"] = 0.6
        }
        // Only send llama.cpp-specific flags and single-line stop token to local loopback servers
        if config.isLocalEndpoint {
            payload["cache_prompt"] = true
            payload["stop"] = ["\n"]
        }
        // Disable thinking tokens on Qwen3 / Ollama models if supported so latency stays low
        if lowerModel.contains("qwen3") {
            payload["think"] = false
        }

        var req = URLRequest(url: config.endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream {
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return (req, scope, seq)
    }

    private func recordHistoryEntry(seq: UInt64, scope: HistoryScope?, source: String, target: String) {
        guard let scope, scope == historyScope, !target.isEmpty else { return }
        recentHistory.append(HistoryEntry(seq: seq, source: source, target: target))
        recentHistory.sort { $0.seq < $1.seq }
        if recentHistory.count > maxHistoryCount {
            recentHistory.removeFirst(recentHistory.count - maxHistoryCount)
        }
    }

    func translate(
        text: String,
        sourceLang: AppLanguage,
        targetLang: AppLanguage,
        config: LLMTranslationConfig,
        contextID: UUID? = nil,
        recordHistory: Bool
    ) async throws -> (text: String, latencyMs: Double) {
        try Task.checkCancellation()
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return ("", 0) }

        let prepared = try prepareRequest(
            cleanText: cleanText,
            sourceLang: sourceLang,
            targetLang: targetLang,
            config: config,
            contextID: contextID,
            stream: false
        )

        try Task.checkCancellation()
        let t0 = CFAbsoluteTimeGetCurrent()
        let (data, response) = try await session.data(for: prepared.request)
        let latencyMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "LLMTranslator", code: -3, userInfo: [NSLocalizedDescriptionKey: "未收到有效 HTTP 响应"])
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(domain: "LLMTranslator", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "API 返回 HTTP \(http.statusCode)"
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
        if recordHistory {
            recordHistoryEntry(seq: prepared.seq, scope: prepared.scope, source: cleanText, target: cleanedOutput)
        }
        return (cleanedOutput, latencyMs)
    }

    /// Streams incremental subtitle tokens over SSE (`stream: true`) for minimal TTFT.
    func translateStream(
        text: String,
        sourceLang: AppLanguage,
        targetLang: AppLanguage,
        config: LLMTranslationConfig,
        contextID: UUID? = nil,
        recordHistory: Bool,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> (text: String, latencyMs: Double) {
        try Task.checkCancellation()
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return ("", 0) }

        let prepared = try prepareRequest(
            cleanText: cleanText,
            sourceLang: sourceLang,
            targetLang: targetLang,
            config: config,
            contextID: contextID,
            stream: true
        )

        try Task.checkCancellation()
        let t0 = CFAbsoluteTimeGetCurrent()
        let (bytes, response) = try await session.bytes(for: prepared.request)

        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "LLMTranslator", code: -3, userInfo: [NSLocalizedDescriptionKey: "未收到有效 HTTP 响应"])
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(domain: "LLMTranslator", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "API 返回 HTTP \(http.statusCode)"
            ])
        }

        var accumulated = ""
        var nonSSELines: [String] = []
        var sawSSE = false
        var lastEmitted = ""

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("data:") {
                sawSSE = true
                let payloadStr = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payloadStr == "[DONE]" { break }
                guard let data = payloadStr.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = json["choices"] as? [[String: Any]],
                      let first = choices.first else {
                    continue
                }
                let deltaText: String?
                if let delta = first["delta"] as? [String: Any], let c = delta["content"] as? String {
                    deltaText = c
                } else if let msg = first["message"] as? [String: Any], let c = msg["content"] as? String {
                    deltaText = c
                } else {
                    deltaText = nil
                }
                if let deltaText, !deltaText.isEmpty {
                    accumulated += deltaText
                    let partial = Self.stripPartialThinkingAndQuotes(accumulated)
                    if !partial.isEmpty && partial != lastEmitted {
                        lastEmitted = partial
                        onPartial(partial)
                    }
                }
            } else if !sawSSE {
                nonSSELines.append(line)
            }
        }

        // Fallback if server ignored stream: true and returned a plain JSON response
        if !sawSSE && !nonSSELines.isEmpty {
            let body = nonSSELines.joined(separator: "\n")
            if let data = body.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = json["choices"] as? [[String: Any]],
               let first = choices.first,
               let message = first["message"] as? [String: Any],
               let content = message["content"] as? String {
                accumulated = content
            }
        }

        let latencyMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let cleanedOutput = Self.stripThinkingAndQuotes(accumulated)
        if recordHistory {
            recordHistoryEntry(seq: prepared.seq, scope: prepared.scope, source: cleanText, target: cleanedOutput)
        }
        return (cleanedOutput, latencyMs)
    }

    private static func stripPartialThinkingAndQuotes(_ raw: String) -> String {
        var s = raw
        if let start = s.range(of: "<think>") {
            if let end = s.range(of: "</think>"), start.lowerBound < end.upperBound {
                s.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                // Still inside an unclosed <think> block: hide until it closes
                s.removeSubrange(start.lowerBound..<s.endIndex)
            }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("\"") || s.hasPrefix("“") {
            s.removeFirst()
        }
        if s.hasSuffix("\"") || s.hasSuffix("”") {
            s.removeLast()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Official Tencent HY-MT1.5 prompt template (supports zero-explanation & contextual translation).
    private static func buildHYMTMessages(
        text: String,
        sourceLang: AppLanguage,
        targetLang: AppLanguage,
        history: [(source: String, target: String)]
    ) -> [[String: String]] {
        let involvesChinese = (sourceLang == .zh || targetLang == .zh)
        let prompt: String
        if involvesChinese {
            let targetName = targetLang.chinesePromptName
            if history.isEmpty {
                prompt = "将以下文本翻译为\(targetName)，注意只需要输出翻译后的结果，不要额外解释：\n\n\(text)"
            } else {
                let ctx = history.map { "\($0.source)（\($0.target)）" }.joined(separator: "\n")
                prompt = "\(ctx)\n参考上面的信息，把下面的文本翻译成\(targetName)，注意不需要翻译上文，也不要额外解释：\n\n\(text)"
            }
        } else {
            let targetName = targetLang.englishPromptName
            if history.isEmpty {
                prompt = "Translate the following segment into \(targetName), without additional explanation.\n\n\(text)"
            } else {
                let ctx = history.map { $0.source }.joined(separator: " ")
                prompt = "Context: \(ctx)\nTranslate ONLY the following segment into \(targetName), without additional explanation.\n\n\(text)"
            }
        }
        return [["role": "user", "content": prompt]]
    }

    /// Compact user-turn prompt for TranslateGemma (avoids system role overhead).
    private static func buildTranslateGemmaMessages(
        text: String,
        targetLang: AppLanguage,
        history: [(source: String, target: String)]
    ) -> [[String: String]] {
        let targetName = targetLang.englishPromptName
        let prompt: String
        if history.isEmpty {
            prompt = "Translate the following subtitle into natural \(targetName). Reply with ONLY the translation.\nText: \(text)"
        } else {
            let ctx = history.map { "\($0.source) => \($0.target)" }.joined(separator: "\n")
            prompt = "Previous subtitles (for terminology consistency, do NOT translate):\n\(ctx)\n\nTranslate the following subtitle into natural \(targetName). Reply with ONLY the translation.\nText: \(text)"
        }
        return [["role": "user", "content": prompt]]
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
