import AppKit
import AnahtarKeymap

// Main-window keyboard router: resolves strokes through the keymap and runs the action for the focused pane.
extension AppModel {
    /// Folder rows in sidebar order, "All Items" first.
    var groupSelections: [GroupSelection] {
        [.allEntries] + groups.compactMap { group in
            let path = normalizeGroupPath(group.path)
            return path.isEmpty ? nil : .group(path)
        }
    }

    /// Returns true when the event was consumed.
    func handleMainWindowKey(_ event: NSEvent, window: NSWindow) -> Bool {
        guard unlocked, window.attachedSheet == nil else {
            keyMatcher.reset()
            return false
        }
        // A text field being edited means search, even when it got focus by a click.
        if window.firstResponder is NSTextView, focus != .search {
            focus = .search
        }
        let stroke = KeyStroke(keyCode: event.keyCode, modifiers: Self.keyModifiers(event.modifierFlags))
        if Keymap.isEscape(stroke) {
            keyMatcher.reset()
            guard focus == .search else { return false }
            leaveSearch(window: window, selectFirst: false)
            return true
        }
        let context = focus == .detail ? .items : focus
        switch keyMatcher.handle(stroke, in: context, keymap: keymap, now: ProcessInfo.processInfo.systemUptime) {
        case .pending:
            return true
        case .none:
            return false
        case .action(let action):
            run(action, in: context, window: window)
            return true
        }
    }

    private func run(_ action: KeyAction, in context: KeyContext, window: NSWindow) {
        switch action {
        case .moveDown: context == .groups ? moveGroupCursor(by: 1) : selectAdjacentEntry(delta: 1)
        case .moveUp: context == .groups ? moveGroupCursor(by: -1) : selectAdjacentEntry(delta: -1)
        case .moveFirst:
            if context == .groups { selectedGroupSelection = .allEntries } else { selectedEntryID = filteredEntries.first?.id }
        case .moveLast:
            if context == .groups { selectedGroupSelection = groupSelections.last ?? .allEntries } else { selectedEntryID = filteredEntries.last?.id }
        case .focusGroups: focus = .groups
        case .focusItems: focusItems()
        case .copyPassword: copyPassword()
        case .copyUsername: copyUsername()
        case .openDetail: openSelectedEntryDetail()
        case .editItem: prepareEditEntry()
        case .trashItem: deleteSelectedEntry()
        case .copyCode: copyTotp()
        case .copyURL: copyURL()
        case .newItem: prepareAddEntry()
        case .focusSearch: focus = .search
        case .searchToItems: leaveSearch(window: window, selectFirst: true)
        case .detailCopyRow, .detailToggleReveal: break
        }
    }

    private func moveGroupCursor(by delta: Int) {
        let rows = groupSelections
        let current = rows.firstIndex(of: selectedGroupSelection) ?? 0
        let next = min(max(current + delta, 0), rows.count - 1)
        selectedGroupSelection = rows[next]
    }

    private func focusItems() {
        focus = .items
        if selectedEntryID == nil {
            selectedEntryID = filteredEntries.first?.id
        }
    }

    /// Enter / ↓ in search jumps to the first result; with no results the cursor stays in search (N15).
    private func leaveSearch(window: NSWindow, selectFirst: Bool) {
        if selectFirst {
            guard let first = filteredEntries.first else { return }
            selectedEntryID = first.id
        } else if selectedEntryID == nil {
            // Typing cleared the cursor; land on the first result so item keys work right away.
            selectedEntryID = filteredEntries.first?.id
        }
        focus = .items
        window.makeFirstResponder(nil)
    }

    static func keyModifiers(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var result: KeyModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        return result
    }
}
