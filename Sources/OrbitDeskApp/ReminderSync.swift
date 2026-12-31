import AppKit
@preconcurrency import EventKit
import OrbitDeskCore
import SwiftUI

@MainActor @Observable final class ReminderSync {
    private var directory = ""
    private var key: String { "OrbitDesk.reminders." + directory }
    private var stateURL: URL {
        URL.applicationSupportDirectory.appending(path: "OrbitDesk/Reminders/").appending(path: UserDefaults.standard.string(forKey: key) ?? "missing")
    }
    private var ignoreOwnChangesUntil = Date.distantPast
    private weak var model: AppModel?
    private var pending: Task<Void, Never>?
    private var repeatRequested = false
    private(set) var enabled = false
    private(set) var busy = false
    private(set) var ready = false
    private(set) var status = ""

    func attach(_ model: AppModel) {
        self.model = model
        directory = model.preferences.workspaceDirectory
        ready = true
        enabled = UserDefaults.standard.bool(forKey: key + ".enabled")
        status = ""
        if enabled { schedule() }
    }

    func disable() {
        pending?.cancel()
        enabled = false
        UserDefaults.standard.set(false, forKey: key + ".enabled")
        status = ""
    }

    func storeChanged() {
        guard Date() >= ignoreOwnChangesUntil else { return }
        if busy { receivedStoreChange = true } else { schedule() }
    }

    private var receivedStoreChange = false

    func schedule() {
        guard enabled, model?.loadingWorkbench == false else { return }
        if busy { repeatRequested = true; return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { await sync() }
        }
    }

