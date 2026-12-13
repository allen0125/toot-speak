import SwiftUI
import UniformTypeIdentifiers

/// Picks folders or files, shows them as one group per collection (editable collection name and
/// lesson titles), then hands everything to the import coordinator.
struct ImportLessonsView: View {
    var preselectedCollectionID: String?

    @Environment(LibraryStore.self) private var library
    @Environment(ImportCoordinator.self) private var importer
    @Environment(AISettingsStore.self) private var ai
    @Environment(StudyActivityStore.self) private var activity
    @Environment(CloudSyncEngine.self) private var cloudSync
    @Environment(CourseShareCenter.self) private var shareCenter
    @Environment(\.dismiss) private var dismiss

    @State private var groups: [ImportPlanner.Group] = []
    @State private var expandedGroups: Set<UUID> = []
    private enum PickMode { case folder, files, pack }
    @State private var pickMode: PickMode = .folder
    @State private var showingPicker = false
    @State private var isScanning = false
    @State private var scanMessage: String?
    @State private var analysisGrantID: UUID?
    @State private var sharingPrompt: LessonSharingPrompt?
    @State private var isImporting = false
    @State private var importedCount = 0
    @State private var showingLinkEntry = false
    @State private var linkText = ""
    /// A pasted share link, handed to the share center once this sheet is gone (it shows its own sheet)
    @State private var pendingShareLink: URL?

