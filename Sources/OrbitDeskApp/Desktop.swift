import SwiftUI
import OrbitDeskCore

extension AppModel {
    func mode(_ kind: AgentKind) -> AvailabilityMode {
        availability[kind] ?? .automatic
    }
    func allows(_ kind: AgentKind, host: String) -> Bool {
        if host.isEmpty { return mode(kind).allows(detected: detected.contains(kind)) }
        return mode(kind) != .disabled && (connections[host]?.supports(kind) ?? true)
    }
    func profiles(host: String) -> [AgentProfile] {
        agentProfiles.filter { p in
            if let kind = p.builtInAgentKind { return allows(kind, host: host) }
            return p.isEnabled
        }
    }
    var chatProfiles: [AgentProfile] {
        profiles(host: "").filter { $0.isBuiltIn || $0.protocolKind == .openAICompatible }
    }
    var desktopTargets: [AgentTarget] {
        unifiedTargetsForCurrentAgent.flatMap { env in
            AgentKind.allCases.filter { allows($0, host: env.host) }.map { AgentTarget(agent: $0, host: env.host) }
        }
    }
    func detectAgents() {
        detected = Set(AgentKind.allCases.filter { mode($0) != .disabled && SSHConfig.resolveLocalCLI($0) != nil })
    }
    func changeMode(_ kind: AgentKind, _ value: AvailabilityMode) {
        if value == .disabled {
            let alert = NSAlert()
            alert.messageText = "禁用 \(kind.displayName)？"
            alert.informativeText = "将隐藏该助手的会话并停止新的对话与额度查询，历史记录保留。已开始的操作及独立后台定时任务仍会运行。如需暂停，请在「定时任务」中操作。"
            alert.addButton(withTitle: "禁用")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        sidebarFilter = nil
        availability[kind] = value
        UserDefaults.standard.set(value.rawValue, forKey: "availability." + kind.rawValue)
        detectAgents()
        reconcileDesktop()
        for t in desktopTargets where t.agent == kind { Task { await loadThreads(for: t) } }
    }
    func reconcileDesktop(initial: Bool = false) {
        if !initial, let directID, chatProfiles.contains(where: { $0.id == directID }) { return }
        if !initial, directID == nil, allows(target.agent, host: target.host) { return }
        let preferred = UserDefaults.standard.string(forKey: "desktop.preferred")
        let profile = chatProfiles.first { $0.id == preferred } ?? chatProfiles.first
        directID = profile?.isBuiltIn == false ? profile?.id : nil
        if let k = profile?.builtInAgentKind { target = AgentTarget(agent: k) }
        else if let t = desktopTargets.first { target = t }
    }
    func chooseProfile(_ p: AgentProfile) {
        sidebarFilter = nil
        if let k = p.builtInAgentKind {
            let host = directID == nil && allows(k, host: target.host) ? target.host : ""
            switchTarget(AgentTarget(agent: k, host: host))
        } else if p.protocolKind == .openAICompatible {
            directID = p.id
            direct.select(p.id)
            remember(p.id)
        }
    }
    func remember(_ id: String) {
        if UserDefaults.standard.object(forKey: "desktop.remember") as? Bool ?? true {
            UserDefaults.standard.set(id, forKey: "desktop.preferred")
        }
    }
    var noChat: Bool { directID == nil && !allows(target.agent, host: target.host) }
    var visibleTargets: [AgentTarget] {
        desktopTargets.filter { sidebarFilter == nil || sidebarFilter == $0.agent.profileID }
    }
    var treeRoots: [AgentTarget] {
        var seen = Set<String>()
        return visibleTargets.filter { seen.insert($0.host).inserted }
    }
}

struct ProviderMenu: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let options = model.chatProfiles + model.profiles(host: model.target.host).filter { p in
            p.isBuiltIn && !model.chatProfiles.contains { $0.id == p.id }
        }
        if options.count > 1 {
            Menu {
                ForEach(options) { p in
                    Button(p.name) { model.chooseProfile(p) }
                }
            } label: {
                Text(model.directID.flatMap { model.agentProfile(for: $0)?.name } ?? model.target.agent.displayName)
                    .lineLimit(1)
            }
            .fixedSize().controlSize(.small).help("切换助手，保留各自会话和草稿")
        }
    }
}

struct DesktopHeader: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = false
    var body: some View {
        HStack(spacing: 6) {
            let local = model.desktopTargets.filter { !$0.isRemote }
            if !local.isEmpty {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        ForEach(local) { t in
                            Text((t.agent == .codex ? "● Codex" : "● AGY") + SidebarQuota.summary(t.agent)).foregroundStyle(t.agent == .codex ? Color.blue : .purple)
                        }
                        if local.count == 1 { Text("额度") }
                    }.font(.caption)
                }.buttonStyle(.plain)
            }
            Spacer()
            Menu {
                Button("全部助手") { model.sidebarFilter = nil }
                ForEach(model.agentProfiles.filter { p in
                    model.chatProfiles.contains { $0.id == p.id } || model.desktopTargets.contains { $0.agent.profileID == p.id }
                }) { p in
                    Button(p.name) { model.sidebarFilter = p.id }
                }
                if model.desktopTargets.contains(where: { $0.agent == .agy }) {
                    Divider()
                    Picker("AGY 数据源", selection: Binding(get: { model.preferences.agyDataSource }, set: { model.setAgyDataSource($0) })) {
                        ForEach(AgyDataSource.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                SettingsLink { Text("智能体管理…") }
            } label: { Text(model.sidebarFilter.flatMap { model.agentProfile(for: $0)?.name } ?? "全部") }
                .fixedSize().controlSize(.small)
            Button {
                for t in model.desktopTargets { Task { await model.loadThreads(for: t, force: true) } }
            } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("刷新会话列表")
        }
        if expanded {
            ForEach(model.desktopTargets.filter { !$0.isRemote }) { t in
                SidebarQuota(agent: t.agent, visible: model.activeMode == .agent && model.showSidebar)
            }
        }
    }
}

struct DirectRows: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ForEach(model.chatProfiles.filter { !$0.isBuiltIn && (model.sidebarFilter == nil || model.sidebarFilter == $0.id) }) { p in
            HStack {
                Text(p.name).font(.caption.bold())
                Spacer()
                Button { model.chooseProfile(p); model.direct.select(p.id, fresh: true) } label: {
                    Image(systemName: "plus")
                }.buttonStyle(.plain).help("新建 API 对话")
            }.padding(.horizontal, 12).padding(.top, 8)
            ForEach(model.direct.threads.filter { $0.profile == p.id && (model.sidebarQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(model.sidebarQuery) || ($0.project ?? "").localizedCaseInsensitiveContains(model.sidebarQuery)) }) { item in
                Button {
                    model.chooseProfile(p)
                    model.direct.selected[p.id] = item.id
                } label: {
                    Text((item.project.map { $0 + " · " } ?? "") + item.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(7)
                        .background(model.directID == p.id && model.direct.selected[p.id] == item.id ? MacTheme.selectedFill : .clear, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).padding(.horizontal, 8)
            }
        }
    }
}
