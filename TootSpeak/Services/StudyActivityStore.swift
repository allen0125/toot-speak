import Foundation
import Observation
import SwiftUI

/// A change made on this device that iCloud sync should upload.
enum StudySyncChange: Sendable {
    case progress(String)
    case vocabularySaved(String)
    case vocabularyDeleted(String)
    /// This device's log for the day (`yyyy-MM-dd`)
    case dayLog(String)
    case settings
}

@MainActor
@Observable
final class StudyActivityStore {
    private let defaults = UserDefaults.standard

    private let progressKey = "nceflow.lessonProgress.v1"
    private let dailyLogsKey = "nceflow.dailyActivity.v1"
    private let vocabKey = "nceflow.vocabulary.v1"
    private let themeKey = "nceflow.theme.v1"
    private let frostKey = "nceflow.glassFrost.v1"
    private let dailyGoalKey = "nceflow.dailyGoalMinutes.v1"
    private let lastLessonKey = "nceflow.lastLessonID.v1"
    private let otherDevicesLogsKey = "nceflow.dailyActivity.otherDevices.v1"
    private let deviceIDKey = "nceflow.deviceID.v1"

    private(set) var progressByLesson: [String: LessonProgress] = [:]
    /// Daily logs of every device added together (what the dashboard shows)
    private(set) var dailyLogs: [String: DailyActivityLog] = [:]
    private(set) var vocabulary: [VocabularyItem] = []

    /// This device's own daily logs: the ones it uploads
    @ObservationIgnored private(set) var ownDailyLogs: [String: DailyActivityLog] = [:]
    /// Logs other devices uploaded, by device ID
    @ObservationIgnored private var otherDevicesLogs: [String: [String: DailyActivityLog]] = [:]
    /// Names this install's daily-log records in iCloud
    @ObservationIgnored let deviceID: String

    /// Told about every local change (not about changes applied from iCloud)
    @ObservationIgnored var onLocalChange: ((StudySyncChange) -> Void)?
    @ObservationIgnored private var isApplyingRemote = false

    var selectedTheme: AppAtmosphereTheme {
        didSet {
            defaults.set(selectedTheme.rawValue, forKey: themeKey)
            settingsChanged()
        }
    }

    /// iOS 27 signature customizable frosted glass diffusion slider (0.0 ultra-clear ... 1.0 dense frosted)
    var glassFrostIntensity: Double {
        didSet {
            defaults.set(glassFrostIntensity, forKey: frostKey)
            settingsChanged()
        }
    }

    var dailyGoalMinutes: Int {
        didSet {
            defaults.set(dailyGoalMinutes, forKey: dailyGoalKey)
            settingsChanged()
        }
    }

    var lastActiveLessonID: String {
        didSet { defaults.set(lastActiveLessonID, forKey: lastLessonKey) }
    }

    /// Non-destructive preview toggle on the Activity tab so users can inspect a full 16-week heatmap
    var isPreviewingDemoHeatmap: Bool = false

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init() {
        let savedTheme = defaults.string(forKey: themeKey).flatMap(AppAtmosphereTheme.init(rawValue:)) ?? AppAtmosphereTheme.defaultTheme
        self.selectedTheme = savedTheme

        if defaults.object(forKey: frostKey) != nil {
            self.glassFrostIntensity = defaults.double(forKey: frostKey)
        } else {
            self.glassFrostIntensity = 0.56
        }

        let goal = defaults.integer(forKey: dailyGoalKey)
        self.dailyGoalMinutes = goal > 0 ? goal : 25

        self.lastActiveLessonID = defaults.string(forKey: lastLessonKey) ?? ""

        if let saved = defaults.string(forKey: deviceIDKey) {
            self.deviceID = saved
        } else {
            let id = UUID().uuidString
            defaults.set(id, forKey: deviceIDKey)
            self.deviceID = id
        }

        loadPersistedState()
    }

    private func settingsChanged() {
        guard !isApplyingRemote else { return }
        onLocalChange?(.settings)
    }

    // MARK: - Date Keys & Heatmap Access

    func dateKey(for date: Date = Date()) -> String {
        Self.dayFormatter.string(from: date)
    }

