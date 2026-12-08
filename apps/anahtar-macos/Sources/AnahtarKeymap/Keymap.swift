import Carbon.HIToolbox
import Foundation

/// Where keyboard focus is. Bindings only fire in the contexts their action lists.
public enum KeyContext: String, Codable, CaseIterable, Sendable {
    case groups
    case items
    case search
    case detail
}

public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let control = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let shift = KeyModifiers(rawValue: 1 << 3)
}

/// One physical key press. Matching uses the key position (virtual key code), not the typed
/// character, so bindings keep working with non-Latin input sources such as Korean (N2).
public struct KeyStroke: Codable, Hashable, Sendable {
    public let keyCode: UInt16
    public let modifiers: KeyModifiers

    public init(keyCode: UInt16, modifiers: KeyModifiers = []) {
        // Keypad Enter behaves like Return everywhere.
        self.keyCode = keyCode == UInt16(kVK_ANSI_KeypadEnter) ? UInt16(kVK_Return) : keyCode
        self.modifiers = modifiers
    }

    public var displayName: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + (KeyNames.name(for: keyCode) ?? "?")
    }

    /// A key with no modifiers that types a character; never allowed where text is being typed.
    var isPrintable: Bool {
        modifiers.subtracting(.shift).isEmpty && KeyNames.printable.contains(keyCode)
    }
}

/// One stroke, or a two-stroke sequence such as `dd` or `gg`.
public struct KeyBinding: Codable, Hashable, Sendable {
    public let strokes: [KeyStroke]

    public init(_ strokes: [KeyStroke]) throws {
        guard (1...2).contains(strokes.count) else { throw KeymapError.invalidLength }
        guard strokes.allSatisfy({ KeyNames.name(for: $0.keyCode) != nil }) else { throw KeymapError.unsupportedKey }
        self.strokes = strokes
    }

    public var displayName: String {
        strokes.map(\.displayName).joined(separator: " ")
    }
}

public enum KeyAction: String, Codable, CaseIterable, Sendable {
    case moveDown
    case moveUp
    case moveFirst
    case moveLast
    case focusGroups
    case focusItems
    case copyPassword
    case copyUsername
    case openDetail
    case editItem
    case trashItem
    case copyCode
    case copyURL
    case newItem
    case focusSearch
    case searchToItems
    case detailCopyRow
    case detailToggleReveal

    public var contexts: Set<KeyContext> {
        switch self {
        case .moveDown, .moveUp: [.groups, .items, .detail]
        case .moveFirst, .moveLast: [.groups, .items]
        case .focusGroups, .copyPassword, .copyUsername, .openDetail, .newItem: [.items]
        case .focusItems: [.groups]
        case .editItem, .trashItem, .copyCode, .copyURL: [.items, .detail]
        case .focusSearch: [.groups, .items]
        case .searchToItems: [.search]
        case .detailCopyRow, .detailToggleReveal: [.detail]
        }
    }
}

public enum KeymapError: Error, Equatable, Sendable {
    case invalidLength
    case unsupportedKey
    case reservedKey
    case typesText
    case conflict(KeyAction)
}

public struct Keymap: Equatable, Sendable {
    /// User-configurable binding per action.
    public private(set) var bindings: [KeyAction: KeyBinding]

    public init(bindings: [KeyAction: KeyBinding] = Keymap.defaultBindings) {
        var merged = Keymap.defaultBindings
        for (action, binding) in bindings { merged[action] = binding }
        self.bindings = merged
    }

    public static let `default` = Keymap()

    public func binding(for action: KeyAction) -> KeyBinding {
        bindings[action] ?? Keymap.defaultBindings[action]!
    }

