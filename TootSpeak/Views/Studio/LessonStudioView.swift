import SwiftUI

struct LessonStudioView: View {
    private let initialLesson: Lesson

    init(lesson: Lesson) {
        self.initialLesson = lesson
    }

    @Environment(LibraryStore.self) private var library
    @Environment(StudyActivityStore.self) private var activity
    @Environment(AudioEngine.self) private var audio
    @Environment(\.dismiss) private var dismiss

    @Namespace private var stageNamespace
    @State private var selectedStage: LearningStage = .immersion
    @State private var sessionElapsedSeconds: Int = 0
    @State private var studyTimerTask: Task<Void, Never>?
    @State private var showingMethodSheet = false
    /// Sentence play mode the learner picked per stage during this session
    @State private var stageModes: [LearningStage: SentencePlayMode] = [:]

    /// Always the library's latest copy, so finished alignment or AI analysis shows up live.
    private var lesson: Lesson {
        library.lesson(id: initialLesson.id) ?? initialLesson
    }

    var body: some View {
        let progress = activity.progress(for: lesson.id)

        ZStack {
            AmbientGlassBackground(theme: activity.selectedTheme)

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    activeStageContent
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, 28)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    frostedStudioHeader(progress: progress)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    slimFloatingAudioCapsule
                }
                // Lyrics-style follow: keep the current sentence in view in Analysis & Recitation
                .onChange(of: audio.focusedSentenceID) { _, id in
                    scrollToFocusedSentence(id, proxy: proxy)
                }
                .onChange(of: selectedStage) { _, _ in
                    let id = audio.focusedSentenceID
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        scrollToFocusedSentence(id, proxy: proxy)
                    }
                }
            }
        }
        .sheet(isPresented: $showingMethodSheet) {
            ShangMethodGuideSheet()
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .task(id: lesson.id) {
            activity.lastActiveLessonID = lesson.id
            audio.prepareLesson(lesson, audioURL: library.audioURL(for: lesson),
                                subtitle: library.collection(id: lesson.collectionID)?.name ?? "", autoPlay: false)
            audio.onTrackCompletedPass = {
                if selectedStage == .immersion {
                    activity.recordBlindListenPass(lessonID: lesson.id, comprehension: nil)
                }
            }
        }
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            var initialStage = LearningStage.immersion
            if let idx = args.firstIndex(of: "--stage"), idx + 1 < args.count,
               let st = LearningStage(rawValue: args[idx + 1]) {
                initialStage = st
            }
            configureAudio(for: initialStage)
            selectedStage = initialStage
            startLiveSessionTimer()
        }
        .onChange(of: lesson) { _, updated in
            audio.refresh(updated)
        }
        .onDisappear {
            studyTimerTask?.cancel()
            studyTimerTask = nil
            audio.configure(sentenceScoped: false, mode: .single)
        }
    }

    // MARK: - Stage Switching & Sentence Play Modes

    private func go(to stage: LearningStage) {
        guard stage != selectedStage else { return }
        configureAudio(for: stage)
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
            selectedStage = stage
        }
    }

    /// Each stage starts silent; the previous stage's loop or playback never leaks into the next.
    private func configureAudio(for stage: LearningStage) {
        let modes = allowedModes(for: stage)
        let mode = stageModes[stage] ?? defaultMode(for: stage)
        audio.configure(sentenceScoped: !modes.isEmpty, mode: modes.contains(mode) ? mode : .single)
    }

    private func allowedModes(for stage: LearningStage) -> [SentencePlayMode] {
        switch stage {
        case .dictation: return [.loop, .single]          // never play ahead of the sentence being dictated
        case .analysis, .recitation: return [.single, .loop, .continuous]
        case .immersion, .retelling: return []
        }
    }

    private func defaultMode(for stage: LearningStage) -> SentencePlayMode {
        stage == .dictation ? .loop : .single
    }

    private func cycleSentenceMode() {
        let modes = allowedModes(for: selectedStage)
        guard !modes.isEmpty else { return }
        let idx = modes.firstIndex(of: audio.sentenceMode) ?? -1
        let next = modes[(idx + 1) % modes.count]
        audio.sentenceMode = next
        stageModes[selectedStage] = next
    }

    private func scrollToFocusedSentence(_ id: String?, proxy: ScrollViewProxy) {
        guard let id, selectedStage == .analysis || selectedStage == .recitation else { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    // MARK: - Sticky Frosted Liquid Glass Studio Header (Content Scrolls & Blurs Underneath)

    private func frostedStudioHeader(progress: LessonProgress) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())

                Spacer()

                VStack(spacing: 2) {
                    Text(lesson.title)
                        .font(.system(size: 16, weight: .semibold, design: .serif))
                        .lineLimit(1)
                    Text("\(lesson.lessonNumberLabel) · \(String(format: "%02d:%02d", sessionElapsedSeconds / 60, sessionElapsedSeconds % 60))")
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    showingMethodSheet = true
                } label: {
                    Image(systemName: "questionmark")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
            }

            // 5-Stage Liquid Glass Pill
            HStack(spacing: 2) {
                ForEach(LearningStage.allCases) { stage in
                    let isSelected = (selectedStage == stage)
                    let isDone = progress.completedStages.contains(stage)

                    Button {
                        go(to: stage)
                    } label: {
                        HStack(spacing: 4) {
                            if isDone {
                                Circle()
                                    .fill(GlassPalette.celadon)
                                    .frame(width: 5, height: 5)
                            }
                            Text(stage.tabTitle)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        }
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(0.12))
                                    .matchedGeometryEffect(id: "stageActive", in: stageNamespace)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .glassEffect(.regular, in: Capsule(style: .continuous))
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.22)
        }
    }

    // MARK: - Active Stage Content

    @ViewBuilder
    private var activeStageContent: some View {
        switch selectedStage {
        case .immersion:
            ImmersionStageView(lesson: lesson) {
                go(to: .dictation)
            }
        case .dictation:
            DictationStageView(lesson: lesson) {
                go(to: .analysis)
            }
        case .analysis:
            AnalysisStageView(lesson: lesson) {
                go(to: .recitation)
            }
        case .recitation:
            RecitationStageView(lesson: lesson) {
                go(to: .retelling)
            }
        case .retelling:
            RetellingStageView(lesson: lesson)
        }
    }

    // MARK: - Slim Native Liquid Glass Audio Capsule

    private var slimFloatingAudioCapsule: some View {
        let rates: [Float] = [0.75, 0.9, 1.0, 1.15, 1.25]
        let progressRatio = audio.duration > 0 ? min(1.0, max(0.0, audio.currentTime / audio.duration)) : 0
        // Dictation, Analysis & Recitation work sentence by sentence: the transport steps sentences
        let sentenceTransport = !allowedModes(for: selectedStage).isEmpty

        return VStack(spacing: 4) {
            if case .failed(let message) = audio.sourceState {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(GlassPalette.roseQuartz)
            }

            HStack(spacing: 18) {
                Menu {
                    ForEach(rates, id: \.self) { rate in
                        Button(String(format: "%.2gx", rate)) {
                            audio.playbackRate = rate
                        }
                    }
                } label: {
                    Text(String(format: "%.2gx", audio.playbackRate))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .leading)
                }
                .buttonStyle(.plain)

                Button {
                    if sentenceTransport {
                        audio.stepSentence(by: -1, in: lesson.contentSentences)
                    } else {
                        audio.seek(to: max(0, audio.currentTime - 5))
                    }
                } label: {
                    Image(systemName: sentenceTransport ? "backward.end.fill" : "gobackward.5")
                        .font(.system(size: sentenceTransport ? 14 : 16, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(sentenceTransport ? "上一句" : "后退 5 秒")

                Button {
                    audio.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.primary)
                            .frame(width: 42, height: 42)
                        Image(systemName: audio.isPlayingOrLooping ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color(UIColor.systemBackground))
                            .offset(x: audio.isPlayingOrLooping ? 0 : 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(audio.isPlayingOrLooping ? "暂停" : (sentenceTransport ? "播放本句" : "播放"))

                Button {
                    if sentenceTransport {
                        audio.stepSentence(by: 1, in: lesson.contentSentences)
                    } else {
                        audio.seek(to: min(audio.duration, audio.currentTime + 5))
                    }
                } label: {
                    Image(systemName: sentenceTransport ? "forward.end.fill" : "goforward.5")
                        .font(.system(size: sentenceTransport ? 14 : 16, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(sentenceTransport ? "下一句" : "前进 5 秒")

                if sentenceTransport {
                    Button {
                        cycleSentenceMode()
                    } label: {
                        Text(sentenceModeLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                            .contentTransition(.numericText())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("播放方式：\(audio.sentenceMode.title)")
                } else {
                    Text(formatSeconds(audio.currentTime))
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .overlay(alignment: .top) {
                GeometryReader { geo in
                    Capsule()
                        .fill(GlassPalette.celadon.opacity(0.85))
                        .frame(width: max(0, geo.size.width * progressRatio), height: 1.5)
                }
                .frame(height: 1.5)
                .padding(.horizontal, 22)
            }
            .glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var sentenceModeLabel: String {
        if audio.sentenceMode == .loop && audio.currentSentenceLoopCount > 0 {
            return String(localized: "循环\(audio.currentSentenceLoopCount)")
        }
        return audio.sentenceMode.title
    }

    private func formatSeconds(_ s: Double) -> String {
        let total = max(0, Int(s))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func startLiveSessionTimer() {
        studyTimerTask?.cancel()
        studyTimerTask = Task { @MainActor in
            var tickCounter = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                sessionElapsedSeconds += 1
                tickCounter += 1
                if tickCounter >= 5 {
                    activity.recordStudySeconds(5, stage: selectedStage, lessonID: lesson.id)
                    tickCounter = 0
                }
            }
        }
    }
}
