// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The Tasks page: one line in, Return to keep it, a circle to finish it.
/// While typing, the tokens the parser takes become chips beside the plain
/// title; below, the open tasks wait under their day. Nothing else to click.
struct NotchTasksView: View {
    let size: CGSize
    @ObservedObject private var model = NotchTasksModel.shared
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = NotchService.shared
    @Environment(\.notchSettingsPreview) private var preview
    @State private var line = ""
    /// The task the arrow keys rest on; Return on an empty line ticks it.
    @State private var highlighted: String?
    @State private var field = NotchTaskField.Handle()
    /// The row being edited inline; Return saves, Escape cancels.
    @State private var editingID: String?
    @State private var editText = ""
    @State private var editField = NotchTaskField.Handle()
    @StateObject private var completing = CompletingTasks()
    /// Where each row sits in the list's own space, read while none is being
    /// dragged: a dragged row moves, so the resting layout is the reference.
    @State private var rowFrames: [String: CGRect] = [:]
    /// The row being dragged to a new place, nil otherwise.
    @State private var drag: TaskDrag?
    /// Watches for the button coming up during a drag. SwiftUI can cancel a
    /// drag gesture without ending it, which would leave the row lifted and
    /// the island held open; the real mouse up always drops it.
    @State private var mouseUpMonitor: Any?
    /// Shows "Syncing…" only when a sync actually drags on past a second.
    @State private var syncingLong = false
    private var text: NotchTasksStrings { FeatureStrings.notchTasks(l10n.language) }
    private var store: any TaskStore { model.store }

    /// Tasks tapped done but not yet gone: they read as done until the row fades.
    private final class CompletingTasks: ObservableObject {
        @Published var ids: Set<String> = []
    }

    /// One drag in flight: the row, how far the pointer moved it, the slot and
    /// group it would land in, and the display order when it started.
    private struct TaskDrag {
        var id: String
        var translation: CGFloat
        var slot: Int
        var group: NotchTaskSupport.Group
        var order: [String]
        var from: Int
        /// How far a row slides to open or close the gap: the dragged
        /// row's height plus the space between rows.
        var shift: CGFloat
    }

    private static let listSpace = "taskList"
    private static let rowSpacing: CGFloat = 5

