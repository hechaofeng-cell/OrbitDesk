import Foundation

/// Safely deletes Antigravity conversations across CLI (`antigravity-cli`) and Desktop (`antigravity`) data dirs,
/// both locally and over SSH, preserving detailed error reasons without corrupting live SQLite databases.
public enum AntigravityCleaner {
    private static let safeIdRegex = try! NSRegularExpression(
        pattern: #"^[a-zA-Z0-9][a-zA-Z0-9_-]{6,127}$"#
    )

    public static func validateConversationId(_ id: String) throws -> String {
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        guard safeIdRegex.firstMatch(in: id, options: [], range: range) != nil else {
            throw CoreError("无效的会话 ID：\(id)")
        }
        return id
    }

    /// Removes local Antigravity conversation artifacts without touching `conversation_summaries.db` directly.
    /// Already-missing files are ignored cleanly so repeated deletions never produce false failures.
    public static func removeLocalConversationFiles(
        id: String,
        dataDir: AgyDataDir,
        geminiRoot: String? = nil
    ) throws {
        let safeId = try validateConversationId(id)
        let root = geminiRoot ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini").path
        let base = URL(fileURLWithPath: root).appendingPathComponent(dataDir.rawValue)
        let fm = FileManager.default

        let targets: [URL] = [
            base.appendingPathComponent("conversations/\(safeId).db"),
            base.appendingPathComponent("conversations/\(safeId).db-wal"),
            base.appendingPathComponent("conversations/\(safeId).db-shm"),
            base.appendingPathComponent("conversations/\(safeId).pb"),
            base.appendingPathComponent("brain/\(safeId)"),
            base.appendingPathComponent("annotations/\(safeId).pbtxt")
        ]

        var firstError: Error?
        for url in targets where fm.fileExists(atPath: url.path) {
            do {
                try fm.removeItem(at: url)
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if let firstError {
            throw CoreError("删除本地会话文件失败：\(firstError.localizedDescription)")
        }
    }

    /// Deletes one or more Antigravity conversations and returns per-ID success & error details.
    public static func deleteConversations(
        ids: [String],
        dataDir: AgyDataDir,
        host: String,
        socket: String?,
        remoteBinaryPath: String? = nil
    ) async throws -> BatchDeleteOutcome {
        guard !ids.isEmpty else { return BatchDeleteOutcome() }

        var validIds: [String] = []
        var failures: [String: String] = [:]
        for id in ids {
            do {
                validIds.append(try validateConversationId(id))
            } catch {
                failures[id] = error.localizedDescription
            }
        }
        guard !validIds.isEmpty else {
            return BatchDeleteOutcome(deletedIds: [], failures: failures)
        }

        if host.isEmpty {
            return await deleteLocal(ids: validIds, dataDir: dataDir, initialFailures: failures)
        }
        guard let socket, !socket.isEmpty else {
            throw CoreError("请先连接远程 SSH 主机。")
        }
        return try await deleteRemote(
            ids: validIds,
            dataDir: dataDir,
            host: host,
            socket: socket,
            remoteBinaryPath: remoteBinaryPath,
            initialFailures: failures
        )
    }

    private static func deleteLocal(
        ids: [String],
        dataDir: AgyDataDir,
        initialFailures: [String: String]
    ) async -> BatchDeleteOutcome {
        var deleted: [String] = []
        var failures = initialFailures

        if dataDir == .cli, let binary = SSHConfig.resolveLocalCLI(.agy) {
            do {
                try await runLocalCleanCLI(binary: binary, ids: ids)
                deleted.append(contentsOf: ids)
                return BatchDeleteOutcome(deletedIds: deleted, failures: failures)
            } catch {
                // Fallback to per-ID safe local file removal so a partial CLI error still cleans remaining IDs
                // and preserves the exact CLI error if disk removal also fails.
                let cliErr = error.localizedDescription
                for id in ids {
                    do {
                        try removeLocalConversationFiles(id: id, dataDir: dataDir)
                        deleted.append(id)
                    } catch {
                        failures[id] = "\(cliErr)；本地清理失败：\(error.localizedDescription)"
                    }
                }
                return BatchDeleteOutcome(deletedIds: deleted, failures: failures)
            }
        }

        // Desktop (`antigravity`) does not support `agy conversations clean --app-data-dir`.
        for id in ids {
            do {
                try removeLocalConversationFiles(id: id, dataDir: dataDir)
                deleted.append(id)
            } catch {
                failures[id] = error.localizedDescription
            }
        }
        return BatchDeleteOutcome(deletedIds: deleted, failures: failures)
    }

    private static func runLocalCleanCLI(binary: String, ids: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: binary)
                proc.arguments = ["conversations", "clean", "--yes"] + ids
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = SSHConfig.searchDirectories.joined(separator: ":")
                proc.environment = env
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                let timer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timer)

                do {
                    try proc.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    timer.cancel()

                    let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let outText = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if proc.terminationStatus != 0 {
                        let detail = !errText.isEmpty ? errText : (!outText.isEmpty ? outText : "退出码 \(proc.terminationStatus)")
                        continuation.resume(throwing: CoreError("agy clean 执行失败：\(detail)"))
                        return
                    }
                    // `agy conversations clean` can exit 0 while printing `Error: ...` for non-not-found errors.
                    let combined = [errText, outText].joined(separator: "\n")
                    let hardErrors = combined
                        .split(whereSeparator: \.isNewline)
                        .map { String($0).trimmingCharacters(in: .whitespaces) }
                        .filter { $0.hasPrefix("Error:") && !$0.lowercased().contains("not found") }
                    if let first = hardErrors.first {
                        continuation.resume(throwing: CoreError(first))
                        return
                    }
                    continuation.resume(returning: ())
                } catch {
                    timer.cancel()
                    continuation.resume(throwing: CoreError("无法启动 agy clean：\(error.localizedDescription)"))
                }
            }
        }
    }

    private static func deleteRemote(
        ids: [String],
        dataDir: AgyDataDir,
        host: String,
        socket: String,
        remoteBinaryPath: String?,
        initialFailures: [String: String]
    ) async throws -> BatchDeleteOutcome {
        let dirName = dataDir.rawValue
        let script: String
        if dataDir == .cli {
            let agyCmd: String
            if let remoteBinaryPath, SSHConfig.isSafeRemoteBinaryPath(remoteBinaryPath) {
                agyCmd = SSHConfig.shellSingleQuote(remoteBinaryPath)
            } else {
                agyCmd = "agy"
            }
            script = """
            \(remoteBinaryPath == nil ? SSHConfig.remotePathExport : "")set -u
            ids=""
            while IFS= read -r cid; do
              [ -n "$cid" ] || continue
              case "$cid" in *[!a-zA-Z0-9_-]*) echo "invalid id" >&2; exit 2;; esac
              ids="$ids $cid"
            done
            [ -n "$ids" ] || exit 0
            if command -v \(agyCmd) >/dev/null 2>&1 || [ -x \(agyCmd) ]; then
              \(agyCmd) conversations clean --yes $ids
            else
              for cid in $ids; do
                rm -rf "$HOME/.gemini/\(dirName)/conversations/$cid.db" \
                       "$HOME/.gemini/\(dirName)/conversations/$cid.db-wal" \
                       "$HOME/.gemini/\(dirName)/conversations/$cid.db-shm" \
                       "$HOME/.gemini/\(dirName)/conversations/$cid.pb" \
                       "$HOME/.gemini/\(dirName)/brain/$cid" \
                       "$HOME/.gemini/\(dirName)/annotations/$cid.pbtxt"
              done
            fi
            """
        } else {
            script = """
            while IFS= read -r cid; do
              [ -n "$cid" ] || continue
              case "$cid" in *[!a-zA-Z0-9_-]*) echo "invalid id" >&2; exit 2;; esac
              rm -rf "$HOME/.gemini/\(dirName)/conversations/$cid.db" \
                     "$HOME/.gemini/\(dirName)/conversations/$cid.db-wal" \
                     "$HOME/.gemini/\(dirName)/conversations/$cid.db-shm" \
                     "$HOME/.gemini/\(dirName)/conversations/$cid.pb" \
                     "$HOME/.gemini/\(dirName)/brain/$cid" \
                     "$HOME/.gemini/\(dirName)/annotations/$cid.pbtxt"
            done
            """
        }

        let args = try SSHConfig.sshArgs(host: host, socket: socket) + [script]
        let payload = ids.joined(separator: "\n") + "\n"

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                proc.arguments = args
                let inPipe = Pipe()
                let errPipe = Pipe()
                proc.standardInput = inPipe
                proc.standardOutput = Pipe()
                proc.standardError = errPipe

                let timer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: timer)

                do {
                    try proc.run()
                    if let data = payload.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(data)
                    }
                    try? inPipe.fileHandleForWriting.close()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    timer.cancel()

                    if proc.terminationStatus != 0 {
                        let detail = String(data: errData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let msg = detail.isEmpty
                            ? "远端清理 Antigravity 会话失败（退出码 \(proc.terminationStatus)）。"
                            : "远端清理 Antigravity 会话失败：\(String(detail.prefix(240)))"
                        continuation.resume(throwing: CoreError(msg))
                        return
                    }
                    continuation.resume(returning: ())
                } catch {
                    timer.cancel()
                    continuation.resume(throwing: CoreError("远端清理会话异常：\(error.localizedDescription)"))
                }
            }
        }

        return BatchDeleteOutcome(deletedIds: ids, failures: initialFailures)
    }
}
