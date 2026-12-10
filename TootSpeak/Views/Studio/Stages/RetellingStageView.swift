import SwiftUI

struct RetellingStageView: View {
    let lesson: Lesson

    @Environment(StudyActivityStore.self) private var activity

    @State private var draftText: String = ""
    @State private var scoreResult: (score: Int, comment: String)?
    @State private var didLoadInitial = false

    var body: some View {
        let prog = activity.progress(for: lesson.id)

        VStack(alignment: .leading, spacing: 22) {
            // 1. Quiet Numbered Story Skeleton Cues
            VStack(alignment: .leading, spacing: 10) {
                Text("SEMANTIC ANCHORS · 复述线索")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(.tertiary)

                ForEach(Array(lesson.retellingAnchors.enumerated()), id: \.offset) { idx, anchor in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("0\(idx + 1)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Text(anchor)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }

                if !lesson.keyExpressions.isEmpty {
                    FlowWordWrap(spacing: 8) {
                        ForEach(lesson.keyExpressions) { exp in
                            let used = draftText.localizedCaseInsensitiveContains(exp.term)
                            Text(exp.term)
                                .font(.system(size: 13, weight: used ? .semibold : .regular, design: .serif))
                                .foregroundStyle(used ? GlassPalette.celadon : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    (used ? GlassPalette.celadon : Color.primary).opacity(used ? 0.14 : 0.05),
                                    in: Capsule()
                                )
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 4)

            // 2. Clean Editorial Writing Sheet
            FrostedGlassCard(
                cornerRadius: 26,
                padding: 22,
                frostIntensity: activity.glassFrostIntensity,
                highlighted: true
            ) {
                VStack(alignment: .leading, spacing: 18) {
                    TextField(
                        "脱离原句束缚，用你自己的英语词汇与句式复述本篇内容…",
                        text: $draftText,
                        axis: .vertical
                    )
                    .lineLimit(6...12)
                    .font(.system(size: 19, weight: .regular, design: .serif))
                    .lineSpacing(5)
                    .frame(minHeight: 150, alignment: .topLeading)

                    if let res = scoreResult {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(prog.isMasteredPiece ? "内化度评分 \(res.score)/100 · 已达成五阶通关" : "内化度评分 \(res.score)/100")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(GlassPalette.celadon)
                            Text(res.comment)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider().opacity(0.18)

                    HStack {
                        Text("\(wordCount(of: draftText)) words")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.tertiary)

                        Spacer()

                        GlassActionButton(title: "完成转述", icon: "checkmark", prominent: true) {
                            let res = evaluateRetelling(draft: draftText)
                            withAnimation(.easeInOut(duration: 0.22)) {
                                scoreResult = res
                            }
                            activity.recordRetellingSubmission(lessonID: lesson.id, draft: draftText, score: res.score)
                        }
                    }
                }
            }
        }
        .onAppear {
            if !didLoadInitial {
                didLoadInitial = true
                let existing = activity.progress(for: lesson.id).retellingDraft
                if !existing.isEmpty { draftText = existing }
            }
        }
    }

    private func wordCount(of text: String) -> Int {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.count
    }

    private func evaluateRetelling(draft: String) -> (score: Int, comment: String) {
        let wc = wordCount(of: draft)
        guard wc >= 5 else {
            return (25, String(localized: "请至少用 2–3 句完整英文概括核心内容。"))
        }
        let lower = draft.lowercased()
        var anchorHits = 0
        for anchor in lesson.retellingAnchors {
            let cue = anchor.components(separatedBy: "：").last ?? anchor
            let kws = cue.components(separatedBy: "/").map { DictationDiffEngine.normalize($0) }.filter { !$0.isEmpty }
            if kws.contains(where: { lower.contains($0) }) { anchorHits += 1 }
        }
        let expHits = lesson.keyExpressions.filter { lower.contains($0.term.lowercased()) }.count
        let originalFull = lesson.contentSentences.map(\.text).joined(separator: " ").lowercased()
        let words = lower.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        var copied = 0
        if words.count >= 6 {
            for i in 0...(words.count - 6) {
                if originalFull.contains(words[i..<(i + 6)].joined(separator: " ")) { copied += 1 }
            }
        }
        let copyRatio = words.count >= 6 ? Double(copied) / Double(max(1, words.count - 5)) : 0
        let score = min(100, max(30, min(40, wc * 2) + anchorHits * 12 + expHits * 6 + Int((1.0 - copyRatio) * 20)))

        if copyRatio > 0.45 {
            return (score, String(localized: "建议减少原句照搬，尝试转换人称或同义句型来真正激活主动输出。"))
        }
        return (score, String(localized: "表达流畅且具备独立句式重构感，已计入你的日常内化记录。"))
    }
}
