import Foundation
import Observation
import SwiftUI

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

    private(set) var progressByLesson: [String: LessonProgress] = [:]
    private(set) var dailyLogs: [String: DailyActivityLog] = [:]
    private(set) var vocabulary: [VocabularyItem] = []

    var selectedTheme: AppAtmosphereTheme {
        didSet { defaults.set(selectedTheme.rawValue, forKey: themeKey) }
    }

    /// iOS 27 signature customizable frosted glass diffusion slider (0.0 ultra-clear ... 1.0 dense frosted)
    var glassFrostIntensity: Double {
        didSet { defaults.set(glassFrostIntensity, forKey: frostKey) }
    }

    var dailyGoalMinutes: Int {
        didSet { defaults.set(dailyGoalMinutes, forKey: dailyGoalKey) }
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
        let savedTheme = defaults.string(forKey: themeKey).flatMap(AppAtmosphereTheme.init(rawValue:)) ?? .obsidianAurora
        self.selectedTheme = savedTheme

        if defaults.object(forKey: frostKey) != nil {
            self.glassFrostIntensity = defaults.double(forKey: frostKey)
        } else {
            self.glassFrostIntensity = 0.56
        }

        let goal = defaults.integer(forKey: dailyGoalKey)
        self.dailyGoalMinutes = goal > 0 ? goal : 25

        self.lastActiveLessonID = defaults.string(forKey: lastLessonKey) ?? ""

        loadPersistedState()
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
        var entry = dailyLogs[key] ?? DailyActivityLog(dateKey: key)
        entry.totalSeconds += seconds
        entry.stageSeconds[stage.rawValue, default: 0] += seconds
        entry.lessonsStudied.insert(lessonID)
        dailyLogs[key] = entry

        var lp = progress(for: lessonID)
        lp.lastStudiedAt = Date()
        progressByLesson[lessonID] = lp

        saveDailyLogs()
        saveProgress()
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
        saveProgress()
    }

    func recordSentenceDictated(
        lessonID: String,
        sentenceID: String,
        totalContentSentences: Int,
        evaluation: DictationEvaluation
    ) {
        let key = dateKey()
        var entry = dailyLogs[key] ?? DailyActivityLog(dateKey: key)
        entry.sentencesDictated += 1
        entry.lessonsStudied.insert(lessonID)
        dailyLogs[key] = entry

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

        saveDailyLogs()
        saveProgress()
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
        var entry = dailyLogs[key] ?? DailyActivityLog(dateKey: key)
        entry.recitationCount += 1
        entry.lessonsStudied.insert(lessonID)
        dailyLogs[key] = entry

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
        var entry = dailyLogs[key] ?? DailyActivityLog(dateKey: key)
        entry.retellingCount += 1
        entry.lessonsStudied.insert(lessonID)
        dailyLogs[key] = entry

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
    }

    func bumpVocabularyMastery(_ item: VocabularyItem) {
        guard let idx = vocabulary.firstIndex(where: { $0.id == item.id }) else { return }
        vocabulary[idx].reviewCount += 1
        vocabulary[idx].masteryScore = (vocabulary[idx].masteryScore + 1) % 4
        saveVocabulary()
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
            self.dailyLogs = decoded
        }
        if let data = defaults.data(forKey: vocabKey),
           let decoded = try? JSONDecoder().decode([VocabularyItem].self, from: data) {
            self.vocabulary = decoded
        }
    }

    private func saveProgress() {
        if let data = try? JSONEncoder().encode(progressByLesson) {
            defaults.set(data, forKey: progressKey)
        }
    }

    private func saveDailyLogs() {
        if let data = try? JSONEncoder().encode(dailyLogs) {
            defaults.set(data, forKey: dailyLogsKey)
        }
    }

    private func saveVocabulary() {
        if let data = try? JSONEncoder().encode(vocabulary) {
            defaults.set(data, forKey: vocabKey)
        }
    }
}
