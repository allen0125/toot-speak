import SwiftUI

/// An analysis while it runs: what the AI is working on, a hairline of progress and the time left.
/// The on-device model streams its reply, so its notes type themselves out in a short window
/// where new lines rise from the bottom and older ones fade at the top. Cloud replies arrive
/// whole, so for them only the progress shows.
struct AnalysisLiveView: View {
    let lesson: Lesson
    let live: LiveAnalysis
    /// Shown while nothing streams (e.g. "AI 解析 2/5")
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TimelineView(.periodic(from: live.startedAt, by: 1)) { context in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13))
                        .foregroundStyle(GlassPalette.celadon)
                        .symbolEffect(.pulse, options: .repeating)
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Self.timing(live, at: context.date))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
            }

            progressBar

            if live.isStreaming {
                feed
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Header

    private var title: String {
        guard live.isStreaming else { return label }
        if live.step == 0 { return String(localized: "正在通读全文") }
        let content = lesson.contentSentences
        let positions = live.lineIDs.compactMap { id in content.firstIndex { $0.id == id }.map { $0 + 1 } }
        guard let first = positions.min(), let last = positions.max() else { return label }
        return first == last ? String(localized: "正在解析第 \(first) 句") : String(localized: "正在解析第 \(first)–\(last) 句")
    }

    /// "0:42 · 剩余约 1:10": time since the start, then the estimate once there is one
    static func timing(_ live: LiveAnalysis, at now: Date) -> String {
        let elapsed = clock(now.timeIntervalSince(live.startedAt))
        guard let left = remaining(live, at: now) else { return elapsed }
        return "\(elapsed) · \(left)"
    }

    /// "剩余约 1:10", or nil before there is an estimate
    static func remaining(_ live: LiveAnalysis, at now: Date) -> String? {
        guard let end = live.estimatedEnd else { return nil }
        let left = end.timeIntervalSince(now)
        return left < 5 ? String(localized: "即将完成") : String(localized: "剩余约 \(clock(left))")
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(GlassPalette.celadon)
                    .frame(width: max(2, geo.size.width * live.fraction))
            }
        }
        .frame(height: 2)
        .animation(.easeInOut(duration: 0.6), value: live.fraction)
    }

    // MARK: - Streaming reply

    private struct FeedLine: Identifiable {
        let id: Int
        var text: AttributedString
        let opensGroup: Bool
    }

    private var feed: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(lines) { line in
                Text(line.text)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, line.opensGroup ? 9 : 0)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        // A fixed window: text rises from the bottom and drifts out at the top
        .frame(maxWidth: .infinity, minHeight: 200, maxHeight: 200, alignment: .bottom)
        .clipped()
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .black, location: 0.35),
                                   .init(color: .black, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        )
        .animation(.easeOut(duration: 0.3), value: live.reply.fields.count)
    }

    /// The reply's recent string values as readable lines, styled by the property they belong to
    private var lines: [FeedLine] {
        let fields = live.reply.fields.suffix(18)
        let sentences = Dictionary(lesson.sentences.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        var out: [FeedLine] = []
        var lastObject: Int?
        var lastKey = ""
        for field in fields {
            let value = field.value.trimmingCharacters(in: .newlines)
            let id = live.attempt * 100_000 + field.index
            defer { lastObject = field.object; lastKey = field.key }
            switch field.key {
            case "category", "sentence_id":
                continue
            case "ipa" where lastKey == "phrase" && lastObject == field.object && !out.isEmpty:
                out[out.count - 1].text += styled("  " + value, .system(size: 12, design: .monospaced), Color.primary.opacity(0.4))
                continue
            default:
                break
            }
            guard let text = render(field.key, value, sentences: sentences) else { continue }
            let heading = ["id", "phrase", "title_translation", "guiding_question"].contains(field.key)
            out.append(FeedLine(id: id, text: text, opensGroup: heading && !out.isEmpty))
        }
        if let last = fields.last, !last.isComplete, !out.isEmpty {
            out[out.count - 1].text += styled(" ▍", .system(size: 12), GlassPalette.celadon)
        }
        return out
    }

    private func render(_ key: String, _ value: String, sentences: [String: String]) -> AttributedString? {
        switch key {
        case "id":
            // Overview text fixes also name lines by id; their corrected text follows anyway
            guard live.step > 0, let sentence = sentences[value] else { return nil }
            return styled(sentence, .system(size: 16, design: .serif), Color.primary.opacity(0.9))
        case "translation":
            return styled(value, .system(size: 14), Color.primary.opacity(0.78))
        case "structure":
            return styled(value, .system(size: 13), .secondary)
        case "points", "retelling_anchors":
            return styled("·  " + value, .system(size: 13), .secondary)
        case "speech":
            return styled(value, .system(size: 12), GlassPalette.celadon)
        case "title_translation":
            return styled(value, .system(size: 15, weight: .semibold), .primary)
        case "guiding_question":
            return styled(value, .system(size: 14, design: .serif).italic(), .secondary)
        case "text":
            return styled(value, .system(size: 14, design: .serif), .secondary)
        case "phrase":
            return styled(value, .system(size: 15, weight: .medium, design: .serif), .primary)
        case "meaning":
            return styled(value, .system(size: 13), Color.primary.opacity(0.78))
        case "usage":
            return styled(value, .system(size: 12), .secondary)
        default:
            return value.isEmpty ? nil : styled(value, .system(size: 13), .secondary)
        }
    }

    private func styled(_ string: String, _ font: Font, _ color: Color) -> AttributedString {
        var text = AttributedString(string)
        text.font = font
        text.foregroundColor = color
        return text
    }
}
