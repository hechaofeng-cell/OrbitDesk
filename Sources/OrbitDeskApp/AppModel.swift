import AppKit
import OrbitDeskCore
import Foundation
import Observation
import os
import QuickLookUI
import UniformTypeIdentifiers

private let appUILog = Logger(subsystem: "com.orbitdesk.macagent", category: "ui")

enum WorkspaceMode: String, CaseIterable, Identifiable {
    case agent = "对话"
    case collab = "协作"
    case notes = "笔记"
    case todos = "待办"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .agent: "sparkles"
        case .collab: "person.2.wave.2"
        case .notes: "doc.text"
        case .todos: "checklist"
        }
    }
}

enum TodoSmartFilter: String, CaseIterable, Identifiable {
    case today = "今天"
    case active = "进行中"
    case completed = "已完成"
    case all = "全部"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .today: "sun.max"
        case .active: "circle"
        case .completed: "checkmark.circle"
        case .all: "tray.full"
        }
    }
}

@MainActor
@Observable
final class ChatState: Identifiable {
    let id: String
    var threadId: String?
    var cwd: String {
        didSet {
            if oldValue != cwd {
                openTabs = []
                activeTab = nil
            }
        }
    }
    var title: String
    var draft: String = ""
    var pendingAttachments: [PromptAttachment] = []
    var loadingAttachments = 0
    var messages: [ChatMessage] = [] {
        didSet { cachedTurns = nil }
    }
    @ObservationIgnored private var cachedTurns: [ConversationTurnPreview]?
    func applyHistory(_ history: [ChatMessage], outline: [ConversationTurnPreview]) {
        messages = history
        cachedTurns = outline
        hasLoadedHistory = true
    }

    var turns: [ConversationTurnPreview] {
        // Register the dependency on cache hits, too.
        let snapshot = messages
        if let cachedTurns { return cachedTurns }
        let result = ConversationOutlineBuilder.turns(from: snapshot)
        cachedTurns = result
        return result
    }
    var status: String = ""
    var activeRunKey: String?
    var isLoading: Bool = false
    var hasLoadedHistory: Bool = false
    var error: String = ""
    var permissionMode: PermissionMode = .askApproval
    var model: String?
    var overrideModel: String?
    var effort: String?
    var messageLimit: Int = 100
    var sourceDataDir: AgyDataDir?

    // Inspector state per chat
    var inspectorOpen: Bool = false
    var inspectorExpanded: Bool = false
    var showFileTree: Bool = true
    private(set) var panes: [String: DocumentPaneState] = [:]
    var openTabs: [String] = [] {
        didSet {
            panes = panes.filter { openTabs.contains($0.key) }
            for tab in openTabs where panes[tab] == nil { panes[tab] = DocumentPaneState() }
            dirtyTabs.formIntersection(openTabs)
        }
    }
    var activeTab: String?
    var dirtyTabs: Set<String> = []

    init(
        id: String = UUID().uuidString,
        cwd: String,
        title: String = "新对话",
        threadId: String? = nil,
        model: String? = nil,
        sourceDataDir: AgyDataDir? = nil
    ) {
        self.id = id
        self.cwd = cwd
        self.title = title
        self.threadId = threadId
        self.model = model
        self.sourceDataDir = sourceDataDir
    }

    var isBusy: Bool { activeRunKey != nil }
    var hasUnsaved: Bool { !dirtyTabs.isEmpty }
    var folderName: String {
        let trimmed = cwd.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return cwd.isEmpty ? "未选择项目" : "/" }
        return (cwd as NSString).lastPathComponent
    }
}

@MainActor
@Observable
final class TargetWorkspace: Identifiable {
    let target: AgentTarget
    nonisolated var id: String { target.id }

    var threads: [ThreadSummary] = [] {
        didSet { cachedProjects = nil }
    }
    var cursor: String?
    var showArchived: Bool = false
    var filterText: String = ""
    var isLoadingList: Bool = false
    var listError: String = ""
    var listNotice: String = ""
    var lastSyncedAt: Date?
    var expandedProjects: Set<String> = []
    var models: [ModelOption] = []
    var directoryExistsCache: [String: Bool] = [:] {
        didSet { cachedProjects = nil }
    }

    @ObservationIgnored private var cachedProjects: (
        filter: ProjectFilterPreferences, query: String, showAll: Bool, minute: Int,
        result: ProjectFilterResult
    )?

    func projects(filter: ProjectFilterPreferences, showAll: Bool, search: String? = nil) -> ProjectFilterResult {
        let items = threads
        let exists = directoryExistsCache
        let query = search ?? filterText
        let minute = filter.recentDaysLimit > 0 ? Int(Date().timeIntervalSince1970 / 60) : 0
        if let cachedProjects, cachedProjects.filter == filter, cachedProjects.showAll == showAll,
           cachedProjects.query == query, cachedProjects.minute == minute {
            return cachedProjects.result
        }
        let result = ProjectFilterEngine.filterAndGroup(
            threads: items, target: target, filterText: query, preferences: filter,
            directoryExistsCache: exists, showAllOverride: showAll
        )
        cachedProjects = (filter, query, showAll, minute, result)
        return result
    }

    var chats: [String: ChatState] = [:]
    var currentChatId: String

    init(target: AgentTarget, defaultProject: String) {
        self.target = target
        let initial = ChatState(id: "initial", cwd: defaultProject)
        self.chats = [initial.id: initial]
        self.currentChatId = initial.id
    }

    var currentChat: ChatState {
        if let existing = chats[currentChatId] { return existing }
        let fallback = ChatState(cwd: "")
        chats[fallback.id] = fallback
        currentChatId = fallback.id
        return fallback
    }

    func refreshDirectoryExistsCache() {
        guard !target.isRemote else {
            if !directoryExistsCache.isEmpty { directoryExistsCache = [:] }
            return
        }
        let uniqueCwds = Array(Set(threads.map(\.cwd)))
        Task { @MainActor [weak self] in
            let next = await Task.detached(priority: .utility) {
                let fm = FileManager.default
                var next: [String: Bool] = [:]
                next.reserveCapacity(uniqueCwds.count)
                for cwd in uniqueCwds {
                    // Avoid triggering network mounts from arbitrary historical paths.
                    guard cwd.hasPrefix(NSHomeDirectory() + "/"),
                          !cwd.split(separator: "/").contains("..") else { continue }
                    var isDir: ObjCBool = false
                    next[cwd] = !cwd.isEmpty && fm.fileExists(atPath: cwd, isDirectory: &isDir) && isDir.boolValue
                }
                return next
            }.value
            guard let self, self.directoryExistsCache != next else { return }
            self.directoryExistsCache = next
        }
    }

    var missingDirectoryCount: Int {
        guard !target.isRemote else { return 0 }
        guard directoryExistsCache.values.contains(false) else { return 0 }
        let uniqueCwds = Set(threads.map(\.cwd))
        return uniqueCwds.filter { cwd in
            !(directoryExistsCache[cwd] ?? true)
        }.count
    }

    var activeJobs: [ChatState] {
        chats.values.filter { c in
            c.isBusy || c.hasUnsaved || (c.threadId == nil && (!c.draft.isEmpty || !c.messages.isEmpty || !c.openTabs.isEmpty))
        }.sorted { $0.title < $1.title }
    }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var preferences: AppPreferences
    var configuredHosts: [String] = []
    var defaultLocalProject: String

    var target: AgentTarget = AgentTarget(agent: .codex, host: "")
    var workspaces: [AgentTarget: TargetWorkspace] = [:]
    var connections: [String: RemoteInfo] = [:]
    var connectingSSHHosts: Set<String> = []
    var autoConnectErrors: [String: String] = [:]
    var globalError: String = ""

    var showRemoteSheet: Bool = false
    var showRemoteFoldersSheet: Bool = false
    var collabRemoteFolderHost: String? = nil
    var showSidebar: Bool = true
    var showCommandPalette: Bool = false
    var showProjectFilterPopover: Bool = false
    var showAllProjectsOverride: Bool = false {
        didSet {
            guard oldValue != showAllProjectsOverride else { return }
            for (tgt, ws) in workspaces where !tgt.isRemote {
                listSequence[tgt] = UUID().uuidString
                ws.threads = []
                ws.cursor = nil
                ws.lastSyncedAt = nil
                if allows(tgt.agent, host: tgt.host) {
                    Task { await loadThreads(for: tgt, force: true) }
                }
            }
        }
    }
    var activeMode: WorkspaceMode = .agent {
        didSet {
            if (activeMode == .notes || activeMode == .todos), !workbenchReady, !loadingWorkbench {
                reloadWorkbenchData()
            }
        }
    }
    var unsavedNotePath: String?
    var recoveredNoteDrafts: [String: NoteItem] = [:]
    private(set) var workbenchReady = false
    private(set) var loadingWorkbench = false
    private var createAfterLoad: (String, String)?
    private var sends: [String: Task<Void, Never>] = [:]
    private var activeReadTasks: [AgentTarget: (chatId: String, runKey: String, task: Task<Void, Never>)] = [:]
    var roomRuns: [UUID: UUID] = [:]
    var saveTriggerCount: Int = 0

    // Lightweight Native Notes & Todos state (backed by ~/Documents/OrbitDesk)
    let appleNotes = AppleNotesSync()
    var notes: [NoteItem] = []
    var selectedNotePath: String?
    var noteFilterText: String = ""
    var noteSelectedFolder: String?

    let reminders = ReminderSync()
    var todos: [TodoItem] = []
    var selectedTodoId: UUID?
    var todoFilter: TodoSmartFilter = .active
    var todoSearchText: String = ""
    var statusBanner: String = ""

    // Pluggable Agent Profiles & Multi-Agent Collaboration Rooms
    var availability = Dictionary(uniqueKeysWithValues: AgentKind.allCases.map {
        ($0, AvailabilityMode(rawValue: UserDefaults.standard.string(forKey: "availability." + $0.rawValue) ?? "") ?? .automatic)
    })
    var detected = Set<AgentKind>()
    var directID: String?
    let direct = DirectBook()
    let meter = UsageBook()
    var sidebarFilter: String?
    var sidebarQuery = ""
    var showRoomHome = false
    var agentProfiles: [AgentProfile] = []
    var collabRooms: [CollabRoom] = []
    var collabRoomsLoaded: Bool = false
    var selectedCollabRoomId: UUID?
    var collabDrafts: [UUID: String] = [:]
    var collabAttachmentLoads: [UUID: Int] = [:]
    var collabPendingAttachments: [UUID: [PromptAttachment]] = [:]
    var collabInspectorStates: [UUID: ChatState] = [:]
    var collabRunningAgents: [UUID: Set<String>] = [:]
    var collabRunningTasks: [UUID: Task<Void, Never>] = [:]

    let pluginStore = AgentPluginStore()
    let collabStore = CollabRoomStore()

