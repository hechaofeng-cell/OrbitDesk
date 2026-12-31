import AppKit
import OrbitDeskCore
import PDFKit
import SwiftUI

enum PdfTool: String, CaseIterable, Identifiable {
    case read = "阅读"
    case text = "文字"
    case highlight = "高亮"
    case draw = "手绘"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .read: "cursorarrow"
        case .text: "character.textbox"
        case .highlight: "highlighter"
        case .draw: "pencil.tip"
        }
    }
}

struct PdfEdit: Identifiable {
    let id = UUID()
    let pageIndex: Int // 0-based original page index
    let tool: Kind
    var normalizedPoints: [CGPoint] = []
    var text: String = ""

    enum Kind {
        case text
        case highlight
        case draw
        case deletePage
    }
}

struct NativePdfEditorView: View {
    let bytes: Data
    @Binding var edits: [PdfEdit]
    let handle: DocumentEditorHandle
    let onChanged: (Bool) -> Void
    let onAskAI: (String) -> Void

    @State private var document: PDFDocument?
    @State private var loadError: String = ""
    @State private var currentPageIndex: Int = 0
    @State private var zoomScale: CGFloat = 1.0
    @State private var tool: PdfTool = .read
    @State private var textDraft: String = ""
    @State private var activeDraftEdit: PdfEdit?
    @State private var pdfViewBox = PDFViewBox()

    private var visiblePageIndices: [Int] {
        guard let count = document?.pageCount else { return [] }
        let deleted = Set(edits.filter { $0.tool == .deletePage }.map(\.pageIndex))
        return (0..<count).filter { !deleted.contains($0) }
    }

