import AppKit
import Carbon.HIToolbox
import Foundation

public struct GlobalShortcut: Codable, Equatable, Hashable, Sendable {
    public static let `default` = try! GlobalShortcut(
        keyCode: UInt32(kVK_ANSI_K),
        modifiers: UInt32(cmdKey | shiftKey)
    )

    public let keyCode: UInt32
    public let modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) throws {
        guard Self.keyName(for: keyCode) != nil else {
            throw GlobalShortcutValidationError.unsupportedKey
        }
        let normalizedModifiers = modifiers & Self.supportedCarbonModifiers
        guard normalizedModifiers != 0, normalizedModifiers == modifiers else {
            throw GlobalShortcutValidationError.invalidModifiers
        }
        self.keyCode = keyCode
        self.modifiers = normalizedModifiers
    }

    public init(recording event: NSEvent) throws {
        try self.init(
            keyCode: UInt32(event.keyCode),
            modifiers: Self.carbonModifiers(from: event.modifierFlags)
        )
    }

    public var displayString: String {
        var result = ""
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        return result + (Self.keyName(for: keyCode) ?? "?")
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    public static func keyName(for keyCode: UInt32) -> String? {
        knownKeyNames[keyCode]
    }

    private static let supportedCarbonModifiers = UInt32(cmdKey | optionKey | shiftKey | controlKey)

    private static let knownKeyNames: [UInt32: String] = [
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
        UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
        UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
        UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
        UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
        UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
        UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2",
        UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
        UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
        UInt32(kVK_ANSI_9): "9",
        UInt32(kVK_ANSI_Minus): "−", UInt32(kVK_ANSI_Equal): "=",
        UInt32(kVK_ANSI_LeftBracket): "[", UInt32(kVK_ANSI_RightBracket): "]",
        UInt32(kVK_ANSI_Semicolon): ";", UInt32(kVK_ANSI_Quote): "'",
        UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Period): ".",
        UInt32(kVK_ANSI_Slash): "/", UInt32(kVK_ANSI_Backslash): "\\",
        UInt32(kVK_Space): "Space", UInt32(kVK_Tab): "Tab", UInt32(kVK_Return): "Return",
        UInt32(kVK_Escape): "Esc", UInt32(kVK_Delete): "Delete",
        UInt32(kVK_ForwardDelete): "Forward Delete",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3",
        UInt32(kVK_F4): "F4", UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6",
        UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8", UInt32(kVK_F9): "F9",
        UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12"
    ]
}

public enum GlobalShortcutValidationError: LocalizedError, Equatable {
    case invalidModifiers
    case unsupportedKey

    public var errorDescription: String? {
        switch self {
        case .invalidModifiers:
            return "Choose a shortcut with Command, Option, Shift, or Control."
        case .unsupportedKey:
            return "That key cannot be used as an Anahtar global shortcut."
        }
    }
}

public enum GlobalShortcutPreferences {
    private static let storageKey = "AnahtarGlobalShortcut"

    public static func load(from defaults: UserDefaults = .standard) -> GlobalShortcut {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(GlobalShortcut.self, from: data),
              let validated = try? GlobalShortcut(keyCode: decoded.keyCode, modifiers: decoded.modifiers)
        else {
            return .default
        }
        return validated
    }

    public static func save(_ shortcut: GlobalShortcut, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(shortcut) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

public enum GlobalShortcutRegistrationError: LocalizedError, Equatable {
    case installHandler(OSStatus)
    case registrationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case let .installHandler(status):
            return "Anahtar could not prepare the global shortcut handler (macOS error \(status))."
        case .registrationFailed:
            return "That global shortcut is unavailable. It may be reserved by macOS or another shortcut utility."
        }
    }
}

public final class GlobalShortcutManager {
    private static let signature: OSType = 0x414E4854 // "ANHT"
    private static let identifier: UInt32 = 1

    public var onHotKey: (() -> Void)?

    private var eventHandler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var registeredShortcut: GlobalShortcut?

    public init(onHotKey: (() -> Void)? = nil) throws {
        self.onHotKey = onHotKey
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.handleEvent,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        guard status == noErr else {
            throw GlobalShortcutRegistrationError.installHandler(status)
        }
    }

    deinit {
        unregister()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }

    public func register(_ shortcut: GlobalShortcut) throws {
        if registeredShortcut == shortcut {
            return
        }
        let previousShortcut = registeredShortcut
        unregister()
        do {
            try registerUnchecked(shortcut)
        } catch {
            if let previousShortcut {
                try? registerUnchecked(previousShortcut)
            }
            throw error
        }
    }

    public func unregister() {
        if let hotKey {
            UnregisterEventHotKey(hotKey)
        }
        hotKey = nil
        registeredShortcut = nil
    }

    private func registerUnchecked(_ shortcut: GlobalShortcut) throws {
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.identifier)
        var newHotKey: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newHotKey
        )
        guard status == noErr, let newHotKey else {
            throw GlobalShortcutRegistrationError.registrationFailed(status)
        }
        hotKey = newHotKey
        registeredShortcut = shortcut
    }

    private static let handleEvent: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return noErr }
        var hotKeyID = EventHotKeyID()
        var size = MemoryLayout<EventHotKeyID>.size
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            size,
            &size,
            &hotKeyID
        )
        guard status == noErr,
              hotKeyID.signature == GlobalShortcutManager.signature,
              hotKeyID.id == GlobalShortcutManager.identifier
        else {
            return noErr
        }
        let manager = Unmanaged<GlobalShortcutManager>.fromOpaque(userData).takeUnretainedValue()
        manager.onHotKey?()
        return noErr
    }
}
