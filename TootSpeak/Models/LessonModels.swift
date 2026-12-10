import Foundation
import SwiftUI

// MARK: - Library Data Models
//
// Everything a learner studies comes from their own imports: an audio file plus an optional
// LRC / plain-text transcript. Timings are re-aligned on device; study notes come from the
// AI provider configured in Settings. Nothing course-specific is bundled with the app.

struct LessonCollection: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var createdAt: Date = Date()
    /// Made on this device to hold lessons whose collection has not arrived (yet) from iCloud.
    /// It is not uploaded until the learner renames it.
    var isPlaceholder: Bool? = nil
}

/// How the sentence timings were obtained.
struct AlignmentInfo: Codable, Hashable, Sendable {
    enum Method: String, Codable, Sendable {
        case speech      // on-device speech recognition matched against the transcript
        case transcript  // no transcript imported: lines come from speech recognition itself
        case lrc         // LRC timestamps kept as imported (recognition unavailable or unreliable)
        case estimated   // plain text without timestamps and no recognition: evenly spread
    }
    var method: Method
    /// Share of transcript words that were matched to recognised speech (0…1)
    var coverage: Double
    /// Median |imported − aligned| start time in seconds (LRC imports only)
    var medianShift: Double?
    /// Why recognition could not be used, when it fell back
    var note: String?
    var date: Date = Date()
}

/// Which AI produced the study notes.
struct AnalysisInfo: Codable, Hashable, Sendable {
    var provider: String
    var model: String
    var level: Int
    var textFixes: Int
    var date: Date = Date()
}

