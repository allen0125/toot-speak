import AVFoundation
import Foundation
import Observation
import UIKit

/// Runs imports, on-device alignment and AI analysis one job at a time and publishes per-lesson status.
/// The queue is saved to disk, so a large batch carries on after the app is closed and reopened.
@MainActor
@Observable
final class ImportCoordinator {
    enum Phase: Equatable {
        case queued
        case aligning(String)
        case analyzing(done: Int, total: Int)
        case failed(String)

        var label: String {
            switch self {
            case .queued: return String(localized: "排队中")
            case .aligning(let s): return s
            case let .analyzing(done, total): return String(localized: "AI 解析 \(done)/\(total)")
            case .failed(let msg): return msg
            }
        }

        var isActive: Bool {
            if case .failed = self { return false }
            return true
        }
    }

    private enum Job: Codable, Equatable {
        case align(String)
        // Older persisted jobs have no grant ID and must never send text.
        case analyze(String, grantID: UUID?)

        var lessonID: String {
            switch self {
            case .align(let id), .analyze(let id, _): return id
            }
        }
    }

    private(set) var phases: [String: Phase] = [:]
    /// Analyses running now, with what the AI is writing
    private(set) var live: [String: LiveAnalysis] = [:]
    private(set) var lastMessage: String?
    /// Non-error outcome to show once (e.g. a course pack was imported)
    var notice: String?
    /// Set while a course pack is being read or written
    private(set) var packActivity: String?

    private let library: LibraryStore
    private let ai: AISettingsStore
    private var queue: [Job] = []
    private var current: Job?
    private var worker: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(library: LibraryStore, ai: AISettingsStore) {
        self.library = library
        self.ai = ai
        restoreQueue()
    }

    /// Lessons still waiting for alignment or analysis (shown while a batch runs).
    var pendingCount: Int {
        Set(queue.map(\.lessonID) + (current.map { [$0.lessonID] } ?? [])).count
    }

    func phase(for lessonID: String) -> Phase? {
        phases[lessonID]
    }

    func liveAnalysis(for lessonID: String) -> LiveAnalysis? {
        live[lessonID]
    }

    // MARK: - Public entry points

    /// Copies files into the library right away (security-scoped URLs expire), then queues processing.
    /// `progress` is called after each file with the number handled so far.
    @discardableResult
    func importItems(_ items: [ImportItem], into collectionID: String, analysisGrantID: UUID?,
                     progress: (Int) -> Void = { _ in }) async -> [String] {
        var created: [String] = []
        for (i, item) in items.enumerated() {
            do {
                let lesson = try await createLesson(from: item, collectionID: collectionID)
                created.append(lesson.id)
                phases[lesson.id] = .queued
                queue.append(.align(lesson.id))
                if let analysisGrantID, ai.sharingGrant?.id == analysisGrantID {
                    queue.append(.analyze(lesson.id, grantID: analysisGrantID))
                }
                saveQueue()
                startWorker()
            } catch {
                lastMessage = String(localized: "「\(item.title)」导入失败：\(error.localizedDescription)")
            }
            progress(i + 1)
        }
        return created
    }

    // MARK: - Course packs

