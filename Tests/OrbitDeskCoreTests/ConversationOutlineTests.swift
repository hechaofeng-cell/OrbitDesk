import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("Conversation turn outline builder and markdown excerpt stripping")
struct ConversationOutlineTests {
    @Test("Builds single-chat turn previews skipping tool/file rows and stripping markdown noise")
    func singleChatOutlineExtraction() {
        let u1 = ChatMessage(role: .user, text: "这里拖入不了文件吗？")
        let t1 = ChatMessage(role: .tool, text: "rg onDrop")
        let a1 = ChatMessage(role: .assistant, text: """
        ### 解决方案
        **纯内存附件直传**，支持 [PromptAttachment.swift](file:///tmp/a.swift) 与 `PDFKit`。
        ```swift
        let hidden = "code fence omitted"
        ```
        - 支持图片与文档
        """)
        let u2 = ChatMessage(
            role: .user,
            text: "",
            attachments: [AttachmentSummary(name: "开题报告.docx", kind: .document, sizeBytes: 1200, detailLabel: "Word")]
        )
        let a2 = ChatMessage(role: .assistant, text: "已收到你的开题报告，下面给出修改建议。")

        let turns = ConversationOutlineBuilder.turns(from: [u1, t1, a1, u2, a2])
        #expect(turns.count == 2)

        #expect(turns[0].id == u1.id)
        #expect(turns[0].index == 1)
        #expect(turns[0].total == 2)
        #expect(turns[0].messageIndex == 0)
        #expect(turns[0].anchorId == "turn-\(u1.id.uuidString)")
        #expect(turns[0].userPrompt == "这里拖入不了文件吗？")
        #expect(turns[0].replyPreview.contains("纯内存附件直传"))
        #expect(turns[0].replyPreview.contains("PromptAttachment.swift"))
        #expect(!turns[0].replyPreview.contains("###"))
        #expect(!turns[0].replyPreview.contains("**"))
        #expect(!turns[0].replyPreview.contains("code fence omitted"))

        #expect(turns[1].id == u2.id)
        #expect(turns[1].index == 2)
        #expect(turns[1].messageIndex == 3)
        #expect(turns[1].userPrompt == "📎 开题报告.docx")
        #expect(turns[1].replyPreview.contains("已收到你的开题报告"))
    }

    @Test("Builds multi-agent collaboration room turn previews with speaker attribution and timestamps")
    func collabRoomOutlineExtraction() {
        let messages: [CollabMessage] = [
            CollabMessage(senderType: .user, senderName: "你", text: "@All 评审开题报告"),
            CollabMessage(senderType: .system, senderName: "协作保护", text: "已切换只读规划"),
            CollabMessage(senderType: .agent, senderName: "Antigravity", text: "建议补充消融实验。"),
            CollabMessage(senderType: .agent, senderName: "Codex", text: "建议统一数据集划分脚本。"),
            CollabMessage(senderType: .user, senderName: "你", text: "第二步怎么落地？"),
            CollabMessage(senderType: .agent, senderName: "Codex", text: "", error: "超时")
        ]

        let turns = ConversationOutlineBuilder.turns(from: messages, timeFormatter: { _ in "14:40" })
        #expect(turns.count == 2)
        #expect(turns[0].index == 1)
        #expect(turns[0].total == 2)
        #expect(turns[0].timestampText == "14:40")
        #expect(turns[0].replyPreview.contains("Antigravity：建议补充消融实验"))
        #expect(turns[0].replyPreview.contains("Codex：建议统一数据集划分脚本"))
        #expect(!turns[0].replyPreview.contains("协作保护"))

        #expect(turns[1].index == 2)
        #expect(turns[1].replyPreview.contains("Codex（错误）：超时"))
    }
}