    static let transcriptTypes: [UTType] = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText, .text]
    static let audioTypes: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
    static let packTypes: [UTType] = [UTType(CoursePack.typeIdentifier) ?? UTType(filenameExtension: CoursePack.fileExtension) ?? .data]
    /// Rows shown per group before "show all"
    private static let collapsedRows = 5

    private var totalCount: Int { groups.reduce(0) { $0 + $1.items.count } }

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientGlassBackground(theme: activity.selectedTheme)
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        pickCard
                        ForEach(groups) { group in
                            groupCard(group)
                        }
                        if !groups.isEmpty {
                            optionsCard
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle("导入课程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .disabled(isImporting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isImporting ? "导入中 \(importedCount)/\(totalCount)" : "导入 \(totalCount) 课") {
                        Task { await runImport() }
                    }
                    .disabled(totalCount == 0 || isImporting || isScanning)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                }
            }
            .interactiveDismissDisabled(isImporting)
            .lessonSharingAlert($sharingPrompt, ai: ai)
            .fileImporter(isPresented: $showingPicker, allowedContentTypes: allowedTypes, allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result, !urls.isEmpty else { return }
                switch pickMode {
                case .pack:
                    Task { await importPacks(urls) }
                case .folder, .files:
                    let folders = pickMode == .folder
                    Task { await add(urls, asFolders: folders) }
                }
            }
            .alert("通过 iCloud 链接导入", isPresented: $showingLinkEntry) {
                TextField("分享链接", text: $linkText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("导入") { submitShareLink() }
                Button("取消", role: .cancel) { linkText = "" }
            } message: {
                Text("粘贴分享者发来的链接。在微信等 App 里点开链接没有打开 Toot Speak 时，可以在这里导入。")
            }
            .onAppear {
                analysisGrantID = ai.automaticAnalysisGrantID
                #if DEBUG
                let args = ProcessInfo.processInfo.arguments
                if let i = args.firstIndex(of: "--scan-folder"), i + 1 < args.count, groups.isEmpty {
                    Task { await add([URL(fileURLWithPath: args[i + 1])], asFolders: true) }
                }
                if let i = args.firstIndex(of: "--paste-share-link"), i + 1 < args.count {
                    linkText = args[i + 1]
                    if args.contains("--submit-share-link") { submitShareLink() } else { showingLinkEntry = true }
                }
                #endif
            }
            .onDisappear {
                guard let url = pendingShareLink else { return }
                pendingShareLink = nil
                shareCenter.receive(link: url)
            }
        }
    }

    // MARK: - Picking

    private var pickCard: some View {
        FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity, highlighted: groups.isEmpty) {
            VStack(alignment: .leading, spacing: 12) {
                Text("选择课程文件")
                    .font(.system(size: 15, weight: .semibold))
                Text("选一个文件夹，其中每个装有音频的文件夹会成为一个合集，比如「第二册」「第三册」。音频会和同名或同编号的 LRC / TXT 字幕自动配对；没有字幕的用语音识别生成文本。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                buttonRow {
                    GlassActionButton(title: groups.isEmpty ? "选择文件夹" : "添加文件夹", icon: "folder", prominent: groups.isEmpty) {
                        pick(.folder)
                    }
                    GlassActionButton(title: groups.isEmpty ? "选择文件" : "添加文件", icon: "doc", prominent: false) {
                        pick(.files)
                    }
                }
                if groups.isEmpty {
                    buttonRow {
                        GlassActionButton(title: "导入课程包", icon: "shippingbox", prominent: false) {
                            pick(.pack)
                        }
                        .disabled(importer.packActivity != nil)
                        if cloudSync.isAvailable {
                            GlassActionButton(title: "粘贴 iCloud 链接", icon: "link.icloud", prominent: false) {
                                scanMessage = nil
                                showingLinkEntry = true
                            }
                            .disabled(shareCenter.incoming?.isRunning == true)
                        }
                    }
                }
                if let activity = importer.packActivity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(activity)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } else if isScanning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取文件夹…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } else if let scanMessage {
                    Text(scanMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(GlassPalette.roseQuartz)
                }
            }
        }
    }

    /// Buttons side by side, or stacked when they do not fit (longer languages, larger text)
    private func buttonRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let buttons = content()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttons }
            VStack(alignment: .leading, spacing: 10) { buttons }
        }
    }

    /// Closes this sheet and imports the pasted link's collection (the share center shows the progress).
    private func submitShareLink() {
        let text = linkText
        linkText = ""
        guard let url = CourseShareCenter.shareLink(in: text) else {
            scanMessage = String(localized: "没有找到 iCloud 分享链接，请复制分享者发来的完整链接")
            return
        }
        pendingShareLink = url
        dismiss()
    }

    private var allowedTypes: [UTType] {
        switch pickMode {
        case .folder: return [.folder]
        case .files: return Self.audioTypes + Self.transcriptTypes
        case .pack: return Self.packTypes
        }
    }

    private func pick(_ mode: PickMode) {
        pickMode = mode
        showingPicker = true
    }

    /// Course packs already hold aligned, analysed lessons: import them straight away.
    private func importPacks(_ urls: [URL]) async {
        var allOK = true
        for url in urls {
            allOK = await importer.importPack(url) && allOK
        }
        if allOK {
            dismiss()
        } else {
            scanMessage = importer.lastMessage
        }
    }

    private func add(_ urls: [URL], asFolders: Bool) async {
        isScanning = true
        scanMessage = nil
        var found: [ImportPlanner.Group] = []
        if asFolders {
            for url in urls {
                found += await Task.detached(priority: .userInitiated) { ImportPlanner.scan(folder: url) }.value
            }
        } else {
            let group = await Task.detached(priority: .userInitiated) { ImportPlanner.plan(files: urls) }.value
            if !group.items.isEmpty || !group.orphanTranscripts.isEmpty { found = [group] }
        }
        isScanning = false
        if found.allSatisfy({ $0.items.isEmpty }) {
            scanMessage = asFolders ? String(localized: "这个文件夹里没有找到音频文件") : String(localized: "没有选中音频文件")
        }
        merge(found, fromFiles: !asFolders)
    }

    /// Adds scanned groups, skipping audio already listed and merging groups that go to the same collection.
    private func merge(_ found: [ImportPlanner.Group], fromFiles: Bool) {
        let known = Set(groups.flatMap { $0.items.map(\.audioURL) })
        for var group in found {
            group.items.removeAll { known.contains($0.audioURL) }
            if fromFiles, groups.isEmpty, let id = preselectedCollectionID, let c = library.collection(id: id) {
                group.name = c.name // files picked while a collection is open go into it
            }
            if group.name.trimmingCharacters(in: .whitespaces).isEmpty {
                group.name = LibraryStore.defaultCollectionName
            }
            if let idx = groups.firstIndex(where: { $0.name == group.name }) {
                groups[idx].items += group.items
                groups[idx].orphanTranscripts += group.orphanTranscripts
            } else if !group.items.isEmpty {
                if group.items.count <= Self.collapsedRows + 1 { expandedGroups.insert(group.id) }
                groups.append(group)
            }
        }
    }

    // MARK: - Groups

    private func groupCard(_ group: ImportPlanner.Group) -> some View {
        let expanded = expandedGroups.contains(group.id)
        let visible = expanded ? group.items : Array(group.items.prefix(Self.collapsedRows))
        let existing = library.collections.first { $0.name == group.name.trimmingCharacters(in: .whitespacesAndNewlines) }

        return FrostedGlassCard(cornerRadius: 24, padding: 0, frostIntensity: activity.glassFrostIntensity) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        TextField("合集名称", text: groupNameBinding(group.id))
                            .font(.system(size: 17, weight: .semibold))
                        Menu {
                            if !library.collections.isEmpty {
                                Section("放入已有合集") {
                                    ForEach(library.collections) { c in
                                        Button(c.name) { setGroupName(group.id, c.name) }
                                    }
                                }
                            }
                            Button("不导入这一组", systemImage: "minus.circle", role: .destructive) {
                                groups.removeAll { $0.id == group.id }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 17))
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("合集选项")
                    }
                    Text(existing == nil ? "新建合集 · \(group.items.count) 课" : "加入已有合集 · \(group.items.count) 课")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                ForEach(visible) { item in
                    Divider().opacity(0.18).padding(.leading, 18)
                    itemRow(item, groupID: group.id)
                }

                if group.items.count > visible.count {
                    Divider().opacity(0.18).padding(.leading, 18)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { _ = expandedGroups.insert(group.id) }
                    } label: {
                        Text("显示全部 \(group.items.count) 课")
                            .font(.system(size: 13, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }

                if !group.orphanTranscripts.isEmpty {
                    Divider().opacity(0.18).padding(.leading, 18)
                    Text("没有配对到音频、已忽略的字幕：\(group.orphanTranscripts.joined(separator: "、"))")
                        .font(.system(size: 12))
                        .foregroundStyle(GlassPalette.roseQuartz)
                        .lineLimit(3)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    private func itemRow(_ item: ImportItem, groupID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField("课程名称", text: titleBinding(groupID, item.id))
                    .font(.system(size: 16, weight: .medium, design: .serif))
                Button {
                    removeItem(item.id, from: groupID)
                } label: {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除")
            }
            Group {
                if let transcript = item.transcriptURL {
                    Text("\(item.audioURL.lastPathComponent) ＋ \(transcript.lastPathComponent)")
                        .foregroundStyle(.tertiary)
                } else {
                    Text("\(item.audioURL.lastPathComponent) · 无字幕，用语音识别生成")
                        .foregroundStyle(GlassPalette.champagne)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    // Bindings by id: rows can be removed while a text field still holds a binding

    private func groupNameBinding(_ id: UUID) -> Binding<String> {
        Binding(get: { groups.first { $0.id == id }?.name ?? "" },
                set: { setGroupName(id, $0) })
    }

    private func setGroupName(_ id: UUID, _ name: String) {
        if let g = groups.firstIndex(where: { $0.id == id }) { groups[g].name = name }
    }

    private func titleBinding(_ groupID: UUID, _ itemID: UUID) -> Binding<String> {
        Binding(get: { groups.first { $0.id == groupID }?.items.first { $0.id == itemID }?.title ?? "" },
                set: { value in
                    guard let g = groups.firstIndex(where: { $0.id == groupID }),
                          let i = groups[g].items.firstIndex(where: { $0.id == itemID }) else { return }
                    groups[g].items[i].title = value
                })
    }

    private func removeItem(_ itemID: UUID, from groupID: UUID) {
        guard let g = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[g].items.removeAll { $0.id == itemID }
        if groups[g].items.isEmpty { groups.remove(at: g) }
    }

    // MARK: - Options

    private var optionsCard: some View {
        FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: Binding(get: { analysisGrantID != nil && analysisGrantID == ai.sharingGrant?.id },
                                     set: { enabled in
                    if enabled {
                        LessonSharingPrompt.request(from: ai, prompt: $sharingPrompt) { analysisGrantID = $0 }
                    } else {
                        analysisGrantID = nil
                    }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("导入后用 AI 解析")
                            .font(.system(size: 14, weight: .medium))
                        Text(ai.isConfigured ? "使用 \(ai.summary)，逐课排队" : "还没有配置 AI 服务，可稍后在课程上长按解析")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!ai.isConfigured)
                .tint(GlassPalette.celadon)

                Text("时间轴在本机用语音识别校准，音频不会上传；AI 解析只发送课文文本。处理按顺序排队，关掉 App 后再打开会接着做。")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Import

    private func runImport() async {
        isImporting = true
        importedCount = 0
        let grantID = analysisGrantID
        for group in groups where !group.items.isEmpty {
            let target = library.createCollection(named: group.name).id
            let base = importedCount
            await importer.importItems(group.items, into: target, analysisGrantID: grantID) { done in
                importedCount = base + done
            }
        }
        isImporting = false
        dismiss()
    }
}
