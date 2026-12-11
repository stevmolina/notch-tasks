// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum LocalTaskStoreTests {
    static func run(_ suite: TestSuite) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 10, minute: 0))!
        func parsed(_ line: String) -> ParsedTaskLine {
            TaskLineParser.parse(line, now: now, calendar: calendar)
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.vorssaint.tests.tasks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("tasks.json")

        let store = LocalTaskStore(fileURL: file)
        suite.expect(store.tasks.isEmpty, "a missing file starts with no tasks")
        let item = store.add(parsed("Call Dana fri #house !"))
        suite.expect(store.tasks.count == 1 && item.title == "Call Dana"
                     && item.due == calendar.date(from: DateComponents(year: 2026, month: 12, day: 4))
                     && item.project == "house" && item.priority == 1,
                     "adding keeps the parsed title, date, project and priority")
        suite.expect(!item.id.isEmpty && item.createdAt >= now,
                     "an added task carries an id and a creation date")

        store.complete(id: item.id)
        suite.expect(store.tasks.first?.completedAt != nil,
                     "completing stamps the task instead of removing it")
        store.reopen(id: item.id)
        suite.expect(store.tasks.first?.completedAt == nil,
                     "reopening clears the stamp")
        store.complete(id: "missing")
        store.reopen(id: "missing")
        store.delete(id: "missing")
        suite.expect(store.tasks.count == 1,
                     "unknown ids change nothing")

        store.complete(id: item.id)
        let reloaded = LocalTaskStore(fileURL: file)
        suite.expect(reloaded.tasks == store.tasks,
                     "a reopened store reads back the saved tasks, stamps included")
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        suite.expect((attributes?[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                     "the task file is readable only by its owner")
        reloaded.delete(id: item.id)
        let empty = LocalTaskStore(fileURL: file)
        suite.expect(empty.tasks.isEmpty, "deleting removes the task and saves the empty list")

        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? "not json".write(to: file, atomically: true, encoding: .utf8)
        let corrupt = LocalTaskStore(fileURL: file)
        suite.expect(corrupt.tasks.isEmpty, "a corrupt file reads as no tasks rather than a crash")

        let memory = LocalTaskStore(fileURL: nil)
        memory.add(parsed("Buy milk"))
        suite.expect(memory.tasks.count == 1,
                     "without a file the store still works in memory")

        todayDefault(suite, now: now, calendar: calendar)
        updateAndRemove(suite, now: now, calendar: calendar)
        manualOrder(suite, now: now, calendar: calendar)
        setOrder(suite, now: now, calendar: calendar)
        dropPlans(suite, now: now, calendar: calendar)

        let dated = [
            TaskItem(title: "late", due: calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))),
            TaskItem(title: "now", due: calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 15))),
            TaskItem(title: "soon", due: calendar.date(from: DateComponents(year: 2026, month: 12, day: 9))),
            TaskItem(title: "someday"),
            TaskItem(title: "done", due: calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)),
                     completedAt: now),
        ]
        suite.expect(NotchTaskSupport.dueCount(tasks: dated, now: now, calendar: calendar) == 2,
                     "the closed island counts overdue and today's open tasks, not later, dateless or done ones")
        let groups = NotchTaskSupport.grouped(tasks: dated, now: now, calendar: calendar)
        suite.expect(groups.map(\.0) == [.overdue, .today, .later, .noDate]
                     && groups.map({ $0.1.map(\.title) }) == [["late"], ["now"], ["soon"], ["someday"]],
                     "the page groups overdue, today, later and dateless tasks in that order")

        agentLabels(suite, now: now)
    }

    /// A line with no date saves under today; an explicit date keeps it.
    static func todayDefault(_ suite: TestSuite, now: Date, calendar: Calendar) {
        let store = LocalTaskStore(fileURL: nil, calendar: calendar)
        func parse(_ line: String) -> ParsedTaskLine {
            TaskLineParser.parse(line, now: now, calendar: calendar)
        }
        let plain = store.add(parse("Buy milk"))
        let today = calendar.startOfDay(for: Date())
        suite.expect(plain.due == today && plain.dueHasTime == false,
                     "a dateless line defaults to the start of today")
        let groups = NotchTaskSupport.grouped(tasks: store.tasks, now: Date(),
                                              calendar: calendar, orders: store.manualOrder)
        suite.expect(groups.map(\.0) == [.today] && groups.first?.1.map(\.title) == ["Buy milk"],
                     "a defaulted task shows under Today")
        let dated = store.add(parse("Call Dana fri #house !"))
        suite.expect(dated.due == calendar.date(from: DateComponents(year: 2026, month: 12, day: 4))
                     && dated.dueHasTime == false,
                     "an explicit date keeps its day instead of defaulting")
    }

    /// Updating rewrites a row from a parsed line, clearing the date when
    /// the text has none; removing drops the row. Unknown ids do nothing.
    static func updateAndRemove(_ suite: TestSuite, now: Date, calendar: Calendar) {
        let store = LocalTaskStore(fileURL: nil, calendar: calendar)
        func parse(_ line: String) -> ParsedTaskLine {
            TaskLineParser.parse(line, now: now, calendar: calendar)
        }
        let item = store.add(parse("Buy milk"))
        store.update(id: "missing", with: parse("Nothing"))
        store.remove(id: "missing")
        suite.expect(store.tasks.count == 1, "updating or removing an unknown id changes nothing")
        store.update(id: item.id, with: parse("Call Dana fri #house p1"))
        let edited = store.tasks.first(where: { $0.id == item.id })
        suite.expect(edited?.title == "Call Dana"
                     && edited?.due == calendar.date(from: DateComponents(year: 2026, month: 12, day: 4))
                     && edited?.project == "house" && edited?.priority == 1,
                     "updating rewrites the title, date, project and priority")
        store.update(id: item.id, with: parse("Call Dana"))
        suite.expect(store.tasks.first(where: { $0.id == item.id })?.due == nil,
                     "clearing the date in the text leaves the task with no date")
        store.remove(id: item.id)
        suite.expect(store.tasks.isEmpty, "removing drops the row")
    }

    /// New rows land at the bottom of their group, a move swaps neighbors,
    /// the edge is a no-op, and the order survives a relaunch.
    static func manualOrder(_ suite: TestSuite, now: Date, calendar: Calendar) {
        func parse(_ line: String) -> ParsedTaskLine {
            TaskLineParser.parse(line, now: now, calendar: calendar)
        }
        // Manual positions sort first; rows without one sort after.
        let first = TaskItem(title: "a")
        let second = TaskItem(title: "b")
        let third = TaskItem(title: "c")
        let ordered = NotchTaskSupport.grouped(tasks: [first, second, third], now: now,
                                               calendar: calendar,
                                               orders: [third.id: 1, first.id: 2])
        suite.expect(ordered.first?.1.map(\.title) == ["c", "a", "b"],
                     "grouped sorts by manual order first, then the current rules")

        let start = calendar.startOfDay(for: now)
        let inTwo = calendar.date(byAdding: .day, value: 2, to: start)!
        let inFive = calendar.date(byAdding: .day, value: 5, to: start)!
        let soon = TaskItem(title: "soon", due: inTwo)
        let far = TaskItem(title: "far", due: inFive)
        let laterGroups = NotchTaskSupport.grouped(tasks: [soon, far], now: now, calendar: calendar,
                                                   orders: [far.id: 1, soon.id: 2])
        suite.expect(laterGroups.first?.1.map(\.title) == ["soon", "far"],
                     "across days the date wins over the manual order")
        suite.expect(!NotchTaskSupport.sameDay(soon, far, calendar: calendar)
                     && NotchTaskSupport.sameDay(first, second, calendar: calendar),
                     "rows swap only on the same day or both without a date")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.vorssaint.tests.order-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("tasks.json")
        let store = LocalTaskStore(fileURL: file, calendar: calendar)
        let one = store.add(parse("First"))
        let two = store.add(parse("Second"))
        let three = store.add(parse("Third"))
        func titles(_ store: LocalTaskStore) -> [String] {
            NotchTaskSupport.grouped(tasks: store.tasks, now: now, calendar: calendar,
                                     orders: store.manualOrder).flatMap { $0.1 }.map(\.title)
        }
        suite.expect(titles(store) == ["First", "Second", "Third"],
                     "new tasks land at the bottom of their group")
        store.move(id: two.id, up: true)
        suite.expect(titles(store) == ["Second", "First", "Third"],
                     "moving up swaps with the row above")
        store.move(id: two.id, up: true)
        suite.expect(titles(store) == ["Second", "First", "Third"],
                     "moving past the group's edge changes nothing")
        store.move(id: two.id, up: false)
        suite.expect(titles(store) == ["First", "Second", "Third"],
                     "moving down swaps back")
        store.move(id: three.id, up: false)
        suite.expect(titles(store) == ["First", "Second", "Third"],
                     "moving past the group's bottom edge changes nothing")
        store.move(id: "missing", up: true)
        suite.expect(titles(store) == ["First", "Second", "Third"],
                     "moving an unknown id changes nothing")
        store.remove(id: one.id)
        let revived = LocalTaskStore(fileURL: file, calendar: calendar)
        suite.expect(titles(revived) == ["Second", "Third"],
                     "the manual order survives a relaunch")
    }

    /// A saved order puts the rows in that sequence, keeps other rows where
    /// they were, and survives a relaunch.
    static func setOrder(_ suite: TestSuite, now: Date, calendar: Calendar) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.vorssaint.tests.setorder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("tasks.json")
        let store = LocalTaskStore(fileURL: file, calendar: calendar)
        func parse(_ line: String) -> ParsedTaskLine {
            TaskLineParser.parse(line, now: now, calendar: calendar)
        }
        let one = store.add(parse("One"))
        let two = store.add(parse("Two"))
        let three = store.add(parse("Three"))
        let four = store.add(parse("Four"))
        func titles(_ store: LocalTaskStore) -> [String] {
            NotchTaskSupport.grouped(tasks: store.tasks, now: now, calendar: calendar,
                                     orders: store.manualOrder).flatMap { $0.1 }.map(\.title)
        }
        store.setOrder([three.id, one.id, two.id])
        suite.expect(titles(store) == ["Three", "One", "Two", "Four"],
                     "setOrder reorders the rows given and leaves the rest after them")
        store.setOrder([four.id, three.id])
        suite.expect(titles(store) == ["Four", "One", "Two", "Three"],
                     "two rows swap into each other's positions")
        store.setOrder([])
        store.setOrder([one.id, one.id])
        suite.expect(titles(store) == ["Four", "One", "Two", "Three"],
                     "an empty or repeated list changes nothing")
        let revived = LocalTaskStore(fileURL: file, calendar: calendar)
        suite.expect(titles(revived) == ["Four", "One", "Two", "Three"],
                     "the saved order survives a relaunch")
    }

    /// Where a dropped row lands: its day, and its day's new sequence.
    static func dropPlans(_ suite: TestSuite, now: Date, calendar: Calendar) {
        let start = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: start)! }
        let late = TaskItem(id: "late", title: "late", due: day(-2))
        let todayA = TaskItem(id: "a", title: "a", due: start)
        let todayB = TaskItem(id: "b", title: "b", due: calendar.date(byAdding: .hour, value: 15, to: start),
                              dueHasTime: true)
        let laterX = TaskItem(id: "x", title: "x", due: day(3))
        let laterY = TaskItem(id: "y", title: "y", due: day(3))
        let laterZ = TaskItem(id: "z", title: "z", due: day(6))
        let loose = TaskItem(id: "n", title: "n")
        let rows: [(group: NotchTaskSupport.Group, task: TaskItem)] = [
            (.overdue, late), (.today, todayA), (.today, todayB),
            (.later, laterX), (.later, laterY), (.later, laterZ), (.noDate, loose)]
        func plan(_ id: String, slot: Int, _ group: NotchTaskSupport.Group) -> NotchTaskSupport.DropPlan? {
            NotchTaskSupport.dropPlan(rows: rows, dragged: id, slot: slot, group: group,
                                      now: now, calendar: calendar)
        }

        let same = plan("b", slot: 1, .today)
        suite.expect(same?.ids == ["b", "a"] && same?.changesDay == false && same?.day == start,
                     "a drop inside its own day only reorders")
        let toToday = plan("y", slot: 3, .today)
        suite.expect(toToday?.day == start && toToday?.changesDay == true
                     && toToday?.ids == ["a", "b", "y"],
                     "a Later row dropped into Today takes today and lands last")
        let toNoDate = plan("a", slot: 6, .noDate)
        suite.expect(toNoDate?.day == nil && toNoDate?.changesDay == true
                     && toNoDate?.ids == ["n", "a"],
                     "a drop into No date clears the day")
        let between = plan("late", slot: 3, .later)
        suite.expect(between?.day == day(3) && between?.ids == ["x", "late", "y"],
                     "between two rows of a Later day it takes that day")
        let afterLast = plan("a", slot: 5, .later)
        suite.expect(afterLast?.day == day(6) && afterLast?.ids == ["z", "a"],
                     "below the last Later row it takes that row's day")
        let underHeader = plan("a", slot: 2, .later)
        suite.expect(underHeader?.day == day(3) && underHeader?.ids == ["a", "x", "y"],
                     "right under the Later header it takes the row below's day")
        let toOverdue = plan("a", slot: 0, .overdue)
        suite.expect(toOverdue?.day == day(-2) && toOverdue?.ids == ["a", "late"],
                     "into Overdue it takes the overdue row's day")
        suite.expect(plan("missing", slot: 0, .today) == nil, "an unknown row has no plan")

        let moved = NotchTaskSupport.moved(todayB, toDay: day(2), calendar: calendar)
        suite.expect(moved.hasTime && calendar.component(.hour, from: moved.due!) == 15
                     && calendar.startOfDay(for: moved.due!) == day(2),
                     "moving a timed row keeps its time of day")
        suite.expect(NotchTaskSupport.moved(todayB, toDay: nil, calendar: calendar).due == nil,
                     "moving to no day clears the date")
    }

    /// Owner and state ride on labels; the band, the count and the main
    /// list split on them, and Approve flips waiting to done locally.
    static func agentLabels(_ suite: TestSuite, now: Date) {
        let waiting = TaskItem(title: "Review", labels: ["owner:claude", "state:waiting"])
        let working = TaskItem(title: "Rethink", labels: ["owner:codex", "state:working"])
        let plain = TaskItem(title: "Milk")
        suite.expect(waiting.owner == "claude" && waiting.agentState == .waiting
                     && waiting.isWaitingOnUser && !waiting.isAgentWorking,
                     "owner and waiting state derive from the labels")
        suite.expect(working.owner == "codex" && working.agentState == .working
                     && working.isAgentWorking && !working.isWaitingOnUser,
                     "a working task belongs to its agent")
        suite.expect(plain.owner == nil && plain.agentState == nil
                     && !plain.isWaitingOnUser && !plain.isAgentWorking,
                     "a task without labels belongs to nobody")
        let odd = TaskItem(title: "Odd", labels: ["owner:", "state:paused", "keep"])
        suite.expect(odd.owner == nil && odd.agentState == nil,
                     "empty owners and unknown states read as none")
        suite.expect(TaskAgentLabels.workingLabels(owner: "Claude") == ["owner:claude", "state:working"],
                     "a handoff labels the owner lowercased and working")
        suite.expect(TaskAgentLabels.replacingState(in: ["owner:claude", "state:waiting", "keep"],
                                                    with: .done)
                     == ["owner:claude", "state:done", "keep"],
                     "approving swaps the state label and keeps the rest")
        suite.expect(TaskAgentLabels.replacingState(in: ["owner:claude"], with: .done)
                     == ["owner:claude", "state:done"],
                     "a task without a state label gains one")

        let mixed = [waiting, working, plain,
                     TaskItem(title: "Gone", labels: ["owner:muse", "state:waiting"],
                              completedAt: now)]
        suite.expect(NotchTaskSupport.waiting(tasks: mixed).map(\.title) == ["Review"],
                     "the band holds open waiting tasks only")
        suite.expect(NotchTaskSupport.waitingCount(tasks: mixed) == 1,
                     "the closed island counts waiting tasks only")
        let idle = [plain, TaskItem(title: "Done", completedAt: now)]
        suite.expect(NotchTaskSupport.stripCount(tasks: mixed) == 1,
                     "the strip reads waiting tasks first")
        suite.expect(NotchTaskSupport.stripCount(tasks: idle) == 1,
                     "with nothing waiting the strip reads open tasks")
        suite.expect(!NotchTaskSupport.claimsActivity(tasks: idle, otherLive: false),
                     "an idle island stays free while nothing waits")
        suite.expect(NotchTaskSupport.claimsActivity(tasks: idle, otherLive: true),
                     "beside music or agents Tasks joins the picker")
        suite.expect(!NotchTaskSupport.claimsActivity(tasks: [TaskItem(title: "Done", completedAt: now)],
                                                      otherLive: true),
                     "no open task, no picker entry")
        suite.expect(NotchTaskSupport.claimsActivity(tasks: mixed, otherLive: false),
                     "a waiting task claims the island alone")
        suite.expect(NotchTaskSupport.agentWorkingCount(tasks: mixed) == 1,
                     "the quiet line counts working tasks with an owner")
        suite.expect(NotchTaskSupport.mainList(tasks: mixed).map(\.title) == ["Milk"],
                     "the main list hides agent working and waiting tasks")

        let memory = LocalTaskStore(fileURL: nil)
        let handed = memory.add(TaskLineParser.parse("have claude review the API",
                                                     now: now, calendar: Calendar(identifier: .gregorian)))
        suite.expect(handed.title == "review the API"
                     && handed.labels == ["owner:claude", "state:working"],
                     "a have line adds the stripped title with owner labels")
        let held = memory.add(TaskLineParser.parse("Buy milk", now: now,
                                                   calendar: Calendar(identifier: .gregorian)))
        suite.expect(held.labels.isEmpty, "a plain line adds no labels")
        memory.approve(id: "missing")
        suite.expect(memory.tasks.count == 2, "approving an unknown id changes nothing")
        memory.approve(id: handed.id)
        suite.expect(memory.tasks.first(where: { $0.id == handed.id })?.labels
                     == ["owner:claude", "state:done"],
                     "local approve flips the state to done and keeps the owner")
        memory.approve(id: held.id)
        suite.expect(memory.tasks.first(where: { $0.id == held.id })?.labels == ["state:done"],
                     "approve on a labelless task still records the done state")
    }
}
