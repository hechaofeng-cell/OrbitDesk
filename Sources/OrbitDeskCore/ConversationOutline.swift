import Foundation

/// Summary of one conversational turn (user prompt + assistant/agent reply excerpt) used by the floating timeline rail.
public struct ConversationTurnPreview: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var index: Int          // 1-based turn index
    public var total: Int          // total turns in conversation
    public var messageIndex: Int   // 0-based index of the user message in the full messages array
    public var userPrompt: String
    public var replyPreview: String
    public var timestampText: String

    public var anchorId: String {
        "turn-\(id.uuidString)"
    }

    public init(
        id: UUID,
        index: Int,
        total: Int,
        messageIndex: Int,
        userPrompt: String,
        replyPreview: String,
        timestampText: String = ""
    ) {
        self.id = id
        self.index = index
        self.total = total
        self.messageIndex = messageIndex
        self.userPrompt = userPrompt
        self.replyPreview = replyPreview
        self.timestampText = timestampText
    }
}

public enum ConversationOutlineBuilder {
    /// Extracts turn previews from a single-agent `ChatMessage` transcript.
    public static func turns(from messages: [ChatMessage]) -> [ConversationTurnPreview] {
        var rawTurns: [(id: UUID, messageIndex: Int, userPrompt: String, replyParts: [String])] = []

        for (idx, msg) in messages.enumerated() {
            switch msg.role {
            case .user:
                let promptText = formatUserPrompt(text: msg.text, attachments: msg.attachments)
                rawTurns.append((id: msg.id, messageIndex: idx, userPrompt: promptText, replyParts: []))
            case .assistant:
                guard !rawTurns.isEmpty else { continue }
                let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("::browser-complete{title=\"") { continue }
                rawTurns[rawTurns.count - 1].replyParts.append(trimmed)
            case .notice, .tool, .file:
                continue
            }
        }

        let total = rawTurns.count
        return rawTurns.enumerated().map { offset, item in
            let combinedReply = item.replyParts.joined(separator: " ")
            return ConversationTurnPreview(
                id: item.id,
                index: offset + 1,
                total: total,
                messageIndex: item.messageIndex,
                userPrompt: item.userPrompt,
                replyPreview: plainExcerpt(from: combinedReply, maxChars: 170),
                timestampText: ""
            )
        }
    }

    /// Extracts turn previews from a multi-agent `CollabMessage` room transcript.
    public static func turns(
        from messages: [CollabMessage],
        timeFormatter: (Date) -> String = defaultTimeText
    ) -> [ConversationTurnPreview] {
        var rawTurns: [(id: UUID, messageIndex: Int, userPrompt: String, replyParts: [String], createdAt: Date)] = []

        for (idx, msg) in messages.enumerated() {
            switch msg.senderType {
            case .user:
                let promptText = formatUserPrompt(text: msg.text, attachments: msg.attachments)
                rawTurns.append((
                    id: msg.id,
                    messageIndex: idx,
                    userPrompt: promptText,
                    replyParts: [],
                    createdAt: msg.createdAt
                ))
            case .agent:
                guard !rawTurns.isEmpty else { continue }
                let body = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    let prefix = msg.senderName.isEmpty ? "" : "\(msg.senderName)："
                    rawTurns[rawTurns.count - 1].replyParts.append(prefix + body)
                } else if let err = msg.error, !err.isEmpty {
                    rawTurns[rawTurns.count - 1].replyParts.append("\(msg.senderName)（错误）：\(err)")
                }
            case .system:
                continue
            }
        }

        let total = rawTurns.count
        return rawTurns.enumerated().map { offset, item in
            let combinedReply = item.replyParts.joined(separator: " · ")
            return ConversationTurnPreview(
                id: item.id,
                index: offset + 1,
                total: total,
                messageIndex: item.messageIndex,
                userPrompt: item.userPrompt,
                replyPreview: plainExcerpt(from: combinedReply, maxChars: 170),
                timestampText: timeFormatter(item.createdAt)
            )
        }
    }

    /// Strips common Markdown punctuation into a clean, readable prose excerpt for hover preview cards.
    public static func plainExcerpt(from markdown: String, maxChars: Int = 170) -> String {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var lines: [String] = []
        var inCodeFence = false
        for rawLine in trimmed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }
            if line.isEmpty || line == "---" || line == "***" { continue }

            var cleaned = line
            // Strip leading markdown heading markers (#, ##, ###) and quote markers (>)
            while cleaned.hasPrefix("#") || cleaned.hasPrefix(">") {
                cleaned.removeFirst()
                cleaned = cleaned.trimmingCharacters(in: .whitespaces)
            }
            // Strip bullet prefixes
            if cleaned.hasPrefix("- ") || cleaned.hasPrefix("* ") || cleaned.hasPrefix("• ") {
                cleaned = String(cleaned.dropFirst(2))
            }
            if !cleaned.isEmpty {
                lines.append(cleaned)
            }
            if lines.count >= 12 { break }
        }

        var text = lines.joined(separator: " ")
        // Replace markdown links [label](url) -> label
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1", options: .regularExpression)
        // Strip inline bold/italic/code markers
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        // Collapse repeated whitespace
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard text.count > maxChars else { return text }
        return String(text.prefix(maxChars)) + "…"
    }

    private static func formatUserPrompt(text: String, attachments: [AttachmentSummary]) -> String {
        let cleaned = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            return cleaned.count > 120 ? String(cleaned.prefix(120)) + "…" : cleaned
        }
        if !attachments.isEmpty {
            let names = attachments.prefix(2).map(\.name).joined(separator: "、")
            let suffix = attachments.count > 2 ? " 等 \(attachments.count) 个附件" : ""
            return "📎 \(names)\(suffix)"
        }
        return "（空消息）"
    }

    private static let todayFormat = timestampFormat("HH:mm")
    private static let earlierFormat = timestampFormat("M/d HH:mm")

    private static func timestampFormat(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = pattern
        return formatter
    }

    public static func defaultTimeText(_ date: Date) -> String {
        let formatter = Calendar.current.isDateInToday(date) ? todayFormat : earlierFormat
        return formatter.string(from: date)
    }
}
