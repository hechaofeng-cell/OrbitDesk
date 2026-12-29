import OrbitDeskCore
import SwiftUI
import UniformTypeIdentifiers

struct ConversationView: View {
    @Environment(AppModel.self) private var model
    var workspace: TargetWorkspace
    var chat: ChatState

    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if chat.threadId == nil && chat.messages.isEmpty && !chat.isBusy && chat.error.isEmpty {
                            emptyState
                                .frame(maxWidth: .infinity)
                                .padding(.top, 96)
                        } else {
                            if chat.messages.count > chat.messageLimit {
                                Button {
                                    chat.messageLimit += 100
                                } label: {
                                    Label("显示更早的消息（还有 \(chat.messages.count - chat.messageLimit) 条）", systemImage: "arrow.up.circle")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color.accentColor.opacity(0.08), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, 16)
                            }

                            let visibleMessages = Array(chat.messages.suffix(chat.messageLimit))
                            let canFork = !model.isCurrentTargetOffline
                                && chat.threadId != nil
                                && !chat.isBusy
                                && model.target.agent == .codex
                                && !workspace.showArchived

                            TranscriptListView(
                                messages: visibleMessages,
                                onOpenFile: { path in model.openFileInInspector(path) },
                                onForkTurn: canFork ? { turnId in
                                    guard let tid = chat.threadId else { return }
                                    let summary = ThreadSummary(id: tid, title: chat.title, cwd: chat.cwd, updatedMs: 0, model: chat.model)
                                    model.openThread(summary, fork: true, turn: turnId)
                                } : nil
                            )
                        }

                        if !chat.status.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("\(chat.status)…")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.vertical, 12)
                            .id("status-anchor")
                        }

                        if !chat.error.isEmpty {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundStyle(MacTheme.dangerRed)
                                    .padding(.top, 1)
                                Text(chat.error)
                                    .font(.system(size: 13))
                                    .foregroundStyle(MacTheme.textPrimary)
                                    .textSelection(.enabled)
                                Spacer(minLength: 8)
                            }
                            .padding(12)
                            .background(MacTheme.dangerRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(MacTheme.dangerRed.opacity(0.22), lineWidth: 0.75)
                            )
                            .padding(.vertical, 10)
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("bottom-anchor")
                    }
                    .frame(maxWidth: 740, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.top, 18)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: chat.messages.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
                .onChange(of: chat.messages.last?.text.count) { _, _ in
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
                .onChange(of: chat.id) { _, _ in
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }

            ComposerView(workspace: workspace, chat: chat)
                .frame(maxWidth: 796)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
                .padding(.top, 4)
        }
        .background(MacTheme.canvasBackground)
        .overlay {
            if isDropTargeted && !model.target.isRemote {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(Color.accentColor.opacity(0.06).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 28, weight: .light))
                                .foregroundStyle(Color.accentColor)
                            Text("松开以打开项目文件夹或预览文件")
                                .font(.system(size: 13.5, weight: .medium))
                        }
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .padding(16)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard !model.target.isRemote else { return false }
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        model.handleDroppedURLs([url])
                    }
                }
            }
            return true
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.18), Color.accentColor.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 60, height: 60)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.22), lineWidth: 0.75)
                    )

                Image(systemName: model.target.agent == .codex ? "terminal" : "sparkles")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 6) {
                Text("与 \(model.target.agent.displayName) 开始工作")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(MacTheme.textPrimary)

                Text(model.target.isRemote
                     ? "已连接到 \(model.target.host)，选择远端项目目录或继续历史会话"
                     : "从左侧选择历史会话，或打开本机项目开始新任务（支持拖入文件夹）")
                    .font(.system(size: 13))
                    .foregroundStyle(MacTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button {
                    model.chooseLocalProject()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .foregroundStyle(Color.accentColor)
                        Text(chat.cwd.isEmpty
                             ? "打开远端项目"
                             : (chat.cwd == model.defaultLocalProject ? "选取本机项目" : chat.folderName))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MacTheme.textTertiary)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(MacTheme.controlSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(MacTheme.hairline, lineWidth: 0.75)
                    )
                    .macHover(cornerRadius: 9)
                    .pointingHandCursor()
                }
                .buttonStyle(.plain)
                .help(chat.cwd)

                if !model.target.isRemote {
                    Button {
                        model.refreshConfiguredHosts()
                        model.showRemoteSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "server.rack")
                                .foregroundStyle(MacTheme.textSecondary)
                            Text("连接远程 SSH")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(MacTheme.controlSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(MacTheme.hairline, lineWidth: 0.75)
                        )
                        .macHover(cornerRadius: 9)
                        .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)

            if let info = model.currentRemoteInfo {
                let projectCount = Set(workspace.threads.map(\.cwd)).count
                Text(workspace.isLoadingList
                     ? "正在读取远端会话…"
                     : (!workspace.listError.isEmpty
                        ? "远端会话暂不可用"
                        : "\(projectCount) 个远端项目 · \(workspace.threads.count) 条会话 · 主目录 \(info.home)"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacTheme.textTertiary)
            }
        }
    }
}
