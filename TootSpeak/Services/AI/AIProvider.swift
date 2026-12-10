import Foundation
import Observation
import Security

/// Wire format spoken by a provider. Almost every vendor offers an OpenAI-compatible
/// Chat Completions endpoint; Claude is called through Anthropic's native Messages API.
/// `onDevice` runs a downloaded open-weight model in the app (no network).
enum AIWireProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAICompatible
    case anthropic
    case onDevice

    var id: String { rawValue }

    /// The formats a custom server can speak
    static let network: [AIWireProtocol] = [.openAICompatible, .anthropic]

    var title: String {
        switch self {
        case .openAICompatible: return String(localized: "OpenAI 兼容（/chat/completions）")
        case .anthropic: return "Anthropic（/v1/messages）"
        case .onDevice: return String(localized: "本机运行")
        }
    }
}

/// One of a provider's sites. Mainland China and international platforms use different hosts,
/// and an API key only works on the platform that issued it.
struct AIEndpoint: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let baseURL: String
    /// Where to get a key for this site
    let keyHint: String

    var isMainland: Bool { id == "cn" }
}

struct AIProviderPreset: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let wire: AIWireProtocol
    /// Used when the provider has a single site
    var baseURL: String = ""
    /// Regional sites (or local servers); empty when there is only `baseURL`
    var endpoints: [AIEndpoint] = []
    /// Regional platforms (false for local servers)
    var endpointsAreRegions = true
    /// A sensible starting point; vendors rename models often, so Settings can fetch the live list.
    let defaultModel: String
    let keyRequired: Bool
    var note: String = ""

    /// Devices set to mainland China start on the mainland site, everyone else on the international one.
    static var prefersMainland: Bool { Locale.current.region?.identifier == "CN" }

    var defaultEndpoint: AIEndpoint? {
        endpoints.first { $0.isMainland == Self.prefersMainland } ?? endpoints.first
    }

    var defaultBaseURL: String { defaultEndpoint?.baseURL ?? baseURL }

    var endpointLabel: String {
        endpointsAreRegions ? String(localized: "区域") : String(localized: "本地服务")
    }

    /// The site a base URL belongs to, or nil for a custom / proxy URL.
    func endpoint(matching url: String) -> AIEndpoint? {
        func norm(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }
        return endpoints.first { norm($0.baseURL) == norm(url) }
    }

    static let onDevice = AIProviderPreset(
        id: LocalModelCatalog.providerID, name: String(localized: "本机模型（离线）"), wire: .onDevice,
        defaultModel: (LocalModelCatalog.recommended ?? LocalModelCatalog.all.last!).id, keyRequired: false,
        note: String(localized: "下载开源模型到手机上运行：不需要 API Key，课程文本不会离开设备。"))

    static let custom = AIProviderPreset(id: "custom", name: String(localized: "自定义"), wire: .openAICompatible, defaultModel: "",
                                         keyRequired: false, note: String(localized: "任何兼容 OpenAI 或 Anthropic 接口的服务、代理或自建网关"))

    /// Base URLs as documented by each vendor (checked 2026-11).
    static let all: [AIProviderPreset] = [
        onDevice,
        AIProviderPreset(id: "anthropic", name: "Claude", wire: .anthropic, baseURL: "https://api.anthropic.com",
                         defaultModel: "claude-opus-5-5", keyRequired: true, note: String(localized: "在 platform.claude.com 创建 API Key")),
        AIProviderPreset(id: "openai", name: "OpenAI", wire: .openAICompatible, baseURL: "https://api.openai.com/v1",
                         defaultModel: "gpt-6.1-sol", keyRequired: true, note: String(localized: "在 platform.openai.com 创建 API Key")),
        AIProviderPreset(id: "gemini", name: "Gemini", wire: .openAICompatible, baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                         defaultModel: "gemini-3.8-flash", keyRequired: true, note: String(localized: "在 Google AI Studio 创建 API Key")),
        AIProviderPreset(id: "grok", name: "Grok", wire: .openAICompatible, baseURL: "https://api.x.ai/v1",
                         defaultModel: "grok-4.7", keyRequired: true, note: String(localized: "在 console.x.ai 创建 API Key")),
        AIProviderPreset(id: "deepseek", name: "DeepSeek", wire: .openAICompatible, baseURL: "https://api.deepseek.com",
                         defaultModel: "deepseek-flash", keyRequired: true,
                         note: String(localized: "在 platform.deepseek.com 创建 API Key；DeepSeek 只有这一个接口地址，国内外通用")),
        AIProviderPreset(id: "kimi", name: String(localized: "Kimi（月之暗面）"), wire: .openAICompatible, endpoints: [
            AIEndpoint(id: "cn", name: String(localized: "中国大陆"), baseURL: "https://api.moonshot.cn/v1", keyHint: String(localized: "在 platform.kimi.com 创建 API Key")),
            AIEndpoint(id: "global", name: String(localized: "海外"), baseURL: "https://api.moonshot.ai/v1", keyHint: String(localized: "在 platform.kimi.ai 创建 API Key")),
        ], defaultModel: "kimi-k3.1-pro", keyRequired: true),
        AIProviderPreset(id: "glm", name: String(localized: "GLM（智谱 / Z.ai）"), wire: .openAICompatible, endpoints: [
            AIEndpoint(id: "cn", name: String(localized: "中国大陆"), baseURL: "https://open.bigmodel.cn/api/paas/v4", keyHint: String(localized: "在智谱开放平台 bigmodel.cn 创建 API Key")),
            AIEndpoint(id: "global", name: String(localized: "海外"), baseURL: "https://api.z.ai/api/paas/v4", keyHint: String(localized: "在 z.ai 创建 API Key")),
        ], defaultModel: "glm-5", keyRequired: true),
        AIProviderPreset(id: "qwen", name: String(localized: "通义千问（阿里云百炼）"), wire: .openAICompatible, endpoints: [
            AIEndpoint(id: "cn", name: String(localized: "中国大陆"), baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
                       keyHint: String(localized: "在阿里云百炼（北京地域）创建 API Key")),
            AIEndpoint(id: "global", name: String(localized: "国际"), baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
                       keyHint: String(localized: "在 Alibaba Cloud Model Studio（新加坡地域）创建 API Key")),
            AIEndpoint(id: "us", name: String(localized: "美国"), baseURL: "https://dashscope-us.aliyuncs.com/compatible-mode/v1",
                       keyHint: String(localized: "在 Alibaba Cloud Model Studio（美国弗吉尼亚地域）创建 API Key")),
        ], defaultModel: "qwen-plus", keyRequired: true),
        AIProviderPreset(id: "doubao", name: String(localized: "豆包（火山方舟 / BytePlus）"), wire: .openAICompatible, endpoints: [
            AIEndpoint(id: "cn", name: String(localized: "中国大陆"), baseURL: "https://ark.cn-beijing.volces.com/api/v3",
                       keyHint: String(localized: "在火山方舟控制台创建 API Key；模型填写模型 ID 或推理接入点 ID")),
            AIEndpoint(id: "global", name: String(localized: "海外"), baseURL: "https://ark.ap-southeast.bytepluses.com/api/v3",
                       keyHint: String(localized: "在 BytePlus ModelArk 创建 API Key；模型填写模型 ID 或推理接入点 ID")),
        ], defaultModel: "", keyRequired: true),
        AIProviderPreset(id: "openrouter", name: "OpenRouter", wire: .openAICompatible, baseURL: "https://openrouter.ai/api/v1",
                         defaultModel: "openrouter/auto", keyRequired: true, note: String(localized: "一个 Key 访问多家模型")),
        AIProviderPreset(id: "siliconflow", name: String(localized: "硅基流动 / SiliconFlow"), wire: .openAICompatible, endpoints: [
            AIEndpoint(id: "cn", name: String(localized: "中国大陆"), baseURL: "https://api.siliconflow.cn/v1", keyHint: String(localized: "在 cloud.siliconflow.cn 创建 API Key；点「获取模型」从列表中选择")),
            AIEndpoint(id: "global", name: String(localized: "海外"), baseURL: "https://api.siliconflow.com/v1", keyHint: String(localized: "在 cloud.siliconflow.com 创建 API Key；点「获取模型」从列表中选择")),
        ], defaultModel: "", keyRequired: true),
        AIProviderPreset(id: "ollama", name: String(localized: "Ollama / LM Studio（本地）"), wire: .openAICompatible, endpoints: [
            AIEndpoint(id: "ollama", name: "Ollama", baseURL: "http://localhost:11434/v1", keyHint: String(localized: "局域网内的电脑请把 localhost 换成它的 IP")),
            AIEndpoint(id: "lmstudio", name: "LM Studio", baseURL: "http://localhost:1234/v1", keyHint: String(localized: "局域网内的电脑请把 localhost 换成它的 IP")),
        ], endpointsAreRegions: false, defaultModel: "", keyRequired: false),
        custom,
    ]

    static func preset(id: String) -> AIProviderPreset {
        all.first { $0.id == id } ?? custom
    }
}

