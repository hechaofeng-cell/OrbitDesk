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
        for name in ["notes", "assets"] {
            _ = try safeSubpath(baseDir: workspacePath, relPath: name)
        }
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
        try loadNoteLibrary(workspacePath: workspacePath).notes
    }

    public static func createNoteFolder(_ input: String, workspacePath: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), name != "全部", name != "根目录",
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)) == nil else {
            throw CoreError("请输入有效的单层文件夹名称，不能使用隐藏名称、路径分隔符、全部或根目录。")
        }
        try ensureWorkspaceDirectories(at: workspacePath)
        let root = (workspacePath as NSString).appendingPathComponent("notes")
        let url = try safeSubpath(baseDir: root, relPath: name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CoreError("该名称已存在。") }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return name
    }

    public static func moveNote(_ note: NoteItem, to folder: String, workspacePath: String) throws -> NoteItem {
        try ensureWorkspaceDirectories(at: workspacePath)
        let root = (workspacePath as NSString).appendingPathComponent("notes")
        let source = try safeSubpath(baseDir: root, relPath: note.relativePath)
        guard source.pathExtension.lowercased() == "md",
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              folder.isEmpty || folder.components(separatedBy: "/").allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else {
            throw CoreError("无效的笔记或文件夹。")
        }
        var moved = note
        moved.folder = folder
        moved.relativePath = folder.isEmpty ? source.lastPathComponent : folder + "/" + source.lastPathComponent
        let destination = try safeSubpath(baseDir: root, relPath: moved.relativePath)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw CoreError("目标文件夹内已有同名文件，未移动笔记。")
        }
        try FileManager.default.moveItem(at: source, to: destination)
        return moved
    }

    public static func loadNoteLibrary(workspacePath: String) throws -> (notes: [NoteItem], folders: Set<String>) {
        try ensureWorkspaceDirectories(at: workspacePath)
        let fm = FileManager.default
        let notesRoot = (workspacePath as NSString).appendingPathComponent("notes")
        let rootURL = URL(fileURLWithPath: notesRoot)
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [])
        }

        var notes: [NoteItem] = []
        var folders = Set<String>()
        let canonicalRoot = rootURL.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            let vals = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey])
            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(canonicalRoot + "/") else { continue }
            let rel = String(fullPath.dropFirst(canonicalRoot.count + 1))
            if vals?.isDirectory == true {
                folders.insert(rel)
                continue
            }
            guard fileURL.pathExtension.lowercased() == "md", vals?.isRegularFile == true else { continue }
            if let raw = try? String(contentsOf: fileURL, encoding: .utf8) {
                notes.append(parseMarkdownNote(raw: raw, relativePath: rel, fallbackDate: vals?.contentModificationDate ?? Date()))
            }
        }

        notes.sort {
            if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
            return $0.updatedAt > $1.updatedAt
        }
        return (notes, folders)
    }

    public static func saveNote(_ note: NoteItem, workspacePath: String, preserveUpdatedAt: Bool = false) throws -> NoteItem {
        try ensureWorkspaceDirectories(at: workspacePath)
        let notesRoot = (workspacePath as NSString).appendingPathComponent("notes")
        let targetURL = try safeSubpath(baseDir: notesRoot, relPath: note.relativePath)
        guard targetURL.pathExtension.lowercased() == "md" else { throw CoreError("无效笔记路径。") }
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
        while FileManager.default.fileExists(atPath: try safeSubpath(baseDir: notesRoot, relPath: candidateRel).path) {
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
        try ensureWorkspaceDirectories(at: workspacePath)
        let targetURL = try safeSubpath(baseDir: notesRoot, relPath: relativePath)
        guard targetURL.pathExtension.lowercased() == "md",
              try targetURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CoreError("只能删除普通 Markdown 笔记。")
        }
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

        guard !cleaned.hasPrefix("/"), !cleaned.contains("://") else { return nil }
        let noteDir = ("notes/" + (noteRelativePath ?? "note.md") as NSString).deletingLastPathComponent
        for relative in [cleaned, noteDir + "/" + cleaned] {
            guard let url = try? safeSubpath(baseDir: workspacePath, relPath: relative),
                  supportedImageExtensions.contains(url.pathExtension.lowercased()),
                  fm.fileExists(atPath: url.path) else { continue }
            return url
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
        let fileURL = try safeSubpath(baseDir: workspacePath, relPath: "todos.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([TodoItem].self, from: data)
    }

    public static func saveTodos(_ todos: [TodoItem], workspacePath: String) throws {
        try ensureWorkspaceDirectories(at: workspacePath)
        let fileURL = try safeSubpath(baseDir: workspacePath, relPath: "todos.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(todos)
        try atomicWrite(data, to: fileURL)
    }

    public static func exportBackupZip(workspacePath: String, destinationZipPath: String) async throws -> BackupStats {
        try await Task.detached(priority: .utility) {
            try buildBackup(workspacePath: workspacePath, destinationZipPath: destinationZipPath)
        }.value
    }

    private static func buildBackup(workspacePath: String, destinationZipPath: String) throws -> BackupStats {
        try ensureWorkspaceDirectories(at: workspacePath)
        let fm = FileManager.default
        let root = URL(fileURLWithPath: workspacePath).standardizedFileURL
        let dest = URL(fileURLWithPath: destinationZipPath)
        guard dest.pathExtension.lowercased() == "zip" else { throw CoreError("请选择 ZIP 文件。") }
        let temp = dest.deletingLastPathComponent().appendingPathComponent(".orbit-\(UUID()).zip")
        defer { try? fm.removeItem(at: temp) }
        var files = [String]()
        for name in ["notes", "assets"] {
            var failure: Error?
            guard let items = fm.enumerator(at: root.appendingPathComponent(name),
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles],
                errorHandler: { _, error in failure = error; return false }) else { throw CoreError("无法读取备份目录。") }
            for case let item as URL in items {
                let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true, values.isRegularFile == true else { continue }
                let ext = item.pathExtension.lowercased()
                guard name == "notes" ? ext == "md" : supportedImageExtensions.contains(ext) else { continue }
                let relative = item.pathComponents.suffix(items.level).joined(separator: "/")
                let entry = name + "/" + relative
                guard !relative.contains(where: { $0.isNewline }) else { throw CoreError("文件名含换行，无法备份。") }
                _ = try safeSubpath(baseDir: workspacePath, relPath: entry)
                files.append(entry)
            }
            if let failure { throw failure }
        }
        if fm.fileExists(atPath: try safeSubpath(baseDir: workspacePath, relPath: "todos.json").path) {
            files.append("todos.json")
        }
        guard !files.isEmpty else { throw CoreError("暂无可备份的数据。") }
        let list = Data((files.joined(separator: "\n") + "\n").utf8)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = root
        proc.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        proc.arguments = ["-q", "-y", "-MM", "-T", temp.path, "-@"]
        let input = Pipe()
        proc.standardInput = input
        try input.fileHandleForWriting.protectPipeWrites()
        try proc.run()
        do {
            try input.fileHandleForWriting.write(contentsOf: list)
            try input.fileHandleForWriting.close()
        } catch {
            try? input.fileHandleForWriting.close()
            proc.waitUntilExit()
            throw error
        }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw CoreError("ZIP 校验失败，已保留原备份。")
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        guard rename(temp.path, dest.path) == 0 else { throw CoreError("无法替换备份。") }
        return BackupStats(zipPath: dest.path, fileCount: files.count, sizeBytes: Int64(size))
    }

    // MARK: - Helpers

    private static func safeSubpath(baseDir: String, relPath: String) throws -> URL {
        let base = URL(fileURLWithPath: baseDir).standardizedFileURL
        let target = base.appendingPathComponent(relPath).standardizedFileURL
        guard !relPath.hasPrefix("/"), target.path.hasPrefix(base.path + "/"), !relPath.contains("\0") else {
            throw CoreError("文件路径超出数据目录范围。")
        }
        var probe = base
        for component in target.pathComponents.dropFirst(base.pathComponents.count) {
            probe.appendPathComponent(component, isDirectory: false)
            var info = stat()
            if lstat(probe.path, &info) == 0 {
                let type = info.st_mode & S_IFMT
                guard type == S_IFDIR || (type == S_IFREG && info.st_nlink == 1 && probe.path == target.path) else {
                    throw CoreError("不允许访问链接或特殊文件。")
                }
            } else if errno != ENOENT { throw CoreError("无法验证工作区路径。") }
        }
        return target
    }

    private static func atomicWrite(_ data: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try data.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
    }
}
