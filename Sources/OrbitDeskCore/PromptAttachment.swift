import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Lightweight persisted metadata rendered on sent user bubbles (never stores megabytes of base64/text in history JSON).
public struct AttachmentSummary: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: PromptAttachment.Kind
    public var sizeBytes: Int
    public var detailLabel: String

    public init(
        id: UUID = UUID(),
        name: String,
        kind: PromptAttachment.Kind,
        sizeBytes: Int,
        detailLabel: String
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.detailLabel = detailLabel
    }

    public var iconName: String {
        switch kind {
        case .image: "photo"
        case .document: "doc.richtext"
        case .text: "doc.text"
        }
    }
}

/// Ephemeral in-memory attachment staged in the composer and transmitted inline over JSON-RPC/HTTP
/// without saving any file to the remote host disk.
public struct PromptAttachment: Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case image
        case document
        case text
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    public var mimeType: String
    public var sizeBytes: Int
    public var detailLabel: String
    public var extractedText: String?
    public var imageBase64: String?
    public var thumbnailData: Data?

    public init(
        id: UUID = UUID(),
        name: String,
        kind: Kind,
        mimeType: String,
        sizeBytes: Int,
        detailLabel: String,
        extractedText: String? = nil,
        imageBase64: String? = nil,
        thumbnailData: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.detailLabel = detailLabel
        self.extractedText = extractedText
        self.imageBase64 = imageBase64
        self.thumbnailData = thumbnailData
    }

    public var imageDataURI: String? {
        guard let imageBase64, !imageBase64.isEmpty else { return nil }
        return "data:\(mimeType);base64,\(imageBase64)"
    }

    public var summary: AttachmentSummary {
        AttachmentSummary(
            id: id,
            name: name,
            kind: kind,
            sizeBytes: sizeBytes,
            detailLabel: detailLabel
        )
    }
}

