import Foundation

/// Runs the two-pass AI analysis of a lesson and folds the results into it:
/// 1. overview — Chinese title, level, preamble lines, guiding question, text fixes, collocations, retelling cues
/// 2. per-line notes in chunks (in parallel) — translation, structure, usage points, connected speech
enum LessonAnalyzer {
    static let chunkSize = 10
    private static let speechLabels: Set<String> = ["连读", "失爆", "弱读", "重音", "语调", "发音", "省音", "同化", "停顿"]
    private static let categories: Set<String> = ["短语动词", "固定表达", "动名搭配", "介词短语", "句型"]

    struct Overview: Decodable {
        var title_translation: String?
        var level: Int?
        var preamble_ids: [String]?
        var guiding_question: String?
        var text_fixes: [TextFix]?
        var collocations: [RawCollocation]?
        var retelling_anchors: [String]?
    }
    struct TextFix: Decodable { var id: String; var text: String }
    struct RawCollocation: Decodable {
        var phrase: String; var ipa: String?; var category: String?
        var meaning: String?; var usage: String?; var sentence_id: String?
    }
    struct NotesReply: Decodable { var sentences: [RawNote] }
    struct RawNote: Decodable {
        var id: String; var translation: String?; var structure: String?
        var points: [String]?; var speech: [String]?
    }

    /// What the requests are writing, for a live view. Step 0 is the overview, step n the n-th notes chunk.
    enum LiveEvent: Sendable {
        /// A request began (again, after a split, a retry or an interruption): its text starts over
        case started(step: Int, lineIDs: [String])
        case text(step: Int, String)
    }

    /// `progress(done, total)` counts finished requests (overview + chunks).
    static func analyze(
        _ input: Lesson,
        client: AIClient,
        levelOverride: Int?,
        concurrency: Int,
        live: (@Sendable (LiveEvent) -> Void)? = nil,
        progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> Lesson {
        var lesson = input
        let estimatedChunks = max(1, Int(ceil(Double(lesson.sentences.count) / Double(client.config.localModel?.notesChunkSize ?? chunkSize))))
        progress(0, estimatedChunks + 1)

        // Pass 1
        let onDevice = client.config.wire == .onDevice
        let overview: Overview = try await requestJSON(client: streaming(client, step: 0, lineIDs: [], live: live),
                                                       system: AnalysisPrompts.overviewSystem,
                                                       user: AnalysisPrompts.overviewUser(title: lesson.title, lines: lesson.sentences),
                                                       schema: onDevice ? AnalysisPrompts.overviewSchema(lineIDs: lesson.sentences.map(\.id))
                                                                        : AnalysisPrompts.overviewSchema)
        let fixes = applyOverview(overview, to: &lesson)
        let level = levelOverride.flatMap { (1...4).contains($0) ? $0 : nil } ?? min(4, max(1, overview.level ?? 2))

        // Pass 2. Small on-device models write better notes for a few lines at a time.
        let content = lesson.contentSentences
        let chunkSize = client.config.localModel?.notesChunkSize ?? Self.chunkSize
        let chunks = stride(from: 0, to: content.count, by: chunkSize).map { Array(content[$0..<min($0 + chunkSize, content.count)]) }
        let total = chunks.count + 1
        progress(1, total)
        let allLines = lesson.sentences
        let system = AnalysisPrompts.notesSystem(level: level)
        var notes: [String: SentenceNotes] = [:]
        var finished = 1
        // One model on one GPU: parallel requests would only queue up
        let concurrency = client.config.wire == .onDevice ? 1 : concurrency

        try await withThrowingTaskGroup(of: [String: SentenceNotes].self) { group in
            var next = 0
            func launch() {
                guard next < chunks.count else { return }
                let chunk = chunks[next]
                next += 1
                let step = next
                group.addTask {
                    try await notesFor(chunk: chunk, allLines: allLines, system: system, client: client, step: step, live: live)
                }
            }
            for _ in 0..<max(1, min(concurrency, chunks.count)) { launch() }
            while let result = try await group.next() {
                notes.merge(result) { a, _ in a }
                finished += 1
                progress(finished, total)
                launch()
            }
        }

        for i in lesson.sentences.indices {
            if let n = notes[lesson.sentences[i].id] {
                lesson.sentences[i].notes = n
            }
        }
        lesson.wordCount = LessonHeuristics.wordCount(for: lesson)
        lesson.nativeWPM = LessonHeuristics.nativeWPM(for: lesson)
        lesson.analysis = AnalysisInfo(provider: client.config.providerName, model: client.config.model, level: level, textFixes: fixes)
        return lesson
    }

    // MARK: - Pass 1 application

    /// Returns the number of text fixes applied.
    private static func applyOverview(_ o: Overview, to lesson: inout Lesson) -> Int {
        if let t = o.title_translation?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            lesson.subtitle = t
        }
        var fixes = 0
        let byID = Dictionary(uniqueKeysWithValues: lesson.sentences.enumerated().map { ($1.id, $0) })
        for fix in o.text_fixes ?? [] {
            guard let i = byID[fix.id] else { continue }
            let fixed = LessonTextParser.clean(fix.text)
            let original = lesson.sentences[i].text
            // Only accept small corrections, never rewrites
            guard !fixed.isEmpty, fixed != original, similarity(original, fixed) >= 0.85 else { continue }
            lesson.sentences[i].text = fixed
            lesson.sentences[i].liaisonHints = LessonHeuristics.liaisonHints(for: fixed)
            lesson.sentences[i].grammarNote = LessonHeuristics.grammarNote(for: fixed)
            fixes += 1
        }
        if let ids = o.preamble_ids {
            let set = Set(ids)
            // Never hide the whole passage
            if lesson.sentences.contains(where: { !set.contains($0.id) }) {
                for i in lesson.sentences.indices {
                    lesson.sentences[i].isPreamble = set.contains(lesson.sentences[i].id)
                }
            }
        }
        if let q = o.guiding_question?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            lesson.guidingQuestion = q
        }
        let validIDs = Set(lesson.sentences.map(\.id))
        var seen = Set<String>()
        lesson.collocations = (o.collocations ?? []).compactMap { c in
            let phrase = c.phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty, !seen.contains(phrase.lowercased()), let sid = c.sentence_id, validIDs.contains(sid) else { return nil }
            seen.insert(phrase.lowercased())
            var ipa = (c.ipa ?? "").trimmingCharacters(in: .whitespaces)
            if !ipa.isEmpty && !ipa.hasPrefix("/") { ipa = "/\(ipa)/" }
            let category = categories.contains(c.category ?? "") ? c.category! : "固定表达"
            return Collocation(phrase: phrase, ipa: ipa, category: category, meaning: c.meaning ?? "", usage: c.usage ?? "", sentenceID: sid)
        }.prefix(10).map { $0 }
        let anchors = (o.retelling_anchors ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        lesson.retellingAnchors = anchors.isEmpty ? LessonHeuristics.retellingAnchors(for: lesson) : Array(anchors.prefix(3))
        return fixes
    }

