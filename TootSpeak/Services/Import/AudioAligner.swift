import Accelerate
import AVFoundation
import Foundation
import Speech

/// A recognised word with its time range in the audio.
struct TimedWord: Hashable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

/// Final timing for one transcript line.
struct TimedLine: Hashable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

struct AlignmentOutcome: Sendable {
    var lines: [TimedLine]
    var info: AlignmentInfo
}

enum AlignmentError: LocalizedError {
    case speechUnavailable(String)
    case nothingRecognised

    var errorDescription: String? {
        switch self {
        case .speechUnavailable(let why): return String(localized: "本机语音识别不可用：\(why)")
        case .nothingRecognised: return String(localized: "音频里没有识别到英语语音")
        }
    }
}

// MARK: - Orchestration

/// Re-times transcript lines against the real audio, entirely on device.
///
/// 1. SpeechTranscriber (iOS 26 / macOS 26) gives word-level timestamps.
/// 2. An energy-based silence detector finds where speech really starts and stops
///    (the recogniser folds leading pauses into a phrase's first word).
/// 3. The transcript is aligned to the recognised words (longest common subsequence)
///    and every line gets an onset/offset; unmatched lines are interpolated.
///
/// Same algorithm that fixed the 2–40 s drift of the original New Concept English LRC files.
enum AudioAligner {
    static let leadIn = 0.10
    static let tailOut = 0.25
    static let minCoverage = 0.5

    static func align(
        audioURL: URL,
        lines: [ParsedLine],
        duration: Double,
        localeIdentifier: String = "en-GB",
        status: @escaping @Sendable (String) -> Void = { _ in }
    ) async -> AlignmentOutcome {
        var words: [TimedWord] = []
        var speechError: Error?
        do {
            status(lines.isEmpty ? String(localized: "正在识别音频文字…") : String(localized: "正在识别语音并对齐字幕…"))
            words = try await SpeechWordTranscriber.transcribe(url: audioURL, localeIdentifier: localeIdentifier, status: status)
            if words.isEmpty { throw AlignmentError.nothingRecognised }
        } catch let error as AlignmentError {
            speechError = error
        } catch {
            speechError = AlignmentError.speechUnavailable(error.localizedDescription)
        }
        let silences = (try? SilenceDetector.detect(url: audioURL)) ?? []

        // Audio only: the recognised speech becomes the transcript
        if lines.isEmpty {
            let segmented = TranscriptSegmenter.segment(words, silences: silences, duration: duration)
            return AlignmentOutcome(lines: segmented, info: AlignmentInfo(method: .transcript, coverage: words.isEmpty ? 0 : 1,
                                                                          note: speechError?.localizedDescription))
        }

        if speechError == nil {
            let result = TextAligner.align(lines: lines.map(\.text), words: words, silences: silences)
            if let result, result.coverage >= minCoverage {
                let timed = finalize(lines: lines, onsets: result.onsets, offsets: result.offsets, duration: duration)
                let shifts = zip(lines, timed).compactMap { line, t in line.time.map { abs($0 - (t.start + leadIn)) } }.sorted()
                let median = shifts.isEmpty ? nil : shifts[shifts.count / 2]
                return AlignmentOutcome(lines: timed, info: AlignmentInfo(method: .speech, coverage: result.coverage, medianShift: median))
            }
        }

        // Recognition unavailable or unreliable: keep what the import provides
        let note = speechError.map { $0.localizedDescription } ?? String(localized: "识别结果与字幕差异太大，保留原时间轴")
        if lines.contains(where: { $0.time != nil }) {
            return AlignmentOutcome(lines: lrcTimings(lines, duration: duration), info: AlignmentInfo(method: .lrc, coverage: 0, note: note))
        }
        return AlignmentOutcome(lines: estimatedTimings(lines, duration: duration), info: AlignmentInfo(method: .estimated, coverage: 0, note: note))
    }

