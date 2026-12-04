import SwiftUI

@MainActor
struct LessonSharingPrompt {
    let recipient: AIRecipient
    let onAllow: (UUID) -> Void

    static func request(from ai: AISettingsStore, prompt: Binding<Self?>, onAllow: @escaping (UUID) -> Void) {
        guard let recipient = ai.resolved?.recipient else { return }
        if let grant = ai.sharingGrant, grant.recipient == recipient {
            onAllow(grant.id)
        } else if recipient.isOnDevice {
            // The on-device model sends nothing anywhere: no consent to ask for
            if let id = ai.allowLessonSharing(with: recipient) { onAllow(id) }
        } else {
            prompt.wrappedValue = Self(recipient: recipient, onAllow: onAllow)
        }
    }
}

extension View {
    func lessonSharingAlert(_ prompt: Binding<LessonSharingPrompt?>, ai: AISettingsStore) -> some View {
        alert("允许向这个 AI 服务发送课程文本？", isPresented: Binding(
            get: { prompt.wrappedValue != nil }, set: { if !$0 { prompt.wrappedValue = nil } }
        ), presenting: prompt.wrappedValue) { request in
            Button("允许发送") {
                if let id = ai.allowLessonSharing(with: request.recipient) { request.onAllow(id) }
            }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text("接收方：\(request.recipient.name)\n\(request.recipient.baseURL)\n\n每次解析会发送课程标题、句子编号和全文（含语音转写），用来生成学习笔记。音频保留在本机。开启自动解析后，新导入的课程也会发送。你可以随时在「AI 解析服务」中撤回授权。")
        }
    }
}

struct AISettingsView: View {
    @Environment(AISettingsStore.self) private var ai
    @Environment(StudyActivityStore.self) private var activity

    @State private var editingID: String = ""
    @State private var apiKey = ""
    @State private var baseURL = ""
    @State private var model = ""
    @State private var wire: AIWireProtocol = .openAICompatible
    @State private var jsonMode = true
    @State private var revealKey = false
    @State private var models: [String] = []
    @State private var isFetchingModels = false
    @State private var isTesting = false
    @State private var testResult: (ok: Bool, text: String)?
    @State private var sharingPrompt: LessonSharingPrompt?

