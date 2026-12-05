// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The agents Steven works with, as Todoist labels. A task carries
/// `owner:<agent>` (claude, codex, muse, cursor, grok, or any name) and
/// `state:<state>` where the state is working, waiting (waiting on
/// Steven) or done. Colon labels work in Todoist v1 and in its filters
/// (`@owner:claude`). Pure over the labels given, so the island and the
/// tests share it.
enum TaskAgentLabels {
    /// The agents the input line recognizes after `have` or `ask`. Any
    /// other name still round-trips through labels once it is on a task.
    static let knownAgents = ["claude", "codex", "muse", "cursor", "grok"]

    enum State: String {
        case working
        case waiting
        case done
    }

    /// What `owner:<name>` says, matching the prefix case-insensitively.
    /// The name keeps its own case; compare lowercased.
    static func owner(labels: [String]) -> String? {
        labels.first(where: { $0.lowercased().hasPrefix("owner:") })
            .map { String($0.dropFirst("owner:".count)) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    /// What `state:<state>` says, or nil for anything unrecognized.
    static func state(labels: [String]) -> State? {
        guard let raw = labels.first(where: { $0.lowercased().hasPrefix("state:") })
            .map({ String($0.dropFirst("state:".count)).lowercased() })
        else { return nil }
        return State(rawValue: raw)
    }

    /// The labels for a task handed to an agent: who owns it and that it
    /// is theirs to work on.
    static func workingLabels(owner: String) -> [String] {
        ["owner:\(owner.lowercased())", "state:working"]
    }

    /// Swaps the `state:` label for a new one, keeping every other label.
    /// A task with no `state:` label gains one.
    static func replacingState(in labels: [String], with state: State) -> [String] {
        var replaced = false
        let updated = labels.map { label -> String in
            guard !replaced, label.lowercased().hasPrefix("state:") else { return label }
            replaced = true
            return "state:\(state.rawValue)"
        }
        return replaced ? updated : updated + ["state:\(state.rawValue)"]
    }
}

extension TaskItem {
    /// Who owns this task, from its `owner:` label, if anyone.
    var owner: String? { TaskAgentLabels.owner(labels: labels) }

    /// Where the task stands, from its `state:` label, if recognized.
    var agentState: TaskAgentLabels.State? { TaskAgentLabels.state(labels: labels) }

    /// Waiting on Steven: an owned task whose state is waiting.
    var isWaitingOnUser: Bool { owner != nil && agentState == .waiting }

    /// An agent's own business: owned and still working, hidden from the
    /// main list and from the closed island.
    var isAgentWorking: Bool { owner != nil && agentState == .working }
}
