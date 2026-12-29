import OrbitDeskCore
import SwiftUI

/// Sidebar smart filters & completion ring rendered when `activeMode == .todos`.
struct TodosSidebarContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                ForEach(TodoSmartFilter.allCases) { filter in
                    let active = model.todoFilter == filter
                    let count = countFor(filter)
                    Button {
                        model.todoFilter = filter
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: filter.icon)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(active ? Color.accentColor : MacTheme.textSecondary)
                                .frame(width: 16)
                            Text(filter.rawValue)
                                .font(.system(size: 13, weight: active ? .semibold : .regular))
                                .foregroundStyle(MacTheme.textPrimary)
                            Spacer()
                            Text("\(count)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(MacTheme.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(active ? MacTheme.selectedFill : .clear)
                        )
                        .contentShape(Rectangle())
                        .macHover(cornerRadius: 7)
                        .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)

            Divider().opacity(0.45)

            // Compact Completion Progress Summary Card
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(MacTheme.subtleFill, lineWidth: 5)
                        Circle()
                            .trim(from: 0, to: model.todoCompletionRate)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(Int((model.todoCompletionRate * 100).rounded()))%")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    }
                    .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("总体完成度")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("\(model.todos.filter(\.completed).count) / \(model.todos.count) 项已完成")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textSecondary)
                    }
                }

                Divider().opacity(0.4)

                ReminderSyncButton()
                Button {
                    model.exportWorkspaceZipBackup()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "archivebox")
                            .font(.system(size: 11.5))
                        Text("导出笔记、图片和待办 ZIP 备份…")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("⇧⌘B")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(MacTheme.textTertiary)
                    }
                    .foregroundStyle(MacTheme.textSecondary)
                    .padding(.vertical, 3)
                    .pointingHandCursor()
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(10)

            Spacer()
        }
    }

    private func countFor(_ filter: TodoSmartFilter) -> Int {
        switch filter {
        case .today: model.todos.filter { !$0.completed && ($0.isDueToday || $0.isOverdue) }.count
        case .active: model.todos.filter { !$0.completed }.count
        case .completed: model.todos.filter(\.completed).count
        case .all: model.todos.count
        }
    }
}

/// Apple Reminders / Things-inspired Todos detail workspace with Subtasks & auto progress calculation.
struct TodosDetailView: View {
    @Environment(AppModel.self) private var model

    @State private var quickTitle: String = ""
    @State private var quickPriority: TodoPriority = .medium
    @State private var quickDueToday: Bool = false
    @State private var quickProject: String = ""
    @State private var newSubtaskTitle: String = ""

    private var selectedTodo: TodoItem? {
        guard let id = model.selectedTodoId else { return nil }
        return model.todos.first { $0.id == id }
    }

