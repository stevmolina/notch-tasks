// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

/// Who owns the notch task list: the Todoist store when a token lives in
/// the Keychain, the local store otherwise. The view, the closed strip and
/// the settings controls all read through here, so connecting or
/// disconnecting switches the list without a relaunch. Polls the Todoist
/// store every 30 seconds while the Tasks section is on.
final class NotchTasksModel: ObservableObject {
    static let shared = NotchTasksModel()

    @Published private(set) var store: any TaskStore
    @Published private(set) var tokenPresent: Bool

    let local: LocalTaskStore
    private(set) var todoist: TodoistTaskStore?

    private let defaults: UserDefaults
    private let tokenService: String
    private let session: URLSession
    private let directory: URL?
    private var forwarding: AnyCancellable?
    private var pollTimer: Timer?

    init(local: LocalTaskStore? = nil,
         defaults: UserDefaults = .standard,
         tokenService: String = TodoistTokenStore.service,
         session: URLSession = .shared,
         directory: URL?? = nil) {
        let local = local ?? LocalTaskStore.shared
        self.local = local
        self.defaults = defaults
        self.tokenService = tokenService
        self.session = session
        // A double-optional so tests can pass an explicit nil directory
        // (in-memory) while the app keeps the default container.
        self.directory = directory ?? TodoistTaskStore.defaultDirectory()
        let present = TodoistTokenStore.read(service: tokenService) != nil
        self.tokenPresent = present
        if present {
            let todoist = TodoistTaskStore(token: { TodoistTokenStore.read(service: tokenService) },
                                           session: session,
                                           baseURL: TodoistBaseURLOverride.resolved(in: defaults),
                                           defaults: defaults, directory: self.directory)
            self.todoist = todoist
            self.store = todoist
        } else {
            self.store = local
        }
        forwardStore()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    deinit {
        pollTimer?.invalidate()
    }

    /// The Todoist sync state, or nil while the local store is active.
    var syncState: TodoistTaskStore.SyncState? {
        (store as? TodoistTaskStore)?.syncState
    }

    enum ConnectError: Error, Equatable {
        case invalid
        case offline
        case failed
    }

    /// Validates the token against Todoist, stores it, moves this Mac's open
    /// local tasks into Todoist once, clears the local file, and switches
    /// the list over. Throws without storing anything when validation fails.
    func connect(token: String) async throws(ConnectError) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let validator = TodoistClient(session: session,
                                      baseURL: baseURL(),
                                      token: { trimmed })
        do {
            _ = try await validator.projects()
        } catch {
            switch error {
            case TodoistError.unauthorized: throw ConnectError.invalid
            case TodoistError.offline: throw ConnectError.offline
            case TodoistError.rateLimited, TodoistError.server, TodoistError.decoding:
                throw ConnectError.failed
            }
        }
        guard TodoistTokenStore.save(trimmed, service: tokenService) else {
            throw ConnectError.failed
        }
        onMain {
            self.tokenPresent = true
            self.activateTodoist()
        }
        await todoist?.refresh()
        onMain { self.migrateLocalTasks() }
        await todoist?.refresh()
    }

    func disconnect() {
        TodoistTokenStore.delete(service: tokenService)
        // The queue and cache belong to this account: clear them, so a later
        // connect (maybe another account) never replays them. Tasks that never
        // reached Todoist go back to the local list instead of vanishing.
        let unsent = todoist?.resetForDisconnect() ?? []
        local.restore(unsent)
        onMain {
            self.tokenPresent = false
            self.todoist = nil
            self.store = self.local
            self.forwardStore()
        }
    }

    /// Published state must fire on the main thread; network callbacks and
    /// tests reach the model from background queues.
    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.sync(execute: work)
        }
    }

    /// An immediate refresh when the island opens on Tasks.
    func openedTasks() {
        guard store is TodoistTaskStore else { return }
        Task { await self.todoist?.refresh() }
    }

    /// The 30-second poll: only while the section is enabled and Todoist is
    /// the active store.
    func poll() {
        guard tokenPresent, store is TodoistTaskStore,
              NotchTaskSupport.isEnabled(in: defaults)
        else { return }
        Task { await self.todoist?.refresh() }
    }

    private func activateTodoist() {
        let todoist = TodoistTaskStore(token: { TodoistTokenStore.read(service: self.tokenService) },
                                       session: session,
                                       baseURL: baseURL(),
                                       defaults: defaults, directory: directory)
        self.todoist = todoist
        store = todoist
        forwardStore()
    }

    /// Pushes this Mac's open local tasks into Todoist once, then clears
    /// the local file so no task lives in two places.
    private func migrateLocalTasks() {
        guard let todoist else { return }
        let open = local.tasks.filter { !$0.isCompleted }
        guard !open.isEmpty else { return }
        for item in open {
            todoist.importExisting(item)
        }
        local.removeAll()
    }

    private func baseURL() -> URL {
        TodoistBaseURLOverride.resolved(in: defaults) ?? TodoistClient.defaultBaseURL
    }

    private func forwardStore() {
        if let todoist = store as? TodoistTaskStore {
            forwarding = todoist.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        } else if let local = store as? LocalTaskStore {
            forwarding = local.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        } else {
            forwarding = nil
        }
    }
}

/// The dev-only base-URL override for the local mock server. Release builds
/// ignore the key entirely, and it is never part of the settings backup.
enum TodoistBaseURLOverride {
    static func resolved(in defaults: UserDefaults) -> URL? {
        #if VORSSAINT_DEVELOPMENT
        guard let raw = defaults.string(forKey: DefaultsKey.notchTasksTodoistBaseURL),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: raw)
        else { return nil }
        return url
        #else
        return nil
        #endif
    }
}
