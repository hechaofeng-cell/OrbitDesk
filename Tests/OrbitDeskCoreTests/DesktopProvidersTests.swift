import Foundation
import Testing
@testable import OrbitDeskCore

struct DesktopProvidersTests {
    @Test func independentModes() {
        #expect(AvailabilityMode.automatic.allows(detected: true))
        #expect(!AvailabilityMode.automatic.allows(detected: false))
        #expect(!AvailabilityMode.disabled.allows(detected: true))
        #expect(AvailabilityMode.enabled.allows(detected: false))
        #expect(AgentKind.codex.profileID == AgentProfile.builtInCodex.id)
        #expect(AgentKind.agy.profileID == AgentProfile.builtInAntigravity.id)
    }

    @Test func sameThreadIDsStayDistinct() {
        func group(_ ms: Double) -> ProjectGroup {
            ProjectGroup(cwd: "/sample", folderName: "sample", existsOnDisk: true, isPinned: false,
                         isExplicitlyHidden: false, isTempOrScratch: false,
                         items: [ThreadSummary(id: "same", title: "sample", cwd: "/sample", updatedMs: ms)])
        }
        let codex = AgentTarget(agent: .codex), agy = AgentTarget(agent: .agy)
        let merged = UnifiedProject.merge([(codex, [group(1)]), (agy, [group(2)])])
        #expect(merged.count == 1)
        #expect(merged.first?.rows.map(\.target) == [agy, codex])
        #expect(Set(merged.flatMap(\.rows).map(\.id)).count == 2)
        #expect(UnifiedProject.merge([(codex, [group(1)]), (AgentTarget(agent: .agy, host: "remote"), [group(2)])]).count == 2)
        #expect(UnifiedProject.merge([]).isEmpty)
    }

    @Test func dailyBreakdown() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(secondsFromGMT: 28800))
        let a = Date(timeIntervalSince1970: 57599), b = a.addingTimeInterval(1)
        let u = try #require(ReplyUsage(["input_tokens": 10, "output_tokens": 4, "cached_input_tokens": 3]))
        let days = DailyUsage.aggregate([UsageSample("a", date: a, usage: u), UsageSample("b", date: b, usage: nil),
                                        UsageSample("b", date: a, usage: u)], calendar: cal)
        #expect(days.count == 2)
        #expect(days[cal.startOfDay(for: a)]?.total == 28)
        #expect(days[cal.startOfDay(for: b)]?.measured == 0)
        #expect(days[cal.startOfDay(for: b)]?.missing == 1)
    }

    @Test func usageRequiresCompletedTurn() {
        let raw = """
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":20,"output_tokens":3}}}}
        {"type":"event_msg","timestamp":"2026-01-01T16:00:00Z","payload":{"type":"task_complete","turn_id":"a"}}
        """
        var ids: [String] = []
        _ = ReplyUsage.history(Data(raw.utf8)) { id, stamp, usage in
            ids.append(id)
            #expect(stamp == "2026-01-01T16:00:00Z")
            #expect(usage.total == 23)
        }
        #expect(ids == ["a"])
    }
}