    /// Applies lead-in/tail, keeps lines ordered and fills unmatched lines from their neighbours.
    static func finalize(lines: [ParsedLine], onsets: [Double?], offsets: [Double?], duration: Double) -> [TimedLine] {
        var starts = interpolate(onsets, lines: lines, duration: duration)
        for i in 1..<max(1, starts.count) where i < starts.count {
            starts[i] = max(starts[i], starts[i - 1] + 0.3)
        }
        return lines.indices.map { i in
            let start = max(0, starts[i] - leadIn)
            let next = i + 1 < lines.count ? max(0, starts[i + 1] - leadIn) : duration
            var end = offsets[i].map { min(next, $0 + tailOut) } ?? next
            end = min(max(end, start + 0.6), next, duration)
            return TimedLine(start: (start * 100).rounded() / 100, end: (max(end, start + 0.1) * 100).rounded() / 100, text: lines[i].text)
        }
    }

    private static func interpolate(_ onsets: [Double?], lines: [ParsedLine], duration: Double) -> [Double] {
        let known = onsets.enumerated().compactMap { i, o in o.map { (i, $0) } }
        return onsets.enumerated().map { i, o in
            if let o { return o }
            let before = known.last { $0.0 < i }
            let after = known.first { $0.0 > i }
            switch (before, after) {
            case let (b?, a?):
                let fraction = Double(i - b.0) / Double(a.0 - b.0)
                return b.1 + (a.1 - b.1) * fraction
            case let (b?, nil):
                return min(duration - 1, b.1 + Double(i - b.0) * 2.5)
            case let (nil, a?):
                return max(0, a.1 - Double(a.0 - i) * 2.5)
            default:
                return lines[i].time ?? duration * Double(i) / Double(max(1, onsets.count))
            }
        }
    }

    static func lrcTimings(_ lines: [ParsedLine], duration: Double) -> [TimedLine] {
        let times = interpolate(lines.map(\.time), lines: lines, duration: duration)
        return lines.indices.map { i in
            let next = i + 1 < lines.count ? times[i + 1] : duration
            return TimedLine(start: times[i], end: max(times[i] + 0.6, next), text: lines[i].text)
        }
    }

    static func estimatedTimings(_ lines: [ParsedLine], duration: Double) -> [TimedLine] {
        let weights = lines.map { Double(max(1, LessonHeuristics.words($0.text).count)) }
        let total = weights.reduce(0, +)
        var t = 0.0
        return lines.indices.map { i in
            let span = duration * weights[i] / total
            defer { t += span }
            return TimedLine(start: t, end: t + span, text: lines[i].text)
        }
    }
}

// MARK: - On-device speech recognition