public enum PromptAttachmentLoader {
    public static let maxRawFileBytes = 30 * 1024 * 1024      // 30 MB for plain text / code
    public static let maxImageFileBytes = 50 * 1024 * 1024    // 50 MB raw image (auto-resized & compressed)
    public static let maxDocumentFileBytes = 200 * 1024 * 1024 // 200 MB for PDF / PPTX / DOCX / XLSX (extracts compact text)
    public static let maxExtractedCharacters = 120_000
    public static let maxImageDimension: CGFloat = 2048
    public static let maxPDFPages = 120
    public static let maxXLSXSheets = 20
    public static let maxXLSXRowsPerSheet = 500

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "tif", "tiff", "bmp"
    ]

    private static let officeDocumentExtensions: Set<String> = [
        "docx", "doc", "rtf", "odt"
    ]

    private static let extractableDocumentExtensions: Set<String> = [
        "pdf", "pptx", "xlsx", "docx", "doc", "rtf", "odt"
    ]

    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "mdown", "csv", "tsv", "json", "jsonl", "ndjson",
        "yaml", "yml", "toml", "xml", "html", "htm", "css", "scss", "less", "svg",
        "js", "mjs", "cjs", "ts", "tsx", "jsx", "py", "swift", "go", "rs", "java",
        "kt", "kts", "c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm", "rb", "php",
        "sql", "sh", "zsh", "bash", "fish", "tex", "bib", "sty", "cls", "ini",
        "cfg", "conf", "env", "properties", "log", "diff", "patch", "graphql",
        "proto", "cmake", "gradle", "makefile", "dockerfile", "gitignore", "r",
        "jl", "lua", "pl", "dart", "vue", "svelte", "astro"
    ]

    /// Loads any supported local file into an in-memory `PromptAttachment` (never writes to remote hosts).
    public static func load(from url: URL) throws -> PromptAttachment {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw CoreError("找不到文件：\(url.lastPathComponent)")
        }
        guard !isDir.boolValue else {
            throw CoreError("「\(url.lastPathComponent)」是文件夹，请拖入具体文件作为附件。")
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        let sizeBytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()

        let limitBytes: Int
        let limitLabel: String
        if extractableDocumentExtensions.contains(ext) {
            limitBytes = maxDocumentFileBytes
            limitLabel = "200 MB"
        } else if imageExtensions.contains(ext) {
            limitBytes = maxImageFileBytes
            limitLabel = "50 MB"
        } else {
            limitBytes = maxRawFileBytes
            limitLabel = "30 MB"
        }
        guard sizeBytes <= limitBytes else {
            throw CoreError("「\(name)」体积（\(formatSize(sizeBytes))）超过当前类型上限（\(limitLabel)），无法作为内联附件发送。")
        }

        if imageExtensions.contains(ext) {
            guard let img = NSImage(contentsOf: url) else {
                throw CoreError("无法读取图片「\(name)」。")
            }
            return try encodeImage(img, name: name, originalExt: ext, rawBytes: sizeBytes)
        }

        if ext == "pdf" {
            return try extractPDF(from: url, name: name, sizeBytes: sizeBytes)
        }

        if ext == "pptx" {
            return try extractPPTX(from: url, name: name, sizeBytes: sizeBytes)
        }

        if ext == "ppt" {
            throw CoreError("暂不支持旧版二进制 .ppt 格式；请在 PowerPoint / WPS / Keynote 中另存为 .pptx 或导出为 PDF 后拖入。")
        }

        if ext == "xlsx" {
            return try extractXLSX(from: url, name: name, sizeBytes: sizeBytes)
        }

        if ext == "xls" {
            throw CoreError("暂不支持旧版二进制 .xls 格式；请另存为 .xlsx 或 .csv 后拖入。")
        }

        if officeDocumentExtensions.contains(ext) {
            return try extractOfficeDocument(from: url, name: name, ext: ext, sizeBytes: sizeBytes)
        }

        return try extractPlainText(from: url, name: name, ext: ext, sizeBytes: sizeBytes)
    }

    @MainActor
    public static func loadFromImage(_ image: NSImage, suggestedName: String = "剪贴板图片.png") throws -> PromptAttachment {
        try encodeImage(image, name: suggestedName, originalExt: "png", rawBytes: 0)
    }

    // MARK: - Format-Specific Extractors

    private static func encodeImage(_ image: NSImage, name: String, originalExt: String, rawBytes: Int) throws -> PromptAttachment {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw CoreError("无法编码图片「\(name)」。")
        }

        let resized = downscaleIfNeeded(cgImage: cgImage, maxDimension: maxImageDimension)
        let rep = NSBitmapImageRep(cgImage: resized)
        rep.size = NSSize(width: resized.width, height: resized.height)

        let preferPNG = (originalExt == "png" || originalExt == "gif" || originalExt == "webp")
        let encodedData: Data
        let mimeType: String
        let formatLabel: String

        if preferPNG,
           let png = rep.representation(using: .png, properties: [:]),
           png.count <= 1_800_000 {
            encodedData = png
            mimeType = "image/png"
            formatLabel = "PNG"
        } else if let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.84]) {
            encodedData = jpg
            mimeType = "image/jpeg"
            formatLabel = "JPG"
        } else if let png = rep.representation(using: .png, properties: [:]) {
            encodedData = png
            mimeType = "image/png"
            formatLabel = "PNG"
        } else {
            throw CoreError("图片「\(name)」压缩失败。")
        }

        let thumbCG = downscaleIfNeeded(cgImage: resized, maxDimension: 72)
        let thumbRep = NSBitmapImageRep(cgImage: thumbCG)
        let thumbData = thumbRep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])

        let finalSize = rawBytes > 0 ? rawBytes : encodedData.count
        let detail = "\(formatLabel) · \(resized.width)×\(resized.height) · \(formatSize(encodedData.count))"
        return PromptAttachment(
            name: name,
            kind: .image,
            mimeType: mimeType,
            sizeBytes: finalSize,
            detailLabel: detail,
            imageBase64: encodedData.base64EncodedString(),
            thumbnailData: thumbData
        )
    }

    private static func downscaleIfNeeded(cgImage: CGImage, maxDimension: CGFloat) -> CGImage {
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let longest = max(width, height)
        guard longest > maxDimension, longest > 0 else { return cgImage }

        let scale = maxDimension / longest
        let targetW = max(1, Int((width * scale).rounded()))
        let targetH = max(1, Int((height * scale).rounded()))

        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cgImage
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? cgImage
    }

    private static func extractPDF(from url: URL, name: String, sizeBytes: Int) throws -> PromptAttachment {
        guard let doc = PDFDocument(url: url) else {
            throw CoreError("无法解析 PDF「\(name)」。")
        }
        let pageCount = doc.pageCount
        guard pageCount > 0 else {
            throw CoreError("PDF「\(name)」内容为空。")
        }

        let limit = min(pageCount, maxPDFPages)
        var sections: [String] = []
        sections.reserveCapacity(limit)
        for idx in 0..<limit {
            guard let page = doc.page(at: idx) else { continue }
            let text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                sections.append("--- 第 \(idx + 1) 页 ---\n\(text)")
            }
        }

        if sections.isEmpty {
            // Single-page scanned PDF fallback: render directly as an image attachment so vision models can read it!
            if pageCount == 1, let firstPage = doc.page(at: 0) {
                let rendered = firstPage.thumbnail(of: NSSize(width: 1600, height: 1600), for: .mediaBox)
                return try encodeImage(rendered, name: name, originalExt: "jpg", rawBytes: sizeBytes)
            }
            throw CoreError("「\(name)」未检测到可提取文字（可能是纯图片扫描 PDF），建议截图后直接粘贴或拖入图片附件。")
        }

        var combined = sections.joined(separator: "\n\n")
        if pageCount > limit {
            combined += "\n\n[...PDF 共 \(pageCount) 页，仅提取前 \(limit) 页...]"
        }
        let clamped = clampText(combined)
        let detail = "PDF · \(pageCount) 页 · \(formatSize(sizeBytes))"
        return PromptAttachment(
            name: name,
            kind: .document,
            mimeType: "application/pdf",
            sizeBytes: sizeBytes,
            detailLabel: detail,
            extractedText: clamped
        )
    }

    private static func extractOfficeDocument(from url: URL, name: String, ext: String, sizeBytes: Int) throws -> PromptAttachment {
        let docType: NSAttributedString.DocumentType
        let mime: String
        let label: String
        switch ext {
        case "docx":
            docType = .officeOpenXML
            mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            label = "Word"
        case "doc":
            docType = .docFormat
            mime = "application/msword"
            label = "Word"
        case "rtf":
            docType = .rtf
            mime = "application/rtf"
            label = "RTF"
        default:
            docType = .openDocument
            mime = "application/vnd.oasis.opendocument.text"
            label = "文档"
        }

        let attr: NSAttributedString
        do {
            attr = try NSAttributedString(
                url: url,
                options: [.documentType: docType],
                documentAttributes: nil
            )
        } catch {
            throw CoreError("无法解析文档「\(name)」：\(error.localizedDescription)")
        }

        let cleaned = attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw CoreError("文档「\(name)」未提取到文字内容。")
        }

        let clamped = clampText(cleaned)
        return PromptAttachment(
            name: name,
            kind: .document,
            mimeType: mime,
            sizeBytes: sizeBytes,
            detailLabel: "\(label) · \(formatSize(sizeBytes))",
            extractedText: clamped
        )
    }

    /// Extracts slide text, tables, and speaker notes from `.pptx` by selectively unzipping only the lightweight XML entries
    /// (skips embedded high-res images/videos so even 100+ MB decks extract in milliseconds without writing anything to remote).
    private static func extractPPTX(from url: URL, name: String, sizeBytes: Int) throws -> PromptAttachment {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-pptx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        try runUnzip(
            archivePath: url.path,
            patterns: ["ppt/slides/slide*.xml", "ppt/notesSlides/notesSlide*.xml"],
            destinationDir: tmpDir.path
        )

        let slidesDir = tmpDir.appendingPathComponent("ppt/slides", isDirectory: true)
        let notesDir = tmpDir.appendingPathComponent("ppt/notesSlides", isDirectory: true)
        let slideFiles = numberedXMLFiles(in: slidesDir, prefix: "slide")
        guard !slideFiles.isEmpty else {
            throw CoreError("无法从「\(name)」读取幻灯片内容，请确认文件未损坏且未加密。")
        }

        var sections: [String] = []
        sections.reserveCapacity(slideFiles.count)
        for (slideNum, slideURL) in slideFiles {
            guard let data = try? Data(contentsOf: slideURL) else { continue }
            let slideText = PPTXSlideXMLParser.extractText(from: data)
            var noteText = ""
            let noteURL = notesDir.appendingPathComponent("notesSlide\(slideNum).xml")
            if let noteData = try? Data(contentsOf: noteURL) {
                let rawNote = PPTXSlideXMLParser.extractText(from: noteData)
                // Filter out lone slide number placeholders in speaker notes
                let filteredLines = rawNote
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && $0 != "\(slideNum)" }
                noteText = filteredLines.joined(separator: "\n")
            }

            if slideText.isEmpty && noteText.isEmpty {
                sections.append("--- 第 \(slideNum) 页 ---\n（本页无提取到的纯文本，可能主要为图片或图表）")
            } else if noteText.isEmpty {
                sections.append("--- 第 \(slideNum) 页 ---\n\(slideText)")
            } else if slideText.isEmpty {
                sections.append("--- 第 \(slideNum) 页 ---\n[演讲者备注]\n\(noteText)")
            } else {
                sections.append("--- 第 \(slideNum) 页 ---\n\(slideText)\n\n[演讲者备注]\n\(noteText)")
            }
        }

        let combined = sections.joined(separator: "\n\n")
        let clamped = clampText(combined)
        return PromptAttachment(
            name: name,
            kind: .document,
            mimeType: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            sizeBytes: sizeBytes,
            detailLabel: "PPTX · \(slideFiles.count) 页 · \(formatSize(sizeBytes))",
            extractedText: clamped
        )
    }

    /// Extracts worksheet tables from `.xlsx` by selectively unzipping only workbook/sharedStrings/sheet XML entries.
    private static func extractXLSX(from url: URL, name: String, sizeBytes: Int) throws -> PromptAttachment {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-xlsx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        try runUnzip(
            archivePath: url.path,
            patterns: ["xl/workbook.xml", "xl/sharedStrings.xml", "xl/worksheets/sheet*.xml"],
            destinationDir: tmpDir.path
        )

        let sheetsDir = tmpDir.appendingPathComponent("xl/worksheets", isDirectory: true)
        let sheetFiles = numberedXMLFiles(in: sheetsDir, prefix: "sheet")
        guard !sheetFiles.isEmpty else {
            throw CoreError("无法从「\(name)」读取 Excel 工作表，请确认文件未损坏且未加密。")
        }

        let sharedStrings: [String]
        if let ssData = try? Data(contentsOf: tmpDir.appendingPathComponent("xl/sharedStrings.xml")) {
            sharedStrings = XLSXSharedStringsParser.parse(from: ssData)
        } else {
            sharedStrings = []
        }

        let sheetNames: [String]
        if let wbData = try? Data(contentsOf: tmpDir.appendingPathComponent("xl/workbook.xml")) {
            sheetNames = XLSXWorkbookParser.parseSheetNames(from: wbData)
        } else {
            sheetNames = []
        }

        let limitedSheets = Array(sheetFiles.prefix(maxXLSXSheets))
        var sections: [String] = []
        for (idx, item) in limitedSheets.enumerated() {
            let (sheetNum, sheetURL) = item
            guard let data = try? Data(contentsOf: sheetURL) else { continue }
            let sheetTitle = idx < sheetNames.count ? sheetNames[idx] : "Sheet\(sheetNum)"
            let (rows, truncated) = XLSXSheetParser.parseRows(from: data, sharedStrings: sharedStrings, maxRows: maxXLSXRowsPerSheet)
            if rows.isEmpty { continue }
            var body = rows.joined(separator: "\n")
            if truncated {
                body += "\n[...该工作表行数较多，仅提取前 \(maxXLSXRowsPerSheet) 行...]"
            }
            sections.append("--- 工作表：\(sheetTitle) ---\n\(body)")
        }

        guard !sections.isEmpty else {
            throw CoreError("表格「\(name)」未提取到单元格内容。")
        }

        var combined = sections.joined(separator: "\n\n")
        if sheetFiles.count > maxXLSXSheets {
            combined += "\n\n[...共 \(sheetFiles.count) 个工作表，仅提取前 \(maxXLSXSheets) 个...]"
        }
        let clamped = clampText(combined)
        return PromptAttachment(
            name: name,
            kind: .document,
            mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            sizeBytes: sizeBytes,
            detailLabel: "Excel · \(sheetFiles.count) 表 · \(formatSize(sizeBytes))",
            extractedText: clamped
        )
    }

    private static func runUnzip(archivePath: String, patterns: [String], destinationDir: String) throws {
        let inventory = Process()
        inventory.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        inventory.arguments = ["-l", archivePath] + patterns
        let listing = try BoundedProcess().run(inventory, timeout: 15)
        guard inventory.terminationStatus <= 1,
              let summary = String(decoding: listing.out, as: UTF8.self).split(whereSeparator: \.isNewline).last,
              let total = summary.split(whereSeparator: \.isWhitespace).first.flatMap({ Int($0) }),
              (0...maxDocumentFileBytes).contains(total) else {
            throw CoreError("Office 文件内容超过 200 MB 或无法验证解压大小。")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-q", "-o", archivePath] + patterns + ["-d", destinationDir]
        _ = try BoundedProcess().run(proc, timeout: 60)
        // Exit code 0 = ok, 1 = minor warning, 11 = optional glob (e.g. notesSlides) not present
        guard proc.terminationStatus == 0 || proc.terminationStatus == 1 || proc.terminationStatus == 11 else {
            throw CoreError("无法解压 Office 文档（code=\(proc.terminationStatus)），请确认文件未加密或损坏。")
        }
    }

    private static func numberedXMLFiles(in directory: URL, prefix: String) -> [(Int, URL)] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        var items: [(Int, URL)] = []
        for u in urls where u.pathExtension.lowercased() == "xml" {
            let stem = u.deletingPathExtension().lastPathComponent
            guard stem.hasPrefix(prefix), let num = Int(stem.dropFirst(prefix.count)) else { continue }
            items.append((num, u))
        }
        return items.sorted { $0.0 < $1.0 }
    }

    private static func extractPlainText(from url: URL, name: String, ext: String, sizeBytes: Int) throws -> PromptAttachment {
        let knownText = textExtensions.contains(ext) || textExtensions.contains(name.lowercased())
        let data = try Data(contentsOf: url)

        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        if !knownText {
            // Allow extensionless or uncommon text files up to 2 MB as long as they contain no NUL bytes
            guard data.count <= 2 * 1024 * 1024, utf16 || !data.contains(0) else {
                throw CoreError("暂不支持将「\(name)」作为无落盘内联附件；支持图片、PDF、PPT (.pptx)、Word (.docx/.doc/.rtf)、Excel (.xlsx) 及各类文本/代码/CSV/JSON 文件。")
            }
        } else if !utf16 && data.contains(0) {
            throw CoreError("「\(name)」包含二进制字节，无法按纯文本内联读取。")
        }

        let decoded: String?
        if utf16 {
            decoded = String(data: data, encoding: .utf16)
        } else if let utf8 = String(data: data, encoding: .utf8) {
            decoded = utf8
        } else {
            let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            decoded = String(data: data, encoding: gb18030) ?? String(data: data, encoding: .utf16)
        }

        guard let text = decoded, !text.utf8.contains(0) else {
            throw CoreError("无法识别「\(name)」的文本编码。")
        }

        let clamped = clampText(text)
        let extLabel = ext.isEmpty ? "文本" : ext.uppercased()
        return PromptAttachment(
            name: name,
            kind: .text,
            mimeType: "text/plain",
            sizeBytes: sizeBytes,
            detailLabel: "\(extLabel) · \(formatSize(sizeBytes))",
            extractedText: clamped
        )
    }

    private static func clampText(_ text: String) -> String {
        guard text.count > maxExtractedCharacters else { return text }
        let prefix = text.prefix(maxExtractedCharacters)
        return "\(prefix)\n\n[...内容较长，已截断至前 \(maxExtractedCharacters) 字...]"
    }

    public static func formatSize(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.1f MB", kb / 1024.0)
    }
}

