// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

/// One task: what to do, an optional due date with whether a time was
/// given, an optional `#project`, and a priority where 1 is most urgent.
/// Labels ride along for a later Todoist-backed store; the local store
/// leaves them alone.
struct TaskItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var due: Date?
    var dueHasTime: Bool
    var project: String?
    var priority: Int
    var labels: [String]
    var completedAt: Date?
    var createdAt: Date

    var isCompleted: Bool { completedAt != nil }

    init(id: String = UUID().uuidString, title: String, due: Date? = nil,
         dueHasTime: Bool = false, project: String? = nil, priority: Int = 4,
         labels: [String] = [], completedAt: Date? = nil, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.due = due
        self.dueHasTime = dueHasTime
        self.project = project
        self.priority = priority
        self.labels = labels
        self.completedAt = completedAt
        self.createdAt = createdAt
    }
}

/// What a task backend does. The protocol stays UI-agnostic on purpose so a
/// Todoist-backed store can plug in later without touching the island.
protocol TaskStore: AnyObject, ObservableObject {
    var tasks: [TaskItem] { get }
    /// Manual positions keyed by task id, for the row menu's move commands.
    var manualOrder: [String: Int] { get }
    func add(_ parsed: ParsedTaskLine) -> TaskItem
    func complete(id: String)
    func reopen(id: String)
    func delete(id: String)
    /// Approves a task waiting on Steven: `state:waiting` becomes
    /// `state:done`. The Todoist store also posts an approval comment.
    func approve(id: String)
    /// Rewrites a row from an edited line: title, due, project and
    /// priority. Clearing the date leaves the task with no date.
    /// Labels stay as they are.
    func update(id: String, with parsed: ParsedTaskLine)
    /// Removes a row for good. The Todoist store really deletes it on
    /// the server through the queue, unlike `delete` which only hides.
    func remove(id: String)
    /// Moves a row one step up or down inside its group. A no-op at the
    /// group's edge.
    func move(id: String, up: Bool)
    /// Saves a new manual order for these rows, first to last: they take the
    /// positions they already held, in the new sequence. Rows without a
    /// position get one first.
    func setOrder(_ ids: [String])
}

/// Manual positions for the move commands, as a small id to order map
/// in the same container folder as the tasks. Both stores share the
/// shape so the order survives restarts and Todoist polls. Unknown ids
/// take the next number, so a new task lands at the bottom of its group.
final class TaskOrderStore {
    private var order: [String: Int] = [:]
    private let fileURL: URL?
    private let lock = NSLock()

    init(directory: URL?) {
        self.fileURL = directory?.appendingPathComponent("task-order.json", isDirectory: false)
        load()
    }

    /// The current map, for the grouped sort.
    func current() -> [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        return order
    }

    /// Hands every unknown id the next number, in the order given.
    func ensure(ids: [String]) {
        lock.lock()
        var next = (order.values.max() ?? 0) + 1
        var changed = false
        for id in ids where order[id] == nil {
            order[id] = next
            next += 1
            changed = true
        }
        if changed { saveLocked() }
        lock.unlock()
    }

    /// Swaps two rows' positions. Both must already have one.
    func swap(_ first: String, _ second: String) {
        lock.lock()
        if let a = order[first], let b = order[second] {
            order[first] = b
            order[second] = a
            saveLocked()
        }
        lock.unlock()
    }

    /// Gives these rows the positions they already hold as a set, in the
    /// sequence given. Rows without a position get one first.
    func reorder(_ ids: [String]) {
        ensure(ids: ids)
        lock.lock()
        let slots = ids.compactMap { order[$0] }.sorted()
        if slots.count == ids.count, Set(ids).count == ids.count {
            for (id, slot) in zip(ids, slots) { order[id] = slot }
            saveLocked()
        }
        lock.unlock()
    }

    func forget(id: String) {
        lock.lock()
        if order.removeValue(forKey: id) != nil { saveLocked() }
        lock.unlock()
    }

