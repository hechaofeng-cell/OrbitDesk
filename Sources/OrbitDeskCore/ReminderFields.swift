import Foundation

/// Only fields shared by both apps participate in conflict resolution.
public struct ReminderFields: Codable, Equatable, Sendable {
    public var title: String
    public var notes: String
    public var done: Bool
    public var priority: TodoPriority
    public var due: Date?

    public init(_ item: TodoItem) {
        title = item.title
        notes = item.notes
        done = item.completed
        priority = item.priority
        due = item.dueDate.map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970 / 60) * 60) }
    }

    public func applying(to item: TodoItem) -> TodoItem {
        var next = item
        next.title = title
        next.notes = notes
        next.completed = done
        next.priority = priority
        next.dueDate = due
        next.updatedAt = Date()
        return next
    }

    public func merged(local: Self, remote: Self) -> Self {
        // Unrelated edits survive. Reminders wins when both changed the same field.
        var result = remote
        if remote.title == title { result.title = local.title }
        if remote.notes == notes { result.notes = local.notes }
        if remote.done == done { result.done = local.done }
        if remote.priority == priority { result.priority = local.priority }
        if remote.due == due { result.due = local.due }
        return result
    }
}