/// Formats in-memory `PromptAttachment` lists cleanly for Codex JSON-RPC, Antigravity ACP, and OpenAI-compatible HTTP APIs.
public enum PromptAttachmentFormatter {
    public static func composeTextPrompt(userMessage: String, attachments: [PromptAttachment]) -> String {
        let trimmedUser = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let textAttachments = attachments.filter { ($0.extractedText?.isEmpty == false) }
        let imageAttachments = attachments.filter { $0.kind == .image }

        var parts: [String] = []
        if !trimmedUser.isEmpty {
            parts.append(trimmedUser)
        } else if !attachments.isEmpty {
            parts.append("请查看并分析附带的文件内容。")
        }

        if !imageAttachments.isEmpty && trimmedUser.isEmpty && textAttachments.isEmpty {
            // Keep default instruction concise; images are attached natively as multimodal blocks.
        }

        for att in textAttachments {
            guard let content = att.extractedText, !content.isEmpty else { continue }
            let safeName = att.name.replacingOccurrences(of: "\"", with: "'")
            let safeInfo = att.detailLabel.replacingOccurrences(of: "\"", with: "'")
            parts.append("""
            <attached_file name="\(safeName)" kind="\(att.kind.rawValue)" info="\(safeInfo)">
            \(content)
            </attached_file>
            """)
        }

        return parts.joined(separator: "\n\n")
    }

