import SwiftUI
import OrbitDeskCore
import ImageIO

struct ToolActivityView: View {
    let activity: ToolActivity
    let project: String?
    let onOpen: (String) -> Void
    var live = false
    var preview = false
    @State private var override: Bool?
    @State private var showCommand = false

    private var running: Bool { live && activity.state == .running }
    private var expanded: Bool {
        override ?? (activity.kind == .image || activity.state == .failed ||
            (activity.kind == .command && (running || (preview && !activity.output.isEmpty))))
    }
    private var icon: String {
        switch activity.kind {
        case .command: "terminal"
        case .image: "photo.on.rectangle"
        case .file: "doc.text"
        case .search: "magnifyingglass"
        case .tool: "wrench.and.screwdriver"
        }
    }
    private var header: String {
        if running {
            return activity.kind == .command ? "正在运行命令" : "正在使用工具"
        }
        if activity.state == .cancelled { return "操作已取消" }
        if activity.state == .failed { return activity.kind == .command ? "命令运行失败" : "工具调用失败" }
        switch activity.kind {
        case .command:
            if let ms = activity.milliseconds, ms >= 0 {
                if ms <= 1000 { return "命令已在 1s 内运行完成" }
                let seconds = (Double(ms) / 1000).formatted(.number.precision(.fractionLength(0...1)))
                return "命令运行完成 · \(seconds)s"
            }
            return activity.state == .running ? "命令状态未知" : "已运行命令"
        case .image: return "已查看 1 张图像"
        case .file: return "文件操作"
        case .search: return "网页搜索"
        case .tool: return activity.title.isEmpty ? "工具调用" : activity.title
        }
    }

    private var result: String {
        if running { return "运行中" }
        switch activity.state {
        case .failed: return activity.exitCode.map { "失败 · 退出码 \($0)" } ?? "失败"
        case .completed: return "成功"
        case .cancelled: return "已取消"
        default: return "未提供结果"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.14)) { override = !expanded } } label: {
                HStack(spacing: 7) {
                    Image(systemName: icon).font(.system(size: 12))
                    Text(verbatim: header).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                }
                .font(.system(size: 13))
                .foregroundStyle(activity.state == .failed ? MacTheme.dangerRed : MacTheme.textSecondary)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .accessibilityValue(expanded ? "已展开" : "已折叠")

            if expanded {
                if activity.kind == .image {
                    TranscriptImage(path: activity.title, project: project, onOpen: onOpen)
                } else {
                    details
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var details: some View {
        let command = activity.kind == .command
        let title = command ? ToolActivity.shellBody(activity.title) : activity.title
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(command ? "Shell" : "工具").font(.system(size: 12.5))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(activity.title, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).help("拷贝原始命令或工具名称")
            }
            .foregroundStyle(MacTheme.textSecondary)
            if !title.isEmpty {
                if showCommand {
                    ScrollView { commandText(title, shell: command) }.frame(maxHeight: 160)
                } else {
                    commandText(title, shell: command).lineLimit(2)
                }
                if title.contains("\n") || title.count > 72 {
                    Button(showCommand ? "收起" : "查看完整命令") { showCommand.toggle() }
                        .font(.caption).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            if !activity.output.isEmpty {
                ScrollView {
                    Text(verbatim: activity.output)
                        .font(.system(size: 12.5, design: .monospaced))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(MacTheme.textSecondary)
                .defaultScrollAnchor(.bottom)
                .frame(maxHeight: 148)
            }
            HStack(spacing: 4) {
                Spacer()
                if activity.state == .completed { Image(systemName: "checkmark") }
                Text(result)
            }
            .font(.system(size: 12))
            .foregroundStyle(activity.state == .failed ? MacTheme.dangerRed : MacTheme.textSecondary)
        }
        .padding(11)
        .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MacTheme.hairline, lineWidth: 0.8))
    }

    private func commandText(_ text: String, shell: Bool) -> some View {
        Text(verbatim: (shell ? "$ " : "") + text)
            .font(.system(size: 12.5, design: .monospaced))
            .lineSpacing(3).foregroundStyle(MacTheme.textSecondary)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TranscriptImage: View {
    let path: String
    let project: String?
    let onOpen: (String) -> Void
    @State private var image: CGImage?

    var body: some View {
        HStack(spacing: 14) {
            Rectangle().fill(MacTheme.hairline).frame(width: 1)
            Button { onOpen(path) } label: {
                if let image {
                    Image(decorative: image, scale: 2)
                        .resizable().scaledToFit().frame(maxWidth: 360, maxHeight: 235)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MacTheme.hairline))
                } else {
                    Label((path as NSString).lastPathComponent, systemImage: "photo")
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .buttonStyle(.plain).help("查看图像").pointingHandCursor()
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 7)
        .task(id: [path, project ?? ""]) {
            image = nil
            guard let project, !project.isEmpty else { return }
            let thumbnail = await Task.detached(priority: .utility) { [path] () -> CGImage? in
                let base = URL(fileURLWithPath: project).resolvingSymlinksInPath()
                let file = URL(fileURLWithPath: path, relativeTo: base.appendingPathComponent("", isDirectory: true))
                    .standardizedFileURL.resolvingSymlinksInPath()
                guard base.path != "/", file.path.hasPrefix(base.path + "/"),
                      ["png","jpg","jpeg","webp","heic","gif","tiff"].contains(file.pathExtension.lowercased()),
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 800
                ] as CFDictionary)
            }.value
            if !Task.isCancelled { image = thumbnail }
        }
    }
}
