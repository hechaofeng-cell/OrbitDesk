import Foundation
import Darwin

public enum ProjectFileService {
    private static let imageExtensions: Set<String> = [".png", ".jpg", ".jpeg", ".webp", ".gif"]
    private static let markdownExtensions: Set<String> = [".md", ".markdown", ".mdown"]
    private static let conflictMessage = "文件已在其他地方更改，未覆盖。请检查磁盘版本后再保存。"

    private final class SavingRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var keys = Set<String>()

        func acquire(_ key: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if keys.contains(key) { return false }
            keys.insert(key)
            return true
        }

        func release(_ key: String) {
            lock.lock()
            defer { lock.unlock() }
            keys.remove(key)
        }
    }

    private static let savingRegistry = SavingRegistry()

    // Fixed POSIX sh header/scripts matching OrbitDesk security model (paths framed on stdin).
    private static let remoteHeader = """
    IFS= read -r root && IFS= read -r target && IFS= read -r previous || exit 2
    cd -P "$root" || exit 3
    base=$PWD
    if [ -d "$target" ]; then
      cd -P "$target" || exit 3
    else
      cd -P "$(dirname "$target")" || exit 3
    fi
    if [ "$base" != "/" ]; then case "$PWD/" in "$base/"*) ;; *) exit 4;; esac; fi
    file_version() { stat -c '%i:%s:%y:%z' "$target" 2>/dev/null || stat -f '%i:%z:%.9Fm:%.9Fc' "$target"; }
    """

    public static let previewScript = remoteHeader + """

    if [ -d "$target" ]; then
      printf 'DS_PREVIEW_DIR\\0'
      for item in ./*; do
        [ -L "$item" ] && continue
        if [ -d "$item" ]; then printf 'd%s\\0' "$item"; elif [ -f "$item" ]; then printf 'f%s\\0' "$item"; fi
      done
      exit 0
    fi
    [ ! -L "$target" ] && [ -f "$target" ] && [ -r "$target" ] || exit 3
    v=$(file_version) || exit 3
    if [ "$v" = "$previous" ]; then printf 'DS_PREVIEW_SAME\\0'; exit 0; fi
    printf 'DS_PREVIEW_DATA\\0%s\\0' "$v"
    [ "$(wc -c < "$target")" -le 67108864 ] || exit 7
    head -c 67108865 "$target"
    """

    public static let saveScript = remoteHeader + """

    IFS= read -r size || exit 2
    [ ! -L "$target" ] && [ -f "$target" ] && [ -w "$target" ] || exit 3
    [ "$(file_version)" = "$previous" ] || exit 5
    [ "$(stat -c '%h' "$target" 2>/dev/null || stat -f '%l' "$target")" = 1 ] || exit 3
    umask 077
    tmp=$(mktemp ./.orbitdesk-XXXXXXXX) || exit 3
    trap 'rm -f "$tmp"' EXIT
    cat > "$tmp" || exit 3
    [ "$(wc -c < "$tmp")" -eq "$size" ] || exit 6
    mode=$(stat -c '%a' "$target" 2>/dev/null || stat -f '%Lp' "$target") || exit 3
    chmod "$mode" "$tmp" || exit 3
    [ ! -L "$target" ] && [ "$(file_version)" = "$previous" ] || exit 5
    mv -f "$tmp" "$target" || exit 3
    printf '\\nDS_SAVED %s\\n' "$(file_version)"
    """

    private static func isInside(base: String, target: String) -> Bool {
        let normBase = (base as NSString).standardizingPath
        let normTarget = (target as NSString).standardizingPath
        if normBase == "/" { return normTarget.hasPrefix("/") }
        return normTarget == normBase || normTarget.hasPrefix(normBase + "/")
    }

    public static func requestedPath(_ req: FileRequest) throws -> String {
        let combined = req.cwd + req.file
        guard req.cwd.hasPrefix("/"),
              !combined.unicodeScalars.contains(where: { $0.value < 0x20 }),
              combined.count <= 8192 else {
            throw CoreError("文件路径无效。")
        }
        let target: String
        if req.file.hasPrefix("/") {
            target = (req.file as NSString).standardizingPath
        } else {
            target = ((req.cwd as NSString).appendingPathComponent(req.file) as NSString).standardizingPath
        }
        guard isInside(base: req.cwd, target: target) else {
            throw CoreError("文件在当前项目之外，请从所在项目打开。")
        }
        return target
    }

    public static func localPath(_ req: FileRequest) throws -> String {
        let target = try requestedPath(req)
        guard let baseReal = realpathString(req.cwd),
              let targetReal = realpathString(target) else {
            throw CoreError("找不到文件，可能尚未生成或已移动。")
        }
        guard isInside(base: baseReal, target: targetReal) else {
            throw CoreError("链接指向当前项目之外。")
        }
        return targetReal
    }

    private static func realpathString(_ path: String) -> String? {
        guard let cstr = realpath(path, nil) else { return nil }
        defer { free(cstr) }
        return String(cString: cstr)
    }

    private static func statInfo(_ path: String, followSymlinks: Bool) throws -> stat {
        var st = stat()
        let rc = followSymlinks ? stat(path, &st) : lstat(path, &st)
        guard rc == 0 else {
            if errno == ENOENT {
                throw CoreError("找不到文件，可能尚未生成或已移动。")
            }
            throw CoreError("无法读取文件状态。")
        }
        return st
    }

    private static func fingerprint(_ st: stat) -> String {
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        let ctimeNs = Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec)
        return "\(st.st_ino)-\(st.st_size)-\(mtimeNs)-\(ctimeNs)"
    }

    public static func decode(file: String, version: String, data: Data) -> FileResult {
        let ext = "." + (file as NSString).pathExtension.lowercased()
        if ext == ".docx" {
            return FileResult(kind: .docx, version: version, bytes: data)
        }
        if ext == ".pdf" {
            return FileResult(kind: .pdf, version: version, bytes: data)
        }
        if imageExtensions.contains(ext) {
            return FileResult(kind: .image, version: version, bytes: data)
        }
        if data.contains(0) {
            return FileResult(kind: .binary, version: version)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return FileResult(kind: .binary, version: version)
        }
        let kind: FileKind = markdownExtensions.contains(ext) ? .markdown : .text
        return FileResult(kind: kind, version: version, content: text)
    }

    public static func previewLocal(_ req: FileRequest) throws -> FileResult {
        let file = try localPath(req)
        let st = try statInfo(file, followSymlinks: true)
        let version = fingerprint(st)
        if req.version == version {
            return FileResult(kind: .unchanged, version: version)
        }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFDIR {
            let names = try FileManager.default.contentsOfDirectory(atPath: file)
            var entries: [FileEntry] = []
            for name in names where !name.hasPrefix(".") {
                let full = (file as NSString).appendingPathComponent(name)
                if let entryStat = try? statInfo(full, followSymlinks: true) {
                    let entryMode = entryStat.st_mode & S_IFMT
                    if entryMode == S_IFDIR || entryMode == S_IFREG {
                        entries.append(FileEntry(name: name, isDirectory: entryMode == S_IFDIR))
                    }
                }
            }
            entries.sort {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return FileResult(kind: .directory, version: version, entries: entries)
        }
        guard mode == S_IFREG else {
            throw CoreError("只支持预览普通文件。")
        }
        guard st.st_size <= 64 * 1024 * 1024 else { throw CoreError("预览文件超过 64 MB。") }
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 64 * 1024 * 1024 + 1) ?? Data()
        guard data.count <= 64 * 1024 * 1024 else { throw CoreError("预览文件超过 64 MB。") }
        return decode(file: file, version: version, data: data)
    }

    public static func parsePreview(file: String, data: Data, version: String = "") throws -> FileResult {
        let prefixBytes = Data("DS_PREVIEW_".utf8)
        guard let startRange = data.range(of: prefixBytes),
              let endIdx = data[startRange.lowerBound...].firstIndex(of: 0) else {
            throw CoreError("远端文件读取失败。")
        }
        let kindStr = String(data: data[startRange.lowerBound..<endIdx], encoding: .utf8) ?? ""
        if kindStr == "DS_PREVIEW_SAME" {
            return FileResult(kind: .unchanged, version: version)
        }
        if kindStr == "DS_PREVIEW_DIR" {
            let body = String(data: data[(endIdx + 1)...], encoding: .utf8) ?? ""
            var entries: [FileEntry] = body.split(separator: "\0").compactMap { raw in
                let s = String(raw)
                guard s.count > 3, (s.hasPrefix("d./") || s.hasPrefix("f./")) else { return nil }
                let name = String(s.dropFirst(3))
                if name.contains("/") || name.contains("\n") || name.contains("\r") { return nil }
                return FileEntry(name: name, isDirectory: s.hasPrefix("d"))
            }
            entries.sort {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return FileResult(kind: .directory, version: "", entries: entries)
        }
        guard kindStr == "DS_PREVIEW_DATA",
              let markerIdx = data[(endIdx + 1)...].firstIndex(of: 0) else {
            throw CoreError("远端返回了未知文件格式。")
        }
        let newVersion = String(data: data[(endIdx + 1)..<markerIdx], encoding: .utf8) ?? ""
        let payload = data.subdata(in: (markerIdx + 1)..<data.endIndex)
        return decode(file: file, version: newVersion, data: payload)
    }

    private static func validateSave(_ req: FileRequest, bytes: Data) throws -> String {
        let target = try requestedPath(req)
        guard let version = req.version, !version.isEmpty,
              !version.contains("\r"), !version.contains("\n"), !version.contains("\0"),
              version.count <= 200 else {
            throw CoreError("缺少有效的文件版本。")
        }
        let ext = "." + (target as NSString).pathExtension.lowercased()
        let valid: Bool
        if markdownExtensions.contains(ext) {
            valid = !bytes.contains(0) && String(data: bytes, encoding: .utf8) != nil
        } else if ext == ".pdf" {
            valid = bytes.starts(with: Data("%PDF-".utf8))
        } else if ext == ".docx" {
            valid = bytes.starts(with: Data([0x50, 0x4B, 0x03, 0x04]))
        } else {
            valid = false
        }
        guard valid else {
            throw CoreError("文件格式不匹配，仅可保存 Markdown、DOCX 和 PDF。")
        }
        return target
    }

    public static func saveProjectFile(_ req: FileRequest, bytes: Data, socket: String? = nil) async throws -> String {
        let target = try validateSave(req, bytes: bytes)
        let resolvedFile = req.host.isEmpty ? try localPath(req) : target
        let lockKey = "\(req.host)\0\(resolvedFile)"

        guard savingRegistry.acquire(lockKey) else {
            throw CoreError("文件正在保存，请稍后重试。")
        }
        defer {
            savingRegistry.release(lockKey)
        }

        if !req.host.isEmpty {
            guard let socket else { throw CoreError("请先连接 SSH。") }
            let out = try await runRemote(req: req, socket: socket, script: saveScript, bytes: bytes)
            let text = String(data: out, encoding: .utf8) ?? ""
            for line in text.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("DS_SAVED ") {
                    return String(line.dropFirst("DS_SAVED ".count))
                }
            }
            throw CoreError("未能确认远端保存结果，请重新读取。")
        }

        // Local atomic save with lstat / symlink / hardlink / version conflict checks
        let lstatVal = try statInfo(target, followSymlinks: false)
        guard (lstatVal.st_mode & S_IFMT) == S_IFREG, lstatVal.st_nlink == 1 else {
            throw CoreError("为保护原文件，不能覆盖链接或特殊文件。")
        }
        guard fingerprint(lstatVal) == req.version else {
            throw CoreError(conflictMessage)
        }
        guard access(resolvedFile, W_OK) == 0 else {
            throw CoreError("没有此文件的写入权限。")
        }

        let dir = (resolvedFile as NSString).deletingLastPathComponent
        let tmpPath = (dir as NSString).appendingPathComponent(".orbitdesk-\(UUID().uuidString)")
        let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw CoreError("无法创建临时保存文件。")
        }

        var renamed = false
        defer {
            close(fd)
            if !renamed { unlink(tmpPath) }
        }

        try bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var remaining = bytes.count
            var offset = 0
            while remaining > 0 {
                let written = write(fd, base.advanced(by: offset), remaining)
                if written < 0 {
                    throw CoreError("写入文件失败。")
                }
                remaining -= written
                offset += written
            }
        }
        fchmod(fd, lstatVal.st_mode & 0o777)
        fsync(fd)

        let postReal = try localPath(req)
        let postStat = try statInfo(resolvedFile, followSymlinks: false)
        guard postReal == resolvedFile, fingerprint(postStat) == req.version else {
            throw CoreError(conflictMessage)
        }
        guard rename(tmpPath, resolvedFile) == 0 else {
            throw CoreError("替换原文件失败。")
        }
        renamed = true

        var newStat = stat()
        fstat(fd, &newStat)
        return fingerprint(newStat)
    }

    public static func previewRemote(_ req: FileRequest, socket: String) async throws -> FileResult {
        let target = try requestedPath(req)
        let data = try await runRemote(req: req, socket: socket, script: previewScript, bytes: nil)
        return try parsePreview(file: target, data: data, version: req.version ?? "")
    }

    private static func runRemote(req: FileRequest, socket: String, script: String, bytes: Data?) async throws -> Data {
        let file = try requestedPath(req)
        let version = req.version ?? ""
        guard !version.contains("\r"), !version.contains("\n"), !version.contains("\0"), version.count <= 200 else {
            throw CoreError("文件版本无效。")
        }
        let args = try SSHConfig.sshArgs(host: req.host, socket: socket) + [script]

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                proc.arguments = args
                let inPipe = Pipe()
                let outPipe = Pipe()
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = FileHandle.nullDevice

                let timer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timer)

                do {
                    try proc.run()
                    var header = [req.cwd, file, version, ""].joined(separator: "\n")
                    if let bytes {
                        header += "\(bytes.count)\n"
                    }
                    if let headerData = header.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(headerData)
                    }
                    if let bytes, !bytes.isEmpty {
                        inPipe.fileHandleForWriting.write(bytes)
                    }
                    try? inPipe.fileHandleForWriting.close()
                    let output = outPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    timer.cancel()

                    let code = proc.terminationStatus
                    if code == 7 {
                        continuation.resume(throwing: CoreError("预览文件超过 64 MB。"))
                        return
                    }
                    if code == 5 {
                        continuation.resume(throwing: CoreError(conflictMessage))
                        return
                    }
                    if code != 0 {
                        let msg = bytes != nil
                            ? "远端保存失败，请检查连接和写入权限。"
                            : (code == 3 ? "远端文件不存在或无法读取。" : "无法读取远端项目文件。")
                        continuation.resume(throwing: CoreError(msg))
                        return
                    }
                    continuation.resume(returning: output)
                } catch {
                    timer.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