    var body: some View {
        @Bindable var settings = ai

        ZStack {
            AmbientGlassBackground(theme: activity.selectedTheme)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    providerList
                    connectionCard
                    behaviourCard(settings: settings)
                    Text("时间轴对齐在本机完成。API Key 保存在系统钥匙串中，连接服务时用于身份验证。")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                }
                .padding(20)
            }
        }
        .navigationTitle("AI 解析服务")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load(ai.providerID) }
        .onDisappear { save() }
        // Apple Intelligence can be switched on or finish downloading while this page is open
        .task {
            while !Task.isCancelled {
                ai.refreshOnDeviceStatus()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .lessonSharingAlert($sharingPrompt, ai: ai)
    }

    // MARK: - Provider list

    private var providerList: some View {
        FrostedGlassCard(cornerRadius: 24, padding: 0, frostIntensity: activity.glassFrostIntensity) {
            VStack(spacing: 0) {
                ForEach(Array(AIProviderPreset.all.enumerated()), id: \.element.id) { idx, preset in
                    let selected = ai.providerID == preset.id
                    let ready = ai.resolve(id: preset.id) != nil
                    Button {
                        save()
                        ai.providerID = preset.id
                        load(preset.id)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name)
                                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                                Text(providerSubtitle(preset, ready: ready))
                                    .font(.system(size: 11, design: ready && preset.wire != .appleOnDevice ? .monospaced : .default))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if ready && !selected {
                                Text(preset.wire == .appleOnDevice ? "可用" : "已配置").font(.system(size: 11)).foregroundStyle(.tertiary)
                            }
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(GlassPalette.celadon)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if idx < AIProviderPreset.all.count - 1 {
                        Divider().opacity(0.15).padding(.leading, 18)
                    }
                }
            }
        }
    }

    // MARK: - Connection

    @ViewBuilder
    private var connectionCard: some View {
        if AIProviderPreset.preset(id: editingID).wire == .appleOnDevice {
            onDeviceCard
        } else {
            remoteCard
        }
    }

    /// Apple Intelligence: nothing to fill in, only whether the system can run the model here.
    private var onDeviceCard: some View {
        let preset = AIProviderPreset.preset(id: editingID)
        let status = ai.onDeviceStatus
        return FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity, highlighted: true) {
            VStack(alignment: .leading, spacing: 14) {
                Text(preset.name)
                    .font(.system(size: 17, weight: .semibold))
                Text("用系统内置的 Apple 智能模型在本机生成笔记：不联网、不需要 API Key，课程文本不会离开设备。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Circle()
                        .fill(status == .available ? GlassPalette.celadon : Color.primary.opacity(0.25))
                        .frame(width: 7, height: 7)
                    Text(status == .available ? "本机模型可用" : status.title)
                        .font(.system(size: 14, weight: .medium))
                }
                if let detail = status.detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if status == .available {
                    Text("本机模型比云端大模型小，笔记会简短一些，音标和语法讲解可能有疏漏；一课分成多段依次生成。")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        GlassActionButton(title: isTesting ? "测试中…" : "测试本机模型", icon: "bolt.horizontal", prominent: true) {
                            Task { await test() }
                        }
                        .disabled(isTesting)
                        Spacer()
                    }
                }
                if let testResult {
                    Text(testResult.text)
                        .font(.system(size: 12))
                        .foregroundStyle(testResult.ok ? GlassPalette.celadon : GlassPalette.roseQuartz)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var remoteCard: some View {
        let preset = AIProviderPreset.preset(id: editingID)
        return FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity, highlighted: true) {
            VStack(alignment: .leading, spacing: 14) {
                Text(preset.name)
                    .font(.system(size: 17, weight: .semibold))
                let endpoint = preset.endpoint(matching: baseURL)
                let hint = endpoint?.keyHint ?? (preset.note.isEmpty ? preset.defaultEndpoint?.keyHint ?? "" : preset.note)
                if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                if preset.endpoints.count > 1 {
                    field(preset.endpointLabel) {
                        Picker(preset.endpointLabel, selection: Binding(
                            get: { endpoint?.id ?? "" },
                            set: { id in selectEndpoint(id, of: preset) })) {
                            ForEach(preset.endpoints) { Text($0.name).tag($0.id) }
                            if endpoint == nil { Text("自定义").tag("") }
                        }
                        .pickerStyle(.segmented)
                    }
                    if preset.endpointLabel == "区域" {
                        Text("不同区域是两套独立的平台，账号和 API Key 不能混用。")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                }

                field("API Key\(preset.keyRequired ? "" : "（可选）")") {
                    HStack {
                        Group {
                            if revealKey {
                                TextField("sk-…", text: $apiKey)
                            } else {
                                SecureField("sk-…", text: $apiKey)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Button { revealKey.toggle() } label: {
                            Image(systemName: revealKey ? "eye.slash" : "eye").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(revealKey ? "隐藏" : "显示")
                    }
                }

                if let error = ai.keychainError {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(GlassPalette.roseQuartz)
                }

                field("Base URL") {
                    TextField("https://…", text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 14, design: .monospaced))
                }

                if editingID == "custom" {
                    field("接口类型") {
                        Picker("接口类型", selection: $wire) {
                            ForEach(AIWireProtocol.http) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                }

                field("模型") {
                    HStack {
                        TextField("模型 ID", text: $model)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(size: 14, design: .monospaced))
                        if models.isEmpty {
                            Button(isFetchingModels ? "获取中…" : "获取模型") {
                                Task { await fetchModels() }
                            }
                            .font(.system(size: 12, weight: .medium))
                            .disabled(isFetchingModels)
                        } else {
                            Menu("选择") {
                                ForEach(models, id: \.self) { m in
                                    Button(m) { model = m }
                                }
                            }
                            .font(.system(size: 12, weight: .medium))
                        }
                    }
                }

                if (editingID == "custom" ? wire : preset.wire) == .openAICompatible {
                    Toggle(isOn: $jsonMode) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("JSON 模式").font(.system(size: 14, weight: .medium))
                            Text("请求 response_format: json_object；服务不支持时会自动关闭重试")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .tint(GlassPalette.celadon)
                }

                HStack {
                    GlassActionButton(title: isTesting ? "测试中…" : "测试连接", icon: "bolt.horizontal", prominent: true) {
                        Task { await test() }
                    }
                    .disabled(isTesting)
                    Spacer()
                }
                if let testResult {
                    Text(testResult.text)
                        .font(.system(size: 12))
                        .foregroundStyle(testResult.ok ? GlassPalette.celadon : GlassPalette.roseQuartz)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            content()
                .font(.system(size: 14))
                .padding(10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: - Behaviour

    private func behaviourCard(settings: AISettingsStore) -> some View {
        @Bindable var settings = settings
        return FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("讲解深度").font(.system(size: 14, weight: .medium))
                    Picker("讲解深度", selection: $settings.explanationLevel) {
                        Text("自动").tag(0)
                        Text("初学").tag(1)
                        Text("初中级").tag(2)
                        Text("中高级").tag(3)
                        Text("高级").tag(4)
                    }
                    .pickerStyle(.segmented)
                    Text("自动：由 AI 按材料难度判断")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                Divider().opacity(0.18)
                Toggle("导入后自动解析", isOn: Binding(
                    get: { ai.automaticAnalysisGrantID != nil },
                    set: { enabled in
                        save()
                        if enabled {
                            guard ai.isConfigured else {
                                testResult = (false, ai.preset.wire == .appleOnDevice
                                              ? (ai.onDeviceStatus.detail ?? ai.onDeviceStatus.title)
                                              : "请先填写有效的服务地址、模型和所需的 API Key。")
                                return
                            }
                            LessonSharingPrompt.request(from: ai, prompt: $sharingPrompt) { _ in ai.setAutomaticAnalysis(true) }
                        } else {
                            ai.setAutomaticAnalysis(false)
                        }
                    }))
                    .font(.system(size: 14, weight: .medium))
                    .tint(GlassPalette.celadon)
                if let grant = ai.sharingGrant, !grant.recipient.isOnDevice {
                    Text("已允许向 \(grant.recipient.name)（\(grant.recipient.baseURL)）发送要解析的课程标题和全文。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("撤回课程文本共享授权", role: .destructive) { ai.revokeLessonSharing() }
                        .font(.system(size: 14))
                }
                // The on-device model runs one request at a time
                if ai.preset.wire != .appleOnDevice {
                    Divider().opacity(0.18)
                    Stepper(value: $settings.maxConcurrency, in: 1...4) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("并发请求 \(settings.maxConcurrency)").font(.system(size: 14, weight: .medium))
                            Text("越高越快，但更容易触发服务商限流").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func providerSubtitle(_ preset: AIProviderPreset, ready: Bool) -> String {
        switch preset.wire {
        case .appleOnDevice: return ready ? "本机运行 · 不联网" : ai.onDeviceStatus.title
        case _ where ready: return providerDetail(preset)
        case .anthropic: return "Anthropic 接口"
        case .openAICompatible: return "OpenAI 兼容接口"
        }
    }

    /// "kimi-k3.1-pro · 海外" for a configured provider with several sites.
    private func providerDetail(_ preset: AIProviderPreset) -> String {
        let cfg = ai.config(for: preset.id)
        guard preset.endpoints.count > 1, let endpoint = preset.endpoint(matching: cfg.baseURL) else { return cfg.model }
        return "\(cfg.model) · \(endpoint.name)"
    }

    // MARK: - Actions

    private func load(_ id: String) {
        editingID = id
        let cfg = ai.config(for: id)
        apiKey = ai.apiKey(for: id)
        baseURL = cfg.baseURL
        model = cfg.model
        wire = cfg.wire
        jsonMode = cfg.jsonMode
        models = []
        testResult = nil
        revealKey = false
    }

    /// Switching region swaps the Base URL; the other site's models and test result no longer apply.
    private func selectEndpoint(_ id: String, of preset: AIProviderPreset) {
        guard let endpoint = preset.endpoints.first(where: { $0.id == id }) else { return }
        baseURL = endpoint.baseURL
        models = []
        testResult = nil
    }

    private func save() {
        guard !editingID.isEmpty else { return }
        ai.setConfig(AIProviderConfig(baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                                      model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                                      wire: wire, jsonMode: jsonMode), for: editingID)
        if apiKey != ai.apiKey(for: editingID) {
            ai.setAPIKey(apiKey, for: editingID)
        }
    }

    private func fetchModels() async {
        save()
        isFetchingModels = true
        defer { isFetchingModels = false }
        guard let config = ai.resolve(id: editingID) ?? draftConfig() else {
            testResult = (false, "请先填写 Base URL 和 API Key")
            return
        }
        do {
            models = try await AIClient(config: config).listModels()
            if models.isEmpty { testResult = (false, "服务没有返回模型列表，请手动填写模型 ID") }
        } catch {
            testResult = (false, "获取模型失败：\(error.localizedDescription)")
        }
    }

    /// Lets "获取模型" work before a model has been chosen.
    private func draftConfig() -> ResolvedAIConfig? {
        guard URL(string: baseURL) != nil, !baseURL.isEmpty else { return nil }
        let preset = AIProviderPreset.preset(id: editingID)
        return ResolvedAIConfig(providerID: editingID, providerName: preset.name, wire: editingID == "custom" ? wire : preset.wire,
                                baseURL: baseURL, model: model.isEmpty ? "-" : model, apiKey: apiKey, jsonMode: jsonMode)
    }

    private func test() async {
        save()
        isTesting = true
        defer { isTesting = false }
        guard let config = ai.resolve(id: editingID) else {
            testResult = (false, "请填写完整：\(AIProviderPreset.preset(id: editingID).keyRequired ? "API Key、" : "")Base URL 和模型")
            return
        }
        do {
            let reply = try await AIClient(config: config).ping()
            testResult = (true, config.wire == .appleOnDevice
                          ? "本机模型运行正常 · 回复：\(reply.prefix(60))"
                          : "连接正常 · \(config.model) 回复：\(reply.prefix(60))")
        } catch {
            testResult = (false, error.localizedDescription)
        }
    }
}
