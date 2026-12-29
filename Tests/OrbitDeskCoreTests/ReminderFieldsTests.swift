import Foundation
import Testing
import OrbitDeskCore

@Test func independentReminderEditsPreserveMetadata() {
    let todo = TodoItem(title: "初稿", projectTag: "项目", subtasks: [.init(title: "核对")])
    let base = ReminderFields(todo)
    var local = base, remote = base
    local.notes = "备注"
    local.priority = .high
    remote.done = true
    let result = base.merged(local: local, remote: remote).applying(to: todo)
    #expect(result.completed && result.priority == .high)
    #expect(result.notes == local.notes)
    #expect(result.projectTag == todo.projectTag && result.subtasks == todo.subtasks)
    #expect(result.id == todo.id)
}

@Test func reminderConflictAndDatePrecision() {
    let base = ReminderFields(TodoItem(title: "A", dueDate: Date(timeIntervalSince1970: 119)))
    var local = base, remote = base
    local.title = "B"
    remote.title = "C"
    remote.due = nil
    #expect(base.due == Date(timeIntervalSince1970: 60))
    #expect(base.merged(local: local, remote: remote) == remote)
}