    var body: some View {
        @Bindable var model = model

        HSplitView {
            // Left: Quick Add + Task List
            VStack(spacing: 0) {
                // Header & Quick Add Bar
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(model.todoFilter.rawValue)
                            .font(.system(size: 20, weight: .semibold))
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(MacTheme.textTertiary)
                            TextField("筛选待办…", text: $model.todoSearchText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .frame(width: 150)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                    }

                    // Quick Add Island
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.accentColor)

                        TextField("添加新待办，按下 Return 创建…", text: $quickTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13.5))
                            .onSubmit { submitQuickTodo() }

                        Menu {
                            ForEach(TodoPriority.allCases) { p in
                                Button("优先级：\(p.label)") { quickPriority = p }
                            }
                        } label: {
                            Text(quickPriority.label)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(priorityColor(quickPriority))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(priorityColor(quickPriority).opacity(0.12), in: Capsule())
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()

                        Button {
                            quickDueToday.toggle()
                        } label: {
                            Label("今天", systemImage: quickDueToday ? "sun.max.fill" : "sun.max")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(quickDueToday ? MacTheme.editAmber : MacTheme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(quickDueToday ? MacTheme.editAmber.opacity(0.14) : MacTheme.subtleFill, in: Capsule())
                                .pointingHandCursor()
                        }
                        .buttonStyle(.plain)

                        Button("添加") { submitQuickTodo() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(quickTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .pointingHandCursor(!quickTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(MacTheme.controlSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(MacTheme.hairline, lineWidth: 0.75)
                    )
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 12)

                Divider().opacity(0.45)

                // Task Rows
                let items = model.filteredTodos
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(MacTheme.textTertiary)
                        Text("当前列表暂无待办")
                            .font(.system(size: 13))
                            .foregroundStyle(MacTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(items) { item in
                                TodoRowView(
                                    item: item,
                                    isSelected: model.selectedTodoId == item.id,
                                    onToggle: { model.toggleTodo(item.id) },
                                    onSelect: { model.selectedTodoId = item.id },
                                    onDelete: { model.deleteTodo(item.id) }
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .background(MacTheme.canvasBackground)

            // Right: Selected Todo Detail & Subtasks Inspector
            if let item = selectedTodo {
                todoInspector(item)
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 380, maxHeight: .infinity)
            }
        }
    }

    private func submitQuickTodo() {
        let proj = quickProject.isEmpty ? model.currentWorkspace.currentChat.folderName : quickProject
        let cleanProj = proj == "Projects" || proj == "未选择项目" ? "" : proj
        _ = model.addTodo(
            title: quickTitle,
            priority: quickPriority,
            dueDate: quickDueToday ? Date() : nil,
            projectTag: cleanProj
        )
        quickTitle = ""
    }

    private func todoInspector(_ item: TodoItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("任务详情")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacTheme.textSecondary)
                    Spacer()
                    Button(role: .destructive) {
                        model.deleteTodo(item.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundStyle(MacTheme.dangerRed)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help("删除任务")
                }

                TextField("任务标题", text: Binding(
                    get: { item.title },
                    set: { val in
                        var copy = item
                        copy.title = val
                        model.updateTodo(copy)
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14, weight: .medium))

                // Priority & Project tag
                HStack(spacing: 10) {
                    Picker("优先级", selection: Binding(
                        get: { item.priority },
                        set: { p in
                            var copy = item
                            copy.priority = p
                            model.updateTodo(copy)
                        }
                    )) {
                        ForEach(TodoPriority.allCases) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                }

                // Due date toggle & picker
                HStack {
                    Toggle("截止日期", isOn: Binding(
                        get: { item.dueDate != nil },
                        set: { on in
                            var copy = item
                            copy.dueDate = on ? Date() : nil
                            model.updateTodo(copy)
                        }
                    ))
                    .font(.system(size: 12.5))

                    Spacer()

                    if let due = item.dueDate {
                        DatePicker("", selection: Binding(
                            get: { due },
                            set: { next in
                                var copy = item
                                copy.dueDate = next
                                model.updateTodo(copy)
                            }
                        ), displayedComponents: .date)
                        .labelsHidden()
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.textTertiary)
                    TextField("关联项目标签（可选）", text: Binding(
                        get: { item.projectTag },
                        set: { tag in
                            var copy = item
                            copy.projectTag = tag
                            model.updateTodo(copy)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                }

                Divider().opacity(0.45)

                // Subtasks + Automatic Completion Progress
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("子任务")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        if !item.subtasks.isEmpty {
                            Text("\(Int((item.progress * 100).rounded()))%")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    if !item.subtasks.isEmpty {
                        ProgressView(value: item.progress)
                            .tint(Color.accentColor)
                    }

                    ForEach(item.subtasks) { sub in
                        HStack(spacing: 8) {
                            Button {
                                model.toggleSubtask(todoId: item.id, subtaskId: sub.id)
                            } label: {
                                Image(systemName: sub.completed ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(sub.completed ? MacTheme.connectedGreen : MacTheme.textTertiary)
                                    .pointingHandCursor()
                            }
                            .buttonStyle(.plain)

                            Text(sub.title)
                                .font(.system(size: 12.5))
                                .strikethrough(sub.completed)
                                .foregroundStyle(sub.completed ? MacTheme.textTertiary : MacTheme.textPrimary)
                            Spacer()
                            Button {
                                model.deleteSubtask(todoId: item.id, subtaskId: sub.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(MacTheme.textTertiary)
                                    .pointingHandCursor()
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }

                    HStack(spacing: 6) {
                        TextField("添加子任务后按 Return…", text: $newSubtaskTitle)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .onSubmit {
                                model.addSubtask(to: item.id, title: newSubtaskTitle)
                                newSubtaskTitle = ""
                            }
                        Button("添加") {
                            model.addSubtask(to: item.id, title: newSubtaskTitle)
                            newSubtaskTitle = ""
                        }
                        .controlSize(.small)
                        .disabled(newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 6) {
                    Text("备注")
                        .font(.system(size: 12.5, weight: .semibold))
                    TextEditor(text: Binding(
                        get: { item.notes },
                        set: { val in
                            var copy = item
                            copy.notes = val
                            model.updateTodo(copy)
                        }
                    ))
                    .font(.system(size: 12.5))
                    .frame(minHeight: 110)
                    .padding(6)
                    .background(MacTheme.canvasBackground, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(MacTheme.hairline, lineWidth: 0.6))
                }
            }
            .padding(16)
        }
        .background(MacTheme.windowBackground.opacity(0.6))
    }

    private func priorityColor(_ p: TodoPriority) -> Color {
        switch p {
        case .high: MacTheme.dangerRed
        case .medium: MacTheme.editAmber
        case .low: MacTheme.textSecondary
        }
    }
}

private struct TodoRowView: View {
    let item: TodoItem
    let isSelected: Bool
    let onToggle: () -> Void
    let onSelect: () -> Void
    let onDelete: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(item.completed ? MacTheme.connectedGreen : priorityColor)
                    .pointingHandCursor()
            }
            .buttonStyle(.plain)

            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .strikethrough(item.completed)
                        .foregroundStyle(item.completed ? MacTheme.textTertiary : MacTheme.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        if !item.projectTag.isEmpty {
                            Text("#\(item.projectTag)")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        if let due = item.dueDate {
                            Text(due.formatted(date: .abbreviated, time: .omitted))
                                .font(.system(size: 10.5))
                                .foregroundStyle(item.isOverdue ? MacTheme.dangerRed : MacTheme.textTertiary)
                        }
                        if !item.subtasks.isEmpty {
                            let done = item.subtasks.filter(\.completed).count
                            Text("子任务 \(done)/\(item.subtasks.count) · \(Int((item.progress * 100).rounded()))%")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(MacTheme.textSecondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .pointingHandCursor()
            }
            .buttonStyle(.plain)

            if hovered {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.textTertiary)
                        .pointingHandCursor()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? MacTheme.selectedFill : (hovered ? MacTheme.hoverFill : .clear))
        )
        .onHover { hovered = $0 }
    }

    private var priorityColor: Color {
        switch item.priority {
        case .high: MacTheme.dangerRed
        case .medium: MacTheme.editAmber
        case .low: MacTheme.textTertiary
        }
    }
}