    /// Returns a copy with `binding` assigned to `action`, or throws if it is reserved,
    /// would swallow typing, or collides with another action in a shared context (N13).
    public func assigning(_ binding: KeyBinding, to action: KeyAction) throws -> Keymap {
        if binding.strokes.contains(where: { Keymap.isReserved($0, in: action.contexts) }) {
            throw KeymapError.reservedKey
        }
        if action.contexts.contains(.search), binding.strokes.contains(where: \.isPrintable) {
            throw KeymapError.typesText
        }
        for other in KeyAction.allCases where other != action {
            guard !other.contexts.isDisjoint(with: action.contexts) else { continue }
            if Keymap.collide(binding, self.binding(for: other)) {
                throw KeymapError.conflict(other)
            }
        }
        var copy = self
        copy.bindings[action] = binding
        return copy
    }

    /// Fixed keys that always work and can never be rebound (arrows, Esc, Return in groups, ↓ in search).
    public static func fixedAction(for stroke: KeyStroke, in context: KeyContext) -> KeyAction? {
        guard stroke.modifiers.isEmpty else { return nil }
        switch (Int(stroke.keyCode), context) {
        case (kVK_DownArrow, .groups), (kVK_DownArrow, .items), (kVK_DownArrow, .detail): return .moveDown
        case (kVK_UpArrow, .groups), (kVK_UpArrow, .items), (kVK_UpArrow, .detail): return .moveUp
        case (kVK_LeftArrow, .items): return .focusGroups
        case (kVK_RightArrow, .groups), (kVK_Return, .groups): return .focusItems
        case (kVK_DownArrow, .search): return .searchToItems
        default: return nil
        }
    }

    /// Esc is fixed: it leaves search or closes the detail window; the app handles it directly.
    public static func isEscape(_ stroke: KeyStroke) -> Bool {
        stroke.keyCode == UInt16(kVK_Escape) && stroke.modifiers.isEmpty
    }

    static func isReserved(_ stroke: KeyStroke, in contexts: Set<KeyContext>) -> Bool {
        if isEscape(stroke) { return true }
        if [kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow].contains(Int(stroke.keyCode)) { return true }
        if contexts.contains(.groups), stroke == KeyStroke(keyCode: UInt16(kVK_Return)) { return true }
        return reservedMenuStrokes.contains(stroke)
    }

    /// Menu shortcuts stay fixed (N6): Cmd+N/O/L/R/F/Q/W/H/M/,, Cmd+Shift+A/D.
    static let reservedMenuStrokes: Set<KeyStroke> = {
        let cmd: [Int] = [kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_L, kVK_ANSI_R, kVK_ANSI_F, kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_M, kVK_ANSI_Comma]
        let cmdShift: [Int] = [kVK_ANSI_A, kVK_ANSI_D]
        return Set(cmd.map { KeyStroke(keyCode: UInt16($0), modifiers: .command) }
            + cmdShift.map { KeyStroke(keyCode: UInt16($0), modifiers: [.command, .shift]) })
    }()

    /// Equal bindings collide, and so does a single stroke that is the first stroke of a sequence,
    /// because the single stroke would fire before the sequence could finish.
    static func collide(_ a: KeyBinding, _ b: KeyBinding) -> Bool {
        a == b || a.strokes.first == b.strokes.first && (a.strokes.count == 1 || b.strokes.count == 1)
    }

    public static let defaultBindings: [KeyAction: KeyBinding] = {
        func key(_ code: Int, _ modifiers: KeyModifiers = []) -> KeyStroke { KeyStroke(keyCode: UInt16(code), modifiers: modifiers) }
        func one(_ code: Int, _ modifiers: KeyModifiers = []) -> KeyBinding { try! KeyBinding([key(code, modifiers)]) }
        func two(_ code: Int) -> KeyBinding { try! KeyBinding([key(code), key(code)]) }
        return [
            .moveDown: one(kVK_ANSI_J),
            .moveUp: one(kVK_ANSI_K),
            .moveFirst: two(kVK_ANSI_G),
            .moveLast: one(kVK_ANSI_G, .shift),
            .focusGroups: one(kVK_ANSI_H),
            .focusItems: one(kVK_ANSI_L),
            .copyPassword: one(kVK_Return),
            .copyUsername: one(kVK_Return, .control),
            .openDetail: one(kVK_Return, .command),
            .editItem: one(kVK_ANSI_E),
            .trashItem: two(kVK_ANSI_D),
            .copyCode: one(kVK_ANSI_T),
            .copyURL: one(kVK_ANSI_Y),
            .newItem: one(kVK_ANSI_A),
            .focusSearch: one(kVK_ANSI_Slash),
            .searchToItems: one(kVK_Return),
            .detailCopyRow: one(kVK_Return),
            .detailToggleReveal: one(kVK_Space),
        ]
    }()
}