    private var calendar: Calendar { .current }
    private var locale: Locale { l10n.language.formattingLocale() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                NotchTaskField(text: $line, placeholder: text.addPlaceholder, handle: field,
                               onSubmit: submit, onEscape: { line = ""; highlighted = nil },
                               onMove: move, onOptionMove: moveHighlighted)
                    .frame(height: 24)
                if let hint = TaskLineParser.ownerHint(for: line) {
                    Text(String(format: text.goesToFormat, locale: locale, hint))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.35))
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                previewRow
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                content(now: context.date)
            }
            if let status = statusText {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: line) { _, typed in
            if !typed.isEmpty { highlighted = nil }
        }
        .onAppear {
            guard !preview else { return }
            DispatchQueue.main.async { field.focus() }
            model.openedTasks()
        }
        .onChange(of: model.syncState) { _, state in
            if state == .syncing {
                // A quick sync never shows: the line appears only when the
                // sync is still running a second later.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if model.syncState == .syncing { syncingLong = true }
                }
            } else {
                syncingLong = false
            }
        }
        // The page appears before the island's panel takes the keyboard, so
        // the line also takes it the moment the panel becomes key.
        .onChange(of: service.panelIsKey) { _, isKey in
            guard isKey, !preview else { return }
            DispatchQueue.main.async { field.focus() }
        }
        .onChange(of: service.expanded) { _, expanded in
            guard expanded, !preview else { return }
            DispatchQueue.main.async { field.focus() }
        }
    }

    private var previewRow: some View {
        let parsed = TaskLineParser.parse(line, now: Date(), calendar: calendar)
        return HStack(spacing: 6) {
            if !parsed.title.isEmpty {
                Text(parsed.title)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1).truncationMode(.tail)
            }
            ForEach(parsed.tokens.indices, id: \.self) { index in
                let token = parsed.tokens[index]
                Text(String(line[token.range]))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(chipTint(token.kind))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(chipTint(token.kind).opacity(0.16), in: Capsule())
            }
            if parsed.due == nil {
                // A dateless line saves under Today, so the preview says so.
                Text(text.today)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(chipTint(.date))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(chipTint(.date).opacity(0.16), in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .accessibilityHidden(true)
    }

    private func chipTint(_ kind: TaskTokenKind) -> Color {
        switch kind {
        case .date: return .orange
        case .project: return .purple
        case .priority: return .red
        case .owner: return .white
        }
    }

    /// Return adds the typed line, or ticks the highlighted task when the
    /// line is empty, so the keyboard alone can finish a task.
    private func submit() {
        if line.trimmingCharacters(in: .whitespaces).isEmpty,
           let id = highlighted, let task = store.tasks.first(where: { $0.id == id }) {
            toggle(task)
            return
        }
        add()
    }

    /// Down and Up walk the shown tasks, from the line into the list and back.
    private func move(_ down: Bool) {
        let ids = NotchTaskSupport.grouped(tasks: shownTasks, now: Date(), calendar: calendar,
                                           orders: store.manualOrder)
            .flatMap { $0.1 }.map(\.id)
        guard !ids.isEmpty else { highlighted = nil; return }
        guard let current = highlighted, let index = ids.firstIndex(of: current) else {
            highlighted = down ? ids.first : nil
            return
        }
        let next = index + (down ? 1 : -1)
        highlighted = next < 0 ? nil : ids[min(next, ids.count - 1)]
    }

    private func add() {
        let parsed = TaskLineParser.parse(line, now: Date(), calendar: calendar)
        guard !parsed.title.isEmpty else { return }
        _ = store.add(parsed)
        line = ""
        DispatchQueue.main.async { field.focus() }
    }

    /// Tasks waiting on Steven sit above the list with who owns them and
    /// an Approve button each. Approving hands the task back as done; the
    /// agent closes it.
    @ViewBuilder
    private var waitingBand: some View {
        let waiting = NotchTaskSupport.waiting(tasks: store.tasks)
        if !waiting.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(text.waitingTitle).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                    .textCase(.uppercase)
                ForEach(waiting) { task in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(2)
                            if let detail = detail(task) {
                                Text(detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.45))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if let owner = task.owner {
                            Text(owner.capitalized)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.white.opacity(0.12), in: Capsule())
                                .lineLimit(1)
                                .accessibilityHidden(true)
                        }
                        Button(text.approve) { store.approve(id: task.id) }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(.white.opacity(0.12), in: Capsule())
                    }
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 7)
                        .fill(.white.opacity(0.05)))
                    .padding(.horizontal, -6)
                }
            }
        }
    }

    /// The band, the agents line and the list scroll together under the
    /// fixed task line, so a long list never runs off the island. Arrow
    /// keys keep the highlighted row in view.
    @ViewBuilder
    private func content(now: Date) -> some View {
        let groups = NotchTaskSupport.grouped(tasks: shownTasks, now: now, calendar: calendar,
                                              orders: store.manualOrder)
        let working = NotchTaskSupport.agentWorkingCount(tasks: store.tasks)
        let waiting = NotchTaskSupport.waiting(tasks: store.tasks)
        if groups.isEmpty && waiting.isEmpty && working == 0 {
            NotchEmptyView(symbol: NotchModule.tasks.symbol, message: text.empty)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        waitingBand
                        if working > 0 {
                            Text(String(format: text.withAgentsFormat, locale: locale, working))
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityHidden(true)
                        }
                        list(groups, now: now)
                    }
                    // Row highlights reach 6 points past the text; keep them
                    // inside the scroll area's clip.
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .coordinateSpace(name: Self.listSpace)
                    .onPreferenceChange(TaskRowFrames.self) { frames in
                        if drag == nil { rowFrames = frames }
                    }
                }
                .scrollIndicators(.automatic)
                .padding(.horizontal, -6)
                .onChange(of: highlighted) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func list(_ groups: [(NotchTaskSupport.Group, [TaskItem])], now: Date) -> some View {
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(groups, id: \.0) { group, items in
                    VStack(alignment: .leading, spacing: Self.rowSpacing) {
                        Text(header(group)).font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                            .textCase(.uppercase)
                            .offset(y: headerOffset(group, first: items.first?.id))
                            .animation(drag == nil ? nil : .easeOut(duration: 0.15),
                                       value: headerOffset(group, first: items.first?.id))
                        ForEach(items) { task in
                            row(task, now: now, group: items)
                        }
                    }
                    // A lifted row passes over the groups that follow it.
                    .zIndex(items.contains { $0.id == drag?.id } ? 1 : 0)
                }
            }
        }
    }

    /// Open tasks, with the ones tapped done shown as done until they leave.
    /// Agent business stays out: owned working tasks are the agents', and
    /// waiting ones sit in the band above.
    private var shownTasks: [TaskItem] {
        NotchTaskSupport.mainList(tasks: store.tasks).map { task in
            guard completing.ids.contains(task.id) else { return task }
            var copy = task
            copy.completedAt = nil
            return copy
        }
    }

    /// The quiet one-line sync state at the bottom of the page. Nothing
    /// shows while the list is local or the sync is idle; a fast sync
    /// never flashes by either.
    private var statusText: String? {
        switch model.syncState {
        case nil, .idle:
            return nil
        case .syncing:
            return syncingLong ? text.syncing : nil
        case .offline(let pending):
            return String(format: text.offlineFormat, locale: .current, pending)
        case .unauthorized:
            return text.tokenRejected
        case .error:
            return text.syncFailed
        }
    }

    private func header(_ group: NotchTaskSupport.Group) -> String {
        switch group {
        case .overdue: return text.overdue
        case .today: return text.today
        case .later: return text.later
        case .noDate: return text.noDate
        }
    }

    private func row(_ task: TaskItem, now _: Date, group: [TaskItem]) -> some View {
        let done = completing.ids.contains(task.id)
        let ids = group.map(\.id)
        let position = ids.firstIndex(of: task.id)
        return TaskRow(
            task: task,
            done: done,
            isHighlighted: highlighted == task.id,
            detail: detail(task),
            circle: circleTint(task.priority),
            strings: text,
            calendar: calendar,
            dateOptions: dateOptions(now: Date()),
            canMoveUp: position.map { $0 > 0
                && NotchTaskSupport.sameDay(group[$0 - 1], task, calendar: calendar) } ?? false,
            canMoveDown: position.map { $0 < ids.count - 1
                && NotchTaskSupport.sameDay(group[$0 + 1], task, calendar: calendar) } ?? false,
            isEditing: editingID == task.id,
            lifted: drag?.id == task.id,
            dragEnabled: !done && editingID != task.id,
            editText: $editText,
            editField: editField,
            onToggle: { toggle(task) },
            onEdit: { startEdit(task) },
            onSaveEdit: saveEdit,
            onCancelEdit: cancelEdit,
            onPickDate: { setDate($0, for: task) },
            onPickPriority: { setPriority($0, for: task) },
            onMoveUp: { store.move(id: task.id, up: true) },
            onMoveDown: { store.move(id: task.id, up: false) },
            onDelete: { store.remove(id: task.id) },
            onDragChanged: { dragChanged(task, $0) },
            onDragEnded: { dragEnded() }
        )
        .background(GeometryReader { proxy in
            Color.clear.preference(key: TaskRowFrames.self,
                                   value: [task.id: proxy.frame(in: .named(Self.listSpace))])
        })
        .offset(y: yOffset(task.id))
        // The lifted row tracks the pointer with no easing; the others
        // slide while a drag is on, and snap back with no motion after it.
        .animation(drag?.id == task.id || drag == nil ? nil : .easeOut(duration: 0.15),
                   value: yOffset(task.id))
        .zIndex(drag?.id == task.id ? 1 : 0)
        .id(task.id)
    }

    /// The open rows in display order, each with its group.
    private func flatRows() -> [(group: NotchTaskSupport.Group, task: TaskItem)] {
        NotchTaskSupport.grouped(tasks: shownTasks, now: Date(), calendar: calendar,
                                 orders: store.manualOrder)
            .flatMap { group, items in items.map { (group: group, task: $0) } }
    }

    /// Follows the pointer: moves the row, then finds the slot it would
    /// take from the other rows' midpoints.
    private func dragChanged(_ task: TaskItem, _ value: DragGesture.Value) {
        let rows = flatRows()
        guard let own = rowFrames[task.id],
              let from = rows.firstIndex(where: { $0.task.id == task.id }) else { return }
        if drag == nil {
            service.holdOpenForDrag = true
            if mouseUpMonitor == nil {
                mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                    DispatchQueue.main.async { dragEnded() }
                    return event
                }
            }
        }
        let translation = value.translation.height
        let center = own.midY + translation
        let others = rows.filter { $0.task.id != task.id }
            .compactMap { row in rowFrames[row.task.id].map { (group: row.group, frame: $0) } }
        let slot = others.filter { $0.frame.midY < center }.count
        var group = others.first?.group ?? rows[from].group
        if slot > 0, slot < others.count {
            let above = others[slot - 1]
            let below = others[slot]
            // Between two groups the pointer's side of the gap decides.
            let boundary = (above.frame.maxY + below.frame.minY) / 2
            group = above.group == below.group || center < boundary ? above.group : below.group
        } else if slot > 0 {
            group = others[slot - 1].group
        }
        drag = TaskDrag(id: task.id, translation: translation, slot: slot, group: group,
                        order: rows.map(\.task.id), from: from,
                        shift: own.height + Self.rowSpacing)
    }

    /// Drops the row: a new day when it crossed into another, then the
    /// new order of that day.
    private func dragEnded() {
        if let monitor = mouseUpMonitor {
            NSEvent.removeMonitor(monitor)
            mouseUpMonitor = nil
        }
        guard let current = drag else { return }
        let rows = flatRows()
        if let plan = NotchTaskSupport.dropPlan(rows: rows, dragged: current.id, slot: current.slot,
                                                group: current.group, now: Date(), calendar: calendar),
           let task = store.tasks.first(where: { $0.id == current.id }) {
            if plan.changesDay {
                let due = NotchTaskSupport.moved(task, toDay: plan.day, calendar: calendar)
                store.update(id: task.id, with: ParsedTaskLine(
                    title: task.title, due: due.due, dueHasTime: due.hasTime,
                    project: task.project, priority: task.priority, owner: nil, tokens: []))
            }
            store.setOrder(plan.ids)
        }
        drag = nil
        service.holdOpenForDrag = false
        // The pointer may have been let go outside the island.
        service.hover(false)
    }

    /// How far a row sits from its resting place: the lifted one follows the
    /// pointer, the rows it passes slide a row's height out of its way.
    private func yOffset(_ id: String) -> CGFloat {
        guard let drag else { return 0 }
        if id == drag.id { return drag.translation }
        guard let index = drag.order.firstIndex(of: id) else { return 0 }
        let other = index > drag.from ? index - 1 : index
        if drag.slot > drag.from, other >= drag.from, other < drag.slot { return -drag.shift }
        if drag.slot < drag.from, other >= drag.slot, other < drag.from { return drag.shift }
        return 0
    }

    /// How far a group's header slides during a drag: it moves with the rows
    /// around it, so a row passing it never covers it. At the group's own
    /// edge the side the drop lands on decides.
    private func headerOffset(_ group: NotchTaskSupport.Group, first: String?) -> CGFloat {
        guard let drag, let first, let index = drag.order.firstIndex(of: first) else { return 0 }
        // The header sits just above this many of the other rows.
        let above = index - (drag.from < index ? 1 : 0)
        // Only a header between the row's old place and its slot moves.
        if drag.slot > drag.from, index > drag.from,
           above < drag.slot || (above == drag.slot && drag.group == group) { return -drag.shift }
        if drag.slot < drag.from, index <= drag.from,
           above > drag.slot || (above == drag.slot && drag.group != group) { return drag.shift }
        return 0
    }

    /// The date choices for the row menu's date submenu, computed from now.
    private func dateOptions(now: Date) -> [(title: String, date: Date?)] {
        let start = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start)
        return [(text.today, start), (text.tomorrow, tomorrow),
                (text.rowNextWeek, nextMonday(from: now)), (text.noDate, nil)]
    }

    private func nextMonday(from now: Date) -> Date {
        let start = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: start)
        let ahead = (9 - weekday) % 7
        return calendar.date(byAdding: .day, value: ahead == 0 ? 7 : ahead, to: start) ?? start
    }

    /// Option+Up and Option+Down move the highlighted row inside its group.
    private func moveHighlighted(_ down: Bool) {
        guard let id = highlighted else { return }
        store.move(id: id, up: !down)
    }

    /// Prefills the inline edit field in parser syntax: the title plus a
    /// date word or an "in N days" offset, the `#project` and p1-p3.
    /// A past due has no parser word, so it reads as today.
    private func editLine(for task: TaskItem) -> String {
        var parts = [task.title]
        if let due = task.due {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()),
                                               to: calendar.startOfDay(for: due)).day ?? 0
            if days <= 0 { parts.append("today") }
            else if days == 1 { parts.append("tomorrow") }
            else { parts.append("in \(days) days") }
            if task.dueHasTime {
                let comps = calendar.dateComponents([.hour, .minute], from: due)
                parts.append(String(format: "%d:%02d", comps.hour ?? 0, comps.minute ?? 0))
            }
        }
        if let project = task.project, !project.isEmpty { parts.append("#" + project) }
        if (1...3).contains(task.priority) { parts.append("p\(task.priority)") }
        return parts.joined(separator: " ")
    }

    private func startEdit(_ task: TaskItem) {
        editText = editLine(for: task)
        editingID = task.id
        DispatchQueue.main.async { editField.focus() }
    }

    private func saveEdit() {
        guard let id = editingID else { return }
        let parsed = TaskLineParser.parse(editText, now: Date(), calendar: calendar)
        guard !parsed.title.isEmpty else { cancelEdit(); return }
        store.update(id: id, with: parsed)
        editingID = nil
        editText = ""
        DispatchQueue.main.async { field.focus() }
    }

    private func cancelEdit() {
        editingID = nil
        editText = ""
        DispatchQueue.main.async { field.focus() }
    }

    /// Sets a row's date, keeping its time of day when it has one.
    private func setDate(_ date: Date?, for task: TaskItem) {
        let moved = NotchTaskSupport.moved(task, toDay: date, calendar: calendar)
        store.update(id: task.id, with: ParsedTaskLine(
            title: task.title, due: moved.due, dueHasTime: moved.hasTime,
            project: task.project, priority: task.priority, owner: nil, tokens: []))
    }

    private func setPriority(_ priority: Int, for task: TaskItem) {
        store.update(id: task.id, with: ParsedTaskLine(
            title: task.title, due: task.due, dueHasTime: task.dueHasTime,
            project: task.project, priority: priority, owner: nil, tokens: []))
    }

    /// Priority shows only in the circle: red, orange and blue for p1 to p3.
    private func circleTint(_ priority: Int) -> Color {
        switch priority {
        case 1: return .red
        case 2: return .orange
        case 3: return .blue
        default: return .white.opacity(0.5)
        }
    }

    private func toggle(_ task: TaskItem) {
        if completing.ids.contains(task.id) {
            completing.ids.remove(task.id)
            store.reopen(id: task.id)
            return
        }
        store.complete(id: task.id)
        completing.ids.insert(task.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard completing.ids.contains(task.id),
                  store.tasks.first(where: { $0.id == task.id })?.isCompleted == true
            else {
                completing.ids.remove(task.id)
                return
            }
            completing.ids.remove(task.id)
            if highlighted == task.id { highlighted = nil }
            store.delete(id: task.id)
        }
    }

    private func detail(_ task: TaskItem) -> String? {
        var parts: [String] = []
        if let due = task.due {
            var word: String
            if calendar.isDateInToday(due) { word = text.today }
            else if calendar.isDateInTomorrow(due) { word = text.tomorrow }
            else if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()),
                                                       to: calendar.startOfDay(for: due)).day,
                    (-6...6).contains(days) {
                word = due.formatted(Date.FormatStyle.dateTime.weekday(.abbreviated).locale(locale))
            } else {
                // A bare weekday a week or more away reads as this week's.
                word = due.formatted(Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
                    .locale(locale))
            }
            if task.dueHasTime {
                word += " · " + due.formatted(Date.FormatStyle.dateTime.hour().minute().locale(locale))
            }
            parts.append(word)
        }
        if let project = task.project, !project.isEmpty {
            parts.append("#" + project)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// One task row: a circle to finish it, the title with its detail line,
/// and a three-dots button that appears on hover with the row menu. The
/// button stays in the hierarchy while hidden, so assistive tools keep
/// reaching it. While editing, the text becomes a field in parser syntax.
private struct TaskRow: View {
    var task: TaskItem
    var done: Bool
    var isHighlighted: Bool
    var detail: String?
    var circle: Color
    var strings: NotchTasksStrings
    var calendar: Calendar
    var dateOptions: [(title: String, date: Date?)]
    var canMoveUp: Bool
    var canMoveDown: Bool
    var isEditing: Bool
    var lifted: Bool
    var dragEnabled: Bool
    var editText: Binding<String>
    var editField: NotchTaskField.Handle
    var onToggle: () -> Void
    var onEdit: () -> Void
    var onSaveEdit: () -> Void
    var onCancelEdit: () -> Void
    var onPickDate: (Date?) -> Void
    var onPickPriority: (Int) -> Void
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onDelete: () -> Void
    var onDragChanged: (DragGesture.Value) -> Void
    var onDragEnded: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(done ? .green : circle)
                    .padding(.top, 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.title)
            HStack(alignment: .top, spacing: 8) {
            if isEditing {
                NotchTaskField(text: editText, placeholder: strings.rowEdit,
                               handle: editField,
                               onSubmit: onSaveEdit, onEscape: onCancelEdit,
                               autofocus: true)
                    .frame(height: 22)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(done ? 0.55 : 0.9))
                        .strikethrough(done)
                        .lineLimit(2)
                    if let detail {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
            }
            // Dragging starts on the text, not on the circle or the menu
            // button, so their clicks stay theirs. It needs a few points of
            // travel, so a plain click never counts as a drag.
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("taskList"))
                .onChanged(onDragChanged)
                .onEnded { _ in onDragEnded() },
                     including: dragEnabled ? .all : .none)
            TaskRowMenuButton(actions: TaskRowMenuButton.Actions(
                strings: strings, task: task, dateOptions: dateOptions,
                canMoveUp: canMoveUp && !done, canMoveDown: canMoveDown && !done,
                onEdit: onEdit, onPickDate: onPickDate, onPickPriority: onPickPriority,
                onMoveUp: onMoveUp, onMoveDown: onMoveDown, onDelete: onDelete))
                .frame(width: 20, height: 20)
                .opacity((hovering || isHighlighted) && !isEditing ? 1 : 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(.white.opacity(lifted ? 0.16 : isHighlighted ? 0.08 : 0)))
        .padding(.horizontal, -6)
        .scaleEffect(lifted ? 1.02 : 1)
        .shadow(color: .black.opacity(lifted ? 0.45 : 0), radius: 6, y: 2)
        .animation(.easeOut(duration: 0.12), value: lifted)
        .opacity(done ? 0 : 1)
        .animation(.easeOut(duration: 1.0).delay(0.5), value: done)
        .background(RowHoverTracker { hovering = $0 })
    }
}

