import SwiftUI
import Translation

struct AnalysisStageView: View {
    let lesson: Lesson
    let onProceedToRecitation: () -> Void

    @Environment(StudyActivityStore.self) private var activity
    @Environment(AudioEngine.self) private var audio
    @Environment(LibraryStore.self) private var library
    @Environment(ImportCoordinator.self) private var importer
    @Environment(AISettingsStore.self) private var ai

    @State private var inspectedWord: String?
    @State private var inspectedSentenceText: String = ""
    @State private var showingSystemDict = false
    @State private var sharingPrompt: LessonSharingPrompt?
    @State private var showingTranslation = false
    @State private var translationTargetText: String = ""
    /// Inline translation of the current sentence is revealed on demand (think first, then check)
    @State private var revealTranslation = false
    /// The learner asked for the analysis here, so bring its live view into sight when it starts
    /// (as for a lesson with no notes yet, where the analysis is all there is to wait for)
    @State private var analysisRequestedHere = false

    var body: some View {
        let prog = activity.progress(for: lesson.id)
        // The shared "current sentence" (set by tapping, the capsule, or 连播 following the narration)
        let focusedID = audio.focusedSentenceID ?? lesson.contentSentences.first?.id
        let missedSet = Set(prog.missedWords)

        let liveAnalysis = importer.liveAnalysis(for: lesson.id)

        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 26) {
                // 0. A running analysis leads the page: its notes are what the learner is waiting for
                if let liveAnalysis, let phase = importer.phase(for: lesson.id) {
                    AnalysisLiveView(lesson: lesson, live: liveAnalysis, label: phase.label)
                        .id(Self.liveAnalysisID)
                        .transition(.opacity)
                }

                // 1. Apple Music Live-Lyrics Style Flowing Literary Passage (Zero Box Clutter!)
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(lesson.contentSentences) { sentence in
                        let isCurrent = (focusedID == sentence.id)

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 4) {
                                Button {
                                    audio.playSentence(sentence)
                                } label: {
                                    Image(systemName: "play.circle")
                                        .font(.system(size: 22))
                                        .foregroundStyle(isCurrent ? .primary : .secondary)
                                        .padding(.top, 2)
                                        .frame(width: 44, height: 44, alignment: .top)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("播放本句，\(sentence.text)")
                                .accessibilityIdentifier("analysis.play.\(sentence.id)")

                                if isCurrent {
                                    // Active sentence: Tappable individual words at full luminance
                                    tappableActiveSentence(sentence: sentence, missedWords: missedSet)
                                } else {
                                    // Receded surrounding sentences: Calm, breathable literary flow
                                    Text(sentence.text)
                                        .font(.system(size: 19, weight: .regular, design: .serif))
                                        .foregroundStyle(.primary.opacity(0.38))
                                        .lineSpacing(4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                audio.playSentence(sentence)
                                            }
                                        }
                                }
                            }

                            if isCurrent {
                                if let notes = sentence.notes {
                                    sentenceNotesView(notes)
                                } else {
                                    fallbackHints(for: sentence)
                                }

                                // Word inspector opens right under the sentence it belongs to
                                if let word = inspectedWord {
                                    minimalWordInspector(word: word)
                                        .padding(.top, 4)
                                        .transition(.opacity)
                                }
                            }
                        }
                        .id(sentence.id)
                        .animation(.easeInOut(duration: 0.22), value: isCurrent)
                    }
                }
                .padding(.horizontal, 4)

                // 2. Clean Glossary Sheet at Bottom of Passage
                if !lesson.collocations.isEmpty {
                    collocationSheet(lesson.collocations)
                } else if !lesson.keyExpressions.isEmpty {
                    keyExpressionSheet
                }

                if liveAnalysis == nil && (!lesson.hasStudyNotes || importer.phase(for: lesson.id)?.isActive == true) {
                    aiAnalysisStatus(importer.phase(for: lesson.id))
                }

                HStack {
                    Text("轻触句子播放 · 轻触高亮句单词查词")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    GlassActionButton(title: "进入背诵", icon: "arrow.right", prominent: true) {
                        activity.markAnalysisCompleted(lessonID: lesson.id)
                        onProceedToRecitation()
                    }
                }
                .padding(.horizontal, 4)
            }
            .sheet(isPresented: $showingSystemDict) {
                if let word = inspectedWord {
                    SystemDictionarySheet(term: word)
                }
            }
            .translationPresentation(isPresented: $showingTranslation, text: translationTargetText)
            .lessonSharingAlert($sharingPrompt, ai: ai)
            .onChange(of: audio.focusedSentenceID) { _, _ in
                inspectedWord = nil
                revealTranslation = false
            }
            .animation(.easeInOut(duration: 0.3), value: liveAnalysis != nil)
            .onChange(of: liveAnalysis != nil) { _, running in
                guard running, analysisRequestedHere || !lesson.hasStudyNotes else { return }
                analysisRequestedHere = false
                withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(Self.liveAnalysisID, anchor: .top) }
            }
        }
    }

    private static let liveAnalysisID = "analysis.live"

    // MARK: - AI analysis entry point (lessons without notes)

    private func aiAnalysisStatus(_ phase: ImportCoordinator.Phase?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            switch phase {
            case .some(let p) where p.isActive:
                Text(p.label)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                ProgressView().controlSize(.small)
            case .some(.failed(let message)):
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(GlassPalette.roseQuartz)
                    .lineLimit(2)
                Spacer()
                Button("重试", action: requestAnalysis)
                    .font(.system(size: 13, weight: .medium))
                    .disabled(!ai.isConfigured)
            default:
                Text(ai.isConfigured ? "用 \(ai.summary) 生成译文、结构、用法与朗读提示" : "在「设置 › AI 解析服务」中配置 AI 后，可生成逐句精析")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                if ai.isConfigured {
                    Button("AI 解析本课", action: requestAnalysis)
                        .font(.system(size: 13, weight: .semibold))
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func requestAnalysis() {
        LessonSharingPrompt.request(from: ai, prompt: $sharingPrompt) {
            analysisRequestedHere = true
            importer.analyze(lesson.id, grantID: $0)
        }
    }

    // MARK: - Sentence Notes (structure · usage · connected speech · translation)

    private func sentenceNotesView(_ notes: SentenceNotes) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if !notes.structure.isEmpty {
                    Text(notes.structure)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                translationToggle(active: revealTranslation) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        revealTranslation.toggle()
                    }
                }
            }

            if revealTranslation {
                Text(notes.translation)
                    .font(.system(size: 15))
                    .foregroundStyle(.primary.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }

            ForEach(Array(notes.points.enumerated()), id: \.offset) { _, point in
                noteLine(point)
            }

            if !notes.speech.isEmpty {
                Text(notes.speech.joined(separator: "   ·   "))
                    .font(.system(size: 12))
                    .foregroundStyle(GlassPalette.celadon)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "词或短语：说明" — the term half is emphasised, the explanation stays quiet.
    private func noteLine(_ point: String) -> some View {
        let parts = point.split(separator: "：", maxSplits: 1).map(String.init)
        var line = AttributedString()
        if parts.count == 2 {
            var term = AttributedString(parts[0])
            term.font = .system(size: 13, weight: .semibold, design: .serif)
            term.foregroundColor = .primary
            var rest = AttributedString("  " + parts[1])
            rest.font = .system(size: 13)
            rest.foregroundColor = .secondary
            line = term + rest
        } else {
            line = AttributedString(point)
            line.font = .system(size: 13)
            line.foregroundColor = .secondary
        }
        return Text(line)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Lessons without generated notes keep the heuristic hints and the system translator.
    private func fallbackHints(for sentence: LessonSentence) -> some View {
        HStack(spacing: 12) {
            if !sentence.liaisonHints.isEmpty {
                Text(sentence.liaisonHints.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundStyle(GlassPalette.celadon)
            }
            if let gNote = sentence.grammarNote {
                Text(gNote)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            translationToggle(active: false) {
                translationTargetText = sentence.text
                showingTranslation = true
            }
        }
    }

    private func translationToggle(active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("译")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(active ? 0.16 : 0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(active ? "隐藏译文" : "显示译文")
    }

    // MARK: - Collocations (generated) / Key Expressions (fallback)

    private func collocationSheet(_ collocations: [Collocation]) -> some View {
        FrostedGlassCard(
            cornerRadius: 24,
            padding: 20,
            frostIntensity: activity.glassFrostIntensity
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Text("核心词搭")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)

                ForEach(Array(collocations.enumerated()), id: \.element.id) { idx, col in
                    let saved = activity.isWordSaved(col.phrase, lessonID: lesson.id)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Button {
                                audio.speakWord(col.phrase)
                            } label: {
                                Text(col.phrase)
                                    .font(.system(size: 16, weight: .semibold, design: .serif))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.plain)

                            Text(col.ipa)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)

                            Spacer(minLength: 0)

                            Button {
                                activity.toggleSaveVocabulary(
                                    term: col.phrase,
                                    pos: col.category,
                                    phonetic: col.ipa,
                                    meaning: col.meaning,
                                    contextSentence: sentenceText(id: col.sentenceID),
                                    lesson: lesson,
                        collectionName: library.collection(id: lesson.collectionID)?.name
                                )
                            } label: {
                                Image(systemName: saved ? "bookmark.fill" : "bookmark")
                                    .font(.system(size: 13))
                                    .foregroundStyle(saved ? GlassPalette.celadon : Color.secondary.opacity(0.55))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(saved ? "移出词本" : "收入词本")
                        }

                        Text(col.meaning)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        if !col.usage.isEmpty {
                            Text(col.usage)
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if idx < collocations.count - 1 {
                        Divider().opacity(0.15)
                    }
                }
            }
        }
    }

    private var keyExpressionSheet: some View {
        FrostedGlassCard(
            cornerRadius: 24,
            padding: 20,
            frostIntensity: activity.glassFrostIntensity
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text("核心词汇")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)

                ForEach(lesson.keyExpressions) { exp in
                    // Placeholder entries from the old build get real data from the offline lexicon
                    let found = exp.pos == "core" ? library.lookup(exp.term) : nil
                    let phonetic = found.map { $0.phonetic.isEmpty ? "" : "/\($0.phonetic)/" } ?? exp.phonetic
                    let meaning = found?.senses.first ?? exp.meaning
                    let saved = activity.isWordSaved(exp.term, lessonID: lesson.id)

                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Button {
                            audio.speakWord(exp.term)
                        } label: {
                            Text(exp.term)
                                .font(.system(size: 16, weight: .semibold, design: .serif))
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)

                        Text(phonetic)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.tertiary)

                        Text(meaning)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer()

                        Button {
                            activity.toggleSaveVocabulary(
                                term: exp.term,
                                pos: found == nil ? exp.pos : "word",
                                phonetic: phonetic,
                                meaning: meaning,
                                contextSentence: lesson.contentSentences.first(where: {
                                    $0.text.localizedCaseInsensitiveContains(exp.term)
                                })?.text ?? lesson.title,
                                lesson: lesson,
                        collectionName: library.collection(id: lesson.collectionID)?.name
                            )
                        } label: {
                            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 13))
                                .foregroundStyle(saved ? GlassPalette.celadon : Color.secondary.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func sentenceText(id: String) -> String {
        lesson.contentSentences.first { $0.id == id }?.text ?? lesson.title
    }

    // MARK: - Word Inspector (offline dictionary, no leaving the app)

    private func minimalWordInspector(word: String) -> some View {
        let cleaned = DictationDiffEngine.normalize(word)
        let found = library.lookup(cleaned)
        let headword = found?.headword ?? cleaned
        let phonetic = found.map { $0.phonetic.isEmpty ? "" : "/\($0.phonetic)/" } ?? ""
        let isSaved = activity.isWordSaved(headword, lessonID: lesson.id)

        return FrostedGlassCard(
            cornerRadius: 20,
            padding: 16,
            frostIntensity: activity.glassFrostIntensity,
            highlighted: true
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(headword)
                        .font(.system(size: 20, weight: .semibold, design: .serif))
                    if !phonetic.isEmpty {
                        Text(phonetic)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if let lemma = found?.lemma {
                        Text("原形 \(lemma)")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button {
                        inspectedWord = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }

                if let senses = found?.senses, !senses.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(senses.enumerated()), id: \.offset) { _, sense in
                            Text(sense)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Text("离线词库未收录，可查系统词典")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 12) {
                    Button("发音") { audio.speakWord(headword) }
                    Text("·").foregroundStyle(.tertiary)
                    Button("系统词典") { showingSystemDict = true }
                    Spacer()
                    Button {
                        activity.toggleSaveVocabulary(
                            term: headword,
                            pos: "word",
                            phonetic: phonetic,
                            meaning: found?.senses.first ?? String(localized: "摘自《\(lesson.title)》"),
                            contextSentence: inspectedSentenceText,
                            lesson: lesson,
                        collectionName: library.collection(id: lesson.collectionID)?.name
                        )
                    } label: {
                        Label(isSaved ? "已收入词本" : "收入词本", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isSaved ? GlassPalette.celadon : .primary)
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .buttonStyle(.plain)
            }
        }
    }

    private func tappableActiveSentence(sentence: LessonSentence, missedWords: Set<String>) -> some View {
        let tokens = sentence.text.components(separatedBy: .whitespaces).filter { !$0.isEmpty }

        return FlowWordWrap(spacing: 6) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                let norm = DictationDiffEngine.normalize(token)
                let wasMissed = missedWords.contains(norm)

                Button {
                    guard !norm.isEmpty else { return }
                    withAnimation(.easeInOut(duration: 0.18)) {
                        inspectedWord = norm
                    }
                    inspectedSentenceText = sentence.text
                    audio.speakWord(norm)
                } label: {
                    Text(token)
                        .font(.system(size: 23, weight: .medium, design: .serif))
                        .foregroundStyle(wasMissed ? GlassPalette.roseQuartz : .primary)
                        .underline(wasMissed, color: GlassPalette.roseQuartz.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