    // Granted project roots per (host, cwd)
    private var grantedRoots = Set<String>()
    private var activeSessions: [String: AgentSession] = [:]
    private var sessionHosts: [String: String] = [:]
    private var listSequence: [AgentTarget: String] = [:]
    private var inFlightListTasks: [String: Task<Void, Never>] = [:]
    private var listOwners: [String: String] = [:]
    private var modelLoadInFlight = Set<AgentTarget>()

    let threadCache = ThreadCacheStore()
    let agentPool = PersistentAgentPool()
    private let historyPool = PersistentAgentPool()
    private(set) var remoteManager: RemoteManager!

    private init() {
        self.preferences = AppPreferences.load()
        self.defaultLocalProject = AppPreferences.defaultProjectsDirectory()
        self.configuredHosts = SSHConfig.configuredHosts()
        self.grantedRoots.insert(rootKey(host: "", cwd: defaultLocalProject))
        self.agentProfiles = pluginStore.allProfiles()
        detectAgents()
        reconcileDesktop(initial: true)
        if let issue = pluginStore.migrationError { globalError = issue }

        let initialTarget = AgentTarget(agent: .codex, host: "")
        self.workspaces[initialTarget] = TargetWorkspace(target: initialTarget, defaultProject: defaultLocalProject)

        self.remoteManager = RemoteManager { [weak self] host, reason in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connections.removeValue(forKey: host)
                self.globalError = "\(host) · \(reason)"
                await self.agentPool.invalidate(host: host)
                await self.historyPool.invalidate(host: host)
            }
        }
        // Local snapshots are display-only until the desktop index confirms membership.
    }

    var currentWorkspace: TargetWorkspace {
        workspace(for: target)
    }

    func workspace(for tgt: AgentTarget) -> TargetWorkspace {
        if let ws = workspaces[tgt] { return ws }
        let ws = TargetWorkspace(target: tgt, defaultProject: tgt.isRemote ? "" : defaultLocalProject)
        workspaces[tgt] = ws
        return ws
    }

    /// Returns all active environments (Local Mac + connected/connecting SSH hosts) for the current agent to render in one unified tree.
    var unifiedTargetsForCurrentAgent: [AgentTarget] {
        var list = [AgentTarget(agent: target.agent, host: "")]
        let activeHosts = Set(connections.keys).union(connectingSSHHosts).sorted()
        for host in activeHosts {
            list.append(AgentTarget(agent: target.agent, host: host))
        }
        if target.isRemote && !activeHosts.contains(target.host) {
            list.append(target)
        }
        return list
    }

    var currentRemoteInfo: RemoteInfo? {
        guard target.isRemote else { return nil }
        return connections[target.host]
    }

    var isCurrentTargetOffline: Bool {
        target.isRemote && currentRemoteInfo == nil
    }

    var totalDirtyFiles: Int {
        let singleDirty = workspaces.values.flatMap(\.chats.values).reduce(0) { $0 + $1.dirtyTabs.count }
        let collabDirty = collabInspectorStates.values.reduce(0) { $0 + $1.dirtyTabs.count }
        return singleDirty + collabDirty
    }

    var dirtyFileSummaries: [String] {
        var list: [String] = []
        for ws in workspaces.values {
            let prefix = ws.target.isRemote ? ws.target.host : "本机"
            for chat in ws.chats.values {
                for tab in chat.dirtyTabs {
                    list.append("\(prefix) · \(tab)")
                }
            }
        }
        for (roomId, chat) in collabInspectorStates {
            let roomTitle = collabRooms.first(where: { $0.id == roomId })?.title ?? "协作室"
            for tab in chat.dirtyTabs {
                list.append("协作 · \(roomTitle) · \(tab)")
            }
        }
        return list
    }

    func bootstrap() {
        let builtAt = (Bundle.main.infoDictionary?["OrbitDeskBuiltAtUTC"] as? String) ?? "dev"
        appUILog.notice("OrbitDesk bootstrap builtAt=\(builtAt, privacy: .public)")
        refreshConfiguredHosts()
        loadCollaborationRooms()
        direct.load()
        meter.load()
        for t in desktopTargets { Task { await loadThreads(for: t) } }
        if AgentKind.allCases.contains(where: { mode($0) != .disabled }) { autoConnectSavedSSHHostsOnLaunch() }
    }

    // MARK: - Local Knowledge Notes, Todos & ZIP Backup

    func reloadWorkbenchData(from destination: String? = nil) {
        guard unsavedNotePath == nil, recoveredNoteDrafts.isEmpty else {
            globalError = "请先保存当前笔记，再切换或重新读取工作区。"
            return
        }
        guard !loadingWorkbench, !appleNotes.isBusy, !reminders.busy else {
            globalError = "正在加载或同步，请稍后重试。"
            return
        }
        flushTodoEdits()
        loadingWorkbench = true
        let dir = destination ?? preferences.workspaceDirectory
        Task { @MainActor [weak self] in
            defer {
                self?.loadingWorkbench = false
                self?.createAfterLoad = nil
            }
            do {
                let ((loadedNotes, folders), loadedTodos) = try await Task.detached(priority: .userInitiated) {
                    let notes = try WorkbenchStorage.loadNoteLibrary(workspacePath: dir)
                    let todos = try WorkbenchStorage.loadTodos(workspacePath: dir)
                    return (notes, todos)
                }.value
                guard let self else { return }
                if self.preferences.workspaceDirectory != dir {
                    self.appleNotes.cancelPending()
                    self.selectedNotePath = nil
                    self.noteSelectedFolder = nil
                    self.selectedTodoId = nil
                    self.updatePreferences { $0.workspaceDirectory = dir }
                }
                self.workbenchReady = true
                self.notes = loadedNotes
                self.diskNoteFolders = folders
                if let folder = self.noteSelectedFolder, !folders.contains(folder) { self.noteSelectedFolder = nil }
                if let sel = self.selectedNotePath, !loadedNotes.contains(where: { $0.relativePath == sel }) {
                    self.selectedNotePath = loadedNotes.first?.relativePath
                } else if self.selectedNotePath == nil {
                    self.selectedNotePath = loadedNotes.first?.relativePath
                }
                self.todos = loadedTodos
                self.loadingWorkbench = false
                self.reminders.attach(self)
                if let sel = self.selectedTodoId, !loadedTodos.contains(where: { $0.id == sel }) {
                    self.selectedTodoId = loadedTodos.first?.id
                }
                if let (title, folder) = self.createAfterLoad {
                    _ = self.createNewNote(title: title, folder: folder)
                }
            } catch {
                self?.globalError = "读取本地数据目录失败：\(error.localizedDescription)"
            }
        }
    }

    var selectedNote: NoteItem? {
        guard let path = selectedNotePath else { return nil }
        return notes.first { $0.relativePath == path }
    }

    private var diskNoteFolders = Set<String>()

    func selectNoteFolder(_ folder: String?) {
        noteSelectedFolder = folder
        if !filteredNotes.contains(where: { $0.relativePath == selectedNotePath }) {
            selectedNotePath = filteredNotes.first?.relativePath
        }
    }

    func createNoteFolder(_ name: String) {
        guard workbenchReady, !loadingWorkbench else { return }
        do {
            let folder = try WorkbenchStorage.createNoteFolder(name, workspacePath: preferences.workspaceDirectory)
            diskNoteFolders.insert(folder)
            noteFilterText = ""
            selectNoteFolder(folder)
        } catch { globalError = "创建文件夹失败：\(error.localizedDescription)" }
    }

    func moveNote(_ note: NoteItem, to folder: String) {
        guard workbenchReady, !loadingWorkbench, !appleNotes.isBusy,
              !appleNotes.hasPendingSave(note.relativePath), unsavedNotePath != note.relativePath,
              recoveredNoteDrafts[note.relativePath] == nil,
              let index = notes.firstIndex(of: note) else {
            globalError = "请先保存笔记并等待同步完成，再移动。"
            return
        }
        do {
            let moved = try WorkbenchStorage.moveNote(note, to: folder, workspacePath: preferences.workspaceDirectory)
            notes[index] = moved
            if selectedNotePath == note.relativePath {
                selectedNotePath = moved.relativePath
                if noteSelectedFolder != nil { noteSelectedFolder = folder.isEmpty ? nil : folder }
            }
        } catch { globalError = "移动笔记失败：\(error.localizedDescription)" }
    }

    var noteFolders: [String] {
        diskNoteFolders.union(notes.map(\.folder).filter { !$0.isEmpty }).sorted()
    }

    var filteredNotes: [NoteItem] {
        let q = noteFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return notes.filter { note in
            if let folder = noteSelectedFolder, note.folder != folder { return false }
            if q.isEmpty { return true }
            return note.title.lowercased().contains(q)
                || note.body.lowercased().contains(q)
                || note.tags.contains { $0.lowercased().contains(q) }
        }
    }

    @discardableResult
    func createNewNote(title: String = "未命名笔记", folder requestedFolder: String? = nil) -> NoteItem? {
        let folder = requestedFolder ?? noteSelectedFolder ?? ""
        guard !loadingWorkbench else { return nil }
        guard workbenchReady else {
            createAfterLoad = (title, folder)
            activeMode = .notes
            return nil
        }
        do {
            let note = try WorkbenchStorage.createNote(title: title, folder: folder, workspacePath: preferences.workspaceDirectory)
            notes.insert(note, at: 0)
            if !note.folder.isEmpty { diskNoteFolders.insert(note.folder) }
            noteFilterText = ""
            if noteSelectedFolder != note.folder { noteSelectedFolder = nil }
            sortNotes()
            selectedNotePath = note.relativePath
            activeMode = .notes
            return note
        } catch {
            globalError = "创建笔记失败：\(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func saveNote(_ note: NoteItem) -> Bool {
        guard !loadingWorkbench, workbenchReady else { return false }
        do {
            let saved = try WorkbenchStorage.saveNote(note, workspacePath: preferences.workspaceDirectory)
            if let idx = notes.firstIndex(where: { $0.relativePath == saved.relativePath }) {
                notes[idx] = saved
            } else {
                notes.insert(saved, at: 0)
            }
            sortNotes()
            if saved.isLinkedToAppleNotes {
                appleNotes.scheduleSyncIfLinked(for: saved, model: self)
            }
            return true
        } catch {
            globalError = "保存笔记失败：\(error.localizedDescription)"
            return false
        }
    }

    /// Saves a note updated by Apple Notes sync without triggering an immediate echo sync loop.
    func persistSyncedNote(_ note: NoteItem) {
        do {
            let saved = try WorkbenchStorage.saveNote(note, workspacePath: preferences.workspaceDirectory, preserveUpdatedAt: true)
            if let idx = notes.firstIndex(where: { $0.relativePath == saved.relativePath }) {
                notes[idx] = saved
            } else {
                notes.insert(saved, at: 0)
            }
            sortNotes()
        } catch {
            globalError = "保存同步笔记失败：\(error.localizedDescription)"
        }
    }

    func createConflictBackupNote(baseTitle: String, folder: String, body: String, tags: [String]) {
        do {
            var copy = try WorkbenchStorage.createNote(title: baseTitle, folder: folder, workspacePath: preferences.workspaceDirectory)
            copy.body = body
            copy.tags = tags
            let saved = try WorkbenchStorage.saveNote(copy, workspacePath: preferences.workspaceDirectory)
            notes.insert(saved, at: 0)
            sortNotes()
        } catch {
            globalError = "保存冲突副本失败：\(error.localizedDescription)"
        }
    }

    func deleteNote(_ note: NoteItem) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除笔记「\(note.title)」？"
        let appleNotice = note.isLinkedToAppleNotes ? "\n\n注意：仅删除 OrbitDesk 本地 Markdown 文件，不会删除 Apple 备忘录中的原稿。" : ""
        alert.informativeText = "将从 \(preferences.workspaceDirectory)/notes/\(note.relativePath) 移除此 Markdown 文件。\(appleNotice)"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            try WorkbenchStorage.deleteNote(relativePath: note.relativePath, workspacePath: preferences.workspaceDirectory)
            recoveredNoteDrafts[note.relativePath] = nil
            notes.removeAll { $0.relativePath == note.relativePath }
            if selectedNotePath == note.relativePath {
                selectedNotePath = notes.first?.relativePath
            }
        } catch {
            globalError = "删除笔记失败：\(error.localizedDescription)"
        }
    }

    func openOrCreateWikiLink(_ targetTitle: String) {
        let cleaned = targetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if let existing = notes.first(where: {
            $0.title.caseInsensitiveCompare(cleaned) == .orderedSame
                || (($0.relativePath as NSString).lastPathComponent as NSString).deletingPathExtension.caseInsensitiveCompare(cleaned) == .orderedSame
        }) {
            selectedNotePath = existing.relativePath
            activeMode = .notes
        } else {
            _ = createNewNote(title: cleaned)
        }
    }

    func backlinks(for note: NoteItem) -> [NoteItem] {
        let baseName = ((note.relativePath as NSString).lastPathComponent as NSString).deletingPathExtension
        return notes.filter { other in
            guard other.relativePath != note.relativePath else { return false }
            return other.wikiLinks.contains {
                $0.caseInsensitiveCompare(note.title) == .orderedSame
                    || $0.caseInsensitiveCompare(baseName) == .orderedSame
            }
        }
    }

    func sendNoteToAgent(_ note: NoteItem) {
        let chat = currentWorkspace.currentChat
        let snippet = "参考笔记「\(note.title)」：\n\n\(note.body)\n\n"
        if let directID {
            let key = direct.selected[directID]?.uuidString ?? directID
            direct.drafts[key, default: ""] += snippet
            activeMode = .agent
            return
        }
        guard !noChat else { globalError = "请先配置对话助手"; return }
        let combined = chat.draft + (chat.draft.isEmpty ? "" : "\n") + snippet
        chat.draft = String(combined.prefix(32_000))

        // Also attach any local images referenced in the note so remote/local agents can see them directly!
        let imageRefs = WorkbenchStorage.extractReferencedImagePaths(from: note.body)
        var urls = [URL]()
        for ref in imageRefs.prefix(6) {
            if let imgURL = WorkbenchStorage.resolveNoteImageURL(
                ref,
                workspacePath: preferences.workspaceDirectory,
                noteRelativePath: note.relativePath
            ) { urls.append(imgURL) }
        }
        if !urls.isEmpty { attachFilesToCurrentChat(urls) }
        activeMode = .agent
    }

    func revealNoteInFinder(_ note: NoteItem) {
        let full = ((preferences.workspaceDirectory as NSString).appendingPathComponent("notes") as NSString)
            .appendingPathComponent(note.relativePath)
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: full)])
    }

    private func sortNotes() {
        notes.sort {
            if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    // MARK: - Todos

    var filteredTodos: [TodoItem] {
        let q = todoSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched = todos.filter { item in
            switch todoFilter {
            case .today:
                guard !item.completed && (item.isDueToday || item.isOverdue) else { return false }
            case .active:
                guard !item.completed else { return false }
            case .completed:
                guard item.completed else { return false }
            case .all:
                break
            }
            if q.isEmpty { return true }
            return item.title.lowercased().contains(q)
                || item.notes.lowercased().contains(q)
                || item.projectTag.lowercased().contains(q)
        }
        return matched.sorted { a, b in
            if a.completed != b.completed { return !a.completed && b.completed }
            let prioOrder: [TodoPriority: Int] = [.high: 0, .medium: 1, .low: 2]
            if prioOrder[a.priority] != prioOrder[b.priority] {
                return (prioOrder[a.priority] ?? 1) < (prioOrder[b.priority] ?? 1)
            }
            return a.updatedAt > b.updatedAt
        }
    }

    var todoCompletionRate: Double {
        guard !todos.isEmpty else { return 0 }
        let total = todos.reduce(0.0) { $0 + $1.progress }
        return total / Double(todos.count)
    }

    @discardableResult
    func addTodo(title: String, priority: TodoPriority = .medium, dueDate: Date? = nil, projectTag: String = "") -> TodoItem? {
        guard workbenchReady, !loadingWorkbench else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let item = TodoItem(title: trimmed, priority: priority, dueDate: dueDate, projectTag: projectTag)
        todos.insert(item, at: 0)
        selectedTodoId = item.id
        persistTodos()
        return item
    }

    func toggleTodo(_ id: UUID) {
        guard let idx = todos.firstIndex(where: { $0.id == id }) else { return }
        todos[idx].completed.toggle()
        todos[idx].updatedAt = Date()
        persistTodos()
    }

    func updateTodo(_ item: TodoItem) {
        guard let idx = todos.firstIndex(where: { $0.id == item.id }) else { return }
        var next = item
        next.updatedAt = Date()
        todos[idx] = next
        pendingTodoSave?.cancel()
        pendingTodoSave = Task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            persistTodos()
        }
    }

    func deleteTodo(_ id: UUID) {
        todos.removeAll { $0.id == id }
        if selectedTodoId == id {
            selectedTodoId = filteredTodos.first?.id
        }
        persistTodos()
    }

    func addSubtask(to todoId: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = todos.firstIndex(where: { $0.id == todoId }) else { return }
        todos[idx].subtasks.append(TodoSubtask(title: trimmed))
        todos[idx].updatedAt = Date()
        persistTodos()
    }

    func toggleSubtask(todoId: UUID, subtaskId: UUID) {
        guard let idx = todos.firstIndex(where: { $0.id == todoId }),
              let sIdx = todos[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        todos[idx].subtasks[sIdx].completed.toggle()
        let allDone = !todos[idx].subtasks.isEmpty && todos[idx].subtasks.allSatisfy(\.completed)
        if allDone { todos[idx].completed = true }
        todos[idx].updatedAt = Date()
        persistTodos()
    }

    func deleteSubtask(todoId: UUID, subtaskId: UUID) {
        guard let idx = todos.firstIndex(where: { $0.id == todoId }) else { return }
        todos[idx].subtasks.removeAll { $0.id == subtaskId }
        todos[idx].updatedAt = Date()
        persistTodos()
    }

    private var pendingTodoSave: Task<Void, Never>?

    func flushTodoEdits() {
        if pendingTodoSave != nil { persistTodos() }
    }

    private func persistTodos() {
        pendingTodoSave?.cancel()
        pendingTodoSave = nil
        do {
            try WorkbenchStorage.saveTodos(todos, workspacePath: preferences.workspaceDirectory)
            reminders.schedule()
        } catch {
            globalError = "保存待办失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Workspace Directory & Native ZIP Backup

    func chooseWorkspaceDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选取本地数据目录（笔记、待办与备份源）"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: preferences.workspaceDirectory)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reloadWorkbenchData(from: url.path)
    }

    func exportWorkspaceZipBackup() {
        flushTodoEdits()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let stamp = formatter.string(from: Date())

        let panel = NSSavePanel()
        panel.title = "导出笔记、图片和待办 ZIP 备份"
        panel.nameFieldStringValue = "OrbitDesk备份-\(stamp).zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let targetURL = panel.url else { return }

        let srcDir = preferences.workspaceDirectory
        Task {
            do {
                let stats = try await WorkbenchStorage.exportBackupZip(workspacePath: srcDir, destinationZipPath: targetURL.path)
                let sizeKB = ByteCountFormatter.string(fromByteCount: stats.sizeBytes, countStyle: .file)
                let alert = NSAlert()
                alert.alertStyle = .informational
                alert.messageText = "ZIP 备份导出完成"
                alert.informativeText = "已打包 \(stats.fileCount) 个文件（\(sizeKB)），保存至：\n\(stats.zipPath)\n\n注：备份包含本地知识笔记与待办数据，不包含 CLI 对话历史。"
                alert.addButton(withTitle: "在访达中显示")
                alert.addButton(withTitle: "好")
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: stats.zipPath)])
                }
            } catch {
                globalError = "导出 ZIP 备份失败：\(error.localizedDescription)"
            }
        }
    }

    func refreshConfiguredHosts() {
        configuredHosts = SSHConfig.configuredHosts()
    }

    func updatePreferences(_ mutate: (inout AppPreferences) -> Void) {
        let appearance = preferences.appearance
        mutate(&preferences)
        preferences.save()
        if preferences.appearance != appearance { applyAppearance() }
    }

    func applyAppearance() {
        switch preferences.appearance {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func setAgyDataSource(_ source: AgyDataSource) {
        guard preferences.agyDataSource != source else { return }
        updatePreferences { $0.agyDataSource = source }
        let agyTargets = desktopTargets.filter { $0.agent == .agy }
        for tgt in agyTargets {
            let ws = workspace(for: tgt)
            ws.listError = ""
            if hydrateWorkspaceFromCache(for: tgt, replaceExisting: true) == nil {
                ws.threads = []
                ws.cursor = nil
                ws.lastSyncedAt = nil
            }
            Task { await loadThreads(for: tgt, more: false, force: false) }
        }
    }

    func clearThreadCache() {
        threadCache.clearAll()
        for ws in workspaces.values {
            ws.lastSyncedAt = nil
        }
        statusBanner = "已清空本地会话缓存"
    }

    // MARK: - Sidebar Project Filtering, Pinning & Hiding

    func projectFilterResult(for envTarget: AgentTarget) -> ProjectFilterResult {
        workspace(for: envTarget).projects(filter: preferences.projectFilter, showAll: showAllProjectsOverride, search: sidebarQuery)
    }

    func updateProjectFilter(_ mutate: (inout ProjectFilterPreferences) -> Void) {
        updatePreferences { mutate(&$0.projectFilter) }
    }

    func isProjectPinned(host: String, cwd: String) -> Bool {
        let key = ProjectFilterEngine.projectKey(host: host, cwd: cwd)
        return preferences.projectFilter.pinnedProjects.contains(key)
    }

    func togglePinProject(host: String, cwd: String) {
        let key = ProjectFilterEngine.projectKey(host: host, cwd: cwd)
        let label = ProjectFilterEngine.displayLabel(forKey: key)
        var nowPinned = false
        updateProjectFilter { filter in
            if let idx = filter.pinnedProjects.firstIndex(of: key) {
                filter.pinnedProjects.remove(at: idx)
                nowPinned = false
            } else {
                filter.pinnedProjects.append(key)
                filter.hiddenProjects.removeAll { $0 == key }
                nowPinned = true
            }
        }
        statusBanner = nowPinned ? "已置顶项目「\(label)」" : "已取消置顶「\(label)」"
    }

    func hideProject(host: String, cwd: String) {
        let key = ProjectFilterEngine.projectKey(host: host, cwd: cwd)
        let label = ProjectFilterEngine.displayLabel(forKey: key)
        updateProjectFilter { filter in
            filter.pinnedProjects.removeAll { $0 == key }
            if !filter.hiddenProjects.contains(key) {
                filter.hiddenProjects.append(key)
            }
        }
        statusBanner = "已隐藏项目「\(label)」（历史未删除，可在筛选菜单恢复）"
    }

    func unhideProject(host: String, cwd: String) {
        let key = ProjectFilterEngine.projectKey(host: host, cwd: cwd)
        unhideProject(key: key)
    }

    func unhideProject(key: String) {
        let label = ProjectFilterEngine.displayLabel(forKey: key)
        updateProjectFilter { filter in
            filter.hiddenProjects.removeAll { $0 == key }
        }
        statusBanner = "已恢复显示「\(label)」"
    }

    func hideParentDirectory(host: String, parentDir: String) {
        let key = ProjectFilterEngine.projectKey(host: host, cwd: parentDir)
        let label = ProjectFilterEngine.displayLabel(forKey: key)
        updateProjectFilter { filter in
            if !filter.ignoredPrefixes.contains(key) {
                filter.ignoredPrefixes.append(key)
            }
        }
        statusBanner = "已隐藏「\(label)」下的全部目录（可在筛选菜单恢复）"
    }

    func removeIgnoredPrefix(key: String) {
        let label = ProjectFilterEngine.displayLabel(forKey: key)
        updateProjectFilter { filter in
            filter.ignoredPrefixes.removeAll { $0 == key }
        }
        statusBanner = "已取消忽略目录「\(label)」"
    }

    func chooseIgnoredLocalPrefix() {
        let panel = NSOpenPanel()
        panel.title = "选择要忽略的本机目录"
        panel.message = "选中后，该目录及其所有子文件夹都会从侧边栏隐藏（不会删除历史记录）"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            hideParentDirectory(host: "", parentDir: url.path)
        }
    }

    func clearHiddenProjectRules() {
        updateProjectFilter { filter in
            filter.hiddenProjects = []
            filter.ignoredPrefixes = []
        }
        statusBanner = "已恢复全部隐藏项目与忽略目录"
    }

    func resetProjectFiltersToDefault() {
        updateProjectFilter { filter in
            filter.hideTempAndScratch = true
            filter.hideMissingDirectories = true
            filter.onlyPinned = false
            filter.hideSingleThreadProjects = false
            filter.recentDaysLimit = 0
            filter.hiddenProjects = []
            filter.ignoredPrefixes = []
        }
        showAllProjectsOverride = false
        statusBanner = "已恢复默认项目筛选"
    }

    func effectiveAgySource(for tgt: AgentTarget) -> AgyDataSource {
        guard tgt.agent == .agy else { return .all }
        if tgt.isRemote {
            if connections[tgt.host]?.agyHasDesktop == true {
                return preferences.agyDataSource
            }
            return .cli
        }
        return preferences.agyDataSource
    }

    func defaultAgyWriteDir(for host: String = "") -> AgyDataDir {
        if !host.isEmpty && connections[host]?.agyHasDesktop != true {
            return .cli
        }
        switch preferences.agyDataSource {
        case .desktop: return .desktop
        case .cli, .all: return .cli
        }
    }

    private func cacheKey(for tgt: AgentTarget, archived: Bool) -> ThreadCacheKey {
        ThreadCacheKey(
            host: tgt.host,
            agent: tgt.agent,
            agySource: effectiveAgySource(for: tgt),
            archived: archived
        )
    }

    @discardableResult
    private func hydrateWorkspaceFromCache(for tgt: AgentTarget, replaceExisting: Bool = false) -> CachedWorkspaceSnapshot? {
        let ws = workspace(for: tgt)
        guard tgt.isRemote || !showAllProjectsOverride else { return nil }
        let key = cacheKey(for: tgt, archived: ws.showArchived)
        guard let snap = threadCache.snapshot(for: key), tgt.isRemote || snap.isFresh(ttl: 86400) else { return nil }
        if replaceExisting || ws.threads.isEmpty {
            ws.threads = snap.threads
            ws.cursor = snap.cursor
            ws.lastSyncedAt = snap.updatedAt
            if ws.models.isEmpty && !snap.models.isEmpty {
                ws.models = snap.models
            }
            guard tgt.isRemote else { return snap }
            for cwd in Set(snap.threads.map(\.cwd)) where !cwd.isEmpty {
                grantRoot(host: tgt.host, cwd: cwd)
            }
            ws.refreshDirectoryExistsCache()
        }
        return snap
    }

    func switchTarget(_ next: AgentTarget) {
        appUILog.notice("switchTarget from=\(self.target.id, privacy: .public) to=\(next.id, privacy: .public)")
        guard allows(next.agent, host: next.host) else { return }
        directID = nil
        remember(next.agent.profileID)
        guard target != next else { if currentWorkspace.models.isEmpty { loadModelsIfNeeded(for: next) }; return }
        let agentChanged = target.agent != next.agent
        target = next
        if workspaces[next] == nil {
            workspaces[next] = TargetWorkspace(target: next, defaultProject: next.isRemote ? "" : defaultLocalProject)
        }
        let targetsToWarm: [AgentTarget] = agentChanged ? unifiedTargetsForCurrentAgent : [next]
        for tgt in targetsToWarm {
            let ws = workspace(for: tgt)
            if ws.threads.isEmpty {
                _ = hydrateWorkspaceFromCache(for: tgt)
            }
            if !tgt.isRemote || connections[tgt.host] != nil {
                Task { await loadThreads(for: tgt, more: false, force: false) }
            }
        }
    }

    func startNewChat(in cwd: String? = nil) {
        if let directID, cwd == nil { direct.select(directID, fresh: true); return }
        guard !noChat else { return }
        let ws = currentWorkspace
        let resolvedCwd = cwd ?? ws.currentChat.cwd
        if resolvedCwd.isEmpty {
            if target.isRemote {
                if currentRemoteInfo == nil {
                    showRemoteSheet = true
                } else {
                    showRemoteFoldersSheet = true
                }
            } else {
                chooseLocalProject()
            }
            return
        }
        if ws.showArchived {
            ws.showArchived = false
            ws.threads = []
            ws.cursor = nil
            Task { await loadThreads(for: target, more: false, archived: false) }
        }
        grantRoot(host: target.host, cwd: resolvedCwd)
        let chat = ChatState(cwd: resolvedCwd)
        ws.chats[chat.id] = chat
        ws.currentChatId = chat.id
    }

    func chooseLocalProject() {
        if let directID { direct.newProject(directID); return }
        guard !noChat else { globalError = "请先选择支持项目操作的助手"; return }
        if target.isRemote {
            if currentRemoteInfo == nil {
                showRemoteSheet = true
            } else {
                showRemoteFoldersSheet = true
            }
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选取项目文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let path = url.path
            let key = ProjectFilterEngine.projectKey(host: "", cwd: path)
            if preferences.projectFilter.hiddenProjects.contains(key) {
                updateProjectFilter { $0.hiddenProjects.removeAll { $0 == key } }
            }
            grantRoot(host: "", cwd: path)
            startNewChat(in: path)
        }
    }

    func handleDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if !target.isRemote && urls.count == 1, let first = urls.first {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue {
                grantRoot(host: "", cwd: first.path)
                startNewChat(in: first.path)
                return
            }
        }
        attachFilesToCurrentChat(urls)
    }

    // MARK: - In-Memory File & Image Attachments (Zero Remote Disk Writes)

    func attachFilesToCurrentChat(_ urls: [URL]) {
        let chat = currentWorkspace.currentChat
        chat.loadingAttachments += 1
        Task {
            defer { chat.loadingAttachments -= 1 }
            var added = 0
            var lastError = ""
            for url in urls {
                do {
                    let att = try await Task.detached(priority: .userInitiated) {
                        try PromptAttachmentLoader.load(from: url)
                    }.value
                    chat.pendingAttachments.append(att)
                    added += 1
                } catch {
                    lastError = error.localizedDescription
                }
            }
            if added > 0 {
                statusBanner = "已添加 \(added) 个附件（不写入远端磁盘）"
            }
            if !lastError.isEmpty {
                globalError = lastError
            }
        }
    }

    func attachImageToCurrentChat(_ image: NSImage) {
        do {
            let idx = currentWorkspace.currentChat.pendingAttachments.filter { $0.kind == .image }.count + 1
            let att = try PromptAttachmentLoader.loadFromImage(image, suggestedName: "剪贴板图片-\(idx).png")
            currentWorkspace.currentChat.pendingAttachments.append(att)
            statusBanner = "已粘贴图片附件（\(att.detailLabel)）"
        } catch {
            globalError = error.localizedDescription
        }
    }

    func removeAttachmentFromCurrentChat(_ id: UUID) {
        currentWorkspace.currentChat.pendingAttachments.removeAll { $0.id == id }
    }

    func chooseAttachmentsForCurrentChat() {
        let panel = NSOpenPanel()
        panel.title = "添加附件（仅随消息内联发送，不保存到远端）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            attachFilesToCurrentChat(panel.urls)
        }
    }

    func attachFilesToCollabRoom(_ urls: [URL], roomId: UUID) {
        collabAttachmentLoads[roomId, default: 0] += 1
        Task {
            defer { collabAttachmentLoads[roomId, default: 1] -= 1 }
            var added = 0
            var lastError = ""
            for url in urls {
                do {
                    let att = try await Task.detached(priority: .userInitiated) {
                        try PromptAttachmentLoader.load(from: url)
                    }.value
                    guard collabRooms.contains(where: { $0.id == roomId }) else { return }
                    collabPendingAttachments[roomId, default: []].append(att)
                    added += 1
                } catch {
                    lastError = error.localizedDescription
                }
            }
            if added > 0 {
                statusBanner = "已为协作室添加 \(added) 个附件（不写入远端磁盘）"
            }
            if !lastError.isEmpty {
                globalError = lastError
            }
        }
    }

    func attachImageToCollabRoom(_ image: NSImage, roomId: UUID) {
        do {
            let existingCount = (collabPendingAttachments[roomId] ?? []).filter { $0.kind == .image }.count
            let att = try PromptAttachmentLoader.loadFromImage(image, suggestedName: "剪贴板图片-\(existingCount + 1).png")
            collabPendingAttachments[roomId, default: []].append(att)
            statusBanner = "已粘贴图片附件（\(att.detailLabel)）"
        } catch {
            globalError = error.localizedDescription
        }
    }

    func removeAttachmentFromCollabRoom(_ id: UUID, roomId: UUID) {
        collabPendingAttachments[roomId]?.removeAll { $0.id == id }
    }

    func chooseAttachmentsForCollabRoom(_ roomId: UUID) {
        let panel = NSOpenPanel()
        panel.title = "为协作室添加附件（仅随消息内联发送，不保存到远端）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            attachFilesToCollabRoom(panel.urls, roomId: roomId)
        }
    }

    // MARK: - SSH Connection & Remote Browsing

    func rememberSSHHost(_ host: String) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !preferences.savedSSHHosts.contains(trimmed) {
            updatePreferences {
                $0.savedSSHHosts.append(trimmed)
                $0.hasMigratedSSHAutoConnect = true
            }
        }
    }

    func forgetSSHHost(_ host: String) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if preferences.savedSSHHosts.contains(trimmed) || !preferences.hasMigratedSSHAutoConnect {
            updatePreferences {
                $0.savedSSHHosts.removeAll { $0 == trimmed }
                $0.hasMigratedSSHAutoConnect = true
            }
        }
    }

    func autoConnectSavedSSHHostsOnLaunch() {
        guard preferences.autoConnectSSHOnLaunch else { return }
        // One-time migration: seed remembered SSH hosts from existing remote collaboration rooms
        // so existing remote rooms auto-connect immediately on first launch after upgrade.
        if !preferences.hasMigratedSSHAutoConnect {
            var seeded = preferences.savedSSHHosts
            for room in collabRooms where !room.host.isEmpty && !seeded.contains(room.host) {
                seeded.append(room.host)
            }
            updatePreferences {
                $0.savedSSHHosts = seeded
                $0.hasMigratedSSHAutoConnect = true
            }
        }

        let hosts = preferences.savedSSHHosts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !hosts.isEmpty else { return }
        for host in hosts {
            Task { [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.ensureRemoteConnected(host: host, persistHost: false)
                } catch {
                    // Surface startup errors without stealing focus.
                    self.autoConnectErrors[host] = error.localizedDescription
                }
            }
        }
    }

    /// Ensures the given SSH host is connected (reusing an existing master socket or coalescing an in-flight handshake)
    /// without stealing the user's current active tab or workspace focus.
    @discardableResult
    func ensureRemoteConnected(host: String, persistHost: Bool = false) async throws -> RemoteInfo {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CoreError("未指定远端 SSH 主机。")
        }
        try Task.checkCancellation()
        if let existing = connections[trimmed],
           (try? await remoteManager.socket(for: trimmed)) != nil {
            try Task.checkCancellation()
            if persistHost { rememberSSHHost(trimmed) }
            return existing
        }

        connectingSSHHosts.insert(trimmed)
        defer { connectingSSHHosts.remove(trimmed) }

        let info = try await remoteManager.connect(host: trimmed)
        try Task.checkCancellation()
        connections[trimmed] = info
        autoConnectErrors.removeValue(forKey: trimmed)
        if persistHost {
            rememberSSHHost(trimmed)
        }

        // Pre-hydrate and load threads for the current agent in the background
        let remoteTarget = AgentTarget(agent: target.agent, host: trimmed)
        if workspaces[remoteTarget] == nil {
            workspaces[remoteTarget] = TargetWorkspace(target: remoteTarget, defaultProject: "")
        }
        _ = hydrateWorkspaceFromCache(for: remoteTarget)
        for t in desktopTargets where t.host == trimmed { Task { await loadThreads(for: t) } }
        return info
    }

    func ensureRemoteSocket(for host: String) async throws -> String {
        if let sock = try? await remoteManager.socket(for: host), connections[host] != nil {
            return sock
        }
        _ = try await ensureRemoteConnected(host: host, persistHost: false)
        return try await remoteManager.socket(for: host)
    }

    func connectRemote(host: String) async throws -> RemoteInfo {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        connectingSSHHosts.insert(trimmed)
        defer { connectingSSHHosts.remove(trimmed) }
        let info = try await remoteManager.connect(host: trimmed)
        try Task.checkCancellation()
        connections[trimmed] = info
        autoConnectErrors.removeValue(forKey: trimmed)
        rememberSSHHost(trimmed)
        let preferredAgent: AgentKind = info.supports(target.agent)
            ? target.agent
            : (info.codex ? .codex : (info.agy ? .agy : target.agent))
        showRemoteSheet = false
        globalError = ""
        let nextTarget = AgentTarget(agent: preferredAgent, host: trimmed)
        guard allows(preferredAgent, host: trimmed) else { return info }
        directID = nil
        target = nextTarget
        if workspaces[nextTarget] == nil {
            workspaces[nextTarget] = TargetWorkspace(target: nextTarget, defaultProject: "")
        }
        _ = hydrateWorkspaceFromCache(for: nextTarget)
        for t in desktopTargets where t.host == trimmed { Task { await loadThreads(for: t) } }
        return info
    }

    func disconnectRemote(host: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "断开 \(host) 的远程连接？"
        alert.informativeText = "这将停止该主机上正在进行的请求，并取消下次启动时自动重连该主机。"
        alert.addButton(withTitle: "断开连接")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        for room in collabRooms where room.host == host && isCollabRoomBusy(room.id) { stopCollabRoom(room.id) }
        forgetSSHHost(host)
        for (key, sessionHost) in sessionHosts where sessionHost == host {
            sends[key]?.cancel()
            activeSessions[key]?.close(reason: "已取消")
        }
        Task {
            await agentPool.invalidate(host: host)
            await historyPool.invalidate(host: host)
            await remoteManager.disconnect(host: host)
        }
        connections.removeValue(forKey: host)
        connectingSSHHosts.remove(host)
        showRemoteSheet = false
        if target.host == host {
            target = AgentTarget(agent: target.agent)
            reconcileDesktop()
        }
    }

    func browseRemoteFolders(host: String, path: String) async throws -> RemoteFolder {
        let folder = try await remoteManager.folders(host: host, cwd: path)
        grantRoot(host: host, cwd: folder.cwd)
        return folder
    }

    func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Agent Operations

    func loadThreads(for tgt: AgentTarget, more: Bool = false, archived: Bool? = nil, force: Bool = false) async {
        guard allows(tgt.agent, host: tgt.host) else { return }
        let ws = workspace(for: tgt)
        if tgt.isRemote {
            guard let info = connections[tgt.host] else { return }
            if !info.supports(tgt.agent) {
                ws.listError = "已连接 SSH，远端未找到 \(tgt.agent.cliName)。请检查远端 CLI 安装与 PATH。"
                return
            }
        }

        let useArchived = archived ?? ws.showArchived
        let cKey = cacheKey(for: tgt, archived: useArchived)

        if !more {
            let cached = hydrateWorkspaceFromCache(for: tgt, replaceExisting: ws.threads.isEmpty)
            if tgt.isRemote, !force, let cached, cached.isFresh(ttl: ThreadCacheStore.defaultTTL) {
                if ws.models.isEmpty {
                    loadModelsIfNeeded(for: tgt)
                }
                return
            }
        }

        let localIndex = !tgt.isRemote && !showAllProjectsOverride
        let dedupeKey = "\(cKey.storageKey)|more:\(more)|index:\(localIndex)"
        if let existingTask = inFlightListTasks[dedupeKey] {
            if !force && listOwners[dedupeKey] == listSequence[tgt] {
                await existingTask.value
                return
            }
        }

        let runKey = UUID().uuidString
        listSequence[tgt] = runKey
        ws.isLoadingList = true
        if ws.threads.isEmpty {
            ws.listError = ""
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.listOwners[dedupeKey] == runKey {
                    self.listOwners[dedupeKey] = nil
                    self.inFlightListTasks.removeValue(forKey: dedupeKey)
                }
                if self.listSequence[tgt] == runKey {
                    ws.isLoadingList = false
                }
            }

            do {
                let incoming: [ThreadSummary]
                let nextCursor: String?
                var partialNotice = ""

                var localThreads: [ThreadSummary]? = nil
                if localIndex {
                    let source = self.effectiveAgySource(for: tgt)
                    localThreads = try await Task.detached(priority: .userInitiated) {
                        try LocalSessionIndex.load(agent: tgt.agent, source: source, archived: useArchived)
                    }.value
                }

                if let localThreads {
                    if tgt.agent == .codex && !useArchived && self.allows(.codex, host: "") {
                        let excluded = Set(self.collabRooms.flatMap { $0.agentSessionIds.values })
                        self.meter.importHistory(localThreads.map(\.id).filter { !excluded.contains($0) })
                    }
                    incoming = localThreads
                    nextCursor = nil
                } else if tgt.agent == .agy {
                    let source = self.effectiveAgySource(for: tgt)
                    if source == .all && !more {
                        let (merged, notice) = try await self.loadAllAgySources(for: tgt)
                        incoming = merged
                        nextCursor = nil
                        partialNotice = notice
                    } else {
                        let dataDir = source.dataDirs.first ?? .cli
                        let result = try await self.runPooledAgentRequest(
                            AgentRequest(
                                key: runKey,
                                target: tgt,
                                action: .list(cursor: more ? ws.cursor : nil, archived: false, includeModels: false),
                                agyDataDir: dataDir
                            )
                        )
                        incoming = result.threads ?? []
                        nextCursor = result.cursor
                    }
                } else {
                    let result = try await self.runPooledAgentRequest(
                        AgentRequest(
                            key: runKey,
                            target: tgt,
                            action: .list(cursor: more ? ws.cursor : nil, archived: useArchived, includeModels: false)
                        )
                    )
                    incoming = result.threads ?? []
                    nextCursor = result.cursor
                }

                guard self.listSequence[tgt] == runKey else { return }
                for cwd in Set(incoming.map(\.cwd)) where !cwd.isEmpty {
                    self.grantRoot(host: tgt.host, cwd: cwd)
                }
                if more {
                    var seen = Set(ws.threads.map(\.id))
                    for t in incoming where !seen.contains(t.id) {
                        seen.insert(t.id)
                        ws.threads.append(t)
                    }
                } else {
                    ws.threads = incoming
                }
                ws.cursor = nextCursor
                ws.listError = ""
                ws.listNotice = partialNotice
                ws.lastSyncedAt = Date()
                ws.refreshDirectoryExistsCache()

                let snap = CachedWorkspaceSnapshot(
                    threads: ws.threads,
                    cursor: ws.cursor,
                    models: ws.models,
                    updatedAt: ws.lastSyncedAt ?? Date()
                )
                if tgt.isRemote || (localIndex && localThreads != nil) { self.threadCache.save(snap, for: cKey) }

                if !useArchived && ws.models.isEmpty {
                    self.loadModelsIfNeeded(for: tgt)
                }
            } catch {
                if self.listSequence[tgt] == runKey {
                    ws.listError = error.localizedDescription + (localIndex ? " 可通过筛选菜单临时显示全部项目。" : "")
                }
            }
        }
        listOwners[dedupeKey] = runKey
        inFlightListTasks[dedupeKey] = task
        await task.value
    }

    private func loadAllAgySources(for tgt: AgentTarget) async throws -> ([ThreadSummary], String) {
        async let desktopRes: Result<AgentResult, Error> = {
            do {
                let r = try await self.runPooledAgentRequest(
                    AgentRequest(target: tgt, action: .list(cursor: nil, archived: false, includeModels: false), agyDataDir: .desktop)
                )
                return .success(r)
            } catch {
                return .failure(error)
            }
        }()
        async let cliRes: Result<AgentResult, Error> = {
            do {
                let r = try await self.runPooledAgentRequest(
                    AgentRequest(target: tgt, action: .list(cursor: nil, archived: false, includeModels: false), agyDataDir: .cli)
                )
                return .success(r)
            } catch {
                return .failure(error)
            }
        }()

        let (dResult, cResult) = await (desktopRes, cliRes)
        var byId: [String: ThreadSummary] = [:]
        var errors: [String] = []

        switch dResult {
        case .success(let res):
            for t in res.threads ?? [] {
                byId[t.id] = t
            }
        case .failure(let err):
            errors.append("桌面端：\(err.localizedDescription)")
        }

        switch cResult {
        case .success(let res):
            for t in res.threads ?? [] {
                if let existing = byId[t.id] {
                    if t.updatedMs > existing.updatedMs {
                        byId[t.id] = t
                    }
                } else {
                    byId[t.id] = t
                }
            }
        case .failure(let err):
            errors.append("CLI：\(err.localizedDescription)")
        }

        if errors.count == 2 {
            throw CoreError(errors.first ?? "读取 Antigravity 会话失败")
        }
        let merged = byId.values.sorted { $0.updatedMs > $1.updatedMs }
        // If remote IDE desktop dir (~/.gemini/antigravity) exists but isn't CLI-authorized yet,
        // show a gentle actionable hint so the user knows why newer IDE Remote-SSH sessions aren't listed yet.
        if tgt.isRemote,
           case .failure(let dErr) = dResult,
           dErr.localizedDescription.contains("agy acp --app-data-dir antigravity --login") {
            return (merged, "远端 IDE 会话目录未终端授权，当前仅显示 CLI 记录")
        }
        return (merged, "")
    }

    private func loadModelsIfNeeded(for tgt: AgentTarget) {
        guard target == tgt, directID == nil, allows(tgt.agent, host: tgt.host), !modelLoadInFlight.contains(tgt) else { return }
        if tgt.isRemote && connections[tgt.host] == nil { return }
        modelLoadInFlight.insert(tgt)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.modelLoadInFlight.remove(tgt) }
            do {
                let models: [ModelOption]
                if tgt.agent == .codex {
                    let res = try await self.runPooledAgentRequest(AgentRequest(target: tgt, action: .listModels))
                    models = res.models ?? []
                } else {
                    let sock: String? = tgt.isRemote ? try await self.remoteManager.socket(for: tgt.host) : nil
                    let remoteBin = tgt.isRemote ? self.connections[tgt.host]?.agyPath : nil
                    models = try await AgentSession.listAgyModels(
                        host: tgt.host,
                        socket: sock,
                        remoteBinaryPath: remoteBin
                    )
                }
                if !models.isEmpty {
                    let ws = self.workspace(for: tgt)
                    ws.models = models
                    self.threadCache.mutateSnapshots(host: tgt.host, agent: tgt.agent) { snap in
                        snap.models = models
                    }
                }
            } catch {
                // Model catalog is non-blocking; keep defaults or cached models.
            }
        }
    }

    func openThread(_ thread: ThreadSummary, reload: Bool = false, fork: Bool = false, turn: String? = nil) {
        guard directID == nil, !noChat else { return }
        if isCurrentTargetOffline {
            showRemoteSheet = true
            return
        }
        let ws = currentWorkspace
        let groupCwd = (thread.projectRoot?.isEmpty == false) ? thread.projectRoot! : thread.cwd
        if !groupCwd.isEmpty {
            ws.expandedProjects.insert(groupCwd)
        }
        if !fork, let existing = ws.chats.values.first(where: { $0.threadId == thread.id }) {
            if existing.isBusy || (!reload && existing.error.isEmpty && existing.hasLoadedHistory) {
                ws.currentChatId = existing.id
                return
            }
        }

        let resolvedDataDir = thread.sourceDataDir ?? defaultAgyWriteDir(for: target.host)
        let chat: ChatState
        if !fork, let existing = ws.chats.values.first(where: { $0.threadId == thread.id }) {
            chat = existing
            chat.sourceDataDir = resolvedDataDir
        } else {
            chat = ChatState(
                cwd: thread.cwd,
                title: fork ? "正在创建分支…" : thread.title,
                threadId: fork ? nil : thread.id,
                model: thread.model,
                sourceDataDir: resolvedDataDir
            )
            ws.chats[chat.id] = chat
        }

        let tgt = target
        if !fork, let prev = activeReadTasks[tgt], prev.chatId != chat.id || reload {
            prev.task.cancel()
            // A rapid A → B → A must be able to start A again before cancellation completes.
            if let old = ws.chats[prev.chatId], old.activeRunKey == prev.runKey {
                old.activeRunKey = nil
                old.isLoading = false
                old.status = ""
            }
            activeReadTasks.removeValue(forKey: tgt)
        }

        let runKey = UUID().uuidString
        chat.activeRunKey = runKey
        chat.isLoading = true
        chat.error = ""
        chat.status = fork ? "正在创建分支" : "读取中"
        ws.currentChatId = chat.id

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if fork { self.sends.removeValue(forKey: runKey) }
                if self.activeReadTasks[tgt]?.runKey == runKey {
                    self.activeReadTasks.removeValue(forKey: tgt)
                }
                if chat.activeRunKey == runKey {
                    chat.isLoading = false
                    chat.activeRunKey = nil
                    chat.status = ""
                }
            }
            do {
                let action: AgentAction = fork
                    ? .fork(id: thread.id, cwd: thread.cwd, turn: turn)
                    : .read(id: thread.id, cwd: thread.cwd)
                let res = try await self.runPooledAgentRequest(
                    AgentRequest(key: runKey, target: tgt, action: action, agyDataDir: resolvedDataDir)
                )
                guard !Task.isCancelled, chat.activeRunKey == runKey else { return }
                let (history, outline) = await Task.detached(priority: .userInitiated) {
                    var messages = res.messages ?? []
                    if !tgt.isRemote && tgt.agent == .codex && !fork {
                        ReplyUsage.attachLocalHistory(to: &messages, threadID: thread.id)
                    }
                    return (messages, ConversationOutlineBuilder.turns(from: messages))
                }.value
                guard !Task.isCancelled, chat.activeRunKey == runKey else { return }
                let resolved = res.thread ?? thread
                if !resolved.cwd.isEmpty {
                    self.grantRoot(host: tgt.host, cwd: resolved.cwd)
                }
                if fork {
                    ws.threads.removeAll { $0.id == resolved.id }
                    var forked = resolved
                    forked.parent = thread.id
                    ws.threads.insert(forked, at: 0)
                    ws.refreshDirectoryExistsCache()
                    self.threadCache.mutateSnapshots(host: tgt.host, agent: tgt.agent, archived: false) { snap in
                        snap.threads.removeAll { $0.id == forked.id }
                        snap.threads.insert(forked, at: 0)
                    }
                }
                chat.threadId = resolved.id
                chat.title = resolved.title
                chat.model = resolved.model
                if chat.cwd != resolved.cwd {
                    guard !chat.hasUnsaved else { throw CoreError("请先保存检查器中的编辑，再切换项目。") }
                    chat.cwd = resolved.cwd
                }
                chat.applyHistory(history, outline: outline)
                chat.messageLimit = 100
            } catch is CancellationError {
                if (chat.activeRunKey == nil || chat.activeRunKey == runKey) && ws.currentChatId != chat.id && !chat.hasLoadedHistory && chat.messages.isEmpty && chat.draft.isEmpty && !chat.hasUnsaved {
                    ws.chats.removeValue(forKey: chat.id)
                }
            } catch {
                if !Task.isCancelled, chat.activeRunKey == runKey {
                    chat.error = error.localizedDescription
                }
            }
        }
        if fork {
            sends[runKey] = task
        } else {
            activeReadTasks[tgt] = (chatId: chat.id, runKey: runKey, task: task)
        }
    }

    func sendCurrentMessage() {
        guard directID == nil, !noChat else { return }
        let ws = currentWorkspace
        let chat = ws.currentChat
        let text = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard chat.loadingAttachments == 0 else { statusBanner = "正在读取附件，请稍后发送"; return }
        let attachments = chat.pendingAttachments
        guard (!text.isEmpty || !attachments.isEmpty), !chat.isBusy, !chat.cwd.isEmpty, !ws.showArchived else { return }

        let runKey = UUID().uuidString
        let tgt = target
        let dataDir = chat.sourceDataDir ?? defaultAgyWriteDir(for: tgt.host)
        let displayTitle = !text.isEmpty ? text : (attachments.first?.name ?? "附件对话")
        chat.sourceDataDir = dataDir
        chat.draft = ""
        chat.pendingAttachments = []
        chat.activeRunKey = runKey
        chat.status = isCurrentTargetOffline ? "正在连接 SSH" : "连接中"
        chat.error = ""
        if chat.threadId == nil {
            chat.title = String(displayTitle.prefix(65))
        }
        chat.messages.append(ChatMessage(role: .user, text: text, attachments: attachments.map(\.summary)))
        chat.hasLoadedHistory = true

        sends[runKey] = Task {
            defer { sends.removeValue(forKey: runKey) }
            do {
                let response = try await runAgentRequest(
                    AgentRequest(
                        key: runKey,
                        target: tgt,
                        action: .send(
                            id: chat.threadId,
                            cwd: chat.cwd,
                            message: text,
                            permissionMode: chat.permissionMode,
                            model: chat.overrideModel,
                            effort: chat.effort,
                            attachments: attachments
                        ),
                        agyDataDir: dataDir
                    )
                )
                if chat.activeRunKey == runKey {
                    meter.record(UsageSample(tgt.agent.profileID, usage: response.usage))
                }
                if let usage = response.usage, chat.activeRunKey == runKey,
                   let index = chat.messages.lastIndex(where: { $0.role == .assistant || $0.role == .user }),
                   chat.messages[index].role == .assistant {
                    chat.messages[index].usage = usage
                }
            } catch where Task.isCancelled || error is CancellationError {
                // A stopped turn is already in the transcript.
            } catch {
                chat.error = error.localizedDescription
                if chat.draft.isEmpty {
                    chat.draft = text
                }
                if chat.pendingAttachments.isEmpty && !attachments.isEmpty {
                    chat.pendingAttachments = attachments
                }
            }
            chat.activeRunKey = nil
            chat.status = ""
            if !ws.showArchived {
                await loadThreads(for: tgt, more: false, archived: false, force: true)
            }
        }
    }

    func stopCurrentChat() {
        let chat = currentWorkspace.currentChat
        guard let key = chat.activeRunKey else { return }
        if activeReadTasks[target]?.runKey == key {
            activeReadTasks[target]?.task.cancel()
            activeReadTasks.removeValue(forKey: target)
            chat.isLoading = false
            chat.activeRunKey = nil
            chat.status = ""
            return
        }
        sends[key]?.cancel()
        activeSessions[key]?.close(reason: "已取消")
    }

    // MARK: - Thread Management (Archive, Unarchive, Delete, Rename)

    func archiveThread(_ thread: ThreadSummary, in tgt: AgentTarget) {
        Task {
            do {
                listSequence[tgt] = UUID().uuidString
                _ = try await runPooledAgentRequest(AgentRequest(target: tgt, action: .archive(id: thread.id)))
                let ws = workspace(for: tgt)
                ws.threads.removeAll { $0.id == thread.id }
                ws.refreshDirectoryExistsCache()
                threadCache.mutateSnapshots(host: tgt.host, agent: tgt.agent, archived: false) { snap in
                    snap.threads.removeAll { $0.id == thread.id }
                }
            } catch {
                globalError = "归档失败：\(error.localizedDescription)"
            }
        }
    }

    func unarchiveThread(_ thread: ThreadSummary, in tgt: AgentTarget) {
        Task {
            do {
                listSequence[tgt] = UUID().uuidString
                _ = try await runPooledAgentRequest(AgentRequest(target: tgt, action: .unarchive(id: thread.id)))
                let ws = workspace(for: tgt)
                ws.threads.removeAll { $0.id == thread.id }
                ws.refreshDirectoryExistsCache()
                threadCache.mutateSnapshots(host: tgt.host, agent: tgt.agent, archived: true) { snap in
                    snap.threads.removeAll { $0.id == thread.id }
                }
            } catch {
                globalError = "取消归档失败：\(error.localizedDescription)"
            }
        }
    }

    func deleteThread(_ thread: ThreadSummary, in tgt: AgentTarget, skipConfirm: Bool = false) {
        if !skipConfirm {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "永久删除会话「\(thread.title)」？"
            let hostLabel = tgt.isRemote ? tgt.host : "本机"
            alert.informativeText = "该会话将从 \(hostLabel) 的 \(tgt.agent.displayName) 历史中永久删除，无法恢复。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "永久删除")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        Task {
            listSequence[tgt] = UUID().uuidString
            do {
                if tgt.agent == .codex {
                    _ = try await runPooledAgentRequest(AgentRequest(target: tgt, action: .deleteThread(id: thread.id)))
                } else {
                    let dataDir = thread.sourceDataDir ?? defaultAgyWriteDir(for: tgt.host)
                    let sock: String? = tgt.isRemote ? try await remoteManager.socket(for: tgt.host) : nil
                    let remoteBin = tgt.isRemote ? connections[tgt.host]?.agyPath : nil
                    let outcome = try await AntigravityCleaner.deleteConversations(
                        ids: [thread.id],
                        dataDir: dataDir,
                        host: tgt.host,
                        socket: sock,
                        remoteBinaryPath: remoteBin
                    )
                    if let failReason = outcome.failures[thread.id] {
                        throw CoreError(failReason)
                    }
                }
                let ws = workspace(for: tgt)
                ws.threads.removeAll { $0.id == thread.id }
                ws.refreshDirectoryExistsCache()
                threadCache.mutateSnapshots(host: tgt.host, agent: tgt.agent) { snap in
                    snap.threads.removeAll { $0.id == thread.id }
                }
                if ws.currentChat.threadId == thread.id {
                    let replacement = ChatState(cwd: ws.currentChat.cwd)
                    ws.chats[replacement.id] = replacement
                    ws.currentChatId = replacement.id
                }
            } catch {
                globalError = "删除会话失败：\(error.localizedDescription)"
            }
        }
    }

    func promptRenameThread(_ thread: ThreadSummary, in tgt: AgentTarget) {
        let alert = NSAlert()
        alert.messageText = "重命名会话"
        alert.informativeText = "输入新的会话标题："
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = thread.title
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let nextTitle = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nextTitle.isEmpty, nextTitle != thread.title else { return }

        Task {
            do {
                _ = try await runPooledAgentRequest(AgentRequest(target: tgt, action: .renameThread(id: thread.id, name: nextTitle)))
                let ws = workspace(for: tgt)
                if let idx = ws.threads.firstIndex(where: { $0.id == thread.id }) {
                    ws.threads[idx].title = nextTitle
                }
                for chat in ws.chats.values where chat.threadId == thread.id {
                    chat.title = nextTitle
                }
                threadCache.mutateSnapshots(host: tgt.host, agent: tgt.agent) { snap in
                    for i in snap.threads.indices where snap.threads[i].id == thread.id {
                        snap.threads[i].title = nextTitle
                    }
                }
            } catch {
                globalError = "重命名失败：\(error.localizedDescription)"
            }
        }
    }

    func archiveProjectThreads(cwd: String, in tgt: AgentTarget) {
        let ws = workspace(for: tgt)
        let targets = ws.threads.filter { (($0.projectRoot?.isEmpty == false) ? $0.projectRoot! : $0.cwd) == cwd }
        guard !targets.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "归档该项目的全部 \(targets.count) 条会话？"
        alert.informativeText = "路径：\(cwd)\n归档后仍可在归档列表中找回。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "全部归档")
        guard alert.runModal() == .alertSecondButtonReturn else { return }

        Task {
            listSequence[tgt] = UUID().uuidString
            var archivedIds = Set<String>()
            var failures: [String] = []
            for t in targets {
                do {
                    _ = try await runPooledAgentRequest(AgentRequest(target: tgt, action: .archive(id: t.id)))
                    archivedIds.insert(t.id)
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            if !archivedIds.isEmpty {
                ws.threads.removeAll { archivedIds.contains($0.id) }
                ws.refreshDirectoryExistsCache()
                threadCache.mutateSnapshots(host: tgt.host, agent: tgt.agent, archived: false) { snap in
                    snap.threads.removeAll { archivedIds.contains($0.id) }
                }
            }
            if !failures.isEmpty {
                globalError = "有 \(failures.count) 条会话归档失败：\(failures.first ?? "")"
            }
        }
    }

    func deleteProjectThreads(cwd: String, in tgt: AgentTarget) {
        let ws = workspace(for: tgt)
        let targets = ws.threads.filter { (($0.projectRoot?.isEmpty == false) ? $0.projectRoot! : $0.cwd) == cwd }
        guard !targets.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "永久删除该项目下的 \(targets.count) 条 \(tgt.agent.displayName) 会话记录？"
        alert.informativeText = "原路径：\(cwd)\n此操作只会清理 \(tgt.agent.displayName) 历史会话记录，不会删除磁盘上的代码文件，但会话记录不可恢复。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "永久删除全部记录")
        guard alert.runModal() == .alertSecondButtonReturn else { return }

        Task {
            listSequence[tgt] = UUID().uuidString
            var deletedSet = Set<String>()
            var failures: [String: String] = [:]

            do {
                if tgt.agent == .codex {
                    let res = try await runPooledAgentRequest(
                        AgentRequest(target: tgt, action: .batchDeleteThreads(ids: targets.map(\.id)))
                    )
                    let outcome = res.batchDelete ?? BatchDeleteOutcome()
                    deletedSet.formUnion(outcome.deletedIds)
                    failures.merge(outcome.failures) { _, new in new }
                } else {
                    let sock: String? = tgt.isRemote ? try await remoteManager.socket(for: tgt.host) : nil
                    let remoteBin = tgt.isRemote ? connections[tgt.host]?.agyPath : nil
                    let grouped = Dictionary(grouping: targets) { $0.sourceDataDir ?? defaultAgyWriteDir(for: tgt.host) }
                    for (dataDir, groupThreads) in grouped {
                        let outcome = try await AntigravityCleaner.deleteConversations(
                            ids: groupThreads.map(\.id),
                            dataDir: dataDir,
                            host: tgt.host,
                            socket: sock,
                            remoteBinaryPath: remoteBin
                        )
                        deletedSet.formUnion(outcome.deletedIds)
                        failures.merge(outcome.failures) { _, new in new }
                    }
                }
            } catch {
                globalError = "删除会话失败：\(error.localizedDescription)"
                return
            }

            if !deletedSet.isEmpty {
                ws.threads.removeAll { deletedSet.contains($0.id) }
                ws.refreshDirectoryExistsCache()
                threadCache.mutateSnapshots(host: tgt.host, agent: tgt.agent) { snap in
                    snap.threads.removeAll { deletedSet.contains($0.id) }
                }
                if let activeId = ws.currentChat.threadId, deletedSet.contains(activeId) {
                    let replacement = ChatState(cwd: ws.currentChat.cwd)
                    ws.chats[replacement.id] = replacement
                    ws.currentChatId = replacement.id
                }
            }

            if !failures.isEmpty {
                let firstReason = failures.values.first ?? "未知错误"
                globalError = "有 \(failures.count) 条会话删除失败：\(firstReason)"
            }
        }
    }

    func revealProjectOrAncestor(cwd: String) {
        guard !cwd.isEmpty else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: cwd) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
            return
        }
        // Walk up to nearest existing parent directory so user knows exactly where it used to live
        var probe = (cwd as NSString).deletingLastPathComponent
        while !probe.isEmpty && probe != "/" && !fm.fileExists(atPath: probe) {
            probe = (probe as NSString).deletingLastPathComponent
        }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "该项目目录已不在本机磁盘上"
        alert.informativeText = "原始路径：\n\(cwd)\n\n它只是 Codex 历史会话中的旧记录（位于 ~/.codex），你可以直接右键该项目选择「永久删除全部记录」或「归档」。"
        if fm.fileExists(atPath: probe) {
            alert.addButton(withTitle: "在访达中打开上级目录")
            alert.addButton(withTitle: "拷贝路径")
            alert.addButton(withTitle: "关闭")
            let res = alert.runModal()
            if res == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: probe)])
            } else if res == .alertSecondButtonReturn {
                copyText(cwd)
            }
        } else {
            alert.addButton(withTitle: "拷贝路径")
            alert.addButton(withTitle: "关闭")
            if alert.runModal() == .alertFirstButtonReturn {
                copyText(cwd)
            }
        }
    }

    func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func listDirectoryEntries(host: String, cwd: String, relativePath: String) async throws -> [FileEntry] {
        grantRoot(host: host, cwd: cwd)
        let req = FileRequest(host: host, cwd: cwd, file: relativePath.isEmpty ? "." : relativePath)
        let res = try await previewFile(req)
        return res.entries ?? []
    }

    func scheduledAgyReply(id: String, cwd: String) async throws -> String {
        guard UUID(uuidString: id) != nil else { throw CoreError("无效的会话 ID") }
        let result = try await runPooledAgentRequest(AgentRequest(
            target: AgentTarget(agent: .agy), action: .read(id: id, cwd: cwd), agyDataDir: .cli
        ))
        // Each scheduled invocation creates a new conversation. Exclude later manual turns.
        let messages = result.messages ?? []
        let firstTurn = messages.drop(while: { $0.role != .assistant }).prefix(while: { $0.role != .user })
        guard let answer = firstTurn.last(where: { $0.role == .assistant && !$0.text.isEmpty }) else {
            throw CoreError("未找到执行回复，请打开原会话查看。")
        }
        return answer.text
    }

    private func runPooledAgentRequest(_ req: AgentRequest) async throws -> AgentResult {
        let socket: String?
        let knownHosts: [String]
        let remoteBin: String?
        if req.target.isRemote {
            socket = try await ensureRemoteSocket(for: req.target.host)
            knownHosts = [req.target.host]
            remoteBin = connections[req.target.host]?.binaryPath(for: req.target.agent)
        } else {
            socket = nil
            knownHosts = []
            remoteBin = nil
        }

        let workDir = AppPreferences.agentWorkingDirectory(for: req.target.agent)
        let pool: PersistentAgentPool
        if case .read = req.action { pool = historyPool } else { pool = agentPool }
        return try await pool.execute(
            request: req,
            workingDirectory: workDir,
            knownHosts: knownHosts,
            socket: socket,
            remoteBinaryPath: remoteBin
        )
    }

    private func runAgentRequest(_ req: AgentRequest) async throws -> AgentResult {
        guard activeSessions.count < 12, activeSessions[req.key] == nil else {
            throw CoreError("当前并发请求过多，请稍后重试。")
        }

        let socket: String?
        let knownHosts: [String]
        let remoteBin: String?
        if req.target.isRemote {
            socket = try await ensureRemoteSocket(for: req.target.host)
            knownHosts = [req.target.host]
            remoteBin = connections[req.target.host]?.binaryPath(for: req.target.agent)
        } else {
            socket = nil
            knownHosts = []
            remoteBin = nil
        }

        try Task.checkCancellation()
        let workDir = AppPreferences.agentWorkingDirectory(for: req.target.agent)
        let events = AsyncStream.makeStream(of: ChatEvent.self)
        let consumer = Task { @MainActor [weak self] in
            for await event in events.stream { self?.handleChatEvent(event) }
        }
        defer { events.continuation.finish() }
        let session = try AgentSession(
            request: req,
            workingDirectory: workDir,
            knownHosts: knownHosts,
            socket: socket,
            remoteBinaryPath: remoteBin,
            emit: { event in events.continuation.yield(event) },
            confirm: { [weak self] detail in
                await MainActor.run {
                    self?.confirmAgentPermission(request: req, detail: detail) ?? false
                }
            }
        )

        activeSessions[req.key] = session
        sessionHosts[req.key] = req.target.host
        defer {
            activeSessions.removeValue(forKey: req.key)
            sessionHosts.removeValue(forKey: req.key)
        }
        do {
            let response = try await session.run()
            events.continuation.finish()
            await consumer.value
            return response
        } catch {
            events.continuation.finish()
            await consumer.value
            throw error
        }
    }

    private func handleChatEvent(_ event: ChatEvent) {
        for ws in workspaces.values {
            if let chat = ws.chats.values.first(where: { $0.activeRunKey == event.key }) {
                switch event.kind {
                case .status:
                    chat.status = event.text
                case .session:
                    chat.threadId = event.text
                case .tool:
                    chat.messages.recordTool(event.activity ?? ToolActivity(title: event.text))
                    chat.status = "正在执行"
                case .file:
                    chat.messages.append(ChatMessage(role: .file, text: event.text))
                    chat.status = "正在回复"
                case .chunk:
                    if var last = chat.messages.last, last.role == .assistant {
                        last.text += event.text
                        chat.messages[chat.messages.count - 1] = last
                    } else {
                        chat.messages.append(ChatMessage(role: .assistant, text: event.text))
                    }
                    chat.status = "正在回复"
                }
                return
            }
        }
    }

    private func confirmAgentPermission(request: AgentRequest, detail: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        let hostLabel = request.target.isRemote ? request.target.host : "本机"
        alert.messageText = "\(request.target.agent.displayName) 申请执行操作 · \(hostLabel)"
        var cwdText = ""
        if case let .send(_, cwd, _, _, _, _, _) = request.action {
            cwdText = cwd + "\n\n"
        }
        alert.informativeText = cwdText + detail
        alert.addButton(withTitle: "拒绝")
        alert.addButton(withTitle: "仅本次允许")
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: - Inspector & Project Files

    var activeInspectorChat: ChatState {
        if activeMode == .collab, let room = selectedCollabRoom {
            return collabInspectorChat(for: room)
        }
        return currentWorkspace.currentChat
    }

    func openFileInInspector(_ file: String) {
        let chat = activeInspectorChat
        guard !chat.cwd.isEmpty else { return }
        if activeMode == .collab, let room = selectedCollabRoom {
            grantRoot(host: room.host, cwd: room.cwd)
        }
        let normalized: String
        if file.hasPrefix(chat.cwd + "/") {
            normalized = String(file.dropFirst(chat.cwd.count + 1))
        } else {
            normalized = file
        }
        if !chat.openTabs.contains(normalized) {
            chat.openTabs.append(normalized)
        }
        chat.activeTab = normalized
        chat.inspectorOpen = true
    }

    func toggleInspector() {
        let chat = activeInspectorChat
        if chat.inspectorOpen {
            chat.inspectorOpen = false
        } else {
            let targetFile = chat.activeTab ?? chat.openTabs.last ?? "."
            openFileInInspector(targetFile)
        }
    }

    func closeTab(_ file: String) {
        let chat = activeInspectorChat
        if chat.dirtyTabs.contains(file) {
            let name = file == "." ? "项目文件" : (file as NSString).lastPathComponent
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "丢弃「\(name)」未保存的修改？"
            alert.informativeText = "关闭标签后，未保存的更改将无法恢复。"
            alert.addButton(withTitle: "返回编辑")
            alert.addButton(withTitle: "丢弃修改")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        chat.panes[file]?.editorHandle.serialize = nil
        chat.panes[file]?.editorHandle.requestSelection = nil
        chat.openTabs.removeAll { $0 == file }
        chat.dirtyTabs.remove(file)
        if chat.activeTab == file {
            if let last = chat.openTabs.last {
                chat.activeTab = last
            } else {
                chat.activeTab = nil
                chat.inspectorOpen = false
            }
        }
    }

    func quoteSelectionToComposer(_ selection: String, file: String) {
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let snippet = "关于「\(file)」中的这段内容：\n\n\(trimmed)\n\n"
        if activeMode == .collab, let roomId = selectedCollabRoomId {
            let existing = collabDrafts[roomId] ?? ""
            let next = existing + (existing.isEmpty ? "" : "\n") + snippet
            if next.count > 32_000 {
                let alert = NSAlert()
                alert.messageText = "选区内容过长"
                alert.informativeText = "请缩短选中的文字后重试。"
                alert.runModal()
                return
            }
            collabDrafts[roomId] = next
            return
        }
        let chat = currentWorkspace.currentChat
        let next = chat.draft + (chat.draft.isEmpty ? "" : "\n") + snippet
        if next.count > 32_000 {
            let alert = NSAlert()
            alert.messageText = "选区内容过长"
            alert.informativeText = "请缩短选中的文字后重试。"
            alert.runModal()
            return
        }
        chat.draft = next
    }

    func previewFile(_ req: FileRequest) async throws -> FileResult {
        guard isRootGranted(host: req.host, cwd: req.cwd) else {
            throw CoreError("请先打开该项目。")
        }
        if !req.host.isEmpty {
            let sock = try await ensureRemoteSocket(for: req.host)
            return try await ProjectFileService.previewRemote(req, socket: sock)
        }
        return try await Task.detached(priority: .userInitiated) {
            try ProjectFileService.previewLocal(req)
        }.value
    }

    func saveFile(_ req: FileRequest, bytes: Data) async throws -> String {
        guard isRootGranted(host: req.host, cwd: req.cwd) else {
            throw CoreError("请先打开该项目。")
        }
        let sock: String? = req.host.isEmpty ? nil : try await ensureRemoteSocket(for: req.host)
        return try await ProjectFileService.saveProjectFile(req, bytes: bytes, socket: sock)
    }

    func revealInFinder(_ req: FileRequest) {
        guard req.host.isEmpty, let resolved = try? ProjectFileService.localPath(req) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: resolved)])
    }

    func openInDefaultApp(_ req: FileRequest) {
        guard req.host.isEmpty, let resolved = try? ProjectFileService.localPath(req) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: resolved))
    }

    func quickLookFile(_ req: FileRequest) {
        guard req.host.isEmpty, let resolved = try? ProjectFileService.localPath(req) else { return }
        QuickLookPresenter.shared.preview(url: URL(fileURLWithPath: resolved))
    }

    // MARK: - Shutdown & Unsaved Protection

    func confirmDiscardBeforeQuit() -> Bool {
        var dirty = dirtyFileSummaries
        dirty.append(contentsOf: recoveredNoteDrafts.keys)
        if let unsavedNotePath, recoveredNoteDrafts[unsavedNotePath] == nil { dirty.append(unsavedNotePath) }
        guard !dirty.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "有 \(dirty.count) 份文档尚未保存，确定丢弃并退出吗？"
        alert.informativeText = dirty.joined(separator: "\n")
        alert.addButton(withTitle: "返回编辑")
        alert.addButton(withTitle: "丢弃并退出")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func shutdownAll() async {
        direct.cancelAll()
        meter.flush()
        appleNotes.cancelPending()
        for entry in activeReadTasks.values { entry.task.cancel() }
        activeReadTasks.removeAll()
        for task in sends.values { task.cancel() }
        let sessions = Array(activeSessions.values)
        activeSessions.removeAll()
        sessionHosts.removeAll()
        for task in collabRunningTasks.values {
            task.cancel()
        }
        roomRuns.removeAll()
        collabRunningTasks.removeAll()
        collabRunningAgents.removeAll()
        if collabRoomsLoaded {
            collabStore.saveSync(collabRooms)
        }
        threadCache.flushSync()
        await withTaskGroup(of: Void.self) { group in
            for session in sessions { group.addTask { await session.shutdown() } }
            group.addTask { [historyPool] in await historyPool.closeAll() }
            await agentPool.closeAll()
        }
        await remoteManager.closeAll()
    }

    // MARK: - Root Authorization Helpers

    private func rootKey(host: String, cwd: String) -> String {
        "\(host)\0\((cwd as NSString).standardizingPath)"
    }

    func grantRoot(host: String, cwd: String) {
        guard cwd.hasPrefix("/") else { return }
        grantedRoots.insert(rootKey(host: host, cwd: cwd))
    }

    private func isRootGranted(host: String, cwd: String) -> Bool {
        grantedRoots.contains(rootKey(host: host, cwd: cwd))
    }
}

/// Native macOS Quick Look panel controller (spacebar / toolbar Quick Look).
@MainActor
final class QuickLookPresenter: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookPresenter()
    private var previewURL: URL?

    func preview(url: URL) {
        previewURL = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            previewURL == nil ? 0 : 1
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            previewURL as NSURL?
        }
    }
}