/// Each row's frame in the list's space, for finding where a drag lands.
private struct TaskRowFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Hover for a row inside the island. The panel never activates the app,
/// and SwiftUI's onHover only tracks in the active app, so an always-on
/// tracking area reports enter and exit instead. It never takes clicks.
private struct RowHoverTracker: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context _: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: TrackingView, context _: Context) {
        view.onChange = onChange
    }

    final class TrackingView: NSView {
        var onChange: (Bool) -> Void = { _ in }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero,
                                           options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func mouseEntered(with _: NSEvent) { onChange(true) }
        override func mouseExited(with _: NSEvent) { onChange(false) }
        override func hitTest(_: NSPoint) -> NSView? { nil }
    }
}

/// The row's three-dots button: a real NSMenu pops from it, since the
/// island's panel does not activate and a SwiftUI Menu misbehaves there.
private struct TaskRowMenuButton: NSViewRepresentable {
    struct Actions {
        var strings: NotchTasksStrings
        var task: TaskItem
        var dateOptions: [(title: String, date: Date?)]
        var canMoveUp: Bool
        var canMoveDown: Bool
        var onEdit: () -> Void
        var onPickDate: (Date?) -> Void
        var onPickPriority: (Int) -> Void
        var onMoveUp: () -> Void
        var onMoveDown: () -> Void
        var onDelete: () -> Void
    }

