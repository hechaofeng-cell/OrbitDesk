import AppKit
import OrbitDeskCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("desktop.preferred") private var preferred = ""
    @AppStorage("desktop.remember") private var remember = true
    @State private var editingProfile: AgentProfile?

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("通用", systemImage: "gearshape")
                }

            pluginsTab
                .tabItem {
                    Label("智能体与插件", systemImage: "puzzlepiece.extension")
                }

            cliTab
                .tabItem {
                    Label("CLI 与环境", systemImage: "terminal")
                }
        }
        .frame(width: 550, height: 400)
        .sheet(item: $editingProfile) { profile in
            AgentProfileEditorSheet(initial: profile) { saved in
                model.saveAgentProfile(saved)
                editingProfile = nil
            } onCancel: {
                editingProfile = nil
            }
        }
    }

    private var generalTab: some View {
        Form {
            Picker("外观", selection: Binding(
                get: { model.preferences.appearance },
                set: { mode in model.updatePreferences { $0.appearance = mode } }
            )) {
                ForEach(AppPreferences.AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Toggle("关闭窗口后保持在菜单栏与程序坞后台运行", isOn: Binding(
                get: { model.preferences.keepRunningInBackground },
                set: { keep in model.updatePreferences { $0.keepRunningInBackground = keep } }
            ))

            VStack(alignment: .leading, spacing: 3) {
                Toggle("启动时自动连接上次的远程 SSH 主机", isOn: Binding(
                    get: { model.preferences.autoConnectSSHOnLaunch },
                    set: { enabled in model.updatePreferences { $0.autoConnectSSHOnLaunch = enabled } }
                ))
                if !model.preferences.savedSSHHosts.isEmpty {
                    Text("已记住：\(model.preferences.savedSSHHosts.joined(separator: "、"))（断开连接后自动移出）")
                        .font(.system(size: 11))
                        .foregroundStyle(MacTheme.textTertiary)
                        .padding(.leading, 20)
                }
            }

            LabeledContent("系统权限") {
                Button("打开文件与文件夹设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("打开完全磁盘访问权限") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Text("由 macOS 授权。使用笔记和待办只需允许数据目录访问。完全磁盘访问会扩大应用及其工具可读取的范围。")
                .font(.caption).foregroundStyle(.secondary)

            LabeledContent("本地数据目录") {
                HStack(spacing: 6) {
                    Text(model.preferences.workspaceDirectory.abbreviatedHomePath)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(MacTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.preferences.workspaceDirectory)
                    Button("更改…") {
                        model.chooseWorkspaceDirectory()
                    }
                    .controlSize(.small)
                    Button("访达") {
                        let url = URL(fileURLWithPath: model.preferences.workspaceDirectory)
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .controlSize(.small)
                }
            }

            LabeledContent("备份与索引") {
                HStack(spacing: 8) {
                    Text(!model.workbenchReady ? "首次打开笔记或待办时加载" : "\(model.notes.count) 篇笔记 · \(model.todos.count) 条待办")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.textTertiary)
                    Spacer()
                    Button("重新索引") {
                        model.reloadWorkbenchData()
                    }
                    .controlSize(.small)
                    Button("导出 ZIP 备份…") {
                        model.exportWorkspaceZipBackup()
                    }
                    .controlSize(.small)
                }
            }

            LabeledContent("本地网络权限") {
                Button("前往「系统设置」检查…") {
                    model.openLocalNetworkSettings()
                }
                .controlSize(.small)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private var pluginsTab: some View {
        Form {
            Section("普通对话") {
                Picker("默认助手", selection: $preferred) {
                    Text("自动选择").tag("")
                    ForEach(model.chatProfiles) { Text($0.name).tag($0.id) }
                }
                Toggle("记住上次选择的助手", isOn: $remember)
                Button("重新检测本机助手") { model.detectAgents(); model.reconcileDesktop() }
            }
            Section("内置智能体") {
                ForEach(model.agentProfiles.filter(\.isBuiltIn)) { p in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(MacTheme.accentColor(hex: p.accentColorHex))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(p.name)
                                    .font(.system(size: 13, weight: .semibold))
                                Text("@\(p.mentionHandle)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(MacTheme.textTertiary)
                            }
                            Text(p.roleHint)
                                .font(.system(size: 11))
                                .foregroundStyle(MacTheme.textSecondary)
                        }
                        Spacer()
                        if let k = p.builtInAgentKind {
                            Text(model.detected.contains(k) ? "已检测到" : "未检测到").font(.caption).foregroundStyle(.secondary)
                            Picker(p.name, selection: Binding(get: { model.mode(k) }, set: { model.changeMode(k, $0) })) {
                                ForEach(AvailabilityMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.labelsHidden().frame(width: 86)
                        }
                    }
                }
            }

            Section("外部接口 · 兼容 API 可独立对话，ACP / CLI 可参与协作") {
                let custom = model.agentProfiles.filter { !$0.isBuiltIn }
                if custom.isEmpty {
                    Text("暂未添加外部智能体。可通过下方模板接入 Ollama、OpenAI 兼容 API、任意 ACP 协议或命令行 CLI 智能体。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.textTertiary)
                } else {
                    ForEach(custom) { p in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(MacTheme.accentColor(hex: p.accentColorHex))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(p.name)
                                        .font(.system(size: 13, weight: .medium))
                                    Text("@\(p.mentionHandle)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(MacTheme.textTertiary)
                                    Text(p.protocolKind.shortBadge)
                                        .font(.system(size: 10))
                                        .foregroundStyle(MacTheme.textSecondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(MacTheme.subtleFill, in: Capsule())
                                    if p.supportsRemoteSSH {
                                        Text("SSH")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(MacTheme.connectedGreen)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(MacTheme.connectedGreen.opacity(0.12), in: Capsule())
                                    }
                                }
                                Text(p.protocolKind == .openAICompatible ? "\(p.modelName) · \(p.baseURL)" : p.executable)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(MacTheme.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { p.isEnabled },
                                set: { enabled in
                                    var updated = p
                                    updated.isEnabled = enabled
                                    model.saveAgentProfile(updated)
                                }
                            ))
                            .labelsHidden()
                            .controlSize(.small)

                            Button("编辑") {
                                editingProfile = p
                            }
                            .controlSize(.small)

                            Button(role: .destructive) {
                                model.deleteAgentProfile(p.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .controlSize(.small)
                        }
                    }
                }

                HStack(spacing: 6) {
                    Menu {
                        Button("Ollama 本地模型 (HTTP)") {
                            editingProfile = AgentProfile.ollamaTemplate()
                        }
                        Button("OpenAI 兼容 API（DeepSeek / OpenRouter / 网关）") {
                            editingProfile = AgentProfile.openAIAPITemplate()
                        }
                        Divider()
                        Button("通用 ACP 协议 CLI") {
                            editingProfile = AgentProfile.genericACPTemplate()
                        }
                        Button("通用命令行 CLI（支持 {{prompt}} 或 stdin）") {
                            editingProfile = AgentProfile.commandCLITemplate()
                        }
                    } label: {
                        Label("接入新智能体…", systemImage: "plus")
                    }
                    .controlSize(.small)

                    Spacer()
                    Text("配置保存于 plugins.json，密钥保存于系统钥匙串")
                        .font(.system(size: 10))
                        .foregroundStyle(MacTheme.textTertiary)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private var cliTab: some View {
        Form {
            Section("本机 Agent CLI") {
                cliRow(agent: .codex)
                cliRow(agent: .agy)
            }

            Section("会话列表缓存（秒开加速）") {
                LabeledContent("已缓存摘要") {
                    HStack(spacing: 8) {
                        Text("\(model.threadCache.totalCachedThreads()) 条（\(model.threadCache.entryCount()) 组视图）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textSecondary)
                        Spacer()
                        Button("清空缓存") {
                            model.clearThreadCache()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("SSH 配置") {
                LabeledContent("已识别的主机别名") {
                    Text("\(model.configuredHosts.count) 个（来自 ~/.ssh/config）")
                        .foregroundStyle(MacTheme.textSecondary)
                }
                LabeledContent("活跃 SSH 连接") {
                    Text("\(model.connections.count) / 8")
                        .foregroundStyle(MacTheme.textSecondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private func cliRow(agent: AgentKind) -> some View {
        let path = SSHConfig.resolveLocalCLI(agent)
        return LabeledContent(agent.displayName) {
            if let path {
                HStack(spacing: 6) {
                    Circle().fill(MacTheme.connectedGreen).frame(width: 7, height: 7)
                    Text(path)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(MacTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                HStack(spacing: 6) {
                    Circle().fill(MacTheme.textTertiary).frame(width: 7, height: 7)
                    Text("未在 PATH 中找到 \(agent.cliName)")
                        .font(.system(size: 12))
                        .foregroundStyle(MacTheme.textTertiary)
                }
            }
        }
    }
}

private struct AgentProfileEditorSheet: View {
    @State private var draft: AgentProfile
    @State private var testing = false
    @State private var testResult = ""
    @State private var argumentsText: String
    let onSave: (AgentProfile) -> Void
    let onCancel: () -> Void

    private let colorChoices = ["#059669", "#D97706", "#0891B2", "#DB2777", "#4F46E5", "#DC2626"]

    init(initial: AgentProfile, onSave: @escaping (AgentProfile) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: initial)
        _argumentsText = State(initialValue: initial.arguments.joined(separator: " "))
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("配置外部智能体接口", systemImage: "puzzlepiece.extension")
                    .font(.system(size: 15.5, weight: .semibold))
                Spacer()
            }

            Form {
                TextField("显示名称", text: $draft.name)
                TextField("@点名标识（不含空格）", text: $draft.mentionHandle)
                TextField("协作角色提示（可选）", text: $draft.roleHint)

                Picker("接入协议", selection: $draft.protocolKind) {
                    ForEach(AgentProtocolKind.customCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                LabeledContent("徽章颜色") {
                    HStack(spacing: 8) {
                        ForEach(colorChoices, id: \.self) { hex in
                            Circle()
                                .fill(MacTheme.accentColor(hex: hex))
                                .frame(width: 18, height: 18)
                                .overlay(
                                    Circle().stroke(Color.primary, lineWidth: draft.accentColorHex == hex ? 2 : 0)
                                )
                                .onTapGesture { draft.accentColorHex = hex }
                                .pointingHandCursor()
                        }
                    }
                }

                if draft.protocolKind == .openAICompatible {
                    TextField("Base URL", text: $draft.baseURL, prompt: Text("http://localhost:11434/v1"))
                    TextField("模型名称", text: $draft.modelName, prompt: Text("qwen2.5-coder:14b"))
                    TextField("API Key 环境变量（推荐）", text: $draft.apiKeyEnvVar, prompt: Text("OPENAI_API_KEY（本地 Ollama 可留空）"))
                    SecureField("API Key（存入系统钥匙串）", text: $draft.apiKeyDirect)
                    if draft.credentialID != nil {
                        Button("移除已保存的密钥") { draft.credentialID = nil }
                        Text("更换服务地址时需重新输入密钥。").font(.caption)
                    }
                } else {
                    Text("仅限可信插件单独使用完全访问。建议使用 stdin，命令行参数可能被其他进程看到。").font(.caption)
                    TextField("可执行文件路径或命令名", text: $draft.executable, prompt: Text("/usr/local/bin/my-agent"))
                    TextField("启动参数（空格分隔）", text: $argumentsText, prompt: Text(draft.protocolKind == .genericACP ? "acp --stdio" : "-p {{prompt}}"))
                    Toggle("允许在远端 SSH 主机执行（需远端已安装该命令）", isOn: $draft.supportsRemoteSSH)
                    if draft.protocolKind == .commandCLI {
                        Text("参数中包含 {{prompt}} 会替换提示词，不包含时则通过 stdin 传入；{{cwd}} 会替换为项目路径。")
                            .font(.system(size: 11))
                            .foregroundStyle(MacTheme.textTertiary)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                if draft.protocolKind == .openAICompatible {
                    Text(testResult).font(.caption).lineLimit(2)
                    Button(testing ? "测试中…" : "测试连接") {
                        let p = draft
                        testing = true
                        Task {
                            defer { testing = false }
                            do {
                                let result = try await AgentProviderRegistry.shared.runTurn(
                                    ProviderTurnRequest(profile: p, cwd: "", prompt: "Reply only OK"),
                                    onEvent: { _ in }, onConfirm: { _ in false })
                                testResult = result.fullText.isEmpty ? "未返回文本" : "连接成功"
                            } catch { testResult = "连接失败，请检查地址、模型和凭据" }
                        }
                    }.disabled(testing).help("向当前地址发送一次简短测试请求，可能产生费用")
                }
                Button("取消") { onCancel() }
                Button("保存智能体") {
                    var final = draft
                    final.arguments = argumentsText
                        .split(whereSeparator: \.isWhitespace)
                        .map(String.init)
                    onSave(final)
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 500, height: 470)
    }
}
