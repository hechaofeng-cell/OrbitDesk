import Foundation
import Testing
@testable import OrbitDeskCore

struct NoteFolderTests {
    @Test func emptyFolderAndMoveRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = try WorkbenchStorage.createNoteFolder("  项目 A  ", workspacePath: root.path)
        #expect(name == "项目 A")
        let library = try WorkbenchStorage.loadNoteLibrary(workspacePath: root.path)
        #expect(library.notes.isEmpty)
        #expect(library.folders == [name])
        let note = try WorkbenchStorage.createNote(folder: name, workspacePath: root.path)
        let original = try Data(contentsOf: root.appendingPathComponent("notes/" + note.relativePath))
        let moved = try WorkbenchStorage.moveNote(note, to: "", workspacePath: root.path)
        #expect(moved.folder.isEmpty)
        let restored = try WorkbenchStorage.moveNote(moved, to: name, workspacePath: root.path)
        #expect(restored == note)
        let saved = try Data(contentsOf: root.appendingPathComponent("notes/" + restored.relativePath))
        #expect(saved == original)
        let reloaded = try WorkbenchStorage.loadAllNotes(workspacePath: root.path)
        #expect(reloaded.map(\.folder) == [name])
    }

    @Test func rejectUnsafePathsAndCollisions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = try WorkbenchStorage.createNoteFolder("工作", workspacePath: root.path)
        for invalid in [" ", "../外部", "a/b", ".隐藏", name, "全部"] {
            #expect(throws: (any Error).self) {
                try WorkbenchStorage.createNoteFolder(invalid, workspacePath: root.path)
            }
        }
        let note = try WorkbenchStorage.createNote(workspacePath: root.path)
        _ = try WorkbenchStorage.createNote(folder: name, workspacePath: root.path)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("notes/link"), withDestinationURL: root)
        for target in [name, "..", "link", "/tmp"] {
            #expect(throws: (any Error).self) {
                try WorkbenchStorage.moveNote(note, to: target, workspacePath: root.path)
            }
        }
        let library = try WorkbenchStorage.loadNoteLibrary(workspacePath: root.path)
        #expect(library.notes.count == 2)
        #expect(library.folders == [name])
    }
}
