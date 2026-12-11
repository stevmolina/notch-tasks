// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

/// The Todoist-backed task list: the same tasks as the phone app and the
/// `td` CLI. Every edit lands locally first so the notch stays instant,
/// then syncs: creates, closes and reopens wait in an owner-only queue file
/// and replay in order when the network returns. Polls merge the server
/// list with pending work, so a just-added or just-closed task never
/// flickers back. `delete` only hides a row locally; it never deletes on
/// the server. `remove` really deletes through the queue instead.
final class TodoistTaskStore: TaskStore {
    enum SyncState: Equatable {
        case idle
        case syncing
        case offline(pending: Int)
        case unauthorized
        case error(String)
    }

    /// The published copy of `items`, assigned only on the main thread
    /// through `publish`, so SwiftUI never reads it while a sync writes.
    @Published private(set) var tasks: [TaskItem] = []
    @Published private(set) var syncState: SyncState = .idle

    private struct PendingOp: Codable {
        enum Kind: String, Codable {
            case create, close, reopen
            case updateLabels, comment
            case update, deleteTask
        }
        var kind: Kind
        /// A temporary `todoist-pending-` id for creates, a server id after.
        var taskID: String
        /// The create payload; nil for close/reopen.
        var draft: TodoistClient.Draft?
        /// Sent as `X-Request-Id` so a create retried after a lost answer
        /// is not made twice. Optional so older queue files still decode.
        var requestID: String?
        /// The replacement labels; set for updateLabels.
        var labels: [String]?
        /// The comment text; set for comment.
        var comment: String?
        /// The queued edit; set for update. Optional so older files decode.
        var update: TodoistClient.TaskUpdate?
        /// The display title for an update op: its payload content may
        /// fold an unmatched `#project` into the text.
        var title: String?
    }

    /// The note an approval leaves on the task for the agent to read.
    static let approvalComment = "Approved by Steven from the notch"

    private struct PendingState: Codable {
        var ops: [PendingOp] = []
        var hiddenIDs: [String] = []
        /// Server ids whose close/reopen answered 204 but no poll has shown
        /// it yet, mapped to the expected checked state.
        var awaitingChecked: [String: Bool] = [:]
        /// Server ids created locally that no poll has shown yet, mapped to
        /// when they were created so stale entries age out.
        var unconfirmedCreates: [String: Date] = [:]
        /// Project id to name, for the `#project` detail line and mapping.
        var projects: [String: String] = [:]
        /// Temporary id to server id, so a tick on a row whose create just
        /// landed still reaches the server id. Optional for older files.
        var resolvedTempIDs: [String: String]?
    }

    private static let tempPrefix = "todoist-pending-"

    private let client: TodoistClient
    private let defaults: UserDefaults
    private let calendar: Calendar
    private let queueURL: URL?
    private let cacheURL: URL?
    private let lock = NSLock()
    private let orderStore: TaskOrderStore

    var manualOrder: [String: Int] { orderStore.current() }

    /// The working list, guarded by `lock`.
    private var items: [TaskItem] = []
    private var ops: [PendingOp] = []
    private var resolvedTempIDs = [String: String]()
    private var refreshAgain = false
    private var hiddenIDs = Set<String>()
    private var awaitingChecked = [String: Bool]()
    private var unconfirmedCreates = [String: Date]()
    private var projectNames = [String: String]()
    private var refreshing = false
    private var rateLimitedUntil: Date?
    /// Mutations kick a refresh on their own. Tests switch this off and
    /// drive `refresh` explicitly so overlapping refreshes cannot race.
    private let autoSync: Bool

    static func defaultDirectory() -> URL? {
        guard let container = PrivateFileStore.containerURL else { return nil }
        return container.appendingPathComponent("NotchTasks", isDirectory: true)
    }

    init(token: @escaping () -> String?, session: URLSession = .shared,
         baseURL: URL? = nil, defaults: UserDefaults = .standard,
         calendar: Calendar = .current, directory: URL? = defaultDirectory(),
         autoSync: Bool = true) {
        self.defaults = defaults
        self.calendar = calendar
        self.autoSync = autoSync
        self.client = TodoistClient(session: session,
                                    baseURL: baseURL ?? TodoistClient.defaultBaseURL,
                                    token: token)
        self.queueURL = directory?.appendingPathComponent("todoist-queue.json")
        self.cacheURL = directory?.appendingPathComponent("todoist-cache.json")
        self.orderStore = TaskOrderStore(directory: directory)
        loadQueue()
        loadCache()
        orderStore.ensure(ids: items.map(\.id))
    }

