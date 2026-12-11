// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The Todoist REST API v1 surface the notch needs: list projects, list
/// tasks through a filter, create a task, close one and reopen one.
/// Field shapes were checked against the v1 OpenAPI document
/// (https://developer.todoist.com/openapi.json): list endpoints return
/// `{"results": [...], "next_cursor": ...}`, priorities run 1 (normal) to
/// 4 (urgent), and close/reopen answer 204 with no body.
struct TodoistClient {
    static let defaultBaseURL = URL(string: "https://api.todoist.com/api/v1")!

    /// The filter whose tasks the notch shows: what is overdue or due soon,
    /// plus dateless tasks waiting in the Inbox.
    static let defaultFilter = "overdue | today | 7 days | (no date & #Inbox)"

    private let session: URLSession
    private let baseURL: URL
    private let token: () -> String?

    init(session: URLSession = .shared, baseURL: URL = defaultBaseURL,
         token: @escaping () -> String?) {
        self.session = session
        self.baseURL = baseURL
        self.token = token
    }

    // MARK: - Projects

    struct Project: Equatable {
        let id: String
        let name: String
    }

    /// Every project, following `next_cursor` pages. A 200 here also serves
    /// as the token check when connecting.
    func projects() async throws(TodoistError) -> [Project] {
        var cursor: String?
        var all: [Project] = []
        repeat {
            var query = [URLQueryItem(name: "limit", value: "200")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page: ProjectPage = try await get(path: "projects", query: query)
            all += page.results
            cursor = page.nextCursor
        } while cursor != nil
        return all
    }

    private struct ProjectPage: Decodable {
        var results: [Project]
        var nextCursor: String?

        private enum CodingKeys: String, CodingKey {
            case results
            case nextCursor = "next_cursor"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            results = (try? container.decode([FailableProject].self, forKey: .results))?
                .compactMap(\.project) ?? []
            nextCursor = try? container.decodeIfPresent(String.self, forKey: .nextCursor)
        }
    }

    /// A project entry that survives unknown or missing fields: only entries
    /// with both an id and a name are kept.
    private struct FailableProject: Decodable {
        var project: Project?

        private enum CodingKeys: String, CodingKey {
            case id, name
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let id: String = decode(container, .id),
                  let name: String = decode(container, .name)
            else {
                project = nil
                return
            }
            project = Project(id: id, name: name)
        }
    }

    /// Missing keys, nulls and type mismatches all read as nil. Decoding
    /// the required shape (never the tolerant one) throws instead, so a
    /// wrong type never silently becomes a value.
    private static func decode<Keys: CodingKey, T: Decodable>(
        _ container: KeyedDecodingContainer<Keys>, _ key: Keys) -> T? {
        try? container.decode(T.self, forKey: key)
    }

    // MARK: - Tasks

    struct Due: Equatable {
        /// `YYYY-MM-DD`, always present when a due exists.
        let date: String
        /// RFC3339 timestamp, present only when a time was given.
        let datetime: String?
        let string: String?
        let isRecurring: Bool
        let timezone: String?
    }

    struct Task: Equatable {
        let id: String
        let content: String
        let projectID: String?
        let labels: [String]
        /// API scale: 1 is normal, 4 is most urgent.
        let priority: Int
        let checked: Bool
        let addedAt: String?
        let due: Due?
    }

    /// The tasks matching a Todoist filter query, following `next_cursor`
    /// pages. `query` is the `query` parameter of `GET /tasks/filter`.
    func tasks(filter: String) async throws(TodoistError) -> [Task] {
        var cursor: String?
        var all: [Task] = []
        repeat {
            var query = [URLQueryItem(name: "query", value: filter),
                         URLQueryItem(name: "limit", value: "200")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page: TaskPage = try await get(path: "tasks/filter", query: query)
            all += page.results
            cursor = page.nextCursor
        } while cursor != nil
        return all
    }

    private struct TaskPage: Decodable {
        var results: [Task]
        var nextCursor: String?

        private enum CodingKeys: String, CodingKey {
            case results
            case nextCursor = "next_cursor"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            results = (try? container.decode([FailableTask].self, forKey: .results))?
                .compactMap(\.task) ?? []
            nextCursor = try? container.decodeIfPresent(String.self, forKey: .nextCursor)
        }
    }

    /// A task entry that survives unknown fields and drops only entries
    /// without an id or content.
    private struct FailableTask: Decodable {
        var task: Task?

        private enum CodingKeys: String, CodingKey {
            case id, content, projectID = "project_id", labels, priority
            case checked, addedAt = "added_at", due
            case dueDate = "date", dueDatetime = "datetime", dueString = "string"
            case dueRecurring = "is_recurring", dueTimezone = "timezone"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let id: String = TodoistClient.decode(container, .id),
                  let content: String = TodoistClient.decode(container, .content)
            else {
                task = nil
                return
            }
            var due: Due?
            if let dueContainer = try? container.nestedContainer(keyedBy: CodingKeys.self,
                                                                forKey: .due),
               let date: String = TodoistClient.decode(dueContainer, .dueDate) {
                due = Due(
                    date: date,
                    datetime: TodoistClient.decode(dueContainer, .dueDatetime),
                    string: TodoistClient.decode(dueContainer, .dueString),
                    isRecurring: TodoistClient.decode(dueContainer, .dueRecurring) ?? false,
                    timezone: TodoistClient.decode(dueContainer, .dueTimezone))
            }
            task = Task(
                id: id,
                content: content,
                projectID: TodoistClient.decode(container, .projectID),
                labels: TodoistClient.decode(container, .labels) ?? [],
                priority: TodoistClient.decode(container, .priority) ?? 1,
                checked: TodoistClient.decode(container, .checked) ?? false,
                addedAt: TodoistClient.decode(container, .addedAt),
                due: due)
        }
    }

    // MARK: - Mutations

    struct Draft: Equatable, Codable {
        let content: String
        /// Nil means the Inbox.
        let projectID: String?
        let labels: [String]
        /// API scale: 1 is normal, 4 is most urgent.
        let priority: Int
        /// `YYYY-MM-DD`, for a date with no time.
        let dueDate: String?
        /// RFC3339 UTC, for a date with a time.
        let dueDatetime: String?
    }

    /// `POST /tasks`. Answers 200 with the created task. `requestID` goes
    /// out as `X-Request-Id`, so a retry after a lost answer is not doubled.
    func create(_ draft: Draft, requestID: String? = nil) async throws(TodoistError) -> Task {
        var body: [String: Any] = ["content": draft.content,
                                   "labels": draft.labels,
                                   "priority": draft.priority]
        if let projectID = draft.projectID { body["project_id"] = projectID }
        if let dueDate = draft.dueDate { body["due_date"] = dueDate }
        if let dueDatetime = draft.dueDatetime { body["due_datetime"] = dueDatetime }
        let data = try await send(method: "POST", path: "tasks", body: body,
                                  requestID: requestID)
        guard let decoded = try? JSONDecoder().decode(FailableTask.self, from: data),
              let task = decoded.task
        else { throw TodoistError.decoding }
        return task
    }

    /// `POST /tasks/{id}/close`. Answers 204 with no body.
    func close(id: String) async throws(TodoistError) {
        try await sendEmpty(method: "POST", path: "tasks/\(id)/close")
    }

    /// `POST /tasks/{id}/reopen`. Answers 204 with no body.
    func reopen(id: String) async throws(TodoistError) {
        try await sendEmpty(method: "POST", path: "tasks/\(id)/reopen")
    }

    /// One edit from the row menu: every field is optional except through
    /// `clearDue`, which posts `due_string` "no date" to clear the date.
    /// Only set fields travel, so untouched fields stay as they are.
    struct TaskUpdate: Equatable, Codable {
        var content: String?
        var projectID: String?
        var priority: Int?
        /// `YYYY-MM-DD`, for a date with no time.
        var dueDate: String?
        /// RFC3339 UTC, for a date with a time.
        var dueDatetime: String?
        /// Clears the date; wins over `dueDate` and `dueDatetime`.
        var clearDue: Bool = false
    }

    /// `POST /tasks/{id}` with the edited fields. Answers 200 with the
    /// updated task.
    func update(id: String, _ update: TaskUpdate) async throws(TodoistError) -> Task {
        var body: [String: Any] = [:]
        if let content = update.content { body["content"] = content }
        if let projectID = update.projectID { body["project_id"] = projectID }
        if let priority = update.priority { body["priority"] = priority }
        if update.clearDue {
            body["due_string"] = "no date"
        } else {
            if let dueDate = update.dueDate { body["due_date"] = dueDate }
            if let dueDatetime = update.dueDatetime { body["due_datetime"] = dueDatetime }
        }
        let data = try await send(method: "POST", path: "tasks/\(id)", body: body)
        guard let decoded = try? JSONDecoder().decode(FailableTask.self, from: data),
              let task = decoded.task
        else { throw TodoistError.decoding }
        return task
    }

    /// `DELETE /tasks/{id}`. Answers 204 with no body.
    func deleteTask(id: String) async throws(TodoistError) {
        try await sendEmpty(method: "DELETE", path: "tasks/\(id)")
    }

    /// `POST /tasks/{id}` with the full replacement labels. Approving
    /// swaps `state:waiting` for `state:done` this way. Answers 200 with
    /// the updated task.
    func updateLabels(id: String, labels: [String]) async throws(TodoistError) -> Task {
        let data = try await send(method: "POST", path: "tasks/\(id)",
                                  body: ["labels": labels])
        guard let decoded = try? JSONDecoder().decode(FailableTask.self, from: data),
              let task = decoded.task
        else { throw TodoistError.decoding }
        return task
    }

    /// `POST /comments` with the task and the text. The approval note
    /// lands on the task for the agent to read. Answers 200 with the
    /// created comment.
    func addComment(taskID: String, content: String,
                    requestID: String? = nil) async throws(TodoistError) {
        _ = try await send(method: "POST", path: "comments",
                           body: ["task_id": taskID, "content": content],
                           requestID: requestID)
    }

    // MARK: - Transport

    private func request(method: String, path: String, query: [URLQueryItem] = [],
                         body: [String: Any]? = nil,
                         requestID: String? = nil) throws(TodoistError) -> URLRequest {
        guard let token = token(), !token.isEmpty else { throw TodoistError.unauthorized }
        var components = URLComponents(url: baseURL.appendingPathComponent(path),
                                       resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw TodoistError.server(status: -1) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        // The token travels only in this header, never in logs or bodies.
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let requestID { request.setValue(requestID, forHTTPHeaderField: "X-Request-Id") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private func get<Page: Decodable>(path: String, query: [URLQueryItem]) async throws(TodoistError) -> Page {
        let data = try await send(method: "GET", path: path, query: query)
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
            throw TodoistError.decoding
        }
        return page
    }

    private func send(method: String, path: String, query: [URLQueryItem] = [],
                      body: [String: Any]? = nil,
                      requestID: String? = nil) async throws(TodoistError) -> Data {
        let request = try request(method: method, path: path, query: query, body: body,
                                  requestID: requestID)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            // Any transport failure reads as offline: the queue holds the
            // work and the next poll replays it.
            throw TodoistError.offline
        }
        guard let http = response as? HTTPURLResponse else { throw TodoistError.offline }
        switch http.statusCode {
        case 200..<300:
            return data
        case 401, 403:
            throw TodoistError.unauthorized
        case 429:
            throw TodoistError.rateLimited(retryAfter: http.retryAfter)
        default:
            throw TodoistError.server(status: http.statusCode)
        }
    }

    private func sendEmpty(method: String, path: String) async throws(TodoistError) {
        let request = try request(method: method, path: path)
        let (_, response): (Data, URLResponse)
        do {
            (_, response) = try await session.data(for: request)
        } catch {
            throw TodoistError.offline
        }
        guard let http = response as? HTTPURLResponse else { throw TodoistError.offline }
        switch http.statusCode {
        case 200..<300:
            return
        case 401, 403:
            throw TodoistError.unauthorized
        case 429:
            throw TodoistError.rateLimited(retryAfter: http.retryAfter)
        default:
            throw TodoistError.server(status: http.statusCode)
        }
    }
}

/// What a Todoist call can fail with. The store maps these onto its sync
/// state; nothing here ever carries the token.
enum TodoistError: Error, Equatable {
    /// A 401 or 403, or no token at all: the user must reconnect in Settings.
    case unauthorized
    /// A 429: wait out the `Retry-After` delay before trying again.
    case rateLimited(retryAfter: TimeInterval?)
    /// Any transport failure: work waits in the offline queue.
    case offline
    /// Any other status, or a response that is not HTTP at all.
    case server(status: Int)
    /// A 200 whose body does not decode.
    case decoding
}

private extension HTTPURLResponse {
    /// The `Retry-After` delay in seconds, supporting both delta-seconds and
    /// HTTP-date forms. Nil when the header is absent or unparsable.
    var retryAfter: TimeInterval? {
        guard let raw = value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        if let seconds = TimeInterval(raw) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSinceNow)
    }
}