enum SpeechWordTranscriber {
    /// SpeechTranscriber (newer, better long-form model) when the device supports it,
    /// otherwise the system dictation model, which runs on more devices.
    static func transcribe(url: URL, localeIdentifier: String, status: @escaping @Sendable (String) -> Void) async throws -> [TimedWord] {
        let wanted = Locale(identifier: localeIdentifier)
        var preferSpeechTranscriber = SpeechTranscriber.isAvailable
        #if DEBUG
        if ProcessInfo.processInfo.environment["TOOTSPEAK_FORCE_DICTATION"] != nil { preferSpeechTranscriber = false }
        #endif
        if preferSpeechTranscriber, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            return try await run(module, url: url, status: status) { module.results.map { $0.text } }
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            let module = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            return try await run(module, url: url, status: status) { module.results.map { $0.text } }
        }
        throw AlignmentError.speechUnavailable(String(localized: "此设备不支持离线英语语音识别"))
    }

    private static func run<Texts: AsyncSequence & Sendable>(
        _ module: any SpeechModule,
        url: URL,
        status: @escaping @Sendable (String) -> Void,
        texts: () -> Texts
    ) async throws -> [TimedWord] where Texts.Element == AttributedString {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            status(String(localized: "正在准备英语语音模型…"))
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        var file = try AVAudioFile(forReading: url)
        // Some models (system dictation) only accept their own PCM format: convert first when needed
        var converted: URL?
        let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: file.processingFormat)
        // When the model does not report a format, use the one the dictation model asks for on macOS
        let fallback = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
        if let wanted = best ?? (module is DictationTranscriber ? fallback : nil), wanted != file.processingFormat {
            let tmp = try AudioFileConverter.convert(file, to: wanted)
            converted = tmp
            file = try AVAudioFile(forReading: tmp, commonFormat: wanted.commonFormat, interleaved: wanted.isInterleaved)
        }
        defer { if let converted { try? FileManager.default.removeItem(at: converted) } }
        let stream = texts()
        let collector = Task { () -> [TimedWord] in
            var words: [TimedWord] = []
            for try await text in stream {
                for run in text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let word = String(text[run.range].characters).trimmingCharacters(in: .whitespaces)
                    guard !word.isEmpty else { continue }
                    words.append(TimedWord(start: range.start.seconds, end: range.end.seconds, text: word))
                }
            }
            return words
        }
        let last: CMTime?
        if converted != nil {
            // Converted (16 kHz mono) audio is small: stream it in buffers, which every model accepts
            let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let format = file.processingFormat
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else { break }
                try file.read(into: buffer, frameCount: 16_384)
                if buffer.frameLength == 0 { break }
                continuation.yield(AnalyzerInput(buffer: buffer))
            }
            continuation.finish()
            last = try await analyzer.analyzeSequence(inputs)
        } else {
            last = try await analyzer.analyzeSequence(from: file)
        }
        if let last {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collector.value.sorted { $0.start < $1.start }
    }
}

// MARK: - Format conversion for speech models

enum AudioFileConverter {
    /// Writes `file` re-sampled/re-formatted to `format` into a temporary CAF and returns its URL.
    static func convert(_ file: AVAudioFile, to format: AVAudioFormat) throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        let writer = try AVAudioFile(forWriting: out, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        guard let converter = AVAudioConverter(from: file.processingFormat, to: format),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768) else {
            throw AlignmentError.speechUnavailable(String(localized: "无法转换音频格式"))
        }
        let ratio = format.sampleRate / file.processingFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(input.frameCapacity) * ratio) + 2048
        var finished = false
        while !finished {
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: outputCapacity) else { break }
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
                do {
                    try file.read(into: input, frameCount: input.frameCapacity)
                } catch {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                if input.frameLength == 0 {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return input
            }
            if status == .error {
                throw conversionError ?? AlignmentError.speechUnavailable(String(localized: "无法转换音频格式"))
            }
            if output.frameLength > 0 {
                try writer.write(from: output)
            }
            finished = status == .endOfStream
        }
        return out
    }
}

// MARK: - Silence detection (replaces ffmpeg silencedetect)

enum SilenceDetector {
    /// Silent stretches below `thresholdDB` (dBFS, RMS over 10 ms windows) lasting at least `minDuration`.
    static func detect(url: URL, thresholdDB: Float = -35, minDuration: Double = 0.12) throws -> [ClosedRange<Double>] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let window = max(1, Int(sampleRate * 0.01))
        let capacity = AVAudioFrameCount(window * 1000)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return [] }
        let threshold = powf(10, thresholdDB / 20)
        let thresholdSquared = threshold * threshold
        let channels = Int(format.channelCount)

        var silences: [ClosedRange<Double>] = []
        var silentSince: Double?
        var windowIndex = 0
        var carry: [Float] = []  // samples left over between reads (mono mix)

        func close(at time: Double) {
            if let s = silentSince, time - s >= minDuration { silences.append(s...time) }
            silentSince = nil
        }

        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: capacity)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            var mono = [Float](repeating: 0, count: n)
            for c in 0..<channels {
                vDSP_vadd(mono, 1, data[c], 1, &mono, 1, vDSP_Length(n))
            }
            var scale = 1 / Float(channels)
            vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(n))
            let samples = carry + mono
            var offset = 0
            while offset + window <= samples.count {
                var meanSquare: Float = 0
                samples.withUnsafeBufferPointer { ptr in
                    vDSP_measqv(ptr.baseAddress! + offset, 1, &meanSquare, vDSP_Length(window))
                }
                let t = Double(windowIndex) * Double(window) / sampleRate
                if meanSquare < thresholdSquared {
                    if silentSince == nil { silentSince = t }
                } else {
                    close(at: t)
                }
                windowIndex += 1
                offset += window
            }
            carry = Array(samples[offset...])
        }
        close(at: Double(windowIndex) * Double(window) / sampleRate)
        return silences
    }
}

