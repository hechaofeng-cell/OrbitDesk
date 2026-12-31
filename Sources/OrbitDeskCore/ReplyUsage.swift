import Foundation

/// Cached input and reasoning output are subsets, never added to the total twice.
public struct ReplyUsage: Codable, Hashable, Sendable {
    public let input: Int
    public let output: Int
    public let cached: Int?
    public let reasoning: Int?
    public let total: Int
    public var seconds: Double?
    public var excludedToolSeconds: Double = 0

    public var rate: Double? {
        guard let seconds, seconds > 0.05, seconds.isFinite, output > 0 else { return nil }
        return Double(output) / seconds
    }

    init?(_ fields: [String: Any]) {
        func number(_ names: String...) -> Int? {
            for key in names {
                if let value = fields[key] as? Int, (0...1_000_000_000_000).contains(value) { return value }
            }
            return nil
        }
        guard let i = number("inputTokens","input_tokens","prompt_tokens"),
              let o = number("outputTokens","output_tokens","completion_tokens") else { return nil }
        input = i
        output = o
        cached = number("cachedInputTokens","cached_input_tokens","cachedReadTokens","cache_read_tokens")
            ?? (fields["prompt_tokens_details"] as? [String: Int])?["cached_tokens"].flatMap { (0...i).contains($0) ? $0 : nil }
        reasoning = number("reasoningOutputTokens","reasoning_output_tokens","thoughtTokens","thinking_tokens")
            ?? (fields["completion_tokens_details"] as? [String: Int])?["reasoning_tokens"].flatMap { (0...o).contains($0) ? $0 : nil }
        total = number("totalTokens","total_tokens") ?? (i + o)
    }

    mutating func setTime(_ elapsed: Double, tools: Double = 0) {
        guard elapsed > 0, elapsed.isFinite else { return }
        excludedToolSeconds = tools > 0 && tools < elapsed ? tools : 0
        seconds = elapsed - excludedToolSeconds
    }
}

struct TurnMeter {
    private(set) var usage: ReplyUsage?
    private var previous: ReplyUsage?
    private var active = Set<String>()
    private var toolStart: Double = 0
    private var toolSeconds: Double = 0
    private var start: Double = 0

    mutating func begin(at now: Double = ProcessInfo.processInfo.systemUptime) {
        start = now
    }

    mutating func tool(_ id: String, started: Bool, at now: Double = ProcessInfo.processInfo.systemUptime) {
        guard !id.isEmpty else { return }
        if started {
            if active.isEmpty { toolStart = now }
            active.insert(id)
        } else if active.remove(id) != nil && active.isEmpty {
            toolSeconds += max(0, now - toolStart)
        }
    }

    mutating func record(_ packet: [String: Any]) {
        let last = (packet["last"] ?? packet["last_token_usage"]) as? [String: Any]
        let total = (packet["total"] ?? packet["total_token_usage"]) as? [String: Any]
        guard let last, let sample = ReplyUsage(last) else { return }
        let cumulative = total.flatMap(ReplyUsage.init)
        if let cumulative, cumulative == previous { return }
        defer { previous = cumulative }
        guard let old = usage else { usage = sample; return }
        // The first cumulative value also includes earlier turns. Count only the first
        // sample plus increments observed since that baseline, including tool round trips.
        func add(_ base: Int, _ current: Int?, _ before: Int?, _ fallback: Int) -> Int {
            if let current, let before, current >= before { return base + current - before }
            return base + fallback
        }
        var values = [
            "inputTokens": add(old.input, cumulative?.input, previous?.input, sample.input),
            "outputTokens": add(old.output, cumulative?.output, previous?.output, sample.output),
            "totalTokens": add(old.total, cumulative?.total, previous?.total, sample.total)
        ]
        if let cache = sample.cached {
            let base = old.cached ?? 0
            values["cachedInputTokens"] = add(base, cumulative?.cached, previous?.cached, cache)
        } else { values["cachedInputTokens"] = old.cached }
        if let reasoning = sample.reasoning {
            let base = old.reasoning ?? 0
            values["reasoningOutputTokens"] = add(base, cumulative?.reasoning, previous?.reasoning, reasoning)
        } else { values["reasoningOutputTokens"] = old.reasoning }
        usage = ReplyUsage(values)
    }

    func finish(at now: Double = ProcessInfo.processInfo.systemUptime) -> ReplyUsage? {
        var result = usage
        result?.setTime(now - start, tools: toolSeconds + (active.isEmpty ? 0 : now - toolStart))
        return result
    }
}

extension ReplyUsage {
    /// The local thread/read response has no usage fields. Match completed turns by ID
    /// from a bounded tail of the local rollout, without persisting any chat text.
    public static func attachLocalHistory(to messages: inout [ChatMessage], threadID: String) {
        guard UUID(uuidString: threadID) != nil, messages.contains(where: { $0.turn != nil }) else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = home.appendingPathComponent(".codex")
        guard let rows = try? JobDiscovery(home: home).query(root.appendingPathComponent("state_5.sqlite"),
                  "SELECT rollout_path FROM threads WHERE id='\(threadID)'"),
              let path = rows.first?.first else { return }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard ["sessions","archived_sessions"].contains(where: {
                  file.path.hasPrefix(root.appendingPathComponent($0).resolvingSymlinksInPath().path + "/")
              }), file.lastPathComponent.contains(threadID), file.pathExtension == "jsonl",
              let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        let limit = 8 * 1024 * 1024
        guard let length = try? handle.seekToEnd() else { return }
        do { try handle.seek(toOffset: length > limit ? length - UInt64(limit) : 0) } catch { return }
        guard let data = try? handle.read(upToCount: limit) else { return }
        var results = history(data)
        for i in messages.indices.reversed() where messages[i].role == .assistant {
            if let id = messages[i].turn, let value = results.removeValue(forKey: id) {
                messages[i].usage = value
            }
        }
    }

    static func history(_ data: Data) -> [String: ReplyUsage] {
        var results = [String: ReplyUsage]()
        var turn: String?
        var meter = TurnMeter()
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            defer { start = end + 1 }
            let prefix = String(decoding: data[start..<min(end,start + 200)], as: UTF8.self)
            guard prefix.contains("event_msg"), prefix.contains("token_count") || prefix.contains("task_started") || prefix.contains("task_complete"),
                  let row = try? JSONSerialization.jsonObject(with: data[start..<end]) as? [String: Any],
                  let event = row["payload"] as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "task_started":
                turn = event["turn_id"] as? String
                meter = TurnMeter()
            case "token_count":
                if turn != nil, let info = event["info"] as? [String: Any] { meter.record(info) }
            case "task_complete":
                if let id = turn, id == event["turn_id"] as? String, var value = meter.usage {
                    if let ms = event["duration_ms"] as? Double { value.setTime(ms / 1000) }
                    results[id] = value
                }
                turn = nil
            default: break
            }
        }
        return results
    }
}