    // MARK: - TaskStore

    @discardableResult
    func add(_ parsed: ParsedTaskLine) -> TaskItem {
        let labels = parsed.owner.map(TaskAgentLabels.workingLabels(owner:)) ?? []
        // A line with no date means today: Todoist gets due_date for today.
        let due = parsed.due ?? calendar.startOfDay(for: Date())
        return insert(title: parsed.title, due: due, dueHasTime: parsed.dueHasTime,
                      project: parsed.project, priority: parsed.priority, labels: labels)
    }

    /// Approves a task waiting on Steven: `state:waiting` becomes
    /// `state:done` locally right away, then syncs the labels and posts
    /// the approval comment through the same offline queue as every
    /// other write. The task stays open; the agent closes it.
    func approve(id: String) {
        let approved: Bool = withLock {
            let id = resolvedLocked(id)
            guard let index = items.firstIndex(where: { $0.id == id }),
                  items[index].agentState == .waiting
            else { return false }
            let updated = TaskAgentLabels.replacingState(in: items[index].labels, with: .done)
            items[index].labels = updated
            // One approval in flight per task: a newer approve replaces
            // the labels op, and the comment posts once per approve.
            ops.removeAll { $0.kind == .updateLabels && $0.taskID == id }
            ops.append(PendingOp(kind: .updateLabels, taskID: id, labels: updated))
            ops.append(PendingOp(kind: .comment, taskID: id, requestID: UUID().uuidString,
                                 comment: Self.approvalComment))
            saveQueueLocked()
            return true
        }
        guard approved else { return }
        publishItems()
        publishSyncIfNeeded()
        if autoSync {
            Task { await self.refresh() }
        }
    }

    /// A local task moved in when connecting: same path as `add`, without
    /// kicking a refresh per task. The caller refreshes once afterwards.
    func importExisting(_ item: TaskItem) {
        insert(title: item.title, due: item.due, dueHasTime: item.dueHasTime,
               project: item.project, priority: item.priority, labels: item.labels,
               kickRefresh: false)
    }

    /// Rewrites a row from an edited line and queues one `update` op behind
    /// it. A newer edit replaces the queued one, like approvals do for
    /// labels. Clearing the date queues `due_string` "no date" and leaves
    /// the row dateless. Temp ids are safe: the create replay rewrites
    /// every queued id onto the server id.
    func update(id: String, with parsed: ParsedTaskLine) {
        // `creationTarget` takes the lock; build the payload outside it.
        let payload = updatePayload(parsed)
        let applied: Bool = withLock {
            let id = resolvedLocked(id)
            guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
            items[index].title = parsed.title
            items[index].due = parsed.due
            items[index].dueHasTime = parsed.dueHasTime
            items[index].project = parsed.project
            items[index].priority = parsed.priority
            ops.removeAll { $0.kind == .update && $0.taskID == id }
            ops.append(PendingOp(kind: .update, taskID: id, update: payload,
                                 title: parsed.title))
            saveQueueLocked()
            return true
        }
        guard applied else { return }
        publishItems()
        publishSyncIfNeeded()
        if autoSync {
            Task { await self.refresh() }
        }
    }

    /// Removes the row for good: gone locally at once, really deleted on
    /// the server through the queue. A poll cannot bring it back, because
    /// the server no longer lists it.
    func remove(id: String) {
        lock.lock()
        let id = resolvedLocked(id)
        items.removeAll { $0.id == id }
        orderStore.forget(id: id)
        if id.hasPrefix(Self.tempPrefix) {
            ops.removeAll { $0.taskID == id }
        } else {
            hiddenIDs.insert(id)
            ops.removeAll { $0.kind == .deleteTask && $0.taskID == id }
            ops.append(PendingOp(kind: .deleteTask, taskID: id))
        }
        saveQueueLocked()
        lock.unlock()
        publishItems()
        publishSyncIfNeeded()
        if autoSync {
            Task { await self.refresh() }
        }
    }