// MARK: - Transcript ↔ speech alignment

enum TextAligner {
    struct Result {
        var onsets: [Double?]
        var offsets: [Double?]
        var coverage: Double
    }

    private static let numberWords = ["0": "zero", "1": "one", "2": "two", "3": "three", "4": "four", "5": "five",
                                      "6": "six", "7": "seven", "8": "eight", "9": "nine", "10": "ten",
                                      "okay": "ok", "whiskey": "whisky"]

    static func tokens(_ text: String) -> [String] {
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        return lower.matches(of: #/[a-z0-9]+(?:'[a-z]+)?/#).map { m in
            let t = String(m.output)
            return numberWords[t] ?? t
        }
    }

    /// Returns nil when the problem is too large to align in memory.
    static func align(lines: [String], words: [TimedWord], silences: [ClosedRange<Double>]) -> Result? {
        let lineTokens = lines.map(tokens)
        var lineOf: [Int] = []
        var lrc: [String] = []
        for (i, toks) in lineTokens.enumerated() {
            lrc += toks
            lineOf += Array(repeating: i, count: toks.count)
        }
        let asr = words.map { tokens($0.text).first ?? "" }
        let n = lrc.count, m = asr.count
        guard n > 0, m > 0, n * m <= 25_000_000 else { return nil }

        // Longest common subsequence: direction matrix + two rolling rows of lengths
        var dir = [UInt8](repeating: 0, count: n * m)
        var prev = [Int32](repeating: 0, count: m + 1)
        var cur = [Int32](repeating: 0, count: m + 1)
        for i in 1...n {
            for j in 1...m {
                if lrc[i - 1] == asr[j - 1] && !lrc[i - 1].isEmpty {
                    cur[j] = prev[j - 1] + 1
                    dir[(i - 1) * m + (j - 1)] = 0
                } else if prev[j] >= cur[j - 1] {
                    cur[j] = prev[j]
                    dir[(i - 1) * m + (j - 1)] = 1
                } else {
                    cur[j] = cur[j - 1]
                    dir[(i - 1) * m + (j - 1)] = 2
                }
            }
            swap(&prev, &cur)
        }
        var matched = [Int?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0 && j > 0 {
            switch dir[(i - 1) * m + (j - 1)] {
            case 0: matched[i - 1] = j - 1; i -= 1; j -= 1
            case 1: i -= 1
            default: j -= 1
            }
        }
        let coverage = Double(matched.compactMap { $0 }.count) / Double(n)

        // Pass 1: span of recognised words per line
        var spans = [ClosedRange<Int>?](repeating: nil, count: lines.count)
        var flat = 0
        var prevLast = -1
        var firstMatched: [Int?] = []
        for (li, toks) in lineTokens.enumerated() {
            let pairs = (0..<toks.count).compactMap { t in matched[flat + t].map { (t, $0) } }
            flat += toks.count
            firstMatched.append(pairs.first?.1)
            guard let first = pairs.first, let last = pairs.last else { continue }
            // A line whose matches are scattered far apart was matched by chance (e.g. "the")
            if last.1 - first.1 + 1 > 3 * toks.count + 8 { firstMatched[li] = nil; continue }
            var lo = max(prevLast + 1, first.1 - first.0)
            var hi = min(m - 1, last.1 + (toks.count - 1 - last.0))
            if hi < lo { swap(&lo, &hi) }
            spans[li] = lo...hi
            prevLast = hi
        }
        // Keep spans ordered and non-overlapping
        for li in spans.indices {
            guard let span = spans[li] else { continue }
            let nextFirst = spans[(li + 1)...].compactMap { $0?.lowerBound }.first ?? m
            if span.upperBound >= nextFirst {
                spans[li] = span.lowerBound...max(span.lowerBound, nextFirst - 1)
            }
        }
        // Pass 2: lines with no match take leftover words between their neighbours ("Eh?" heard as "Huh?")
        for li in spans.indices where spans[li] == nil {
            let lo = (spans[..<li].compactMap { $0?.upperBound }.last ?? -1) + 1
            let hi = (spans[(li + 1)...].compactMap { $0?.lowerBound }.first ?? m) - 1
            if lo <= hi && hi - lo < 3 * max(1, lineTokens[li].count) + 8 {
                spans[li] = lo...hi
            }
        }

        let onsets = spans.map { $0.map { refineOnset(words[$0.lowerBound], silences: silences) } }
        let offsets = spans.map { $0.map { refineOffset(words[$0.upperBound], silences: silences) } }
        return Result(onsets: onsets, offsets: offsets, coverage: coverage)
    }

    /// The recogniser stretches a phrase-initial word back over the preceding pause.
    static func refineOnset(_ word: TimedWord, silences: [ClosedRange<Double>]) -> Double {
        var onset = word.start
        for s in silences where s.upperBound > word.start - 0.05 && s.upperBound < word.end - 0.03 && s.lowerBound < word.end {
            onset = max(onset, s.upperBound)
        }
        return onset
    }

    static func refineOffset(_ word: TimedWord, silences: [ClosedRange<Double>]) -> Double {
        silences.first { $0.lowerBound >= word.end - 0.15 && $0.lowerBound <= word.end + 0.8 }?.lowerBound ?? word.end
    }
}

// MARK: - Audio-only imports: recognised speech -> study lines

enum TranscriptSegmenter {
    static let maxWords = 28

