import AppKit
import OrbitDeskCore
import SwiftUI

struct ComposerView: View {
    @Environment(AppModel.self) private var model
    var workspace: TargetWorkspace
    @Bindable var chat: ChatState

    @State private var editorHeight: CGFloat = 54
    @State private var isFocused: Bool = false

    private var selectedModelOption: ModelOption? {
        let activeName = chat.overrideModel ?? chat.model
        return workspace.models.first { $0.name == activeName }
    }

    private func effortDisplayName(_ level: String) -> String {
        switch level.lowercased() {
        case "none": "None"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra"
        case "max": "Max"
        default: level
        }
    }

    private var canSend: Bool {
        let hasText = !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAttachments = !chat.pendingAttachments.isEmpty
        return !chat.isBusy && (hasText || hasAttachments) && !chat.cwd.isEmpty && !workspace.showArchived
    }

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 8) {
                if !chat.pendingAttachments.isEmpty {
                    PendingAttachmentsStrip(
                        attachments: chat.pendingAttachments,
                        onRemove: { id in model.removeAttachmentFromCurrentChat(id) }
                    )
                }

                MacGrowingTextView(
                    text: $chat.draft,
                    calculatedHeight: $editorHeight,
                    isFocused: $isFocused,
                    placeholder: workspace.showArchived
                        ? "归档视图 · 点按侧边栏「返回最近」后可继续发送"
                        : "给 \(model.target.agent.displayName) 发送消息（支持拖入文件或 ⌘V 粘贴截图，Return 发送）",
                    isDisabled: chat.isLoading || workspace.showArchived,
                    onSubmit: {
                        model.sendCurrentMessage()
                    },
                    onDropFileURLs: { urls in
                        model.handleDroppedURLs(urls)
                    },
                    onPasteImage: { image in
                        model.attachImageToCurrentChat(image)
                    }
                )
                .id(chat.id)
                .frame(height: min(max(editorHeight, 52), 200))

                HStack(spacing: 8) {
                    ProviderMenu()
                    // Add inline attachment button (zero remote disk writes)
                    Button {
                        model.chooseAttachmentsForCurrentChat()
                    } label: {
                        Image(systemName: "paperclip")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MacTheme.textSecondary)
                            .frame(width: 24, height: 24)
                            .background(MacTheme.subtleFill, in: Circle())
                            .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                    .disabled(chat.isBusy || workspace.showArchived)
                    .help("添加附件（图片、PDF、PPTX、Word、Excel、代码或文本；直接内联发送，不写入远端）")

                    // Choose project button
                    Button {
                        model.chooseLocalProject()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 11.5))
                            Text(chat.cwd.isEmpty ? "选取项目" : chat.folderName)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(MacTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(MacTheme.subtleFill, in: Capsule())
                        .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                    .help(chat.cwd.isEmpty ? "选取项目目录" : chat.cwd)

                    // Model & Effort Menus (works for both Codex & Antigravity)
                    if !workspace.models.isEmpty {
                        let activeModelLabel: String = {
                            if let opt = selectedModelOption { return opt.label }
                            return chat.overrideModel ?? chat.model ?? "默认模型"
                        }()
                        Menu {
                            Button {
                                chat.overrideModel = nil
                                chat.effort = nil
                            } label: {
                                Text("\(model.target.agent.displayName) 默认模型")
                            }
                            Divider()
                            ForEach(workspace.models) { opt in
                                Button {
                                    chat.overrideModel = opt.name
                                    if let cur = chat.effort, !opt.efforts.contains(cur) {
                                        chat.effort = nil
                                    }
                                } label: {
                                    if (chat.overrideModel ?? chat.model) == opt.name {
                                        Label(opt.label, systemImage: "checkmark")
                                    } else {
                                        Text(opt.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "cpu")
                                    .font(.system(size: 10.5))
                                Text(activeModelLabel)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(MacTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(MacTheme.subtleFill, in: Capsule())
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(chat.isBusy)

                        let availableEfforts: [String] = {
                            if let opt = selectedModelOption { return opt.efforts }
                            // For Antigravity default model before explicit selection, expose common thinking levels
                            if model.target.agent == .agy, let firstWithEfforts = workspace.models.first(where: { !$0.efforts.isEmpty }) {
                                return firstWithEfforts.efforts
                            }
                            return []
                        }()
                        if !availableEfforts.isEmpty {
                            Menu {
                                Button("默认强度") { chat.effort = nil }
                                Divider()
                                ForEach(availableEfforts, id: \.self) { level in
                                    Button {
                                        chat.effort = level
                                    } label: {
                                        let label = effortDisplayName(level)
                                        if chat.effort == level {
                                            Label(label, systemImage: "checkmark")
                                        } else {
                                            Text(label)
                                        }
                                    }
                                }
                            } label: {
                                Text(chat.effort.map(effortDisplayName) ?? "默认强度")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(MacTheme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(MacTheme.subtleFill, in: Capsule())
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .disabled(chat.isBusy)
                        }
                    }

                    Spacer(minLength: 8)

                    // 4-Tier Native Popover Permission Picker (只读规划 / 请求批准 / 自动批准 / 完全访问)
                    PermissionPopoverButton(
                        selection: $chat.permissionMode,
                        headerTitle: "此对话权限",
                        disabled: chat.isBusy
                    )

                    // Circular Send / Stop Button
                    Button {
                        if chat.isBusy {
                            model.stopCurrentChat()
                        } else {
                            model.sendCurrentMessage()
                        }
                    } label: {
                        Image(systemName: chat.isBusy ? "stop.fill" : "arrow.up")
                            .font(.system(size: chat.isBusy ? 11 : 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(
                                Circle()
                                    .fill(chat.isBusy ? MacTheme.dangerRed : (canSend ? Color.accentColor : MacTheme.textTertiary.opacity(0.45)))
                            )
                            .pointingHandCursor(chat.isBusy || canSend)
                    }
                    .buttonStyle(.plain)
                    .disabled(!chat.isBusy && !canSend)
                    .help(chat.isBusy ? "停止本轮请求" : "发送消息 (Return)")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(MacTheme.controlSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isFocused ? Color.accentColor.opacity(0.55) : MacTheme.hairline, lineWidth: isFocused ? 1.2 : 0.8)
            )
            .shadow(color: .black.opacity(0.06), radius: 10, y: 3)

            Text("\(model.target.isRemote ? "通过 SSH 在 \(model.target.host) 执行" : "使用本机 CLI") · \(chat.permissionMode.title)：\(chat.permissionMode.subtitle)")
                .font(.system(size: 10.5))
                .foregroundStyle(chat.permissionMode.isHighRisk ? MacTheme.highRiskRust : MacTheme.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// 4-tier native macOS popover permission selector styled after Antigravity & Codex desktop apps.
struct PermissionPopoverButton: View {
    @Binding var selection: PermissionMode
    var headerTitle: String = "此对话权限"
    var disabled: Bool = false

    @State private var isPresented = false
    @State private var hoveredMode: PermissionMode?

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: selection.iconName)
                    .font(.system(size: 11.5, weight: .medium))
                Text(selection.title)
                    .font(.system(size: 11.5, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .opacity(0.7)
            }
            .foregroundStyle(capsuleForeground)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(Capsule().fill(capsuleBackground))
            .overlay(Capsule().stroke(capsuleBorder, lineWidth: 0.75))
            .pointingHandCursor(!disabled)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(headerTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MacTheme.textSecondary)
                    Spacer()
                    Text("按对话生效")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MacTheme.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 4)

                ForEach(PermissionMode.allCases) { mode in
                    if mode == .askApproval {
                        Divider()
                            .opacity(0.5)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                    }
                    permissionRow(mode)
                }
            }
            .padding(8)
            .frame(width: 326)
        }
    }

    private func permissionRow(_ mode: PermissionMode) -> some View {
        let isSelected = selection == mode
        let isHovered = hoveredMode == mode
        let isDanger = mode.isHighRisk

        return Button {
            selection = mode
            isPresented = false
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: mode.iconName)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isDanger ? MacTheme.highRiskRust : (isSelected ? Color.accentColor : MacTheme.textSecondary))
                    .frame(width: 18, height: 20)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(mode.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isDanger ? MacTheme.highRiskRust : MacTheme.textPrimary)

                    Text(mode.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isDanger ? MacTheme.highRiskRust.opacity(0.82) : MacTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(1.5)
                }

                Spacer(minLength: 6)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isDanger ? MacTheme.highRiskRust : Color.accentColor)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isHovered ? MacTheme.hoverFill : (isSelected ? MacTheme.subtleFill : .clear))
            )
            .contentShape(Rectangle())
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredMode = inside ? mode : (hoveredMode == mode ? nil : hoveredMode)
        }
    }

    private var capsuleForeground: Color {
        switch selection {
        case .readOnly, .askApproval: MacTheme.textSecondary
        case .autoApprove: Color.accentColor
        case .fullAccess: MacTheme.highRiskRust
        }
    }

    private var capsuleBackground: Color {
        switch selection {
        case .readOnly, .askApproval: MacTheme.subtleFill
        case .autoApprove: Color.accentColor.opacity(0.10)
        case .fullAccess: MacTheme.highRiskRust.opacity(0.11)
        }
    }

    private var capsuleBorder: Color {
        switch selection {
        case .readOnly, .askApproval: .clear
        case .autoApprove: Color.accentColor.opacity(0.28)
        case .fullAccess: MacTheme.highRiskRust.opacity(0.35)
        }
    }
}

/// Horizontal strip of staged in-memory attachments displayed right above the composer editor.
struct PendingAttachmentsStrip: View {
    let attachments: [PromptAttachment]
    let onRemove: (UUID) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(attachments) { att in
                    HStack(spacing: 7) {
                        if att.kind == .image, let thumb = att.thumbnailData, let nsImg = NSImage(data: thumb) {
                            Image(nsImage: nsImg)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 22, height: 22)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        } else {
                            Image(systemName: att.summary.iconName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 22, height: 22)
                                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(att.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(MacTheme.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 160, alignment: .leading)
                            Text(att.detailLabel)
                                .font(.system(size: 9.5))
                                .foregroundStyle(MacTheme.textTertiary)
                                .lineLimit(1)
                        }

                        Button {
                            onRemove(att.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(MacTheme.textTertiary)
                                .pointingHandCursor()
                        }
                        .buttonStyle(.plain)
                        .help("移除附件")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(MacTheme.hairline, lineWidth: 0.7)
                    )
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

/// Compact read-only attachment pills displayed above sent user messages in single chat & collaboration rooms.
struct SentAttachmentPills: View {
    let attachments: [AttachmentSummary]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(attachments) { att in
                HStack(spacing: 5) {
                    Image(systemName: att.iconName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text(att.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MacTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 180, alignment: .leading)
                    if !att.detailLabel.isEmpty {
                        Text(att.detailLabel)
                            .font(.system(size: 10))
                            .foregroundStyle(MacTheme.textTertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(MacTheme.controlSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(MacTheme.hairline, lineWidth: 0.7)
                )
            }
        }
    }
}

/// Native AppKit NSTextView wrapper with IME-safe Return submission, Shift-Return newline,
/// smooth auto-growth, file-drop interception (no ugly raw local path dump), and ⌘V image paste.
struct MacGrowingTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var calculatedHeight: CGFloat
    @Binding var isFocused: Bool
    var placeholder: String
    var isDisabled: Bool
    var onSubmit: () -> Void
    var onDropFileURLs: (([URL]) -> Void)? = nil
    var onPasteImage: ((NSImage) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        context.coordinator.textView = textView
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainerInset = NSSize(width: 0, height: 4)
        textView.textContainer?.widthTracksTextView = true
        textView.font = NSFont.systemFont(ofSize: 14)
        textView.textColor = .labelColor
        textView.placeholderString = placeholder
        textView.autoresizingMask = [.width]
        textView.registerForDraggedTypes([.fileURL, .string])

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        if textView.string != text {
            textView.replaceDraft(text)
        }
        textView.isEditable = !isDisabled
        textView.placeholderString = placeholder
        context.coordinator.recalculateHeight(textView)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacGrowingTextView
        weak var textView: ComposerNSTextView?

        init(_ parent: MacGrowingTextView) {
            self.parent = parent
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.isFocused = true
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.isFocused = false
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            let clipped = tv.string.count > 32_000 ? String(tv.string.prefix(32_000)) : tv.string
            if clipped != tv.string { tv.replaceDraft(clipped) }
            parent.text = clipped
            recalculateHeight(tv)
        }

        func recalculateHeight(_ textView: NSTextView) {
            guard let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else { return }
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer).height + 14
            let clamped = min(max(used, 52), 200)
            if abs(parent.calculatedHeight - clamped) > 1 {
                Task { @MainActor in
                    self.parent.calculatedHeight = clamped
                }
            }
        }

        func handleReturn() {
            parent.onSubmit()
        }
    }

    final class ComposerNSTextView: NSTextView {
        private let editHistory = UndoManager()
        override var undoManager: UndoManager? { editHistory }

        func replaceDraft(_ value: String) {
            breakUndoCoalescing()
            string = value
            editHistory.removeAllActions()
        }
        weak var coordinator: Coordinator?
        var placeholderString: String = "" {
            didSet { needsDisplay = true }
        }

        override func keyDown(with event: NSEvent) {
            // Return (36) or Numpad Enter (76) without Shift and without active IME composition
            let isReturn = event.keyCode == 36 || event.keyCode == 76
            let hasShift = event.modifierFlags.contains(.shift)
            if isReturn && !hasShift && !hasMarkedText() {
                coordinator?.handleReturn()
                return
            }
            super.keyDown(with: event)
        }

        private static let imagePasteboardTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("public.heic")
        ]

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            super.readablePasteboardTypes + [.fileURL] + Self.imagePasteboardTypes
        }

        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(paste(_:)) && isEditable {
                let pb = NSPasteboard.general
                if pb.availableType(from: [.fileURL] + Self.imagePasteboardTypes) != nil {
                    return true
                }
            }
            return super.validateUserInterfaceItem(item)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            if coordinator?.parent.onDropFileURLs != nil,
               let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                return .copy
            }
            return super.draggingEntered(sender)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            if let onDrop = coordinator?.parent.onDropFileURLs,
               let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                onDrop(urls)
                return true
            }
            return super.performDragOperation(sender)
        }

        override func paste(_ sender: Any?) {
            let pb = NSPasteboard.general
            if let onDrop = coordinator?.parent.onDropFileURLs,
               let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                onDrop(urls)
                return
            }
            if let onPasteImage = coordinator?.parent.onPasteImage,
               let imgType = pb.availableType(from: Self.imagePasteboardTypes) {
                if let data = pb.data(forType: imgType), let img = NSImage(data: data) {
                    onPasteImage(img)
                    return
                }
                if let img = NSImage(pasteboard: pb) {
                    onPasteImage(img)
                    return
                }
            }
            super.paste(sender)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty && !placeholderString.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font ?? NSFont.systemFont(ofSize: 14),
                    .foregroundColor: NSColor.placeholderTextColor
                ]
                let rect = NSRect(x: 5, y: 4, width: bounds.width - 10, height: bounds.height - 8)
                (placeholderString as NSString).draw(in: rect, withAttributes: attrs)
            }
        }
    }
}
