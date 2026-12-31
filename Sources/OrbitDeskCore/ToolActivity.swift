import Foundation

/// A provider can send several updates for the same tool call. Only retain a bounded output tail.
public struct ToolActivity: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case command, image, file, search, tool }
    public enum State: String, Codable, Sendable { case running, completed, failed, cancelled, unknown }
    public let key: String?
    public var kind: Kind
    public var title: String
    public var output: String
    public var state: State
    public var milliseconds: Int?
    public var exitCode: Int?

    public init(title: String) {
        self.init(key: nil, kind: .tool, title: title, output: "", status: nil)
    }

    private init(key: String?, kind: Kind, title: String, output: String, status: String?,
                 milliseconds: Int? = nil, exitCode: Int? = nil) {
        self.key = key
        self.kind = kind
        self.title = String(title.prefix(16384))
        self.output = output.utf8.count > 32768 ? "…（仅显示末尾输出）\n" + String(decoding: output.utf8.suffix(32768), as: UTF8.self) : output
        self.milliseconds = milliseconds
        self.exitCode = exitCode
        switch status {
        case "failed", "declined", "error": state = .failed
        case "cancelled", "canceled", "interrupted": state = .cancelled
        case "inProgress", "pending", "in_progress", "running": state = .running
        case "completed", "success": state = .completed
        default: state = exitCode == 0 ? .completed : .unknown
        }
        if let exitCode, exitCode != 0, state != .cancelled { state = .failed }
    }

    public static func codex(_ item: [String: Any], started: Bool = false) -> Self? {
        let kind: Kind
        let title: String
        switch item["type"] as? String {
        case "commandExecution":
            kind = .command
            title = item["command"] as? String ?? ""
        case "imageView":
            kind = .image
            title = item["path"] as? String ?? ""
        case "webSearch":
            kind = .search
            title = item["query"] as? String ?? "网页搜索"
        case "mcpToolCall", "dynamicToolCall":
            kind = .tool
            title = AgentProtocolParser.toolTitle(from: item) ?? item["tool"] as? String ?? "工具调用"
        default: return nil
        }
        return Self(key: item["id"] as? String, kind: kind, title: title,
                    output: item["aggregatedOutput"] as? String ?? "",
                    status: started ? "inProgress" : item["status"] as? String,
                    milliseconds: item["durationMs"] as? Int, exitCode: item["exitCode"] as? Int)
    }

    public static func acp(_ update: [String: Any]) -> Self {
        let input = update["rawInput"] as? [String: Any]
        let command = input?["command"] as? String
        let kind: Kind
        switch update["kind"] as? String {
        case "execute": kind = .command
        case "search": kind = .search
        case "edit": kind = .file
        default: kind = command == nil ? .tool : .command
        }
        let blocks = update["content"] as? [[String: Any]] ?? []
        let text = blocks.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }.joined(separator: "\n")
        return Self(key: update["toolCallId"] as? String, kind: kind,
                    title: command ?? update["title"] as? String ?? "",
                    output: text, status: update["status"] as? String)
    }

    public func merging(_ next: Self) -> Self {
        var value = next
        if value.title.isEmpty || (kind == .command && value.kind == .tool) { value.title = title }
        if value.kind == .tool { value.kind = kind }
        if value.output.isEmpty { value.output = output }
        return value
    }
}

extension Array where Element == ChatMessage {
    public mutating func recordTool(_ activity: ToolActivity) {
        if let key = activity.key, !key.isEmpty,
           let i = lastIndex(where: { $0.role == .user || $0.activity?.key == key }), self[i].role == .tool,
           let previous = self[i].activity {
            let combined = previous.merging(activity)
            self[i].activity = combined
            self[i].text = combined.title
        } else {
            var message = ChatMessage(role: .tool, text: activity.title)
            message.activity = activity
            append(message)
        }
    }
}

extension ToolActivity {
    public static func shellBody(_ raw: String) -> String {
        let parts = raw.split(separator: " ", maxSplits: 2)
        guard parts.count == 3, ["bash", "zsh", "sh"].contains((String(parts[0]) as NSString).lastPathComponent),
              ["-c", "-lc"].contains(parts[1]) else { return raw }
        let body = parts[2]
        guard let quote = body.first, quote == body.last, quote == "'" || quote == "\"" else { return raw }
        return String(body.dropFirst().dropLast())
    }
}