    func move(id: String, up: Bool) {
        let resolved = withLock { resolvedLocked(id) }
        let orders = orderStore.current()
        let groups = NotchTaskSupport.grouped(tasks: snapshot(), now: Date(),
                                              calendar: calendar, orders: orders)
        for (_, items) in groups {
            let ids = items.map(\.id)
            guard let index = ids.firstIndex(of: resolved) else { continue }
            let neighbor = index + (up ? -1 : 1)
            guard ids.indices.contains(neighbor),
                  NotchTaskSupport.sameDay(items[index], items[neighbor], calendar: calendar)
            else { return }
            orderStore.swap(resolved, ids[neighbor])
            publishItems()
            return
        }
    }

    func setOrder(_ ids: [String]) {
        let resolved = withLock { ids.map(resolvedLocked) }
        orderStore.reorder(resolved)
        publishItems()
    }

    private func updatePayload(_ parsed: ParsedTaskLine) -> TodoistClient.TaskUpdate {
        let (content, projectID) = creationTarget(title: parsed.title, project: parsed.project)
        if parsed.due == nil {
            return TodoistClient.TaskUpdate(content: content, projectID: projectID,
                                            priority: Self.apiPriority(userPriority: parsed.priority),
                                            clearDue: true)
        }
        return TodoistClient.TaskUpdate(
            content: content, projectID: projectID,
            priority: Self.apiPriority(userPriority: parsed.priority),
            dueDate: Self.dayString(parsed.due, hasTime: parsed.dueHasTime, calendar: calendar),
            dueDatetime: Self.momentString(parsed.due, hasTime: parsed.dueHasTime))
    }

    @discardableResult
    private func insert(title: String, due: Date?, dueHasTime: Bool, project: String?,
                        priority: Int, labels: [String], kickRefresh: Bool = true) -> TaskItem {
        let (content, projectID) = creationTarget(title: title, project: project)
        let draft = TodoistClient.Draft(content: content, projectID: projectID, labels: labels,
                                        priority: Self.apiPriority(userPriority: priority),
                                        dueDate: Self.dayString(due, hasTime: dueHasTime,
                                                                calendar: calendar),
                                        dueDatetime: Self.momentString(due, hasTime: dueHasTime))
        let item = TaskItem(id: Self.tempID(), title: title, due: due, dueHasTime: dueHasTime,
                            project: project, priority: priority, labels: labels)
        lock.lock()
        items.append(item)
        ops.append(PendingOp(kind: .create, taskID: item.id, draft: draft,
                             requestID: UUID().uuidString))
        saveQueueLocked()
        lock.unlock()
        orderStore.ensure(ids: [item.id])
        publishItems()
        publishSyncIfNeeded()
        if kickRefresh && autoSync {
            Task { await self.refresh() }
        }
        return item
    }

