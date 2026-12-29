import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("Workspace and plugin safety")
struct SafetyRegressionTests {
    @Test func linkedFilesAndPrivateFilesStayOutsideBackup() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace")
        let archive = root.appendingPathComponent("backup.zip")
        let outside = root.appendingPathComponent("other")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try WorkbenchStorage.ensureWorkspaceDirectories(at: workspace.path)
        try Data("fake".utf8).write(to: outside.appendingPathComponent("private.md"))
        try Data("fake".utf8).write(to: workspace.appendingPathComponent(".env"))
        try fm.createSymbolicLink(at: workspace.appendingPathComponent("notes/link"), withDestinationURL: outside)
        #expect(throws: CoreError.self) {
            try WorkbenchStorage.createNote(title: "unexpected", folder: "link", workspacePath: workspace.path)
        }
        #expect(throws: CoreError.self) {
            try WorkbenchStorage.deleteNote(relativePath: "link/private.md", workspacePath: workspace.path)
        }
        #expect(fm.fileExists(atPath: outside.appendingPathComponent("private.md").path))
        #expect(!fm.fileExists(atPath: outside.appendingPathComponent("unexpected.md").path))
        _ = try WorkbenchStorage.createNote(title: "sample", folder: "nested", workspacePath: workspace.path)
        let stats = try await WorkbenchStorage.exportBackupZip(workspacePath: workspace.path, destinationZipPath: archive.path)
        #expect(stats.fileCount == 1)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-Z1", archive.path]
        let result = try BoundedProcess().run(unzip, timeout: 5)
        #expect(String(decoding: result.out, as: UTF8.self) == "notes/nested/sample.md\n")
        let original = try Data(contentsOf: archive)
        try fm.createSymbolicLink(at: workspace.appendingPathComponent("todos.json"), withDestinationURL: outside)
        await #expect(throws: CoreError.self) {
            try await WorkbenchStorage.exportBackupZip(workspacePath: workspace.path, destinationZipPath: archive.path)
        }
        #expect(try Data(contentsOf: archive) == original)
    }

    @Test func restrictedPluginsNeverLaunch() async throws {
        let dir = FileManager.default.temporaryDirectory
        let path = dir.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        for kind in [AgentProtocolKind.commandCLI, .genericACP] {
            let plugin = AgentProfile(name: "test", mentionHandle: "test", protocolKind: kind,
                                      executable: "/usr/bin/touch", arguments: [path.path])
            for mode in [PermissionMode.readOnly, .askApproval, .autoApprove] {
                let request = ProviderTurnRequest(profile: plugin, cwd: dir.path, prompt: "", permissionMode: mode)
                await #expect(throws: CoreError.self) {
                    try await AgentProviderRegistry.shared.runTurn(request, onEvent: { _ in }, onConfirm: { _ in true })
                }
                #expect(!FileManager.default.fileExists(atPath: path.path))
            }
        }
    }

    @Test func drainsBothPipesAndTimesOut() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "head -c 131072 /dev/zero >&2; cat"]
        let data = Data(repeating: 97, count: 262144)
        let result = try BoundedProcess().run(child, input: data, timeout: 5)
        #expect(result.out == data)
        #expect(result.err.count == 131072)
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["3"]
        #expect(throws: CoreError.self) {
            try BoundedProcess().run(sleeper, timeout: 0.1)
        }
        #expect(!sleeper.isRunning)
    }
}