    /// A temporary id becomes its server id, keeping its position.
    func rewrite(old: String, new: String) {
        lock.lock()
        if let value = order.removeValue(forKey: old) {
            order[new] = value
            saveLocked()
        }
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        order.removeAll()
        lock.unlock()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    private func load() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data)
        else { return }
        order = decoded
    }

    private func saveLocked() {
        guard let fileURL else { return }
        PrivateFileStore.createDirectory(at: fileURL.deletingLastPathComponent())
        guard let data = try? JSONEncoder().encode(order) else { return }
        PrivateFileStore.write(data, to: fileURL)
    }
}

/// The tasks on this Mac, as JSON in the app's Application Support
/// container, written owner-only like the other private material. A nil file
/// keeps everything in memory, which is also how it behaves outside a real
/// bundle; a corrupt file reads as no tasks rather than a crash.
final class LocalTaskStore: TaskStore {
    static let shared = LocalTaskStore()

    @Published private(set) var tasks: [TaskItem] = []

    private let fileURL: URL?
    private let lock = NSLock()
    private let orderStore: TaskOrderStore
    private let calendar: Calendar

    var manualOrder: [String: Int] { orderStore.current() }

    /// The shared store reads the app's container. Tests pass their own
    /// directory instead; an explicit nil keeps everything in memory.
    init() {
        self.fileURL = Self.defaultFileURL
        self.calendar = .current
        self.orderStore = TaskOrderStore(directory: Self.defaultFileURL?.deletingLastPathComponent())
        load()
    }

    init(fileURL: URL?, calendar: Calendar = .current) {
        self.fileURL = fileURL
        self.calendar = calendar
        self.orderStore = TaskOrderStore(directory: fileURL?.deletingLastPathComponent())
        load()
    }

    static var defaultFileURL: URL? {
        guard let container = PrivateFileStore.containerURL else { return nil }
        return container.appendingPathComponent("NotchTasks/tasks.json", isDirectory: false)
    }

    @discardableResult
    func add(_ parsed: ParsedTaskLine) -> TaskItem {
        let labels = parsed.owner.map(TaskAgentLabels.workingLabels(owner:)) ?? []
        // A line with no date means today: the row shows under Today.
        let due = parsed.due ?? calendar.startOfDay(for: Date())
        let item = TaskItem(title: parsed.title, due: due, dueHasTime: parsed.dueHasTime,
                            project: parsed.project, priority: parsed.priority, labels: labels)
        lock.lock()
        tasks.append(item)
        saveLocked()
        lock.unlock()
        orderStore.ensure(ids: [item.id])
        return item
    }

    func update(id: String, with parsed: ParsedTaskLine) {
        mutate(id: id) {
            $0.title = parsed.title
            $0.due = parsed.due
            $0.dueHasTime = parsed.dueHasTime
            $0.project = parsed.project
            $0.priority = parsed.priority
        }
    }

    /// Locally removing is deleting: the row is gone for good.
    func remove(id: String) {
        delete(id: id)
    }

    func move(id: String, up: Bool) {
        let groups = NotchTaskSupport.grouped(tasks: tasks, now: Date(),
                                              calendar: calendar, orders: orderStore.current())
        for (_, items) in groups {
            let ids = items.map(\.id)
            guard let index = ids.firstIndex(of: id) else { continue }
            let neighbor = index + (up ? -1 : 1)
            guard ids.indices.contains(neighbor),
                  NotchTaskSupport.sameDay(items[index], items[neighbor], calendar: calendar)
            else { return }
            orderStore.swap(id, ids[neighbor])
            objectWillChange.send()
            return
        }
    }

    func setOrder(_ ids: [String]) {
        orderStore.reorder(ids)
        objectWillChange.send()
    }

    /// Approves a task waiting on Steven locally: `state:waiting` becomes
    /// `state:done`, every other label untouched.
    func approve(id: String) {
        mutate(id: id) {
            $0.labels = TaskAgentLabels.replacingState(in: $0.labels, with: .done)
        }
    }

    func complete(id: String) {
        mutate(id: id) { $0.completedAt = Date() }
    }

    func reopen(id: String) {
        mutate(id: id) { $0.completedAt = nil }
    }

    func delete(id: String) {
        lock.lock()
        tasks.removeAll { $0.id == id }
        saveLocked()
        lock.unlock()
        orderStore.forget(id: id)
    }

