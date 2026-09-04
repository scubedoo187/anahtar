import AppKit
import Carbon.HIToolbox
import Foundation
import AnahtarGlobalShortcut

@main
struct AnahtarGlobalShortcutHarness {
    static func main() {
        do {
            try testDefaultShortcut()
            try testModifierNormalization()
            try testInvalidShortcuts()
            try testPreferenceRoundTrip()
            print("Global shortcut harness: 4 passed")
        } catch {
            fputs("Global shortcut harness failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func testDefaultShortcut() throws {
        try expect(GlobalShortcut.default.keyCode == UInt32(kVK_ANSI_K), "default must use the physical K key")
        try expect(
            GlobalShortcut.default.modifiers == UInt32(cmdKey | shiftKey),
            "default must use Command+Shift"
        )
        try expect(GlobalShortcut.default.displayString == "⌘⇧K", "default display is incorrect")
    }

    private static func testModifierNormalization() throws {
        let flags: NSEvent.ModifierFlags = [.command, .option, .shift, .control, .capsLock]
        let modifiers = GlobalShortcut.carbonModifiers(from: flags)
        try expect(
            modifiers == UInt32(cmdKey | optionKey | shiftKey | controlKey),
            "only supported independent modifiers should persist"
        )
        let shortcut = try GlobalShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: modifiers)
        try expect(shortcut.displayString == "⌘⌥⇧⌃A", "shortcut display is incorrect")
    }

    private static func testInvalidShortcuts() throws {
        try expectThrows("unmodified shortcuts must be rejected") {
            _ = try GlobalShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: 0)
        }
        try expectThrows("unknown key codes must be rejected") {
            _ = try GlobalShortcut(keyCode: 999, modifiers: UInt32(cmdKey))
        }
    }

    private static func testPreferenceRoundTrip() throws {
        let suite = "AnahtarGlobalShortcutHarness-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw HarnessError.failed("could not create isolated preferences suite")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        try expect(GlobalShortcutPreferences.load(from: defaults) == .default, "empty preferences must default")
        let expected = try GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey | shiftKey))
        GlobalShortcutPreferences.save(expected, to: defaults)
        try expect(GlobalShortcutPreferences.load(from: defaults) == expected, "saved shortcut was not restored")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw HarnessError.failed(message) }
    }

    private static func expectThrows(_ message: String, _ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            return
        }
        throw HarnessError.failed(message)
    }

    private enum HarnessError: Error, CustomStringConvertible {
        case failed(String)

        var description: String {
            switch self {
            case let .failed(message): return message
            }
        }
    }
}
