// SPDX-FileCopyrightText: 2026 hechaofeng-cell
// SPDX-License-Identifier: Zlib

import AppKit
import EventKit
import OrbitDeskCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Task { @MainActor in
            AppModel.shared.applyAppearance()
            AppModel.shared.bootstrap()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let canQuit = MainActor.assumeIsolated {
            let ok = AppModel.shared.confirmDiscardBeforeQuit()
            if ok {
                AppModel.shared.shutdownAll()
            }
            return ok
        }
        return canQuit ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated {
            !AppModel.shared.preferences.keepRunningInBackground
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
                break
            }
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }
}

@main
struct OrbitDeskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup("OrbitDesk", id: "main") {
            MainWorkspaceView()
                .environment(model)
                .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in model.reminders.schedule() }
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

                Button("导出工作区 ZIP 备份…") {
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
                    for tgt in model.unifiedTargetsForCurrentAgent {
                        Task { await model.loadThreads(for: tgt, more: false, force: true) }
                    }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("切换到 Codex") {
                    model.activeMode = .agent
                    model.switchTarget(AgentTarget(agent: .codex, host: model.target.host))
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("切换到 Antigravity") {
                    model.activeMode = .agent
                    model.switchTarget(AgentTarget(agent: .agy, host: model.target.host))
                }
                .keyboardShortcut("2", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra("OrbitDesk", systemImage: "sparkles") {
            Button("打开 OrbitDesk") {
                NSApp.activate(ignoringOtherApps: true)
                if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    win.makeKeyAndOrderFront(nil)
                }
            }

            Button("新建对话") {
                NSApp.activate(ignoringOtherApps: true)
                model.activeMode = .agent
                model.startNewChat()
            }

            Button("新建多智能体协作室") {
                NSApp.activate(ignoringOtherApps: true)
                _ = model.createCollabRoom()
            }

            Button("新建知识笔记") {
                NSApp.activate(ignoringOtherApps: true)
                _ = model.createNewNote()
            }

            Button("查看待办清单（未完成 \(model.todos.filter { !$0.completed }.count)）") {
                NSApp.activate(ignoringOtherApps: true)
                model.activeMode = .todos
            }

            Button("导出工作区 ZIP 备份…") {
                NSApp.activate(ignoringOtherApps: true)
                model.exportWorkspaceZipBackup()
            }

            Button("管理远程 SSH…") {
                NSApp.activate(ignoringOtherApps: true)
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
