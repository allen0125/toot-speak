import SwiftUI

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

    var body: some View {
        @Bindable var settings = ai

        ZStack {
            AmbientGlassBackground(theme: activity.selectedTheme)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    providerList
                    connectionCard
                    behaviourCard(settings: settings)
                    Text("只有课文文本会发送给你选择的 AI 服务；音频始终留在本机，时间轴对齐由系统离线语音识别完成。API Key 保存在系统钥匙串里。")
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
                                Text(ready ? providerDetail(preset) : (preset.wire == .anthropic ? "Anthropic 接口" : "OpenAI 兼容接口"))
                                    .font(.system(size: 11, design: ready ? .monospaced : .default))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if ready && !selected {
                                Text("已配置").font(.system(size: 11)).foregroundStyle(.tertiary)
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

    private var connectionCard: some View {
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
                            ForEach(AIWireProtocol.allCases) { Text($0.title).tag($0) }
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
                Toggle("导入后自动解析", isOn: $settings.autoAnalyzeOnImport)
                    .font(.system(size: 14, weight: .medium))
                    .tint(GlassPalette.celadon)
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
            testResult = (true, "连接正常 · \(config.model) 回复：\(reply.prefix(60))")
        } catch {
            testResult = (false, error.localizedDescription)
        }
    }
}
