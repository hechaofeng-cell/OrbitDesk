import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("Workbench local Notes, Todos, and ZIP backup storage")
struct WorkbenchStorageTests {
    @Test("Round-trips Markdown frontmatter, tags, pinned flag, headings, and [[wikilinks]]")
    func markdownNoteCodecAndLinks() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-wb-notes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        var note = try WorkbenchStorage.createNote(title: "Swift 架构笔记", folder: "工程", workspacePath: dir.path)
        note.tags = ["macOS", "SwiftUI"]
        note.pinned = true
        note.body = """
        # 总览
        参考 [[SSH 配置指南]] 和 [[设计规范|UI 规范]]。
        ## 目录树
        ```swift
        # not a heading
        ```
        ### 细节
        """
        let saved = try WorkbenchStorage.saveNote(note, workspacePath: dir.path)
        #expect(saved.headings.map(\.title) == ["总览", "目录树", "细节"])
        #expect(saved.wikiLinks == ["SSH 配置指南", "设计规范"])

        let reloaded = try WorkbenchStorage.loadAllNotes(workspacePath: dir.path)
        #expect(reloaded.count == 1)
        #expect(reloaded[0].title == "Swift 架构笔记")
        #expect(reloaded[0].folder == "工程")
        #expect(reloaded[0].tags == ["macOS", "SwiftUI"])
        #expect(reloaded[0].pinned == true)
        #expect(reloaded[0].wikiLinks == ["SSH 配置指南", "设计规范"])

        try WorkbenchStorage.deleteNote(relativePath: saved.relativePath, workspacePath: dir.path)
        #expect(try WorkbenchStorage.loadAllNotes(workspacePath: dir.path).isEmpty)
    }

    @Test("Persists Todos atomically and computes subtask progress")
    func todosAndSubtasks() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-wb-todos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let todo = TodoItem(
            title: "完成 Mac 原生版重构",
            notes: "检查签名与快捷键",
            priority: .high,
            projectTag: "OrbitDesk",
            subtasks: [
                TodoSubtask(title: "命令面板", completed: true),
                TodoSubtask(title: "知识笔记", completed: true),
                TodoSubtask(title: "待办清单", completed: false),
                TodoSubtask(title: "ZIP 备份", completed: false)
            ]
        )
        #expect(todo.progress == 0.5)

        try WorkbenchStorage.saveTodos([todo], workspacePath: dir.path)
        let loaded = try WorkbenchStorage.loadTodos(workspacePath: dir.path)
        #expect(loaded.count == 1)
        #expect(loaded[0].title == "完成 Mac 原生版重构")
        #expect(loaded[0].priority == .high)
        #expect(loaded[0].subtasks.count == 4)
        #expect(loaded[0].progress == 0.5)
    }

    @Test("Exports native ZIP backup excluding temp files")
    func nativeZipBackup() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-wb-backup-\(UUID().uuidString)")
        let zipOut = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-backup-\(UUID().uuidString).zip")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: zipOut)
        }

        _ = try WorkbenchStorage.createNote(title: "测试备份", workspacePath: dir.path)
        try WorkbenchStorage.saveTodos([TodoItem(title: "备份校验")], workspacePath: dir.path)
        try Data("ignore".utf8).write(to: dir.appendingPathComponent("scratch.tmp"))

        let stats = try await WorkbenchStorage.exportBackupZip(workspacePath: dir.path, destinationZipPath: zipOut.path)
        #expect(stats.fileCount == 2)
        #expect(stats.sizeBytes > 0)
        let zipHeader = try Data(contentsOf: zipOut).prefix(4)
        #expect(zipHeader == Data([0x50, 0x4B, 0x03, 0x04]))
    }
}
