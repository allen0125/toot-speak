import SwiftUI

struct HomeLibraryView: View {
    var onOpenSettings: () -> Void = {}

    @Environment(LibraryStore.self) private var library
    @Environment(StudyActivityStore.self) private var activity
    @Environment(ImportCoordinator.self) private var importer
    @Environment(AISettingsStore.self) private var ai
    @Environment(CloudSyncEngine.self) private var cloudSync

    @State private var selectedCollectionID: String?
    @State private var isSearching = false
    @State private var searchQuery = ""
    @State private var activeStudioLesson: Lesson?
    @State private var showingImport = false
    @State private var renamingLesson: Lesson?
    @State private var renamingCollection: LessonCollection?
    @State private var renameText = ""
    @State private var deletingLesson: Lesson?
    @State private var deletingCollection: LessonCollection?
    @State private var exportedPack: ExportedPack?
    @State private var linkSharingCollection: LessonCollection?
    @State private var exportError: String?
    @State private var sharingPrompt: LessonSharingPrompt?

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientGlassBackground(theme: activity.selectedTheme)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 26) {
                        if library.lessons.isEmpty {
                            emptyLibraryCard
                        } else {
                            focalCurrentLessonCard
                            collectionNavigationAndLessons
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    frostedNavigationHeader
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .lessonSharingAlert($sharingPrompt, ai: ai)
            .overlay(alignment: .bottom) {
                if let activity = importer.packActivity {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(activity).font(.system(size: 13, weight: .medium))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule(style: .continuous))
                    .padding(.bottom, 96)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .sheet(item: $exportedPack) { pack in
                ActivityShareSheet(items: [pack.url])
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: $linkSharingCollection) { collection in
                CollectionShareSheet(collection: collection)
                    .presentationDetents([.medium])
                    .presentationBackground(.ultraThinMaterial)
            }
            .alert("导出失败", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
            .fullScreenCover(item: $activeStudioLesson) { lesson in
                LessonStudioView(lesson: lesson)
            }
            .sheet(isPresented: $showingImport) {
                ImportLessonsView(preselectedCollectionID: selectedCollectionID)
                    .presentationDetents([.large])
                    .presentationBackground(.ultraThinMaterial)
            }
            .alert("重命名课程", isPresented: Binding(get: { renamingLesson != nil }, set: { if !$0 { renamingLesson = nil } })) {
                TextField("标题", text: $renameText)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    if let l = renamingLesson { library.renameLesson(id: l.id, to: renameText) }
                }
            }
            .alert("重命名合集", isPresented: Binding(get: { renamingCollection != nil }, set: { if !$0 { renamingCollection = nil } })) {
                TextField("合集名称", text: $renameText)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    if let c = renamingCollection { library.renameCollection(id: c.id, to: renameText) }
                }
            }
            .confirmationDialog("删除这一课？", isPresented: Binding(get: { deletingLesson != nil }, set: { if !$0 { deletingLesson = nil } }), titleVisibility: .visible) {
                Button("删除课程和音频", role: .destructive) {
                    if let l = deletingLesson { library.deleteLesson(id: l.id) }
                }
            } message: {
                Text("学习记录会保留，但音频、文本和 AI 解析会从本机删除。")
            }
            .confirmationDialog("删除整个合集？", isPresented: Binding(get: { deletingCollection != nil }, set: { if !$0 { deletingCollection = nil } }), titleVisibility: .visible) {
                Button("删除合集及其中所有课程", role: .destructive) {
                    if let c = deletingCollection {
                        library.deleteCollection(id: c.id)
                        if selectedCollectionID == c.id { selectedCollectionID = nil }
                    }
                }
            }
            .onAppear {
                let args = ProcessInfo.processInfo.arguments
                if args.contains("--show-import") { showingImport = true }
                if let idx = args.firstIndex(of: "--open-lesson"), idx + 1 < args.count, activeStudioLesson == nil {
                    let key = args[idx + 1]
                    activeStudioLesson = key == "first" ? library.lessons.first : library.lesson(id: key)
                }
                #if DEBUG
                if let idx = args.firstIndex(of: "--share-link"), idx + 1 < args.count {
                    let key = args[idx + 1]
                    linkSharingCollection = key == "first" ? library.collections.first : library.collection(id: key)
                }
                #endif
            }
        }
    }

    // MARK: - Header

    private var frostedNavigationHeader: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toot Speak")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                    Text(headerSubtitleText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        headerButton(isSearching ? "xmark" : "magnifyingglass", label: "搜索") {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                isSearching.toggle()
                                if !isSearching { searchQuery = "" }
                            }
                        }
                        headerButton("plus", label: "导入课程") { showingImport = true }
                        headerButton("slider.horizontal.3", label: "设置", action: onOpenSettings)
                    }
                }
            }

            if isSearching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    TextField("搜索标题或课文内容…", text: $searchQuery)
                        .font(.system(size: 14))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: Capsule(style: .continuous))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.22)
        }
    }

    private func headerButton(_ icon: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 34, height: 34)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .accessibilityLabel(label)
    }

    private var headerSubtitleText: String {
        let mins = activity.todayLog.totalMinutes
        let total = library.lessons.count
        let mastered = library.lessons.filter { activity.progress(for: $0.id).isMasteredPiece }.count
        if total == 0 { return String(localized: "导入音频与字幕，开始五阶精修") }
        if importer.pendingCount > 0 { return String(localized: "正在处理 \(importer.pendingCount) 课 · 共 \(total) 课") }
        if mins > 0 { return String(localized: "今日专注 \(mins) 分钟 · 已通 \(mastered)/\(total) 课") }
        return mastered > 0 ? String(localized: "已通 \(mastered)/\(total) 课") : String(localized: "共 \(total) 课 · 五阶沉浸精修")
    }

    // MARK: - Empty state

    private var emptyLibraryCard: some View {
        FrostedGlassCard(cornerRadius: 28, padding: 26, frostIntensity: activity.glassFrostIntensity, highlighted: true) {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 30, weight: .light))
                Text("导入你的第一课")
                    .font(.system(size: 26, weight: .semibold, design: .serif))
                VStack(alignment: .leading, spacing: 8) {
                    emptyLine("音频", "mp3、m4a、wav 等，任意英语听力材料")
                    emptyLine("字幕", "LRC 或纯文本（可选，没有就用语音识别生成）")
                    emptyLine("对齐", "在本机用语音识别校准每一句的时间，不上传音频")
                    emptyLine("解析", "用你设置的 AI 生成译文、结构、用法与英音朗读提示")
                }
                HStack(spacing: 12) {
                    GlassActionButton(title: "导入音频与字幕", icon: "plus", prominent: true) {
                        showingImport = true
                    }
                    if !ai.isConfigured {
                        GlassActionButton(title: "配置 AI", icon: "sparkles", prominent: false, action: onOpenSettings)
                    }
                }
            }
        }
    }

    private func emptyLine(_ head: LocalizedStringKey, _ body: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(head)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, alignment: .leading)
            Text(body)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Hero card

    private var focalCurrentLessonCard: some View {
        let heroLesson = library.lesson(id: activity.lastActiveLessonID).flatMap { library.hasAudio($0.id) ? $0 : nil }
            ?? library.lessons.first { library.hasAudio($0.id) }

        return Group {
            if let lesson = heroLesson {
                let prog = activity.progress(for: lesson.id)
                Button {
                    activeStudioLesson = lesson
                } label: {
                    FrostedGlassCard(cornerRadius: 28, padding: 24, frostIntensity: activity.glassFrostIntensity, highlighted: true) {
                        VStack(alignment: .leading, spacing: 22) {
                            HStack {
                                Text("\(library.collection(id: lesson.collectionID)?.name ?? "") · \(lesson.lessonNumberLabel)".uppercased())
                                    .font(.system(size: 11, weight: .semibold))
                                    .tracking(1.2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(lesson.formattedDuration) · \(lesson.nativeWPM) WPM")
                                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text(lesson.title)
                                    .font(.system(size: 28, weight: .semibold, design: .serif))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if !lesson.subtitle.isEmpty {
                                    Text(lesson.subtitle)
                                        .font(.system(size: 15))
                                        .foregroundStyle(.secondary)
                                }
                            }

                            let stages = HStack(spacing: 12) {
                                ForEach(LearningStage.allCases) { stage in
                                    let done = prog.completedStages.contains(stage)
                                    VStack(spacing: 5) {
                                        Circle()
                                            .fill(done ? GlassPalette.celadon : Color.primary.opacity(0.18))
                                            .frame(width: 6, height: 6)
                                        Text(stage.tabTitle)
                                            .font(.system(size: 11, weight: done ? .semibold : .regular))
                                            .foregroundStyle(done ? Color.primary : Color.secondary.opacity(0.75))
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                }
                            }
                            let start = GlassActionButton(title: prog.completedStages.isEmpty ? "开始精修" : "继续精修", icon: "play.fill", prominent: true) {
                                activeStudioLesson = lesson
                            }
                            // Longer stage names (English) put the button under the stages
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .center) {
                                    stages
                                    Spacer(minLength: 12)
                                    start
                                }
                                VStack(alignment: .leading, spacing: 18) {
                                    stages
                                    start
                                }
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Collections & lessons

    private var collectionNavigationAndLessons: some View {
        let searchingAll = isSearching && !searchQuery.isEmpty
        let filtered = library.search(query: searchQuery, collectionID: searchingAll ? nil : selectedCollectionID)

        return VStack(alignment: .leading, spacing: 16) {
            if !searchingAll {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 22) {
                        collectionTab(name: String(localized: "全部"), id: nil)
                        ForEach(library.collections) { c in
                            collectionTab(name: c.name, id: c.id)
                                .contextMenu {
                                    Button("重命名", systemImage: "pencil") {
                                        renameText = c.name
                                        renamingCollection = c
                                    }
                                    if cloudSync.isAvailable && c.isPlaceholder != true {
                                        Button("通过 iCloud 链接分享", systemImage: "link.icloud") {
                                            linkSharingCollection = c
                                        }
                                    }
                                    Button("导出课程包", systemImage: "shippingbox") {
                                        export(c)
                                    }
                                    Button("删除合集", systemImage: "trash", role: .destructive) {
                                        deletingCollection = c
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }

            if filtered.isEmpty {
                Text(searchingAll ? "没有找到匹配的课程" : "这个合集还没有课程，点右上角 + 导入")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            } else {
                let sections = lessonSections(filtered, byCollection: searchingAll || selectedCollectionID == nil)
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        if sections.count > 1, let collection = section.collection {
                            sectionHeader(collection, count: section.lessons.count)
                        }
                        lessonList(section.lessons)
                    }
                }
            }

            if let message = importer.lastMessage {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(GlassPalette.roseQuartz)
                    .padding(.horizontal, 4)
            }
            if let notice = importer.notice {
                Button {
                    importer.notice = nil
                } label: {
                    Label(notice, systemImage: "checkmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 4)
            }
        }
    }

    private struct LessonSection: Identifiable {
        let collection: LessonCollection?
        let lessons: [Lesson]
        var id: String { collection?.id ?? "all" }
    }

    /// "全部" and cross-collection search show one block per collection, so numbering restarts visibly per book.
    private func lessonSections(_ lessons: [Lesson], byCollection: Bool) -> [LessonSection] {
        guard byCollection else { return [LessonSection(collection: nil, lessons: lessons)] }
        let grouped = Dictionary(grouping: lessons, by: \.collectionID)
        return library.collections.compactMap { c in
            grouped[c.id].map { LessonSection(collection: c, lessons: $0) }
        }
    }

    private func sectionHeader(_ collection: LessonCollection, count: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { selectedCollectionID = collection.id }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(collection.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(count) 课")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func lessonList(_ lessons: [Lesson]) -> some View {
        FrostedGlassCard(cornerRadius: 24, padding: 0, frostIntensity: activity.glassFrostIntensity) {
            LazyVStack(spacing: 0) {
                ForEach(Array(lessons.enumerated()), id: \.element.id) { idx, lesson in
                    lessonRow(lesson)
                    if idx < lessons.count - 1 {
                        Divider().opacity(0.22).padding(.leading, 58)
                    }
                }
            }
        }
    }

    private func export(_ collection: LessonCollection) {
        Task {
            do {
                exportedPack = ExportedPack(url: try await importer.exportPack(collectionID: collection.id))
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    private func collectionTab(name: String, id: String?) -> some View {
        let selected = selectedCollectionID == id
        return Button {
            withAnimation(.easeInOut(duration: 0.22)) { selectedCollectionID = id }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(name)
                    .font(.system(size: 16, weight: selected ? .bold : .regular))
                    .fixedSize()
                    .foregroundStyle(selected ? .primary : .secondary)
                Capsule()
                    .fill(selected ? Color.primary : Color.clear)
                    .frame(width: 22, height: 2)
            }
        }
        .buttonStyle(.plain)
    }

    private func lessonRow(_ lesson: Lesson) -> some View {
        let prog = activity.progress(for: lesson.id)
        let phase = importer.phase(for: lesson.id)
        let awaitingAudio = !library.hasAudio(lesson.id)

        return Button {
            activeStudioLesson = lesson
        } label: {
            HStack(spacing: 16) {
                Text(String(format: "%02d", lesson.order))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(prog.completedStages.isEmpty ? .secondary : GlassPalette.celadon)
                    .frame(width: 24, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    Text(lesson.title)
                        .font(.system(size: 17, weight: .medium, design: .serif))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if !lesson.subtitle.isEmpty {
                            Text(lesson.subtitle)
                            Text("·")
                        }
                        Text(lesson.formattedDuration)
                        if awaitingAudio {
                            Text("· 正在从 iCloud 下载音频")
                        } else if let phase {
                            Text("· \(phase.label)")
                                .foregroundStyle(phase.isActive ? Color.secondary : GlassPalette.roseQuartz)
                        } else if !lesson.hasStudyNotes {
                            Text("· 待 AI 解析").foregroundStyle(.tertiary)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 8)

                if awaitingAudio {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                } else if let phase, phase.isActive {
                    ProgressView().controlSize(.small)
                } else if prog.isMasteredPiece {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(GlassPalette.celadon)
                } else if !prog.completedStages.isEmpty {
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.12), lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: prog.masteryPercentage)
                            .stroke(GlassPalette.celadon, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(awaitingAudio)
        .contextMenu {
            Button(lesson.hasStudyNotes ? "重新 AI 解析" : "AI 解析", systemImage: "sparkles") {
                LessonSharingPrompt.request(from: ai, prompt: $sharingPrompt) { importer.analyze(lesson.id, grantID: $0) }
            }
            .disabled(!ai.isConfigured)
            Button("重新对齐时间轴", systemImage: "waveform") {
                importer.realign(lesson.id)
            }
            Button("重命名", systemImage: "pencil") {
                renameText = lesson.title
                renamingLesson = lesson
            }
            if library.collections.count > 1 {
                Menu("移动到合集", systemImage: "folder") {
                    ForEach(library.collections.filter { $0.id != lesson.collectionID }) { c in
                        Button(c.name) { library.moveLesson(id: lesson.id, to: c.id) }
                    }
                }
            }
            Button("删除", systemImage: "trash", role: .destructive) {
                deletingLesson = lesson
            }
        }
    }
}

// MARK: - Sharing

struct ExportedPack: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// The system share sheet (AirDrop, Save to Files, …).
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Method Guide Sheet

struct ShangMethodGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("不靠泛泛刷题，通过「盲听预热 → 逐词魔鬼听写 → 连读语法消盲 → 同速脱稿背诵 → 同义主动转述」逐课啃透你导入的英语材料，建立零翻译肌肉记忆。")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .padding(.bottom, 4)

                    ForEach(LearningStage.allCases) { stage in
                        FrostedGlassCard(cornerRadius: 20, padding: 16) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(stage.fullTitle)
                                    .font(.system(size: 15, weight: .semibold))
                                Text(stage.methodPrinciple)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .lineSpacing(3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle("五阶精修心法")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
