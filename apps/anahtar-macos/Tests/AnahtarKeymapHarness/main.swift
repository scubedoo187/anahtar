import Carbon.HIToolbox
import Foundation
import AnahtarKeymap

@main
struct AnahtarKeymapHarness {
    static func main() {
        do {
            try testDefaultsAreValidAndConflictFree()
            try testArrowsAndHJKLBothMove()
            try testContextsGateActions()
            try testSequencesAndTimeout()
            try testConflictsAndReservedKeys()
            try testSearchBindingsNeverSwallowTyping()
            try testPreferencesRoundTripAndFallback()
            try testKeypadEnterIsReturn()
            print("Keymap harness: 8 passed")
        } catch {
            fputs("Keymap harness failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func key(_ code: Int, _ modifiers: KeyModifiers = []) -> KeyStroke {
        KeyStroke(keyCode: UInt16(code), modifiers: modifiers)
    }

    private static func match(_ stroke: KeyStroke, _ context: KeyContext, _ keymap: Keymap = .default) -> KeyMatch {
        var matcher = KeySequenceMatcher()
        return matcher.handle(stroke, in: context, keymap: keymap, now: 0)
    }

    private static func testDefaultsAreValidAndConflictFree() throws {
        var rebuilt = Keymap.default
        for action in KeyAction.allCases {
            rebuilt = try rebuilt.assigning(Keymap.default.binding(for: action), to: action)
        }
        try expect(rebuilt == .default, "re-assigning every default must succeed unchanged")
        try expect(Keymap.default.binding(for: .trashItem).displayName == "D D", "dd display")
        try expect(Keymap.default.binding(for: .copyUsername).displayName == "⌃↩", "ctrl+return display")
    }

    private static func testArrowsAndHJKLBothMove() throws {
        for context in [KeyContext.groups, .items, .detail] {
            try expect(match(key(kVK_ANSI_J), context) == .action(.moveDown), "j moves down in \(context)")
            try expect(match(key(kVK_DownArrow), context) == .action(.moveDown), "↓ moves down in \(context)")
            try expect(match(key(kVK_ANSI_K), context) == .action(.moveUp), "k moves up in \(context)")
            try expect(match(key(kVK_UpArrow), context) == .action(.moveUp), "↑ moves up in \(context)")
        }
        try expect(match(key(kVK_ANSI_H), .items) == .action(.focusGroups), "h → groups")
        try expect(match(key(kVK_LeftArrow), .items) == .action(.focusGroups), "← → groups")
        for stroke in [key(kVK_ANSI_L), key(kVK_RightArrow), key(kVK_Return)] {
            try expect(match(stroke, .groups) == .action(.focusItems), "\(stroke.displayName) → items from groups")
        }
    }

    private static func testContextsGateActions() throws {
        try expect(match(key(kVK_Return), .items) == .action(.copyPassword), "Enter copies password")
        try expect(match(key(kVK_Return, .control), .items) == .action(.copyUsername), "Ctrl+Enter copies username")
        try expect(match(key(kVK_Return, .command), .items) == .action(.openDetail), "Cmd+Enter opens detail")
        try expect(match(key(kVK_Return), .detail) == .action(.detailCopyRow), "Enter in detail copies row")
        try expect(match(key(kVK_Space), .detail) == .action(.detailToggleReveal), "Space reveals in detail")
        try expect(match(key(kVK_ANSI_T), .detail) == .action(.copyCode), "t works in detail")
        try expect(match(key(kVK_ANSI_A), .detail) == .none, "new item is items-only")
        try expect(match(key(kVK_ANSI_Slash), .items) == .action(.focusSearch), "/ focuses search")
        try expect(match(key(kVK_ANSI_J), .search) == .none, "letters type in search")
        try expect(match(key(kVK_Return), .search) == .action(.searchToItems), "Enter leaves search")
        try expect(match(key(kVK_DownArrow), .search) == .action(.searchToItems), "↓ leaves search")
    }

    private static func testSequencesAndTimeout() throws {
        var matcher = KeySequenceMatcher()
        try expect(matcher.handle(key(kVK_ANSI_D), in: .items, keymap: .default, now: 0) == .pending, "d waits")
        try expect(matcher.handle(key(kVK_ANSI_D), in: .items, keymap: .default, now: 0.5) == .action(.trashItem), "dd trashes")
        try expect(matcher.handle(key(kVK_ANSI_D), in: .items, keymap: .default, now: 1) == .pending, "d waits again")
        try expect(matcher.handle(key(kVK_ANSI_D), in: .items, keymap: .default, now: 2) == .pending, "late d restarts")
        try expect(matcher.handle(key(kVK_ANSI_J), in: .items, keymap: .default, now: 2.1) == .action(.moveDown), "d then j moves")
        try expect(matcher.handle(key(kVK_ANSI_G), in: .groups, keymap: .default, now: 3) == .pending, "g waits")
        try expect(matcher.handle(key(kVK_ANSI_G), in: .groups, keymap: .default, now: 3.2) == .action(.moveFirst), "gg first")
        try expect(match(key(kVK_ANSI_G, .shift), .items) == .action(.moveLast), "G last")
        try expect(matcher.handle(key(kVK_ANSI_D), in: .items, keymap: .default, now: 4) == .pending, "d waits")
        try expect(matcher.handle(key(kVK_ANSI_D), in: .detail, keymap: .default, now: 4.1) == .pending, "context change restarts sequence")
    }

    private static func testConflictsAndReservedKeys() throws {
        let keymap = Keymap.default
        try expectThrows(.conflict(.copyCode)) { try keymap.assigning(KeyBinding([key(kVK_ANSI_T)]), to: .editItem) }
        try expectThrows(.conflict(.trashItem)) { try keymap.assigning(KeyBinding([key(kVK_ANSI_D)]), to: .copyURL) }
        try expectThrows(.reservedKey) { try keymap.assigning(KeyBinding([key(kVK_Escape)]), to: .copyURL) }
        try expectThrows(.reservedKey) { try keymap.assigning(KeyBinding([key(kVK_DownArrow)]), to: .copyURL) }
        try expectThrows(.reservedKey) { try keymap.assigning(KeyBinding([key(kVK_ANSI_F, .command)]), to: .focusSearch) }
        try expectThrows(.reservedKey) { try keymap.assigning(KeyBinding([key(kVK_Return)]), to: .moveFirst) }
        // Same key in disjoint contexts is fine: Enter copies the password in items and a row in detail.
        let swapped = try keymap.assigning(KeyBinding([key(kVK_ANSI_C)]), to: .copyPassword)
        try expect(match(key(kVK_ANSI_C), .items, swapped) == .action(.copyPassword), "rebound copy")
        try expect(match(key(kVK_Return), .items, swapped) == .none, "old binding released")
        try expectThrows(.invalidLength) { try KeyBinding([]) }
    }

    private static func testSearchBindingsNeverSwallowTyping() throws {
        try expectThrows(.typesText) { try Keymap.default.assigning(KeyBinding([key(kVK_ANSI_X)]), to: .searchToItems) }
        _ = try Keymap.default.assigning(KeyBinding([key(kVK_ANSI_J, .control)]), to: .searchToItems)
    }

    private static func testPreferencesRoundTripAndFallback() throws {
        let suite = "AnahtarKeymapHarness-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw HarnessError.failed("no isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        try expect(KeymapPreferences.load(from: defaults) == .default, "empty store loads defaults")
        let custom = try Keymap.default.assigning(KeyBinding([key(kVK_ANSI_X), key(kVK_ANSI_X)]), to: .trashItem)
        KeymapPreferences.save(custom, to: defaults)
        try expect(KeymapPreferences.load(from: defaults) == custom, "custom keymap round-trips")
        KeymapPreferences.save(.default, to: defaults)
        try expect(defaults.data(forKey: "AnahtarKeymap") == nil, "defaults store nothing")
        defaults.set(Data("not json".utf8), forKey: "AnahtarKeymap")
        try expect(KeymapPreferences.load(from: defaults) == .default, "corrupt store falls back")
    }

    private static func testKeypadEnterIsReturn() throws {
        try expect(match(key(kVK_ANSI_KeypadEnter), .items) == .action(.copyPassword), "keypad Enter copies")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw HarnessError.failed(message) }
    }

    private static func expectThrows(_ expected: KeymapError, _ body: () throws -> Any) throws {
        do {
            _ = try body()
            throw HarnessError.failed("expected \(expected)")
        } catch let error as KeymapError {
            try expect(error == expected, "expected \(expected), got \(error)")
        }
    }

    private enum HarnessError: Error, CustomStringConvertible {
        case failed(String)
        var description: String {
            switch self { case .failed(let message): message }
        }
    }
}
