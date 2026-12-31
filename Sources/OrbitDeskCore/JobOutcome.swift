import Foundation

enum JobOutcome {
    static func parse(_ output: Data, code: Int32, fallback: String?) -> (String, String?) {
        var thread = fallback
        var message = ""
        var failed = false
        for line in output.split(separator: 10) {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if let kind = (event["event"] ?? event["type"]) as? String {
                let payload = event["message"] as? [String: Any]
                let result = event["result"] as? [String: Any]
                let identifier = event["conversation_id"] ?? event["session_id"] ?? event["conversationId"] ?? result?["conversation_id"]
                if !kind.contains("."), let id = identifier as? String, UUID(uuidString: id) != nil { thread = id }
                if kind == "error" || event["is_error"] as? Bool == true || result?["is_error"] as? Bool == true {
                    failed = true
                }
                if kind == "result" {
                    let text = (event["result"] as? String) ?? (result?["text"] as? String) ?? (event["response"] as? String)
                    if let text, !text.isEmpty { message = text }
                } else if kind == "assistant" || payload?["role"] as? String == "assistant" {
                    if let text = payload?["content"] as? String { message += text }
                    if let blocks = payload?["content"] as? [[String: Any]] {
                        message += blocks.compactMap { $0["text"] as? String }.joined()
                    }
                }
            }
            switch event["type"] as? String {
            case "thread.started":
                if let id = event["thread_id"] as? String, UUID(uuidString: id) != nil { thread = id }
            case "turn.failed": failed = true
            case "item.completed":
                if let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message" {
                    message = item["text"] as? String ?? ""
                }
            default: break
            }
        }
        if code != 0 { return ("CLI 失败 · 退出码 \(code)", thread) }
        if failed { return ("模型执行失败", thread) }
        return (summary(message), thread)
    }

    static func summary(_ message: String) -> String {
        let text = message.lowercased()
        if ["生成失败", "任务失败", "执行失败", "未创建", "未生成", "未完成", "已中止", "❌", "failed to"].contains(where: text.contains) {
            return "回复报告异常 · 请核对"
        }
        return "进程已退出 · 结果待核实"
    }
}

extension JobScheduler {
    /// Read only on explicit request. Never copy the conversation into jobs.json.
    public static func reply(for run: JobRun, threadID: String) throws -> String {
        let missing = CoreError("未匹配到唯一的执行回复，请打开原会话查看。")
        guard UUID(uuidString: threadID) != nil, let finish = run.finished else { throw missing }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = home.appendingPathComponent(".codex")
        let rows = try JobDiscovery(home: home).query(root.appendingPathComponent("state_5.sqlite"),
            "SELECT rollout_path FROM threads WHERE id='\(threadID)'")
        guard let path = rows.first?.first else { throw missing }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.appendingPathComponent("sessions").resolvingSymlinksInPath().path + "/"),
              file.lastPathComponent.contains(threadID), file.pathExtension == "jsonl" else { throw missing }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        let cap: UInt64 = 32 * 1024 * 1024
        try handle.seek(toOffset: length > cap ? length - cap : 0)
        guard let data = try handle.read(upToCount: Int(cap)) else { throw missing }
        return try extractReply(data, start: run.started, end: finish)
    }

    static func extractReply(_ data: Data, start: Date, end: Date) throws -> String {
        let iso = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions.insert(.withFractionalSeconds)
        var started = Set<String>()
        var replies = [String]()
        for line in data.split(separator: 10) {
            let prefix = String(decoding: line.prefix(256), as: UTF8.self)
            guard prefix.contains("task_started") || prefix.contains("task_complete"),
                  let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let raw = record["timestamp"] as? String, let date = precise.date(from: raw) ?? iso.date(from: raw),
                  date >= start, date <= end, record["type"] as? String == "event_msg",
                  let payload = record["payload"] as? [String: Any], let id = payload["turn_id"] as? String else { continue }
            if payload["type"] as? String == "task_started" { started.insert(id) }
            if payload["type"] as? String == "task_complete", started.contains(id),
               let text = payload["last_agent_message"] as? String, !text.isEmpty { replies.append(text) }
        }
        guard started.count == 1, replies.count == 1 else { throw CoreError("无法唯一匹配这次执行，请查看原会话。") }
        return replies[0]
    }
}
