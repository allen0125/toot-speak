import SwiftUI

/// Receives the events of the background session that downloads on-device models.
final class TootSpeakAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == LocalModelStore.sessionIdentifier else { return completionHandler() }
        // Creating the store reconnects to the session, which then delivers the finished downloads
        LocalModelStore.shared.backgroundEventsCompletion = completionHandler
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        Task { await LocalLLMEngine.shared.unload() }
    }
}

@main
struct TootSpeakApp: App {
    @UIApplicationDelegateAdaptor(TootSpeakAppDelegate.self) private var appDelegate
    @State private var library: LibraryStore
    @State private var aiSettings: AISettingsStore
    @State private var importer: ImportCoordinator
    @State private var activityStore: StudyActivityStore
    @State private var cloudSync: CloudSyncEngine
    @State private var audioEngine = AudioEngine()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let library = LibraryStore()
        let ai = AISettingsStore()
        let activity = StudyActivityStore()
        _library = State(initialValue: library)
        _aiSettings = State(initialValue: ai)
        _activityStore = State(initialValue: activity)
        _importer = State(initialValue: ImportCoordinator(library: library, ai: ai))
        _cloudSync = State(initialValue: CloudSyncEngine(library: library, activity: activity))
    }

    var body: some Scene {
        WindowGroup {
            MainTabShellView()
                .environment(library)
                .environment(aiSettings)
                .environment(importer)
                .environment(activityStore)
                .environment(cloudSync)
                .environment(audioEngine)
                .task {
                    #if DEBUG
                    await DebugLaunchArguments.apply(library: library, ai: aiSettings, importer: importer)
                    #endif
                }
                // A .tootpack opened from Files, AirDrop or another app
                .onOpenURL { url in
                    guard url.isFileURL, url.pathExtension.lowercased() == CoursePack.fileExtension else { return }
                    Task { await importer.importPack(url) }
                }
                .preferredColorScheme(activityStore.selectedTheme.preferredColorScheme)
                .environment(\.atmosphereTheme, activityStore.selectedTheme)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { cloudSync.syncNow() }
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
///   --download-model <id>                   select an on-device model and start downloading it
///   --import-pack <path>                    import a .tootpack
///   --export-packs <directory>              write every collection as a .tootpack into a host folder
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
        if let id = value("--download-model"), let spec = LocalModelCatalog.spec(id: id) {
            var cfg = ai.config(for: LocalModelCatalog.providerID)
            cfg.model = spec.id
            ai.setConfig(cfg, for: LocalModelCatalog.providerID)
            ai.providerID = LocalModelCatalog.providerID
            LocalModelStore.shared.download(spec)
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
