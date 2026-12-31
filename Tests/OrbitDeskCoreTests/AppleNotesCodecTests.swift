import AppKit
import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("Apple Notes bidirectional HTML/Markdown codec, conflict resolution, and frontmatter")
struct AppleNotesCodecTests {
    @Test("Round-trips Markdown <-> Apple Notes HTML without duplicating the title")
    func markdownHTMLRoundTrip() {
        let title = "开题答辩要点"
        let markdown = """
        ## 研究动机
        这是 **核心结论** 和 `OrbitDesk` 笔记，参考 [官网](https://02123456.xyz)。

        - 第一条要点
        - 第二条要点

        1. 准备数据
        2. 跑消融实验

        > 评委可能会问泛化能力

        ```
        swift test --filter AppleNotes
        ```
        """

        let html = AppleNotesCodec.markdownToAppleNotesHTML(title: title, body: markdown)
        #expect(html.contains("<h1>开题答辩要点</h1>"))
        #expect(html.contains("<b>核心结论</b>"))
        #expect(html.contains("<code>OrbitDesk</code>"))
        #expect(html.contains("<ul><li>第一条要点</li><li>第二条要点</li></ul>"))
        #expect(html.contains("<ol><li>准备数据</li><li>跑消融实验</li></ol>"))
        #expect(html.contains("<pre"))

        let roundTripped = AppleNotesCodec.appleNotesHTMLToMarkdown(html: html, fallbackTitle: title)
        #expect(roundTripped.title == title)
        // Title must not be duplicated into body
        #expect(!roundTripped.body.hasPrefix("开题答辩要点"))
        #expect(roundTripped.body.contains("**核心结论**"))
        #expect(roundTripped.body.contains("`OrbitDesk`"))
        #expect(roundTripped.body.contains("[官网](https://02123456.xyz)"))
        #expect(roundTripped.body.contains("- 第一条要点"))
        #expect(roundTripped.body.contains("1. 准备数据"))
        #expect(roundTripped.body.contains("2. 跑消融实验"))
        #expect(roundTripped.body.contains("> 评委可能会问泛化能力"))
        #expect(roundTripped.body.contains("swift test --filter AppleNotes"))
    }

    @Test("Decides push, pull, up-to-date, and two-way conflict copies safely")
    func threeWaySyncDecisions() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let t1 = t0.addingTimeInterval(30)
        let t2 = t0.addingTimeInterval(90)

