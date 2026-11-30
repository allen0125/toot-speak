import Foundation
import Observation

/// The learner's own library: collections of imported lessons, persisted under
/// Application Support/Library:
///
///     collections.json
///     Lessons/<lessonID>/lesson.json
///     Lessons/<lessonID>/<audio file>
@MainActor
@Observable
final class LibraryStore {
    private(set) var collections: [LessonCollection] = []
    private(set) var lessons: [Lesson] = []
    private(set) var isLexiconReady = false

    @ObservationIgnored private let fileManager = FileManager.default
    @ObservationIgnored private var lexicon: Lexicon?
    @ObservationIgnored let rootURL: URL

    static let defaultCollectionName = "我的课程"

    init(rootURL: URL? = nil) {
        let base = rootURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Library", isDirectory: true)
        self.rootURL = base
        try? fileManager.createDirectory(at: lessonsDirectory, withIntermediateDirectories: true)
        load()
        preloadLexicon()
    }

    // MARK: - Paths

    private var lessonsDirectory: URL {
        rootURL.appendingPathComponent("Lessons", isDirectory: true)
    }

    private var collectionsFile: URL {
        rootURL.appendingPathComponent("collections.json")
    }

    func folder(for lessonID: String) -> URL {
        lessonsDirectory.appendingPathComponent(lessonID, isDirectory: true)
    }

    func audioURL(for lesson: Lesson) -> URL {
        folder(for: lesson.id).appendingPathComponent(lesson.audioFilename)
    }

    // MARK: - Queries

    func lesson(id: String) -> Lesson? {
        lessons.first { $0.id == id }
    }

    func collection(id: String) -> LessonCollection? {
        collections.first { $0.id == id }
    }

    func lessons(in collectionID: String?) -> [Lesson] {
        guard let collectionID else { return lessons }
        return lessons.filter { $0.collectionID == collectionID }
    }