    func complete(id: String) {
        lock.lock()
        let id = resolvedLocked(id)
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].completedAt = Date()
        }
        // Even a temporary id gets its close: the create replay rewrites
        // every queued id, so the close lands on the server id.
        toggleLocked(id: id, add: .close, cancel: .reopen)
        lock.unlock()
        publishItems()
        publishSyncIfNeeded()
        if autoSync {
            Task { await self.refresh() }
        }
    }

    func reopen(id: String) {
        lock.lock()
        let id = resolvedLocked(id)
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].completedAt = nil
        }
        toggleLocked(id: id, add: .reopen, cancel: .close)
        lock.unlock()
        publishItems()
        publishSyncIfNeeded()
        if autoSync {
            Task { await self.refresh() }
        }
    }

    /// Hides the row locally only. A completed Todoist task stays completed
    /// on the server; nothing here ever calls the server-side delete. A row
    /// deleted before its first sync also drops its queued operations, so
    /// the replay cannot resurrect it.
    func delete(id: String) {
        lock.lock()
        let id = resolvedLocked(id)
        items.removeAll { $0.id == id }
        orderStore.forget(id: id)
        if id.hasPrefix(Self.tempPrefix) {
            ops.removeAll { $0.taskID == id }
        } else {
            hiddenIDs.insert(id)
        }
        saveQueueLocked()
        lock.unlock()
        publishItems()
    }

    /// A close cancels a still-queued reopen of the same task, and the other
    /// way round: the server already holds the state the pair returns to.
    /// Otherwise complete, reopen, complete would replay as close, reopen.
    private func toggleLocked(id: String, add: PendingOp.Kind, cancel: PendingOp.Kind) {
        if let index = ops.firstIndex(where: { $0.kind == cancel && $0.taskID == id }) {
            ops.remove(at: index)
        } else if !ops.contains(where: { $0.kind == add && $0.taskID == id }) {
            ops.append(PendingOp(kind: add, taskID: id, draft: nil))
        }
        saveQueueLocked()
    }

    private func resolvedLocked(_ id: String) -> String {
        resolvedTempIDs[id] ?? id
    }

    // MARK: - Sync

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return ops.count
    }

    /// Replays queued work oldest-first, then replaces the list with the
    /// server's, merged over pending operations and local hides.
    func refresh() async {
        let admitted: Bool = withLock {
            if refreshing {
                // An edit made mid-refresh syncs right after, not 30 s later.
                refreshAgain = true
                return false
            }
            if let until = rateLimitedUntil, until > Date() { return false }
            refreshing = true
            return true
        }
        guard admitted else { return }
        await refreshOnce()
        let again: Bool = withLock {
            refreshing = false
            defer { refreshAgain = false }
            return refreshAgain
        }
        if again { await refresh() }
    }

    private func refreshOnce() async {
        publish { $0.syncState = .syncing }
        await replay()
        do {
            let projects = try await client.projects()
            let remote = try await client.tasks(filter: currentFilter())
            let fetched = remote.filter { !$0.checked }.map { self.convert($0) }
            let remaining: Int = withLock {
                projectNames = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
                saveQueueLocked()
                saveCacheLocked(fetched)
                mergeLocked(server: fetched)
                return ops.count
            }
            let snapshot = snapshot()
            publish {
                $0.tasks = snapshot
                $0.syncState = remaining == 0 ? .idle : .offline(pending: remaining)
            }
        } catch {
            if case TodoistError.rateLimited(let retryAfter) = error {
                withLock {
                    rateLimitedUntil = Date().addingTimeInterval(retryAfter ?? 60)
                }
            }
            let pending = pendingCount
            publish { $0.syncState = Self.state(for: error, pending: pending) }
        }
    }

    private static func state(for error: TodoistError, pending: Int) -> SyncState {
        switch error {
        case .unauthorized:
            return .unauthorized
        case .offline:
            return .offline(pending: pending)
        case .rateLimited:
            return .error("Rate limited, retrying")
        case .server(let status):
            return .error("Sync failed (\(status))")
        case .decoding:
            return .error("Sync failed")
        }
    }

    private func currentFilter() -> String {
        defaults.string(forKey: DefaultsKey.notchTasksTodoistFilter)
            ?? TodoistClient.defaultFilter
    }

    // MARK: Replay

    private func replay() async {
        while true {
            let next: PendingOp? = withLock { ops.first }
            guard let op = next else { return }
            do {
                switch op.kind {
                case .create:
                    guard let draft = op.draft else {
                        dropOp(matching: op)
                        continue
                    }
                    let created = try await client.create(draft, requestID: op.requestID)
                    withLock {
                        // Queued closes and reopens carry the temporary id;
                        // the rewrite moves them onto the server id.
                        rewriteTempLocked(tempID: op.taskID, serverID: created.id)
                        ops.removeAll {
                            $0.kind == .create && ($0.taskID == op.taskID || $0.taskID == created.id)
                        }
                        unconfirmedCreates[created.id] = Date()
                        saveQueueLocked()
                    }
                    // Show the server id at once, so a tick on the row uses it.
                    publishItems()
                case .close:
                    try await client.close(id: op.taskID)
                    withLock {
                        ops.removeAll { $0.kind == .close && $0.taskID == op.taskID }
                        awaitingChecked[op.taskID] = true
                        saveQueueLocked()
                    }
                case .reopen:
                    try await client.reopen(id: op.taskID)
                    withLock {
                        ops.removeAll { $0.kind == .reopen && $0.taskID == op.taskID }
                        awaitingChecked[op.taskID] = false
                        saveQueueLocked()
                    }
                case .updateLabels:
                    guard let labels = op.labels else {
                        dropOp(matching: op)
                        continue
                    }
                    _ = try await client.updateLabels(id: op.taskID, labels: labels)
                    withLock {
                        ops.removeAll { $0.kind == .updateLabels && $0.taskID == op.taskID }
                        saveQueueLocked()
                    }
                case .comment:
                    guard let comment = op.comment else {
                        dropOp(matching: op)
                        continue
                    }
                    try await client.addComment(taskID: op.taskID, content: comment,
                                                requestID: op.requestID)
                    withLock {
                        if let index = ops.firstIndex(where: {
                            $0.kind == .comment && $0.taskID == op.taskID && $0.comment == comment
                        }) {
                            ops.remove(at: index)
                        }
                        saveQueueLocked()
                    }
                case .update:
                    guard let payload = op.update else {
                        dropOp(matching: op)
                        continue
                    }
                    _ = try await client.update(id: op.taskID, payload)
                    withLock {
                        ops.removeAll { $0.kind == .update && $0.taskID == op.taskID }
                        saveQueueLocked()
                    }
                case .deleteTask:
                    try await client.deleteTask(id: op.taskID)
                    withLock {
                        ops.removeAll { $0.kind == .deleteTask && $0.taskID == op.taskID }
                        saveQueueLocked()
                    }
                }
            } catch {
                switch error {
                case TodoistError.offline, TodoistError.unauthorized:
                    return
                case TodoistError.server(let status) where status >= 500 || status == 408 || status < 0:
                    // A passing server fault: keep the work and retry later.
                    return
                case TodoistError.rateLimited(let retryAfter):
                    withLock {
                        rateLimitedUntil = Date().addingTimeInterval(retryAfter ?? 60)
                    }
                    return
                case TodoistError.server, TodoistError.decoding:
                    // The server refused this operation for good: drop it so
                    // one poisoned entry cannot wedge the queue behind it.
                    dropOp(matching: op)
                }
            }
        }
    }

    private func dropOp(matching op: PendingOp) {
        let remaining: Int = withLock {
            ops.removeAll { $0.taskID == op.taskID && $0.kind == op.kind }
            if op.kind == .updateLabels {
                // No "Approved" comment for a label change the server refused.
                ops.removeAll { $0.taskID == op.taskID && $0.kind == .comment }
            }
            if op.kind == .create {
                items.removeAll { $0.id == op.taskID }
                // Edits and deletes of a task that never landed are moot.
                ops.removeAll {
                    ($0.kind == .update || $0.kind == .deleteTask) && $0.taskID == op.taskID
                }
            } else if op.kind == .close {
                hiddenIDs.insert(op.taskID)
            }
            saveQueueLocked()
            return ops.count
        }
        let snapshot = snapshot()
        publish {
            $0.tasks = snapshot
            if remaining > 0, case .idle = $0.syncState { $0.syncState = .offline(pending: remaining) }
        }
    }

    // MARK: Merge

    /// The server list wins, except where local knowledge is newer: rows
    /// with queued or just-confirmed operations, rows the server has not
    /// shown yet, and rows the user hid.
    private func mergeLocked(server: [TaskItem]) {
        let serverByID = Dictionary(uniqueKeysWithValues: server.map { ($0.id, $0) })
        // A confirmed operation the server now reflects needs no overlay;
        // one for a task the server no longer lists is settled too.
        awaitingChecked = awaitingChecked.filter { id, expected in
            guard let row = serverByID[id] else { return false }
            return row.isCompleted != expected
        }
        unconfirmedCreates = unconfirmedCreates.filter { serverByID[$0.key] == nil }
        if unconfirmedCreates.count > 64 {
            let oldest = unconfirmedCreates.sorted { $0.value < $1.value }
                .dropFirst(64).map(\.key)
            for id in oldest { unconfirmedCreates.removeValue(forKey: id) }
        }
        let pendingClose = Set(ops.filter { $0.kind == .close }.map(\.taskID))
        let pendingReopen = Set(ops.filter { $0.kind == .reopen }.map(\.taskID))
        // Approvals the server has not shown yet: the local labels win
        // until the queue drains, like a pending close.
        var pendingLabels = [String: [String]]()
        for op in ops where op.kind == .updateLabels {
            if let labels = op.labels { pendingLabels[op.taskID] = labels }
        }
        // Edits the server has not shown yet: the local edit wins over
        // the stale server copy until the queue drains.
        var pendingEdits = [String: TodoistClient.TaskUpdate]()
        var pendingTitles = [String: String]()
        for op in ops where op.kind == .update {
            if let update = op.update { pendingEdits[op.taskID] = update }
            if let title = op.title { pendingTitles[op.taskID] = title }
        }
        var kept: [TaskItem] = []
        for item in server {
            if hiddenIDs.contains(item.id) { continue }
            if pendingClose.contains(item.id) || awaitingChecked[item.id] == true { continue }
            var row = item
            if let edit = pendingEdits[item.id] {
                if let title = pendingTitles[item.id] { row.title = title }
                if edit.clearDue {
                    row.due = nil
                    row.dueHasTime = false
                } else if let datetime = edit.dueDatetime,
                          let moment = Self.parseMoment(datetime) {
                    row.due = moment
                    row.dueHasTime = true
                } else if let date = edit.dueDate {
                    row.due = Self.dayFormatter(timeZone: calendar.timeZone).date(from: date)
                    row.dueHasTime = false
                }
                if let priority = edit.priority {
                    row.priority = Self.userPriority(apiPriority: priority)
                }
                if let projectID = edit.projectID {
                    row.project = projectNames[projectID] ?? row.project
                }
            }
            if let labels = pendingLabels[item.id] { row.labels = labels }
            if pendingReopen.contains(item.id) || awaitingChecked[item.id] == false {
                row.completedAt = nil
            }
            kept.append(row)
        }
        for row in items where serverByID[row.id] == nil {
            if row.id.hasPrefix(Self.tempPrefix) {
                if ops.contains(where: { $0.kind == .create && $0.taskID == row.id }) {
                    kept.append(row)
                }
                continue
            }
            if hiddenIDs.contains(row.id) { continue }
            if unconfirmedCreates[row.id] != nil {
                kept.append(row)
                continue
            }
            if row.isCompleted {
                if ops.contains(where: { $0.kind == .close && $0.taskID == row.id })
                    || awaitingChecked[row.id] == true {
                    kept.append(row)
                }
                continue
            }
            if pendingReopen.contains(row.id) || awaitingChecked[row.id] == false {
                kept.append(row)
            }
        }
        hiddenIDs = hiddenIDs.intersection(serverByID.keys)
        items = kept
        // Every shown row needs a position, so new server rows land at
        // the bottom of their group and the order survives polls.
        orderStore.ensure(ids: kept.map(\.id))
    }

    // MARK: Conversion

    private func convert(_ remote: TodoistClient.Task) -> TaskItem {
        let (due, hasTime) = Self.parseDue(remote.due, calendar: calendar)
        return TaskItem(
            id: remote.id,
            title: remote.content,
            due: due,
            dueHasTime: hasTime,
            project: remote.projectID.flatMap { projectNames[$0] },
            priority: Self.userPriority(apiPriority: remote.priority),
            labels: remote.labels,
            completedAt: remote.checked ? Date() : nil,
            createdAt: Self.parseMoment(remote.addedAt) ?? Date())
    }

    /// A `#project` becomes a project id only when a project with that name
    /// exists (case-insensitive). Otherwise the task stays in the Inbox and
    /// the `#word` stays in the content, so nothing is lost.
    private func creationTarget(title: String, project: String?) -> (content: String, projectID: String?) {
        guard let project, !project.isEmpty else { return (title, nil) }
        lock.lock()
        let match = projectNames.first {
            $0.value.compare(project, options: .caseInsensitive) == .orderedSame
        }
        lock.unlock()
        if let match { return (title, match.key) }
        return ("\(title) #\(project)", nil)
    }

    /// User scale (1 urgent .. 4 default) to API scale (4 urgent .. 1 normal).
    static func apiPriority(userPriority: Int) -> Int {
        min(4, max(1, 5 - userPriority))
    }

    static func userPriority(apiPriority: Int) -> Int {
        min(4, max(1, 5 - apiPriority))
    }

    private static func tempID() -> String {
        tempPrefix + UUID().uuidString
    }

    private static func dayFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = timeZone
        return formatter
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoFallback: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func dayString(_ date: Date?, hasTime: Bool, calendar: Calendar) -> String? {
        guard let date, !hasTime else { return nil }
        return dayFormatter(timeZone: calendar.timeZone).string(from: date)
    }

    static func momentString(_ date: Date?, hasTime: Bool) -> String? {
        guard let date, hasTime else { return nil }
        return isoFormatter.string(from: date)
    }

    static func parseMoment(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return isoFormatter.date(from: raw) ?? isoFallback.date(from: raw)
    }

    static func parseDue(_ due: TodoistClient.Due?, calendar: Calendar) -> (Date?, Bool) {
        guard let due else { return (nil, false) }
        if let datetime = due.datetime, let moment = parseMoment(datetime) {
            return (moment, true)
        }
        return (dayFormatter(timeZone: calendar.timeZone).date(from: due.date), false)
    }

    // MARK: Persistence

    private func loadQueue() {
        guard let queueURL,
              let data = try? Data(contentsOf: queueURL),
              let state = try? JSONDecoder().decode(PendingState.self, from: data)
        else { return }
        ops = state.ops
        hiddenIDs = Set(state.hiddenIDs)
        awaitingChecked = state.awaitingChecked
        unconfirmedCreates = state.unconfirmedCreates
        projectNames = state.projects
        resolvedTempIDs = state.resolvedTempIDs ?? [:]
    }

    private func saveQueueLocked() {
        guard let queueURL else { return }
        let state = PendingState(ops: ops, hiddenIDs: Array(hiddenIDs),
                                 awaitingChecked: awaitingChecked,
                                 unconfirmedCreates: unconfirmedCreates,
                                 projects: projectNames,
                                 resolvedTempIDs: resolvedTempIDs.isEmpty ? nil : resolvedTempIDs)
        guard let data = try? JSONEncoder().encode(state) else { return }
        PrivateFileStore.createDirectory(at: queueURL.deletingLastPathComponent())
        PrivateFileStore.write(data, to: queueURL)
    }

    private func loadCache() {
        guard let cacheURL,
              let data = try? Data(contentsOf: cacheURL),
              let items = try? JSONDecoder().decode([TaskItem].self, from: data)
        else { return }
        self.items = items
        tasks = items
    }

    private func saveCacheLocked(_ items: [TaskItem]) {
        guard let cacheURL else { return }
        guard let data = try? JSONEncoder().encode(items) else { return }
        PrivateFileStore.createDirectory(at: cacheURL.deletingLastPathComponent())
        PrivateFileStore.write(data, to: cacheURL)
    }

    // MARK: Threading

    /// Brief critical sections. Async work never holds the lock across an
    /// `await`: it snapshots what it needs, suspends, then re-enters here.
    private func withLock<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    private func snapshot() -> [TaskItem] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    /// Every `@Published` write goes through here: the store is driven from
    /// the UI thread and from network callbacks, and publishers must fire on
    /// the main thread. Tests spin the runloop instead of blocking it, so a
    /// synchronous hop is always safe.
    private func publish(_ change: (TodoistTaskStore) -> Void) {
        if Thread.isMainThread {
            change(self)
        } else {
            DispatchQueue.main.sync { change(self) }
        }
    }

    private func rewriteTempLocked(tempID: String, serverID: String) {
        if let index = items.firstIndex(where: { $0.id == tempID }) {
            items[index].id = serverID
        }
        resolvedTempIDs[tempID] = serverID
        // Bounded: only ids from the last few creates can still be on screen.
        if resolvedTempIDs.count > 64 { resolvedTempIDs = [tempID: serverID] }
        for index in ops.indices where ops[index].taskID == tempID {
            ops[index].taskID = serverID
        }
        orderStore.rewrite(old: tempID, new: serverID)
        if let expected = awaitingChecked.removeValue(forKey: tempID) {
            awaitingChecked[serverID] = expected
        }
        if let created = unconfirmedCreates.removeValue(forKey: tempID) {
            unconfirmedCreates[serverID] = created
        }
        if hiddenIDs.remove(tempID) != nil {
            hiddenIDs.insert(serverID)
        }
    }

    private func publishItems() {
        let current = snapshot()
        publish { $0.tasks = current }
    }

    /// Forgets this account's queue and cache, for a disconnect. Returns the
    /// tasks that never reached Todoist, so the caller can keep them locally.
    func resetForDisconnect() -> [TaskItem] {
        let unsent: [TaskItem] = withLock {
            let pending = Set(ops.filter { $0.kind == .create }.map(\.taskID))
            let rows = items.filter { pending.contains($0.id) && !$0.isCompleted }
            ops.removeAll()
            items.removeAll()
            hiddenIDs.removeAll()
            awaitingChecked.removeAll()
            unconfirmedCreates.removeAll()
            resolvedTempIDs.removeAll()
            orderStore.removeAll()
            for url in [queueURL, cacheURL].compactMap({ $0 }) {
                try? FileManager.default.removeItem(at: url)
            }
            return rows
        }
        publishItems()
        return unsent
    }

    private func publishSyncIfNeeded() {
        let pending = pendingCount
        publish {
            if case .idle = $0.syncState, pending > 0 {
                $0.syncState = .offline(pending: pending)
            }
        }
    }
}
