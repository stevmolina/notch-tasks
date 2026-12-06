// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Installs the built-in sections' real views into the registry. The
/// descriptors live in `NotchSection.swift` without view references so the
/// tests can use them; this file runs in the app only and captures the
/// shared island service the call sites passed before.
enum NotchBuiltinSections {
    static func register() {
        var tasks = TasksSection()
        tasks.pageView = { size in AnyView(NotchTasksView(size: size)) }
        tasks.capsuleStrip = { size, geometry in
            AnyView(NotchCapsuleTasksStrip(service: .shared, size: size, displayGeometry: geometry))
        }
        tasks.hangingStrip = { geometry in
            AnyView(NotchTasksStrip(service: .shared, displayGeometry: geometry))
        }
        tasks.settingsControls = {
            AnyView(NotchTasksSettingsControls().toggleStyle(TrailingSwitchToggleStyle()))
        }
        NotchSectionRegistry.shared.register(tasks)

        var scratchpad = ScratchpadSection()
        scratchpad.pageView = { _ in AnyView(NotchScratchpadView(service: .shared)) }
        scratchpad.settingsControls = { AnyView(ScratchpadSettingsControls()) }
        NotchSectionRegistry.shared.register(scratchpad)
    }
}