    static func segment(_ words: [TimedWord], silences: [ClosedRange<Double>], duration: Double) -> [TimedLine] {
        var groups: [[TimedWord]] = []
        var current: [TimedWord] = []
        for (i, w) in words.enumerated() {
            current.append(w)
            let next = i + 1 < words.count ? words[i + 1] : nil
            let endsSentence = w.text.range(of: #"[.?!]["'”’)]*$"#, options: .regularExpression) != nil
            let longPause = next.map { $0.start - w.end > 1.2 } ?? true
            if endsSentence || longPause || current.count >= maxWords + 10 {
                groups.append(contentsOf: splitLong(current))
                current = []
            }
        }
        if !current.isEmpty { groups.append(contentsOf: splitLong(current)) }

        var lines: [TimedLine] = []
        for (i, g) in groups.enumerated() {
            guard let first = g.first, let last = g.last else { continue }
            let onset = TextAligner.refineOnset(first, silences: silences)
            let nextOnset = i + 1 < groups.count ? groups[i + 1].first.map { TextAligner.refineOnset($0, silences: silences) } ?? duration : duration
            let start = max(0, onset - AudioAligner.leadIn)
            let end = min(nextOnset - AudioAligner.leadIn, TextAligner.refineOffset(last, silences: silences) + AudioAligner.tailOut, duration)
            lines.append(TimedLine(start: start, end: max(end, start + 0.6), text: g.map(\.text).joined(separator: " ")))
        }
        return lines
    }

    /// Long run-on sentences split at the comma nearest the middle so they stay dictatable.
    private static func splitLong(_ group: [TimedWord]) -> [[TimedWord]] {
        guard group.count > maxWords else { return [group] }
        let mid = group.count / 2
        let commas = group.indices.filter { group[$0].text.hasSuffix(",") && $0 > 3 && $0 < group.count - 3 }
        let cut = (commas.min { abs($0 - mid) < abs($1 - mid) } ?? mid) + 1
        return splitLong(Array(group[..<cut])) + splitLong(Array(group[cut...]))
    }
}