    func sync(authorize: Bool = false) async {
        guard let model, ready, !busy, enabled || authorize else { return }
        let path = directory
        guard !model.loadingWorkbench, path == model.preferences.workspaceDirectory else { return }
        busy = true
        defer {
            busy = false
            if receivedStoreChange && Date() >= ignoreOwnChangesUntil { repeatRequested = true }
            receivedStoreChange = false
            if repeatRequested { repeatRequested = false; schedule() }
        }
        do {
            if authorize {
                guard Bundle.main.object(forInfoDictionaryKey: "NSRemindersFullAccessUsageDescription") != nil else {
                    status = "请在打包后的应用中授权"; return
                }
                _ = try await EKEventStore().requestFullAccessToReminders()
            }
            guard directory == path, model.preferences.workspaceDirectory == path else { return }
            guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
                status = "请在系统设置中允许访问提醒事项"; return
            }
            let defaults = UserDefaults.standard
            let initialize = defaults.string(forKey: key) == nil
            if initialize {
                guard authorize else { status = "同步记录缺失"; return }
                defaults.set(UUID().uuidString, forKey: key)
            }
            let worker = ReminderWorker(stateURL: stateURL)
            let snapshot = model.todos
            let (merged, changed) = try await worker.merge(snapshot, authorize: authorize, initialize: initialize)
            if changed { ignoreOwnChangesUntil = Date().addingTimeInterval(0.65) }
            guard path == directory, model.preferences.workspaceDirectory == path else { return }
            enabled = true
            defaults.set(true, forKey: key + ".enabled")
            // Preserve edits and deletions made while EventKit was working.
            let before = Dictionary(snapshot.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let after = Dictionary(merged.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var items = model.todos.map { item in
                before[item.id] == item ? (after[item.id] ?? item) : item
            }
            items += merged.filter { before[$0.id] == nil }
            if items != model.todos {
                try WorkbenchStorage.saveTodos(items, workspacePath: path)
                model.todos = items
            }
            try await worker.persist()
            status = "已同步 " + Date().formatted(date: .omitted, time: .shortened)
        } catch {
            status = "同步失败：" + error.localizedDescription
        }
    }

}

// The store and every EventKit object stay on this actor. Only value snapshots cross back.
private actor ReminderWorker {
    private struct Link: Codable {
        var remote: String
        var baseline: ReminderFields
    }
    private struct State: Codable {
        var calendar: String?
        var links: [UUID: Link] = [:]
    }
    private var state = State()
    private let store = EKEventStore()
    private let stateURL: URL
    init(stateURL: URL) { self.stateURL = stateURL }

    func merge(_ snapshot: [TodoItem], authorize: Bool, initialize: Bool) async throws -> ([TodoItem], Bool) {
        do {
            if initialize { try saveState() }
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
            let list: EKCalendar
            if authorize, let id = state.calendar, store.calendar(withIdentifier: id) == nil {
                state = State()
            }
            if let id = state.calendar {
                guard let existing = store.calendar(withIdentifier: id), existing.allowsContentModifications else {
                    throw CoreError("原清单不可用，已暂停同步。若已删除，请关闭后重新开启同步以创建新清单。")
                }
                list = existing
            } else {
                guard authorize, let source = store.defaultCalendarForNewReminders()?.source else {
                    throw CoreError("请先设置默认提醒事项账户")
                }
                list = EKCalendar(for: .reminder, eventStore: store)
                list.source = source
                list.title = "OrbitDesk"
                try store.saveCalendar(list, commit: true)
                state.calendar = list.calendarIdentifier
                try saveState()
            }
            let predicate = store.predicateForReminders(in: [list])
            let identifiers: [String]? = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { items in
                    continuation.resume(returning: items?.map(\.calendarItemIdentifier))
                }
            }
            guard let identifiers else { throw CoreError("读取清单失败") }
            let result = identifiers.compactMap { store.calendarItem(withIdentifier: $0) as? EKReminder }
                .filter { $0.calendar.calendarIdentifier == list.calendarIdentifier }
            guard result.count == identifiers.count else { throw CoreError("清单已变更，请重新同步") }
            var items = snapshot
            let known = Set(state.links.values.map(\.remote))
            let byID = Dictionary(result.map { ($0.calendarItemIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
            var inserted: [(UUID, EKReminder, ReminderFields)] = []
            var changed = false
            for index in items.indices {
                let item = items[index]
                let local = ReminderFields(item)
                if let link = state.links[item.id] {
                    // A missing item on either side is never deleted or recreated on the other.
                    guard let record = byID[link.remote], !record.hasRecurrenceRules else { continue }
                    let other = read(record)
                    let merged = link.baseline.merged(local: local, remote: other)
                    if merged != other { try write(merged, to: record, old: other); changed = true }
                    if merged != local { items[index] = merged.applying(to: item) }
                    state.links[item.id]?.baseline = merged
                } else {
                    let record = EKReminder(eventStore: store)
                    record.calendar = list
                    try write(local, to: record, old: nil)
                    inserted.append((item.id, record, local))
                    changed = true
                }
            }
            if changed {
                try store.commit()
                for (id, record, baseline) in inserted {
                    state.links[id] = Link(remote: record.calendarItemIdentifier, baseline: baseline)
                }
                if !inserted.isEmpty { try saveState() }
            }
            for record in result where !known.contains(record.calendarItemIdentifier) && !record.hasRecurrenceRules {
                let fields = read(record)
                let item = fields.applying(to: TodoItem(title: fields.title))
                items.append(item)
                state.links[item.id] = Link(remote: record.calendarItemIdentifier, baseline: fields)
            }
            return (items, changed)
        } catch {
            store.reset()
            throw error
        }
    }

    func persist() throws { try saveState() }

    private func saveState() throws {
        let dir = stateURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }

    private func read(_ record: EKReminder) -> ReminderFields {
        let due = record.dueDateComponents.flatMap { ($0.calendar ?? Calendar.current).date(from: $0) }
        return ReminderFields(TodoItem(title: record.title ?? "", notes: record.notes ?? "",
            completed: record.isCompleted, priority: (1...4).contains(record.priority) ? .high : (record.priority > 5 ? .low : .medium), dueDate: due))
    }

    private func write(_ value: ReminderFields, to record: EKReminder, old: ReminderFields?) throws {
        if old?.title != value.title { record.title = value.title }
        if old?.notes != value.notes { record.notes = value.notes }
        if old?.done != value.done { record.isCompleted = value.done }
        if old?.priority != value.priority { record.priority = value.priority == .high ? 1 : (value.priority == .medium ? 5 : 9) }
        if old?.due != value.due {
            record.dueDateComponents = value.due.map { Calendar.current.dateComponents([.calendar,.year,.month,.day,.hour,.minute], from: $0) }
        }
        try store.save(record, commit: false)
    }
}

struct ReminderSyncButton: View {
    @Environment(AppModel.self) var model
    @State private var confirm = false
    var body: some View {
        let sync = model.reminders
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button {
                    if sync.enabled { Task { await sync.sync() } } else { confirm = true }
                } label: {
                    Label(sync.busy ? "同步中…" : (sync.enabled ? "立即同步" : "同步到提醒事项"), systemImage: "arrow.triangle.2.circlepath")
                }.disabled(!sync.ready || sync.busy)
                if sync.enabled {
                    Button("关闭同步") { sync.disable() }.disabled(sync.busy)
                }
            }
            if !sync.status.isEmpty { Text(sync.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .alert("开启苹果提醒事项同步？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("开启同步") { Task { await sync.sync(authorize: true) } }
        } message: {
            Text("将在默认账户新建 OrbitDesk 清单，并同步当前工作区所有待办的标题、备注、完成状态、优先级和截止时间。账户可能通过 iCloud 同步。删除不会传到另一端。重复提醒、子任务和项目标签不参与同步。")
        }
    }
}