struct Lesson: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var collectionID: String
    var order: Int
    var title: String
    /// Chinese title (filled in by AI analysis)
    var subtitle: String
    var duration: Double
    var wordCount: Int
    var nativeWPM: Int
    var guidingQuestion: String?
    /// File name of the audio inside the lesson's folder
    var audioFilename: String
    var sentences: [LessonSentence]
    var keyExpressions: [KeyExpression]
    var collocations: [Collocation]
    var retellingAnchors: [String]
    var createdAt: Date = Date()
    var alignment: AlignmentInfo?
    var analysis: AnalysisInfo?
    /// The source's own numbering ("Lesson 1–2"), when it has one
    var numberLabel: String? = nil

    var contentSentences: [LessonSentence] {
        let filtered = sentences.filter { !$0.isPreamble }
        return filtered.isEmpty ? sentences : filtered
    }

    var formattedDuration: String {
        let total = Int(duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var lessonNumberLabel: String {
        numberLabel ?? "No. \(order)"
    }

    var hasStudyNotes: Bool {
        analysis != nil
    }
}

struct LessonSentence: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var index: Int
    var startTime: Double
    var endTime: Double
    var text: String
    var isPreamble: Bool = false
    /// Heuristic cues used when no AI notes exist
    var liaisonHints: [String] = []
    var grammarNote: String?
    /// AI study notes (translation, structure, usage points, connected speech)
    var notes: SentenceNotes?

    var clipDuration: Double {
        max(1.2, endTime - startTime)
    }

    var formattedTimestamp: String {
        let total = Int(startTime)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

struct KeyExpression: Codable, Identifiable, Hashable, Sendable {
    var id: String { "\(term)-\(pos)" }
    let term: String
    let pos: String
    let phonetic: String
    let meaning: String
}

// MARK: - Offline Lexicon (ECDICT subset, scripts/build_lexicon.py)

struct LexiconEntry: Codable, Hashable, Sendable {
    /// IPA (modern British notation), may be empty
    let p: String
    /// Chinese sense lines, e.g. "n. 手提包"
    let t: [String]
    /// Lemma when this headword is an inflected form ("realised" -> "realise")
    let l: String?
    /// Exam / level tags ("cet4 ielts ...")
    let x: String?
    /// 1 when in the Oxford 3000
    let o: Int?
}

struct Lexicon: Codable, Sendable {
    let source: String
    let license: String
    let entries: [String: LexiconEntry]
    /// Inflected form -> lemma ("went" -> "go")
    let forms: [String: String]
}

/// A resolved word lookup ready for display.
struct WordLookup: Hashable, Sendable {
    let headword: String
    let phonetic: String
    let senses: [String]
    /// Set when the tapped form is inflected and the senses shown are the lemma's
    let lemma: String?
    let isOxford3000: Bool
    let tags: String?
}

// MARK: - Stage 3 Study Notes (written by the configured AI)

struct SentenceNotes: Codable, Hashable, Sendable {
    var translation: String
    var structure: String
    var points: [String]
    var speech: [String]
}

struct Collocation: Codable, Hashable, Identifiable, Sendable {
    var id: String { phrase }
    let phrase: String
    let ipa: String
    let category: String
    let meaning: String
    let usage: String
    let sentenceID: String
}

// MARK: - Shang Wenjie 5-Stage Scientific Learning Method

enum LearningStage: String, CaseIterable, Codable, Identifiable, Sendable {
    case immersion = "immersion"
    case dictation = "dictation"
    case analysis = "analysis"
    case recitation = "recitation"
    case retelling = "retelling"

    var id: String { rawValue }

    var stepIndex: Int {
        switch self {
        case .immersion: return 1
        case .dictation: return 2
        case .analysis: return 3
        case .recitation: return 4
        case .retelling: return 5
        }
    }

    var shortTitle: String {
        switch self {
        case .immersion: return String(localized: "盲听泛听")
        case .dictation: return String(localized: "逐句听写")
        case .analysis: return String(localized: "词句精析")
        case .recitation: return String(localized: "原速背诵")
        case .retelling: return String(localized: "内化转述")
        }
    }

    /// Two-character label for the stage strip and the lesson card
    var tabTitle: String {
        switch self {
        case .immersion: return String(localized: "泛听")
        case .dictation: return String(localized: "听写")
        case .analysis: return String(localized: "精析")
        case .recitation: return String(localized: "背诵")
        case .retelling: return String(localized: "转述")
        }
    }

    var fullTitle: String {
        switch self {
        case .immersion: return String(localized: "Stage 1 · 盲听预热与语感校准")
        case .dictation: return String(localized: "Stage 2 · 魔鬼精听与逐词听写")
        case .analysis: return String(localized: "Stage 3 · 原文精析与连读消盲")
        case .recitation: return String(localized: "Stage 4 · 脱稿背诵与原速同步")
        case .retelling: return String(localized: "Stage 5 · 破壳输出与同义转述")
        }
    }

    var methodPrinciple: String {
        switch self {
        case .immersion:
            return String(localized: "不看任何文字盲听 2–3 遍，捕捉英音节奏、重弱读起伏与叙事主线，带着问题建立宏观语境。")
        case .dictation:
            return String(localized: "尚雯婕法核心攻坚：单句循环精听（难处复听 5–10 遍），亲手写下每个词，精准暴露“假装听懂”的连读弱读盲区。")
        case .analysis:
            return String(localized: "逐句核对原文，拆解长难句结构、失爆连读规律与核心词搭，不留任何一个似是而非的语法死角。")
        case .recitation:
            return String(localized: "从骨架提示过渡到完全脱稿，紧贴原音频语速同步背诵，绕过母语翻译，重塑口腔肌肉记忆。")
        case .retelling:
            return String(localized: "抛开原文原句，依据核心语义锚点用自己的词汇句式完成复述输出，真正将输入内化为主动语言能力。")
        }
    }

    var iconName: String {
        switch self {
        case .immersion: return "waveform.badge.magnifyingglass"
        case .dictation: return "pencil.and.scribble"
        case .analysis: return "sparkle.magnifyingglass"
        case .recitation: return "waveform.path.ecg"
        case .retelling: return "quote.bubble"
        }
    }
}

// MARK: - Progress, Vocabulary & Activity Models

struct LessonProgress: Codable, Hashable, Sendable {
    var lessonID: String
    var blindListenPasses: Int = 0
    var comprehensionLevel: Int = 0 // 0: unset, 1: ~35%, 2: ~65%, 3: 85%+
    var completedStages: Set<LearningStage> = []
    var dictatedSentenceIDs: Set<String> = []
    var missedWords: [String] = []
    var bestDictationAccuracy: Double = 0
    var recitationPasses: Int = 0
    var bestRecitationSpeedRatio: Double = 0
    var retellingDraft: String = ""
    var bestRetellingScore: Int = 0
    var lastStudiedAt: Date = Date()

    var masteryPercentage: Double {
        Double(completedStages.count) / Double(LearningStage.allCases.count)
    }

    var isMasteredPiece: Bool {
        completedStages.count == LearningStage.allCases.count
    }

    /// Progress from two devices combined: counts and bests take the higher value, sets are joined,
    /// and the self-rating and retelling draft come from whichever studied last.
    func merged(with other: LessonProgress) -> LessonProgress {
        var m = lastStudiedAt >= other.lastStudiedAt ? self : other
        m.blindListenPasses = max(blindListenPasses, other.blindListenPasses)
        m.completedStages = completedStages.union(other.completedStages)
        m.dictatedSentenceIDs = dictatedSentenceIDs.union(other.dictatedSentenceIDs)
        m.missedWords = Array(Set(missedWords).union(other.missedWords)).sorted()
        m.bestDictationAccuracy = max(bestDictationAccuracy, other.bestDictationAccuracy)
        m.recitationPasses = max(recitationPasses, other.recitationPasses)
        m.bestRecitationSpeedRatio = max(bestRecitationSpeedRatio, other.bestRecitationSpeedRatio)
        m.bestRetellingScore = max(bestRetellingScore, other.bestRetellingScore)
        m.lastStudiedAt = max(lastStudiedAt, other.lastStudiedAt)
        return m
    }
}

struct VocabularyItem: Codable, Identifiable, Hashable, Sendable {
    var id: String { "\(term.lowercased())-\(lessonID)" }
    let term: String
    let pos: String
    let phonetic: String
    let meaning: String
    let contextSentence: String
    let lessonID: String
    let lessonTitle: String
    /// Name of the collection the lesson belonged to when saved (older items have none)
    var collectionName: String?
    var addedAt: Date = Date()
    var reviewCount: Int = 0
    var masteryScore: Int = 0 // 0..3

    /// The same word saved on two devices: the copy reviewed more often wins, keeping the earliest date.
    func merged(with other: VocabularyItem) -> VocabularyItem {
        var m = other.reviewCount > reviewCount ? other : self
        m.addedAt = min(addedAt, other.addedAt)
        m.collectionName = m.collectionName ?? collectionName ?? other.collectionName
        return m
    }
}

struct DailyActivityLog: Codable, Identifiable, Hashable, Sendable {
    var id: String { dateKey }
    let dateKey: String // yyyy-MM-dd
    var totalSeconds: Int = 0
    var stageSeconds: [String: Int] = [:]
    var sentencesDictated: Int = 0
    var recitationCount: Int = 0
    var retellingCount: Int = 0
    var lessonsStudied: Set<String> = []

    var totalMinutes: Int {
        Int((Double(totalSeconds) / 60.0).rounded(.up))
    }

    /// Two devices' study on the same day, added together.
    func adding(_ other: DailyActivityLog) -> DailyActivityLog {
        var m = self
        m.totalSeconds += other.totalSeconds
        m.stageSeconds.merge(other.stageSeconds, uniquingKeysWith: +)
        m.sentencesDictated += other.sentencesDictated
        m.recitationCount += other.recitationCount
        m.retellingCount += other.retellingCount
        m.lessonsStudied.formUnion(other.lessonsStudied)
        return m
    }

    /// Two copies of one device's log (an older one came back from iCloud): the larger of each count.
    func union(_ other: DailyActivityLog) -> DailyActivityLog {
        var m = self
        m.totalSeconds = max(totalSeconds, other.totalSeconds)
        m.stageSeconds.merge(other.stageSeconds, uniquingKeysWith: max)
        m.sentencesDictated = max(sentencesDictated, other.sentencesDictated)
        m.recitationCount = max(recitationCount, other.recitationCount)
        m.retellingCount = max(retellingCount, other.retellingCount)
        m.lessonsStudied.formUnion(other.lessonsStudied)
        return m
    }

    /// Activity intensity level 0..4 for GitHub-style frosted glass heatmap
    var intensityLevel: Int {
        if totalSeconds <= 0 && sentencesDictated == 0 { return 0 }
        let score = Double(totalSeconds) / 60.0 + Double(sentencesDictated) * 0.8 + Double(recitationCount * 3 + retellingCount * 5)
        if score < 8 { return 1 }
        if score < 20 { return 2 }
        if score < 40 { return 3 }
        return 4
    }
}

// MARK: - Dictation Diff Engine

enum DictationTokenState: Equatable, Sendable {
    case exact(String)
    case nearMiss(expected: String, typed: String)
    case missedWeakForm(expected: String)
    case missedContent(expected: String)
}

struct DictationEvaluation: Sendable {
    let tokens: [DictationTokenState]
    let accuracy: Double
    let missedWeakWords: [String]
    let missedContentWords: [String]
}

enum DictationDiffEngine {
    private static let weakFunctionWords: Set<String> = [
        "a", "an", "the", "to", "of", "in", "on", "at", "for", "from", "by", "with",
        "as", "and", "or", "but", "is", "am", "are", "was", "were", "be", "been",
        "have", "has", "had", "do", "does", "did", "can", "could", "will", "would",
        "it", "him", "her", "them", "us", "his", "your", "my", "our", "their", "that"
    ]

    static func normalize(_ word: String) -> String {
        word.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            .replacingOccurrences(of: ",", with: "") // "5,000" == "5000"
    }

    static func evaluate(expectedSentence: String, userTyped: String) -> DictationEvaluation {
        let expectedRaw = expectedSentence
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !normalize($0).isEmpty }

        let typedNorms = userTyped
            .components(separatedBy: .whitespacesAndNewlines)
            .map { normalize($0) }
            .filter { !$0.isEmpty }

        guard !expectedRaw.isEmpty else {
            return DictationEvaluation(tokens: [], accuracy: 1.0, missedWeakWords: [], missedContentWords: [])
        }

        // Greedy window alignment with LCS-style lookahead (window = 3)
        var tIdx = 0
        var results: [DictationTokenState] = []
        var scoreSum: Double = 0
        var weakMissed: [String] = []
        var contentMissed: [String] = []

        for expWord in expectedRaw {
            let expNorm = normalize(expWord)
            var matchedOffset: Int?
            var isExact = false

            for offset in 0..<min(3, max(0, typedNorms.count - tIdx)) {
                let candidate = typedNorms[tIdx + offset]
                if candidate == expNorm || expandContraction(candidate) == expandContraction(expNorm) {
                    matchedOffset = offset
                    isExact = true
                    break
                } else if expNorm.count >= 4 && levenshtein(candidate, expNorm) <= 1 {
                    matchedOffset = offset
                    isExact = false
                    break
                }
            }

            if let offset = matchedOffset {
                let usedTyped = typedNorms[tIdx + offset]
                tIdx += offset + 1
                if isExact {
                    results.append(.exact(expWord))
                    scoreSum += 1.0
                } else {
                    results.append(.nearMiss(expected: expWord, typed: usedTyped))
                    scoreSum += 0.65
                }
            } else {
                if weakFunctionWords.contains(expNorm) {
                    results.append(.missedWeakForm(expected: expWord))
                    weakMissed.append(expNorm)
                } else {
                    results.append(.missedContent(expected: expWord))
                    contentMissed.append(expNorm)
                }
            }
        }

        let accuracy = min(1.0, max(0.0, scoreSum / Double(expectedRaw.count)))
        return DictationEvaluation(
            tokens: results,
            accuracy: accuracy,
            missedWeakWords: Array(Set(weakMissed)).sorted(),
            missedContentWords: Array(Set(contentMissed)).sorted()
        )
    }

    private static func expandContraction(_ s: String) -> String {
        let map: [String: String] = [
            "don't": "do not", "doesn't": "does not", "didn't": "did not",
            "can't": "cannot", "couldn't": "could not", "won't": "will not",
            "wouldn't": "would not", "isn't": "is not", "aren't": "are not",
            "wasn't": "was not", "weren't": "were not", "haven't": "have not",
            "hasn't": "has not", "hadn't": "had not", "i'm": "i am",
            "you're": "you are", "he's": "he is", "she's": "she is",
            "it's": "it is", "we're": "we are", "they're": "they are",
            "i've": "i have", "i'd": "i would", "i'll": "i will",
            "where's": "where is", "what's": "what is", "that's": "that is",
            "there's": "there is"
        ]
        return map[s] ?? s
    }

    private static func levenshtein(_ aStr: String, _ bStr: String) -> Int {
        let a = Array(aStr)
        let b = Array(bStr)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var curr = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, cb) in b.enumerated() {
                let cost = (ca == cb) ? 0 : 1
                curr[j + 1] = min(curr[j] + 1, prev[j + 1] + 1, prev[j] + cost)
            }
            prev = curr
        }
        return prev[b.count]
    }
}
