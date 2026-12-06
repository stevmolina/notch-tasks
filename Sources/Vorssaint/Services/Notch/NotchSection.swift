// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation
import SwiftUI

/// A notch section: one page in the open island, and optionally a claim on
/// the closed island, a settings row, and a hook that runs when it opens.
///
/// Adding a section means writing one type that conforms here and
/// registering it with ``NotchSectionRegistry``. The 16 long-standing
/// modules stay on ``NotchModule`` with their existing code paths; only
/// ``NotchModule/tasks`` and ``NotchModule/scratchpad`` resolve through the
/// registry, so a new section never needs another dozen switch statements.
///
/// The view closures default to empty so the descriptors stay constructible
/// in the unit tests, which never see the real views. The app replaces them
/// with real views in `NotchBuiltinSections.register()`, before any island
/// UI appears.
protocol NotchSection {
    /// Which module this section backs. Every module keeps its enum case.
    var module: NotchModule { get }
    /// The mark beside the section title. Defaults to the module's symbol.
    var symbol: String { get }
    /// The page title, in the given language.
    func title(_ language: AppLanguage) -> String
    /// Whether the section's page is reachable with these preferences.
    func isEnabled(defaults: UserDefaults) -> Bool
    /// The closed-island activity this section claims, if any. Only one
    /// section claims each activity; a section with no live reading claims
    /// none. Tasks claims `.tasks` only while something waits on Steven (see
    /// `hasTaskActivity`); the scratchpad claims nothing.
    var compactActivity: NotchCompactActivity? { get }
    /// Where the claimed activity sits in the closed-island order. Higher
    /// runs later: timer 0, watch 1, downloads 2, agents 3, calendar 4,
    /// music 5, tasks 6, keepAwake 7. Unregistered activities keep these
    /// legacy ranks, so the order only changes when a registered section
    /// says otherwise.
    var compactPriority: Int { get }
    /// The open-island page. Never empty once the app wires the section.
    var pageView: (CGSize) -> AnyView { get }
    /// The floating capsule's strip, or nil when the section draws none.
    /// The geometry is the mirror's when the island shows on every display.
    var capsuleStrip: ((CGSize, NotchGeometry?) -> AnyView)? { get }
    /// The hanging island's strip, or nil when the section draws none.
    var hangingStrip: ((NotchGeometry) -> AnyView)? { get }
    /// The settings row for this section, or nil when it has none.
    var settingsControls: (() -> AnyView)? { get }
    /// Runs when the island opens this section's page. Most sections need
    /// nothing; it exists so a future section can prepare like the launcher
    /// does without touching `NotchService.open`.
    func onOpen()
}

extension NotchSection {
    var symbol: String { module.symbol }
    var compactActivity: NotchCompactActivity? { nil }
    var compactPriority: Int { 0 }
    var capsuleStrip: ((CGSize, NotchGeometry?) -> AnyView)? { nil }
    var hangingStrip: ((NotchGeometry) -> AnyView)? { nil }
    var settingsControls: (() -> AnyView)? { nil }
    func onOpen() {}
}

/// The Tasks page and its closed-island claim, without the views: the app
/// installs those at launch, and the tests use the descriptor as is or with
/// their own fakes.
struct TasksSection: NotchSection {
    let module: NotchModule = .tasks
    var pageView: (CGSize) -> AnyView = { _ in AnyView(EmptyView()) }
    var capsuleStrip: ((CGSize, NotchGeometry?) -> AnyView)?
    var hangingStrip: ((NotchGeometry) -> AnyView)?
    var settingsControls: (() -> AnyView)?
    var compactActivity: NotchCompactActivity? { .tasks }
    /// After music, before keepAwake: music and agents keep the closed
    /// island, and the task count shows only when it is free.
    var compactPriority: Int { 6 }

    func title(_ language: AppLanguage) -> String {
        FeatureStrings.notchTasks(language).title
    }

    func isEnabled(defaults: UserDefaults) -> Bool {
        AppFeature.notchTasks.isAvailable(in: defaults)
    }
}

/// The scratchpad page. It claims no closed-island activity.
struct ScratchpadSection: NotchSection {
    let module: NotchModule = .scratchpad
    var pageView: (CGSize) -> AnyView = { _ in AnyView(EmptyView()) }
    var capsuleStrip: ((CGSize, NotchGeometry?) -> AnyView)?
    var hangingStrip: ((NotchGeometry) -> AnyView)?
    var settingsControls: (() -> AnyView)?

    func title(_ language: AppLanguage) -> String {
        FeatureStrings.scratchpad(language).pageTitle
    }

    func isEnabled(defaults: UserDefaults) -> Bool {
        AppFeature.scratchpad.isAvailable(in: defaults)
    }
}

/// The sections the island resolves through the registry: tasks and the
/// scratchpad in production, whatever a test registers otherwise.
/// Registration happens once at launch; reads are locked so a background
/// sync never races the island.
final class NotchSectionRegistry {
    static let shared = NotchSectionRegistry()

    private let lock = NSLock()
    private var sections: [NotchModule: any NotchSection]

    init(sections: [any NotchSection] = []) {
        var stored: [NotchModule: any NotchSection] = [:]
        for section in sections { stored[section.module] = section }
        self.sections = stored
    }

    func register(_ section: any NotchSection) {
        lock.withLock { sections[section.module] = section }
    }

    func section(for module: NotchModule) -> (any NotchSection)? {
        lock.withLock { sections[module] }
    }

    /// Every registered module, for lookup tests.
    var registeredModules: [NotchModule] {
        lock.withLock { Array(sections.keys) }
    }

    /// Nil while the module has no registered section, so callers keep
    /// their legacy path until the app wires the section.
    func isEnabled(_ module: NotchModule, defaults: UserDefaults) -> Bool? {
        section(for: module)?.isEnabled(defaults: defaults)
    }

    func onOpen(_ module: NotchModule) {
        section(for: module)?.onOpen()
    }

    func page(for module: NotchModule, size: CGSize) -> AnyView? {
        section(for: module).map { $0.pageView(size) }
    }

    func capsuleStrip(for module: NotchModule, size: CGSize, geometry: NotchGeometry?) -> AnyView? {
        section(for: module)?.capsuleStrip?(size, geometry)
    }

    func hangingStrip(for module: NotchModule, geometry: NotchGeometry) -> AnyView? {
        section(for: module)?.hangingStrip?(geometry)
    }

    func settingsControls(for module: NotchModule) -> AnyView? {
        section(for: module)?.settingsControls?()
    }

    /// The closed-island activity the module's section claims, if any.
    func activity(for module: NotchModule) -> NotchCompactActivity? {
        section(for: module)?.compactActivity
    }

    /// The closed-island order, with registered sections slotted by their
    /// priority. Ties keep their incoming order, so an empty registry and a
    /// registry holding the built-ins both reproduce the legacy order.
    func orderedActivities(_ activities: [NotchCompactActivity]) -> [NotchCompactActivity] {
        activities.enumerated().sorted { lhs, rhs in
            let left = rank(of: lhs.element), right = rank(of: rhs.element)
            if left != right { return left < right }
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }

    private func rank(of activity: NotchCompactActivity) -> Int {
        if let section = section(for: activity.module), section.compactActivity == activity {
            return section.compactPriority
        }
        return Self.legacyRank(of: activity)
    }

    private static func legacyRank(of activity: NotchCompactActivity) -> Int {
        switch activity {
        case .timer: return 0
        case .watch: return 1
        case .downloads: return 2
        case .agents: return 3
        case .calendar: return 4
        case .music: return 5
        case .tasks: return 6
        case .keepAwake: return 7
        }
    }
}