    /// Takes back tasks that never reached Todoist, on a disconnect.
    func restore(_ items: [TaskItem]) {
        guard !items.isEmpty else { return }
        lock.lock()
        tasks.append(contentsOf: items)
        saveLocked()
        lock.unlock()
        orderStore.ensure(ids: items.map(\.id))
    }

    /// Drops every task, for the one-time move into Todoist on connect.
    func removeAll() {
        lock.lock()
        tasks.removeAll()
        saveLocked()
        lock.unlock()
        orderStore.removeAll()
    }

    private func mutate(id: String, _ change: (inout TaskItem) -> Void) {
        lock.lock()
        if let index = tasks.firstIndex(where: { $0.id == id }) {
            change(&tasks[index])
            saveLocked()
        }
        lock.unlock()
    }

    private func load() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([TaskItem].self, from: data)
        else {
            tasks = []
            return
        }
        tasks = decoded
    }

    private func saveLocked() {
        guard let fileURL else { return }
        PrivateFileStore.createDirectory(at: fileURL.deletingLastPathComponent())
        guard let data = try? JSONEncoder().encode(tasks) else { return }
        PrivateFileStore.write(data, to: fileURL)
    }
}

/// The island's read of the tasks: whether the section is on, how many need
/// the closed island's dot, and the groups the page shows. Pure over the
/// tasks given, so tests pin the rules without touching disk.
enum NotchTaskSupport {
    enum Group: String, CaseIterable {
        case overdue, today, later, noDate
    }

