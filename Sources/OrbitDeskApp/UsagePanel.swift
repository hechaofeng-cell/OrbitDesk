import SwiftUI
import OrbitDeskCore

@MainActor @Observable final class UsageBook {
    private let file = URL.applicationSupportDirectory.appendingPathComponent("OrbitDesk/usage-v1.json")
    private let io = DispatchQueue(label: "OrbitDesk.usage", qos: .utility)
    var samples = [UsageSample]()
    private var backfill: Task<Void, Never>?
    func importHistory(_ ids: [String]) {
        guard !ids.isEmpty, backfill == nil, !UserDefaults.standard.bool(forKey: "desktop.imported") else { return }
        let defaults = UserDefaults.standard
        let cutoff = defaults.object(forKey: "desktop.start") as? Date ?? Date()
        defaults.set(cutoff, forKey: "desktop.start")
        backfill = Task {
            let values = await Task.detached(priority: .background) {
                ReplyUsage.priorUsage(ids: ids, before: cutoff)
            }.value
            guard !Task.isCancelled, !values.isEmpty, ready else { return }
            samples.append(contentsOf: values)
            save(markImported: true)
        }
    }
    private var ready = false
    var error = ""
    func load() {
        if UserDefaults.standard.object(forKey: "desktop.start") == nil { UserDefaults.standard.set(Date(), forKey: "desktop.start") }
        let url = file
        io.async {
            do {
                let old = FileManager.default.fileExists(atPath: url.path)
                    ? try JSONDecoder().decode([UsageSample].self, from: Data(contentsOf: url)) : []
                Task { @MainActor in
                    let pending = !self.samples.isEmpty
                    self.samples = old.filter { $0.date.timeIntervalSinceNow > -190 * 86400 } + self.samples
                    self.ready = true
                    if pending { self.save() }
                }
            } catch { Task { @MainActor in self.error = "用量记录读取失败，原文件已保留" } }
        }
    }
    func flush() { io.sync {} }
    func record(_ sample: UsageSample) { samples.append(sample); save() }
    private func save(markImported: Bool = false) {
        guard ready else { return }
        let data = samples, url = file
        io.async {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(data).write(to: url, options: .atomic)
                if markImported { UserDefaults.standard.set(true, forKey: "desktop.imported") }
            } catch { Task { @MainActor in self.error = "用量记录写入失败" } }
        }
    }
}

struct UsagePanel: View {
    @Environment(AppModel.self) private var model
    var rooms = false
    @State private var agent = ""
    @State private var roomID: UUID?
    @State private var hover: Int?
    @State private var daily: [Date: DailyUsage] = [:]
    @State private var today = Calendar.current.startOfDay(for: Date())
    private var tint: Color { rooms ? .purple : .blue }
    private var calendar: Calendar { .current }
    private var end: Int { 175 + (calendar.component(.weekday, from: today) + 5) % 7 }
    private func date(_ i: Int) -> Date { calendar.date(byAdding: .day, value: i - end, to: today) ?? today }
    private func update() {
        let samples = model.meter.samples, source = model.collabRooms
        let selection = agent, room = roomID, collab = rooms
        refresh?.cancel()
        controlsRevision += 1
        let version = controlsRevision
        refresh = Task {
            let computed = await Task.detached(priority: .utility) {
                let list = collab ? source.filter { room == nil || room == $0.id }.flatMap { r in
                    r.messages.compactMap { m -> UsageSample? in
                        guard m.senderType == .agent, let id = m.agentProfileId else { return nil }
                        return UsageSample(id, date: m.createdAt, usage: m.usage)
                    }
                } : samples
                return DailyUsage.aggregate(list.filter { selection.isEmpty || $0.agent == selection })
            }.value
            if !Task.isCancelled && version == controlsRevision { daily = computed }
        }
    }
    @State private var refresh: Task<Void, Never>?
    @State private var controlsRevision = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(rooms ? "协作 Token" : "对话 Token").font(.headline)
                Spacer()
                if rooms {
                    Picker("协作室", selection: $roomID) {
                        Text("全部协作室").tag(UUID?.none)
                        ForEach(model.collabRooms) { Text($0.title).tag(Optional($0.id)) }
                    }.labelsHidden().frame(maxWidth: 118)
                }
                Picker("助手", selection: $agent) {
                    Text("全部助手").tag("")
                    ForEach(model.agentProfiles.filter { p in model.chatProfiles.contains { $0.id == p.id } || (rooms && model.collabRooms.contains { $0.participantIds.contains(p.id) }) || model.meter.samples.contains { $0.agent == p.id } }) { Text($0.name).tag($0.id) }
                }.labelsHidden().frame(maxWidth: 104)
            }.controlSize(.small)
            let week = (0..<7).compactMap { daily[date(end - $0)] }.filter { $0.measured > 0 }
            Text("今日  \(amount(daily[today]))      近 7 天  \(week.isEmpty ? "—" : week.reduce(0) { $0 + $1.total }.formatted())")
                .monospacedDigit()
            grid
            let day = date(hover ?? end)
            let value = daily[day]
            Text("\(day.formatted(.dateTime.month().day()))   \(amount(value))" + (value.map { "   输入 \($0.input.formatted()) · 输出 \($0.output.formatted())" + ($0.missing > 0 ? " · 部分缺失" : "") } ?? "   无用量记录"))
                .lineLimit(1).minimumScaleFactor(0.75)
            Text("近 26 周 · 颜色越深用量越高 · 灰色无记录 · 仅统计已上报用量").foregroundStyle(.secondary)
            if !rooms && !model.meter.error.isEmpty { Text(model.meter.error) }
        }.font(.caption).padding(14).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: 580)
        .onAppear { today = calendar.startOfDay(for: Date()); update() }
        .onChange(of: agent) { update() }
        .onChange(of: roomID) { update() }
        .onChange(of: model.meter.samples.count) { if !rooms { update() } }
        .onChange(of: rooms ? model.collabRooms.map(\.updatedAt) : []) { update() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = calendar.startOfDay(for: Date()); update() }
    }
    private func amount(_ v: DailyUsage?) -> String {
        guard let v, v.measured > 0 else { return "—" }
        return v.total.formatted()
    }
    private var grid: some View {
        GeometryReader { frame in
            let w = frame.size.width / 26
            let peak = max(1, daily.values.map(\.total).max() ?? 1)
            Canvas { context, _ in
                for i in 0...end {
                    let rect = CGRect(x: CGFloat(i / 7) * w, y: CGFloat(i % 7) * 13, width: max(1, w - 3), height: 10)
                    let path = Path(roundedRect: rect, cornerRadius: 2)
                    let v = daily[date(i)]
                    let strength = sqrt(Double(v?.total ?? 0) / Double(peak))
                    context.fill(path, with: .color((v?.measured ?? 0) > 0 ? tint.opacity(0.16 + 0.84 * strength) : .secondary.opacity(0.13)))
                    if hover == i { context.stroke(path, with: .color(.primary), lineWidth: 1) }
                }
            }.onContinuousHover { phase in
                if case .active(let pt) = phase, w > 0 {
                    let i = Int(pt.x / w) * 7 + Int(pt.y / 13)
                    hover = (0...end).contains(i) ? i : nil
                } else { hover = nil }
            }
        }.frame(height: 91)
    }
}
