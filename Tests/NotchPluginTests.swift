// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation
import SwiftUI

/// The plugin seam: lookup, enable checks, the closed-island order, and the
/// open hook, all through isolated registries. The shared registry stays
/// empty here (the app wires its views at launch), so these tests never
/// disturb the other suites running in this binary.
enum NotchPluginTests {
    /// A stand-in section. It reuses a built-in module because the enum
    /// keeps its 17 cases; it only ever lives in an isolated registry.
    private struct FakeSection: NotchSection {
        var module: NotchModule = .music
        var claimed: NotchCompactActivity?
        var priority: Int = 0
        var enabled = true
        var onOpenBox: OpenBox? = nil

        var compactActivity: NotchCompactActivity? { claimed }
        var compactPriority: Int { priority }
        var pageView: (CGSize) -> AnyView = { _ in AnyView(EmptyView()) }
        var capsuleStrip: ((CGSize, NotchGeometry?) -> AnyView)?
        var hangingStrip: ((NotchGeometry) -> AnyView)?
        var settingsControls: (() -> AnyView)?

        func title(_ language: AppLanguage) -> String { "Fake \(module.rawValue)" }
        func isEnabled(defaults: UserDefaults) -> Bool { enabled }
        func onOpen() { onOpenBox?.opened.append(module) }
    }

    private final class OpenBox {
        var opened: [NotchModule] = []
    }

    static func run(_ suite: TestSuite) {
        lookupContracts(suite)
        enableContracts(suite)
        orderContracts(suite)
        fakeContracts(suite)
        hookContracts(suite)
    }

    private static func lookupContracts(_ suite: TestSuite) {
        let registry = NotchSectionRegistry(sections: [TasksSection(), ScratchpadSection()])
        suite.expect(registry.section(for: .tasks)?.module == .tasks,
                     "tasks resolves through the registry")
        suite.expect(registry.section(for: .scratchpad)?.module == .scratchpad,
                     "the scratchpad resolves through the registry")
        suite.expect(registry.section(for: .music) == nil,
                     "unregistered modules resolve to nothing")
        suite.expect(Set(registry.registeredModules) == [.tasks, .scratchpad],
                     "only the registered sections show up in lookup")
        suite.expect(TasksSection().symbol == NotchModule.tasks.symbol
                     && ScratchpadSection().symbol == NotchModule.scratchpad.symbol,
                     "built-in sections keep the modules' symbols")
        for language in AppLanguage.allCases {
            suite.expect(TasksSection().title(language) == FeatureStrings.notchTasks(language).title,
                         "tasks keeps its title in \(language.rawValue)")
            suite.expect(ScratchpadSection().title(language) == FeatureStrings.scratchpad(language).pageTitle,
                         "the scratchpad keeps its title in \(language.rawValue)")
        }
    }

    private static func enableContracts(_ suite: TestSuite) {
        let domain = "com.vorssaint.tests.notch-plugins"
        let defaults = UserDefaults(suiteName: domain)!
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }
        let registry = NotchSectionRegistry(sections: [TasksSection(), ScratchpadSection()])
        for feature in AppFeature.allCases { defaults.set(false, forKey: feature.availabilityKey) }
        suite.expect(registry.isEnabled(.tasks, defaults: defaults) == false
                     && registry.isEnabled(.scratchpad, defaults: defaults) == false,
                     "sections stay disabled while their features are off")
        defaults.set(true, forKey: AppFeature.notchTasks.availabilityKey)
        defaults.set(true, forKey: AppFeature.scratchpad.availabilityKey)
        suite.expect(registry.isEnabled(.tasks, defaults: defaults) == true
                     && registry.isEnabled(.scratchpad, defaults: defaults) == true,
                     "sections enable with their features")
        suite.expect(registry.isEnabled(.music, defaults: defaults) == nil,
                     "unregistered modules report no enable check")
    }

    private static func orderContracts(_ suite: TestSuite) {
        let legacy: [NotchCompactActivity] = [.timer, .watch, .downloads, .agents,
                                              .calendar, .music, .tasks, .keepAwake]
        let full = NotchSupport.compactActivities(timer: true, watch: true, tasks: true, downloads: true,
                                                  agents: true, calendar: true, music: true, keepAwake: true)
        suite.expect(full == legacy, "the closed-island order is unchanged")
        let registry = NotchSectionRegistry(sections: [TasksSection(), ScratchpadSection()])
        suite.expect(registry.orderedActivities(full) == legacy,
                     "built-in sections keep the legacy order")
        suite.expect(registry.orderedActivities([.tasks, .timer, .music]) == [.timer, .music, .tasks],
                     "subsets keep their relative order")
        let reprioritized = NotchSectionRegistry(sections: [FakeSection(module: .tasks, claimed: .tasks, priority: -1)])
        suite.expect(reprioritized.orderedActivities(full).first == .tasks,
                     "a section's priority moves only its own activity")
    }

    private static func fakeContracts(_ suite: TestSuite) {
        let box = OpenBox()
        var fake = FakeSection()
        fake.onOpenBox = box
        fake.capsuleStrip = { _, _ in AnyView(EmptyView()) }
        fake.settingsControls = { AnyView(EmptyView()) }
        let registry = NotchSectionRegistry()
        registry.register(fake)
        suite.expect(registry.section(for: .music)?.title(.enUS) == "Fake music",
                     "a fake section shows up in lookup")
        let probe = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 944),
                                    safeAreaTop: 0, cameraWidth: 0)
        suite.expect(registry.page(for: .music, size: CGSize(width: 100, height: 40)) != nil
                     && registry.capsuleStrip(for: .music, size: CGSize(width: 100, height: 40), geometry: nil) != nil
                     && registry.hangingStrip(for: .music, geometry: probe) == nil
                     && registry.settingsControls(for: .music) != nil,
                     "a fake section resolves exactly the views it declares")
        suite.expect(registry.page(for: .timer, size: CGSize(width: 100, height: 40)) == nil,
                     "undeclared views stay missing")
        let legacy: [NotchCompactActivity] = [.timer, .watch, .downloads, .agents,
                                              .calendar, .music, .tasks, .keepAwake]
        suite.expect(registry.orderedActivities(legacy) == legacy,
                     "a fake claiming no activity leaves the order alone")
        suite.expect(NotchSectionRegistry.shared.section(for: .music) == nil,
                     "an isolated fake never leaks into the shared registry")
    }

    private static func hookContracts(_ suite: TestSuite) {
        let box = OpenBox()
        var fake = FakeSection()
        fake.onOpenBox = box
        let registry = NotchSectionRegistry(sections: [fake, TasksSection()])
        registry.onOpen(.music)
        registry.onOpen(.timer)
        suite.expect(box.opened == [.music], "the open hook fires for the registered module only")
        suite.expect(registry.activity(for: .tasks) == .tasks
                     && registry.activity(for: .scratchpad) == nil,
                     "tasks claims the island, the scratchpad claims nothing")
    }
}
