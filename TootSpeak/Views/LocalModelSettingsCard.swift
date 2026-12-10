import SwiftUI

/// Settings for the on-device provider: pick a model, download / pause / delete it, choose the
/// download source and give it a trial run.
struct LocalModelSettingsCard: View {
    @Environment(AISettingsStore.self) private var ai
    @Environment(StudyActivityStore.self) private var activity
    @Binding var selectedModelID: String
    let onSelect: () -> Void

    @State private var isTesting = false
    @State private var testResult: (ok: Bool, text: String)?
    @State private var pendingDelete: LocalModelSpec?

    private var store: LocalModelStore { LocalModelStore.shared }

    var body: some View {
        @Bindable var store = store
        FrostedGlassCard(cornerRadius: 24, padding: 20, frostIntensity: activity.glassFrostIntensity, highlighted: true) {
            VStack(alignment: .leading, spacing: 14) {
                Text(AIProviderPreset.onDevice.name)
                    .font(.system(size: 17, weight: .semibold))
                Text(AIProviderPreset.onDevice.note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(deviceLine)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)

                VStack(spacing: 0) {
                    ForEach(Array(LocalModelCatalog.all.enumerated()), id: \.element.id) { idx, spec in
                        row(spec)
                        if idx < LocalModelCatalog.all.count - 1 {
                            Divider().opacity(0.15)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("下载来源")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("下载来源", selection: $store.source) {
                        ForEach(LocalModelSource.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text("两个来源的文件完全相同，下载后会逐个校验。中国大陆建议用 ModelScope。")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    GlassActionButton(title: isTesting ? "运行中…" : "试运行", icon: "cpu", prominent: true) {
                        Task { await test() }
                    }
                    .disabled(isTesting || !store.isInstalled(selectedModelID))
                    Spacer()
                }
                if let testResult {
                    Text(testResult.text)
                        .font(.system(size: 12))
                        .foregroundStyle(testResult.ok ? GlassPalette.celadon : GlassPalette.roseQuartz)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("模型保存在本机，不会备份到 iCloud；离开 App 时下载会在后台继续。解析时请让 App 留在前台，长课文需要几分钟。")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("删除这个模型？", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { spec in
            Button("删除", role: .destructive) { store.delete(spec) }
            Button("取消", role: .cancel) {}
        } message: { spec in
            Text("将释放 \(ByteCountFormatter.string(fromByteCount: spec.downloadSize, countStyle: .file))。之后可以重新下载。")
        }
    }

    private var deviceLine: String {
        let memory = LocalModelCatalog.deviceMemoryGB.formatted(.number.precision(.fractionLength(1)))
        if let recommended = LocalModelCatalog.recommended {
            return String(localized: "本机内存 \(memory) GB · 推荐 \(recommended.displayName)")
        }
        return String(localized: "本机内存 \(memory) GB · 内存不足以运行本机模型")
    }

    // MARK: - Row

    private func row(_ spec: LocalModelSpec) -> some View {
        let selected = selectedModelID == spec.id
        let fits = LocalModelCatalog.fits(spec)
        let state = store.state(spec)
        return HStack(alignment: .center, spacing: 12) {
            Button {
                selectedModelID = spec.id
                testResult = nil
                onSelect()
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(selected ? GlassPalette.celadon : Color.secondary.opacity(0.5))
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(spec.displayName)
                                .font(.system(size: 15, weight: selected ? .semibold : .regular))
                            Text(ByteCountFormatter.string(fromByteCount: spec.downloadSize, countStyle: .file))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        Text(fits ? spec.summary : String(localized: "此设备内存不足，无法运行这个模型"))
                            .font(.system(size: 11))
                            .foregroundStyle(fits ? Color.secondary : GlassPalette.roseQuartz)
                            .fixedSize(horizontal: false, vertical: true)
                        statusLine(state)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            action(spec, state: state, fits: fits)
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func statusLine(_ state: LocalModelStore.State) -> some View {
        switch state {
        case let .downloading(received, total), let .paused(received, total):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(received), total: Double(max(total, 1)))
                    .tint(GlassPalette.celadon)
                Text(progressText(received, total, paused: { if case .paused = state { return true } else { return false } }()))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        case .verifying:
            Text("正在校验文件…")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .installed:
            Text("已下载")
                .font(.system(size: 11))
                .foregroundStyle(GlassPalette.celadon)
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(GlassPalette.roseQuartz)
                .fixedSize(horizontal: false, vertical: true)
        case .notDownloaded:
            EmptyView()
        }
    }

    private func progressText(_ received: Int64, _ total: Int64, paused: Bool) -> String {
        let percent = total > 0 ? Int(Double(received) / Double(total) * 100) : 0
        let done = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        let all = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        return paused ? String(localized: "已暂停 · \(percent)% · \(done) / \(all)") : "\(percent)% · \(done) / \(all)"
    }

    @ViewBuilder
    private func action(_ spec: LocalModelSpec, state: LocalModelStore.State, fits: Bool) -> some View {
        switch state {
        case .notDownloaded, .failed:
            Button {
                selectedModelID = spec.id
                onSelect()
                store.download(spec)
            } label: {
                Image(systemName: "arrow.down.circle").font(.system(size: 20))
            }
            .buttonStyle(.plain)
            .disabled(!fits)
            .accessibilityLabel("下载")
        case .downloading:
            Button { store.pause(spec) } label: {
                Image(systemName: "pause.circle").font(.system(size: 20))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("暂停")
        case .paused:
            Button { store.download(spec) } label: {
                Image(systemName: "arrow.clockwise.circle").font(.system(size: 20))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("继续下载")
        case .verifying:
            ProgressView().controlSize(.small)
        case .installed:
            Button { pendingDelete = spec } label: {
                Image(systemName: "trash").font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除")
        }
    }

    // MARK: - Trial run

    private func test() async {
        onSelect()
        isTesting = true
        defer { isTesting = false }
        guard let config = ai.resolve(id: LocalModelCatalog.providerID) else {
            testResult = (false, String(localized: "请先下载所选模型"))
            return
        }
        let start = Date()
        do {
            let reply = try await AIClient(config: config).ping()
            let seconds = Date().timeIntervalSince(start).formatted(.number.precision(.fractionLength(1)))
            testResult = (true, String(localized: "运行正常 · 用时 \(seconds) 秒 · 回复：\(String(reply.prefix(40)))"))
        } catch {
            testResult = (false, error.localizedDescription)
        }
    }
}
