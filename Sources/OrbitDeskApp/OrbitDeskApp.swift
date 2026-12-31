// SPDX-FileCopyrightText: 2026 hechaofeng-cell
// SPDX-License-Identifier: Zlib

import AppKit
import EventKit
import ServiceManagement
import OrbitDeskCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppModel.shared.applyAppearance()
        Task { @MainActor in
            AppModel.shared.bootstrap()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            AppModel.shared.flushTodoEdits()
            guard AppModel.shared.confirmDiscardBeforeQuit() else { return .terminateCancel }
            Task { @MainActor in
                await AppModel.shared.shutdownAll()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated {
            !AppModel.shared.preferences.keepRunningInBackground
        }
    }

    // Retain the scene action, not the window or its view hierarchy.
    var mainWindowAction: OpenWindowAction?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let mainWindowAction else { return true }
        showWorkspace(mainWindowAction)
        return false
    }
}

private let workspaceID = "main"

@MainActor
private func showWorkspace(_ openWindow: OpenWindowAction) {
    openWindow(id: workspaceID)
    NSApp.activate(ignoringOtherApps: true)
}

@main
enum OrbitDeskMain {
    @MainActor static func main() {
        guard CommandLine.arguments.dropFirst().first == "--refresh-scheduler" else {
            OrbitDeskApp.main()
            return
        }
        // An updated helper has a different code hash. Never enable a disabled service.
        let agent = SMAppService.agent(plistName: "com.orbitdesk.macagent.scheduler.plist")
        guard agent.status == .enabled else {
            print("Scheduler registration unchanged (status \(agent.status.rawValue))")
            exit(2)
        }
        do {
            try agent.unregister()
            try agent.register()
            print("Scheduler registration status \(agent.status.rawValue)")
            exit(agent.status == .enabled ? 0 : 3)
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}

struct OrbitDeskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("OrbitDesk", id: workspaceID) {
            MainWorkspaceView()
                .environment(model)
                .onAppear { delegate.mainWindowAction = openWindow }
                .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in model.reminders.storeChanged() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.reminders.schedule() }
                .frame(minWidth: 960, minHeight: 620)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 OrbitDesk") { OrbitDeskAbout.show() }
            }
            CommandGroup(replacing: .newItem) {
                Button("新建对话") {
                    model.activeMode = .agent
                    model.startNewChat()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("新建多智能体协作室") {
                    _ = model.createCollabRoom()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])

                Button("新建知识笔记") {
                    _ = model.createNewNote()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("打开项目文件夹…") {
                    model.activeMode = .agent
                    model.chooseLocalProject()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("连接远程 SSH…") {
                    model.refreshConfiguredHosts()
                    model.showRemoteSheet = true
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("保存当前文档") {
                    model.saveTriggerCount += 1
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!model.activeInspectorChat.inspectorOpen && model.activeMode != .notes)

                Button("导出笔记、图片和待办 ZIP 备份…") {
                    model.exportWorkspaceZipBackup()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("关闭当前文档标签") {
                    if let tab = model.activeInspectorChat.activeTab {
                        model.closeTab(tab)
                    }
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(model.activeInspectorChat.activeTab == nil)
            }

            CommandMenu("工作区") {
                Button("显示主窗口") { showWorkspace(openWindow) }
                Divider()
                Button("全局命令面板…") {
                    withAnimation(.snappy(duration: 0.16)) {
                        model.showCommandPalette.toggle()
                    }
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Agent 对话") {
                    model.activeMode = .agent
                }
                .keyboardShortcut("1", modifiers: .option)

                Button("多智能体协作") {
                    model.activeMode = .collab
                }
                .keyboardShortcut("2", modifiers: .option)

                Button("知识笔记") {
                    model.activeMode = .notes
                }
                .keyboardShortcut("3", modifiers: .option)

                Button("待办清单") {
                    model.activeMode = .todos
                }
                .keyboardShortcut("4", modifiers: .option)

                Divider()

                Button("切换侧边栏") {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.showSidebar.toggle()
                    }
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button("显示 / 隐藏项目文件") {
                    if model.activeMode != .agent && model.activeMode != .collab {
                        model.activeMode = .agent
                    }
                    withAnimation(.snappy(duration: 0.2)) {
                        model.toggleInspector()
                    }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Divider()

                Button("刷新会话列表") {
                    for tgt in model.desktopTargets {
                        Task { await model.loadThreads(for: tgt, more: false, force: true) }
                    }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("切换到 Codex") {
                    model.activeMode = .agent
                    model.switchTarget(AgentTarget(agent: .codex, host: model.target.host))
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(!model.allows(.codex, host: model.target.host))

                Button("切换到 Antigravity") {
                    model.activeMode = .agent
                    model.switchTarget(AgentTarget(agent: .agy, host: model.target.host))
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(!model.allows(.agy, host: model.target.host))
            }
        }

        Window("定时任务", id: "scheduled-jobs") {
            ScheduledJobsView()
        }
        .defaultSize(width: 840, height: 560)

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra("OrbitDesk", systemImage: "sparkles") {
            Button("打开 OrbitDesk") { showWorkspace(openWindow) }
            Button("定时任务…") {
                openWindow(id: "scheduled-jobs")
                NSApp.activate(ignoringOtherApps: true)
            }

            Button("新建对话") {
                showWorkspace(openWindow)
                model.activeMode = .agent
                model.startNewChat()
            }

            Button("新建多智能体协作室") {
                showWorkspace(openWindow)
                _ = model.createCollabRoom()
            }

            Button("新建知识笔记") {
                showWorkspace(openWindow)
                _ = model.createNewNote()
            }

            Button(!model.workbenchReady ? "查看待办清单" : "查看待办清单（未完成 \(model.todos.filter { !$0.completed }.count)）") {
                showWorkspace(openWindow)
                model.activeMode = .todos
            }

            Button("导出笔记、图片和待办 ZIP 备份…") {
                showWorkspace(openWindow)
                model.exportWorkspaceZipBackup()
            }

            Button("管理远程 SSH…") {
                showWorkspace(openWindow)
                model.refreshConfiguredHosts()
                model.showRemoteSheet = true
            }

            SettingsLink {
                Text("打开设置…")
            }
            .keyboardShortcut(",", modifiers: .command)

            if !model.connections.isEmpty {
                Divider()
                ForEach(Array(model.connections.values).sorted(by: { $0.host < $1.host })) { info in
                    Text("● \(info.host)")
                }
            }

            Divider()

            Button("完全退出 OrbitDesk") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}

@MainActor
private enum OrbitDeskAbout {
    static func show() {
        let info = Bundle.main.infoDictionary ?? [:]
        let revision = info["OrbitDeskSourceRevision"] as? String ?? "unknown"
        let date = info["OrbitDeskBuiltAtUTC"] as? String ?? "未记录"
        let root = "https://github.com/hechaofeng-cell/OrbitDesk"
        let credits = NSMutableAttributedString(string: "原作者  hechaofeng-cell\n源码版本  \(revision)\n构建时间  \(date)\n\n")
        func link(_ title: String, _ url: URL?) {
            guard let url else { return }
            credits.append(NSAttributedString(string: title, attributes: [.link: url]))
            credits.append(NSAttributedString(string: "    "))
        }
        link("官方仓库", URL(string: root))
        link("验证构建来源", URL(string: root + "/blob/main/PROVENANCE.md"))
        link("许可证", Bundle.main.url(forResource: "LICENSE", withExtension: nil) ?? URL(string: root + "/blob/main/LICENSE"))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        credits.addAttributes([.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor,
                               .paragraphStyle: paragraph], range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "OrbitDesk"])
    }
}