    /// Writes a collection with its lessons, notes and audio to a `.tootpack` in the temporary folder.
    func exportPack(collectionID: String) async throws -> URL {
        guard let collection = library.collection(id: collectionID) else { throw CoursePack.PackError.damaged(String(localized: "合集不存在")) }
        let lessons = library.lessons(in: collectionID)
        guard !lessons.isEmpty else { throw CoursePack.PackError.damaged(String(localized: "合集里还没有课程")) }
        packActivity = String(localized: "正在打包「\(collection.name)」…")
        defer { packActivity = nil }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let sources = try lessons.map {
            CoursePack.Source(lessonID: $0.id, json: try encoder.encode($0), audioURL: library.audioURL(for: $0), audioFilename: $0.audioFilename)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let manifest = CoursePack.Manifest(format: CoursePack.formatName, version: CoursePack.currentVersion,
                                           generator: "Toot Speak \(version)", createdAt: ISO8601DateFormatter().string(from: Date()),
                                           collection: .init(id: collection.id, name: collection.name), lessons: lessons.map(\.id))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = collection.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        let url = dir.appendingPathComponent("\(safeName).\(CoursePack.fileExtension)")
        try await Task.detached(priority: .userInitiated) {
            try CoursePack.write(manifest, lessons: sources, to: url)
        }.value
        return url
    }

    /// Imports a `.tootpack`. Lessons keep their IDs: ones already in the library are updated in place
    /// (and keep their progress, collection and position), new ones join the pack's collection.
    @discardableResult
    func importPack(_ url: URL) async -> Bool {
        let grantID = ai.automaticAnalysisGrantID
        packActivity = String(localized: "正在导入课程包…")
        defer { packActivity = nil }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("pack-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: work)
            // Files opened from AirDrop / other apps arrive as a copy in Documents/Inbox
            if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
        }
        do {
            let contents = try await Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                var result: Result<CoursePack.Contents, Error> = .failure(CoursePack.PackError.notAPack)
                try Self.coordinatedRead(url) { readURL in
                    result = Result { try CoursePack.read(readURL, into: work) }
                }
                return try result.get()
            }.value

            let packCollection = contents.manifest.collection
            let target = library.ensureCollection(id: packCollection.id, name: packCollection.name)
            var added = 0, updated = 0
            for entry in contents.entries {
                var lesson = entry.lesson
                if let existing = library.lesson(id: lesson.id) {
                    lesson.collectionID = existing.collectionID
                    lesson.order = existing.order
                    updated += 1
                } else {
                    if target.id != packCollection.id { lesson.order = library.nextOrder(in: target.id) }
                    lesson.collectionID = target.id
                    added += 1
                }
                try library.install(lesson, movingAudioFrom: entry.audioURL)
                // Lessons that were never matched against their audio still get aligned here
                if lesson.alignment == nil || lesson.alignment?.method == .lrc || lesson.alignment?.method == .estimated {
                    realign(lesson.id)
                }
                if lesson.analysis == nil, let grantID, grantID == ai.automaticAnalysisGrantID {
                    analyze(lesson.id, grantID: grantID)
                }
            }
            notice = String(localized: "已导入「\(target.name)」：") + [added > 0 ? String(localized: "新增 \(added) 课") : nil,
                                                                        updated > 0 ? String(localized: "更新 \(updated) 课") : nil]
                .compactMap { $0 }.joined(separator: String(localized: "，"))
            lastMessage = nil
            return true
        } catch {
            lastMessage = String(localized: "课程包导入失败：\(error.localizedDescription)")
            return false
        }
    }

    func realign(_ lessonID: String) {
        enqueue(.align(lessonID))
    }

    func analyze(_ lessonID: String, grantID: UUID) {
        guard ai.sharingGrant?.id == grantID else {
            phases[lessonID] = .failed(AIError.permissionRequired.localizedDescription)
            return
        }
        enqueue(.analyze(lessonID, grantID: grantID))
    }

    private func enqueue(_ job: Job) {
        let id = job.lessonID
        guard current != job, !queue.contains(job) else { return }
        if current?.lessonID != id { phases[id] = .queued }
        queue.append(job)
        saveQueue()
        startWorker()
    }

    // MARK: - Persisted queue

    private var queueFile: URL {
        library.rootURL.appendingPathComponent("pending-jobs.json")
    }

    private func saveQueue() {
        let jobs = (current.map { [$0] } ?? []) + queue
        if jobs.isEmpty {
            try? FileManager.default.removeItem(at: queueFile)
        } else if let data = try? JSONEncoder().encode(jobs) {
            try? data.write(to: queueFile, options: .atomic)
        }
    }

    /// Picks up the jobs an earlier session did not finish, including the one that was running.
    private func restoreQueue() {
        guard let data = try? Data(contentsOf: queueFile),
              let jobs = try? JSONDecoder().decode([Job].self, from: data) else { return }
        queue = jobs.filter { job in
            guard library.lesson(id: job.lessonID) != nil else { return false }
            if case .analyze(_, let grantID) = job { return grantID != nil && grantID == ai.sharingGrant?.id }
            return true
        }
        for job in queue { phases[job.lessonID] = .queued }
        saveQueue()
        startWorker()
    }

    // MARK: - Lesson creation