/// Per-provider settings the learner can edit (the API key lives in the Keychain).
struct AIProviderConfig: Codable, Hashable, Sendable {
    var baseURL: String
    var model: String
    var wire: AIWireProtocol
    /// Ask OpenAI-compatible providers for `response_format: json_object`
    var jsonMode: Bool = true
}

/// Everything a request needs, resolved from the settings.
struct ResolvedAIConfig: Sendable {
    let providerID: String
    let providerName: String
    let wire: AIWireProtocol
    let baseURL: String
    let model: String
    let apiKey: String
    let jsonMode: Bool

    var recipient: AIRecipient { AIRecipient(providerID: providerID, baseURL: baseURL) }

    /// The downloaded model this config runs, for the on-device provider
    var localModel: LocalModelSpec? {
        wire == .onDevice ? LocalModelCatalog.spec(id: model) : nil
    }
}

struct AIRecipient: Codable, Equatable, Sendable {
    let providerID: String
    let baseURL: String

    var name: String { AIProviderPreset.preset(id: providerID).name }

    /// Lesson text sent here never leaves the device
    var isOnDevice: Bool { providerID == LocalModelCatalog.providerID }
}

struct LessonSharingGrant: Codable {
    let id: UUID
    let recipient: AIRecipient
    var automaticImports = false
}

