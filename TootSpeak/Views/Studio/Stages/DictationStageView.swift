import SwiftUI

struct DictationStageView: View {
    let lesson: Lesson
    let onProceedToAnalysis: () -> Void

    enum InputMode: String, CaseIterable {
        case typewriter = "拼写"
        case wordBlocks = "词块"

        var title: LocalizedStringKey {
            switch self {
            case .typewriter: return "拼写"
            case .wordBlocks: return "词块"
            }
        }
    }

    @Environment(StudyActivityStore.self) private var activity
    @Environment(AudioEngine.self) private var audio

    @State private var sentenceIndex: Int = 0
    @State private var inputMode: InputMode = .typewriter
    @State private var typedText: String = ""
    @State private var evaluation: DictationEvaluation?
    @State private var didRestorePosition = false
    @State private var shuffledChips: [WordChip] = []
    @State private var selectedChips: [WordChip] = []

    struct WordChip: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let isDistractor: Bool
    }

    private var sentences: [LessonSentence] {
        lesson.contentSentences
    }

    private var currentSentence: LessonSentence {
        sentences[min(max(0, sentenceIndex), max(0, sentences.count - 1))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // 1. Minimalist Whisper Controls Row (No Box!)
            HStack(alignment: .center) {
                HStack(spacing: 14) {
                    Button {
                        moveSentence(delta: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(sentenceIndex > 0 ? .primary : .tertiary)
                    }
                    .disabled(sentenceIndex == 0)
                    .buttonStyle(.plain)

                    Text(String(format: "%02d / %02d", sentenceIndex + 1, sentences.count))
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)

                    Button {
                        moveSentence(delta: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(sentenceIndex < sentences.count - 1 ? .primary : .tertiary)
                    }
                    .disabled(sentenceIndex >= sentences.count - 1)
                    .buttonStyle(.plain)
                }

                Spacer()

                HStack(spacing: 14) {
                    HStack(spacing: 2) {
                        ForEach(InputMode.allCases, id: \.self) { mode in
                            let active = (inputMode == mode)
                            Button {
                                inputMode = mode
                                evaluation = nil
                            } label: {
                                Text(mode.title)
                                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                                    .foregroundStyle(active ? .primary : .secondary)
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule().fill(active ? Color.primary.opacity(0.12) : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
            .padding(.horizontal, 4)

            // 2. Single Focal Dictation Sheet (All Attention Here)
            FrostedGlassCard(
                cornerRadius: 28,
                padding: 24,
                frostIntensity: activity.glassFrostIntensity,
                highlighted: true
            ) {
                VStack(alignment: .leading, spacing: 24) {
                    if let eval = evaluation {
                        inlineEditorialDiffView(eval: eval)
                    } else if inputMode == .typewriter {
                        minimalTypewriterCanvas
                    } else {
                        minimalWordBlocksCanvas
                    }

                    Divider().opacity(0.18)

                    // Action Footer inside Focal Sheet
                    HStack {
                        Button {
                            audio.playSentence(currentSentence)
                        } label: {
                            Label("重听此句", systemImage: "speaker.wave.2")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        if evaluation != nil {
                            Button("重写") {
                                resetSentenceWorkspace(playAudio: true)
                            }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 12)
                        }

                        Spacer()

                        if evaluation == nil {
                            GlassActionButton(title: "核对批改", icon: "checkmark", prominent: true) {
                                submitCurrentDictation()
                            }
                        } else if sentenceIndex < sentences.count - 1 {
                            GlassActionButton(title: "下一句", icon: "arrow.right", prominent: true) {
                                moveSentence(delta: 1)
                            }
                        } else {
                            GlassActionButton(title: "进入精析", icon: "arrow.right", prominent: true) {
                                onProceedToAnalysis()
                            }
                        }
                    }
                }
            }

            if audio.currentSentenceLoopCount >= 6 && evaluation == nil {
                Text("已复听 \(audio.currentSentenceLoopCount) 次 · 听不出的连读虚词建议直接点击「核对批改」定位盲区。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
        }
        .onAppear {
            restoreSentencePosition()
            prepareChipsForCurrentSentence()
        }
        .task {
            // Runs after the studio configured the stage's play mode: start on the current sentence
            await Task.yield()
            if audio.focusedSentenceID != currentSentence.id || !audio.isPlayingOrLooping {
                audio.playSentence(currentSentence)
            }
        }
        .onChange(of: sentenceIndex) { _, _ in
            resetSentenceWorkspace(playAudio: true)
        }
        // The audio capsule's previous/next buttons move the shared current sentence
        .onChange(of: audio.focusedSentenceID) { _, id in
            if let idx = sentences.firstIndex(where: { $0.id == id }), idx != sentenceIndex {
                sentenceIndex = idx
            }
        }
        // Typing holds the loop; it repeats once the learner pauses
        .onChange(of: typedText) { _, _ in
            audio.deferLoopReplay()
        }
        .onChange(of: selectedChips) { _, _ in
            audio.deferLoopReplay()
        }
    }

    // MARK: - Clean Literary Typewriter Canvas

    private var minimalTypewriterCanvas: some View {
        VStack(alignment: .leading, spacing: 18) {
            TextField("凭听觉输入听到的英文原句…", text: $typedText, axis: .vertical)
                .lineLimit(4...8)
                .font(.system(size: 21, weight: .regular, design: .serif))
                .lineSpacing(5)
                .textInputAutocapitalization(.sentences)
                .autocorrectionDisabled(true)
                .frame(minHeight: 120, alignment: .topLeading)

            HStack(spacing: 8) {
                ForEach(["'s", "n't", "'re", "'ve", "'d", ",", "?"], id: \.self) { token in
                    Button {
                        typedText += token
                    } label: {
                        Text(token)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Clean Word Blocks Canvas

    private var minimalWordBlocksCanvas: some View {
        VStack(alignment: .leading, spacing: 20) {
            Group {
                if selectedChips.isEmpty {
                    Text("轻触下方词块重组听到的句子…")
                        .font(.system(size: 19, design: .serif))
                        .foregroundStyle(.tertiary)
                } else {
                    FlowWordWrap(spacing: 8) {
                        ForEach(selectedChips) { chip in
                            Button {
                                selectedChips.removeAll { $0.id == chip.id }
                                shuffledChips.append(chip)
                            } label: {
                                Text(chip.text)
                                    .font(.system(size: 18, weight: .medium, design: .serif))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(minHeight: 72, alignment: .topLeading)

            FlowWordWrap(spacing: 8) {
                ForEach(shuffledChips) { chip in
                    Button {
                        shuffledChips.removeAll { $0.id == chip.id }
                        selectedChips.append(chip)
                    } label: {
                        Text(chip.text)
                            .font(.system(size: 16, design: .serif))
                            .foregroundStyle(.primary.opacity(0.88))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Refined Editorial Inline Diff (Zero Clunky Boxes)

    private func inlineEditorialDiffView(eval: DictationEvaluation) -> some View {
        let pct = Int((eval.accuracy * 100).rounded())

        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("准确率 \(pct)%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(pct >= 85 ? GlassPalette.celadon : GlassPalette.champagne)
                Spacer()
                Text("红线为弱读漏听 · 金色为拼写偏差")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            FlowWordWrap(spacing: 7) {
                ForEach(Array(eval.tokens.enumerated()), id: \.offset) { _, token in
                    switch token {
                    case .exact(let word):
                        Text(word)
                            .font(.system(size: 22, weight: .regular, design: .serif))
                            .foregroundStyle(.primary)
                    case .nearMiss(let expected, _):
                        Text(expected)
                            .font(.system(size: 22, weight: .semibold, design: .serif))
                            .foregroundStyle(GlassPalette.champagne)
                    case .missedWeakForm(let expected):
                        Text(expected)
                            .font(.system(size: 22, weight: .semibold, design: .serif))
                            .foregroundStyle(GlassPalette.roseQuartz)
                            .underline(true, color: GlassPalette.roseQuartz)
                    case .missedContent(let expected):
                        Text(expected)
                            .font(.system(size: 22, weight: .medium, design: .serif))
                            .foregroundStyle(.secondary)
                            .underline(true, color: .secondary)
                    }
                }
            }
            .padding(.vertical, 6)

            if !currentSentence.liaisonHints.isEmpty {
                Text(currentSentence.liaisonHints.joined(separator: "   ·   "))
                    .font(.system(size: 12))
                    .foregroundStyle(GlassPalette.celadon)
            }
        }
    }

    // MARK: - Actions

    private func moveSentence(delta: Int) {
        let next = min(max(0, sentenceIndex + delta), max(0, sentences.count - 1))
        guard next != sentenceIndex else { return }
        sentenceIndex = next
    }

    private func resetSentenceWorkspace(playAudio: Bool) {
        typedText = ""
        evaluation = nil
        prepareChipsForCurrentSentence()
        // Skip when the capsule already started this sentence
        if playAudio && (audio.focusedSentenceID != currentSentence.id || !audio.isPlayingOrLooping) {
            audio.playSentence(currentSentence)
        }
    }

    /// Continue on the sentence the learner was last on in another stage, else the first one not yet dictated.
    private func restoreSentencePosition() {
        guard !didRestorePosition else { return }
        didRestorePosition = true
        let dictated = activity.progress(for: lesson.id).dictatedSentenceIDs
        let target = sentences.firstIndex(where: { $0.id == audio.focusedSentenceID })
            ?? sentences.firstIndex(where: { !dictated.contains($0.id) })
            ?? 0
        if target != sentenceIndex {
            sentenceIndex = target
        }
    }

    private func prepareChipsForCurrentSentence() {
        let rawWords = currentSentence.text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        var chips = rawWords.map { WordChip(text: $0, isDistractor: false) }
        let distractors = ["the", "a", "to", "of", "had"]
            .filter { cand in !rawWords.contains(where: { $0.lowercased() == cand }) }
            .prefix(2)
        for d in distractors {
            chips.append(WordChip(text: d, isDistractor: true))
        }
        selectedChips = []
        shuffledChips = chips.shuffled()
    }

    private func submitCurrentDictation() {
        let candidate = (inputMode == .typewriter)
            ? typedText
            : selectedChips.map(\.text).joined(separator: " ")
        let result = DictationDiffEngine.evaluate(expectedSentence: currentSentence.text, userTyped: candidate)
        withAnimation(.easeInOut(duration: 0.22)) {
            evaluation = result
        }
        // Hear it once more against the answer, then stay quiet while reading the diff
        audio.playSentence(currentSentence, once: true)
        activity.recordSentenceDictated(
            lessonID: lesson.id,
            sentenceID: currentSentence.id,
            totalContentSentences: sentences.count,
            evaluation: result
        )
    }
}

// MARK: - Adaptive Wrapping Flow Layout

struct FlowWordWrap: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
