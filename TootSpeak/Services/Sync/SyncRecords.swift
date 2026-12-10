import CloudKit
import CryptoKit
import Foundation

/// Everything iCloud sync stores, as records in one zone ("Library") of the learner's private
/// CloudKit database. Record names are `<prefix>.<key>`; keys that are not plain ASCII become a hash,
/// so every record also carries the real ID in its fields.
///
///     Collection   c.<collectionID>          name, createdAt
///     Lesson       l.<lessonID>              payload: lesson.json (asset)
///     LessonAudio  a.<lessonID>              lessonID, filename, audio (asset)
///     Progress     p.<lessonID>              payload: LessonProgress JSON
///     Vocabulary   v.<vocabulary ID>         payload: VocabularyItem JSON
///     DayLog       d.<deviceID>.<yyyy-MM-dd> payload: DailyActivityLog JSON, one per device and day
///     Settings     settings                  theme, glassFrost, dailyGoalMinutes
///
/// Lessons point at their collection and audio at its lesson through `parent`, so a collection and
/// everything under it can be shared with one `CKShare` on the collection record (CourseShareCenter).
enum SyncItem: Hashable, Sendable {
    case collection(String)
    case lesson(String)
    case audio(String)
    case progress(String)
    case vocabulary(String)
    case dayLog(device: String, date: String)
    case settings

    static let zoneID = CKRecordZone.ID(zoneName: "Library", ownerName: CKCurrentUserDefaultName)

    enum Kind: String, CaseIterable, Sendable {
        case collection = "Collection"
        case lesson = "Lesson"
        case audio = "LessonAudio"
        case progress = "Progress"
        case vocabulary = "Vocabulary"
        case dayLog = "DayLog"
        case settings = "Settings"

        var prefix: String {
            switch self {
            case .collection: return "c"
            case .lesson: return "l"
            case .audio: return "a"
            case .progress: return "p"
            case .vocabulary: return "v"
            case .dayLog: return "d"
            case .settings: return "settings"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .collection: return .collection
        case .lesson: return .lesson
        case .audio: return .audio
        case .progress: return .progress
        case .vocabulary: return .vocabulary
        case .dayLog: return .dayLog
        case .settings: return .settings
        }
    }

    var recordName: String {
        switch self {
        case .collection(let id), .lesson(let id), .audio(let id), .progress(let id), .vocabulary(let id):
            return "\(kind.prefix).\(Self.key(id))"
        case let .dayLog(device, date):
            return "d.\(Self.key(device)).\(Self.key(date))"
        case .settings:
            return "settings"
        }
    }

    var recordID: CKRecord.ID {
        CKRecord.ID(recordName: recordName, zoneID: Self.zoneID)
    }

    /// The kind and the encoded key of a record name (the key is a hash for unusual IDs).
    static func parse(_ recordName: String) -> (kind: Kind, key: String)? {
        if recordName == "settings" { return (.settings, "") }
        guard let dot = recordName.firstIndex(of: ".") else { return nil }
        let prefix = String(recordName[..<dot])
        guard let kind = Kind.allCases.first(where: { $0.prefix == prefix }) else { return nil }
        return (kind, String(recordName[recordName.index(after: dot)...]))
    }

    /// IDs made of letters, digits, `-` and `_` are kept as they are; anything else is hashed.
    static func key(_ id: String) -> String {
        let plain = id.count <= 160 && id.unicodeScalars.allSatisfy {
            ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "_"
        }
        if plain && !id.isEmpty { return id }
        let digest = SHA256.hash(data: Data(id.utf8))
        return "h" + digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// What the sync engine keeps between launches, under Application Support/Sync:
/// the engine's own state and the last known server copy (system fields) of every record.
@MainActor
final class SyncMetadata {
    private let directory: URL
    private var systemFields: [String: Data] = [:]
    /// Audio records whose next save only adds the parent reference, without uploading the audio again
    private var parentOnly: Set<String> = []
    private var dirty = false

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fieldsFile),
           let decoded = try? PropertyListDecoder().decode([String: Data].self, from: data) {
            systemFields = decoded
        }
        if let data = try? Data(contentsOf: parentOnlyFile),
           let decoded = try? JSONDecoder().decode(Set<String>.self, from: data) {
            parentOnly = decoded
        }
    }

    private var stateFile: URL { directory.appendingPathComponent("engine-state.json") }
    private var fieldsFile: URL { directory.appendingPathComponent("record-fields.plist") }
    private var parentOnlyFile: URL { directory.appendingPathComponent("parent-only.json") }
    /// Lesson JSON written out for upload as an asset
    var outbox: URL { directory.appendingPathComponent("Outbox", isDirectory: true) }

    // MARK: Engine state

    func loadState() -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: stateFile) else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    func saveState(_ state: CKSyncEngine.State.Serialization) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateFile, options: .atomic)
    }

    // MARK: Records

    /// A record to save: the last known server copy with its change tag, or a new one.
    func record(for item: SyncItem) -> CKRecord {
        if let data = systemFields[item.recordName],
           let coder = try? NSKeyedUnarchiver(forReadingFrom: data) {
            coder.requiresSecureCoding = true
            defer { coder.finishDecoding() }
            if let record = CKRecord(coder: coder) { return record }
        }
        return CKRecord(recordType: item.kind.rawValue, recordID: item.recordID)
    }

    func remember(_ record: CKRecord) {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        systemFields[record.recordID.recordName] = coder.encodedData
        dirty = true
    }

    func forget(_ recordName: String) {
        if systemFields.removeValue(forKey: recordName) != nil { dirty = true }
        clearParentOnly(recordName)
    }

    func hasServerCopy(_ recordName: String) -> Bool {
        systemFields[recordName] != nil
    }

    func markParentOnly(_ recordName: String) {
        if parentOnly.insert(recordName).inserted { dirty = true }
    }

    func isParentOnly(_ recordName: String) -> Bool {
        parentOnly.contains(recordName)
    }

    func clearParentOnly(_ recordName: String) {
        if parentOnly.remove(recordName) != nil { dirty = true }
    }

    /// Forgets the server copies of all records but keeps the engine's state (account switched, zone gone).
    func forgetRecords() {
        systemFields = [:]
        parentOnly = []
        dirty = true
    }

    func outboxFile(for recordName: String) -> URL {
        outbox.appendingPathComponent(recordName + ".json")
    }

    /// Drops everything known about the server (sync turned off).
    func reset() {
        systemFields = [:]
        parentOnly = []
        dirty = false
        try? FileManager.default.removeItem(at: stateFile)
        try? FileManager.default.removeItem(at: fieldsFile)
        try? FileManager.default.removeItem(at: parentOnlyFile)
        clearOutbox()
    }

    func clearOutbox() {
        try? FileManager.default.removeItem(at: outbox)
        try? FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
    }

    func flush() {
        guard dirty, let data = try? PropertyListEncoder().encode(systemFields) else { return }
        try? data.write(to: fieldsFile, options: .atomic)
        if let ids = try? JSONEncoder().encode(parentOnly) { try? ids.write(to: parentOnlyFile, options: .atomic) }
        dirty = false
    }
}
