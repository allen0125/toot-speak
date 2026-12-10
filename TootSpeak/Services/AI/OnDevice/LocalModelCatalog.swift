import Foundation

/// Open-weight models the app can download and run on the device with MLX.
///
/// Weights never ship in the app: the learner picks a model and downloads it from Hugging Face or
/// its mainland-China mirror ModelScope (both host the same mlx-community files, byte for byte).
/// Every file is pinned by size and SHA-256, so either source yields exactly these weights.
struct LocalModelSpec: Identifiable, Hashable, Sendable {
    struct File: Hashable, Sendable {
        let path: String
        let size: Int64
        let sha256: String
    }

    /// Stable id, also stored as the "model" of the on-device provider
    let id: String
    let displayName: String
    /// mlx-community repository, the same name on both hubs
    let repo: String
    /// Hugging Face commit the hashes were taken from (ModelScope has no shared commit ids)
    let huggingFaceRevision: String
    let files: [File]
    /// Physical memory the device needs (iOS reports a little less than the marketing figure)
    let minimumMemoryGB: Double
    /// A one-line description for Settings
    let summary: String
    /// Lines per notes request: small models stay accurate on shorter batches
    let notesChunkSize: Int

    var downloadSize: Int64 { files.reduce(0) { $0 + $1.size } }
}

enum LocalModelSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case huggingFace
    case modelScope

    var id: String { rawValue }

    var title: String {
        switch self {
        case .huggingFace: return "Hugging Face"
        case .modelScope: return String(localized: "ModelScope 魔搭")
        }
    }

    /// Devices set to mainland China start on ModelScope, which is reachable there.
    static var preferred: LocalModelSource {
        Locale.current.region?.identifier == "CN" ? .modelScope : .huggingFace
    }

    func url(for model: LocalModelSpec, file: LocalModelSpec.File) -> URL {
        switch self {
        case .huggingFace:
            return URL(string: "https://huggingface.co/\(model.repo)/resolve/\(model.huggingFaceRevision)/\(file.path)")!
        case .modelScope:
            return URL(string: "https://modelscope.cn/models/\(model.repo)/resolve/master/\(file.path)")!
        }
    }
}

enum LocalModelCatalog {
    /// Provider id of the on-device model in AI settings
    static let providerID = "local"

    /// Qwen3.5 small models (Apache 2.0, March 2026) are the newest Qwen generation with sizes that
    /// fit a phone; Qwen3.6, 3.8 and 4 have shipped only 27B and larger open weights so far.
    /// The 4B (MLX 4-bit) writes usable notes. The 2B was tried for 6 GB devices and left out: it
    /// mistranslated lines and listed collocations that are not in the text.
    /// Files and hashes checked 2026-12-10.
    static let all: [LocalModelSpec] = [
        LocalModelSpec(
            id: "qwen3.5-4b-4bit",
            displayName: "Qwen3.5 4B",
            repo: "mlx-community/Qwen3.5-4B-4bit",
            huggingFaceRevision: "0e7ffd5c629ef7719d4cbc04069232580bfa9d9c",
            files: [
                .init(path: "config.json", size: 3366, sha256: "f3efc81b2ea8d96a45301037d3ccccbcccdef44a961845c87f286aaddbc6eaaa"),
                .init(path: "model.safetensors", size: 3034300695, sha256: "5fb9acd0246866381cf8c5c354c6db1019f6498eec4ccb4f5edcc71ffeacb2db"),
                .init(path: "model.safetensors.index.json", size: 101944, sha256: "52e534c41f7b97708329c85f762e5882bf48bd5955a422c6ae74eba321e6048a"),
                .init(path: "tokenizer.json", size: 19989343, sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
                .init(path: "tokenizer_config.json", size: 1139, sha256: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
                .init(path: "chat_template.jinja", size: 7756, sha256: "a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715"),
            ],
            minimumMemoryGB: 7,
            summary: String(localized: "需要 8 GB 内存：iPhone 15 Pro、iPhone 16 及更新机型"),
            notesChunkSize: 5),
    ]

    static func spec(id: String) -> LocalModelSpec? {
        all.first { $0.id == id }
    }

    /// Physical memory in GB as iOS reports it (an 8 GB iPhone reports about 7.5).
    static var deviceMemoryGB: Double {
        Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    }

    static func fits(_ model: LocalModelSpec) -> Bool {
        deviceMemoryGB >= model.minimumMemoryGB
    }

    /// The largest model this device can run, or nil when none fits.
    static var recommended: LocalModelSpec? {
        all.first(where: fits)
    }
}
