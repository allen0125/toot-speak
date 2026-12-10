import SwiftUI

struct RecitationStageView: View {
    let lesson: Lesson
    let onProceedToRetelling: () -> Void

    enum ClozeMode: String, CaseIterable {
        case halfSkeleton = "骨架"
        case initials = "首字母"
        case fullBlind = "全盲"
        case fullText = "原文"

        var title: LocalizedStringKey {
            switch self {
            case .halfSkeleton: return "骨架"
            case .initials: return "首字母"
            case .fullBlind: return "全盲"
            case .fullText: return "原文"
            }
        }
    }

    @Environment(StudyActivityStore.self) private var activity
    @Environment(AudioEngine.self) private var audio

    @State private var clozeMode: ClozeMode = .halfSkeleton
    @State private var shadowRecorder = VoiceShadowRecorder()

    private var contentSentences: [LessonSentence] {
        lesson.contentSentences
    }

    private var contentSpanDuration: Double {
        guard let first = contentSentences.first, let last = contentSentences.last else {
            return lesson.duration
        }
        return max(8.0, last.endTime - first.startTime)
    }

    var body: some View {
        let prog = activity.progress(for: lesson.id)
        let focusedID = audio.focusedSentenceID ?? contentSentences.first?.id

        VStack(alignment: .leading, spacing: 24) {
            // 1. Quiet Top Mode Bar & Target WPM
            HStack {
                HStack(spacing: 2) {
                    ForEach(ClozeMode.allCases, id: \.self) { mode in
                        let selected = (clozeMode == mode)
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                clozeMode = mode
                            }
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(selected ? Color.primary.opacity(0.12) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.06), in: Capsule())

                Spacer()

                Text("原速 \(lesson.nativeWPM) WPM")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            // 2. Teleprompter Flowing Recitation Passage (Zero Card Stack!)
            VStack(alignment: .leading, spacing: 20) {
                ForEach(contentSentences) { sentence in
                    let isActive = (focusedID == sentence.id)
                    let sweep = sentenceSweepProgress(sentence)

                    VStack(alignment: .leading, spacing: 7) {
                        Text(maskedText(for: sentence.text))
                            .font(.system(size: isActive ? 22 : 18, weight: isActive ? .medium : .regular, design: .serif))
                            .foregroundStyle(isActive ? Color.primary : Color.primary.opacity(0.36))
                            .blur(radius: clozeMode == .fullBlind ? 6 : 0)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if isActive {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.08))
                                    Capsule()
                                        .fill(GlassPalette.champagne)
                                        .frame(width: geo.size.width * sweep)
                                }
                            }
                            .frame(height: 2)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        audio.playSentence(sentence)
                    }
                    .id(sentence.id)
                    .animation(.easeInOut(duration: 0.2), value: isActive)
                }
            }
            .padding(.horizontal, 4)

            // 3. Sleek Compact Voice Shadow Capsule
            FrostedGlassCard(
                cornerRadius: 22,
                padding: 16,
                frostIntensity: activity.glassFrostIntensity
            ) {
                HStack(spacing: 12) {
                    Button {
                        Task {
                            let wasRecording = shadowRecorder.isRecording
                            await shadowRecorder.toggleRecording { audio.pause() }
                            if wasRecording && shadowRecorder.hasRecording {
                                let ratio = min(1.0, contentSpanDuration / max(1.0, shadowRecorder.recordedDuration))
                                activity.recordRecitationPass(lessonID: lesson.id, speedSyncRatio: ratio)
                            }
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(shadowRecorder.isRecording ? GlassPalette.roseQuartz : GlassPalette.celadon)
                                .frame(width: 8, height: 8)
                            Text(shadowRecorder.isRecording
                                 ? "录音中 \(Int(shadowRecorder.recordedDuration.rounded()))s"
                                 : "脱稿录音比对")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if shadowRecorder.hasRecording && !shadowRecorder.isRecording {
                        Button {
                            audio.pause()
                            shadowRecorder.playRecordedVoice()
                        } label: {
                            Label(shadowRecorder.isPlayingRecording ? "停止" : "回放", systemImage: "waveform")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    GlassActionButton(title: "进入转述", icon: "arrow.right", prominent: true) {
                        if prog.recitationPasses == 0 {
                            activity.recordRecitationPass(lessonID: lesson.id, speedSyncRatio: 0.94)
                        }
                        onProceedToRetelling()
                    }
                }
            }
        }
        .onDisappear {
            if shadowRecorder.isRecording {
                shadowRecorder.stopRecording()
            }
        }
    }

    private func sentenceSweepProgress(_ sentence: LessonSentence) -> CGFloat {
        if audio.currentTime <= sentence.startTime { return 0 }
        if audio.currentTime >= sentence.endTime { return 1.0 }
        let ratio = (audio.currentTime - sentence.startTime) / max(0.3, sentence.endTime - sentence.startTime)
        return CGFloat(min(1.0, max(0.0, ratio)))
    }

    private func maskedText(for text: String) -> String {
        if clozeMode == .fullText || clozeMode == .fullBlind {
            return text
        }
        let words = text.components(separatedBy: .whitespaces)
        switch clozeMode {
        case .halfSkeleton:
            return words.enumerated().map { idx, w in
                let norm = DictationDiffEngine.normalize(w)
                if norm.count <= 3 || idx % 2 == 0 { return w }
                let punc = w.filter { !$0.isLetter && !$0.isNumber && $0 != "'" }
                return String(repeating: "_", count: min(5, norm.count)) + punc
            }.joined(separator: " ")

        case .initials:
            return words.map { w in
                guard let first = w.first else { return w }
                let norm = DictationDiffEngine.normalize(w)
                if norm.count <= 1 { return w }
                let trailingPunc = w.reversed().prefix(while: { !$0.isLetter && !$0.isNumber })
                return "\(first)" + String(repeating: "_", count: min(4, norm.count - 1)) + String(trailingPunc.reversed())
            }.joined(separator: " ")

        default:
            return text
        }
    }
}