@MainActor
@Observable
final class AISettingsStore {
    private let defaults = UserDefaults.standard
    private let providerKey = "tootspeak.ai.provider.v1"
    private let configsKey = "tootspeak.ai.configs.v1"
    private let levelKey = "tootspeak.ai.level.v1"
    private let grantKey = "tootspeak.ai.lessonSharing.v1"
    private let concurrencyKey = "tootspeak.ai.concurrency.v1"

    var providerID: String {
        didSet {
            if oldValue != providerID { revokeLessonSharing() }
            defaults.set(providerID, forKey: providerKey)
        }
    }
    private(set) var configs: [String: AIProviderConfig]
    /// 0 = let the AI judge the material; 1…4 = beginner … advanced explanations
    var explanationLevel: Int {
        didSet { defaults.set(explanationLevel, forKey: levelKey) }
    }
    private(set) var sharingGrant: LessonSharingGrant? {
        didSet {
            if let sharingGrant, let data = try? JSONEncoder().encode(sharingGrant) {
                defaults.set(data, forKey: grantKey)
            } else {
                defaults.removeObject(forKey: grantKey)
            }
        }
    }
    @ObservationIgnored private var lessonSession: URLSession?
    var maxConcurrency: Int {
        didSet { defaults.set(maxConcurrency, forKey: concurrencyKey) }
    }
    /// Bumped when a key changes so views that show "configured" refresh
    private(set) var keyRevision = 0
    /// Set when the Keychain refused to store a key
    private(set) var keychainError: String?

    init() {
        let savedConfigs = defaults.data(forKey: configsKey)
            .flatMap { try? JSONDecoder().decode([String: AIProviderConfig].self, from: $0) }
        let loadedConfigs = savedConfigs.map(Self.migrated) ?? [:]
        configs = loadedConfigs
        // Earlier releases defaulted to Claude without saving the choice: keep that for anyone who set it up.
        // New installs start on the on-device model, which needs no account.
        providerID = defaults.string(forKey: providerKey)
            ?? (loadedConfigs["anthropic"] != nil || KeychainStore.read(account: "anthropic") != nil ? "anthropic" : LocalModelCatalog.providerID)
        explanationLevel = defaults.object(forKey: levelKey) as? Int ?? 0
        // Older releases enabled automatic analysis by default. That setting never granted consent.
        sharingGrant = defaults.data(forKey: grantKey).flatMap { try? JSONDecoder().decode(LessonSharingGrant.self, from: $0) }
        maxConcurrency = defaults.object(forKey: concurrencyKey) as? Int ?? 2
        if let grant = sharingGrant,
           grant.recipient != AIRecipient(providerID: providerID, baseURL: Self.recipientBaseURL(providerID, config(for: providerID))) {
            revokeLessonSharing()
        }
    }

    var automaticAnalysisGrantID: UUID? {
        guard let grant = sharingGrant, grant.automaticImports else { return nil }
        return grant.id
    }

    func allowLessonSharing(with recipient: AIRecipient) -> UUID? {
        guard resolved?.recipient == recipient else { return nil }
        if let grant = sharingGrant, grant.recipient == recipient { return grant.id }
        revokeLessonSharing()
        let grant = LessonSharingGrant(id: UUID(), recipient: recipient)
        sharingGrant = grant
        return grant.id
    }

    func setAutomaticAnalysis(_ enabled: Bool) {
        sharingGrant?.automaticImports = enabled
    }

