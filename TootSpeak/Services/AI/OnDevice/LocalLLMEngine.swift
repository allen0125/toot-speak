import Foundation
import MLX
import MLXGuidedGeneration
import MLXLLM
import MLXLMCommon
import Tokenizers

enum LocalLLMError: LocalizedError {
    case notInstalled(String)
    case insufficientMemory(needed: Double, available: Double)
    case unsupportedEnvironment

    var errorDescription: String? {
        switch self {
        case .notInstalled(let name):
            return String(localized: "本机模型 \(name) 还没有下载完成，请在「AI 解析服务」中下载。")
        case let .insufficientMemory(needed, available):
            let n = needed.formatted(.number.precision(.fractionLength(1)))
            let a = available.formatted(.number.precision(.fractionLength(1)))
            return String(localized: "可用内存不足（需要约 \(n) GB，当前 \(a) GB）。请关闭其他 App 后重试。")
        case .unsupportedEnvironment:
            return String(localized: "模拟器无法运行本机模型，请在真机上使用。")
        }
    }
}

/// Runs a downloaded model with MLX. One model is kept loaded; requests run one at a time.
///
/// JSON requests are grammar-constrained to the schema (XGrammar), so even a small model always
/// returns well-formed JSON with the expected keys: the prompts stay the same as for cloud providers.
actor LocalLLMEngine {
    static let shared = LocalLLMEngine()

    private struct Loaded {
        let id: String
        let container: ModelContainer
        let guided: GuidedResources
    }

    private var loaded: Loaded?
    private var loading: Task<Loaded, Error>?
    private var unloadTask: Task<Void, Never>?

    /// Unload after this long without requests, giving the memory back to the system
    private let idleTimeout: Duration = .seconds(90)

    // MARK: - Public API

    /// One system + user turn. `schemaJSON` (a JSON Schema) constrains the reply to JSON matching it.
    /// `onStream` receives the reply as it is written.
    func complete(model: LocalModelSpec, directory: URL, system: String, user: String,
                  schemaJSON: String?, maxTokens: Int = 4096,
                  onStream: (@Sendable (AIStreamEvent) -> Void)? = nil) async throws -> String {
        #if targetEnvironment(simulator)
        throw LocalLLMError.unsupportedEnvironment
        #else
        unloadTask?.cancel()
        defer { scheduleUnload() }
        let current = try await load(model, directory: directory)

        // iOS denies GPU work in the background: wait for the foreground, and start over if the
        // app was sent to the background mid-reply.
        let onText: (@Sendable (String) -> Void)? = onStream.map { report in { @Sendable text in report(.text(text)) } }
        while true {
            await AppForegroundGate.shared.waitUntilActive()
            let generation = AppForegroundGate.shared.generation
            onStream?(.started)
            let result = try await Self.generate(container: current.container, guided: current.guided,
                                                 system: system, user: user, schemaJSON: schemaJSON,
                                                 maxTokens: maxTokens, onText: onText,
                                                 shouldContinue: { AppForegroundGate.shared.isActive(generation: generation) })
            if let result { return result }
        }
        #endif
    }

    /// Frees the model's memory now (memory warning, model deleted, provider switched).
    func unload() {
        unloadTask?.cancel()
        loading?.cancel()
        loading = nil
        loaded = nil
        Memory.clearCache()
    }

    func isLoaded(_ id: String) -> Bool { loaded?.id == id }

    // MARK: - Loading

    private func load(_ spec: LocalModelSpec, directory: URL) async throws -> Loaded {
        if let loaded, loaded.id == spec.id { return loaded }
        if let loading { return try await loading.value }
        loaded = nil
        Memory.clearCache()

        let available = Self.availableMemoryGB
        // Weights plus KV cache and activations; leave headroom so iOS does not terminate the app
        let needed = Double(spec.downloadSize) / 1_073_741_824 + 0.8
        if let available, available < needed {
            throw LocalLLMError.insufficientMemory(needed: needed, available: available)
        }

        let task = Task<Loaded, Error> {
            // Keep MLX's buffer cache small: memory is shared with the rest of the app
            Memory.cacheLimit = 256 * 1024 * 1024
            let container = try await LLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
            let guided = try await container.perform { context in
                try GuidedResources(tokenizer: context.tokenizer)
            }
            return Loaded(id: spec.id, container: container, guided: guided)
        }
        loading = task
        defer { loading = nil }
        let value = try await task.value
        loaded = value
        return value
    }

    private func scheduleUnload() {
        unloadTask?.cancel()
        unloadTask = Task { [idleTimeout] in
            try? await Task.sleep(for: idleTimeout)
            guard !Task.isCancelled else { return }
            self.unload()
        }
    }

    /// Memory the app may still allocate before iOS terminates it, in GB (nil off iOS).
    static var availableMemoryGB: Double? {
        #if os(iOS)
        let bytes = os_proc_available_memory()
        return bytes > 0 ? Double(bytes) / 1_073_741_824 : nil
        #else
        return nil
        #endif
    }

    // MARK: - Generation

    /// Sampling for Qwen3.5 in non-thinking mode (the model card's recommendation, slightly cooler
    /// because the notes should be factual).
    private static var parameters: GenerateParameters {
        var p = GenerateParameters()
        p.temperature = 0.6
        p.topP = 0.8
        p.topK = 20
        return p
    }

    /// Returns nil when `shouldContinue` stopped the run early.
    private static func generate(container: ModelContainer, guided: GuidedResources, system: String, user: String,
                                 schemaJSON: String?, maxTokens: Int,
                                 onText: (@Sendable (String) -> Void)?,
                                 shouldContinue: @escaping @Sendable () -> Bool) async throws -> String? {
        try await container.perform { context in
            let userInput = UserInput(
                chat: [.system(system), .user(user)],
                // Qwen3.5 thinks before answering by default; the notes do not need it
                additionalContext: ["enable_thinking": false])
            let input = try await context.processor.prepare(input: userInput)
            var output = ""
            var stopped = false

            if let schemaJSON {
                let constraint = try guided.constraint(for: schemaJSON, hostTokenizer: context.tokenizer)
                do {
                    _ = try GuidedGenerationLoop.run(
                        input: input, context: context, constraint: constraint,
                        maxTokens: maxTokens, vocabSize: Int(guided.tokenizer.vocabSize),
                        whitespaceBias: guided.whitespaceBias, whitespaceTokenIDs: guided.whitespaceTokenIDs,
                        logitSampler: parameters.sampler()
                    ) { delta in
                        output += delta
                        onText?(delta)
                        if Task.isCancelled || !shouldContinue() { stopped = true; return false }
                        return true
                    }
                } catch GuidedGenerationError.incompleteOutput {
                    throw AIError.truncated
                }
            } else {
                var params = parameters
                params.maxTokens = maxTokens
                let stream = try MLXLMCommon.generate(input: input, parameters: params, context: context)
                for await item in stream {
                    if Task.isCancelled || !shouldContinue() { stopped = true; break }
                    if let chunk = item.chunk { output += chunk; onText?(chunk) }
                }
            }
            Memory.clearCache()
            try Task.checkCancellation()
            return stopped ? nil : output
        }
    }
}

