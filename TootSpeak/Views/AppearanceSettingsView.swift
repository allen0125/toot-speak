import SwiftUI

struct AppearanceSettingsView: View {
    @Environment(StudyActivityStore.self) private var activity
    @Environment(AudioEngine.self) private var audio
    @Environment(LibraryStore.self) private var library
    @Environment(AISettingsStore.self) private var ai
    @Environment(\.dismiss) private var dismiss
    @State private var showingAISettings = ProcessInfo.processInfo.arguments.contains("--open-ai-settings")

    var body: some View {
        @Bindable var bindableActivity = activity

        NavigationStack {
            ZStack {
                AmbientGlassBackground(theme: activity.selectedTheme)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 24) {
                        // 0. AI analysis service & library
                        FrostedGlassCard(cornerRadius: 24, padding: 0, frostIntensity: activity.glassFrostIntensity) {
                            VStack(spacing: 0) {
                                NavigationLink {
                                    AISettingsView()
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 16))
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("AI 解析服务")
                                                .font(.system(size: 15, weight: .semibold))
                                            Text(ai.summary)
                                                .font(.system(size: 12))
                                                .foregroundStyle(ai.isConfigured ? .secondary : GlassPalette.roseQuartz)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().opacity(0.18).padding(.leading, 56)

                                NavigationLink {
                                    PrivacyPolicyView()
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "hand.raised")
                                            .frame(width: 24)
                                        Text("隐私政策")
                                            .font(.system(size: 15, weight: .semibold))
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().opacity(0.18).padding(.leading, 56)

                                HStack(spacing: 14) {
                                    Image(systemName: "externaldrive")
                                        .font(.system(size: 16))
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("课程库")
                                            .font(.system(size: 15, weight: .semibold))
                                        Text("\(library.lessons.count) 课 · 占用 \(String(format: "%.1f", library.diskUsageMB())) MB · 词典\(library.isLexiconReady ? "已就绪" : "加载中")")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 14)
                            }
                        }

                        // 1. iOS 27 Glass Diffusion Slider
                        FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity) {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text("磨砂折射浓度")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                    Text("\(Int((activity.glassFrostIntensity * 100).rounded()))%")
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                Slider(value: $bindableActivity.glassFrostIntensity, in: 0.10...0.95)
                                    .tint(.primary)

                                HStack {
                                    Text("清透")
                                    Spacer()
                                    Text("深雾")
                                }
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                            }
                        }

                        // 2. Atmosphere Theme Selector
                        FrostedGlassCard(cornerRadius: 24, padding: 0, frostIntensity: activity.glassFrostIntensity) {
                            VStack(spacing: 0) {
                                ForEach(Array(AppAtmosphereTheme.allCases.enumerated()), id: \.element.id) { idx, theme in
                                    let selected = (activity.selectedTheme == theme)
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.25)) {
                                            activity.selectedTheme = theme
                                        }
                                    } label: {
                                        HStack(spacing: 14) {
                                            Circle()
                                                .fill(
                                                    LinearGradient(
                                                        colors: theme.baseCanvasColors,
                                                        startPoint: .topLeading,
                                                        endPoint: .bottomTrailing
                                                    )
                                                )
                                                .frame(width: 24, height: 24)
                                                .overlay {
                                                    Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.8)
                                                }

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(theme.displayName)
                                                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                                                Text(theme.subtitle)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(.secondary)
                                            }

                                            Spacer()

                                            if selected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 13, weight: .semibold))
                                                    .foregroundStyle(GlassPalette.celadon)
                                            }
                                        }
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 14)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if idx < AppAtmosphereTheme.allCases.count - 1 {
                                        Divider().opacity(0.18).padding(.leading, 56)
                                    }
                                }
                            }
                        }

                        // 3. Daily Goal & Dictation Loop Breath
                        FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity) {
                            VStack(alignment: .leading, spacing: 16) {
                                HStack {
                                    Text("每日专注目标")
                                        .font(.system(size: 14, weight: .medium))
                                    Spacer()
                                    HStack(spacing: 6) {
                                        ForEach([15, 25, 45, 60], id: \.self) { mins in
                                            let active = (activity.dailyGoalMinutes == mins)
                                            Button("\(mins)m") {
                                                activity.dailyGoalMinutes = mins
                                            }
                                            .font(.system(size: 12, weight: active ? .semibold : .regular, design: .monospaced))
                                            .foregroundStyle(active ? .primary : .secondary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(
                                                Capsule().fill(active ? Color.primary.opacity(0.14) : Color.clear)
                                            )
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }

                                Divider().opacity(0.18)

                                HStack {
                                    Text("单句循环留白")
                                        .font(.system(size: 14, weight: .medium))
                                    Spacer()
                                    HStack(spacing: 6) {
                                        ForEach([0.8, 1.4, 2.2, 3.0], id: \.self) { sec in
                                            let active = abs(audio.loopPauseSeconds - sec) < 0.05
                                            Button(String(format: "%.1fs", sec)) {
                                                audio.loopPauseSeconds = sec
                                            }
                                            .font(.system(size: 12, weight: active ? .semibold : .regular, design: .monospaced))
                                            .foregroundStyle(active ? .primary : .secondary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(
                                                Capsule().fill(active ? Color.primary.opacity(0.14) : Color.clear)
                                            )
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .navigationDestination(isPresented: $showingAISettings) { AISettingsView() }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct PrivacyPolicyView: View {
    private static let publicURL = URL(string: "https://github.com/allen0125/toot-speak/blob/main/PRIVACY.md")!
    private static let paragraphs: [String] = {
        guard let url = Bundle.main.url(forResource: "PRIVACY", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n\n")
            .filter { !$0.hasPrefix("# ") }
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Link("在浏览器中查看隐私政策", destination: Self.publicURL)
                ForEach(Self.paragraphs, id: \.self) { paragraph in
                    if paragraph.hasPrefix("## ") {
                        Text(String(paragraph.dropFirst(3)))
                            .font(.headline)
                            .padding(.top, 8)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text((try? AttributedString(markdown: paragraph)) ?? AttributedString(paragraph))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .navigationTitle("隐私政策")
        .navigationBarTitleDisplayMode(.inline)
    }
}
