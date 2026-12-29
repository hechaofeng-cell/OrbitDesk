import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("Project file safety, editing, and document text utilities")
struct ProjectFileServiceTests {
    @Test("Normalizes Markdown links, file URIs, and source line references")
    func fileLinks() {
        #expect(DocumentText.fileLink("file:///tmp/a%20b.md#L3") == "/tmp/a b.md")
        #expect(DocumentText.fileLink("src/test.ts:14:1") == "src/test.ts")
        #expect(DocumentText.fileLink("javascript:alert(1)").isEmpty)
        #expect(DocumentText.isInlineFileReference("笔记.md"))
        #expect(DocumentText.isInlineFileReference("App.swift:42"))
    }

    @Test("Splits large documents without losing data or splitting CRLF / surrogates")
    func sectioningAndDiff() {
        let large = "开头\r\n" + String(repeating: "中文文件🙂\r\n", count: 15_000) + "末尾"
        let parts = DocumentText.sections(large)
        #expect(parts.count > 2)
        #expect(parts.joined() == large)
        for p in parts {
            #expect(!p.hasSuffix("\r"))
        }
        let diff = DocumentText.changedBlock(before: "abc", after: "axc")
        #expect(diff == DocumentText.DiffBlock(before: "b", after: "x"))
    }

    @Test("Rejects path traversal and unsafe file inputs")
    func rejectsTraversal() {
        for bad in ["/etc/passwd", "../file", "abc\nfile"] {
            #expect(throws: CoreError.self) {
                _ = try ProjectFileService.requestedPath(FileRequest(host: "", cwd: "/tmp/project", file: bad))
            }
        }
    }

    @Test("Previews, saves atomically, detects version conflicts, and rejects symlinks & unsupported formats")
    func localPreviewAndSave() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-mac-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileName = "内容 & $test.md"
        let fileURL = dir.appendingPathComponent(fileName)
        let original = "开头\r\nHello Mac SwiftUI!\r\n"
        try original.write(to: fileURL, atomically: true, encoding: .utf8)

        let req = FileRequest(host: "", cwd: dir.path, file: fileName)
        let first = try ProjectFileService.previewLocal(req)
        #expect(first.kind == .markdown)
        #expect(first.content == original)

        let unchanged = try ProjectFileService.previewLocal(FileRequest(host: "", cwd: dir.path, file: fileName, version: first.version))
        #expect(unchanged.kind == .unchanged)

        // Atomic save succeeds with matching version
        let updatedBytes = Data((original + "第二行\n").utf8)
        let newVersion = try await ProjectFileService.saveProjectFile(
            FileRequest(host: "", cwd: dir.path, file: fileName, version: first.version),
            bytes: updatedBytes
        )
        #expect(try Data(contentsOf: fileURL) == updatedBytes)

        // Stale version fails with conflict error
        await #expect(throws: CoreError.self) {
            _ = try await ProjectFileService.saveProjectFile(
                FileRequest(host: "", cwd: dir.path, file: fileName, version: first.version),
                bytes: updatedBytes
            )
        }

        // Non-editable format (.js) refused
        await #expect(throws: CoreError.self) {
            _ = try await ProjectFileService.saveProjectFile(
                FileRequest(host: "", cwd: dir.path, file: "app.js", version: newVersion),
                bytes: Data("console.log(1)".utf8)
            )
        }

        // Symlink refused for both preview outside project and save inside project
        let aliasURL = dir.appendingPathComponent("alias.md")
        try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: fileURL)
        await #expect(throws: CoreError.self) {
            _ = try await ProjectFileService.saveProjectFile(
                FileRequest(host: "", cwd: dir.path, file: "alias.md", version: newVersion),
                bytes: updatedBytes
            )
        }

        let outsideLink = dir.appendingPathComponent("outside")
        try FileManager.default.createSymbolicLink(atPath: outsideLink.path, withDestinationPath: "/etc/hosts")
        #expect(throws: CoreError.self) {
            _ = try ProjectFileService.previewLocal(FileRequest(host: "", cwd: dir.path, file: "outside"))
        }

        // Binary PDF and DOCX headers accepted
        for (ext, header) in [("pdf", Data("%PDF-1.7\n".utf8)), ("docx", Data([0x50, 0x4B, 0x03, 0x04]))] {
            let name = "sample.\(ext)"
            let payload = header + Data([0, 255, 42])
            try payload.write(to: dir.appendingPathComponent(name))
            let preview = try ProjectFileService.previewLocal(FileRequest(host: "", cwd: dir.path, file: name))
            #expect(preview.bytes == payload)
            _ = try await ProjectFileService.saveProjectFile(
                FileRequest(host: "", cwd: dir.path, file: name, version: preview.version),
                bytes: payload
            )
        }
    }

    @Test("Remote SSH preview and save shell protocols handle spaces, truncation, and conflicts")
    func remoteScriptsLocally() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-mac-remote-script-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = dir.appendingPathComponent("文档 $a ;.pdf")
        let original = Data("%PDF-1.7\nhello".utf8)
        try original.write(to: target)

        func runScript(_ script: String, lines: [String], extraBytes: Data = Data()) throws -> (Int32, Data) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = ["-c", script]
            let inPipe = Pipe()
            let outPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            try proc.run()
            var input = Data(([dir.path, target.path] + lines + [""]).joined(separator: "\n").utf8)
            input.append(extraBytes)
            inPipe.fileHandleForWriting.write(input)
            try? inPipe.fileHandleForWriting.close()
            let stdout = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, stdout)
        }

        let (pCode, pOut) = try runScript(ProjectFileService.previewScript, lines: [""])
        #expect(pCode == 0)
        let first = try ProjectFileService.parsePreview(file: target.path, data: pOut)
        #expect(first.kind == .pdf)
        #expect(first.bytes == original)

        let next = original + Data([0, 255, 8, 10])
        // Truncated transfer must fail with code 6
        let (truncCode, _) = try runScript(ProjectFileService.saveScript, lines: [first.version, "\(next.count)"], extraBytes: original)
        #expect(truncCode == 6)
        #expect(try Data(contentsOf: target) == original)

        // Exact transfer commits cleanly
        let (saveCode, saveOut) = try runScript(ProjectFileService.saveScript, lines: [first.version, "\(next.count)"], extraBytes: next)
        #expect(saveCode == 0)
        #expect(String(data: saveOut, encoding: .utf8)?.contains("DS_SAVED ") == true)
        #expect(try Data(contentsOf: target) == next)

        // Stale version fails with conflict code 5
        let (conflictCode, _) = try runScript(ProjectFileService.saveScript, lines: [first.version, "\(next.count)"], extraBytes: next)
        #expect(conflictCode == 5)
    }
}
