import OrbitDeskCore
import ServiceManagement
import SwiftUI

struct ScheduledJobsView: View {
    @Environment(\.openWindow) private var openWindow
    @State private var reply: String?
    private let scheduler = JobScheduler()
    private let service = SMAppService.agent(plistName: "com.orbitdesk.macagent.scheduler.plist")
    @State private var report: JobScheduler.Report?
    @State private var selection: String?
    @State private var pending: JobEntry?
    @State private var busy = false
    @State private var revision = UUID()
    @State private var errorText = ""
    @State private var status = SMAppService.Status.notRegistered

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color.accentColor)
                Text("后台调度").font(.headline)
                if status == .enabled {
                    Text("已开启").foregroundStyle(.green)
                    if let date = report?.lastCheck {
                        if Date().timeIntervalSince(date) > 180 && !(report?.entries.contains(where: { $0.runs.first?.finished == nil && !$0.runs.isEmpty }) ?? false) {
                            Text("后台检查超时，请关闭再开启调度").foregroundStyle(.orange)
                        } else {
                            Text("上次检查 " + stamp(date)).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text(status == .requiresApproval ? "等待系统批准" : "未开启").foregroundStyle(.secondary)
                }
                Spacer()
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }.help("刷新任务")
                if status == .requiresApproval {
                    Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                } else {
                    Button(status == .enabled ? "关闭后台调度" : "开启后台调度") {
                        Task {
                            do {
                                if status == .enabled { try await service.unregister() }
                                else { try service.register() }
                                refresh()
                            } catch { errorText = error.localizedDescription }
                        }
                    }
                }
            }
            .padding(14)
            if !errorText.isEmpty {
                Text(errorText).foregroundStyle(.orange).padding(.bottom, 6)
            }
            ForEach(report?.notices ?? [], id: \.self) { Text($0).foregroundStyle(.orange) }
            Divider()
            HSplitView {
                List(selection: $selection) {
                    ForEach(report?.entries ?? []) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.job.name).fontWeight(.medium).lineLimit(2)
                            Text(entry.job.kind + " · " + owner(entry)).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 5).tag(entry.id)
                    }
                    ForEach((report?.missing.keys.sorted() ?? []), id: \.self) { id in
                        Label("来源不可用 · " + id, systemImage: "exclamationmark.triangle").tag(id)
                    }
                }
                .listStyle(.sidebar)
                .frame(minWidth: 205, idealWidth: 250, maxWidth: 340)
                ScrollView {
                    if let entry = report?.entries.first(where: { $0.id == selection }) {
                        detail(entry)
                    } else if let selection, let runs = report?.missing[selection] {
                        VStack(alignment: .leading) {
                            Text("未找到来源，已停止执行").font(.headline)
                            forgetButton(selection)
                            history(runs)
                        }.padding()
                    } else {
                        ContentUnavailableView("未发现定时任务", systemImage: "calendar.badge.clock",
                            description: Text("识别本机 Codex 和 Antigravity 的定时任务。"))
                    }
                }.frame(minWidth: 460, maxWidth: .infinity)
            }
            Divider()
            Text("仅执行已接管的任务。登录后每分钟检查，退出 OrbitDesk 仍可运行。暂停不终止已开始的执行。")
                .font(.caption).foregroundStyle(.secondary).padding(10)
        }
        .frame(minWidth: 730, minHeight: 460)
        .sheet(isPresented: Binding(get: { reply != nil }, set: { if !$0 { reply = nil } })) {
            VStack(alignment: .leading, spacing: 12) {
                Text("本次执行的最终回复").font(.headline)
                ScrollView {
                    RichMarkdownView(markdown: reply ?? "") { path in
                        if path.hasPrefix("/") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("关闭") { reply = nil }.keyboardShortcut(.cancelAction)
            }.padding(20).frame(width: 560, height: 360)
        }
        .disabled(busy)
        .task {
            while !Task.isCancelled {
                refresh()
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
            }
        }
        .alert(pending?.owned == true ? "解除接管？" : "交给 OrbitDesk 执行？",
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { entry in
            Button("取消", role: .cancel) {}
            Button(entry.owned ? "解除接管" : "确认接管") { refresh(entry.job, entry.owned ? .release : .adopt) }
        } message: { entry in
            if entry.job.id.hasPrefix("agy:") {
                Text(entry.owned ? "将恢复原 sidecar.json，请在 Antigravity 核对启用状态。" :
                    "请先在 Antigravity 停用该任务并退出原程序。将原 sidecar.json 改名备份，用本机 agy 沙盒在独立目录执行，不继承原权限。将消耗账户额度。")
            } else {
                Text(entry.owned ? "将停止 OrbitDesk 调度。原任务保持现状，可在 Codex 中自行恢复。" :
                    "将在下次计划时间以本机 Codex CLI 执行，可修改工作区文件并消耗账户额度。心跳任务会续接原会话。请确认任务内容和登录账户。")
            }
        }
    }

    private func forgetButton(_ id: String) -> some View {
        Button("移除调度记录…") {
            let alert = NSAlert()
            alert.messageText = "停止接管并移除此任务的执行记录？"
            alert.informativeText = "不会修改原任务或恢复备份。如需恢复原计划，请在来源应用中操作。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "移除记录")
            if alert.runModal() == .alertSecondButtonReturn { refresh(forgetting: id) }
        }
    }

    private func owner(_ entry: JobEntry) -> String {
        if entry.owned {
            if entry.warning != nil { return "接管异常" }
            return entry.paused ? "OrbitDesk 已暂停" : status == .enabled ? "OrbitDesk 调度" : "等待开启后台"
        }
        if entry.job.id.hasPrefix("agy:") { return entry.job.sourcePaused ? "原配置已备份" : "原软件管理" }
        return entry.job.sourcePaused ? "原软件已暂停" : "原软件调度"
    }

    private func stamp(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .standard) }

    private func detail(_ entry: JobEntry) -> some View {
        let job = entry.job
        return VStack(alignment: .leading, spacing: 14) {
            Text(job.name).font(.title2.bold())
            LabeledContent("调度方", value: owner(entry))
            LabeledContent("下次计划", value: entry.next.map(stamp) ?? "—")
            Text(job.rule).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            Text(job.cwd).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            DisclosureGroup("任务内容") { Text(job.prompt).textSelection(.enabled).padding(.vertical, 6) }
            if let warning = entry.warning { Text(warning).foregroundStyle(.orange) }
            if entry.owned {
                if job.id.hasPrefix("codex:") {
                    JobPermissionsView(entry: entry) { action in refresh(job, action) }
                        .id(job.id)
                        .disabled(entry.warning != nil)
                }
                Toggle("唤醒后补跑一次（仅最近 24 小时）", isOn: Binding(
                    get: { entry.catchUp }, set: { refresh(job, .catchUp($0)) }))
                HStack {
                    Button(entry.paused ? "恢复" : "暂停") { refresh(job, entry.paused ? .resume : .pause) }
                        .disabled(entry.warning != nil)
                    Button("解除接管…") { pending = entry }
                    if entry.warning != nil { forgetButton(entry.id) }
                }
            } else if entry.warning == nil {
                if !job.sourcePaused && job.id.hasPrefix("codex:") {
                    Text("请先在 Codex 中暂停此任务，再刷新接管，避免两边重复执行。").foregroundStyle(.secondary)
                } else {
                    Button("接管任务…") { pending = entry }.buttonStyle(.borderedProminent)
                        .disabled(status != .enabled)
                    if status != .enabled { Text("请先开启后台调度。").font(.caption) }
                }
            }
            Divider()
            history(entry.runs, job: job)
        }.padding(20).id(entry.id)
    }

    @ViewBuilder private func history(_ runs: [JobRun], job: ScheduledJob? = nil) -> some View {
        Text("OrbitDesk 执行记录").font(.headline)
        if runs.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
        ForEach(runs) { run in
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent(stamp(run.started), value: run.displayResult)
                if let job, let id = run.threadID ?? job.threadID, run.finished != nil,
                   !run.result.contains("跳过") {
                    HStack {
                        Button("查看本次回复") {
                            Task {
                                do {
                                    if job.id.hasPrefix("agy:") {
                                        reply = try await AppModel.shared.scheduledAgyReply(id: id, cwd: job.cwd)
                                    } else {
                                        reply = try await Task.detached(priority: .userInitiated) {
                                            try JobScheduler.reply(for: run, threadID: id)
                                        }.value
                                    }
                                } catch { errorText = error.localizedDescription }
                            }
                        }
                        Button(job.id.hasPrefix("agy:") ? "查看 Antigravity 会话" : "打开原会话") {
                            let model = AppModel.shared
                            model.activeMode = .agent
                            let kind: AgentKind = job.id.hasPrefix("agy:") ? .agy : .codex
                            guard model.allows(kind, host: "") else { errorText = "请先启用 " + kind.displayName; return }
                            model.switchTarget(AgentTarget(agent: kind))
                            let thread = model.currentWorkspace.threads.first(where: { $0.id == id })
                                ?? ThreadSummary(id: id, title: job.name, cwd: job.cwd, updatedMs: 0, sourceDataDir: job.id.hasPrefix("agy:") ? .cli : nil)
                            model.openThread(thread, reload: true)
                            openWindow(id: "main")
                        }
                    }.controlSize(.small)
                }
                Text("计划 " + stamp(run.scheduled) + (run.finished.map { " · 结束 " + stamp($0) } ?? ""))
                    .foregroundStyle(.secondary).font(.caption)
            }
        }
    }

    private func refresh(_ job: ScheduledJob? = nil, _ change: JobScheduler.Change? = nil, forgetting: String? = nil) {
        guard !busy else { return }
        let ticket = UUID()
        revision = ticket
        busy = change != nil || forgetting != nil
        status = service.status
        Task {
            defer { if revision == ticket { busy = false } }
            do {
                let result = try await Task.detached(priority: .utility) { [scheduler] in
                    if let forgetting { try scheduler.forgetUnavailable(forgetting) }
                    if let job, let change { try scheduler.change(job, change) }
                    return try scheduler.report()
                }.value
                guard revision == ticket else { return }
                report = result
                if selection == nil { selection = result.entries.first?.id }
                if busy { errorText = "" }
            } catch { if revision == ticket { errorText = error.localizedDescription } }
        }
    }
}