    private func createLesson(from item: ImportItem, collectionID: String) async throws -> Lesson {
        let id = UUID().uuidString
        let ext = item.audioURL.pathExtension.isEmpty ? "m4a" : item.audioURL.pathExtension.lowercased()
        let audioFilename = "audio.\(ext)"
        let folder = library.folder(for: id)
        let audioDest = folder.appendingPathComponent(audioFilename)
        let transcriptData: Data?
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            transcriptData = try await Task.detached(priority: .userInitiated) {
                try Self.copyIn(item, audioTo: audioDest)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }

        var parsed = ParsedTranscript(title: nil, lines: [])
        if let transcriptData, let textURL = item.transcriptURL {
            parsed = LessonTextParser.parse(LessonTextParser.decode(transcriptData), fileExtension: textURL.pathExtension)
        }
        let duration = (try? await AVURLAsset(url: audioDest).load(.duration).seconds) ?? 0
        let title = item.title.isEmpty ? (parsed.title ?? String(localized: "未命名")) : item.title

        let timed = parsed.hasTimestamps
            ? AudioAligner.lrcTimings(parsed.lines, duration: duration)
            : AudioAligner.estimatedTimings(parsed.lines, duration: duration)
        var lesson = Lesson(
            id: id, collectionID: collectionID, order: library.nextOrder(in: collectionID), title: title, subtitle: "",
            duration: duration, wordCount: 0, nativeWPM: 0, guidingQuestion: nil, audioFilename: audioFilename,
            sentences: [], keyExpressions: [], collocations: [], retellingAnchors: [],
            alignment: parsed.lines.isEmpty ? nil : AlignmentInfo(method: parsed.hasTimestamps ? .lrc : .estimated, coverage: 0)
        )
        (lesson.sentences, lesson.guidingQuestion) = makeSentences(timed, lessonID: id, title: title)
        refreshDerived(&lesson)
        try library.add(lesson)
        return lesson
    }

    /// Copies the audio into the library and returns the transcript's bytes. Reads go through a file
    /// coordinator so files in iCloud Drive or another file provider are downloaded first.
    nonisolated private static func copyIn(_ item: ImportItem, audioTo dest: URL) throws -> Data? {
        let scopes = [item.scopeURL, item.audioURL, item.transcriptURL].compactMap { $0 }
        let granted = scopes.filter { $0.startAccessingSecurityScopedResource() }
        defer { granted.forEach { $0.stopAccessingSecurityScopedResource() } }

        try coordinatedRead(item.audioURL) { url in
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
        }
        var transcript: Data?
        if let textURL = item.transcriptURL {
            try coordinatedRead(textURL) { transcript = try Data(contentsOf: $0) }
        }
        return transcript
    }

