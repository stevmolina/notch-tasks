// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A URLProtocol stub for TodoistClient: no network, canned responses per
/// request, every request recorded for assertions.
final class TodoistStubURLProtocol: URLProtocol {
    struct Recorded {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data?
    }

    /// Ordered one-shot responses, consumed first-in first-out.
    static var queue: [(Recorded) throws -> (HTTPURLResponse, Data)] = []
    /// A persistent router that answers every request the queue does not
    /// take. Replaced on each call; the store tests route by path with one.
    static var router: ((Recorded) throws -> (HTTPURLResponse, Data))?
    static var recorded: [Recorded] = []
    static var lock = NSLock()

    static func reset() {
        lock.lock()
        queue = []
        router = nil
        recorded = []
        lock.unlock()
    }

    static func enqueue(status: Int, headers: [String: String] = [:], json: Any? = nil) {
        lock.lock()
        queue.append { _ in
            let data = json.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
            let response = HTTPURLResponse(url: URL(string: "https://api.todoist.com/api/v1/x")!,
                                          statusCode: status, httpVersion: nil,
                                          headerFields: headers)!
            return (response, data)
        }
        lock.unlock()
    }

    static func enqueue(_ handler: @escaping (Recorded) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        router = handler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// URLSession hands a custom protocol the body through the stream,
    /// not `httpBody`: read both so POST assertions see what was posted.
    static func body(of request: URLRequest) -> Data? {
        if let direct = request.httpBody { return direct }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override func startLoading() {
        let recorded = Recorded(method: request.httpMethod ?? "",
                                url: request.url!,
                                headers: (request.allHTTPHeaderFields ?? [:]),
                                body: Self.body(of: request))
        TodoistStubURLProtocol.lock.lock()
        TodoistStubURLProtocol.recorded.append(recorded)
        let handler = TodoistStubURLProtocol.queue.isEmpty
            ? TodoistStubURLProtocol.router
            : TodoistStubURLProtocol.queue.removeFirst()
        TodoistStubURLProtocol.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(recorded)
            client?.urlProtocol(self, didReceive: response,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

enum TodoistClientTests {
    static func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TodoistStubURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func client(token: String? = "secret") -> TodoistClient {
        TodoistClient(session: stubSession(),
                      baseURL: URL(string: "https://todoist.example/api/v1")!,
                      token: { token })
    }

    static func run(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        let session = stubSession()

        // The filter query travels as the `query` parameter of
        // GET /tasks/filter, with the token in the Authorization header.
        TodoistStubURLProtocol.enqueue(status: 200, json: ["results": [], "next_cursor": NSNull()])
        let probe = TodoistClient(session: session,
                                  baseURL: URL(string: "https://todoist.example/api/v1")!,
                                  token: { "secret" })
        var fetched: [TodoistClient.Task] = []
        var fetchError: Error?
        let fetchDone = DispatchSemaphore(value: 0)
        Task {
            do { fetched = try await probe.tasks(filter: "today") }
            catch { fetchError = error }
            fetchDone.signal()
        }
        fetchDone.wait()
        let first = TodoistStubURLProtocol.recorded.first
        suite.expect(fetchError == nil && fetched.isEmpty,
                     "an empty filter page decodes to no tasks")
        suite.expect(first?.method == "GET" && first?.url.path == "/api/v1/tasks/filter",
                     "tasks read through GET /tasks/filter")
        let query = URLComponents(url: first?.url ?? URL(string: "https://x")!,
                                  resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "query" })?.value
        suite.expect(query == "today", "the filter text travels as the query parameter")
        suite.expect(first?.headers["Authorization"] == "Bearer secret",
                     "the token travels in the Authorization header")

        // Paged results follow next_cursor; unknown fields are ignored.
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue(status: 200, json: [
            "results": [[
                "id": "a", "content": "First", "project_id": "p1",
                "labels": ["errands"], "priority": 4, "checked": false,
                "added_at": "2026-12-01T10:00:00Z",
                "due": ["date": "2026-12-04", "is_recurring": false,
                        "mystery_field": ["nested": true]],
                "future_unknown": 1,
            ]],
            "next_cursor": "cursor.1",
        ])
        TodoistStubURLProtocol.enqueue(status: 200, json: [
            "results": [[
                "id": "b", "content": "Second", "priority": 1,
                "checked": false,
                "due": ["date": "2026-12-04", "datetime": "2026-12-04T15:30:00Z",
                        "string": "Dec 4 3:30pm", "is_recurring": false,
                        "timezone": "America/Argentina/Buenos_Aires"],
            ]],
            "next_cursor": NSNull(),
        ])
        var paged: [TodoistClient.Task] = []
        let pagedDone = DispatchSemaphore(value: 0)
        Task {
            paged = (try? await client().tasks(filter: "today")) ?? []
            pagedDone.signal()
        }
        pagedDone.wait()
        suite.expect(paged.count == 2, "both filter pages are collected")
        suite.expect(paged.first?.due?.date == "2026-12-04"
                     && paged.first?.due?.datetime == nil
                     && paged.first?.labels == ["errands"],
                     "a date-only due decodes with its labels and no time")
        suite.expect(paged.last?.due?.datetime == "2026-12-04T15:30:00Z"
                     && paged.last?.due?.timezone == "America/Argentina/Buenos_Aires"
                     && paged.last?.priority == 1,
                     "a timed due keeps its timestamp, timezone and urgency")

        // Projects page through cursors too.
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue(status: 200, json: [
            "results": [["id": "p1", "name": "Work", "color": "red", "unknown": true]],
            "next_cursor": NSNull(),
        ])
        var projects: [TodoistClient.Project] = []
        let projectsDone = DispatchSemaphore(value: 0)
        Task {
            projects = (try? await client().projects()) ?? []
            projectsDone.signal()
        }
        projectsDone.wait()
        suite.expect(projects == [TodoistClient.Project(id: "p1", name: "Work")],
                     "projects decode with unknown fields ignored")

        // Creating a dated task posts JSON with due_date; a timed one uses
        // due_datetime; neither leaks the token into the body.
        func createJSON(_ draft: TodoistClient.Draft) -> [String: Any]? {
            TodoistStubURLProtocol.reset()
            TodoistStubURLProtocol.enqueue(status: 200, json: [
                "id": "new-1", "content": draft.content, "priority": draft.priority,
                "checked": false, "labels": [],
            ])
            let done = DispatchSemaphore(value: 0)
            Task {
                _ = try? await client().create(draft)
                done.signal()
            }
            done.wait()
            let body = TodoistStubURLProtocol.recorded.first?.body
            return body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let dated = TodoistClient.Draft(content: "Call", projectID: "p1", labels: [],
                                        priority: 4, dueDate: "2026-12-04", dueDatetime: nil)
        let datedBody = createJSON(dated)
        suite.expect(datedBody?["content"] as? String == "Call"
                     && datedBody?["project_id"] as? String == "p1"
                     && datedBody?["priority"] as? Int == 4
                     && datedBody?["due_date"] as? String == "2026-12-04"
                     && datedBody?["due_datetime"] == nil,
                     "a dated create posts content, project, priority and due_date")
        let timed = TodoistClient.Draft(content: "Call", projectID: nil, labels: [],
                                        priority: 2, dueDate: nil,
                                        dueDatetime: "2026-12-04T15:30:00Z")
        let timedBody = createJSON(timed)
        suite.expect(timedBody?["due_datetime"] as? String == "2026-12-04T15:30:00Z"
                     && timedBody?["due_date"] == nil
                     && timedBody?["project_id"] == nil,
                     "a timed create posts due_datetime and omits project and due_date")
        let plain = TodoistClient.Draft(content: "Milk", projectID: nil, labels: [],
                                        priority: 1, dueDate: nil, dueDatetime: nil)
        let plainBody = createJSON(plain)
        suite.expect(plainBody?["priority"] as? Int == 1
                     && plainBody?["due_date"] == nil && plainBody?["due_datetime"] == nil,
                     "an undated default-priority create posts priority 1 with no due keys")

        // Closing and reopening post to the task's endpoints with no body.
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue(status: 204)
        TodoistStubURLProtocol.enqueue(status: 204)
        let mutationDone = DispatchSemaphore(value: 0)
        var mutationError: Error?
        Task {
            do {
                try await client().close(id: "a")
                try await client().reopen(id: "a")
            } catch {
                mutationError = error
            }
            mutationDone.signal()
        }
        mutationDone.wait()
        let paths = TodoistStubURLProtocol.recorded.map { $0.method + " " + $0.url.path }
        suite.expect(mutationError == nil
                     && paths == ["POST /api/v1/tasks/a/close", "POST /api/v1/tasks/a/reopen"],
                     "close and reopen post to the task endpoints and accept 204")

        // Status mapping: 401/403 need a reconnect, 429 backs off with the
        // Retry-After delay, anything transport-related reads as offline.
        func failure(for status: Int, headers: [String: String] = [:],
                     transport: Error? = nil) -> TodoistError? {
            TodoistStubURLProtocol.reset()
            if let transport {
                TodoistStubURLProtocol.enqueue { _ in throw transport }
            } else {
                TodoistStubURLProtocol.enqueue(status: status, headers: headers)
            }
            var result: TodoistError?
            let done = DispatchSemaphore(value: 0)
            Task {
                do {
                    _ = try await client().projects()
                } catch let error as TodoistError {
                    result = error
                } catch {
                    result = .server(status: -2)
                }
                done.signal()
            }
            done.wait()
            return result
        }
        suite.expect(failure(for: 401) == .unauthorized
                     && failure(for: 403) == .unauthorized,
                     "401 and 403 both mean the token is rejected")
        if case .rateLimited(let delay) = failure(for: 429, headers: ["Retry-After": "120"]) {
            suite.expect(delay == 120, "429 carries the Retry-After delay")
        } else {
            suite.expect(false, "429 maps to rate limited")
        }
        suite.expect(failure(for: 0, transport: URLError(.notConnectedToInternet)) == .offline,
                     "a transport failure reads as offline")
        suite.expect(failure(for: 500) == .server(status: 500),
                     "other statuses surface their code")

        // Approving swaps the labels through POST /tasks/{id} and leaves
        // the approval note through POST /comments.
        labelsAndComments(suite)

        // Editing posts only the set fields through POST /tasks/{id};
        // clearing the date posts due_string "no date" with no due keys.
        updateAndDelete(suite)
        tokenKeychain(suite)
    }

    /// Editing posts only the set fields, then deleting one removes it.
    static func updateAndDelete(_ suite: TestSuite) {
        func post(_ update: TodoistClient.TaskUpdate) -> [String: Any]? {
            TodoistStubURLProtocol.reset()
            TodoistStubURLProtocol.enqueue(status: 200, json: [
                "id": "u-1", "content": "New", "priority": 4,
                "checked": false, "labels": [],
            ])
            let done = DispatchSemaphore(value: 0)
            Task {
                _ = try? await client().update(id: "u-1", update)
                done.signal()
            }
            done.wait()
            let body = TodoistStubURLProtocol.recorded.first?.body
            return body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let dated = post(TodoistClient.TaskUpdate(content: "New", projectID: "p1",
                                                 priority: 4, dueDate: "2026-12-04"))
        suite.expect(dated?["content"] as? String == "New"
                     && dated?["project_id"] as? String == "p1"
                     && dated?["priority"] as? Int == 4
                     && dated?["due_date"] as? String == "2026-12-04"
                     && dated?["due_datetime"] == nil && dated?["due_string"] == nil,
                     "an update posts the edited fields with no due_string")
        let timed = post(TodoistClient.TaskUpdate(dueDatetime: "2026-12-04T15:30:00Z"))
        suite.expect(timed?["due_datetime"] as? String == "2026-12-04T15:30:00Z"
                     && timed?["due_date"] == nil && timed?["content"] == nil
                     && timed?["priority"] == nil && timed?["project_id"] == nil,
                     "an update posts only the set fields")
        let cleared = post(TodoistClient.TaskUpdate(clearDue: true))
        suite.expect(cleared?["due_string"] as? String == "no date"
                     && cleared?["due_date"] == nil && cleared?["due_datetime"] == nil,
                     "clearing the date posts due_string no date with no due keys")
        let clearedDated = post(TodoistClient.TaskUpdate(dueDate: "2026-12-04", clearDue: true))
        suite.expect(clearedDated?["due_string"] as? String == "no date"
                     && clearedDated?["due_date"] == nil,
                     "clearing wins over a set due date")

        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue(status: 204)
        let deleteDone = DispatchSemaphore(value: 0)
        var deleteError: Error?
        Task {
            do {
                try await client().deleteTask(id: "u-1")
            } catch {
                deleteError = error
            }
            deleteDone.signal()
        }
        deleteDone.wait()
        let path = TodoistStubURLProtocol.recorded.map { $0.method + " " + $0.url.path }
        suite.expect(deleteError == nil && path == ["DELETE /api/v1/tasks/u-1"],
                     "deleting sends DELETE to the task and accepts 204")
    }

    /// The token lives in the Keychain under its own service.
    static func tokenKeychain(_ suite: TestSuite) {
        // Tests use a unique service name they delete afterwards.
        let service = "com.notch-tasks.todoist.tests.\(UUID().uuidString)"
        suite.expect(TodoistTokenStore.read(service: service) == nil,
                     "no token exists before the test saves one")
        suite.expect(TodoistTokenStore.save("abc123", service: service),
                     "saving a token succeeds")
        suite.expect(TodoistTokenStore.read(service: service) == "abc123",
                     "the saved token reads back")
        suite.expect(TodoistTokenStore.save("rotated", service: service)
                     && TodoistTokenStore.read(service: service) == "rotated",
                     "saving again rotates the token")
        suite.expect(TodoistTokenStore.delete(service: service)
                     && TodoistTokenStore.read(service: service) == nil,
                     "deleting removes the token and reads back nil")
    }

    static func labelsAndComments(_ suite: TestSuite) {
        TodoistStubURLProtocol.reset()
        TodoistStubURLProtocol.enqueue(status: 200, json: [
            "id": "w-1", "content": "Review", "priority": 4,
            "checked": false, "labels": ["owner:claude", "state:done"],
        ])
        TodoistStubURLProtocol.enqueue(status: 200, json: ["id": "c-1"])
        var updated: TodoistClient.Task?
        let done = DispatchSemaphore(value: 0)
        Task {
            do {
                updated = try await client().updateLabels(id: "w-1",
                                                          labels: ["owner:claude", "state:done"])
                try await client().addComment(taskID: "w-1",
                                              content: TodoistTaskStore.approvalComment)
            } catch {}
            done.signal()
        }
        done.wait()
        let recorded = TodoistStubURLProtocol.recorded
        suite.expect(recorded.map { $0.method + " " + $0.url.path }
                     == ["POST /api/v1/tasks/w-1", "POST /api/v1/comments"],
                     "approving posts the labels and then the comment")
        let labelBody = recorded.first.flatMap {
            try? JSONSerialization.jsonObject(with: $0.body ?? Data()) as? [String: Any]
        }
        suite.expect(labelBody?["labels"] as? [String] == ["owner:claude", "state:done"],
                     "the label update posts the full replacement labels")
        let commentBody = recorded.dropFirst().first.flatMap {
            try? JSONSerialization.jsonObject(with: $0.body ?? Data()) as? [String: Any]
        }
        suite.expect(commentBody?["task_id"] as? String == "w-1"
                     && (commentBody?["content"] as? String)?.isEmpty == false,
                     "the comment posts the task id and the approval text")
        suite.expect(updated?.labels == ["owner:claude", "state:done"],
                     "the label update decodes the updated task")
        suite.expect(TodoistStubURLProtocol.recorded.first?.headers["Authorization"] == "Bearer secret",
                     "the token still travels in the header")
    }
}