    func search(query: String, collectionID: String?) -> [Lesson] {
        let pool = lessons(in: collectionID)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return pool }
        return pool.filter { lesson in
            lesson.title.lowercased().contains(q)
                || lesson.subtitle.lowercased().contains(q)
                || lesson.sentences.contains { $0.text.lowercased().contains(q) }
        }
    }

    // MARK: - Collections

    @discardableResult
    func createCollection(named name: String) -> LessonCollection {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = collections.first(where: { $0.name == trimmed }) {
            return existing
        }
        let collection = LessonCollection(id: UUID().uuidString, name: trimmed.isEmpty ? Self.defaultCollectionName : trimmed)
        collections.append(collection)
        saveCollections()
        return collection
    }

    /// The collection a course pack belongs to: same ID, else same name, else a new one with the pack's ID.
    func ensureCollection(id: String, name: String) -> LessonCollection {
        if let byID = collection(id: id) { return byID }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let byName = collections.first(where: { $0.name == trimmed }) { return byName }
        let collection = LessonCollection(id: id, name: trimmed.isEmpty ? Self.defaultCollectionName : trimmed)
        collections.append(collection)
        saveCollections()
        return collection
    }

    func defaultCollection() -> LessonCollection {
        collections.first ?? createCollection(named: Self.defaultCollectionName)
    }

    func renameCollection(id: String, to name: String) {
        guard let idx = collections.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        collections[idx].name = trimmed
        saveCollections()
    }

    /// Deletes the collection together with its lessons and their audio.
    func deleteCollection(id: String) {
        for lesson in lessons(in: id) {
            deleteLesson(id: lesson.id)
        }
        collections.removeAll { $0.id == id }
        saveCollections()
    }

    func nextOrder(in collectionID: String) -> Int {
        (lessons(in: collectionID).map(\.order).max() ?? 0) + 1
    }

    // MARK: - Lessons

    /// Persists a new lesson whose audio has already been copied to `audioURL(for:)`.
    func add(_ lesson: Lesson) throws {
        try fileManager.createDirectory(at: folder(for: lesson.id), withIntermediateDirectories: true)
        try write(lesson)
        lessons.append(lesson)
        sortLessons()
    }

    /// Adds a lesson from a course pack, or replaces the lesson with the same ID: the audio is moved in.
    func install(_ lesson: Lesson, movingAudioFrom source: URL) throws {
        let dir = folder(for: lesson.id)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        if let old = self.lesson(id: lesson.id), old.audioFilename != lesson.audioFilename {
            try? fileManager.removeItem(at: dir.appendingPathComponent(old.audioFilename))
        }
        let dest = dir.appendingPathComponent(lesson.audioFilename)
        if fileManager.fileExists(atPath: dest.path) {
            try fileManager.removeItem(at: dest)
        }
        try fileManager.moveItem(at: source, to: dest)
        try write(lesson)
        if let idx = lessons.firstIndex(where: { $0.id == lesson.id }) {
            lessons[idx] = lesson
        } else {
            lessons.append(lesson)
        }
        sortLessons()
    }

    func update(_ lesson: Lesson) {
        guard let idx = lessons.firstIndex(where: { $0.id == lesson.id }) else { return }
        lessons[idx] = lesson
        try? write(lesson)
    }

    func renameLesson(id: String, to title: String) {
        guard var lesson = lesson(id: id) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lesson.title = trimmed
        update(lesson)
    }

    func moveLesson(id: String, to collectionID: String) {
        guard var lesson = lesson(id: id), lesson.collectionID != collectionID else { return }
        lesson.collectionID = collectionID
        lesson.order = nextOrder(in: collectionID)
        update(lesson)
        sortLessons()
    }

    func deleteLesson(id: String) {
        try? fileManager.removeItem(at: folder(for: id))
        lessons.removeAll { $0.id == id }
    }

    /// Total size of the library on disk, in MB.
    func diskUsageMB() -> Double {
        guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return Double(total) / 1_048_576
    }

    // MARK: - Persistence

    private func load() {
        if let data = try? Data(contentsOf: collectionsFile),
           let decoded = try? JSONDecoder().decode([LessonCollection].self, from: data) {
            collections = decoded
        }
        var loaded: [Lesson] = []
        if let dirs = try? fileManager.contentsOfDirectory(at: lessonsDirectory, includingPropertiesForKeys: nil) {
            for dir in dirs {
                let file = dir.appendingPathComponent("lesson.json")
                guard let data = try? Data(contentsOf: file) else { continue }
                do {
                    loaded.append(try JSONDecoder().decode(Lesson.self, from: data))
                } catch {
                    print("Skipping unreadable lesson at \(file.path): \(error)")
                }
            }
        }
        lessons = loaded
        // Lessons whose collection vanished go to the default collection
        let known = Set(collections.map(\.id))
        for lesson in lessons where !known.contains(lesson.collectionID) {
            var moved = lesson
            moved.collectionID = defaultCollection().id
            update(moved)
        }
        sortLessons()
    }

    private func write(_ lesson: Lesson) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(lesson)
        try data.write(to: folder(for: lesson.id).appendingPathComponent("lesson.json"), options: .atomic)
    }

    private func saveCollections() {
        guard let data = try? JSONEncoder().encode(collections) else { return }
        try? data.write(to: collectionsFile, options: .atomic)
    }

    private func sortLessons() {
        let rank = Dictionary(uniqueKeysWithValues: collections.enumerated().map { ($1.id, $0) })
        lessons.sort {
            let a = rank[$0.collectionID] ?? .max, b = rank[$1.collectionID] ?? .max
            return a != b ? a < b : $0.order < $1.order
        }
    }

    // MARK: - Offline Lexicon

    private func preloadLexicon() {
        Task.detached(priority: .utility) {
            let loaded = Self.decodeLexicon()
            await MainActor.run {
                self.lexicon = loaded
                self.isLexiconReady = loaded != nil
            }
        }
    }

    nonisolated private static func decodeLexicon() -> Lexicon? {
        guard let url = Bundle.main.url(forResource: "lexicon", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Lexicon.self, from: data)
    }

    var lexiconEntries: [String: LexiconEntry] {
        lexicon?.entries ?? [:]
    }

    func lookup(_ rawWord: String) -> WordLookup? {
        guard let lexicon else { return nil }
        let word = rawWord.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet.letters.inverted)
        guard !word.isEmpty else { return nil }

        var candidates = [word]
        if let stripped = word.range(of: #"'(s|t|re|ve|d|ll|m)$"#, options: .regularExpression) {
            candidates.append(String(word[..<stripped.lowerBound]))
        }
        if word.contains("-") {
            candidates += word.split(separator: "-").map(String.init)
        }

        for key in candidates {
            if let entry = lexicon.entries[key] {
                if let lemmaKey = entry.l, let lemma = lexicon.entries[lemmaKey] {
                    // "realised": the form's own line is often just "realise的过去分词"
                    let formOnly = entry.t.allSatisfy { $0.contains("的过去") || $0.contains("的复数") || $0.contains("的现在分词") || $0.contains("的第三人称") || $0.contains("的比较级") || $0.contains("的最高级") }
                    return WordLookup(headword: key, phonetic: entry.p.isEmpty ? lemma.p : entry.p,
                                      senses: formOnly ? lemma.t : entry.t, lemma: lemmaKey,
                                      isOxford3000: (lemma.o ?? entry.o) == 1, tags: lemma.x ?? entry.x)
                }
                return WordLookup(headword: key, phonetic: entry.p, senses: entry.t, lemma: nil,
                                  isOxford3000: entry.o == 1, tags: entry.x)
            }
            if let lemmaKey = lexicon.forms[key], let lemma = lexicon.entries[lemmaKey] {
                return WordLookup(headword: key, phonetic: lemma.p, senses: lemma.t, lemma: lemmaKey,
                                  isOxford3000: lemma.o == 1, tags: lemma.x)
            }
        }
        return nil
    }
}