    /// Builds `turn/start` `input` array for Codex app-server (native `text` + `image` data URI).
    public static func codexUserInputs(userMessage: String, attachments: [PromptAttachment]) -> [[String: Any]] {
        let composedText = composeTextPrompt(userMessage: userMessage, attachments: attachments)
        var inputs: [[String: Any]] = [
            ["type": "text", "text": composedText, "text_elements": []]
        ]
        for att in attachments where att.kind == .image {
            if let dataURI = att.imageDataURI {
                inputs.append([
                    "type": "image",
                    "url": dataURI
                ])
            }
        }
        return inputs
    }

    /// Builds `session/prompt` `prompt` content array for Antigravity / generic ACP (`text` + base64 `image`).
    public static func acpPromptBlocks(userMessage: String, attachments: [PromptAttachment]) -> [[String: Any]] {
        let composedText = composeTextPrompt(userMessage: userMessage, attachments: attachments)
        var blocks: [[String: Any]] = [
            ["type": "text", "text": composedText]
        ]
        for att in attachments where att.kind == .image {
            if let b64 = att.imageBase64, !b64.isEmpty {
                blocks.append([
                    "type": "image",
                    "mimeType": att.mimeType,
                    "data": b64
                ])
            }
        }
        return blocks
    }

    /// Builds OpenAI Chat Completions `user` message `content` (plain String when text-only; multimodal array when images exist).
    public static func openAIUserContent(userMessage: String, attachments: [PromptAttachment]) -> Any {
        let composedText = composeTextPrompt(userMessage: userMessage, attachments: attachments)
        let images = attachments.filter { $0.kind == .image && $0.imageDataURI != nil }
        guard !images.isEmpty else {
            return composedText
        }
        var blocks: [[String: Any]] = [
            ["type": "text", "text": composedText]
        ]
        for att in images {
            if let dataURI = att.imageDataURI {
                blocks.append([
                    "type": "image_url",
                    "image_url": ["url": dataURI]
                ])
            }
        }
        return blocks
    }
}

