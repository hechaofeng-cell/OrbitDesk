import OrbitDeskCore
import SwiftUI

struct RemotePickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var manualHost = ""
    @State private var connectingHost = ""
    @State private var errorMessage = ""

    private var allHosts: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for host in model.connections.keys.sorted() + model.configuredHosts {
            if !seen.contains(host) {
                seen.insert(host)
                result.append(host)
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("远程 SSH", systemImage: "server.rack")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(MacTheme.textTertiary)
                }
                .buttonStyle(.plain)
            }

            Text("选取 `~/.ssh/config` 中已配置的主机，或在下方手动输入别名与地址。")
                .font(.system(size: 12.5))
                .foregroundStyle(MacTheme.textSecondary)

            if !allHosts.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(allHosts, id: \.self) { host in
                            let info = model.connections[host]
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(info != nil ? MacTheme.connectedGreen : MacTheme.textTertiary.opacity(0.45))
                                    .frame(width: 8, height: 8)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(host)
                                        .font(.system(size: 13.5, weight: .medium))
                                    if let info {
                                        let clis = [info.codex ? "Codex" : nil, info.agy ? "Antigravity" : nil]
                                            .compactMap { $0 }
                                            .joined(separator: " / ")
                                        Text("已连接 · \(clis.isEmpty ? "未检测到 CLI" : clis)")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(MacTheme.textSecondary)
                                    } else {
                                        Text("系统 SSH 配置")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(MacTheme.textTertiary)
                                    }
                                }

                                Spacer()

                                if info != nil {
                                    Button("断开") {
                                        model.disconnectRemote(host: host)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 12))
                                    .foregroundStyle(MacTheme.textSecondary)
                                    .disabled(!connectingHost.isEmpty)
                                }

                                Button {
                                    connect(host)
                                } label: {
                                    if connectingHost == host {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text(info != nil ? "打开" : "连接")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(!connectingHost.isEmpty)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(MacTheme.hairline, lineWidth: 0.6)
                            )
                        }
                    }
                }
                .frame(maxHeight: 240)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("连接其他主机")
                    .font(.system(size: 13, weight: .medium))

                HStack(spacing: 8) {
                    TextField("SSH 别名或 user@host:22", text: $manualHost)
                        .textFieldStyle(.roundedBorder)
                        .disabled(!connectingHost.isEmpty)
                        .onSubmit {
                            let trimmed = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { connect(trimmed) }
                        }

                    Button("连接 SSH") {
                        let trimmed = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { connect(trimmed) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!connectingHost.isEmpty || manualHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Text("使用系统 OpenSSH、已核实主机指纹与非交互密钥认证。首次连接请先在「终端」核对指纹。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacTheme.textTertiary)
            }

            if !connectingHost.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在连接 \(connectingHost)…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.accentColor)
                }
            }

            if !errorMessage.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(errorMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(MacTheme.dangerRed)
                        .textSelection(.enabled)

                    if errorMessage.contains("本地网络") {
                        Button("打开本地网络设置") {
                            model.openLocalNetworkSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MacTheme.dangerRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(22)
        .frame(width: 490)
    }

    private func connect(_ host: String) {
        if let active = model.connections[host] {
            let preferred = active.supports(model.target.agent) ? model.target.agent : (active.codex ? .codex : .agy)
            model.switchTarget(AgentTarget(agent: preferred, host: host))
            dismiss()
            return
        }
        connectingHost = host
        errorMessage = ""
        Task {
            do {
                _ = try await model.connectRemote(host: host)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            connectingHost = ""
        }
    }
}

struct RemoteFolderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let info: RemoteInfo
    let startPath: String
    let onChoose: (String) -> Void

    @State private var currentPath: String = ""
    @State private var folder: RemoteFolder?
    @State private var isLoading = false
    @State private var errorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("打开远端项目 · \(info.host)", systemImage: "folder.badge.gearshape")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(MacTheme.textTertiary)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                Button {
                    browse(info.home)
                } label: {
                    Image(systemName: "house")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("主目录")

                Button {
                    guard let cwd = folder?.cwd, cwd != "/" else { return }
                    let parent = (cwd as NSString).deletingLastPathComponent
                    browse(parent.isEmpty ? "/" : parent)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(folder == nil || folder?.cwd == "/")
                .help("上一级")

                TextField("输入远端绝对路径", text: $currentPath)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))
                    .onSubmit {
                        if currentPath.hasPrefix("/") { browse(currentPath) }
                    }

                Button("前往") {
                    browse(currentPath)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading || !currentPath.hasPrefix("/"))
            }

            Group {
                if isLoading {
                    ProgressView("正在读取目录…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(MacTheme.dangerRed)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let folders = folder?.folders, !folders.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(folders, id: \.self) { name in
                                Button {
                                    let base = folder?.cwd == "/" ? "" : (folder?.cwd ?? "")
                                    browse("\(base)/\(name)")
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "folder.fill")
                                            .foregroundStyle(Color.accentColor)
                                        Text(name)
                                            .font(.system(size: 13))
                                            .lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10))
                                            .foregroundStyle(MacTheme.textTertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .contentShape(Rectangle())
                                    .macHover(cornerRadius: 7)
                                    .pointingHandCursor()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    Text("没有可见子目录")
                        .font(.system(size: 12.5))
                        .foregroundStyle(MacTheme.textTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 280)
            .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("选择当前目录") {
                    if let cwd = folder?.cwd {
                        onChoose(cwd)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(folder == nil || folder?.cwd != currentPath || !errorMessage.isEmpty || isLoading)
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear {
            currentPath = startPath
            browse(startPath)
        }
    }

    private func browse(_ path: String) {
        currentPath = path
        isLoading = true
        errorMessage = ""
        Task {
            do {
                let res = try await model.browseRemoteFolders(host: info.host, path: path)
                folder = res
                currentPath = res.cwd
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}