        // Identical content -> upToDate
        #expect(
            AppleNotesCodec.decideSync(
                localTitle: "笔记", localBody: "第一行\n", localUpdatedAt: t2,
                remoteTitle: "笔记", remoteBody: "第一行", remoteUpdatedAt: t1,
                lastSyncedAt: t0
            ) == .upToDate
        )

        // Only local changed -> push
        #expect(
            AppleNotesCodec.decideSync(
                localTitle: "笔记", localBody: "本地新版", localUpdatedAt: t1,
                remoteTitle: "笔记", remoteBody: "旧版", remoteUpdatedAt: t0,
                lastSyncedAt: t0
            ) == .pushToAppleNotes
        )

        // Only remote changed -> pull
        #expect(
            AppleNotesCodec.decideSync(
                localTitle: "笔记", localBody: "旧版", localUpdatedAt: t0,
                remoteTitle: "笔记", remoteBody: "手机端新版", remoteUpdatedAt: t1,
                lastSyncedAt: t0
            ) == .pullFromAppleNotes
        )

        // Both diverged, local newer -> keep local and preserve remote copy
        #expect(
            AppleNotesCodec.decideSync(
                localTitle: "笔记", localBody: "本地修改", localUpdatedAt: t2,
                remoteTitle: "笔记", remoteBody: "手机修改", remoteUpdatedAt: t1,
                lastSyncedAt: t0
            ) == .conflictKeepLocalAndSaveRemoteCopy
        )

        // Both diverged, remote newer -> keep remote and preserve local copy
        #expect(
            AppleNotesCodec.decideSync(
                localTitle: "笔记", localBody: "本地修改", localUpdatedAt: t1,
                remoteTitle: "笔记", remoteBody: "手机修改", remoteUpdatedAt: t2,
                lastSyncedAt: t0
            ) == .conflictKeepRemoteAndSaveLocalCopy
        )
    }

    @Test("Frontmatter persists Apple Notes link only for linked notes and stays clean for standalone notes")
    func frontmatterAppleNotesLinkPersistence() {
        let standalone = NoteItem(relativePath: "local.md", title: "纯本地笔记", body: "仅留在 OrbitDesk")
        let rawStandalone = WorkbenchStorage.serializeMarkdownNote(standalone)
        #expect(!rawStandalone.contains("appleNoteId"))
        let parsedStandalone = WorkbenchStorage.parseMarkdownNote(raw: rawStandalone, relativePath: "local.md")
        #expect(parsedStandalone.isLinkedToAppleNotes == false)

        let syncedAt = Date(timeIntervalSince1970: 1_800_000_500)
        let linked = NoteItem(
            relativePath: "synced.md",
            title: "联动备忘录",
            body: "双端同步正文",
            appleNoteId: "x-coredata://1234/ICNote/p42",
            appleNoteSyncedAt: syncedAt
        )
        let rawLinked = WorkbenchStorage.serializeMarkdownNote(linked)
        #expect(rawLinked.contains("appleNoteId: \"x-coredata://1234/ICNote/p42\""))
        let parsedLinked = WorkbenchStorage.parseMarkdownNote(raw: rawLinked, relativePath: "synced.md")
        #expect(parsedLinked.isLinkedToAppleNotes == true)
        #expect(parsedLinked.appleNoteId == "x-coredata://1234/ICNote/p42")
        #expect(parsedLinked.appleNoteSyncedAt != nil)
    }

    @Test("Saves note images to workspace assets, resolves safely, and embeds them into Apple Notes HTML")
    @MainActor
    func noteImagesStorageAndAppleNotesEmbedding() throws {
        let wsDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-note-img-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: wsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: wsDir) }

        let img = NSImage(size: NSSize(width: 24, height: 24))
        img.lockFocus()
        NSColor.systemPurple.setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: 24, height: 24))
        img.unlockFocus()

        let saved = try WorkbenchStorage.saveNoteImage(img, suggestedName: "截屏2026-12-29 14.33.35 (2)", workspacePath: wsDir.path)
        #expect(saved.relativePath.hasPrefix("assets/"))
        #expect(saved.relativePath.hasSuffix(".png"))
        #expect(!saved.relativePath.contains(" "))
        #expect(!saved.relativePath.contains("("))
        #expect(saved.altText == "截屏2026-12-29 14.33.35 (2)")

        // Parser must also preserve existing paths containing spaces and parentheses
        let legacyLine = "![截屏2026-12-29 14.33.35 (2)](assets/20261229-161641-13bcc3-截屏2026-12-29 14.33.35 (2).png)"
        let parsedLegacy = try #require(WorkbenchStorage.parseMarkdownImageLine(legacyLine))
        #expect(parsedLegacy.alt == "截屏2026-12-29 14.33.35 (2)")
        #expect(parsedLegacy.source == "assets/20261229-161641-13bcc3-截屏2026-12-29 14.33.35 (2).png")

        let titledLine = #"![图](assets/my chart.png "实验对比")"#
        let parsedTitled = try #require(WorkbenchStorage.parseMarkdownImageLine(titledLine))
        #expect(parsedTitled.source == "assets/my chart.png")

        let resolved = WorkbenchStorage.resolveNoteImageURL(saved.relativePath, workspacePath: wsDir.path)
        #expect(resolved != nil)
        #expect(FileManager.default.fileExists(atPath: resolved!.path))

        // Path traversal must be rejected
        let escaped = WorkbenchStorage.resolveNoteImageURL("../../etc/passwd", workspacePath: wsDir.path)
        #expect(escaped == nil)

        let md = """
        实验对比：

        ![实验图](\(saved.relativePath))
        ![在线图](https://example.com/chart.png)
        """
        let refs = WorkbenchStorage.extractReferencedImagePaths(from: md)
        #expect(refs == [saved.relativePath, "https://example.com/chart.png"])

        let html = AppleNotesCodec.markdownToAppleNotesHTML(
            title: "图文笔记",
            body: md,
            assetBaseDirectory: wsDir.path
        )
        #expect(html.contains("<img src=\"data:image/png;base64,"))
        #expect(html.contains("<img src=\"https://example.com/chart.png\""))

        let pulled = AppleNotesCodec.appleNotesHTMLToMarkdown(html: html, fallbackTitle: "图文笔记", localBody: md, assetBaseDirectory: wsDir.path)
        #expect(AppleNotesCodec.preservesLocalImages(from: md, in: pulled.body))
        #expect(!AppleNotesCodec.preservesLocalImages(from: md, in: "[图片]"))
        #expect(pulled.body.contains("![在线图](https://example.com/chart.png)"))
    }
}
