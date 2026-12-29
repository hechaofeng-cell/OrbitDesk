import AppKit
import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("In-memory inline attachments and multimodal protocol encoding")
struct PromptAttachmentTests {
    @Test("Loads text, PNG image, RTF, and DOCX attachments purely in memory and rejects folders/binaries")
    @MainActor
    func loadVariousAttachmentFormats() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-att-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Plain Markdown / code text
        let mdURL = dir.appendingPathComponent("notes.md")
        try "# 开题报告\n核心创新点与实验设计".write(to: mdURL, atomically: true, encoding: .utf8)
        let mdAtt = try PromptAttachmentLoader.load(from: mdURL)
        #expect(mdAtt.kind == .text)
        #expect(mdAtt.extractedText?.contains("核心创新点") == true)
        #expect(mdAtt.imageBase64 == nil)

        // 2. Real PNG image
        let img = NSImage(size: NSSize(width: 32, height: 24))
        img.lockFocus()
        NSColor.systemBlue.setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: 32, height: 24))
        img.unlockFocus()
        let pngURL = dir.appendingPathComponent("chart.png")
        let tiff = try #require(img.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let pngData = try #require(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: pngURL)

        let imgAtt = try PromptAttachmentLoader.load(from: pngURL)
        #expect(imgAtt.kind == .image)
        #expect(imgAtt.mimeType == "image/png")
        #expect(imgAtt.imageBase64?.isEmpty == false)
        #expect(imgAtt.imageDataURI?.hasPrefix("data:image/png;base64,") == true)
        #expect(imgAtt.thumbnailData != nil)

        let pastedAtt = try PromptAttachmentLoader.loadFromImage(img, suggestedName: "剪贴板图片-1.png")
        #expect(pastedAtt.kind == .image)
        #expect(pastedAtt.name == "剪贴板图片-1.png")

        // 3. Real DOCX written via AppKit Office Open XML exporter
        let sampleAttr = NSAttributedString(string: "第一章 研究背景\n本文提出一种轻量级协作架构。")
        let docxData = try sampleAttr.data(
            from: NSRange(location: 0, length: sampleAttr.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]
        )
        let docxURL = dir.appendingPathComponent("开题报告.docx")
        try docxData.write(to: docxURL)
        let docxAtt = try PromptAttachmentLoader.load(from: docxURL)
        #expect(docxAtt.kind == .document)
        #expect(docxAtt.extractedText?.contains("研究背景") == true)
        #expect(docxAtt.extractedText?.contains("轻量级协作架构") == true)

        // 4. Real RTF document
        let rtfData = try sampleAttr.data(
            from: NSRange(location: 0, length: sampleAttr.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
        let rtfURL = dir.appendingPathComponent("summary.rtf")
        try rtfData.write(to: rtfURL)
        let rtfAtt = try PromptAttachmentLoader.load(from: rtfURL)
        #expect(rtfAtt.kind == .document)
        #expect(rtfAtt.extractedText?.contains("研究背景") == true)

        // 5. Reject directory & unsupported binary
        #expect(throws: CoreError.self) {
            _ = try PromptAttachmentLoader.load(from: dir)
        }
        let binURL = dir.appendingPathComponent("archive.zip")
        try Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00, 0x01]).write(to: binURL)
        #expect(throws: CoreError.self) {
            _ = try PromptAttachmentLoader.load(from: binURL)
        }
    }

    @Test("Formats Codex, Antigravity ACP, and OpenAI multimodal payloads cleanly without remote disk paths")
    func protocolFormattingAndLegacyCodable() throws {
        let docAtt = PromptAttachment(
            name: "开题报告.docx",
            kind: .document,
            mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            sizeBytes: 2048,
            detailLabel: "Word · 2.0 KB",
            extractedText: "这是开题报告正文。"
        )
        let imgAtt = PromptAttachment(
            name: "diagram.png",
            kind: .image,
            mimeType: "image/png",
            sizeBytes: 1024,
            detailLabel: "PNG · 100×80 · 1.0 KB",
            imageBase64: "AAAA"
        )

        // Codex turn/start input array
        let codexInputs = PromptAttachmentFormatter.codexUserInputs(
            userMessage: "请给出修改建议",
            attachments: [docAtt, imgAtt]
        )
        #expect(codexInputs.count == 2)
        #expect((codexInputs[0]["type"] as? String) == "text")
        let codexText = (codexInputs[0]["text"] as? String) ?? ""
        #expect(codexText.contains("请给出修改建议"))
        #expect(codexText.contains("<attached_file name=\"开题报告.docx\""))
        #expect(codexText.contains("这是开题报告正文。"))
        #expect((codexInputs[1]["type"] as? String) == "image")
        #expect((codexInputs[1]["url"] as? String) == "data:image/png;base64,AAAA")

        // Antigravity ACP session/prompt content array
        let acpBlocks = PromptAttachmentFormatter.acpPromptBlocks(
            userMessage: "",
            attachments: [docAtt, imgAtt]
        )
        #expect(acpBlocks.count == 2)
        #expect((acpBlocks[0]["type"] as? String) == "text")
        #expect(((acpBlocks[0]["text"] as? String) ?? "").contains("请查看并分析附带的文件内容"))
        #expect((acpBlocks[1]["type"] as? String) == "image")
        #expect((acpBlocks[1]["mimeType"] as? String) == "image/png")
        #expect((acpBlocks[1]["data"] as? String) == "AAAA")

        // OpenAI text-only vs multimodal
        let textOnly = PromptAttachmentFormatter.openAIUserContent(userMessage: "检查", attachments: [docAtt])
        #expect(textOnly is String)
        let multimodal = PromptAttachmentFormatter.openAIUserContent(userMessage: "看图", attachments: [docAtt, imgAtt])
        let arr = try #require(multimodal as? [[String: Any]])
        #expect(arr.count == 2)
        #expect((arr[1]["type"] as? String) == "image_url")

        // Backwards compatibility for legacy ChatMessage & CollabMessage JSON lacking `attachments`
        let legacyChatJSON = #"{"id":"11111111-1111-1111-1111-111111111111","role":"user","text":"hello"}"#
        let decodedChat = try JSONDecoder().decode(ChatMessage.self, from: Data(legacyChatJSON.utf8))
        #expect(decodedChat.attachments.isEmpty)

        let legacyCollabJSON = #"{"id":"22222222-2222-2222-2222-222222222222","senderType":"user","senderName":"你","text":"hi","tools":[],"files":[],"mentionedProfileIds":[],"status":""}"#
        let decodedCollab = try JSONDecoder().decode(CollabMessage.self, from: Data(legacyCollabJSON.utf8))
        #expect(decodedCollab.attachments.isEmpty)
    }
}
