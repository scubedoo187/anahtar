import AppKit
import Carbon.HIToolbox
import SwiftUI
import AnahtarKeymap

struct KeyboardSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var recorder = KeyBindingRecorder()
    @State private var errors: [KeyAction: String] = [:]

    var body: some View {
        Form {
            Section {
                ForEach(KeyAction.allCases, id: \.self) { action in
                    row(for: action)
                }
            } footer: {
                Text(L10n.text("keyboard.fixed_note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button(L10n.text("keyboard.reset_all")) {
                    recorder.stop()
                    errors = [:]
                    model.setKeymap(.default)
                }
                .disabled(model.keymap == .default)
            }
        }
        .formStyle(.grouped)
        .padding(20)
        .frame(width: 560, height: 560)
        .onDisappear { recorder.stop() }
    }

    private func row(for action: KeyAction) -> some View {
        let isRecording = recorder.action == action
        let isDefault = model.keymap.binding(for: action) == Keymap.default.binding(for: action)
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent(Self.label(for: action)) {
                HStack {
                    Text(isRecording ? recorder.prompt : model.keymap.binding(for: action).displayName)
                        .monospaced()
                        .foregroundStyle(isRecording ? .secondary : .primary)
                    Button(L10n.text(isRecording ? "common.cancel" : "keyboard.change")) {
                        if isRecording {
                            recorder.stop()
                        } else {
                            errors[action] = nil
                            recorder.start(action) { assign($0, to: action) }
                        }
                    }
                    if !isDefault {
                        Button(L10n.text("keyboard.reset")) {
                            errors[action] = nil
                            assign(.success(Keymap.default.binding(for: action)), to: action)
                        }
                    }
                }
            }
            if let error = errors[action] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
        }
    }

    private func assign(_ result: Result<KeyBinding, KeymapError>, to action: KeyAction) {
        do {
            let binding = try result.get()
            model.setKeymap(try model.keymap.assigning(binding, to: action))
            errors[action] = nil
        } catch let error as KeymapError {
            errors[action] = Self.message(for: error)
        } catch {
            errors[action] = L10n.text("keyboard.error.unsupported")
        }
    }

    static func label(for action: KeyAction) -> String {
        // Keys are listed under /* Keyboard settings */ as keyboard.action.<rawValue>.
        let key = "keyboard.action.\(action.rawValue)"
        return L10n.text(key)
    }

    static func message(for error: KeymapError) -> String {
        switch error {
        case .reservedKey: L10n.text("keyboard.error.reserved")
        case .typesText: L10n.text("keyboard.error.types_text")
        case .conflict(let other): L10n.format("keyboard.error.conflict", label(for: other))
        case .invalidLength, .unsupportedKey: L10n.text("keyboard.error.unsupported")
        }
    }
}

/// Captures one key press, or two presses within the sequence timeout, while recording.
@MainActor
final class KeyBindingRecorder: ObservableObject {
    @Published private(set) var action: KeyAction?
    @Published private(set) var prompt = ""
    private var monitor: Any?
    private var strokes: [KeyStroke] = []
    private var finishWork: DispatchWorkItem?
    private var completion: ((Result<KeyBinding, KeymapError>) -> Void)?

    func start(_ action: KeyAction, completion: @escaping (Result<KeyBinding, KeymapError>) -> Void) {
        stop()
        self.action = action
        self.completion = completion
        prompt = L10n.text("keyboard.press_key")
        // Swallow every key press (menu shortcuts included) so nothing else fires while recording.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        finishWork?.cancel()
        finishWork = nil
        strokes = []
        action = nil
        completion = nil
    }

    private func handle(_ event: NSEvent) {
        if event.isARepeat { return }
        if strokes.isEmpty, event.keyCode == UInt16(kVK_Escape), Self.modifiers(event.modifierFlags).isEmpty {
            stop()
            return
        }
        finishWork?.cancel()
        strokes.append(KeyStroke(keyCode: event.keyCode, modifiers: Self.modifiers(event.modifierFlags)))
        if strokes.count == 2 {
            finish()
            return
        }
        prompt = strokes.map(\.displayName).joined(separator: " ") + " …"
        let work = DispatchWorkItem { [weak self] in self?.finish() }
        finishWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + KeySequenceMatcher.sequenceTimeout, execute: work)
    }

    private func finish() {
        let captured = strokes
        let completion = completion
        stop()
        completion?(Result { try KeyBinding(captured) }.mapError { $0 as? KeymapError ?? .unsupportedKey })
    }

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var result: KeyModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        return result
    }
}
