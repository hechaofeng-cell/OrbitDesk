import Foundation
import Testing
@testable import OrbitDeskCore

struct RegressionTests {
    @Test func partialHeadingsAdvance() {
        for line in ["#", "##", "#include", "#123", "#标签", "####### title"] {
            #expect(MarkdownBlock.parse(line + "\n# Title") == [.paragraph(line), .heading(1, "Title")])
        }
    }

    @Test func rootFileReferences() {
        #expect(DocumentText.fileLink("README.md:42") == "README.md")
        #expect(DocumentText.fileLink("AgentSession.swift:100:8") == "AgentSession.swift")
        #expect(DocumentText.fileLink("https://example.org/file.md:10") == "")
        #expect(DocumentText.fileLink("javascript:123") == "")
    }

    @Test func headingsDoNotDrift() {
        for depth in 1...6 {
            let heading = String(repeating: "#", count: depth) + " 正文"
            let html = AppleNotesCodec.markdownToAppleNotesHTML(title: "笔记", body: heading)
            #expect(AppleNotesCodec.appleNotesHTMLToMarkdown(html: html, fallbackTitle: "笔记").body == heading)
        }
    }

    @Test func partialUsageSamples() {
        var meter = TurnMeter()
        meter.record(["last": ["inputTokens": 11, "outputTokens": 5, "cachedInputTokens": 4]])
        meter.record(["last": ["inputTokens": 12, "outputTokens": 7, "reasoningOutputTokens": 3]])
        meter.record(["last": ["inputTokens": 9, "outputTokens": 1]])
        #expect(meter.usage?.cached == 4)
        #expect(meter.usage?.reasoning == 3)
    }

    @Test func attachmentsCheckTargetAndBOM() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("note.txt")
        try "中文 abc".data(using: .utf16)!.write(to: path)
        #expect(try PromptAttachmentLoader.load(from: path).extractedText == "中文 abc")
        let link = root.appendingPathComponent("linked.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
        let handle = try FileHandle(forWritingTo: path)
        try handle.truncate(atOffset: 32 * 1024 * 1024)
        try handle.close()
        do {
            _ = try PromptAttachmentLoader.load(from: link)
            Issue.record("oversize attachment accepted")
        } catch { #expect(error.localizedDescription.contains("上限")) }
    }

    @Test func outputAcrossUTF8Boundaries() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        let text = String(repeating: "文", count: 100_000)
        var received = ""
        _ = try BoundedProcess().run(process, input: Data(text.utf8), timeout: 5) { received += $0 }
        #expect(received == text)
    }

    @Test func earlyExitRetainsStderr() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "echo conflict >&2; exit 5"]
        let output = try BoundedProcess().run(process, input: Data(repeating: 1, count: 1024 * 1024), timeout: 3)
        #expect(process.terminationStatus == 5)
        #expect(String(decoding: output.err, as: UTF8.self) == "conflict\n")
    }

    @Test func transportDeliversFinalLineBeforeClose() throws {
        let cmd = SSHConfig.LaunchCommand(executable: "/bin/sh", arguments: ["-c", "printf 'first\\n'; read reply; printf last"], environment: [:])
        let transport = ProcessAgentTransport(command: cmd, workingDirectory: "/tmp")
        defer { transport.closeGracefully() }
        let done = DispatchSemaphore(value: 0)
        let received = DispatchSemaphore(value: 0)
        try transport.start(onStdoutLine: { line in
            if line == "first" { transport.writeLine("ok") }
            if line == "last" { received.signal() }
        }, onStderrText: { _ in }, onClose: { done.signal() })
        #expect(done.wait(timeout: .now() + 3) == .success)
        #expect(received.wait(timeout: .now()) == .success)
    }

    @Test func emptyZshDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for script in [SSHConfig.remotePathExport + SSHConfig.folderCommand, ProjectFileService.previewScript] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"]
            process.arguments = ["-f", "-c", script]
            let output = try BoundedProcess().run(process, input: Data((root.path + "\n.\n\n").utf8), timeout: 3)
            #expect(process.terminationStatus == 0)
            #expect(output.err.isEmpty)
            #expect(!output.out.isEmpty)
        }
    }

    @Test func agyResult() {
        let id = UUID().uuidString
        let output = Data(#"{"event":"result","conversation_id":"\#(id)","result":"任务失败"}"#.utf8)
        let parsed = JobOutcome.parse(output, code: 0, fallback: nil)
        #expect(parsed.0.contains("异常"))
        #expect(parsed.1 == id)
    }
}

extension RegressionTests {
    @Test func initializationFailureEvictsAndCloses() async throws {
        final class RejectingTransport: AgentTransport, @unchecked Sendable {
            let closed = AsyncStream.makeStream(of: Bool.self)
            var output: (@Sendable (String) -> Void)?
            func start(onStdoutLine: @escaping @Sendable (String) -> Void,
                       onStderrText: @escaping @Sendable (String) -> Void,
                       onClose: @escaping @Sendable () -> Void) throws { output = onStdoutLine }
            func writeLine(_ line: String) {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = json["id"] as? Int else { return }
                output?(#"{"id":\#(id),"error":{"message":"initialization failed","code":-1}}"#)
            }
            func closeGracefully() { closed.continuation.yield(true); closed.continuation.finish() }
        }
        let mock = RejectingTransport()
        let pool = PersistentAgentPool(transportFactory: { _, _, _, _, _ in mock })
        let request = AgentRequest(target: AgentTarget(agent: .codex), action: .listModels)
        do {
            _ = try await pool.execute(request: request, workingDirectory: "/tmp", knownHosts: [], socket: nil)
            Issue.record("Unexpected initialization success")
        } catch { #expect(error.localizedDescription.contains("initialization failed")) }
        #expect(await pool.activeConnectionCount() == 0)
        let didClose = await mock.closed.stream.first { $0 }
        #expect(didClose == true)
        await pool.closeAll()
    }

    @Test func parallelRepliesRemainInContext() {
        let participants = [AgentProfile.builtInAntigravity, AgentProfile.builtInCodex]
        var room = CollabRoom(title: "协作室", cwd: "/tmp", participantIds: participants.map(\.id))
        room.messages = [
            CollabMessage(senderType: .user, senderName: "你", text: "第一轮需求"),
            CollabMessage(senderType: .agent, agentProfileId: participants[0].id, senderName: "Antigravity", text: "并行回复"),
            CollabMessage(senderType: .agent, agentProfileId: participants[1].id, senderName: "Codex", text: "自己的回复"),
            CollabMessage(senderType: .user, senderName: "你", text: "追问")
        ]
        let prompt = CollabPromptBuilder.buildPrompt(for: participants[1], in: room, participants: participants,
            currentInstruction: "继续", hasExistingSession: true, lastSeenIndex: 1)
        #expect(prompt.contains("并行回复"))
        #expect(!prompt.contains("自己的回复"))
        #expect(prompt.contains("追问"))
    }
}
