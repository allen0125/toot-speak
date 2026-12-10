import SwiftUI

@main
struct TootSpeakApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library: LibraryStore
    @State private var aiSettings: AISettingsStore
    @State private var importer: ImportCoordinator
    @State private var activityStore: StudyActivityStore
    @State private var cloudSync: CloudSyncEngine
    @State private var shareCenter: CourseShareCenter
    @State private var audioEngine = AudioEngine()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let library = LibraryStore()
        let ai = AISettingsStore()
        let activity = StudyActivityStore()
        _library = State(initialValue: library)
        _aiSettings = State(initialValue: ai)
        _activityStore = State(initialValue: activity)
        let importer = ImportCoordinator(library: library, ai: ai)
        let cloudSync = CloudSyncEngine(library: library, activity: activity)
        let shareCenter = CourseShareCenter(library: library, importer: importer, sync: cloudSync)
        _importer = State(initialValue: importer)
        _cloudSync = State(initialValue: cloudSync)
        _shareCenter = State(initialValue: shareCenter)
        // iCloud share links opened from Messages, Mail, …
        ShareInvitationInbox.shared.handler = { shareCenter.receive($0) }
    }

    var body: some Scene {
        WindowGroup {
            MainTabShellView()
                .environment(library)
                .environment(aiSettings)
                .environment(importer)
                .environment(activityStore)
                .environment(cloudSync)
                .environment(shareCenter)
                .environment(audioEngine)
                .task {
                    #if DEBUG
                    await DebugLaunchArguments.apply(library: library, ai: aiSettings, importer: importer)
                    if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "--preview-shared-import"),
                       i + 1 < ProcessInfo.processInfo.arguments.count {
                        shareCenter.previewIncoming(ProcessInfo.processInfo.arguments[i + 1])
                    }
                    #endif
                }
                // A .tootpack opened from Files, AirDrop or another app
                .onOpenURL { url in
                    guard url.isFileURL, url.pathExtension.lowercased() == CoursePack.fileExtension else { return }
                    Task { await importer.importPack(url) }
                }
                .sheet(isPresented: Binding(get: { shareCenter.incoming != nil },
                                            set: { if !$0 { shareCenter.dismissIncoming() } })) {
                    SharedImportSheet()
                        .environment(shareCenter)
                        .presentationDetents([.height(320)])
                        .presentationBackground(.ultraThinMaterial)
                }
                .preferredColorScheme(activityStore.selectedTheme.preferredColorScheme)
                .environment(\.atmosphereTheme, activityStore.selectedTheme)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            cloudSync.syncNow()
            Task { await shareCenter.leaveRemainingShares() }
        }
    }
}

struct MainTabShellView: View {
    enum MainTab: String, CaseIterable, Identifiable, Hashable {
        case studio = "精修"
        case activity = "足迹"
        case vault = "词本"

        var id: String { rawValue }
    }

    @Environment(StudyActivityStore.self) private var activity
    @State private var selectedTab: MainTab = .studio
    @State private var showingAestheticsSheet = false

    var body: some View {
        // Native iOS 26/27 TabView delivers hardware-accelerated Liquid Frosted Glass Tab Bar & scroll-edge blur
        TabView(selection: $selectedTab) {
            Tab("精修", systemImage: "book.pages", value: MainTab.studio) {
                HomeLibraryView(onOpenSettings: { showingAestheticsSheet = true })
            }

            Tab("足迹", systemImage: "square.grid.2x2", value: MainTab.activity) {
                ActivityDashboardView(onOpenSettings: { showingAestheticsSheet = true })
            }

            Tab("词本", systemImage: "bookmark", value: MainTab.vault) {
                VocabularyVaultView(onOpenSettings: { showingAestheticsSheet = true })
            }
        }
        .tint(.primary)
        .sheet(isPresented: $showingAestheticsSheet) {
            AppearanceSettingsView()
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--demo-heatmap") {
                activity.isPreviewingDemoHeatmap = true
            }
            if let idx = args.firstIndex(of: "--tab"), idx + 1 < args.count {
                switch args[idx + 1] {
                case "activity": selectedTab = .activity
                case "vault": selectedTab = .vault
                case "aesthetics": showingAestheticsSheet = true
                default: selectedTab = .studio
                }
            }
        }
    }
}

#if DEBUG
/// Launch arguments for automated simulator checks (Debug builds only):
///   --reset-library                         start from an empty library
///   --ai-provider <id> --ai-base-url <url> --ai-model <model> [--ai-key <key>] [--ai-protocol openai|anthropic]
///   --import <audio path> [<transcript path>]  import a lesson from the host file system
///   --import-folder <path>                  import a folder tree, one collection per book folder
///   --scan-folder <path>                    (with --show-import) preload the import sheet with a folder
///   --import-pack <path>                    import a .tootpack
///   --export-packs <directory>              write every collection as a .tootpack into a host folder
///   --share-link <collectionID|first>        open the iCloud link sheet of a collection
///   --preview-shared-import <phase>          show the shared-import sheet in a phase
///                                           (joining|listing|downloading|finished|failed), without CloudKit
@MainActor
enum DebugLaunchArguments {
    static func apply(library: LibraryStore, ai: AISettingsStore, importer: ImportCoordinator) async {
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if args.contains("--reset-library") {
            for c in library.collections { library.deleteCollection(id: c.id) }
        }
        if let provider = value("--ai-provider") {
            var cfg = ai.config(for: provider)
            if let base = value("--ai-base-url") { cfg.baseURL = base }
            if let model = value("--ai-model") { cfg.model = model }
            if let proto = value("--ai-protocol") { cfg.wire = proto == "anthropic" ? .anthropic : .openAICompatible }
            ai.setConfig(cfg, for: provider)
            if let key = value("--ai-key") { ai.setAPIKey(key, for: provider) }
            ai.providerID = provider
        }
        if let audio = value("--import") {
            let audioURL = URL(fileURLWithPath: audio)
            var transcript: URL?
            if let i = args.firstIndex(of: "--import"), i + 2 < args.count, !args[i + 2].hasPrefix("--") {
                transcript = URL(fileURLWithPath: args[i + 2])
            }
            let title = ImportPlanner.lessonTitles(for: [ImportPlanner.stem(audioURL)], transcriptTitles: [nil])[0]
            let collection = library.defaultCollection()
            await importer.importItems([ImportItem(audioURL: audioURL, transcriptURL: transcript, title: title)],
                                       into: collection.id, analysisGrantID: ai.automaticAnalysisGrantID)
        }
        if let pack = value("--import-pack") {
            await importer.importPack(URL(fileURLWithPath: pack))
        }
        if let out = value("--export-packs") {
            for collection in library.collections {
                if let url = try? await importer.exportPack(collectionID: collection.id) {
                    let dest = URL(fileURLWithPath: out).appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.removeItem(at: dest)
                    try? FileManager.default.copyItem(at: url, to: dest)
                }
            }
        }
        if let folder = value("--import-folder") {
            for group in ImportPlanner.scan(folder: URL(fileURLWithPath: folder)) {
                let collection = library.createCollection(named: group.name)
                await importer.importItems(group.items, into: collection.id, analysisGrantID: ai.automaticAnalysisGrantID)
            }
        }
    }
}
#endif
