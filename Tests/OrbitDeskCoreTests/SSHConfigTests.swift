import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("SSH configuration and remote parsing")
struct SSHConfigTests {
    @Test("Parses valid destinations and builds hardened OpenSSH args")
    func validDestinationsAndArgs() throws {
        let plain = try SSHConfig.destination("build")
        #expect(plain == SSHDestination(address: "build", port: nil))

        let args = try SSHConfig.sshArgs(host: "guest@my-host:2222", socket: "/tmp/example", master: true)
        #expect(Array(args.suffix(4)) == ["-p", "2222", "--", "guest@my-host"])
        #expect(args.contains("-M"))
        #expect(args.contains("-oStrictHostKeyChecking=yes"))
        #expect(args.contains("-oForwardAgent=no"))

        let clientArgs = try SSHConfig.sshArgs(host: "build", socket: "/tmp/example", master: false)
        #expect(clientArgs.contains("-oProxyCommand=false"))
    }

    @Test("Rejects malformed SSH destinations before invoking OpenSSH")
    func rejectsInvalidDestinations() {
        let badInputs = [
            "-option", "root@-x", "a b", "a:0", "x:65536",
            "example\nother", "", "a;date", "user:pass@host"
        ]
        for input in badInputs {
            #expect(throws: CoreError.self) {
                _ = try SSHConfig.destination(input)
            }
        }
    }

    @Test("Extracts exact Host aliases from ~/.ssh/config")
    func hostAliasesParsing() {
        let cfg = """
        Host dev build-2 # note
        Host * !test -oBad
        HostName other
        Host dev
        """
        #expect(SSHConfig.hostAliases(from: cfg) == ["dev", "build-2"])
    }

    @Test("Localizes SSH authentication, host key, and network errors")
    func describesErrors() {
        #expect(SSHConfig.describeSSHError("Permission denied").contains("认证失败"))
        #expect(SSHConfig.describeSSHError("Host key verification failed").contains("主机密钥"))
        #expect(SSHConfig.describeSSHError("Connection timed out").contains("网络"))
        #expect(SSHConfig.describeSSHError("No route to host").contains("隐私与安全性"))
    }

    @Test("Lists directories safely including spaces and shell metacharacters")
    func folderCommandSafeListing() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-mac-ssh-\(UUID().uuidString)")
        let project = root.appendingPathComponent("项目 $a")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("A B"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("C'&D"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func runFolderScript(_ input: String) throws -> (Int32, String) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = ["-c", SSHConfig.folderCommand]
            let inPipe = Pipe()
            let outPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            try proc.run()
            inPipe.fileHandleForWriting.write(Data((input + "\n").utf8))
            try? inPipe.fileHandleForWriting.close()
            let out = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: out, encoding: .utf8) ?? "")
        }

        let (code, stdout) = try runFolderScript(project.path)
        #expect(code == 0)
        let parsed = try SSHConfig.parseFolders("login banner\n" + stdout)
        #expect(parsed.cwd.hasSuffix("项目 $a"))
        #expect(parsed.folders.sorted() == ["A B", "C'&D"])

        let (missingCode, _) = try runFolderScript(project.appendingPathComponent("missing").path)
        #expect(missingCode == 3)
    }
}