// MARK: - Lightweight Foundation XML Parsers for PPTX & XLSX

private final class PPTXSlideXMLParser: NSObject, XMLParserDelegate {
    private var inTextRun = false
    private var inTableRow = false
    private var inTableCell = false
    private var currentParagraph = ""
    private var currentCellParagraphs: [String] = []
    private var currentRowCells: [String] = []
    private var outputLines: [String] = []

    static func extractText(from data: Data) -> String {
        let delegate = PPTXSlideXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.outputLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch localName(elementName) {
        case "tr":
            inTableRow = true
            currentRowCells = []
        case "tc":
            inTableCell = true
            currentCellParagraphs = []
        case "p":
            currentParagraph = ""
        case "t":
            inTextRun = true
        case "br":
            currentParagraph += "\n"
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inTextRun {
            currentParagraph += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch localName(elementName) {
        case "t":
            inTextRun = false
        case "p":
            let trimmed = currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if inTableCell {
                    currentCellParagraphs.append(trimmed)
                } else {
                    outputLines.append(trimmed)
                }
            }
            currentParagraph = ""
        case "tc":
            if inTableCell {
                currentRowCells.append(currentCellParagraphs.joined(separator: " "))
                currentCellParagraphs = []
                inTableCell = false
            }
        case "tr":
            if inTableRow {
                let rowText = currentRowCells.joined(separator: " | ").trimmingCharacters(in: .whitespaces)
                if !rowText.isEmpty {
                    outputLines.append(rowText)
                }
                currentRowCells = []
                inTableRow = false
            }
        default:
            break
        }
    }
}

private final class XLSXSharedStringsParser: NSObject, XMLParserDelegate {
    private var strings: [String] = []
    private var inSI = false
    private var inT = false
    private var buffer = ""

