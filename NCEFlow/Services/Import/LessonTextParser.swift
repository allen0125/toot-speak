import Foundation

/// One line of an imported transcript. `time` is the LRC timestamp when there is one.
struct ParsedLine: Hashable, Sendable {
    var time: Double?
    var text: String
}

struct ParsedTranscript: Sendable {
    var title: String?
    var lines: [ParsedLine]
    var hasTimestamps: Bool { lines.contains { $0.time != nil } }
}

/// Parses LRC or plain-text transcripts into lines and cleans common text glitches.
enum LessonTextParser {

    // MARK: - Decoding

    /// LRC files in the wild are UTF-8, UTF-16 or GB18030 (Chinese Windows).
    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let s = String(data: data.dropFirst(3), encoding: .utf8) {
            return s
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let s = String(data: data, encoding: .utf16) {
            return s
        }
        if let s = String(data: data, encoding: .utf8) {
            return s
        }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb18030) {
            return s
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Parsing

    static func parse(_ raw: String, fileExtension: String) -> ParsedTranscript {
        let looksLikeLRC = fileExtension.lowercased() == "lrc"
            || raw.range(of: #"^\s*\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\]"#, options: [.regularExpression, .anchored]) != nil
            || raw.range(of: #"\n\s*\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\]"#, options: .regularExpression) != nil
        return looksLikeLRC ? parseLRC(raw) : parsePlainText(raw)
    }

    static func parseLRC(_ raw: String) -> ParsedTranscript {
        var title: String?
        var lines: [ParsedLine] = []
        let tag = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
        let meta = try! NSRegularExpression(pattern: #"^\[(ti|ar|al|by|offset|re|ve|length):(.*)\]$"#, options: .caseInsensitive)

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let ns = line as NSString
            if let m = meta.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                if ns.substring(with: m.range(at: 1)).lowercased() == "ti" {
                    let t = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty { title = t }
                }
                continue
            }
            let matches = tag.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let body = clean(ns.substring(from: last.range.location + last.range.length))
            guard isStudyText(body) else { continue }
            // One text can carry several timestamps ("[00:12.00][01:30.00]Chorus")
            for m in matches {
                let mins = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let secs = Double(ns.substring(with: m.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                lines.append(ParsedLine(time: mins * 60 + secs, text: body))
            }
        }
        lines.sort { ($0.time ?? 0) < ($1.time ?? 0) }
        return ParsedTranscript(title: title, lines: lines)
    }

    static func parsePlainText(_ raw: String) -> ParsedTranscript {
        var lines: [ParsedLine] = []
        let paragraphs = raw.components(separatedBy: .newlines)
            .map { clean($0) }
            .filter(isStudyText)
        for paragraph in paragraphs {
            // Long paragraphs become one line per sentence so they can be dictated
            let sentences = splitSentences(paragraph)
            lines += sentences.map { ParsedLine(time: nil, text: $0) }
        }
        return ParsedTranscript(title: nil, lines: lines)
    }

    static func splitSentences(_ text: String) -> [String] {
        let words = text.split(separator: " ").map(String.init)
        guard words.count > 25 else { return [text] }
        var out: [String] = []
        var current: [String] = []
        for (i, w) in words.enumerated() {
            current.append(w)
            let next = i + 1 < words.count ? words[i + 1] : ""
            let endsSentence = w.range(of: #"[.?!]['"”’)]*$"#, options: .regularExpression) != nil
                && !abbreviations.contains(w.lowercased())
                && (next.first?.isUppercase ?? true || next.first == "'" || next.first == "\"")
            if endsSentence {
                out.append(current.joined(separator: " "))
                current = []
            }
        }
        if !current.isEmpty { out.append(current.joined(separator: " ")) }
        return out
    }

    private static let abbreviations: Set<String> = ["mr.", "mrs.", "ms.", "dr.", "st.", "no.", "e.g.", "i.e.", "etc.", "vs."]

    // MARK: - Cleaning

    /// Keeps lines that contain English; drops site adverts and Chinese-only translation lines.
    static func isStudyText(_ text: String) -> Bool {
        guard text.range(of: "[A-Za-z]", options: .regularExpression) != nil else { return false }
        let lower = text.lowercased()
        if lower.contains("http://") || lower.contains("https://") || lower.contains("www.") { return false }
        return true
    }

    /// Fixes the glitches we keep meeting in downloaded LRC text.
    static func clean(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Bilingual LRC: "English sentence 中文译文" -> keep the English part
        if let cjk = t.range(of: #"[\u{4E00}-\u{9FFF}\u{3000}-\u{303F}\u{FF00}-\u{FFEF}]"#, options: .regularExpression),
           t[..<cjk.lowerBound].range(of: "[A-Za-z]{2,}", options: .regularExpression) != nil {
            t = String(t[..<cjk.lowerBound])
        }
        let replacements: [(String, String)] = [
            (#"(\d),\s+(\d{3})"#, "$1,$2"),                  // "5, 000" -> "5,000"
            (#"\b(Mr|Mrs|Ms|Dr|St)\.(?=[A-Z])"#, "$1. "),      // "Mr.Scott" -> "Mr. Scott"
            (#"(?<=[A-Za-z]):(?=['A-Za-z])"#, ": "),          // "said:'Come" -> "said: 'Come"
            (#"(?<=\S)\s+([?!,;])"#, "$1"),                   // "p.m. ?" -> "p.m.?"
            (#"\s*--\s*"#, " — "),                            // typewriter dash
            ("\u{FFE1}", "£"),                               // full-width pound sign
            (#"[\u{2018}\u{2019}]"#, "'"),
            (#"\s+"#, " "),
        ]
        for (pattern, template) in replacements {
            t = t.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