    nonisolated private static func coordinatedRead(_ url: URL, _ body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var bodyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            do { try body(readURL) } catch { bodyError = error }
        }
        if let error = coordinationError ?? bodyError { throw error }
    }

    /// Sentences with the spoken opening marked, plus the guiding question found in it.
    private func makeSentences(_ lines: [TimedLine], lessonID: String, title: String) -> ([LessonSentence], String?) {
        let opening = LessonHeuristics.opening(of: lines.map(\.text), title: title)
        let sentences = lines.enumerated().map { i, line in
            let isPreamble = opening.preamble.contains(i)
            return LessonSentence(id: "\(lessonID)-s\(i)", index: i, startTime: line.start, endTime: line.end, text: line.text,
                                  isPreamble: isPreamble,
                                  liaisonHints: isPreamble ? [] : LessonHeuristics.liaisonHints(for: line.text),
                                  grammarNote: isPreamble ? nil : LessonHeuristics.grammarNote(for: line.text))
        }
        return (sentences, opening.question)
    }

    /// Recomputes everything derived locally from text and timings.
    private func refreshDerived(_ lesson: inout Lesson) {
        lesson.wordCount = LessonHeuristics.wordCount(for: lesson)
        lesson.nativeWPM = LessonHeuristics.nativeWPM(for: lesson)
        if lesson.keyExpressions.isEmpty {
            lesson.keyExpressions = LessonHeuristics.keyExpressions(for: lesson, lexicon: library.lexiconEntries)
        }
        if lesson.retellingAnchors.isEmpty {
            lesson.retellingAnchors = LessonHeuristics.retellingAnchors(for: lesson)
        }
    }

    // MARK: - Worker

    private func startWorker() {
        guard worker == nil, !queue.isEmpty else { return }
        // Ask for the background grace period so a batch keeps going briefly after the app is left
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "lesson-processing") { [weak self] in
            self?.endBackgroundTask()
        }
        worker = Task { [weak self] in
            while let self, let job = self.dequeue() {
                await self.run(job)
                self.current = nil
                self.saveQueue()
            }
            self?.worker = nil
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func dequeue() -> Job? {
        guard !queue.isEmpty else { return nil }
        current = queue.removeFirst()
        return current
    }

    private func run(_ job: Job) async {
        switch job {
        case .align(let id): await runAlignment(id)
        case .analyze(let id, let grantID): await runAnalysis(id, grantID: grantID)
        }
    }

    private func runAlignment(_ id: String) async {
        guard let lesson = library.lesson(id: id) else { phases[id] = nil; return }
        phases[id] = .aligning(String(localized: "对齐中…"))
        let url = library.audioURL(for: lesson)
        let lines = lesson.sentences.map { ParsedLine(time: $0.startTime, text: $0.text) }
        let outcome = await AudioAligner.align(audioURL: url, lines: lines, duration: lesson.duration) { [weak self] status in
            Task { @MainActor in
                if case .aligning = self?.phases[id] { self?.phases[id] = .aligning(status) }
            }
        }
        guard var updated = library.lesson(id: id) else { return }
        if updated.sentences.isEmpty || updated.sentences.count != outcome.lines.count {
            // Audio-only import (or a transcript that changed shape): lines come from recognition
            let rebuilt = makeSentences(outcome.lines, lessonID: id, title: updated.title)
            updated.sentences = rebuilt.0
            if updated.analysis == nil { updated.guidingQuestion = rebuilt.1 }
            updated.keyExpressions = []
            updated.retellingAnchors = []
        } else {
            for i in updated.sentences.indices {
                updated.sentences[i].startTime = outcome.lines[i].start
                updated.sentences[i].endTime = outcome.lines[i].end
            }
        }
        updated.alignment = outcome.info
        refreshDerived(&updated)
        library.update(updated)
        if updated.sentences.isEmpty {
            phases[id] = .failed(String(localized: "没有识别到可学习的英语内容"))
        } else {
            phases[id] = queue.contains { $0.lessonID == id } ? .queued : nil
        }
    }

    private func runAnalysis(_ id: String, grantID: UUID?) async {
        guard let lesson = library.lesson(id: id) else { phases[id] = nil; return }
        guard let grantID, let grant = ai.sharingGrant, grant.id == grantID else {
            phases[id] = .failed(AIError.permissionRequired.localizedDescription)
            return
        }
        guard let config = ai.resolved else {
            phases[id] = .failed(AIError.notConfigured.localizedDescription)
            return
        }
        guard config.recipient == grant.recipient else {
            phases[id] = .failed(AIError.permissionRequired.localizedDescription)
            return
        }
        guard !lesson.sentences.isEmpty else {
            phases[id] = .failed(String(localized: "这一课还没有文本可以解析"))
            return
        }
        phases[id] = .analyzing(done: 0, total: 1)
        let level = ai.explanationLevel == 0 ? nil : ai.explanationLevel
        let liveState = LiveAnalysis()
        live[id] = liveState
        // The reply streams in token by token: keep the events in order on the way to the main actor
        let (events, sink) = AsyncStream.makeStream(of: LessonAnalyzer.LiveEvent.self)
        let consumer = Task { @MainActor in
            for await event in events { liveState.apply(event) }
        }
        // The on-device model stops when the app leaves the foreground, so keep the screen on
        let keepAwake = config.wire == .onDevice && !UIApplication.shared.isIdleTimerDisabled
        if keepAwake { UIApplication.shared.isIdleTimerDisabled = true }
        do {
            let client = AIClient(config: config, send: { [ai] request in
                try await ai.sendLessonRequest(request, grantID: grantID)
            })
            let analyzed = try await LessonAnalyzer.analyze(lesson, client: client, levelOverride: level,
                                                            concurrency: ai.maxConcurrency,
                                                            live: { sink.yield($0) }) { [weak self] done, total in
                Task { @MainActor in
                    guard case .analyzing = self?.phases[id] else { return }
                    self?.phases[id] = .analyzing(done: done, total: total)
                    liveState.setProgress(done: done, total: total)
                }
            }
            // Keep timings that may have changed while the AI was working
            var merged = analyzed
            if let latest = library.lesson(id: id), latest.sentences.count == merged.sentences.count {
                for i in merged.sentences.indices {
                    merged.sentences[i].startTime = latest.sentences[i].startTime
                    merged.sentences[i].endTime = latest.sentences[i].endTime
                }
                merged.alignment = latest.alignment
                merged.collectionID = latest.collectionID
                merged.title = latest.title
            }
            library.update(merged)
            phases[id] = nil
        } catch {
            phases[id] = .failed(String(localized: "解析失败：\(error.localizedDescription)"))
        }
        sink.finish()
        consumer.cancel()
        live[id] = nil
        if keepAwake { UIApplication.shared.isIdleTimerDisabled = false }
    }
}