    var todayLog: DailyActivityLog {
        let key = dateKey()
        if isPreviewingDemoHeatmap {
            return demoLog(for: Date()) ?? (dailyLogs[key] ?? DailyActivityLog(dateKey: key))
        }
        return dailyLogs[key] ?? DailyActivityLog(dateKey: key)
    }

    func log(for date: Date) -> DailyActivityLog {
        let key = dateKey(for: date)
        if isPreviewingDemoHeatmap, let demo = demoLog(for: date) {
            return demo
        }
        return dailyLogs[key] ?? DailyActivityLog(dateKey: key)
    }

    var todayProgressRatio: Double {
        guard dailyGoalMinutes > 0 else { return 0 }
        let mins = Double(todayLog.totalSeconds) / 60.0
        return min(1.0, mins / Double(dailyGoalMinutes))
    }

    var currentStreakDays: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var streak = 0
        var checkDate = today

        // If today has 0 activity yet, check starting from yesterday so ongoing streak isn't zeroed in morning
        if log(for: today).intensityLevel == 0 {
            guard let yesterday = cal.date(byAdding: .day, value: -1, to: today) else { return 0 }
            checkDate = yesterday
        }

        for _ in 0..<365 {
            let entry = log(for: checkDate)
            if entry.intensityLevel > 0 {
                streak += 1
                guard let prev = cal.date(byAdding: .day, value: -1, to: checkDate) else { break }
                checkDate = prev
            } else {
                break
            }
        }
        return streak
    }

    var longestStreakDays: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var maxStreak = 0
        var running = 0
        for offset in stride(from: 140, through: 0, by: -1) {
            guard let d = cal.date(byAdding: .day, value: -offset, to: today) else { continue }
            if log(for: d).intensityLevel > 0 {
                running += 1
                maxStreak = max(maxStreak, running)
            } else {
                running = 0
            }
        }
        return maxStreak
    }

    var totalStudyMinutesAllTime: Int {
        if isPreviewingDemoHeatmap {
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())
            var sec = 0
            for offset in 0..<112 {
                if let d = cal.date(byAdding: .day, value: -offset, to: today) {
                    sec += log(for: d).totalSeconds
                }
            }
            return Int((Double(sec) / 60.0).rounded())
        }
        let totalSec = dailyLogs.values.reduce(0) { $0 + $1.totalSeconds }
        return Int((Double(totalSec) / 60.0).rounded())
    }

    var totalSentencesDictatedAllTime: Int {
        if isPreviewingDemoHeatmap {
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())
            var count = 0
            for offset in 0..<112 {
                if let d = cal.date(byAdding: .day, value: -offset, to: today) {
                    count += log(for: d).sentencesDictated
                }
            }
            return count
        }
        return dailyLogs.values.reduce(0) { $0 + $1.sentencesDictated }
    }

    var masteredLessonsCount: Int {
        progressByLesson.values.filter(\.isMasteredPiece).count
    }

    func stageTotalMinutes(_ stage: LearningStage) -> Int {
        if isPreviewingDemoHeatmap {
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())
            var sec = 0
            for offset in 0..<112 {
                if let d = cal.date(byAdding: .day, value: -offset, to: today) {
                    sec += log(for: d).stageSeconds[stage.rawValue] ?? 0
                }
            }
            return Int((Double(sec) / 60.0).rounded())
        }
        let sec = dailyLogs.values.reduce(0) { $0 + ($1.stageSeconds[stage.rawValue] ?? 0) }
        return Int((Double(sec) / 60.0).rounded())
    }

    // MARK: - Lesson Progress Mutations

    func progress(for lessonID: String) -> LessonProgress {
        progressByLesson[lessonID] ?? LessonProgress(lessonID: lessonID)
    }

    func recordStudySeconds(_ seconds: Int, stage: LearningStage, lessonID: String) {
        guard seconds > 0 else { return }
        lastActiveLessonID = lessonID

        let key = dateKey()
        var entry = ownDailyLogs[key] ?? DailyActivityLog(dateKey: key)
        entry.totalSeconds += seconds
        entry.stageSeconds[stage.rawValue, default: 0] += seconds
        entry.lessonsStudied.insert(lessonID)
        setOwnLog(entry)

        var lp = progress(for: lessonID)
        lp.lastStudiedAt = Date()
        progressByLesson[lessonID] = lp

        saveDailyLogs(key)
        saveProgress(lessonID)
    }

    func recordBlindListenPass(lessonID: String, comprehension: Int?) {
        var lp = progress(for: lessonID)
        lp.blindListenPasses += 1
        if let comprehension {
            lp.comprehensionLevel = comprehension
        }
        if lp.blindListenPasses >= 2 {
            lp.completedStages.insert(.immersion)
        }
        lp.lastStudiedAt = Date()
        progressByLesson[lessonID] = lp
        recordStudySeconds(20, stage: .immersion, lessonID: lessonID)
    }

    func updateComprehension(lessonID: String, level: Int) {
        var lp = progress(for: lessonID)
        lp.comprehensionLevel = level
        if lp.blindListenPasses >= 1 {
            lp.completedStages.insert(.immersion)
        }
        lp.lastStudiedAt = Date()
        progressByLesson[lessonID] = lp
        saveProgress(lessonID)
    }

    func recordSentenceDictated(
        lessonID: String,
        sentenceID: String,
        totalContentSentences: Int,
        evaluation: DictationEvaluation
    ) {
        let key = dateKey()
        var entry = ownDailyLogs[key] ?? DailyActivityLog(dateKey: key)
        entry.sentencesDictated += 1
        entry.lessonsStudied.insert(lessonID)
        setOwnLog(entry)

        var lp = progress(for: lessonID)
        lp.dictatedSentenceIDs.insert(sentenceID)
        lp.bestDictationAccuracy = max(lp.bestDictationAccuracy, evaluation.accuracy)
        let combinedMissed = Set(lp.missedWords)
            .union(evaluation.missedWeakWords)
            .union(evaluation.missedContentWords)
        lp.missedWords = Array(combinedMissed).sorted()

        let threshold = max(1, Int( ceil(Double(totalContentSentences) * 0.6) ))
        if lp.dictatedSentenceIDs.count >= threshold {
            lp.completedStages.insert(.dictation)
        }
        lp.lastStudiedAt = Date()
        progressByLesson[lessonID] = lp

        saveDailyLogs(key)
        saveProgress(lessonID)
    }

    func markAnalysisCompleted(lessonID: String) {
        var lp = progress(for: lessonID)
        lp.completedStages.insert(.analysis)
        lp.lastStudiedAt = Date()
        progressByLesson[lessonID] = lp
        recordStudySeconds(25, stage: .analysis, lessonID: lessonID)
    }

    func recordRecitationPass(lessonID: String, speedSyncRatio: Double) {
        let key = dateKey()
        var entry = ownDailyLogs[key] ?? DailyActivityLog(dateKey: key)
        entry.recitationCount += 1
        entry.lessonsStudied.insert(lessonID)
        setOwnLog(entry)

        var lp = progress(for: lessonID)
        lp.recitationPasses += 1
        lp.bestRecitationSpeedRatio = max(lp.bestRecitationSpeedRatio, speedSyncRatio)
        lp.completedStages.insert(.recitation)
        lp.lastStudiedAt = Date()
        progressByLesson[lessonID] = lp

        recordStudySeconds(30, stage: .recitation, lessonID: lessonID)
    }

    func recordRetellingSubmission(lessonID: String, draft: String, score: Int) {
        let key = dateKey()
        var entry = ownDailyLogs[key] ?? DailyActivityLog(dateKey: key)
        entry.retellingCount += 1
        entry.lessonsStudied.insert(lessonID)
        setOwnLog(entry)

        var lp = progress(for: lessonID)
        lp.retellingDraft = draft
        lp.bestRetellingScore = max(lp.bestRetellingScore, score)
        if score >= 55 {
            lp.completedStages.insert(.retelling)
        }
        lp.lastStudiedAt = Date()
        progressByLesson[lessonID] = lp

        recordStudySeconds(45, stage: .retelling, lessonID: lessonID)
    }

    // MARK: - Vocabulary Vault

    func isWordSaved(_ term: String, lessonID: String) -> Bool {
        let id = "\(term.lowercased())-\(lessonID)"
        return vocabulary.contains { $0.id == id }
    }

    func toggleSaveVocabulary(
        term: String,
        pos: String,
        phonetic: String,
        meaning: String,
        contextSentence: String,
        lesson: Lesson,
        collectionName: String? = nil
    ) {
        let id = "\(term.lowercased())-\(lesson.id)"
        if let idx = vocabulary.firstIndex(where: { $0.id == id }) {
            vocabulary.remove(at: idx)
            saveVocabulary()
            onLocalChange?(.vocabularyDeleted(id))
            return
        } else {
            let item = VocabularyItem(
                term: term,
                pos: pos,
                phonetic: phonetic,
                meaning: meaning,
                contextSentence: contextSentence,
                lessonID: lesson.id,
                lessonTitle: lesson.title,
                collectionName: collectionName
            )
            vocabulary.insert(item, at: 0)
        }
        saveVocabulary()
        onLocalChange?(.vocabularySaved(id))
    }

    func bumpVocabularyMastery(_ item: VocabularyItem) {
        guard let idx = vocabulary.firstIndex(where: { $0.id == item.id }) else { return }
        vocabulary[idx].reviewCount += 1
        vocabulary[idx].masteryScore = (vocabulary[idx].masteryScore + 1) % 4
        saveVocabulary()
        onLocalChange?(.vocabularySaved(item.id))
    }

    // MARK: - Demo Preview Generator (Non-destructive)

    private func demoLog(for date: Date) -> DailyActivityLog? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let target = cal.startOfDay(for: date)
        guard let daysAgo = cal.dateComponents([.day], from: target, to: today).day, daysAgo >= 0 else {
            return nil
        }
        let key = dateKey(for: target)
        // Deterministic organic habit curve with strong recent 19-day streak
        let seed = (daysAgo * 37 + 13) % 100
        if daysAgo > 18 && (seed < 24 || daysAgo % 9 == 4) {
            return DailyActivityLog(dateKey: key)
        }
        let mins = 14 + (seed % 38) + (daysAgo < 7 ? 10 : 0)
        let secs = mins * 60
        let dictCount = 6 + (seed % 19)
        return DailyActivityLog(
            dateKey: key,
            totalSeconds: secs,
            stageSeconds: [
                LearningStage.immersion.rawValue: Int(Double(secs) * 0.16),
                LearningStage.dictation.rawValue: Int(Double(secs) * 0.34),
                LearningStage.analysis.rawValue: Int(Double(secs) * 0.18),
                LearningStage.recitation.rawValue: Int(Double(secs) * 0.20),
                LearningStage.retelling.rawValue: Int(Double(secs) * 0.12)
            ],
            sentencesDictated: dictCount,
            recitationCount: 1 + (seed % 3),
            retellingCount: seed % 2,
            lessonsStudied: ["b2-\(String(format: "%02d", (daysAgo % 24) + 1))"]
        )
    }

    // MARK: - Persistence Helpers

    private func loadPersistedState() {
        if let data = defaults.data(forKey: progressKey),
           let decoded = try? JSONDecoder().decode([String: LessonProgress].self, from: data) {
            self.progressByLesson = decoded
        }
        if let data = defaults.data(forKey: dailyLogsKey),
           let decoded = try? JSONDecoder().decode([String: DailyActivityLog].self, from: data) {
            self.ownDailyLogs = decoded
        }
        if let data = defaults.data(forKey: otherDevicesLogsKey),
           let decoded = try? JSONDecoder().decode([String: [String: DailyActivityLog]].self, from: data) {
            self.otherDevicesLogs = decoded
        }
        rebuildDailyLogs()
        if let data = defaults.data(forKey: vocabKey),
           let decoded = try? JSONDecoder().decode([VocabularyItem].self, from: data) {
            self.vocabulary = decoded
        }
    }

    private func saveProgress(_ changedLessonID: String? = nil) {
        if let data = try? JSONEncoder().encode(progressByLesson) {
            defaults.set(data, forKey: progressKey)
        }
        if let changedLessonID { onLocalChange?(.progress(changedLessonID)) }
    }

    private func saveDailyLogs(_ changedDateKey: String? = nil) {
        if let data = try? JSONEncoder().encode(ownDailyLogs) {
            defaults.set(data, forKey: dailyLogsKey)
        }
        if let changedDateKey { onLocalChange?(.dayLog(changedDateKey)) }
    }

    private func saveOtherDevicesLogs() {
        if let data = try? JSONEncoder().encode(otherDevicesLogs) {
            defaults.set(data, forKey: otherDevicesLogsKey)
        }
    }

    private func setOwnLog(_ entry: DailyActivityLog) {
        ownDailyLogs[entry.dateKey] = entry
        dailyLogs[entry.dateKey] = combinedLog(entry.dateKey)
    }

    private func combinedLog(_ key: String) -> DailyActivityLog? {
        let parts = ([ownDailyLogs[key]] + otherDevicesLogs.values.map { $0[key] }).compactMap { $0 }
        guard let first = parts.first else { return nil }
        return parts.dropFirst().reduce(first) { $0.adding($1) }
    }

    private func rebuildDailyLogs() {
        let keys = Set(ownDailyLogs.keys).union(otherDevicesLogs.values.flatMap(\.keys))
        var all: [String: DailyActivityLog] = [:]
        for key in keys { all[key] = combinedLog(key) }
        dailyLogs = all
    }

    // MARK: - Changes from iCloud
    //
    // These never call `onLocalChange` for what they apply. They return true when the local copy
    // holds more than the server's, so sync uploads the merged result.

    @discardableResult
    func applyRemoteProgress(_ remote: LessonProgress) -> Bool {
        let local = progressByLesson[remote.lessonID]
        let merged = local.map { $0.merged(with: remote) } ?? remote
        progressByLesson[remote.lessonID] = merged
        saveProgress()
        return merged != remote
    }

    func applyRemoteProgressDeletion(_ lessonID: String) {
        progressByLesson[lessonID] = nil
        saveProgress()
    }

    @discardableResult
    func applyRemoteVocabulary(_ remote: VocabularyItem) -> Bool {
        if let idx = vocabulary.firstIndex(where: { $0.id == remote.id }) {
            let merged = vocabulary[idx].merged(with: remote)
            vocabulary[idx] = merged
            saveVocabulary()
            return merged != remote
        }
        let at = vocabulary.firstIndex { $0.addedAt < remote.addedAt } ?? vocabulary.endIndex
        vocabulary.insert(remote, at: at)
        saveVocabulary()
        return false
    }

    /// Removes the words whose record key (see `SyncItem.key`) matches.
    func applyRemoteVocabularyDeletion(recordKey: String) {
        vocabulary.removeAll { SyncItem.key($0.id) == recordKey }
        saveVocabulary()
    }

    /// Another device's log for a day, or this device's own log coming back after a reinstall of sync state.
    @discardableResult
    func applyRemoteDayLog(_ remote: DailyActivityLog, device: String) -> Bool {
        let key = remote.dateKey
        var uploadOwn = false
        if device == deviceID {
            let merged = ownDailyLogs[key].map { $0.union(remote) } ?? remote
            uploadOwn = merged != remote
            ownDailyLogs[key] = merged
            saveDailyLogs()
        } else {
            otherDevicesLogs[device, default: [:]][key] = remote
            saveOtherDevicesLogs()
        }
        dailyLogs[key] = combinedLog(key)
        return uploadOwn
    }

    func applyRemoteDayLogDeletion(deviceKey: String, dateKey: String) {
        for device in otherDevicesLogs.keys where SyncItem.key(device) == deviceKey {
            otherDevicesLogs[device]?[dateKey] = nil
        }
        saveOtherDevicesLogs()
        dailyLogs[dateKey] = combinedLog(dateKey)
    }

    func applyRemoteSettings(theme: String?, frost: Double?, goal: Int?) {
        isApplyingRemote = true
        defer { isApplyingRemote = false }
        if let theme = theme.flatMap(AppAtmosphereTheme.init(rawValue:)), theme != selectedTheme { selectedTheme = theme }
        if let frost, frost != glassFrostIntensity { glassFrostIntensity = frost }
        if let goal, goal > 0, goal != dailyGoalMinutes { dailyGoalMinutes = goal }
    }

    private func saveVocabulary() {
        if let data = try? JSONEncoder().encode(vocabulary) {
            defaults.set(data, forKey: vocabKey)
        }
    }
}