    var actions: Actions

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.bezelStyle = .inline
        button.isBordered = false
        button.imagePosition = .imageOnly
        if let image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil) {
            button.image = image
        }
        button.contentTintColor = .white.withAlphaComponent(0.6)
        button.target = context.coordinator
        button.action = #selector(Coordinator.show(_:))
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.actions = actions
        button.toolTip = actions.strings.rowMenu
        button.setAccessibilityLabel(actions.strings.rowMenu)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(actions: actions)
    }

    final class Coordinator: NSObject {
        var actions: Actions

        init(actions: Actions) {
            self.actions = actions
        }

        @objc func show(_ sender: NSButton) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(item(actions.strings.rowEdit, #selector(runEdit)))
            let dateSub = NSMenu()
            for (index, option) in actions.dateOptions.enumerated() {
                let sub = NSMenuItem(title: option.title, action: #selector(pickDate(_:)),
                                     keyEquivalent: "")
                sub.target = self
                sub.tag = index
                dateSub.addItem(sub)
            }
            let dateItem = NSMenuItem(title: actions.strings.rowDate, action: nil,
                                      keyEquivalent: "")
            dateItem.submenu = dateSub
            menu.addItem(dateItem)
            let prioritySub = NSMenu()
            for value in 1...4 {
                let sub = NSMenuItem(title: "P\(value)", action: #selector(pickPriority(_:)),
                                     keyEquivalent: "")
                sub.target = self
                sub.tag = value
                sub.state = (value == actions.task.priority) ? .on : .off
                sub.image = dot(color(for: value))
                prioritySub.addItem(sub)
            }
            let priorityItem = NSMenuItem(title: actions.strings.rowPriority, action: nil,
                                          keyEquivalent: "")
            priorityItem.submenu = prioritySub
            menu.addItem(priorityItem)
            menu.addItem(.separator())
            menu.addItem(item(actions.strings.rowMoveUp, #selector(runMoveUp),
                              enabled: actions.canMoveUp))
            menu.addItem(item(actions.strings.rowMoveDown, #selector(runMoveDown),
                              enabled: actions.canMoveDown))
            menu.addItem(.separator())
            menu.addItem(item(actions.strings.rowDelete, #selector(runDelete)))
            guard let window = sender.window else { return }
            let point = sender.convert(NSPoint(x: sender.bounds.width, y: -2), to: nil)
            menu.popUp(positioning: nil, at: window.convertPoint(toScreen: point), in: nil)
        }

        private func item(_ title: String, _ action: Selector,
                          enabled: Bool = true) -> NSMenuItem {
            let created = NSMenuItem(title: title, action: action, keyEquivalent: "")
            created.target = self
            created.isEnabled = enabled
            return created
        }

        private func color(for priority: Int) -> NSColor {
            switch priority {
            case 1: return .systemRed
            case 2: return .systemOrange
            case 3: return .systemBlue
            default: return .systemGray
            }
        }

        private func dot(_ color: NSColor) -> NSImage {
            let size = NSSize(width: 10, height: 10)
            let image = NSImage(size: size)
            image.lockFocus()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)).fill()
            image.unlockFocus()
            return image
        }

        @objc private func runEdit(_: NSMenuItem) { actions.onEdit() }
        @objc private func pickDate(_ sender: NSMenuItem) {
            guard actions.dateOptions.indices.contains(sender.tag) else { return }
            actions.onPickDate(actions.dateOptions[sender.tag].date)
        }
        @objc private func pickPriority(_ sender: NSMenuItem) {
            guard (1...4).contains(sender.tag) else { return }
            actions.onPickPriority(sender.tag)
        }
        @objc private func runMoveUp(_: NSMenuItem) { actions.onMoveUp() }
        @objc private func runMoveDown(_: NSMenuItem) { actions.onMoveDown() }
        @objc private func runDelete(_: NSMenuItem) { actions.onDelete() }
    }
}