/// Grammar tokenizer, logit biases and compiled schemas for one loaded model. Compiling a schema
/// takes a moment, so each is compiled once and every request gets a fresh matcher.
private final class GuidedResources: @unchecked Sendable {
    let tokenizer: GrammarTokenizer
    let whitespaceBias: MLXArray
    let whitespaceTokenIDs: Set<Int>
    private var compiled: [String: GrammarConstraint] = [:]
    private let lock = NSLock()

    init(tokenizer: any MLXLMCommon.Tokenizer) throws {
        let vocab = TokenizerVocabExtractor.extractForGrammar(from: tokenizer)
        self.tokenizer = try GrammarTokenizer(vocab: vocab.vocab, vocabType: vocab.vocabType,
                                              eosTokenId: Int32(tokenizer.eosTokenId ?? 0))
        (whitespaceBias, whitespaceTokenIDs) = WhitespaceTokenBias.compute(tokenizer: tokenizer)
    }

    func constraint(for schemaJSON: String, hostTokenizer: any MLXLMCommon.Tokenizer) throws -> GrammarConstraint {
        lock.lock()
        defer { lock.unlock() }
        if let template = compiled[schemaJSON] { return try template.freshMatcher() }
        let template = try GrammarConstraint(tokenizer: tokenizer, jsonSchema: schemaJSON,
                                             fastForward: true, hostTokenizer: hostTokenizer)
        compiled[schemaJSON] = template
        return try template.freshMatcher()
    }
}

// MARK: - Schema text

/// Serialises a JSON Schema for the grammar. The grammar makes the model write properties in the
/// order the schema lists them, and Swift dictionaries have no order, so `properties` follow the
/// schema's `required` list: the order the prompt describes the fields in.
enum SchemaText {
    static func encode(_ schema: [String: Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(schema) else { throw AIError.invalidJSON("schema") }
        return encodeValue(schema, propertyOrder: nil)
    }

    private static func encodeValue(_ value: Any, propertyOrder: [String]?) -> String {
        switch value {
        case let dict as [String: Any]:
            let required = dict["required"] as? [String]
            let keys = ordered(Array(dict.keys), by: propertyOrder)
            let members = keys.map { key in
                let child = dict[key]!
                // The property map of this object is ordered by its own `required` list
                return "\(encodeString(key)):\(encodeValue(child, propertyOrder: key == "properties" ? required : nil))"
            }
            return "{" + members.joined(separator: ",") + "}"
        case let array as [Any]:
            return "[" + array.map { encodeValue($0, propertyOrder: nil) }.joined(separator: ",") + "]"
        case let string as String:
            return encodeString(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return number.stringValue
        default:
            return "null"
        }
    }

    private static func ordered(_ keys: [String], by order: [String]?) -> [String] {
        guard let order else { return keys.sorted() }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return keys.sorted { (rank[$0] ?? Int.max, $0) < (rank[$1] ?? Int.max, $1) }
    }

    private static func encodeString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])
        let text = data.map { String(decoding: $0, as: UTF8.self) } ?? "[\"\"]"
        return String(text.dropFirst().dropLast())
    }
}

// MARK: - Tokenizer (swift-transformers)

/// Loads `tokenizer.json` + `chat_template.jinja` from the model folder with swift-transformers.
struct LocalTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(try await AutoTokenizer.from(modelFolder: directory))
    }
}

private struct TokenizerBridge: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    init(_ upstream: any Tokenizers.Tokenizer) { self.upstream = upstream }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
