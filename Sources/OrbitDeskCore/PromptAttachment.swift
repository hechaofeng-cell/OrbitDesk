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
    public static let maxRawFileBytes = 30 * 1024 * 1024 // 30 MB guard
    public static let maxExtractedCharacters = 80_000
    public static let maxImageDimension: CGFloat = 2048
    public static let maxPDFPages = 120

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "tif", "tiff", "bmp"
    ]

    private static let officeDocumentExtensions: Set<String> = [
        "docx", "doc", "rtf", "odt"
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
    @MainActor
    public static func load(from url: URL) throws -> PromptAttachment {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw CoreError("找不到文件：\(url.lastPathComponent)")
        }
        guard !isDir.boolValue else {
            throw CoreError("「\(url.lastPathComponent)」是文件夹，请拖入具体文件作为附件。")
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let sizeBytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard sizeBytes <= maxRawFileBytes else {
            throw CoreError("「\(url.lastPathComponent)」体积超过 30 MB，无法直接作为内联附件发送。")
        }

        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()

        if imageExtensions.contains(ext) {
            guard let img = NSImage(contentsOf: url) else {
                throw CoreError("无法读取图片「\(name)」。")
            }
            return try encodeImage(img, name: name, originalExt: ext, rawBytes: sizeBytes)
        }

        if ext == "pdf" {
            return try extractPDF(from: url, name: name, sizeBytes: sizeBytes)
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

    @MainActor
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

    private static func extractPlainText(from url: URL, name: String, ext: String, sizeBytes: Int) throws -> PromptAttachment {
        let knownText = textExtensions.contains(ext) || textExtensions.contains(name.lowercased())
        let data = try Data(contentsOf: url)

        if !knownText {
            // Allow extensionless or uncommon text files up to 2 MB as long as they contain no NUL bytes
            guard data.count <= 2 * 1024 * 1024, !data.contains(0) else {
                throw CoreError("暂不支持将「\(name)」作为无落盘内联附件；支持图片、PDF、Word (.docx/.doc/.rtf) 及各类文本/代码/CSV/JSON 文件。")
            }
        } else if data.contains(0) {
            throw CoreError("「\(name)」包含二进制字节，无法按纯文本内联读取。")
        }

        let decoded: String?
        if let utf8 = String(data: data, encoding: .utf8) {
            decoded = utf8
        } else {
            let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            decoded = String(data: data, encoding: gb18030) ?? String(data: data, encoding: .utf16)
        }

        guard let text = decoded else {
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
