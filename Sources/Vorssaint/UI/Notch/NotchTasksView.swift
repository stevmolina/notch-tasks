// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The Tasks page: one line in, Return to keep it, a circle to finish it.
/// While typing, the tokens the parser takes become chips beside the plain
/// title; below, the open tasks wait under their day. Nothing else to click.
struct NotchTasksView: View {
    let size: CGSize
    @ObservedObject private var store = LocalTaskStore.shared
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.notchSettingsPreview) private var preview
    @State private var line = ""
    @State private var field = NotchTaskField.Handle()
    @StateObject private var completing = CompletingTasks()
    private var text: NotchTasksStrings { FeatureStrings.notchTasks(l10n.language) }

    /// Tasks tapped done but not yet gone: they read as done until the row fades.
    private final class CompletingTasks: ObservableObject {
        @Published var ids: Set<String> = []
    }

    private var calendar: Calendar { .current }
    private var locale: Locale { l10n.language.formattingLocale() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NotchTaskField(text: $line, placeholder: text.addPlaceholder, handle: field,
                           onSubmit: add, onEscape: { line = "" })
                .frame(height: 24)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                previewRow
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                list(now: context.date)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            guard !preview else { return }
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
            Spacer(minLength: 0)
        }
        .accessibilityHidden(true)
    }

    private func chipTint(_ kind: TaskTokenKind) -> Color {
        switch kind {
        case .date: return .orange
        case .project: return .purple
        case .priority: return .red
        }
    }

    private func add() {
        let parsed = TaskLineParser.parse(line, now: Date(), calendar: calendar)
        guard !parsed.title.isEmpty else { return }
        store.add(parsed)
        line = ""
        DispatchQueue.main.async { field.focus() }
    }

    @ViewBuilder
    private func list(now: Date) -> some View {
        let groups = NotchTaskSupport.grouped(tasks: shownTasks, now: now, calendar: calendar)
        if groups.isEmpty {
            NotchEmptyView(symbol: NotchModule.tasks.symbol, message: text.empty)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(groups, id: \.0) { group, items in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(header(group)).font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                            .textCase(.uppercase)
                        ForEach(items) { task in
                            row(task, now: now)
                        }
                    }
                }
            }
        }
    }

    /// Open tasks, with the ones tapped done shown as done until they leave.
    private var shownTasks: [TaskItem] {
        store.tasks.map { task in
            guard completing.ids.contains(task.id) else { return task }
            var copy = task
            copy.completedAt = nil
            return copy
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

    private func row(_ task: TaskItem, now _: Date) -> some View {
        let done = completing.ids.contains(task.id)
        return HStack(alignment: .top, spacing: 8) {
            Button { toggle(task) } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(done ? .green : .white.opacity(0.5))
                    .padding(.top, 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(done ? 0.55 : 0.9))
                    .strikethrough(done)
                    .lineLimit(2)
                if let detail = detail(task) {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .opacity(done ? 0 : 1)
        .animation(.easeOut(duration: 1.0).delay(0.5), value: done)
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
            store.delete(id: task.id)
        }
    }

    private func detail(_ task: TaskItem) -> String? {
        var parts: [String] = []
        if let due = task.due {
            var word: String
            if calendar.isDateInToday(due) { word = text.today }
            else if calendar.isDateInTomorrow(due) { word = text.tomorrow }
            else {
                word = due.formatted(Date.FormatStyle.dateTime.weekday(.abbreviated).locale(locale))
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

/// The section's switch in Settings: one toggle and what the page does.
/// A plain Toggle keeps its title out of Settings search, like Watch.
struct NotchTasksSettingsControls: View {
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.notchTasksEnabled) private var enabled = true
    private var text: NotchTasksStrings { FeatureStrings.notchTasks(l10n.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(text.title, isOn: $enabled)
                .disabled(!AppFeature.notchTasks.isAvailable)
            Text(text.description).font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: enabled) { NotchService.shared.syncWithPreferences() }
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

    final class Handle {
        weak var field: NSTextField?
        func focus() {
            guard let field, let window = field.window, window.isKeyWindow else { return }
            window.makeFirstResponder(field)
        }
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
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

    func updateNSView(_ field: NSTextField, context _: Context) {
        handle.field = field
        if field.stringValue != text {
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
    @ObservedObject private var store = LocalTaskStore.shared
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

    private func count(now: Date) -> Int {
        NotchTaskSupport.dueCount(tasks: store.tasks, now: now, calendar: .current)
    }
}