private struct JobPermissionsView: View {
    let entry: JobEntry
    let change: (JobScheduler.Change) -> Void
    @State private var testing = false
    @State private var message = ""
    @State private var failed = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                LabeledContent("工作目录", value: "允许读写")
                Toggle("允许工作区命令联网", isOn: Binding(
                    get: { entry.network }, set: { change(.network($0)) }))
                if let skill = entry.job.skillName {
                    Toggle("允许技能写入自身目录", isOn: Binding(
                        get: { entry.skillAccess }, set: { change(.skillAccess($0)) }))
                    Text("允许写入 ~/.codex/skills/\(skill)，包括配置和脚本。仅对此任务生效。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("联网后可访问外部网站及上传数据。保留工作区沙盒，无需完全磁盘访问权限。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(testing ? "正在测试…" : "测试授权") {
                        testing = true
                        message = ""
                        Task {
                            defer { testing = false }
                            do {
                                message = try await Task.detached(priority: .utility) { [entry] in
                                    try JobScheduler().checkPermissions(entry)
                                }.value
                                failed = false
                            } catch {
                                message = error.localizedDescription
                                failed = true
                            }
                        }
                    }
                    if !message.isEmpty {
                        Text(message).font(.caption).foregroundStyle(failed ? Color.orange : Color.secondary)
                    }
                }
            }
            .disabled(testing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(5)
        } label: { Label("任务权限", systemImage: "lock.shield") }
        .onChange(of: entry.network) { message = "" }
        .onChange(of: entry.skillAccess) { message = "" }
    }
}
