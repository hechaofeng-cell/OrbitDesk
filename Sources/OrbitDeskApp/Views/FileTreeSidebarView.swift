import OrbitDeskCore
import SwiftUI

/// Recursive lazy-loading project directory tree supporting both Local Mac and connected Remote SSH hosts.
struct FileTreeSidebarView: View {
    @Environment(AppModel.self) private var model
    let host: String
    let cwd: String
    let activeFile: String?
    let onSelectFile: (String) -> Void

    @State private var childrenByPath: [String: [FileEntry]] = [:]
    @State private var expandedDirs: Set<String> = ["."]
    @State private var loadingDirs: Set<String> = []
    @State private var rootError: String = ""
    @State private var filterText: String = ""

    private var rootFolderName: String {
        let trimmed = cwd.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "/" : (cwd as NSString).lastPathComponent
    }

    var body: some View {
        VStack(spacing: 0) {
            // Tree Header
            HStack(spacing: 6) {
                if !host.isEmpty {
                    Circle()
                        .fill(MacTheme.connectedGreen)
                        .frame(width: 6.5, height: 6.5)
                }
                Image(systemName: "folder.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.accentColor)
                Text(rootFolderName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MacTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button {
                    Task { await refreshAllExpanded() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .foregroundStyle(MacTheme.textSecondary)
                .macHover(cornerRadius: 4)
                .pointingHandCursor()
                .help("刷新目录树")
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 6)

            // Quick file filter
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(MacTheme.textTertiary)
                TextField("筛选当前展开文件", text: $filterText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !filterText.isEmpty {
                    Button { filterText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(MacTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(.horizontal, 8)
            .padding(.bottom, 6)

            Divider().opacity(0.45)

            if !rootError.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(rootError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.dangerRed)
                    if host.isEmpty {
                        Button("定位原上级目录…") {
                            model.revealProjectOrAncestor(cwd: cwd)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(10)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if loadingDirs.contains(".") && childrenByPath["."] == nil {
                            ProgressView()
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 20)
                        } else {
                            let flatNodes = flattenedTree(parent: ".", depth: 0)
                            ForEach(flatNodes) { node in
                                FileTreeRow(
                                    node: node,
                                    host: host,
                                    cwd: cwd,
                                    isSelected: activeFile == node.relativePath,
                                    isExpanded: expandedDirs.contains(node.relativePath),
                                    isLoading: loadingDirs.contains(node.relativePath),
                                    onTap: {
                                        if node.isDirectory {
                                            toggleDir(node.relativePath)
                                        } else {
                                            onSelectFile(node.relativePath)
                                        }
                                    },
                                    onOpenInTab: {
                                        onSelectFile(node.relativePath)
                                    }
                                )
                            }

                            if flatNodes.isEmpty && !loadingDirs.contains(".") {
                                Text(filterText.isEmpty ? "目录为空" : "未找到匹配文件")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(MacTheme.textTertiary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, 24)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                }
            }
        }
        .background(MacTheme.windowBackground.opacity(0.55))
        .task(id: "\(host):\(cwd)") {
            childrenByPath = [:]
            expandedDirs = ["."]
            rootError = ""
            await loadDirectory(".")
        }
    }

    private func toggleDir(_ relPath: String) {
        if expandedDirs.contains(relPath) {
            expandedDirs.remove(relPath)
        } else {
            expandedDirs.insert(relPath)
            if childrenByPath[relPath] == nil {
                Task { await loadDirectory(relPath) }
            }
        }
    }

    private func loadDirectory(_ relPath: String) async {
        guard !cwd.isEmpty else { return }
        loadingDirs.insert(relPath)
        defer { loadingDirs.remove(relPath) }
        do {
            let entries = try await model.listDirectoryEntries(host: host, cwd: cwd, relativePath: relPath)
            childrenByPath[relPath] = entries
            if relPath == "." { rootError = "" }
        } catch {
            if relPath == "." {
                rootError = error.localizedDescription
            }
        }
    }

    private func refreshAllExpanded() async {
        let targets = Array(expandedDirs).sorted()
        for dir in targets {
            await loadDirectory(dir)
        }
    }

    private func flattenedTree(parent: String, depth: Int) -> [TreeNode] {
        guard let entries = childrenByPath[parent] else { return [] }
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out: [TreeNode] = []
        for entry in entries {
            let rel = parent == "." ? entry.name : "\(parent)/\(entry.name)"
            let node = TreeNode(relativePath: rel, name: entry.name, isDirectory: entry.isDirectory, depth: depth)
            if entry.isDirectory {
                let childNodes = expandedDirs.contains(rel) ? flattenedTree(parent: rel, depth: depth + 1) : []
                if query.isEmpty || entry.name.lowercased().contains(query) || !childNodes.isEmpty {
                    out.append(node)
                    out.append(contentsOf: childNodes)
                }
            } else {
                if query.isEmpty || entry.name.lowercased().contains(query) || rel.lowercased().contains(query) {
                    out.append(node)
                }
            }
        }
        return out
    }
}

private struct TreeNode: Identifiable {
    let relativePath: String
    let name: String
    let isDirectory: Bool
    let depth: Int
    var id: String { relativePath }
}

private struct FileTreeRow: View {
    @Environment(AppModel.self) private var model
    let node: TreeNode
    let host: String
    let cwd: String
    let isSelected: Bool
    let isExpanded: Bool
    let isLoading: Bool
    let onTap: () -> Void
    let onOpenInTab: () -> Void

    @State private var hovered = false

    private var fileReq: FileRequest {
        FileRequest(host: host, cwd: cwd, file: node.relativePath)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                if node.isDirectory {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(MacTheme.textTertiary)
                            .frame(width: 12)
                    }
                } else {
                    Spacer().frame(width: 12)
                }

                Image(systemName: iconName)
                    .font(.system(size: 12))
                    .foregroundStyle(iconColor)
                    .frame(width: 15)

                Text(node.name)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? MacTheme.textPrimary : MacTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)
            }
            .padding(.leading, CGFloat(node.depth) * 14 + 6)
            .padding(.trailing, 8)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(isSelected ? MacTheme.selectedFill : (hovered ? MacTheme.hoverFill : .clear))
            )
            .contentShape(Rectangle())
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(node.relativePath)
        .contextMenu {
            if !node.isDirectory {
                Button("在右侧打开预览") { onOpenInTab() }
            }
            Button("引用路径到输入框") {
                let chat = model.currentWorkspace.currentChat
                let snippet = "`\(node.relativePath)` "
                if model.activeMode == .collab, let id = model.selectedCollabRoomId {
                    let draft = model.collabDrafts[id] ?? ""
                    model.collabDrafts[id] = draft + (draft.last?.isWhitespace == false ? " " : "") + snippet
                    return
                }
                chat.draft += (chat.draft.isEmpty || chat.draft.hasSuffix(" ") || chat.draft.hasSuffix("\n")) ? snippet : " " + snippet
            }
            Button("拷贝相对路径") { model.copyText(node.relativePath) }
            Button("拷贝绝对路径") { model.copyText("\(cwd)/\(node.relativePath)") }
            if host.isEmpty {
                Divider()
                if !node.isDirectory {
                    Button("快速查看 (Quick Look)") { model.quickLookFile(fileReq) }
                    Button("使用默认应用打开") { model.openInDefaultApp(fileReq) }
                }
                Button("在访达中显示") { model.revealInFinder(fileReq) }
            }
        }
    }

    private var iconName: String {
        if node.isDirectory { return isExpanded ? "folder.fill" : "folder" }
        let ext = (node.name as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "txt": return "doc.plaintext"
        case "pdf": return "doc.richtext"
        case "docx", "doc": return "doc.text.fill"
        case "png", "jpg", "jpeg", "webp", "gif", "svg": return "photo"
        case "swift", "ts", "tsx", "js", "jsx", "py", "rs", "go", "json", "yml", "yaml", "sh", "html", "css":
            return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }

    private var iconColor: Color {
        if node.isDirectory { return Color.accentColor.opacity(0.85) }
        let ext = (node.name as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return Color(nsColor: .systemRed).opacity(0.85)
        case "docx", "doc": return Color(nsColor: .systemBlue).opacity(0.85)
        case "md", "markdown": return Color(nsColor: .systemIndigo).opacity(0.85)
        case "swift": return Color(nsColor: .systemOrange).opacity(0.9)
        default: return MacTheme.textSecondary
        }
    }
}
