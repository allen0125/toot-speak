import SwiftUI

struct VocabularyVaultView: View {
    var onOpenSettings: () -> Void = {}

    enum VaultTab: String, CaseIterable {
        case savedWords = "生词词本"
        case weakBlindspots = "听写盲区"

        var title: LocalizedStringKey {
            switch self {
            case .savedWords: return "生词词本"
            case .weakBlindspots: return "听写盲区"
            }
        }
    }

    @Environment(StudyActivityStore.self) private var activity
    @Environment(AudioEngine.self) private var audio

    @State private var activeTab: VaultTab = .savedWords
    @State private var maskMeanings: Bool = false
    @State private var revealedIDs: Set<String> = []

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientGlassBackground(theme: activity.selectedTheme)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        if activeTab == .savedWords {
                            savedWordsList
                        } else {
                            blindspotsList
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    frostedTopHeader
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - Sticky Frosted Liquid Glass Top Navigation Bar

    private var frostedTopHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("精修词本")
                        .font(.system(size: 22, weight: .bold))
                    Text("收藏表达与听写弱读连读盲区")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if activeTab == .savedWords && !activity.vocabulary.isEmpty {
                            Button {
                                maskMeanings.toggle()
                                revealedIDs.removeAll()
                            } label: {
                                Text(maskMeanings ? "显示释义" : "遮蔽自测")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(maskMeanings ? GlassPalette.celadon : .primary)
                                    .padding(.horizontal, 12)
                                    .frame(height: 34)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: Capsule())
                        }

                        Button(action: onOpenSettings) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: Circle())
                    }
                }
            }

            HStack(spacing: 22) {
                ForEach(VaultTab.allCases, id: \.self) { tab in
                    let selected = (activeTab == tab)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { activeTab = tab }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(tab.title)
                                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                            Capsule()
                                .fill(selected ? Color.primary : Color.clear)
                                .frame(width: 20, height: 2)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.22)
        }
    }

    private var savedWordsList: some View {
        Group {
            if activity.vocabulary.isEmpty {
                FrostedGlassCard(cornerRadius: 24, padding: 32, frostIntensity: activity.glassFrostIntensity) {
                    VStack(spacing: 10) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("尚无收藏词条")
                            .font(.system(size: 16, weight: .medium))
                        Text("在精析阶段轻触单词即可将核心表达连同原句收入词本。")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                FrostedGlassCard(cornerRadius: 24, padding: 0, frostIntensity: activity.glassFrostIntensity) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(activity.vocabulary.enumerated()), id: \.element.id) { idx, item in
                            let hidden = maskMeanings && !revealedIDs.contains(item.id)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Button {
                                        audio.speakWord(item.term)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Text(item.term)
                                                .font(.system(size: 19, weight: .semibold, design: .serif))
                                            Text(item.phonetic)
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .buttonStyle(.plain)

                                    Spacer()

                                    Text(item.collectionName ?? item.lessonTitle)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }

                                Text("\(item.pos)  \(item.meaning)")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                                    .blur(radius: hidden ? 6 : 0)
                                    .onTapGesture {
                                        if hidden { revealedIDs.insert(item.id) }
                                    }

                                Text(item.contextSentence)
                                    .font(.system(size: 14, design: .serif))
                                    .italic()
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(18)

                            if idx < activity.vocabulary.count - 1 {
                                Divider().opacity(0.18).padding(.leading, 18)
                            }
                        }
                    }
                }
            }
        }
    }

    private var blindspotsList: some View {
        let items = collectMissedWords()

        return Group {
            if items.isEmpty {
                FrostedGlassCard(cornerRadius: 24, padding: 32, frostIntensity: activity.glassFrostIntensity) {
                    VStack(spacing: 10) {
                        Image(systemName: "waveform")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("暂无听写盲区")
                            .font(.system(size: 16, weight: .medium))
                        Text("逐句听写中漏听的弱读虚词与连读盲区会自动归纳于此。")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity) {
                    FlowWordWrap(spacing: 10) {
                        ForEach(items, id: \.word) { entry in
                            Button {
                                audio.speakWord(entry.word)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(entry.word)
                                        .font(.system(size: 16, weight: .medium, design: .serif))
                                    Text("×\(entry.count)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func collectMissedWords() -> [(word: String, count: Int)] {
        var counts: [String: Int] = [:]
        for prog in activity.progressByLesson.values {
            for w in prog.missedWords where !w.isEmpty {
                counts[w, default: 0] += 1
            }
        }
        return counts.map { (word: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
    }
}
