import AppKit
import Foundation

/// Pure local-first storage for Markdown Notes (`notes/*.md`), Note Images (`assets/*`), Todos (`todos.json`), and native ZIP Backup.
public enum WorkbenchStorage {
    private static func formatISO(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    public static func ensureWorkspaceDirectories(at workspacePath: String) throws {
        let fm = FileManager.default
        let notesDir = (workspacePath as NSString).appendingPathComponent("notes")
        let assetsDir = (workspacePath as NSString).appendingPathComponent("assets")
        try fm.createDirectory(atPath: workspacePath, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: notesDir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: assetsDir, withIntermediateDirectories: true)
    }

    public static func sanitizeFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "<>:\"/\\|?*")
        var cleaned = name
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if cleaned.count > 100 {
            cleaned = String(cleaned.prefix(100)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        }
        return cleaned.isEmpty ? "未命名笔记" : cleaned
    }

    // MARK: - Markdown Frontmatter Codec (Compatible with original OrbitDesk notes/*.md)

    public static func parseMarkdownNote(raw: String, relativePath: String, fallbackDate: Date = Date()) -> NoteItem {
        let normalizedRel = relativePath.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let baseName = ((normalizedRel as NSString).lastPathComponent as NSString).deletingPathExtension
        let rawDir = (normalizedRel as NSString).deletingLastPathComponent
        let folder = (rawDir == "." || rawDir.isEmpty) ? "" : rawDir

        var title = baseName.isEmpty ? "未命名笔记" : baseName
        var tags: [String] = []
        var pinned = false
        var createdAt = fallbackDate
        var updatedAt = fallbackDate
        var appleNoteId: String? = nil
        var appleNoteSyncedAt: Date? = nil
        var body = raw

        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if normalized.hasPrefix("---\n"),
           let endRange = normalized.range(of: "\n---\n", range: normalized.index(normalized.startIndex, offsetBy: 4)..<normalized.endIndex) {
            let headerText = String(normalized[normalized.index(normalized.startIndex, offsetBy: 4)..<endRange.lowerBound])
            body = String(normalized[endRange.upperBound...])
            if body.hasPrefix("\n") { body.removeFirst() }

            for line in headerText.split(whereSeparator: \.isNewline) {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let rawVal = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                let val = unquoteYAML(rawVal)
                switch key {
                case "title":
                    if !val.isEmpty { title = val }
                case "pinned":
                    pinned = val.lowercased() == "true" || val == "1"
                case "tags":
                    let inner = rawVal.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                    if !inner.isEmpty {
                        tags = inner
                            .split(separator: ",")
                            .map { unquoteYAML(String($0).trimmingCharacters(in: .whitespaces)) }
                            .filter { !$0.isEmpty }
                    }
                case "created", "createdat", "created_at":
                    if let d = parseDate(val) { createdAt = d }
                case "updated", "updatedat", "updated_at":
                    if let d = parseDate(val) { updatedAt = d }
                case "applenoteid", "apple_note_id":
                    if !val.isEmpty { appleNoteId = val }
                case "applenotesyncedat", "apple_note_synced_at":
                    if let d = parseDate(val) { appleNoteSyncedAt = d }
                default:
                    break
                }
            }
        }

        return NoteItem(
            relativePath: normalizedRel,
            title: title,
            folder: folder,
            tags: tags,
            pinned: pinned,
            body: body,
            createdAt: createdAt,
            updatedAt: updatedAt,
            appleNoteId: appleNoteId,
            appleNoteSyncedAt: appleNoteSyncedAt
        )
    }

    public static func serializeMarkdownNote(_ note: NoteItem) -> String {
        let escapedTitle = note.title.replacingOccurrences(of: "\"", with: "\\\"")
        let tagList = note.tags.map { "\"\($0.replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: ", ")
        let createdStr = formatISO(note.createdAt)
        let updatedStr = formatISO(note.updatedAt)
        var headerLines = [
            "title: \"\(escapedTitle)\"",
            "tags: [\(tagList)]",
            "pinned: \(note.pinned ? "true" : "false")",
            "createdAt: \"\(createdStr)\"",
            "updatedAt: \"\(updatedStr)\""
        ]
        if let appleNoteId = note.appleNoteId, !appleNoteId.isEmpty {
            let escapedId = appleNoteId.replacingOccurrences(of: "\"", with: "\\\"")
            headerLines.append("appleNoteId: \"\(escapedId)\"")
        }
        if let syncedAt = note.appleNoteSyncedAt {
            headerLines.append("appleNoteSyncedAt: \"\(formatISO(syncedAt))\"")
        }
        return """
        ---
        \(headerLines.joined(separator: "\n"))
        ---

        \(note.body)
        """
    }

    private static func unquoteYAML(_ s: String) -> String {
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")), s.count >= 2 {
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
        }
        return s
    }

