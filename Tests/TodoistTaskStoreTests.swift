// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum TodoistTaskStoreTests {
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
    }

    static func runAsync(_ work: @escaping () async throws -> Void) {
        var done = false
        Task {
            try? await work()
            done = true
        }
        waitUntil { done }
    }

    static func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("com.vorssaint.tests.todoist-\(UUID().uuidString)",
                                   isDirectory: true)
    }

    static func isolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "com.vorssaint.tests.todoist.\(UUID().uuidString)")!
    }

    static func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TodoistStubURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func makeStore(token: String? = "secret",
                          session: URLSession? = nil,
                          defaults: UserDefaults? = nil,
                          directory: URL? = tempDir()) -> (TodoistTaskStore, UserDefaults) {
        let defaults = defaults ?? isolatedDefaults()
        // No auto-kicks: every refresh is explicit, so overlapping refreshes
        // cannot race and each test is deterministic.
        let store = TodoistTaskStore(token: { token }, session: session ?? stubSession(),
                                     baseURL: URL(string: "https://todoist.example/api/v1")!,
                                     defaults: defaults, calendar: utc, directory: directory,
                                     autoSync: false)
        return (store, defaults)
    }

    static func parsed(_ line: String) -> ParsedTaskLine {
        let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 2,
                                                hour: 10, minute: 0))!
        return TaskLineParser.parse(line, now: now, calendar: utc)
    }

    static func json(_ status: Int, _ object: Any?) -> (HTTPURLResponse, Data) {
        let data = object.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
        return (HTTPURLResponse(url: URL(string: "https://todoist.example/api/v1/x")!,
                                statusCode: status, httpVersion: nil,
                                headerFields: [:])!, data)
    }

    static func taskJSON(id: String, content: String, projectID: String? = nil,
                         priority: Int = 1, labels: [String] = [],
                         due: [String: Any]? = nil) -> [String: Any] {
        var task: [String: Any] = ["id": id, "content": content, "priority": priority,
                                   "checked": false, "labels": labels,
                                   "added_at": "2026-12-02T10:00:00Z"]
        if let projectID { task["project_id"] = projectID }
        if let due { task["due"] = due }
        return task
    }

    static func run(_ suite: TestSuite) {
        addInsertsInstantlyThenSyncs(suite)
        projectMapping(suite)
        priorityAndDueFormatting(suite)
        offlineQueueReplaysInOrder(suite)
        pendingCloseDoesNotReappear(suite)
        deleteNeverHitsTheNetwork(suite)
        conversionAndCache(suite)
        rateLimitBackoff(suite)
        backupKeys(suite)
        modelConnectAndDisconnect(suite)
        serverFaultKeepsWork(suite)
        toggleCancelsOppositeOp(suite)
        tickAfterCreateUsesServerID(suite)
        disconnectClearsQueueAndKeepsUnsent(suite)
        approveFlow(suite)
        refusedApprovalPostsNoComment(suite)
        addCarriesOwnerLabels(suite)
        datelessAddDefaultsToday(suite)
        updateQueuesAndReplays(suite)
        updateTempIDRewrites(suite)
        staleServerCopyKeepsPendingEdit(suite)
        removeDeletesOnServer(suite)
        manualOrderSurvivesRelaunch(suite)
        setOrderWithTempIDs(suite)
    }

    /// A 503 is a passing fault: the queued create stays, its row stays,
    /// and the next refresh sends it with the same request id.
    static func serverFaultKeepsWork(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        var down = true
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("POST", "/api/v1/tasks"):
                if down { return json(503, nil) }
                return json(200, taskJSON(id: "srv-503", content: "Keep me"))
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        store.add(parsed("Keep me"))
        runAsync { await store.refresh() }
        suite.expect(store.pendingCount == 1 && store.tasks.count == 1,
                     "a 503 keeps the queued create and its row")
        down = false
        runAsync { await store.refresh() }
        let creates = TodoistStubURLProtocol.recorded.filter {
            $0.method == "POST" && $0.url.path == "/api/v1/tasks"
        }
        let ids = Set(creates.compactMap { $0.headers["X-Request-Id"] })
        suite.expect(creates.count == 2 && ids.count == 1,
                     "the retried create carries the same X-Request-Id")
        suite.expect(store.pendingCount == 0, "the create lands once the server is back")
    }

    /// Complete, reopen, complete leaves one close queued, not close then reopen.
    static func toggleCancelsOppositeOp(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { _ in throw URLError(.notConnectedToInternet) }
        let (store, _) = makeStore()
        store.complete(id: "srv-t")
        store.reopen(id: "srv-t")
        suite.expect(store.pendingCount == 0,
                     "a reopen cancels a close that never left")
        store.complete(id: "srv-t")
        store.reopen(id: "srv-t")
        store.complete(id: "srv-t")
        suite.expect(store.pendingCount == 1,
                     "complete, reopen, complete queues a single close")
    }

    /// A row ticked by its temporary id after its create landed still
    /// closes the server task.
    static func tickAfterCreateUsesServerID(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("POST", "/api/v1/tasks"):
                return json(200, taskJSON(id: "srv-77", content: "Tick me"))
            case ("POST", "/api/v1/tasks/srv-77/close"):
                return json(204, nil)
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        let item = store.add(parsed("Tick me"))
        runAsync { await store.refresh() }
        store.complete(id: item.id)
        runAsync { await store.refresh() }
        let paths = TodoistStubURLProtocol.recorded.map { $0.method + " " + $0.url.path }
        suite.expect(paths.contains("POST /api/v1/tasks/srv-77/close"),
                     "a tick on the temporary id closes the server id")
        suite.expect(!paths.contains { $0.contains("todoist-pending-") },
                     "no request ever carries a temporary id")
    }

    /// Disconnect drops the account's queue and cache files and hands back
    /// the tasks that never reached Todoist.
    static func disconnectClearsQueueAndKeepsUnsent(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { _ in throw URLError(.notConnectedToInternet) }
        let directory = tempDir()
        let (store, _) = makeStore(directory: directory)
        store.add(parsed("Never sent"))
        store.complete(id: "srv-old")
        let unsent = store.resetForDisconnect()
        suite.expect(unsent.map(\.title) == ["Never sent"],
                     "disconnect returns the unsent creates")
        let queue = directory.appendingPathComponent("todoist-queue.json")
        suite.expect(!FileManager.default.fileExists(atPath: queue.path)
                        && store.pendingCount == 0 && store.tasks.isEmpty,
                     "disconnect clears the queue, the cache and the list")
    }

    /// Connecting validates the token, stores it, moves open local tasks
    /// into Todoist once, clears the local file and switches the list over.
    /// A rejected token stores nothing and keeps the local list.
    static func modelConnectAndDisconnect(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        let migrated = taskJSON(id: "srv-m", content: "Local one")
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, migrated)
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [migrated], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let service = "com.notch-tasks.todoist.tests.\(UUID().uuidString)"
        let directory = tempDir()
        let local = LocalTaskStore(fileURL: tempDir().appendingPathComponent("tasks.json"))
        local.add(parsed("Local one"))
        let model = NotchTasksModel(local: local, defaults: isolatedDefaults(),
                                    tokenService: service, session: stubSession(),
                                    directory: directory)
        suite.expect(model.tokenPresent == false && model.store is LocalTaskStore,
                     "without a token the model serves the local store")
        var connectError: NotchTasksModel.ConnectError?
        runAsync {
            do {
                try await model.connect(token: "test-token")
            } catch let error as NotchTasksModel.ConnectError {
                connectError = error
            }
        }
        suite.expect(connectError == nil, "a valid token connects without error")
        suite.expect(TodoistTokenStore.read(service: service) == "test-token",
                     "connecting stores the token in the Keychain")
        suite.expect(model.tokenPresent && model.store is TodoistTaskStore,
                     "after connecting the model serves the Todoist store")
        suite.expect(local.tasks.isEmpty,
                     "connecting with local tasks present clears the local file")
        let moved = (model.store as? TodoistTaskStore)?.tasks
            .contains(where: { $0.title == "Local one" })
        suite.expect(moved == true,
                     "open local tasks are pushed into Todoist on connect")
        model.disconnect()
        suite.expect(TodoistTokenStore.read(service: service) == nil
                     && model.tokenPresent == false && model.store is LocalTaskStore,
                     "disconnecting deletes the token and restores the local store")
        TodoistTokenStore.delete(service: service)

        // A rejected token stores nothing.
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue(status: 401)
        let rejectedService = "com.notch-tasks.todoist.tests.\(UUID().uuidString)"
        let rejected = NotchTasksModel(local: LocalTaskStore(fileURL: nil),
                                       defaults: isolatedDefaults(),
                                       tokenService: rejectedService,
                                       session: stubSession(), directory: tempDir())
        var rejectedError: NotchTasksModel.ConnectError?
        runAsync {
            do {
                try await rejected.connect(token: "bad-token")
            } catch let error as NotchTasksModel.ConnectError {
                rejectedError = error
            }
        }
        suite.expect(rejectedError == .invalid
                     && TodoistTokenStore.read(service: rejectedService) == nil
                     && rejected.store is LocalTaskStore,
                     "a rejected token stores nothing and keeps the local list")
        TodoistTokenStore.delete(service: rejectedService)
    }

    /// Adding shows the row right away with a temporary id; the sync
    /// rewrites it to the server id.
    static func addInsertsInstantlyThenSyncs(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        let created = taskJSON(id: "srv-1", content: "Call Dana", priority: 4,
                               due: ["date": "2026-12-04", "is_recurring": false])
        var filterResults: [[String: Any]] = []
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, created)
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": filterResults, "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        let item = store.add(parsed("Call Dana fri !"))
        suite.expect(item.id.hasPrefix("todoist-pending-") && store.tasks.count == 1,
                     "adding inserts the row instantly with a temporary id")
        filterResults = [created]
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        suite.expect(store.tasks.count == 1 && store.tasks.first?.id == "srv-1"
                     && store.tasks.first?.title == "Call Dana",
                     "the sync rewrites the temporary id to the server id")
        suite.expect(store.syncState == .idle, "a clean sync leaves the state idle")
    }

    /// `#project` maps to an existing project case-insensitively; without a
    /// match the task stays in the Inbox and keeps the `#word` in its content.
    static func projectMapping(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [["id": "p-work", "name": "Work"]],
                                             "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, taskJSON(id: "srv-x", content: "x"))
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        runAsync { await store.refresh() }
        waitUntil { store.syncState == .idle || store.pendingCount == 0 }
        store.add(parsed("Write report #WORK"))
        store.add(parsed("Water plants #NoSuch"))
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let bodies = TodoistStubURLProtocol.recorded
            .filter { $0.method == "POST" && $0.url.path == "/api/v1/tasks" }
            .compactMap { $0.body }
            .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let matched = bodies.first(where: { ($0["content"] as? String) == "Write report" })
        let unmatched = bodies.first(where: {
            ($0["content"] as? String)?.contains("NoSuch") == true
        })
        suite.expect(matched?["project_id"] as? String == "p-work",
                     "a #project matching an existing project posts its id")
        suite.expect(unmatched?["project_id"] == nil
                     && (unmatched?["content"] as? String) == "Water plants #NoSuch",
                     "an unmatched #project stays in the Inbox with the word kept")
    }

    /// User priorities p1..p4 post as API 4..1; a time posts due_datetime,
    /// a bare date posts due_date.
    static func priorityAndDueFormatting(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, taskJSON(id: "srv-x", content: "x"))
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        store.add(parsed("Urgent 3pm !"))
        store.add(parsed("Someday p3 fri"))
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let bodies = TodoistStubURLProtocol.recorded
            .filter { $0.method == "POST" && $0.url.path == "/api/v1/tasks" }
            .compactMap { $0.body }
            .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let urgent = bodies.first(where: { ($0["priority"] as? Int) == 4 })
        let mild = bodies.first(where: { ($0["priority"] as? Int) == 2 })
        suite.expect(urgent?["due_datetime"] != nil && urgent?["due_date"] == nil,
                     "a time posts due_datetime and no due_date")
        suite.expect(mild?["due_date"] != nil && mild?["due_datetime"] == nil,
                     "a bare date posts due_date and no due_datetime")
        suite.expect(TodoistTaskStore.apiPriority(userPriority: 1) == 4
                     && TodoistTaskStore.apiPriority(userPriority: 4) == 1
                     && TodoistTaskStore.userPriority(apiPriority: 4) == 1
                     && TodoistTaskStore.userPriority(apiPriority: 1) == 4,
                     "priorities map user 1..4 to API 4..1 and back")
    }

    /// Offline work persists to the queue file and replays oldest-first when
    /// the network returns, with temporary ids rewritten along the way.
    static func offlineQueueReplaysInOrder(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        var online = false
        TodoistStubURLProtocol.enqueue { recorded in
            guard online else { throw URLError(.notConnectedToInternet) }
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, taskJSON(id: "srv-9", content: "Offline task"))
            case ("POST", "/api/v1/tasks/srv-9/close"):
                return json(204, nil)
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let directory = tempDir()
        let (store, _) = makeStore(directory: directory)
        let item = store.add(parsed("Offline task"))
        store.complete(id: item.id)
        runAsync { await store.refresh() }
        waitUntil { store.syncState == .offline(pending: 2) }
        suite.expect(store.syncState == .offline(pending: 2),
                     "offline work waits in the queue with its count shown")
        // A second store over the same directory reads the persisted queue.
        let revived = TodoistTaskStore(token: { "secret" }, session: stubSession(),
                                       baseURL: URL(string: "https://todoist.example/api/v1")!,
                                       defaults: isolatedDefaults(), calendar: utc,
                                       directory: directory,
                                       autoSync: false)
        suite.expect(revived.pendingCount == 2,
                     "pending operations survive a relaunch from the queue file")
        let queueFile = directory.appendingPathComponent("todoist-queue.json")
        let attributes = try? FileManager.default.attributesOfItem(atPath: queueFile.path)
        suite.expect((attributes?[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                     "the queue file is readable only by its owner")
        online = true
        runAsync { await revived.refresh() }
        waitUntil { revived.pendingCount == 0 }
        let paths = TodoistStubURLProtocol.recorded.map { $0.method + " " + $0.url.path }
        func order(of first: String, before second: String) -> Bool {
            guard let a = paths.firstIndex(of: first),
                  let b = paths.firstIndex(of: second) else { return false }
            return a < b
        }
        suite.expect(order(of: "POST /api/v1/tasks",
                           before: "POST /api/v1/tasks/srv-9/close"),
                     "the queue replays oldest-first with the temp id rewritten")
        suite.expect(revived.pendingCount == 0 && revived.syncState == .idle,
                     "a replayed queue leaves the state idle")
    }

    /// A task closed while offline stays hidden through the next poll even
    /// when the server still lists it as open.
    static func pendingCloseDoesNotReappear(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        var online = false
        let remote = taskJSON(id: "srv-5", content: "Defer me", priority: 4)
        TodoistStubURLProtocol.enqueue { recorded in
            guard online else { throw URLError(.notConnectedToInternet) }
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [remote], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks/srv-5/close"):
                return json(204, nil)
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        runAsync { await store.refresh() }
        let row = store.add(parsed("Seed"))
        _ = row
        // Seed the list with the server row directly through a poll.
        online = true
        runAsync { await store.refresh() }
        waitUntil { store.tasks.contains(where: { $0.id == "srv-5" }) }
        online = false
        store.complete(id: "srv-5")
        suite.expect(store.tasks.first(where: { $0.id == "srv-5" })?.isCompleted == true,
                     "completing stamps the row locally right away")
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 1 }
        suite.expect(!store.tasks.contains(where: { $0.id == "srv-5" && !$0.isCompleted })
                     && store.syncState == .offline(pending: 1),
                     "a pending close stays hidden through the next poll")
        online = true
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        suite.expect(!store.tasks.contains(where: { $0.id == "srv-5" }),
                     "after the close lands, the poll drops the row")
    }

    /// Deleting hides the row locally only: no DELETE ever goes out, and a
    /// later poll does not bring the row back.
    static func deleteNeverHitsTheNetwork(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        let remote = taskJSON(id: "srv-7", content: "Gone from view")
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [remote], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let directory = tempDir()
        let (store, _) = makeStore(directory: directory)
        runAsync { await store.refresh() }
        waitUntil { store.tasks.contains(where: { $0.id == "srv-7" }) }
        TodoistStubURLProtocol.reset()
        // The server still lists the task: it was completed, not deleted.
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [remote], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        store.delete(id: "srv-7")
        runAsync { await store.refresh() }
        waitUntil(timeout: 3) { !store.tasks.contains(where: { $0.id == "srv-7" }) }
        let methods = TodoistStubURLProtocol.recorded.map(\.method)
        suite.expect(!methods.contains("DELETE"),
                     "deleting a Todoist task never hits the network")
        suite.expect(!store.tasks.contains(where: { $0.id == "srv-7" }),
                     "the hidden row stays hidden through the next poll")
    }

    /// Server rows convert (priority, timed and dateless dues, labels) and
    /// the last good list survives a relaunch for an instant launch.
    static func conversionAndCache(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        let timed = taskJSON(id: "srv-t", content: "Timed", priority: 3,
                             due: ["date": "2026-12-03",
                                   "datetime": "2026-12-03T15:30:00Z",
                                   "string": "Dec 3 3:30pm", "is_recurring": false])
        let dated = taskJSON(id: "srv-d", content: "Dated", priority: 4,
                             due: ["date": "2026-12-04", "is_recurring": false])
        let dateless = taskJSON(id: "srv-n", content: "Whenever")
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [["id": "p1", "name": "Work"]],
                                             "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [timed, dated, dateless],
                                             "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let directory = tempDir()
        let (store, _) = makeStore(directory: directory)
        runAsync { await store.refresh() }
        waitUntil { store.tasks.count == 3 }
        let byID = Dictionary(uniqueKeysWithValues: store.tasks.map { ($0.id, $0) })
        suite.expect(byID["srv-t"]?.dueHasTime == true
                     && byID["srv-t"]?.priority == 2,
                     "a timed API priority 3 becomes user priority 2 with a time")
        let day = utc.date(from: DateComponents(year: 2026, month: 12, day: 4))!
        suite.expect(byID["srv-d"]?.due == day && byID["srv-d"]?.dueHasTime == false
                     && byID["srv-d"]?.priority == 1,
                     "a dated API priority 4 becomes user priority 1 at midnight")
        suite.expect(byID["srv-n"]?.due == nil,
                     "a dateless task converts with no due")
        let cacheFile = directory.appendingPathComponent("todoist-cache.json")
        let attributes = try? FileManager.default.attributesOfItem(atPath: cacheFile.path)
        suite.expect((attributes?[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                     "the cache file is readable only by its owner")
        // Relaunch offline: the cached list shows instantly.
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { _ in throw URLError(.notConnectedToInternet) }
        let relaunched = TodoistTaskStore(token: { "secret" }, session: stubSession(),
                                          baseURL: URL(string: "https://todoist.example/api/v1")!,
                                          defaults: isolatedDefaults(), calendar: utc,
                                          directory: directory,
                                          autoSync: false)
        suite.expect(relaunched.tasks.count == 3,
                     "the last good list loads from disk at launch")
    }

    /// A 429 sets an error state and the store backs off instead of
    /// hammering the API.
    static func rateLimitBackoff(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                let response = HTTPURLResponse(url: recorded.url, statusCode: 429,
                                               httpVersion: nil,
                                               headerFields: ["Retry-After": "120"])!
                return (response, Data())
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        runAsync { await store.refresh() }
        waitUntil { store.syncState == .error("Rate limited, retrying") }
        suite.expect(store.syncState == .error("Rate limited, retrying"),
                     "a 429 surfaces a rate-limited error")
        let count = TodoistStubURLProtocol.recorded.count
        runAsync { await store.refresh() }
        suite.expect(TodoistStubURLProtocol.recorded.count == count,
                     "the store backs off instead of retrying through Retry-After")
    }

    /// Approving flips the state locally, queues the labels and the
    /// comment, replays labels-before-comment, and leaves the task open
    /// for the agent to close.
    /// A label change the server refuses for good takes its comment with it,
    /// so the agent never reads "Approved" on a task still marked waiting.
    static func refusedApprovalPostsNoComment(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [taskJSON(id: "srv-r", content: "Refuse me",
                                                       labels: ["owner:codex", "state:waiting"])],
                                  "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks/srv-r"):
                return json(400, nil)
            default:
                return json(200, ["id": "x"])
            }
        }
        let (store, _) = makeStore()
        runAsync { await store.refresh() }
        store.approve(id: "srv-r")
        runAsync { await store.refresh() }
        suite.expect(!TodoistStubURLProtocol.recorded.contains { $0.url.path == "/api/v1/comments" }
                        && store.pendingCount == 0,
                     "a refused label change drops its approval comment too")
    }

    static func approveFlow(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        var online = true
        var serverLabels = ["owner:claude", "state:waiting"]
        TodoistStubURLProtocol.enqueue { recorded in
            guard online else { throw URLError(.notConnectedToInternet) }
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [taskJSON(id: "srv-w", content: "Review the API",
                                                       labels: serverLabels)],
                                             "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks/srv-w"):
                let posted = recorded.body.flatMap {
                    try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                }
                serverLabels = posted?["labels"] as? [String] ?? serverLabels
                return json(200, taskJSON(id: "srv-w", content: "Review the API",
                                          labels: serverLabels))
            case ("POST", "/api/v1/comments"):
                return json(200, ["id": "comment-1"])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        runAsync { await store.refresh() }
        waitUntil { store.tasks.contains(where: { $0.id == "srv-w" }) }
        suite.expect(store.tasks.first?.isWaitingOnUser == true,
                     "a waiting task arrives from the server with its labels")
        store.approve(id: "srv-w")
        suite.expect(store.tasks.first?.agentState == .done,
                     "approving flips the state locally right away")
        suite.expect(store.pendingCount == 2,
                     "approving queues the label update and the comment")
        // The queue holds while offline and replays in order online.
        online = false
        runAsync { await store.refresh() }
        waitUntil { store.syncState == .offline(pending: 2) }
        suite.expect(store.tasks.first?.agentState == .done
                     && store.syncState == .offline(pending: 2),
                     "offline work waits with the optimistic labels kept")
        online = true
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let paths = TodoistStubURLProtocol.recorded.map { $0.method + " " + $0.url.path }
        func order(of first: String, before second: String) -> Bool {
            guard let a = paths.firstIndex(of: first),
                  let b = paths.firstIndex(of: second) else { return false }
            return a < b
        }
        suite.expect(order(of: "POST /api/v1/tasks/srv-w",
                           before: "POST /api/v1/comments"),
                     "the queue replays the labels before the comment")
        func lastBody(at path: String) -> [String: Any]? {
            TodoistStubURLProtocol.recorded
                .filter { $0.method == "POST" && $0.url.path == path }
                .compactMap(\.body).compactMap {
                    try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                }.last
        }
        suite.expect(lastBody(at: "/api/v1/tasks/srv-w")?["labels"] as? [String]
                     == ["owner:claude", "state:done"],
                     "the label update posts waiting swapped for done")
        suite.expect(lastBody(at: "/api/v1/comments")?["task_id"] as? String == "srv-w"
                     && lastBody(at: "/api/v1/comments")?["content"] as? String
                     == TodoistTaskStore.approvalComment,
                     "the comment posts the approval note on the task")
        suite.expect(TodoistStubURLProtocol.recorded.contains {
                         $0.url.path == "/api/v1/comments" && $0.headers["X-Request-Id"] != nil
                     },
                     "the approval comment carries an X-Request-Id against doubles")
        suite.expect(store.syncState == .idle,
                     "a replayed approval leaves the state idle")
        suite.expect(store.tasks.contains(where: { $0.id == "srv-w" })
                     && !store.tasks.contains(where: { $0.isWaitingOnUser }),
                     "the approved task stays open but no longer waits")
        let recorded = TodoistStubURLProtocol.recorded.count
        store.approve(id: "srv-w")
        suite.expect(store.pendingCount == 0
                     && TodoistStubURLProtocol.recorded.count == recorded,
                     "approving a task that no longer waits queues nothing")
    }

    /// A dateless add defaults to today, so Todoist gets due_date.
    static func datelessAddDefaultsToday(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, taskJSON(id: "srv-t", content: "Milk"))
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        let item = store.add(parsed("Buy milk"))
        let today = utc.startOfDay(for: Date())
        suite.expect(item.due == today && item.dueHasTime == false,
                     "a dateless Todoist add defaults to the start of today")
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let body = TodoistStubURLProtocol.recorded
            .filter { $0.method == "POST" && $0.url.path == "/api/v1/tasks" }
            .compactMap(\.body).compactMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }.first
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = utc.timeZone
        suite.expect(body?["due_date"] as? String == formatter.string(from: today)
                     && body?["due_datetime"] == nil,
                     "the create posts due_date for today")
    }

    /// Updating rewrites the row locally at once and replays one coalesced
    /// `update` op behind it, with the edited fields in the body.
    static func updateQueuesAndReplays(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        var online = false
        TodoistStubURLProtocol.enqueue { recorded in
            guard online else { throw URLError(.notConnectedToInternet) }
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, taskJSON(id: "srv-u", content: "Original"))
            case ("POST", "/api/v1/tasks/srv-u"):
                return json(200, taskJSON(id: "srv-u", content: "Renamed", priority: 4,
                                         due: ["date": "2026-12-04", "is_recurring": false]))
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        let item = store.add(parsed("Original task"))
        store.update(id: item.id, with: parsed("Renamed fri p1"))
        suite.expect(store.tasks.first?.title == "Renamed"
                     && store.tasks.first?.priority == 1,
                     "updating rewrites the row locally right away")
        store.update(id: "missing", with: parsed("Nothing"))
        suite.expect(store.pendingCount == 2,
                     "a create plus one edit queues two operations; unknown ids queue nothing")
        online = true
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let updates = TodoistStubURLProtocol.recorded
            .filter { $0.method == "POST" && $0.url.path == "/api/v1/tasks/srv-u" }
        suite.expect(updates.count == 1,
                     "one edit replays as one update, coalesced")
        let body = updates.first?.body.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        suite.expect(body?["content"] as? String == "Renamed"
                     && body?["priority"] as? Int == 4
                     && body?["due_date"] as? String == "2026-12-04"
                     && body?["due_datetime"] == nil,
                     "the update posts the edited content, priority and due date")
        suite.expect(!TodoistStubURLProtocol.recorded.contains {
            $0.url.path.contains("todoist-pending-")
        }, "no request ever carries a temporary id")
    }

    /// An edit made before the first sync still lands on the server id.
    static func updateTempIDRewrites(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, taskJSON(id: "srv-n", content: "Edited"))
            case ("POST", "/api/v1/tasks/srv-n"):
                return json(200, taskJSON(id: "srv-n", content: "Edited"))
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        let item = store.add(parsed("Draft"))
        store.update(id: item.id, with: parsed("Edited"))
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let paths = TodoistStubURLProtocol.recorded.map { $0.method + " " + $0.url.path }
        suite.expect(paths.contains("POST /api/v1/tasks/srv-n"),
                     "an edit on a temporary id lands on the server id")
        suite.expect(store.tasks.first?.id == "srv-n"
                     && store.tasks.first?.title == "Edited",
                     "the row keeps the edited title on the server id")
    }

    /// While an edit waits in the queue, a poll showing the stale server
    /// copy keeps the local edit instead of overwriting it.
    static func staleServerCopyKeepsPendingEdit(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        let stale = taskJSON(id: "srv-e", content: "Old", priority: 1,
                             due: ["date": "2026-12-03", "is_recurring": false])
        var postsOnline = false
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [stale], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks/srv-e"):
                guard postsOnline else { throw URLError(.notConnectedToInternet) }
                return json(200, taskJSON(id: "srv-e", content: "New"))
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        runAsync { await store.refresh() }
        waitUntil { store.tasks.contains(where: { $0.id == "srv-e" }) }
        store.update(id: "srv-e", with: parsed("New tomorrow p2"))
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 1 }
        let row = store.tasks.first(where: { $0.id == "srv-e" })
        suite.expect(row?.title == "New" && row?.priority == 2
                     && row?.due == utc.date(from: DateComponents(year: 2026, month: 12, day: 3)),
                     "a pending edit survives the poll showing the stale server copy")
        postsOnline = true
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let body = TodoistStubURLProtocol.recorded
            .filter { $0.method == "POST" && $0.url.path == "/api/v1/tasks/srv-e" }
            .compactMap(\.body).compactMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }.first
        suite.expect(body?["content"] as? String == "New"
                     && body?["priority"] as? Int == 3
                     && body?["due_date"] as? String == "2026-12-03",
                     "the queued edit posts the edited fields once online")
    }

    /// Removing really deletes on the server through the queue, unlike
    /// `delete`, which only hides. A temp id drops its queued work with
    /// no network at all.
    static func removeDeletesOnServer(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("DELETE", "/api/v1/tasks/srv-d"):
                return json(204, nil)
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        runAsync { await store.refresh() }
        store.remove(id: "srv-d")
        suite.expect(!store.tasks.contains(where: { $0.id == "srv-d" }),
                     "removing drops the row locally right away")
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let paths = TodoistStubURLProtocol.recorded.map { $0.method + " " + $0.url.path }
        suite.expect(paths.contains("DELETE /api/v1/tasks/srv-d"),
                     "removing deletes the task on the server")
        runAsync { await store.refresh() }
        suite.expect(!store.tasks.contains(where: { $0.id == "srv-d" }),
                     "the removed row never comes back")

        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue { _ in throw URLError(.notConnectedToInternet) }
        let (offline, _) = makeStore()
        let draft = offline.add(parsed("Never sent"))
        offline.remove(id: draft.id)
        suite.expect(offline.pendingCount == 0 && offline.tasks.isEmpty,
                     "removing a temporary id drops its queued work with no network")
        let deletes = TodoistStubURLProtocol.recorded.filter { $0.method == "DELETE" }
        suite.expect(deletes.isEmpty, "no delete goes out for a task that never synced")
    }

    /// Manual positions persist across a relaunch and survive Todoist polls.
    static func manualOrderSurvivesRelaunch(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        var listed: [[String: Any]] = []
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                let row = taskJSON(id: "srv-o\(listed.count)",
                                   content: "Task \(listed.count)")
                listed.append(row)
                return json(200, row)
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": listed, "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let directory = tempDir()
        let (store, _) = makeStore(directory: directory)
        _ = store.add(parsed("First"))
        let second = store.add(parsed("Second"))
        func shown(_ store: TodoistTaskStore) -> [TaskItem] {
            NotchTaskSupport.grouped(tasks: store.tasks, now: Date(), calendar: utc,
                                     orders: store.manualOrder).flatMap { $0.1 }
        }
        func ids(_ store: TodoistTaskStore) -> [String] { shown(store).map(\.id) }
        store.move(id: second.id, up: true)
        suite.expect(shown(store).map(\.title) == ["Second", "First"],
                     "moving up swaps with the row above")
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        suite.expect(ids(store) == ["srv-o1", "srv-o0"],
                     "the order follows the id rewrite onto the server ids")
        let revived = TodoistTaskStore(token: { "secret" }, session: stubSession(),
                                       baseURL: URL(string: "https://todoist.example/api/v1")!,
                                       defaults: isolatedDefaults(), calendar: utc,
                                       directory: directory, autoSync: false)
        suite.expect(ids(revived) == ["srv-o1", "srv-o0"],
                     "the manual order survives a relaunch and the id rewrite")
    }

    /// A saved order works on rows that still carry temporary ids.
    static func setOrderWithTempIDs(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        let (store, _) = makeStore()
        let first = store.add(parsed("First"))
        let second = store.add(parsed("Second"))
        let third = store.add(parsed("Third"))
        func titles() -> [String] {
            NotchTaskSupport.grouped(tasks: store.tasks, now: Date(), calendar: utc,
                                     orders: store.manualOrder).flatMap { $0.1 }.map(\.title)
        }
        store.setOrder([third.id, first.id, second.id])
        suite.expect(titles() == ["Third", "First", "Second"],
                     "setOrder reorders rows that have temporary ids")
        store.setOrder([second.id, third.id])
        suite.expect(titles() == ["Second", "First", "Third"],
                     "a partial list swaps only the rows given")
    }

    /// A `have <agent>` line posts the stripped title with owner labels.
    static func addCarriesOwnerLabels(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        let created = taskJSON(id: "srv-n", content: "review the API",
                               labels: ["owner:claude", "state:working"])
        TodoistStubURLProtocol.enqueue { recorded in
            switch (recorded.method, recorded.url.path) {
            case ("GET", "/api/v1/projects"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            case ("POST", "/api/v1/tasks"):
                return json(200, created)
            case ("GET", "/api/v1/tasks/filter"):
                return json(200, ["results": [], "next_cursor": NSNull()])
            default:
                return json(404, nil)
            }
        }
        let (store, _) = makeStore()
        let item = store.add(parsed("have claude review the API"))
        suite.expect(item.title == "review the API"
                     && item.labels == ["owner:claude", "state:working"],
                     "adding a have line keeps the owner labels locally")
        runAsync { await store.refresh() }
        waitUntil { store.pendingCount == 0 }
        let body = TodoistStubURLProtocol.recorded
            .filter { $0.method == "POST" && $0.url.path == "/api/v1/tasks" }
            .compactMap(\.body).compactMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }.first
        suite.expect(body?["content"] as? String == "review the API"
                     && body?["labels"] as? [String] == ["owner:claude", "state:working"],
                     "the create posts the stripped title with the owner labels")
    }

    /// The filter travels with the settings backup; the dev-only base URL
    /// and the Keychain token never do.
    static func backupKeys(_ suite: TestSuite) {
        suite.expect(TodoistClient.defaultFilter == "overdue | today | 7 days | (no date & #Inbox)",
                     "the default filter covers soon, overdue and dateless Inbox tasks")
        suite.expect(Defaults.registeredDefaults[DefaultsKey.notchTasksTodoistFilter] as? String
                     == TodoistClient.defaultFilter,
                     "the filter is a registered default with the documented value")
        suite.expect(SettingsBackupSupport.exportKeys().contains(DefaultsKey.notchTasksTodoistFilter),
                     "the filter joins the settings backup")
        suite.expect(!SettingsBackupSupport.exportKeys().contains(DefaultsKey.notchTasksTodoistBaseURL),
                     "the dev-only base URL never joins the settings backup")
        suite.expect(SettingsBackupSupport.machineStateKeys
                     .contains(DefaultsKey.notchTasksTodoistBaseURL),
                     "the dev-only base URL is pinned as machine-private state")
    }
}