    /// The closed island's dot counts what is overdue or due today.
    static func dueCount(tasks: [TaskItem], now: Date, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start)
        return tasks.filter { task in
            guard !task.isCompleted, let due = task.due else { return false }
            if due < start { return true }
            if let end { return due >= start && due < end }
            return due >= start
        }.count
    }

    /// Open tasks grouped for the page: overdue first, then today, later,
    /// and what has no date. Each group runs earliest day first; inside one
    /// day (or among the dateless) the manual order wins when set, and a
    /// row without a position sorts after every row with one.
    static func grouped(tasks: [TaskItem], now: Date,
                        calendar: Calendar,
                        orders: [String: Int] = [:]) -> [(Group, [TaskItem])] {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start)
        var overdue: [TaskItem] = []
        var today: [TaskItem] = []
        var later: [TaskItem] = []
        var noDate: [TaskItem] = []
        for task in tasks where !task.isCompleted {
            guard let due = task.due else {
                noDate.append(task)
                continue
            }
            if due < start { overdue.append(task) }
            else if let end, due < end { today.append(task) }
            else { later.append(task) }
        }
        func ordered(_ items: [TaskItem]) -> [TaskItem] {
            items.sorted {
                let leftDay = $0.due.map(calendar.startOfDay(for:))
                let rightDay = $1.due.map(calendar.startOfDay(for:))
                if leftDay != rightDay {
                    return (leftDay ?? .distantFuture) < (rightDay ?? .distantFuture)
                }
                let left = orders[$0.id]
                let right = orders[$1.id]
                if left != right { return (left ?? .max) < (right ?? .max) }
                if $0.due != $1.due { return ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                return $0.createdAt < $1.createdAt
            }
        }
        return [(.overdue, ordered(overdue)), (.today, ordered(today)),
                (.later, ordered(later)), (.noDate, ordered(noDate))].filter { !$0.1.isEmpty }
    }

    /// Two rows can swap places only on the same day, or both without a
    /// date: across days the date decides the order.
    static func sameDay(_ first: TaskItem, _ second: TaskItem, calendar: Calendar) -> Bool {
        switch (first.due, second.due) {
        case (nil, nil): return true
        case let (left?, right?): return calendar.isDate(left, inSameDayAs: right)
        default: return false
        }
    }

    /// Where a dropped row lands: the day it takes (start of day, nil for no
    /// date), whether that differs from its own, and the ids of that day's
    /// rows in their new sequence, ready for `setOrder`.
    struct DropPlan: Equatable {
        var day: Date?
        var changesDay: Bool
        var ids: [String]
    }

    /// The plan for dropping `dragged` into `group` at `slot`, where the slot
    /// counts the rows left once the dragged one is lifted out (0 is before
    /// the first). Today takes today and No date takes no day; Overdue and
    /// Later take the day of the row just above the slot in that group, else
    /// the row just below. Nil when the row is not in the list.
    static func dropPlan(rows: [(group: Group, task: TaskItem)], dragged: String, slot: Int,
                         group: Group, now: Date, calendar: Calendar) -> DropPlan? {
        guard let source = rows.first(where: { $0.task.id == dragged })?.task else { return nil }
        let others = rows.filter { $0.task.id != dragged }
        let at = min(max(slot, 0), others.count)
        func day(_ task: TaskItem) -> Date? { task.due.map(calendar.startOfDay(for:)) }
        let target: Date?
        switch group {
        case .today: target = calendar.startOfDay(for: now)
        case .noDate: target = nil
        case .overdue, .later:
            if at > 0, others[at - 1].group == group { target = day(others[at - 1].task) }
            else if at < others.count, others[at].group == group { target = day(others[at].task) }
            else { target = day(source) }
        }
        let sameDay = others.enumerated().filter { day($0.element.task) == target }
        let before = sameDay.filter { $0.offset < at }.count
        var ids = sameDay.map { $0.element.task.id }
        ids.insert(dragged, at: before)
        return DropPlan(day: target, changesDay: day(source) != target, ids: ids)
    }

    /// A task's due when it moves to another day: the time of day stays when
    /// it had one. A nil day clears the date.
    static func moved(_ task: TaskItem, toDay day: Date?, calendar: Calendar)
        -> (due: Date?, hasTime: Bool) {
        guard let day else { return (nil, false) }
        guard task.dueHasTime, let old = task.due else { return (day, false) }
        let time = calendar.dateComponents([.hour, .minute], from: old)
        var comps = calendar.dateComponents([.year, .month, .day], from: day)
        comps.hour = time.hour
        comps.minute = time.minute
        return (calendar.date(from: comps), true)
    }

    /// Open tasks waiting on Steven: owned with `state:waiting`, earliest
    /// due first, like the groups below.
    static func waiting(tasks: [TaskItem]) -> [TaskItem] {
        tasks.filter { $0.isWaitingOnUser && !$0.isCompleted }
            .sorted {
                if $0.due != $1.due { return ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                return $0.createdAt < $1.createdAt
            }
    }

    /// The quiet line under the band: owned tasks the agents are working
    /// on right now.
    static func agentWorkingCount(tasks: [TaskItem]) -> Int {
        tasks.filter { $0.isAgentWorking && !$0.isCompleted }.count
    }

    /// The main list hides agent business: owned tasks that are working
    /// or waiting on Steven. Waiting shows in the band instead; working
    /// is the agents' until they hand it back.
    static func mainList(tasks: [TaskItem]) -> [TaskItem] {
        tasks.filter { !($0.isAgentWorking || $0.isWaitingOnUser) }
    }

    /// The closed island's count: only what waits on Steven. While no
    /// task waits, Tasks claims no closed-island activity at all.
    static func waitingCount(tasks: [TaskItem]) -> Int {
        waiting(tasks: tasks).count
    }

    static func openCount(tasks: [TaskItem]) -> Int {
        tasks.reduce(0) { $1.isCompleted ? $0 : $0 + 1 }
    }

    /// Tasks claims the closed island alone only when something waits on
    /// Steven. Beside another live activity (music, agents) it also joins
    /// the picker while any task is open, so the list stays one tap away.
    static func claimsActivity(tasks: [TaskItem], otherLive: Bool) -> Bool {
        waitingCount(tasks: tasks) > 0 || (otherLive && openCount(tasks: tasks) > 0)
    }

    /// The strip reads what waits on Steven, else what is still open.
    static func stripCount(tasks: [TaskItem]) -> Int {
        let waiting = waitingCount(tasks: tasks)
        return waiting > 0 ? waiting : openCount(tasks: tasks)
    }

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults) && AppFeature.notchTasks.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchTasksEnabled)
            && NotchSupport.modules(in: defaults).contains(.tasks)
    }
}
