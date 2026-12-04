import Foundation
import FoundationModels

/// Apple Intelligence's on-device model (Foundation Models framework). Lesson text never leaves the device.
///
/// Whether the model can run is decided by the system at run time: device, the Apple Intelligence switch,
/// region (mainland China gets Apple Intelligence from iOS 27.3) and whether the model has downloaded.
/// Nothing here checks OS versions or regions; it asks `SystemLanguageModel` and reports what it says.
enum OnDeviceModel {
    enum Status: Equatable, Sendable {
        case available
        case deviceNotEligible
        case appleIntelligenceNotEnabled
        case modelNotReady
        case unavailable

        /// Short form for list rows
        var title: String {
            switch self {
            case .available: return "可用"
            case .deviceNotEligible: return "此设备暂不支持"
            case .appleIntelligenceNotEnabled: return "未开启 Apple 智能"
            case .modelNotReady: return "模型下载中"
            case .unavailable: return "暂不可用"
            }
        }

        var detail: String? {
            switch self {
            case .available:
                return nil
            case .deviceNotEligible:
                return "需要支持 Apple 智能的设备（iPhone 15 Pro 及更新机型）。中国大陆的 Apple 智能需要 iOS 27.3 或更高版本。"
            case .appleIntelligenceNotEnabled:
                return "请在「设置 › Apple 智能与 Siri」中打开 Apple 智能。中国大陆需要 iOS 27.3 或更高版本。"
            case .modelNotReady:
                return "系统正在下载 Apple 智能模型，完成后即可使用。"
            case .unavailable:
                return "系统暂时没有提供本机模型，请稍后再试。"
            }
        }
    }

    /// Stored with the analysis and shown as the model name
    static let modelName = "on-device"

    static var status: Status {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .deviceNotEligible
            case .appleIntelligenceNotEnabled: return .appleIntelligenceNotEnabled
            case .modelNotReady: return .modelNotReady
            @unknown default: return .unavailable
            }
        }
    }

    /// One instructions + prompt turn in a fresh session, the on-device twin of `AIClient.complete`.
    /// With a schema the reply is generated under that schema (constrained decoding), so it is always valid JSON.
    static func complete(system: String, user: String, schema: [String: Any]?) async throws -> String {
        let current = status
        guard current == .available else { throw AIError.onDevice(current.detail ?? current.title) }
        let generationSchema = try schema.map { try GenerationSchema(root: dynamicSchema($0, name: "Reply"), dependencies: []) }
        var attempt = 0
        while true {
            // A new session per request: no transcript carries over, like a stateless HTTP call
            let session = LanguageModelSession(model: .default, instructions: system)
            do {
                if let generationSchema {
                    // The instructions already describe every field; leaving the schema out of the prompt saves context
                    let response = try await session.respond(to: user, schema: generationSchema, includeSchemaInPrompt: false)
                    return response.content.jsonString
                }
                return try await session.respond(to: user).content
            } catch let error as LanguageModelSession.GenerationError {
                if case .rateLimited = error, attempt < 2 {
                    attempt += 1
                    try await Task.sleep(for: .seconds(Double(attempt) * 3))
                    continue
                }
                throw mapped(error)
            }
        }
    }

    private static func mapped(_ error: LanguageModelSession.GenerationError) -> Error {
        switch error {
        case .exceededContextWindowSize:
            // Same handling as a cut-off reply: the analyzer splits the request and tries again
            return AIError.truncated
        case .guardrailViolation:
            return AIError.refused("系统的内容安全规则拦截了这段文本")
        case .refusal:
            return AIError.refused("")
        case .rateLimited:
            return AIError.onDevice("系统暂时限制了本机模型的使用，App 在后台时尤其常见。请回到 App 后重试。")
        case .assetsUnavailable:
            return AIError.onDevice("本机模型暂时不可用，可能正在更新，请稍后重试。")
        case .unsupportedLanguageOrLocale:
            return AIError.onDevice("本机模型不支持当前的语言设置。")
        case .decodingFailure:
            return AIError.invalidJSON("本机模型的输出无法解析")
        default:
            return AIError.onDevice(error.localizedDescription)
        }
    }

    // MARK: - JSON Schema → generation schema

    /// The small model's lists are capped at what the prompts ask for, which also bounds the reply length.
    private static let arrayLimits = ["collocations": 6, "retelling_anchors": 3, "points": 3, "speech": 2]

    /// Converts the subset of JSON Schema the prompts use (object / array / string / integer / number / boolean).
    /// Properties follow the order of `required`, so the model writes a note's `id` before the note itself.
    static func dynamicSchema(_ json: [String: Any], name: String, property: String? = nil) -> DynamicGenerationSchema {
        switch json["type"] as? String {
        case "object":
            let properties = json["properties"] as? [String: Any] ?? [:]
            let required = (json["required"] as? [String] ?? []).filter { properties[$0] != nil }
            let order = required + properties.keys.filter { !required.contains($0) }.sorted()
            return DynamicGenerationSchema(name: name, properties: order.map { key in
                DynamicGenerationSchema.Property(
                    name: key,
                    schema: dynamicSchema(properties[key] as? [String: Any] ?? [:], name: "\(name)_\(key)", property: key),
                    isOptional: !required.contains(key))
            })
        case "array":
            let items = dynamicSchema(json["items"] as? [String: Any] ?? [:], name: "\(name)_item")
            return DynamicGenerationSchema(arrayOf: items, maximumElements: property.flatMap { arrayLimits[$0] })
        case "integer":
            return DynamicGenerationSchema(type: Int.self)
        case "number":
            return DynamicGenerationSchema(type: Double.self)
        case "boolean":
            return DynamicGenerationSchema(type: Bool.self)
        default:
            return DynamicGenerationSchema(type: String.self)
        }
    }
}
