import SwiftUI
import OrbitDeskCore

struct DirectThread: Codable, Identifiable, Sendable {
    var id = UUID()
    let profile: String
    let endpoint: String
    var project: String? = nil
    var title: String
    var messages: [ChatMessage] = []
    var updated = Date()
}

@MainActor @Observable final class DirectBook {
    private static let root = URL.applicationSupportDirectory.appendingPathComponent("OrbitDesk/Direct")
    private let io = DispatchQueue(label: "OrbitDesk.direct", qos: .utility)
    var threads: [DirectThread] = []
    var selected: [String: UUID] = [:]
    var pendingProject = [String: String]()
    func newProject(_ id: String) {
        let dialog = NSAlert()
        dialog.messageText = "新建 API 对话项目"
        dialog.informativeText = "仅用于本地分组，不授权读取文件。发送首条消息后保存。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 270, height: 24))
        field.placeholderString = "项目名称"
        dialog.accessoryView = field
        dialog.addButton(withTitle: "创建")
        dialog.addButton(withTitle: "取消")
        dialog.window.initialFirstResponder = field
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        selected[id] = nil
        pendingProject[id] = String(text.prefix(80))
    }
    var drafts: [String: String] = [:]
    var running: [UUID: Task<Void,Never>] = [:]
    var failure = ""
    var ready = false
    func load() {
        let root = Self.root
        io.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            let items = files.filter { $0.pathExtension == "json" }.compactMap { url -> DirectThread? in
                guard let data = try? Data(contentsOf: url),
                      let item = try? JSONDecoder().decode(DirectThread.self, from: data),
                      url.deletingPathExtension().lastPathComponent == item.id.uuidString else { return nil }
                return item
            }.sorted { $0.updated > $1.updated }
            Task { @MainActor in self.threads = items; self.ready = true }
        }
    }
    func select(_ id: String, fresh: Bool = false) {
        if fresh {
            if let selectedID = selected[id] { pendingProject[id] = threads.first { $0.id == selectedID }?.project }
            selected[id] = nil
        }
    }
    func save(_ item: DirectThread) {
        let root = Self.root
        io.async {
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(item).write(to: root.appendingPathComponent(item.id.uuidString + ".json"), options: .atomic)
            } catch {
                Task { @MainActor in self.failure = "无法保存本地 API 对话：\(error.localizedDescription)" }
            }
        }
    }
    func cancelAll() {
        for (id, task) in running {
            task.cancel()
            if let item = threads.first(where: { $0.id == id }) { save(item) }
        }
        io.sync {}
    }
    func send(_ p: AgentProfile, meter: UsageBook) {
        let key = selected[p.id]?.uuidString ?? p.id
        let text = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, p.isEnabled, p.protocolKind == .openAICompatible, !text.isEmpty else { return }
        var item = threads.first { $0.id == selected[p.id] && $0.profile == p.id }
            ?? DirectThread(profile: p.id, endpoint: p.baseURL, project: pendingProject[p.id], title: String(text.prefix(45)))
        guard item.endpoint == p.baseURL else { failure = "接口地址已变化，请新建对话，避免将历史发送给其他接口。"; return }
        let id = item.id
        guard running[id] == nil else { return }
        var request = ProviderTurnRequest(profile: p, cwd: "", prompt: text)
        request.history = Array(item.messages.filter { !$0.text.isEmpty && $0.role != .notice }.suffix(32))
        item.messages.append(ChatMessage(role: .user, text: text))
        item.updated = Date()
        failure = ""
        save(item)
        item.messages.append(ChatMessage(role: .assistant, text: ""))
        threads.removeAll { $0.id == id }
        threads.insert(item, at: 0)
        drafts[key] = nil
        selected[p.id] = id
        running[id] = Task {
            let stream = AsyncStream.makeStream(of: String.self)
            let consumer = Task {
                for await chunk in stream.stream {
                    guard let i = self.threads.firstIndex(where: { $0.id == id }) else { return }
                    let last = self.threads[i].messages.count - 1
                    self.threads[i].messages[last].text += chunk
                }
            }
            defer {
                running[id] = nil
                if let thread = threads.first(where: { $0.id == id }) { save(thread) }
            }
            do {
                let result = try await AgentProviderRegistry.shared.runTurn(request, onEvent: { event in
                    if case .chunk(let value) = event { stream.continuation.yield(value) }
                }, onConfirm: { _ in false })
                stream.continuation.finish()
                await consumer.value
                guard let i = threads.firstIndex(where: { $0.id == id }) else { return }
                let last = threads[i].messages.count - 1
                threads[i].messages[last].text = result.fullText
                threads[i].messages[last].usage = result.usage
                meter.record(UsageSample(p.id, usage: result.usage))
            } catch {
                stream.continuation.finish()
                await consumer.value
                if let i = threads.firstIndex(where: { $0.id == id }) {
                    if threads[i].messages.last?.text.isEmpty == true { threads[i].messages.removeLast() }
                    threads[i].messages.append(ChatMessage(role: .notice, text: Task.isCancelled ? "已停止" : error.localizedDescription))
                }
            }
        }
    }
}

struct DirectChatView: View {
    @Environment(AppModel.self) private var model
    let profile: AgentProfile
    var body: some View {
        let book = model.direct
        let id = book.selected[profile.id]
        let item = book.threads.first { $0.id == id && $0.profile == profile.id }
        let key = id?.uuidString ?? profile.id
        VStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if let item {
                            ForEach(item.messages) { msg in
                                if msg.role == .user {
                                    Text(msg.text).padding(12).background(.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 16)).frame(maxWidth: .infinity, alignment: .trailing)
                                } else {
                                    RichMarkdownView(markdown: msg.text, onOpenFile: { _ in })
                                    if let u = msg.usage { ReplyUsageLine(usage: u) }
                                }
                            }
                        } else {
                            Text(book.pendingProject[profile.id] ?? profile.name).font(.title.bold()).padding(.top, 40)
                            UsagePanel()
                        }
                        Color.clear.frame(height: 2).id("end")
                    }.textSelection(.enabled).padding(22).frame(maxWidth: 800)
                }.onChange(of: item?.messages.last?.text.count, initial: true) { _,_ in proxy.scrollTo("end") }
            }
            if !book.failure.isEmpty { Text(book.failure).foregroundStyle(.red) }
            HStack {
                ProviderMenu()
                TextField("发送给 \(profile.name)…", text: Binding(get: { book.drafts[key] ?? "" }, set: { book.drafts[key] = $0 }), axis: .vertical)
                    .lineLimit(1...8).textFieldStyle(.plain)
                if let id, let task = book.running[id] {
                    Button("停止") { task.cancel() }
                } else {
                    Button("发送") { book.send(profile, meter: model.meter) }
                        .keyboardShortcut(.return, modifiers: .command).disabled(!book.ready)
                }
            }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)).padding()
        }.frame(maxWidth: .infinity)
    }
}
