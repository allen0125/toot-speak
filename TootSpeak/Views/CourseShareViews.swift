import SwiftUI
import UIKit

/// Shares one collection through an iCloud link: send or copy the link, reset it, or stop sharing.
struct CollectionShareSheet: View {
    let collection: LessonCollection

    @Environment(CourseShareCenter.self) private var shareCenter
    @Environment(\.dismiss) private var dismiss

    private enum LoadState: Equatable {
        case loading(String)
        case ready(CourseShareCenter.OwnerLink)
        case failed(String)
    }

    @State private var state: LoadState = .loading(String(localized: "正在准备链接…"))
    @State private var copied = false
    @State private var confirmingReset = false
    @State private var confirmingStop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("iCloud 链接分享")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }
                    .font(.system(size: 15, weight: .medium))
                    .buttonStyle(.plain)
            }

            Text(collection.name)
                .font(.system(size: 26, weight: .semibold, design: .serif))
                .lineLimit(2)

            switch state {
            case .loading(let message):
                HStack(spacing: 10) {
                    ProgressView()
                    Text(message)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)

            case .ready(let link):
                readyContent(link)

            case .failed(let message):
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                GlassActionButton(title: "重试", icon: "arrow.clockwise", prominent: false) {
                    Task { await load(reset: false) }
                }
            }

            Spacer(minLength: 0)

            Text("对方需要安装 Toot Speak 并登录 iCloud。课程留在你的 iCloud 中，对方导入一份副本后会自动退出分享，名额随即释放；同一时间最多约 100 人。")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .task { await load(reset: false) }
        .confirmationDialog("重置链接？", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("重置链接", role: .destructive) { Task { await load(reset: true) } }
        } message: {
            Text("旧链接会失效，正在导入的人会中断。")
        }
        .confirmationDialog("停止分享？", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("停止分享", role: .destructive) { Task { await stop() } }
        } message: {
            Text("链接会失效，已经导入的人仍保留自己的副本。")
        }
    }

    @ViewBuilder
    private func readyContent(_ link: CourseShareCenter.OwnerLink) -> some View {
        Text(link.url.absoluteString)
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)

        HStack(spacing: 10) {
            ShareLink(item: link.url, subject: Text(collection.name), message: Text("用 Toot Speak 打开这个链接导入「\(collection.name)」")) {
                GlassCapsuleLabel(title: "发送链接", icon: "square.and.arrow.up", prominent: true)
            }
            .buttonStyle(.plain)

            GlassActionButton(title: copied ? "已拷贝" : "拷贝链接", icon: copied ? "checkmark" : "doc.on.doc", prominent: false) {
                UIPasteboard.general.url = link.url
                copied = true
            }
        }

        VStack(alignment: .leading, spacing: 6) {
            if link.participants > 0 {
                Text("\(link.participants) 人正在通过链接导入")
            }
            if link.pendingUploads > 0 {
                Text("还有 \(link.pendingUploads) 项正在上传到 iCloud，上传完成前对方只能导入已上传的课程")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 22) {
            Button("重置链接") { confirmingReset = true }
            Button("停止分享", role: .destructive) { confirmingStop = true }
                .foregroundStyle(.red)
        }
        .font(.system(size: 14))
        .buttonStyle(.plain)
        .padding(.top, 2)
    }

    private func load(reset: Bool) async {
        state = .loading(reset ? String(localized: "正在生成新链接…") : String(localized: "正在准备链接…"))
        copied = false
        do {
            state = .ready(try await shareCenter.link(for: collection.id, reset: reset))
        } catch {
            state = .failed(CourseShareCenter.message(for: error))
        }
    }

    private func stop() async {
        state = .loading(String(localized: "正在停止分享…"))
        do {
            try await shareCenter.stopSharing(collection.id)
            dismiss()
        } catch {
            state = .failed(CourseShareCenter.message(for: error))
        }
    }
}

/// Progress of a collection being imported from an iCloud share link.
struct SharedImportSheet: View {
    @Environment(CourseShareCenter.self) private var shareCenter

    var body: some View {
        if let incoming = shareCenter.incoming {
            VStack(alignment: .leading, spacing: 16) {
                Text("来自 iCloud 链接的合集")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                Text(incoming.title)
                    .font(.system(size: 26, weight: .semibold, design: .serif))
                    .lineLimit(2)

                status(incoming.phase)

                Spacer(minLength: 0)

                HStack {
                    Text("导入完成后会自动退出分享，不占用分享者的名额。")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    if incoming.isRunning {
                        GlassActionButton(title: "取消", prominent: false) { shareCenter.cancelImport() }
                    } else {
                        GlassActionButton(title: "完成", prominent: true) { shareCenter.dismissIncoming() }
                    }
                }
            }
            .padding(24)
            .interactiveDismissDisabled(incoming.isRunning)
        }
    }

    @ViewBuilder
    private func status(_ phase: CourseShareCenter.IncomingImport.Phase) -> some View {
        switch phase {
        case .joining:
            progressLine("正在加入分享…")
        case .listing:
            progressLine("正在读取课程列表…")
        case let .downloading(done, total):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .tint(GlassPalette.celadon)
                Text("正在下载 \(done)/\(total) 课")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        case .finished(let message):
            Label {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(GlassPalette.celadon)
            }
            .font(.system(size: 14))
        case .failed(let message):
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func progressLine(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
    }
}