    func revokeLessonSharing() {
        sharingGrant = nil
        lessonSession?.invalidateAndCancel()
        lessonSession = nil
    }

    /// Check each HTTP attempt, including parallel chunks and retries after a provider rate limit.
    func sendLessonRequest(_ request: URLRequest, grantID: UUID) async throws -> (Data, URLResponse) {
        guard let grant = sharingGrant, grant.id == grantID,
              let base = URL(string: grant.recipient.baseURL) else { throw AIError.permissionRequired }
        let policy = AIRecipientRedirectPolicy(baseURL: base)
        guard policy.allows(request.url) else { throw AIError.permissionRequired }
        let session = lessonSession ?? AIClient.makeSession(delegate: policy)
        lessonSession = session
        return try await session.data(for: request)
    }

    var preset: AIProviderPreset { AIProviderPreset.preset(id: providerID) }

    /// Where lesson text goes for the on-device provider: nowhere, whichever model runs it
    static let onDeviceAddress = "on-device://local"

    /// The address a sharing grant names for this provider's settings
    private static func recipientBaseURL(_ id: String, _ config: AIProviderConfig) -> String {
        AIProviderPreset.preset(id: id).wire == .onDevice ? onDeviceAddress : config.baseURL
    }

    /// Settings saved by earlier versions still holding a default that is no longer documented.
    /// Only untouched defaults change; anything the learner typed in is kept.
    private static func migrated(_ configs: [String: AIProviderConfig]) -> [String: AIProviderConfig] {
        var result = configs
        if var c = result["deepseek"], c.baseURL == "https://api.deepseek.com/v1", c.model == "deepseek-chat" {
            c.baseURL = "https://api.deepseek.com"
            c.model = "deepseek-flash"
            result["deepseek"] = c
        }
        if var c = result["kimi"], c.model == "kimi-k2.6",
           AIProviderPreset.preset(id: "kimi").endpoint(matching: c.baseURL) != nil {
            c.model = "kimi-k3.1-pro"
            result["kimi"] = c
        }
        return result
    }

    func config(for id: String) -> AIProviderConfig {
        if let saved = configs[id] { return saved }
        let p = AIProviderPreset.preset(id: id)
        return AIProviderConfig(baseURL: p.defaultBaseURL, model: p.defaultModel, wire: p.wire)
    }

    func setConfig(_ config: AIProviderConfig, for id: String) {
        if let grant = sharingGrant, grant.recipient.providerID == id, grant.recipient.baseURL != Self.recipientBaseURL(id, config) {
            revokeLessonSharing()
        }
        configs[id] = config
        if let data = try? JSONEncoder().encode(configs) {
            defaults.set(data, forKey: configsKey)
        }
    }

    func apiKey(for id: String) -> String {
        _ = keyRevision
        return KeychainStore.read(account: id) ?? ""
    }

    func setAPIKey(_ key: String, for id: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainStore.delete(account: id)
            keychainError = nil
        } else {
            let status = KeychainStore.write(trimmed, account: id)
            keychainError = status == errSecSuccess ? nil : String(localized: "API Key 没能保存到钥匙串（错误 \(status)）")
        }
        keyRevision += 1
    }

    /// The active provider, or nil while required fields are missing.
    var resolved: ResolvedAIConfig? {
        resolve(id: providerID)
    }

    func resolve(id: String) -> ResolvedAIConfig? {
        let preset = AIProviderPreset.preset(id: id)
        let cfg = config(for: id)
        if preset.wire == .onDevice {
            guard let spec = LocalModelCatalog.spec(id: cfg.model), LocalModelStore.shared.isInstalled(spec.id) else { return nil }
            return ResolvedAIConfig(providerID: id, providerName: preset.name, wire: .onDevice, baseURL: Self.onDeviceAddress,
                                    model: spec.id, apiKey: "", jsonMode: true)
        }
        let key = apiKey(for: id)
        let base = cfg.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = cfg.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let url = URL(string: base), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        if preset.keyRequired && key.isEmpty { return nil }
        return ResolvedAIConfig(providerID: id, providerName: preset.name, wire: id == "custom" ? cfg.wire : preset.wire,
                                baseURL: base, model: model, apiKey: key, jsonMode: cfg.jsonMode)
    }

    var isConfigured: Bool { resolved != nil }

    var summary: String {
        guard let r = resolved else { return String(localized: "未配置") }
        return "\(r.providerName) · \(r.localModel?.displayName ?? r.model)"
    }
}

// MARK: - Keychain

enum KeychainStore {
    private static let service = "com.allen0125.tootspeak.ai-keys"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read(account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String, account: String) -> OSStatus {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil)
    }

    static func delete(account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