public enum KeyMatch: Equatable, Sendable {
    case action(KeyAction)
    /// First stroke of a sequence; wait for the next stroke.
    case pending
    case none
}

/// Resolves strokes to actions, including two-stroke sequences with a timeout (N8).
public struct KeySequenceMatcher: Sendable {
    public static let sequenceTimeout: TimeInterval = 0.8
    private var pending: (stroke: KeyStroke, context: KeyContext, at: TimeInterval)?

    public init() {}

    public mutating func reset() { pending = nil }

    public mutating func handle(_ stroke: KeyStroke, in context: KeyContext, keymap: Keymap, now: TimeInterval) -> KeyMatch {
        if let first = pending {
            pending = nil
            if first.context == context, now - first.at <= Self.sequenceTimeout,
               let action = action(for: [first.stroke, stroke], in: context, keymap: keymap) {
                return .action(action)
            }
            // Fall through: evaluate the new stroke on its own.
        }
        if let fixed = Keymap.fixedAction(for: stroke, in: context) {
            return .action(fixed)
        }
        if let action = action(for: [stroke], in: context, keymap: keymap) {
            return .action(action)
        }
        let startsSequence = KeyAction.allCases.contains { action in
            let strokes = keymap.binding(for: action).strokes
            return action.contexts.contains(context) && strokes.count == 2 && strokes[0] == stroke
        }
        if startsSequence {
            pending = (stroke, context, now)
            return .pending
        }
        return .none
    }

    private func action(for strokes: [KeyStroke], in context: KeyContext, keymap: Keymap) -> KeyAction? {
        KeyAction.allCases.first { $0.contexts.contains(context) && keymap.binding(for: $0).strokes == strokes }
    }
}

public enum KeymapPreferences {
    private static let storageKey = "AnahtarKeymap"

    /// Saved overrides; anything invalid or conflicting falls back to defaults.
    public static func load(from defaults: UserDefaults = .standard) -> Keymap {
        guard let data = defaults.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode([String: KeyBinding].self, from: data)
        else { return .default }
        var keymap = Keymap.default
        for action in KeyAction.allCases {
            guard let binding = saved[action.rawValue], let next = try? keymap.assigning(binding, to: action) else { continue }
            keymap = next
        }
        return keymap
    }

    public static func save(_ keymap: Keymap, to defaults: UserDefaults = .standard) {
        let overrides = Dictionary(uniqueKeysWithValues: keymap.bindings
            .filter { Keymap.defaultBindings[$0.key] != $0.value }
            .map { ($0.key.rawValue, $0.value) })
        if overrides.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

enum KeyNames {
    static func name(for keyCode: UInt16) -> String? { names[Int(keyCode)] }

    static let printable: Set<UInt16> = Set(names.keys.filter { !nonPrinting.contains($0) }.map(UInt16.init))

    private static let nonPrinting: Set<Int> = [kVK_Return, kVK_Tab, kVK_Escape, kVK_Delete, kVK_ForwardDelete,
                                                kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow]

    private static let names: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
        kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
        kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Slash: "/", kVK_ANSI_Period: ".", kVK_ANSI_Comma: ",", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Minus: "-",
        kVK_ANSI_Equal: "=", kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
        kVK_Return: "↩", kVK_Space: "Space", kVK_Tab: "⇥", kVK_Escape: "Esc", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
    ]
}