/// The section's switch in Settings: one toggle and what the page does,
/// plus the Todoist connection that shares the list with the phone app.
/// A plain Toggle keeps its title out of Settings search, like Watch.
struct NotchTasksSettingsControls: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var model = NotchTasksModel.shared
    @AppStorage(DefaultsKey.notchTasksEnabled) private var enabled = true
    @State private var token = ""
    @State private var busy = false
    @State private var statusMessage: String?
    private var text: NotchTasksStrings { FeatureStrings.notchTasks(l10n.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(text.title, isOn: $enabled)
                .disabled(!AppFeature.notchTasks.isAvailable)
            Text(text.description).font(.caption).foregroundStyle(.secondary)
            if model.tokenPresent {
                HStack(spacing: 8) {
                    Text(text.connected).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button(text.disconnect) { model.disconnect() }
                        .buttonStyle(.link)
                }
            } else {
                SecureField(text.tokenPlaceholder, text: $token)
                    .textFieldStyle(.roundedBorder)
                    .disabled(busy)
                    .onSubmit(connect)
                Text(text.moveNote).font(.caption).foregroundStyle(.secondary)
                Text(text.tokenHint).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(text.connect) { connect() }
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                    if busy {
                        ProgressView().controlSize(.small)
                    } else if let statusMessage {
                        Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onChange(of: enabled) { NotchService.shared.syncWithPreferences() }
    }

    private func connect() {
        let candidate = token
        busy = true
        statusMessage = nil
        Task { @MainActor in
            do {
                try await model.connect(token: candidate)
                token = ""
            } catch let connectError as NotchTasksModel.ConnectError {
                statusMessage = connectError == .invalid ? text.tokenRejected : text.syncFailed
            } catch {
                statusMessage = text.syncFailed
            }
            busy = false
        }
    }
}

/// A single-line AppKit field: the island's panel does not activate, so the
/// field takes the keyboard the way the scratchpad's editor does, through
/// the window's first responder once the window holds the keys.
struct NotchTaskField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    let handle: Handle
    var onSubmit: () -> Void
    var onEscape: () -> Void
    var onMove: (Bool) -> Void = { _ in }
    var onOptionMove: ((Bool) -> Void)? = nil
    /// Takes the keyboard as soon as the field lands in the window, for the
    /// inline edit field that appears in place of a row.
    var autofocus = false

    /// A field that can take the keyboard the moment it joins a window:
    /// focusing from the view before that lands nowhere.
    final class FocusingField: NSTextField {
        var autofocus = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard autofocus, let window else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window === window else { return }
                window.makeFirstResponder(self)
                self.currentEditor()?.selectAll(nil)
            }
        }
    }

    final class Handle {
        weak var field: NSTextField?
        /// The page only exists while Tasks is showing, so the line may hold
        /// the window's first responder before the panel is key: the typing
        /// lands here as soon as it is. An editor already on it stays put.
        func focus() {
            guard let field, let window = field.window else { return }
            if let editor = field.currentEditor(), window.firstResponder === editor { return }
            window.makeFirstResponder(field)
        }
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusingField()
        field.autofocus = autofocus
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .white
        field.font = .systemFont(ofSize: 13)
        field.delegate = context.coordinator
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.35),
                         .font: NSFont.systemFont(ofSize: 13)])
        handle.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        handle.field = field
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onEscape = onEscape
        context.coordinator.onMove = onMove
        context.coordinator.onOptionMove = onOptionMove
        // While typing, the editor is the truth: a render with an older value
        // would drop a just-typed trailing space. Only a cleared line (after
        // Return or Esc) is pushed into a field that is being edited.
        guard field.stringValue != text else { return }
        if field.currentEditor() == nil || text.isEmpty {
            field.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit, onEscape: onEscape)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onSubmit: () -> Void
        var onEscape: () -> Void
        var onMove: (Bool) -> Void = { _ in }
        var onOptionMove: ((Bool) -> Void)? = nil

        init(text: Binding<String>, onSubmit: @escaping () -> Void, onEscape: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
            self.onEscape = onEscape
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                onSubmit()
                return true
            }
            if selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.moveUp(_:)) {
                let down = selector == #selector(NSResponder.moveDown(_:))
                if NSApp.currentEvent?.modifierFlags.contains(.option) == true,
                   let optionMove = onOptionMove {
                    optionMove(down)
                } else {
                    onMove(down)
                }
                return true
            }
            // Option+Down and Option+Up reach the field as paragraph moves.
            let optionDown: [Selector] = [#selector(NSResponder.moveToEndOfParagraph(_:)),
                                          #selector(NSResponder.moveParagraphForwardAndModifySelection(_:))]
            let optionUp: [Selector] = [#selector(NSResponder.moveToBeginningOfParagraph(_:)),
                                        #selector(NSResponder.moveParagraphBackwardAndModifySelection(_:))]
            if let optionMove = onOptionMove,
               optionDown.contains(selector) || optionUp.contains(selector) {
                optionMove(optionDown.contains(selector))
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                onEscape()
                return true
            }
            return false
        }
    }
}

