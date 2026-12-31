import Foundation
import Testing
import SQLite3
@testable import OrbitDeskCore

struct JobSchedulerTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func temp() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func rules() throws {
        let weekly = try JobSchedule("RRULE:FREQ=WEEKLY;BYDAY=FR;BYHOUR=17;BYMINUTE=30")
        let date = try #require(weekly.next(after: start))
        let calendar = Calendar(identifier: .gregorian)
        #expect(calendar.component(.weekday, from: date) == 6)
        #expect(calendar.component(.hour, from: date) == 17)
        #expect(calendar.component(.minute, from: date) == 30)
        let cron = try JobSchedule("CRON_TZ=Asia/Shanghai */15 * * * *")
        #expect(cron.next(after: start) == start.addingTimeInterval(900))
        #expect(throws: CoreError.self) { try JobSchedule("FREQ=WEEKLY;BYDAY=XX;BYHOUR=9;BYMINUTE=0") }
        #expect(throws: CoreError.self) { try JobSchedule("*/0 * * * *") }
    }

    @Test func sidecarHandoffWakeAndPause() throws {
        let home = try temp()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".gemini/config/sidecars/example/sidecar.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(#"{"builtin":"schedule","args":["CRON_TZ=UTC * * * * *","agentapi","new-conversation","--","test"]}"#.utf8)
        try data.write(to: file)
        let scheduler = JobScheduler(home: home)
        let original = try #require(scheduler.report().entries.first?.job)
        var calls = 0
        func tick(_ seconds: Double) throws {
            try scheduler.tick(clock: { start.addingTimeInterval(seconds) }) { _ in
                calls += 1
                try scheduler.tick() // Concurrent launch is a successful no-op.
                return "mock"
            }
        }
        try tick(0)
        #expect(calls == 0)
        try scheduler.change(original, .adopt, now: start)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try tick(3600)
        try tick(3600)
        #expect(calls == 1)
        #expect(try scheduler.report().entries.first?.runs.first?.result == "补跑 · mock")
        #expect(try scheduler.report().entries.first?.runs.first?.scheduled == start.addingTimeInterval(3600))
        try scheduler.change(original, .pause)
        try tick(3700)
        #expect(calls == 1)
        try scheduler.change(original, .resume, now: start.addingTimeInterval(3700))
        try scheduler.change(original, .catchUp(false))
        try tick(5000)
        #expect(calls == 1)
        try tick(5040)
        #expect(calls == 2)
        try scheduler.change(original, .release)
        #expect(try Data(contentsOf: file) == data)
        try tick(5100)
        #expect(calls == 2)
    }

    @Test func codexSourceMustStayPaused() throws {
        let home = try temp()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".codex/sqlite/codex.db")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE automations(id,name,kind,status,rrule,cwds,target_thread_id,execution_environment,remote_host,
            model,reasoning_effort,prompt,next_run_at,last_run_at,account_id,local_environment_config_path);
        INSERT INTO automations VALUES('a','demo','cron','ACTIVE','FREQ=DAILY;BYHOUR=8;BYMINUTE=30','["/tmp"]',
            NULL,'local',NULL,'test','high','example',NULL,NULL,NULL,NULL);
        """
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        let scheduler = JobScheduler(home: home)
        let job = try #require(scheduler.report().entries.first?.job)
        #expect(throws: CoreError.self) { try scheduler.change(job, .adopt) }
        try #require(sqlite3_exec(db, "UPDATE automations SET status='PAUSED'", nil, nil, nil) == SQLITE_OK)
        try scheduler.change(job, .adopt, now: start)
        #expect(try scheduler.report().entries.first?.network == false)
        try scheduler.change(job, .network(true))
        #expect(try scheduler.report().entries.first?.network == true)
        #expect(job.launchArguments(network: true).contains("sandbox_workspace_write.network_access=true"))
        #expect(job.launchArguments(network: true).contains("workspace-write"))
        #expect(job.launchArguments(network: false).contains("sandbox_workspace_write.network_access=false"))
        try #require(sqlite3_exec(db, "UPDATE automations SET status='ACTIVE'", nil, nil, nil) == SQLITE_OK)
        try scheduler.tick(clock: { start.addingTimeInterval(100000) }) { _ in Issue.record("重复执行"); return "" }
        #expect(try scheduler.report().entries.first?.paused == true)
    }

    @Test func sidecarConflictAndBackupChange() throws {
        let home = try temp()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent(".gemini/config/sidecars/demo")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("sidecar.json")
        let backup = dir.appendingPathComponent("sidecar.orbitdesk-paused")
        let content = #"{"builtin":"schedule","args":["* * * * *","agentapi","new-conversation","--","demo"]}"#
        try Data(content.utf8).write(to: file)
        let scheduler = JobScheduler(home: home)
        let job = try #require(scheduler.report().entries.first?.job)
        try scheduler.change(job, .adopt, now: start)
        try Data(content.utf8).write(to: file)
        #expect(throws: CoreError.self) { try scheduler.change(job, .release) }
        try scheduler.tick(clock: { start.addingTimeInterval(61) }) { _ in Issue.record("conflict"); return "" }
        #expect(try scheduler.report().entries.first?.paused == true)
        try FileManager.default.removeItem(at: file)
        try Data(content.replacingOccurrences(of: "demo", with: "edited").utf8).write(to: backup)
        let updated = try #require(scheduler.report().entries.first?.job)
        #expect(throws: CoreError.self) { try scheduler.change(updated, .resume) }
        #expect(throws: CoreError.self) { try scheduler.change(updated, .release) }
    }

    @Test func daylightSavingBoundaries() throws {
        let iso = ISO8601DateFormatter()
        let spring = try JobSchedule("CRON_TZ=America/New_York 30 2 * * *")
        let fall = try JobSchedule("CRON_TZ=America/New_York 30 1 * * *")
        #expect(spring.next(after: iso.date(from: "2026-03-08T05:00:00Z")!) == iso.date(from: "2026-03-09T06:30:00Z"))
        #expect(fall.next(after: iso.date(from: "2026-11-01T05:30:00Z")!) == iso.date(from: "2026-11-02T06:30:00Z"))
    }
}

extension JobSchedulerTests {
    @Test func failedReplyIsNotSuccess() throws {
        let text = #"{"type":"item.completed","item":{"type":"agent_message","text":"日刊生成失败。"}} "#
        let result = JobOutcome.parse(Data(text.utf8), code: 0, fallback: nil)
        #expect(result.0.contains("异常"))
        #expect(JobOutcome.parse(Data(), code: 0, fallback: nil).0.contains("待核实"))
        #expect(JobOutcome.parse(Data(), code: 7, fallback: nil).0.contains("退出码 7"))
    }

    @Test func replyBelongsToScheduledTurn() throws {
        let records = """
        {"timestamp":"2026-12-30T02:30:25Z","type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}
        {"timestamp":"2026-12-30T02:34:03Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"a","last_agent_message":"失败"}}
        {"timestamp":"2026-12-30T04:10:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"b"}}
        {"timestamp":"2026-12-30T04:17:31Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"b","last_agent_message":"成功"}}
        """
        let begin = ISO8601DateFormatter().date(from: "2026-12-30T02:30:24Z")!
        let data = Data(records.utf8)
        #expect(try JobScheduler.extractReply(data, start: begin, end: begin.addingTimeInterval(240)) == "失败")
        #expect(throws: CoreError.self) { try JobScheduler.extractReply(data, start: begin, end: begin.addingTimeInterval(8000)) }
    }
}

extension JobSchedulerTests {
    @Test func scopedSkillPermissions() throws {
        func job(_ prompt: String) -> ScheduledJob {
            ScheduledJob(id: "test", name: "test", rule: "* * * * *", kind: "Codex",
                         cwd: "/test", prompt: prompt, sourcePaused: true, sourceNext: nil,
                         problem: nil, agent: .codex, arguments: ["exec", "--sandbox", "workspace-write"])
        }
        let root = URL(fileURLWithPath: "/Users/test/.codex/skills/example-skill")
        let task = job("检查 $example-skill")
        #expect(!job("日刊").launchArguments(network: true, extraRoot: root).joined().contains("writable_roots"))
        #expect(!task.launchArguments(network: true).joined().contains("writable_roots"))
        let args = task.launchArguments(network: true, extraRoot: root)
        #expect(args.contains("workspace-write"))
        #expect(args.contains("sandbox_workspace_write.writable_roots=[\"/Users/test/.codex/skills/example-skill\"]"))
        #expect(args.contains("sandbox_workspace_write.network_access=true"))
    }

    @Test func invalidSkillGrantsAreRejected() throws {
        let job = ScheduledJob(id: "test", name: "test", rule: "* * * * *", kind: "Codex",
            cwd: "/test", prompt: "$../private", sourcePaused: true, sourceNext: nil,
            problem: nil, agent: .codex, arguments: ["exec"])
        #expect(job.skillName == nil)
        #expect(throws: CoreError.self) { try JobScheduler.skillDirectory(home: FileManager.default.temporaryDirectory, job: job) }
    }
}

extension JobSchedulerTests {
    @Test func dueJobsCanOverlapAndMissingSourceCanBeForgotten() throws {
        let home = try temp()
        defer { try? FileManager.default.removeItem(at: home) }
        let scheduler = JobScheduler(home: home)
        let root = home.appendingPathComponent(".gemini/config/sidecars")
        for name in ["first", "second"] {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = Data(#"{"builtin":"schedule","args":["CRON_TZ=UTC * * * * *","agentapi","new-conversation","--","test"]}"#.utf8)
            try data.write(to: dir.appendingPathComponent("sidecar.json"))
        }
        let jobs = try scheduler.report().entries
        #expect(jobs.count == 2)
        for entry in jobs { try scheduler.change(entry.job, .adopt, now: start) }
        let first = DispatchSemaphore(value: 0)
        let second = DispatchSemaphore(value: 0)
        let due = start.addingTimeInterval(60)
        try scheduler.runWorker(clock: { due }) { job, _, _ in
            let isFirst = job.id == "agy:first"
            (isFirst ? first : second).signal()
            let status = (isFirst ? second : first).wait(timeout: .now() + 3)
            return (status == .success ? "overlapped" : "timed out", nil)
        }
        let results = try scheduler.report().entries.map { $0.runs.first?.result }
        #expect(results == ["overlapped", "overlapped"])
        #expect(throws: CoreError.self) { try scheduler.forgetUnavailable("agy:first") }
        try FileManager.default.removeItem(at: root.appendingPathComponent("first"))
        #expect(try scheduler.report().missing["agy:first"] != nil)
        try scheduler.forgetUnavailable("agy:first")
        #expect(try scheduler.report().missing.isEmpty)
    }
}