    // MARK: - Pass 2

    /// Tags a request's stream events with its step and lines
    private static func streaming(_ client: AIClient, step: Int, lineIDs: [String],
                                  live: (@Sendable (LiveEvent) -> Void)?) -> AIClient {
        guard let live else { return client }
        var tagged = client
        tagged.onStream = { event in
            switch event {
            case .started: live(.started(step: step, lineIDs: lineIDs))
            case .text(let text): live(.text(step: step, text))
            }
        }
        return tagged
    }

    private static func notesFor(chunk: [LessonSentence], allLines: [LessonSentence], system: String, client: AIClient,
                                 step: Int, live: (@Sendable (LiveEvent) -> Void)?) async throws -> [String: SentenceNotes] {
        let ids = chunk.map(\.id)
        let onDevice = client.config.wire == .onDevice
        let reply: NotesReply
        do {
            reply = try await requestJSON(client: streaming(client, step: step, lineIDs: ids, live: live), system: system,
                                          user: AnalysisPrompts.notesUser(allLines: allLines, targetIDs: ids),
                                          schema: onDevice ? AnalysisPrompts.notesSchema(targetIDs: ids) : AnalysisPrompts.notesSchema)
        } catch AIError.truncated where chunk.count > 1 {
            // Output limit hit: split the chunk and try again
            let half = chunk.count / 2
            let a = try await notesFor(chunk: Array(chunk[..<half]), allLines: allLines, system: system, client: client, step: step, live: live)
            let b = try await notesFor(chunk: Array(chunk[half...]), allLines: allLines, system: system, client: client, step: step, live: live)
            return a.merging(b) { x, _ in x }
        }
        var out: [String: SentenceNotes] = [:]
        let wanted = Set(ids)
        for raw in reply.sentences where wanted.contains(raw.id) {
            out[raw.id] = sanitize(raw)
        }
        // One retry for lines the model skipped
        let missing = chunk.filter { out[$0.id] == nil }
        if !missing.isEmpty && missing.count < chunk.count {
            let missingIDs = missing.map(\.id)
            if let retry: NotesReply = try? await requestJSON(client: streaming(client, step: step, lineIDs: missingIDs, live: live),
                                                              system: system,
                                                              user: AnalysisPrompts.notesUser(allLines: allLines, targetIDs: missingIDs),
                                                              schema: onDevice ? AnalysisPrompts.notesSchema(targetIDs: missingIDs) : AnalysisPrompts.notesSchema) {
                for raw in retry.sentences where wanted.contains(raw.id) && out[raw.id] == nil {
                    out[raw.id] = sanitize(raw)
                }
            }
        }
        return out
    }

    private static func sanitize(_ raw: RawNote) -> SentenceNotes {
        // Small models sometimes carry JSON punctuation into the text ("…遗失”。 ],")
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: #"\s*\]\s*,?\s*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let points = (raw.points ?? []).map(clean).filter { !$0.isEmpty }
        let speech = (raw.speech ?? []).map(clean).filter { cue in
            let label = cue.components(separatedBy: "：").first ?? ""
            return speechLabels.contains(label) && cue.contains("：")
        }
        return SentenceNotes(translation: (raw.translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                             structure: (raw.structure ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                             points: Array(points.prefix(3)), speech: Array(speech.prefix(2)))
    }

    // MARK: - JSON round trip with one repair attempt

    private static func requestJSON<T: Decodable>(client: AIClient, system: String, user: String, schema: [String: Any]) async throws -> T {
        let text = try await client.complete(system: system, user: user, schema: schema)
        if let value: T = decode(text) { return value }
        let repaired = try await client.complete(
            system: system,
            user: user + "\n\n上一次的输出不是合法的 JSON。请只输出一个符合要求的 JSON 对象，不要任何其他文字。",
            schema: schema)
        if let value: T = decode(repaired) { return value }
        throw AIError.invalidJSON(String(repaired.prefix(120)))
    }

    private static func decode<T: Decodable>(_ text: String) -> T? {
        guard let data = JSONExtraction.object(from: text) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Character-level similarity (0…1) used to reject rewrites disguised as typo fixes.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a.lowercased()), y = Array(b.lowercased())
        guard !x.isEmpty || !y.isEmpty else { return 1 }
        var prev = Array(0...y.count)
        for i in 1...max(1, x.count) where !x.isEmpty {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in stride(from: 1, through: y.count, by: 1) {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }
}
