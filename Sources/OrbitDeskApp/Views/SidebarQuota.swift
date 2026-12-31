import OrbitDeskCore
import SwiftUI

struct SidebarQuota: View {
    let agent: AgentKind
    let visible: Bool
    @Environment(\.scenePhase) private var phase

    private struct Snapshot: Codable {
        let groups: [QuotaGroup]
        let date: Date
    }

    static func summary(_ agent: AgentKind) -> String {
        guard let data = UserDefaults.standard.data(forKey: "quota." + agent.rawValue),
              let cached = try? JSONDecoder().decode(Snapshot.self, from: data),
              let window = cached.groups.first?.fiveHours else { return "" }
        return " \(Int(window.remaining.rounded()))%" + (Date().timeIntervalSince(cached.date) > 300 ? "*" : "")
    }

    private struct Request: Equatable {
        let agent: AgentKind
        let active: Bool
        let revision: Int
    }

    @State private var snapshots: [AgentKind: Snapshot] = [:]
    @State private var revision = 0
    @State private var forceRefresh: AgentKind?
    @State private var loading: AgentKind?
    @State private var failed: Set<AgentKind> = []

    var body: some View {
        let key = "quota." + agent.rawValue
        let snapshot = snapshots[agent] ?? UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        let request = Request(agent: agent, active: visible && phase == .active, revision: revision)
        VStack(spacing: 5) {
            Button {
                forceRefresh = agent
                failed.remove(agent)
                revision += 1
            } label: {
                HStack(spacing: 4) {
                    Text(agent.displayName + " · 额度")
                    Spacer()
                    if loading == agent || ((snapshot == nil || forceRefresh == agent) && !failed.contains(agent)) {
                        Text(snapshot == nil ? "—" : "上次结果")
                    } else if failed.contains(agent) {
                        Text(snapshot == nil ? "暂不可用 · 重试" : "上次结果 · 重试")
                    } else if let snapshot {
                        Text(snapshot.date, style: .time)
                    }
                    Image(systemName: "arrow.clockwise")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loading == agent)
            .help("刷新本机 CLI 账户额度")
            .foregroundStyle(.secondary)
            let rows = snapshot?.groups.count ?? 0
            ForEach(0..<rows, id: \.self) { index in
                let group = snapshot?.groups[index]
                HStack(spacing: 8) {
                    Text(group?.name ?? "—").lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: 65, alignment: .leading)
                    meter(group?.fiveHours, "5 小时")
                    meter(group?.weekly, "每周")
                }
            }
        }
        .font(.system(size: 10.5, weight: .medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .task(id: request) {
            loading = nil
            guard request.active else { return }
            snapshots[agent] = snapshot
            do {
                try await Task.sleep(for: .milliseconds(400))
                while !Task.isCancelled {
                    if forceRefresh != agent, let last = snapshots[agent] {
                        let wait = last.date.addingTimeInterval(300).timeIntervalSinceNow
                        if wait > 0 { try await Task.sleep(for: .seconds(min(wait, 300))) }
                    }
                    try Task.checkCancellation()
                    forceRefresh = nil
                    loading = agent
                    do {
                        let groups = try await QuotaGroup.loadLocal(agent)
                        try Task.checkCancellation()
                        snapshots[agent] = Snapshot(groups: groups, date: Date())
                        UserDefaults.standard.set(try? JSONEncoder().encode(snapshots[agent]), forKey: key)
                        failed.remove(agent)
                        loading = nil
                    } catch {
                        guard !Task.isCancelled else { return }
                        failed.insert(agent)
                        loading = nil
                        try await Task.sleep(for: .seconds(300))
                    }
                }
            } catch { return }
        }
    }

    private func meter(_ window: QuotaGroup.Window?, _ label: String) -> some View {
        let value = window?.remaining
        let text = value.map { $0.formatted(.number.precision(.fractionLength(0...1))) + "%" } ?? "—"
        let reset = window?.reset.map { $0.formatted(date: .abbreviated, time: .shortened) + " 重置" }
        return VStack(spacing: 3) {
            HStack(spacing: 2) {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(text).monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            GeometryReader { geo in
                Capsule().fill(.secondary.opacity(0.16))
                    .overlay(alignment: .leading) {
                        if let value {
                            Capsule().fill(value <= 10 ? Color.orange : Color.accentColor)
                                .frame(width: geo.size.width * value / 100)
                        }
                    }
            }
            .frame(height: 3)
        }
        .accessibilityElement(children: .combine)
        .help([label + "剩余 " + text, reset].compactMap { $0 }.joined(separator: " · "))
    }
}