    // MARK: - Notes Disk Operations

    public static func loadAllNotes(workspacePath: String) throws -> [NoteItem] {
        try ensureWorkspaceDirectories(at: workspacePath)
        let fm = FileManager.default
        let notesRoot = (workspacePath as NSString).appendingPathComponent("notes")
        let rootURL = URL(fileURLWithPath: notesRoot)
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var notes: [NoteItem] = []
        let canonicalRoot = rootURL.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() == "md" else { continue }
            let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard vals?.isRegularFile == true else { continue }
            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(canonicalRoot + "/") else { continue }
            let rel = String(fullPath.dropFirst(canonicalRoot.count + 1))
            if let raw = try? String(contentsOf: fileURL, encoding: .utf8) {
                notes.append(parseMarkdownNote(raw: raw, relativePath: rel, fallbackDate: vals?.contentModificationDate ?? Date()))
            }
        }

        notes.sort {
            if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
            return $0.updatedAt > $1.updatedAt
        }
        return notes
    }

    public static func saveNote(_ note: NoteItem, workspacePath: String, preserveUpdatedAt: Bool = false) throws -> NoteItem {
        try ensureWorkspaceDirectories(at: workspacePath)
        let notesRoot = (workspacePath as NSString).appendingPathComponent("notes")
        let targetURL = try safeSubpath(baseDir: notesRoot, relPath: note.relativePath)
        try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var updated = note
        if !preserveUpdatedAt {
            updated.updatedAt = Date()
        }
        let content = serializeMarkdownNote(updated)
        try atomicWrite(Data(content.utf8), to: targetURL)
        return updated
    }

    public static func createNote(title: String = "未命名笔记", folder: String = "", workspacePath: String) throws -> NoteItem {
        try ensureWorkspaceDirectories(at: workspacePath)
        let notesRoot = (workspacePath as NSString).appendingPathComponent("notes")
        let baseName = sanitizeFileName(title)
        let cleanFolder = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))

        var candidateRel = cleanFolder.isEmpty ? "\(baseName).md" : "\(cleanFolder)/\(baseName).md"
        var index = 2
        while FileManager.default.fileExists(atPath: (notesRoot as NSString).appendingPathComponent(candidateRel)) {
            candidateRel = cleanFolder.isEmpty ? "\(baseName) \(index).md" : "\(cleanFolder)/\(baseName) \(index).md"
            index += 1
        }

        let now = Date()
        let note = NoteItem(
            relativePath: candidateRel,
            title: title,
            folder: cleanFolder,
            tags: [],
            pinned: false,
            body: "# \(title)\n\n",
            createdAt: now,
            updatedAt: now
        )
        return try saveNote(note, workspacePath: workspacePath)
    }

    public static func deleteNote(relativePath: String, workspacePath: String) throws {
        let notesRoot = (workspacePath as NSString).appendingPathComponent("notes")
        let targetURL = try safeSubpath(baseDir: notesRoot, relPath: relativePath)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try FileManager.default.removeItem(at: targetURL)
        }
    }

    // MARK: - Note Image Assets (`assets/*`)

    private static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "tif", "tiff", "bmp"
    ]

    /// Copies or normalizes a local image file into `<workspacePath>/assets/` and returns its portable relative path (`assets/...`).
    @MainActor
    public static func saveNoteImage(from sourceURL: URL, workspacePath: String) throws -> (relativePath: String, altText: String) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw CoreError("找不到图片文件：\(sourceURL.lastPathComponent)")
        }
        let ext = sourceURL.pathExtension.lowercased()
        guard supportedImageExtensions.contains(ext) else {
            throw CoreError("「\(sourceURL.lastPathComponent)」不是支持的图片格式（支持 PNG / JPG / WebP / GIF / HEIC）。")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let sizeBytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard sizeBytes <= PromptAttachmentLoader.maxImageFileBytes else {
            throw CoreError("图片体积超过 50 MB，请压缩后再插入。")
        }

        try ensureWorkspaceDirectories(at: workspacePath)
        let originalStem = sourceURL.deletingPathExtension().lastPathComponent
        let altText = sanitizeFileName(originalStem)
        let fileStem = sanitizeAssetFileName(originalStem)
        let stamp = imageTimestampPrefix()

        let webSafeDirectly: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]
        if webSafeDirectly.contains(ext) {
            let fileName = "\(stamp)-\(fileStem).\(ext)"
            let relPath = "assets/\(fileName)"
            let destURL = try safeSubpath(baseDir: workspacePath, relPath: relPath)
            let data = try Data(contentsOf: sourceURL)
            try atomicWrite(data, to: destURL)
            return (relPath, altText)
        }

        guard let img = NSImage(contentsOf: sourceURL) else {
            throw CoreError("无法读取图片「\(sourceURL.lastPathComponent)」。")
        }
        return try saveNoteImage(img, suggestedName: altText, workspacePath: workspacePath)
    }

    /// Saves a pasted/captured `NSImage` into `<workspacePath>/assets/` and returns its portable relative path (`assets/...`).
    @MainActor
    public static func saveNoteImage(_ image: NSImage, suggestedName: String = "截图", workspacePath: String) throws -> (relativePath: String, altText: String) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw CoreError("无法编码剪贴板图片。")
        }
        try ensureWorkspaceDirectories(at: workspacePath)

        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: cgImage.width, height: cgImage.height)

        let data: Data
        let ext: String
        if let png = rep.representation(using: .png, properties: [:]), png.count <= 2_500_000 {
            data = png
            ext = "png"
        } else if let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) {
            data = jpg
            ext = "jpg"
        } else if let png = rep.representation(using: .png, properties: [:]) {
            data = png
            ext = "png"
        } else {
            throw CoreError("图片保存编码失败。")
        }

        let altText = sanitizeFileName(suggestedName)
        let fileStem = sanitizeAssetFileName(suggestedName)
        let fileName = "\(imageTimestampPrefix())-\(fileStem).\(ext)"
        let relPath = "assets/\(fileName)"
        let destURL = try safeSubpath(baseDir: workspacePath, relPath: relPath)
        try atomicWrite(data, to: destURL)
        return (relPath, altText)
    }

    /// Sanitizes asset filenames to avoid whitespace and parentheses that break strict Markdown link parsers.
    public static func sanitizeAssetFileName(_ raw: String) -> String {
        let base = sanitizeFileName(raw)
        let replaced = base
            .replacingOccurrences(of: #"[\s\(\)\[\]]+"#, with: "-", options: .regularExpression)
            .replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_. "))
        return replaced.isEmpty ? "image" : replaced
    }

    /// Parses a standalone Markdown image line `![alt](path)` while safely preserving spaces and parentheses
    /// (e.g. macOS screenshots like `assets/20261229-截屏2026-12-29 14.33.35 (2).png`) and optional `"title"` captions.
    public static func parseMarkdownImageLine(_ rawLine: String) -> (alt: String, source: String)? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("!["),
              trimmed.hasSuffix(")"),
              let mid = trimmed.range(of: "](") else { return nil }
        let alt = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<mid.lowerBound])
        var target = String(trimmed[mid.upperBound..<trimmed.index(before: trimmed.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return nil }

        // Handle Markdown angle-bracket destination: ![alt](<path with spaces.png> "optional title")
        if target.hasPrefix("<"), let closeAngle = target.firstIndex(of: ">") {
            let inside = String(target[target.index(after: target.startIndex)..<closeAngle]).trimmingCharacters(in: .whitespaces)
            return inside.isEmpty ? nil : (alt, inside)
        }

        // Strip optional trailing quoted title: `path "caption"` or `path 'caption'`
        if let quoteRegex = try? NSRegularExpression(pattern: #"\s+(?:"[^"]*"|'[^']*')\s*$"#) {
            let ns = target as NSString
            if let match = quoteRegex.firstMatch(in: target, range: NSRange(location: 0, length: ns.length)) {
                target = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespaces)
            }
        }
        guard !target.isEmpty else { return nil }
        return (alt, target)
    }

    /// Resolves a Markdown image target (e.g. `assets/foo.png`, `../assets/foo.png`, or local path) to a local file URL.
    public static func resolveNoteImageURL(_ rawSource: String, workspacePath: String, noteRelativePath: String? = nil) -> URL? {
        let trimmed = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return nil
        }

        let cleaned = trimmed.removingPercentEncoding ?? trimmed
        let fm = FileManager.default

        if cleaned.hasPrefix("file://"), let fileURL = URL(string: trimmed), fm.fileExists(atPath: fileURL.path) {
            return fileURL
        }
        if cleaned.hasPrefix("/") {
            return fm.fileExists(atPath: cleaned) ? URL(fileURLWithPath: cleaned) : nil
        }

        // 1. Direct relative to workspace root (`assets/xxx.png`)
        if let direct = try? safeSubpath(baseDir: workspacePath, relPath: cleaned),
           fm.fileExists(atPath: direct.path) {
            return direct
        }

        // 2. Relative to the note's directory inside `<workspace>/notes/...` (handles `../assets/xxx.png` too)
        let notesRoot = (workspacePath as NSString).appendingPathComponent("notes")
        let noteDir: URL
        if let noteRelativePath, !noteRelativePath.isEmpty {
            noteDir = URL(fileURLWithPath: notesRoot).appendingPathComponent(noteRelativePath).deletingLastPathComponent()
        } else {
            noteDir = URL(fileURLWithPath: notesRoot)
        }
        let resolved = noteDir.appendingPathComponent(cleaned).standardizedFileURL
        let wsCanon = URL(fileURLWithPath: workspacePath).standardizedFileURL.path
        if (resolved.path == wsCanon || resolved.path.hasPrefix(wsCanon + "/")),
           fm.fileExists(atPath: resolved.path) {
            return resolved
        }

        return nil
    }

    /// Extracts local image paths referenced via `![alt](path)` in Markdown (supports spaces and parentheses in filenames).
    public static func extractReferencedImagePaths(from markdown: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for rawLine in markdown.split(whereSeparator: \.isNewline) {
            if let parsed = parseMarkdownImageLine(String(rawLine)) {
                if !seen.contains(parsed.source) {
                    seen.insert(parsed.source)
                    out.append(parsed.source)
                }
            }
        }
        return out
    }

    private static func imageTimestampPrefix() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let shortId = String(UUID().uuidString.prefix(6)).lowercased()
        return "\(f.string(from: Date()))-\(shortId)"
    }

    // MARK: - Todos Disk Operations

    public static func loadTodos(workspacePath: String) throws -> [TodoItem] {
        try ensureWorkspaceDirectories(at: workspacePath)
        let fileURL = URL(fileURLWithPath: workspacePath).appendingPathComponent("todos.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([TodoItem].self, from: data)
    }

    public static func saveTodos(_ todos: [TodoItem], workspacePath: String) throws {
        try ensureWorkspaceDirectories(at: workspacePath)
        let fileURL = URL(fileURLWithPath: workspacePath).appendingPathComponent("todos.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(todos)
        try atomicWrite(data, to: fileURL)
    }

    private static func countBackupFiles(at rootURL: URL) -> Int {
        let fm = FileManager.default
        var fileCount = 0
        if let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in enumerator {
                if url.lastPathComponent.hasSuffix(".tmp") || url.lastPathComponent == ".DS_Store" { continue }
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    fileCount += 1
                }
            }
        }
        return fileCount
    }

    // MARK: - Native macOS ZIP Backup

    public static func exportBackupZip(workspacePath: String, destinationZipPath: String) async throws -> BackupStats {
        try ensureWorkspaceDirectories(at: workspacePath)
        let fm = FileManager.default
        let destURL = URL(fileURLWithPath: destinationZipPath)
        try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationZipPath) {
            try fm.removeItem(atPath: destinationZipPath)
        }

        let rootURL = URL(fileURLWithPath: workspacePath)
        let fileCount = countBackupFiles(at: rootURL)

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                proc.currentDirectoryURL = rootURL
                proc.arguments = ["-r", "-q", destinationZipPath, ".", "-x", "*.tmp", "*.DS_Store"]
                let errPipe = Pipe()
                proc.standardError = errPipe
                do {
                    try proc.run()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    // zip exits 12 when workspace is completely empty; treat as error only on real failures
                    if proc.terminationStatus != 0 && proc.terminationStatus != 12 {
                        let errStr = String(data: errData, encoding: .utf8) ?? "ZIP 打包失败。"
                        continuation.resume(throwing: CoreError(errStr.trimmingCharacters(in: .whitespacesAndNewlines)))
                        return
                    }
                    let attrs = try? FileManager.default.attributesOfItem(atPath: destinationZipPath)
                    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    continuation.resume(returning: BackupStats(zipPath: destinationZipPath, fileCount: fileCount, sizeBytes: size))
                } catch {
                    continuation.resume(throwing: CoreError("无法启动系统 zip 工具：\(error.localizedDescription)"))
                }
            }
        }
    }

    // MARK: - Helpers

    private static func safeSubpath(baseDir: String, relPath: String) throws -> URL {
        let base = URL(fileURLWithPath: baseDir).standardizedFileURL
        let target = base.appendingPathComponent(relPath).standardizedFileURL
        guard target.path == base.path || target.path.hasPrefix(base.path + "/") else {
            throw CoreError("文件路径超出数据目录范围。")
        }
        return target
    }

    private static func atomicWrite(_ data: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
    }
}