/// The closed island keeps a small dot and the count of what is overdue or
/// due today; a click opens the Tasks page.
struct NotchTasksStrip: View {
    static let tint = Color.orange

    @ObservedObject var service: NotchService
    /// Where the island draws it: its own strip as of the last update, or
    /// another display's when the island shows on every display.
    var displayGeometry: NotchGeometry? = nil
    @ObservedObject private var model = NotchTasksModel.shared
    @ObservedObject private var l10n = L10n.shared

    private var geometry: NotchGeometry { displayGeometry ?? service.compactActivityGeometry }
    private var iconSize: CGFloat {
        NotchTimerSupport.stripAgentMarkSize(height: geometry.compactActivityContentHeight, working: 1)
    }
    private var textSize: CGFloat { NotchTimerSupport.stripTextSize(height: geometry.compactActivityContentHeight) }
    private var iconInset: CGFloat { geometry.compactActivityEdgeInset(boxHeight: iconSize, radius: iconSize / 2) }
    private var textInset: CGFloat { geometry.compactActivityEdgeInset(boxHeight: textSize * 0.72, radius: 0) }

    var body: some View {
        Button { service.openActivity(.tasks) } label: {
            HStack(spacing: 0) {
                Image(systemName: NotchModule.tasks.symbol)
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(Self.tint)
                    .padding(.leading, iconInset)
                    .frame(width: geometry.compactActivityWingWidth, alignment: .leading)
                    .opacity(geometry.compactActivityWingWidth >= 28 ? 1 : 0)
                Color.clear.frame(width: geometry.compactActivityCameraGap)
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text("\(count(now: context.date))")
                        .font(.system(size: textSize, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Self.tint)
                        .padding(.trailing, textInset)
                        .frame(width: geometry.compactActivityWingWidth, alignment: .trailing)
                        .clipped()
                }
            }
            .frame(height: geometry.compactActivityContentHeight)
            .padding(.horizontal, geometry.compactActivityHorizontalPadding)
            .padding(.top, geometry.compactActivityTopPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(FeatureStrings.notchTasks(l10n.language).title)
        .accessibilityValue("\(count(now: Date()))")
        .accessibilityHint(FeatureStrings.notch(l10n.language).open)
    }

    private func count(now _: Date) -> Int {
        NotchTaskSupport.waitingCount(tasks: model.store.tasks)
    }
}