    private var visiblePosition: Int {
        visiblePageIndices.firstIndex(of: currentPageIndex) ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            // Native macOS PDF Annotation Toolbar
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        if visiblePosition > 0 {
                            currentPageIndex = visiblePageIndices[visiblePosition - 1]
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(visiblePosition <= 0)

                    Text("\(visiblePageIndices.isEmpty ? 0 : visiblePosition + 1) / \(visiblePageIndices.count)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(minWidth: 44)

                    Button {
                        if visiblePosition + 1 < visiblePageIndices.count {
                            currentPageIndex = visiblePageIndices[visiblePosition + 1]
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(visiblePosition + 1 >= visiblePageIndices.count)

                    Divider().frame(height: 14)

                    Button {
                        zoomScale = max(0.5, zoomScale - 0.25)
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button("\(Int(zoomScale * 100))%") {
                        zoomScale = 1.0
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(minWidth: 38)

                    Button {
                        zoomScale = min(4.0, zoomScale + 0.25)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Spacer(minLength: 4)

                    Picker("批注工具", selection: $tool) {
                        ForEach(PdfTool.allCases) { t in
                            Label(t.rawValue, systemImage: t.icon).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 230)

                    Button {
                        if !edits.isEmpty {
                            edits.removeLast()
                            onChanged(!edits.isEmpty)
                        }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(edits.isEmpty)
                    .help("撤销上一步批注")

                    Button {
                        confirmDeletePage()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(visiblePageIndices.count < 2)
                    .help("删除当前页（保存前可撤销）")
                }

                if tool == .text {
                    TextField("输入文字批注后，在下方页面点按放置", text: $textDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(MacTheme.windowBackground.opacity(0.6))

            Divider().opacity(0.45)

            if !loadError.isEmpty {
                Text(loadError)
                    .font(.system(size: 13))
                    .foregroundStyle(MacTheme.dangerRed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let doc = document, let page = doc.page(at: currentPageIndex) {
                ScrollView([.vertical, .horizontal]) {
                    let pageBounds = page.bounds(for: .cropBox)
                    let isRotated = page.rotation % 180 != 0
                    let baseW = isRotated ? pageBounds.height : pageBounds.width
                    let baseH = isRotated ? pageBounds.width : pageBounds.height
                    let renderW = max(320, baseW * zoomScale)
                    let renderH = renderW * (baseH / max(1, baseW))

                    ZStack {
                        SinglePagePDFView(
                            document: doc,
                            pageIndex: currentPageIndex,
                            box: pdfViewBox
                        )
                        .allowsHitTesting(tool == .read)

                        // Interactive Annotation Canvas Overlay
                        PdfAnnotationOverlay(
                            pageIndex: currentPageIndex,
                            edits: edits,
                            activeEdit: activeDraftEdit
                        )
                        .contentShape(Rectangle())
                        .allowsHitTesting(tool != .read)
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    let pt = CGPoint(
                                        x: min(max(value.location.x / renderW, 0), 1),
                                        y: min(max(value.location.y / renderH, 0), 1)
                                    )
                                    switch tool {
                                    case .read:
                                        break
                                    case .text:
                                        let trimmed = textDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !trimmed.isEmpty else { return }
                                        activeDraftEdit = PdfEdit(pageIndex: currentPageIndex, tool: .text, normalizedPoints: [pt], text: trimmed)
                                    case .highlight:
                                        if var existing = activeDraftEdit {
                                            existing.normalizedPoints = [existing.normalizedPoints.first ?? pt, pt]
                                            activeDraftEdit = existing
                                        } else {
                                            activeDraftEdit = PdfEdit(pageIndex: currentPageIndex, tool: .highlight, normalizedPoints: [pt, pt])
                                        }
                                    case .draw:
                                        if var existing = activeDraftEdit {
                                            existing.normalizedPoints.append(pt)
                                            activeDraftEdit = existing
                                        } else {
                                            activeDraftEdit = PdfEdit(pageIndex: currentPageIndex, tool: .draw, normalizedPoints: [pt])
                                        }
                                    }
                                }
                                .onEnded { _ in
                                    if let finished = activeDraftEdit {
                                        edits.append(finished)
                                        activeDraftEdit = nil
                                        onChanged(true)
                                    }
                                }
                        )
                    }
                    .frame(width: renderW, height: renderH)
                    .background(Color.white)
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
                    .padding(20)
                }
                .background(MacTheme.subtleFill)
            } else {
                ProgressView("正在加载 PDF…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Text("使用原生 PDFKit 渲染 · 批注保存后合入页面，含数字签名的文档不支持直接覆盖。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MacTheme.textTertiary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(MacTheme.windowBackground.opacity(0.4))
        }
        .onAppear {
            loadDocument()
            registerHandle()
        }
        .onDisappear {
            handle.serialize = nil
            handle.requestSelection = nil
        }
    }

    private func loadDocument() {
        guard let doc = PDFDocument(data: bytes) else {
            loadError = "无法读取 PDF，请检查密码或文件格式。"
            return
        }
        if doc.isLocked {
            loadError = "此 PDF 已加密保护，请使用专用工具处理。"
            return
        }
        document = doc
        currentPageIndex = visiblePageIndices.first ?? 0
    }

    private func registerHandle() {
        handle.requestSelection = {
            let selected = pdfViewBox.pdfView?.currentSelection?.string ?? ""
            onAskAI(selected)
        }
        handle.serialize = {
            let changes = edits
            return try await Task.detached(priority: .userInitiated) { [bytes] in
                try Self.serializeFlattenedPdf(bytes: bytes, edits: changes)
            }.value
        }
    }

    private func confirmDeletePage() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "移除当前页？"
        alert.informativeText = "保存前可随时点按撤销恢复。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "移除此页")
        guard alert.runModal() == .alertSecondButtonReturn else { return }

        let oldPos = visiblePosition
        edits.append(PdfEdit(pageIndex: currentPageIndex, tool: .deletePage))
        onChanged(true)
        let remaining = visiblePageIndices
        if !remaining.isEmpty {
            currentPageIndex = remaining[min(oldPos, remaining.count - 1)]
        }
    }

    nonisolated private static func serializeFlattenedPdf(bytes: Data, edits: [PdfEdit]) throws -> Data {
        guard let doc = PDFDocument(data: bytes) else {
            throw CoreError("无法重新读取原始 PDF。")
        }
        // Refuse overwriting digitally signed PDFs
        for idx in 0..<doc.pageCount {
            if let page = doc.page(at: idx) {
                for ann in page.annotations {
                    if ann.widgetFieldType == .signature || ann.type == "Sig" {
                        throw CoreError("检测到数字签名，无法直接覆盖。")
                    }
                }
            }
        }

        let deletedPages = Set(edits.filter { $0.tool == .deletePage }.map(\.pageIndex))
        let outDoc = PDFDocument()
        var outIndex = 0

        for idx in 0..<doc.pageCount where !deletedPages.contains(idx) {
            guard let srcPage = doc.page(at: idx) else { continue }
            let pageEdits = edits.filter { $0.pageIndex == idx && $0.tool != .deletePage }
            if pageEdits.isEmpty {
                outDoc.insert(srcPage, at: outIndex)
            } else {
                let flattened = try renderFlattenedPage(srcPage, edits: pageEdits)
                outDoc.insert(flattened, at: outIndex)
            }
            outIndex += 1
        }

        guard let data = outDoc.dataRepresentation(), data.starts(with: Data("%PDF-".utf8)) else {
            throw CoreError("生成 PDF 数据失败。")
        }
        return data
    }

    nonisolated private static func renderFlattenedPage(_ page: PDFPage, edits: [PdfEdit]) throws -> PDFPage {
        let cropBox = page.bounds(for: .cropBox)
        let isRotated = page.rotation % 180 != 0
        let width = isRotated ? cropBox.height : cropBox.width
        let height = isRotated ? cropBox.width : cropBox.height

        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: width, height: height)
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CoreError("创建 PDF 绘图上下文失败。")
        }

        ctx.beginPDFPage(nil)
        // Draw original PDF page in its display orientation
        page.draw(with: .cropBox, to: ctx)

        // Overlay edits in flipped top-left normalized coordinates
        ctx.saveGState()
        ctx.translateBy(x: 0, y: height)
        ctx.scaleBy(x: 1, y: -1)

        for edit in edits {
            guard let first = edit.normalizedPoints.first,
                  let last = edit.normalizedPoints.last else { continue }
            switch edit.tool {
            case .highlight:
                ctx.setFillColor(NSColor(red: 1.0, green: 0.80, blue: 0.0, alpha: 0.38).cgColor)
                let rect = CGRect(
                    x: min(first.x, last.x) * width,
                    y: min(first.y, last.y) * height,
                    width: max(abs(last.x - first.x) * width, width * 0.08),
                    height: max(abs(last.y - first.y) * height, width * 0.025)
                )
                ctx.fill(rect)
            case .draw:
                ctx.setStrokeColor(NSColor(red: 0.10, green: 0.34, blue: 0.68, alpha: 1).cgColor)
                ctx.setLineWidth(max(1.5, width * 0.003))
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: first.x * width, y: first.y * height))
                for pt in edit.normalizedPoints.dropFirst() {
                    ctx.addLine(to: CGPoint(x: pt.x * width, y: pt.y * height))
                }
                ctx.strokePath()
            case .text:
                let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsCtx
                let fontSize = max(10, width * 0.024)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
                    .foregroundColor: NSColor(red: 0.10, green: 0.24, blue: 0.53, alpha: 1)
                ]
                (edit.text as NSString).draw(at: CGPoint(x: first.x * width, y: first.y * height - fontSize), withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            case .deletePage:
                break
            }
        }
        ctx.restoreGState()
        ctx.endPDFPage()
        ctx.closePDF()

        guard let singleDoc = PDFDocument(data: pdfData as Data),
              let resultPage = singleDoc.page(at: 0) else {
            throw CoreError("合入 PDF 批注失败。")
        }
        return resultPage
    }
}

private final class PDFViewBox {
    weak var pdfView: PDFView?
}

private struct SinglePagePDFView: NSViewRepresentable {
    let document: PDFDocument
    let pageIndex: Int
    let box: PDFViewBox

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.displayDirection = .vertical
        view.autoScales = true
        view.displaysPageBreaks = false
        view.backgroundColor = .white
        view.document = document
        if let page = document.page(at: pageIndex) {
            view.go(to: page)
        }
        box.pdfView = view
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document {
            view.document = document
        }
        if let page = document.page(at: pageIndex), view.currentPage !== page {
            view.go(to: page)
        }
        view.autoScales = true
        box.pdfView = view
    }
}

private struct PdfAnnotationOverlay: View {
    let pageIndex: Int
    let edits: [PdfEdit]
    let activeEdit: PdfEdit?

    var body: some View {
        Canvas { ctx, size in
            let all = edits.filter { $0.pageIndex == pageIndex } + (activeEdit.map { [$0] } ?? [])
            for edit in all {
                guard let first = edit.normalizedPoints.first,
                      let last = edit.normalizedPoints.last else { continue }
                switch edit.tool {
                case .highlight:
                    let rect = CGRect(
                        x: min(first.x, last.x) * size.width,
                        y: min(first.y, last.y) * size.height,
                        width: max(abs(last.x - first.x) * size.width, size.width * 0.08),
                        height: max(abs(last.y - first.y) * size.height, size.width * 0.025)
                    )
                    ctx.fill(Path(rect), with: .color(Color(red: 1, green: 0.8, blue: 0, opacity: 0.4)))
                case .draw:
                    var path = Path()
                    path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                    for pt in edit.normalizedPoints.dropFirst() {
                        path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
                    }
                    ctx.stroke(
                        path,
                        with: .color(Color(red: 0.10, green: 0.34, blue: 0.68)),
                        style: StrokeStyle(lineWidth: max(1.5, size.width * 0.003), lineCap: .round, lineJoin: .round)
                    )
                case .text:
                    let fontSize = max(11, size.width * 0.024)
                    let resolved = ctx.resolve(
                        Text(edit.text)
                            .font(.system(size: fontSize, weight: .medium))
                            .foregroundStyle(Color(red: 0.10, green: 0.24, blue: 0.53))
                    )
                    ctx.draw(resolved, at: CGPoint(x: first.x * size.width, y: first.y * size.height), anchor: .bottomLeading)
                case .deletePage:
                    break
                }
            }
        }
    }
}
