import Foundation

enum AIError: LocalizedError {
    case notConfigured
    case permissionRequired
    case badURL(String)
    case http(status: Int, message: String)
    case emptyResponse
    case refused(String)
    case truncated
    case invalidJSON(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return String(localized: "还没有配置 AI 服务，请在「设置 › AI 解析服务」中填写。")
        case .permissionRequired: return String(localized: "课程文本共享授权已失效。请重新选择 AI 解析。")
        case .badURL(let s): return String(localized: "Base URL 无效：\(s)")
        case let .http(status, message): return String(localized: "服务返回 \(status)：\(message)")
        case .emptyResponse: return String(localized: "AI 没有返回内容")
        case .refused(let why): return why.isEmpty ? String(localized: "AI 拒绝了这次请求") : String(localized: "AI 拒绝了这次请求（\(why)）")
        case .truncated: return String(localized: "AI 输出被截断")
        case .invalidJSON(let why): return String(localized: "AI 返回的不是合法的 JSON：\(why)")
        }
    }
}

/// What a request reports while it runs. Only the on-device model streams text so far.
enum AIStreamEvent: Sendable {
    /// The request began, or began again (after the app returned to the foreground): text starts over
    case started
    case text(String)
}

/// Minimal HTTP client for the two wire formats. No SDKs: Swift has no official Anthropic SDK,
/// and every other vendor speaks the OpenAI Chat Completions format.
struct AIClient: Sendable {
    let config: ResolvedAIConfig
    var send: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await AIClient.session.data(for: $0) }
    /// Receives each request's progress (see `AIStreamEvent`)
    var onStream: (@Sendable (AIStreamEvent) -> Void)?

    private static let session = makeSession()

    static func makeSession(delegate: URLSessionDelegate? = nil) -> URLSession {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 300   // long analyses with thinking models
        c.timeoutIntervalForResource = 900
        return URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
    }

    /// Anthropic API version and the models that accept server-side refusal fallbacks.
    static let anthropicVersion = "2026-10-21"
    private static let fallbackModels: Set<String> = ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]

    // MARK: - Completion

    /// Sends one system + user turn and returns the model's text. `schema` requests JSON output:
    /// enforced on Anthropic (structured outputs), `json_object` mode on OpenAI-compatible APIs.
    func complete(system: String, user: String, schema: [String: Any]?) async throws -> String {
        switch config.wire {
        case .onDevice:
            guard let spec = config.localModel else { throw AIError.notConfigured }
            guard LocalModelStore.isInstalled(spec) else { throw LocalLLMError.notInstalled(spec.displayName) }
            let schemaJSON = try schema.map(SchemaText.encode)
            return try await LocalLLMEngine.shared.complete(model: spec, directory: LocalModelStore.directory(for: spec),
                                                            system: system, user: user, schemaJSON: schemaJSON,
                                                            onStream: onStream)
        case .anthropic:
            onStream?(.started)
            return try await anthropicComplete(system: system, user: user, schema: schema)
        case .openAICompatible:
            onStream?(.started)
            do {
                return try await openAIComplete(system: system, user: user, json: schema != nil && config.jsonMode)
            } catch AIError.http(let status, let message) where status == 400 && message.lowercased().contains("response_format") {
                // Some compatible servers reject JSON mode; the prompt already asks for JSON only
                return try await openAIComplete(system: system, user: user, json: false)
            }
        }
    }

    private func openAIComplete(system: String, user: String, json: Bool) async throws -> String {
        var body: [String: Any] = [
            "model": config.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        if json {
            body["response_format"] = ["type": "json_object"]
        }
        let data = try await post(url: try endpoint("chat/completions"), body: body, headers: openAIHeaders)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (obj["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else {
            throw AIError.emptyResponse
        }
        if (choice["finish_reason"] as? String) == "length" { throw AIError.truncated }
        if let text = message["content"] as? String, !text.isEmpty { return text }
        if let parts = message["content"] as? [[String: Any]] {
            let text = parts.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty { return text }
        }
        if let refusal = message["refusal"] as? String { throw AIError.refused(refusal) }
        throw AIError.emptyResponse
    }

    private func anthropicComplete(system: String, user: String, schema: [String: Any]?) async throws -> String {
        var body: [String: Any] = [
            "model": config.model,
            "max_tokens": 32000,
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        if let schema {
            body["output_config"] = ["format": ["type": "json_schema", "schema": schema]]
        }
        var headers = anthropicHeaders
        // On Anthropic's own API, let a declined request continue on a fallback model
        if isOfficialAnthropic && Self.fallbackModels.contains(config.model) {
            headers["anthropic-beta"] = "server-side-fallback-2026-07-01"
            body["fallbacks"] = "default"
        }
        let data = try await post(url: try anthropicEndpoint("messages"), body: body, headers: headers)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AIError.emptyResponse }
        switch obj["stop_reason"] as? String {
        case "refusal":
            let details = (obj["stop_details"] as? [String: Any])?["category"] as? String ?? ""
            throw AIError.refused(details)
        case "max_tokens":
            throw AIError.truncated
        default:
            break
        }
        let blocks = obj["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw AIError.emptyResponse }
        return text
    }

    // MARK: - Models & connection test

    func listModels() async throws -> [String] {
        if config.wire == .onDevice { return LocalModelCatalog.all.map(\.id) }
        let url = config.wire == .anthropic ? try anthropicEndpoint("models?limit=100") : try endpoint("models")
        var request = URLRequest(url: url)
        for (k, v) in (config.wire == .anthropic ? anthropicHeaders : openAIHeaders) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response) = try await send(request)
        try check(response, data)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = (obj?["data"] as? [[String: Any]]) ?? (obj?["models"] as? [[String: Any]]) ?? []
        return items.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
            .map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
            .sorted()
    }

    /// A tiny request that proves the key, URL and model work.
    func ping() async throws -> String {
        let reply = try await complete(system: "You are a connection test. Reply with a JSON object {\"ok\": true}.",
                                       user: "ping", schema: ["type": "object", "properties": ["ok": ["type": "boolean"]],
                                                              "required": ["ok"], "additionalProperties": false])
        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - HTTP

    private var isOfficialAnthropic: Bool {
        URL(string: config.baseURL)?.host?.hasSuffix("anthropic.com") ?? false
    }

    private var openAIHeaders: [String: String] {
        var h = ["Content-Type": "application/json"]
        if !config.apiKey.isEmpty { h["Authorization"] = "Bearer \(config.apiKey)" }
        return h
    }

    private var anthropicHeaders: [String: String] {
        ["Content-Type": "application/json", "x-api-key": config.apiKey, "anthropic-version": Self.anthropicVersion]
    }

    private func endpoint(_ path: String) throws -> URL {
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: "\(base)/\(path)") else { throw AIError.badURL(base) }
        return url
    }

    /// Accepts "https://api.anthropic.com", ".../v1" or a proxy prefix.
    private func anthropicEndpoint(_ path: String) throws -> URL {
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1") { base.removeLast(3) }
        guard let url = URL(string: "\(base)/v1/\(path)") else { throw AIError.badURL(base) }
        return url
    }

    private func post(url: URL, body: [String: Any], headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        var attempt = 0
        while true {
            do {
                let (data, response) = try await send(request)
                try check(response, data)
                return data
            } catch AIError.http(let status, let message) where (status == 429 || status >= 500) && attempt < 2 {
                attempt += 1
                try await Task.sleep(for: .seconds(Double(attempt) * 4))
                _ = message
            }
        }
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            var message = String(data: data, encoding: .utf8) ?? ""
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let err = obj["error"] as? [String: Any], let m = err["message"] as? String { message = m }
                else if let m = obj["message"] as? String { message = m }
            }
            throw AIError.http(status: http.statusCode, message: String(message.prefix(300)))
        }
    }
}

/// A proxy may redirect an upload. Keep lesson text within the endpoint the learner approved.
final class AIRecipientRedirectPolicy: NSObject, URLSessionTaskDelegate {
    let baseURL: URL

    init(baseURL: URL) { self.baseURL = baseURL }

    func allows(_ url: URL?) -> Bool {
        guard let url else { return false }
        let basePath = baseURL.standardized.pathComponents.filter { $0 != "/" }
        let targetPath = url.standardized.pathComponents.filter { $0 != "/" }
        return url.scheme?.lowercased() == baseURL.scheme?.lowercased() &&
            url.host?.lowercased() == baseURL.host?.lowercased() && url.port == baseURL.port &&
            targetPath.starts(with: basePath)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(allows(request.url) ? request : nil)
    }
}

// MARK: - JSON helpers

enum JSONExtraction {
    /// Models sometimes wrap JSON in prose or ``` fences; take the outermost object.
    static func object(from text: String) -> Data? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return String(text[start...end]).data(using: .utf8)
    }
}
