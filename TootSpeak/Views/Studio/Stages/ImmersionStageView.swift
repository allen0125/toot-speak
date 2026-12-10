import SwiftUI

struct ImmersionStageView: View {
    let lesson: Lesson
    let onProceedToDictation: () -> Void

    @Environment(StudyActivityStore.self) private var activity
    @Environment(AudioEngine.self) private var audio

    @State private var breathe = false
    @State private var peekCurrentSentence = false

    var body: some View {
        let prog = activity.progress(for: lesson.id)

        VStack(spacing: 34) {
            Spacer(minLength: 16)

            // 1. Minimalist Breathing Acoustic Glass Halo (Open Canvas, Zero Card Clutter)
            Button {
                if !audio.isPlaying && audio.currentTime > lesson.duration - 2 {
                    audio.seek(to: 0)
                }
                audio.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                        .frame(width: 210, height: 210)
                        .scaleEffect(audio.isPlaying && breathe ? 1.08 : 0.96)

                    Circle()
                        .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                        .frame(width: 164, height: 164)
                        .scaleEffect(audio.isPlaying && breathe ? 1.04 : 0.98)

                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 118, height: 118)
                        .overlay {
                            Circle()
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                        }
                        .shadow(color: Color.black.opacity(0.25), radius: 24, y: 10)

                    VStack(spacing: 7) {
                        Image(systemName: audio.isPlaying ? "waveform" : "headphones")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.primary)
                            .symbolEffect(.variableColor.iterative, isActive: audio.isPlaying)

                        Text(audio.isPlaying ? "盲听中" : "轻触盲听")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .onAppear {
                withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                    breathe = true
                }
            }

            // 2. Pass Dots & Spoken Guiding Question in Literary Serif
            VStack(spacing: 18) {
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { idx in
                        Circle()
                            .fill(idx < prog.blindListenPasses ? GlassPalette.celadon : Color.primary.opacity(0.18))
                            .frame(width: 6, height: 6)
                    }
                    Text("已完成 \(prog.blindListenPasses)/3 遍无字盲听")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    Button("+1") {
                        activity.recordBlindListenPass(lessonID: lesson.id, comprehension: nil)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(GlassPalette.celadon)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(GlassPalette.celadon.opacity(0.12), in: Capsule())
                }

                if let question = lesson.guidingQuestion {
                    VStack(spacing: 8) {
                        Text("GUIDING QUESTION")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.5)
                            .foregroundStyle(.tertiary)

                        Text("“\(question)”")
                            .font(.system(size: 20, weight: .regular, design: .serif))
                            .italic()
                            .multilineTextAlignment(.center)
                            .lineSpacing(4)
                            .padding(.horizontal, 12)
                    }
                }

                if peekCurrentSentence, let current = audio.activeSentence(in: lesson.contentSentences) {
                    Text(current.text)
                        .font(.system(size: 15, design: .serif))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .transition(.opacity)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        peekCurrentSentence.toggle()
                    }
                } label: {
                    Text(peekCurrentSentence ? "隐藏字幕" : "短暂透视当前句")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 10)

            // 3. Quiet Single-Row Comprehension Calibration & Next CTA
            FrostedGlassCard(
                cornerRadius: 22,
                padding: 16,
                frostIntensity: activity.glassFrostIntensity
            ) {
                HStack(spacing: 10) {
                    ForEach([(1, LocalizedStringKey("模糊")), (2, LocalizedStringKey("大意")), (3, LocalizedStringKey("清晰"))], id: \.0) { level, title in
                        let selected = (prog.comprehensionLevel == level)
                        Button {
                            activity.updateComprehension(lessonID: lesson.id, level: level)
                        } label: {
                            Text(title)
                                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(selected ? Color.primary.opacity(0.14) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    GlassActionButton(title: "进入听写", icon: "arrow.right", prominent: true) {
                        if prog.blindListenPasses == 0 {
                            activity.recordBlindListenPass(lessonID: lesson.id, comprehension: max(1, prog.comprehensionLevel))
                        }
                        onProceedToDictation()
                    }
                }
            }
        }
    }
}
