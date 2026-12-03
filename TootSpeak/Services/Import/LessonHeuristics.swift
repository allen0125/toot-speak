import Foundation

/// Lightweight, offline fallbacks so every stage works before (or without) AI analysis.
enum LessonHeuristics {

    static let stopwords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "in", "on", "at", "to", "for", "of", "with", "by", "from", "up", "out",
        "is", "am", "are", "was", "were", "be", "been", "being", "have", "has", "had", "do", "does", "did", "will",
        "would", "shall", "should", "can", "could", "may", "might", "must", "i", "you", "he", "she", "it", "we",
        "they", "me", "him", "her", "us", "them", "my", "your", "his", "its", "our", "their", "this", "that",
        "these", "those", "there", "here", "very", "not", "no", "yes", "so", "too", "as", "if", "when", "where",
        "why", "how", "who", "what", "which", "whose", "then", "than", "into", "over", "after", "before", "about",
        "some", "any", "all", "one", "two", "three", "mr", "mrs", "miss", "sir",
    ]

    private static let weakForms: [String: String] = [
        "to": "/tə/", "of": "/əv/", "for": "/fə/", "was": "/wəz/", "were": "/wə/", "had": "/həd/",
        "have": "/əv/", "can": "/kən/", "at": "/ət/", "from": "/frəm/", "and": "/ənd/", "them": "/ðəm/",
    ]

    static func words(_ text: String) -> [String] {
        text.matches(of: #/[A-Za-z']+/#).map { String($0.output) }
    }

    // MARK: - Per-sentence cues

    static func liaisonHints(for sentence: String) -> [String] {
        let ws = words(sentence)
        var hints: [String] = []
        let vowels = Set("aeiou")
        let plosives = Set("tdpbkg")
        let consonants = Set("bcdfghjklmnpqrstvwxyz")
        for i in 0..<max(0, ws.count - 1) {
            let w1 = ws[i].lowercased(), w2 = ws[i + 1].lowercased()
            guard w1.count >= 2, let first2 = w2.first, var end = w1.last else { continue }
            let chars = Array(w1)
            if end == "e", chars.count >= 3, "tdknmlvzrs".contains(chars[chars.count - 2]) {
                end = chars[chars.count - 2]
            }
            if "tdknmlszfvr".contains(end), vowels.contains(first2), hints.count < 2 {
                hints.append("连读：\(ws[i]) ‿ \(ws[i + 1])")
            } else if let last = w1.last, plosives.contains(last), consonants.contains(first2), hints.count < 2 {
                hints.append("失爆：\(ws[i])(\(last)) \(ws[i + 1])")
            }
        }
        if let weak = ws.first(where: { weakForms[$0.lowercased()] != nil }), hints.count < 3 {
            hints.append("弱读：\(weak) \(weakForms[weak.lowercased()]!)")
        }
        return hints
    }

    static func grammarNote(for sentence: String) -> String? {
        let s = sentence.lowercased()
        func has(_ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
        if has(#"\bhad\s+(not\s+)?([a-z]+ed|been|gone|seen|done|come|taken|given|found|made)\b"#) {
            return "过去完成时：表示“过去的过去”先发生的动作"
        }
        if has(#"\b(was|were|is|are|been)\s+(not\s+)?([a-z]+ed|taken|given|found|seen|made|told|sent|built|written|known)\b"#) {
            return "被动语态：突出受事主体与客观叙述感"
        }
        if has(#"\b(who|which|that|where|whose)\b"#), words(sentence).count >= 10 {
            return "定语/名词性从句：长句意群切分点在引导词前"
        }
        if has(#"\b(was|were)\s+[a-z]+ing\b"#) {
            return "过去进行时：铺陈故事背景画面"
        }
        if has(#",\s*[a-z]+ing\b"#) {
            return "现在分词伴随状语：紧凑衔接伴随动作或结果"
        }
        return nil
    }

    // MARK: - Lesson-level

    /// The spoken opening before the passage: "Lesson 1", the title, "Listen to the tape then answer this
    /// question." and the guiding question, which becomes the Immersion prompt. Calibrated on New Concept
    /// English-style recordings; AI analysis replaces the result when it runs.
    static func opening(of lines: [String], title: String) -> (preamble: Set<Int>, question: String?) {
        func normalized(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let normTitle = normalized(title)
        var preamble: Set<Int> = []
        var question: String?

        for (i, text) in lines.enumerated() where i <= 4 && question == nil {
            let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
            let norm = normalized(text)
            if lower.range(of: #"^lesson\s*\d+"#, options: .regularExpression) != nil {
                preamble.insert(i)
            } else if i <= 2, !norm.isEmpty, !normTitle.isEmpty,
                      norm == normTitle || (normTitle.contains(norm) && words(text).count <= 8) {
                preamble.insert(i) // the title, read out
            } else if lower.contains("listen to the tape") || lower.contains("answer this question")
                        || lower.contains("first listen and then answer") {
                preamble.insert(i)
            } else if text.hasSuffix("?"), lines.count >= 4 {
                let next = i + 1 < lines.count ? lines[i + 1] : ""
                if similarity(norm, normTitle) >= 0.75, next.hasSuffix("?") {
                    preamble.insert(i) // a title phrased as a question, the real question follows
                } else {
                    question = text
                    preamble.insert(i)
                    // A question split over two lines ("When was the last time this country" / "hosted …?")
                    if i > 0, !preamble.contains(i - 1), (0..<(i - 1)).allSatisfy(preamble.contains),
                       lines[i - 1].range(of: #"[.?!'"]$"#, options: .regularExpression) == nil {
                        question = "\(lines[i - 1]) \(text)"
                        preamble.insert(i - 1)
                    }
                }
            }
        }
        // Never hide the whole passage (very short dialogues)
        if preamble.count >= lines.count { preamble = [] }
        return (preamble, question)
    }

    /// Character-level similarity in 0…1 (2 × LCS / total length, like difflib's ratio).
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var prev = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            var row = [Int](repeating: 0, count: y.count + 1)
            for j in 1...y.count {
                row[j] = x[i - 1] == y[j - 1] ? prev[j - 1] + 1 : max(prev[j], row[j - 1])
            }
            prev = row
        }
        return 2 * Double(prev[y.count]) / Double(x.count + y.count)
    }

    static func nativeWPM(for lesson: Lesson) -> Int {
        let content = lesson.contentSentences
        guard let first = content.first, let last = content.last else { return 0 }
        let count = content.reduce(0) { $0 + words($1.text).count }
        let span = max(12, last.endTime - first.startTime)
        return max(60, min(240, Int((Double(count) / span * 60).rounded())))
    }

    static func wordCount(for lesson: Lesson) -> Int {
        lesson.contentSentences.reduce(0) { $0 + words($1.text).count }
    }

    /// Three skeleton cues for retelling: beginning, middle, end.
    static func retellingAnchors(for lesson: Lesson) -> [String] {
        let content = lesson.contentSentences
        guard !content.isEmpty else { return [] }
        let picks = Array(Set([0, content.count / 2, content.count - 1])).sorted()
        let labels = ["开篇背景 (Setting)", "核心推进 (Development)", "结局/观点 (Resolution)"]
        return picks.enumerated().map { i, idx in
            let cues = words(content[idx].text).filter { $0.count >= 3 && !stopwords.contains($0.lowercased()) }.prefix(4)
            let cue = cues.isEmpty ? String(content[idx].text.prefix(28)) : cues.joined(separator: " / ")
            return "\(labels[min(i, 2)])：\(cue)"
        }
    }

    /// Longer, less frequent words with dictionary data, used until AI collocations exist.
    static func keyExpressions(for lesson: Lesson, lexicon: [String: LexiconEntry]) -> [KeyExpression] {
        var seen = Set<String>()
        var picked: [KeyExpression] = []
        let candidates = lesson.contentSentences.flatMap { words($0.text) }
            .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { $0.count >= 6 && !stopwords.contains($0) }
            .sorted { $0.count > $1.count }
        for word in candidates where !seen.contains(word) {
            seen.insert(word)
            guard let entry = lexicon[word], let sense = entry.t.first else { continue }
            picked.append(KeyExpression(term: word, pos: "word", phonetic: entry.p.isEmpty ? "" : "/\(entry.p)/", meaning: sense))
            if picked.count >= 6 { break }
        }
        return picked
    }
}