    static func parse(from data: Data) -> [String] {
        let delegate = XLSXSharedStringsParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.strings
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if name == "si" {
            inSI = true
            buffer = ""
        } else if inSI && name == "t" {
            inT = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inT { buffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if name == "t" {
            inT = false
        } else if name == "si" {
            strings.append(buffer)
            buffer = ""
            inSI = false
        }
    }
}

private final class XLSXWorkbookParser: NSObject, XMLParserDelegate {
    private var names: [String] = []

    static func parseSheetNames(from data: Data) -> [String] {
        let delegate = XLSXWorkbookParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.names
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if name == "sheet", let sheetName = attributeDict["name"], !sheetName.isEmpty {
            names.append(sheetName)
        }
    }
}

private final class XLSXSheetParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private let maxRows: Int
    private var rows: [String] = []
    private var truncated = false

    private var inRow = false
    private var currentRowCells: [String] = []
    private var currentCellType = ""
    private var inValue = false
    private var inInlineText = false
    private var cellBuffer = ""

    init(sharedStrings: [String], maxRows: Int) {
        self.sharedStrings = sharedStrings
        self.maxRows = maxRows
    }

    static func parseRows(from data: Data, sharedStrings: [String], maxRows: Int) -> ([String], Bool) {
        let delegate = XLSXSheetParser(sharedStrings: sharedStrings, maxRows: maxRows)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return (delegate.rows, delegate.truncated)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch name {
        case "row":
            inRow = true
            currentRowCells = []
        case "c":
            currentCellType = attributeDict["t"] ?? ""
            cellBuffer = ""
        case "v":
            inValue = true
        case "t":
            inInlineText = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue || inInlineText {
            cellBuffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch name {
        case "v":
            inValue = false
        case "t":
            inInlineText = false
        case "c":
            let raw = cellBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved: String
            if currentCellType == "s", let idx = Int(raw), idx >= 0, idx < sharedStrings.count {
                resolved = sharedStrings[idx]
            } else {
                resolved = raw
            }
            let singleLine = resolved.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            currentRowCells.append(singleLine)
            cellBuffer = ""
            currentCellType = ""
        case "row":
            if inRow {
                let joined = currentRowCells.joined(separator: "\t").trimmingCharacters(in: .whitespaces)
                if !joined.isEmpty {
                    if rows.count < maxRows {
                        rows.append(joined)
                    } else {
                        truncated = true
                        parser.abortParsing()
                    }
                }
                currentRowCells = []
                inRow = false
            }
        default:
            break
        }
    }
}
