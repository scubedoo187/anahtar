import AppKit
import Carbon.HIToolbox
import SwiftUI
import AnahtarGlobalShortcut
import AnahtarIdleLock

struct AnahtarSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isRecordingShortcut = false
    @State private var recorderError: String?
    @State private var appliedShortcutMessage: String?
    @AppStorage(AnahtarMenuBarContent.visibleKey) private var showMenuBarIcon = true
    @ObservedObject private var commandLine = CommandLineToolModel.shared

    var body: some View {
        TabView {
            generalSettings
                .tabItem { Label(L10n.text("settings.general_tab"), systemImage: "gearshape") }
            KeyboardSettingsView()
                .tabItem { Label(L10n.text("keyboard.tab"), systemImage: "keyboard") }
        }
    }

    private var generalSettings: some View {
        Form {
            Section(L10n.text("language.section")) {
                LabeledContent(L10n.text("language.label")) {
                    Picker(L10n.text("language.label"), selection: Binding(
                        get: { model.appLanguage },
                        set: { model.setAppLanguage($0) }
                    )) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }
            }

            Section(L10n.text("settings.menubar_section")) {
                Toggle(L10n.text("settings.show_menubar_icon"), isOn: $showMenuBarIcon)
            }

            Section(L10n.text("settings.security")) {
                LabeledContent(L10n.text("settings.auto_lock")) {
                    Picker(L10n.text("settings.auto_lock"), selection: Binding(
                        get: { model.autoLockInterval },
                        set: { model.setAutoLockInterval($0) }
                    )) {
                        ForEach(AutoLockInterval.allCases) { interval in
                            Text(L10n.autoLockInterval(interval)).tag(interval)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }
                if model.autoLockInterval == .never {
                    Text(L10n.text("settings.auto_lock_warning"))
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                LabeledContent(L10n.text("settings.clear_clipboard")) {
                    Picker(L10n.text("settings.clear_clipboard"), selection: Binding(
                        get: { model.clipboardClearInterval },
                        set: { model.setClipboardClearInterval($0) }
                    )) {
                        ForEach(ClipboardClearInterval.allCases) { interval in
                            Text(L10n.clipboardInterval(interval)).tag(interval)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }
                if model.clipboardClearInterval == .never {
                    Text(L10n.text("settings.clipboard_warning"))
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Toggle(L10n.text("settings.minimize_after_password_copy"), isOn: Binding(
                    get: { model.minimizeAfterPasswordCopy },
                    set: { model.setMinimizeAfterPasswordCopy($0) }
                ))
                Text(L10n.text("settings.minimize_after_password_copy_note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(L10n.text("settings.immediate"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.text("cli.section")) {
                Text(commandLine.statusText)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack {
                    Button(L10n.text("cli.install")) { commandLine.install() }
                        .disabled(commandLine.bundledCli == nil || commandLine.busy)
                    Button(L10n.text("cli.uninstall")) { commandLine.uninstall() }
                        .disabled(!commandLine.isInstalled || commandLine.busy)
                    if commandLine.busy {
                        ProgressView().controlSize(.small)
                    }
                }
                CommandLineResultView(commandLine: commandLine)

                LabeledContent(L10n.text("cli.session_length")) {
                    Picker(L10n.text("cli.session_length"), selection: Binding(
                        get: { commandLine.sessionMinutes },
                        set: { commandLine.setSessionLength(minutes: $0) }
                    )) {
                        ForEach(commandLine.sessionChoices, id: \.self) { minutes in
                            Text(Self.sessionLengthLabel(minutes)).tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 160)
                    .disabled(commandLine.bundledCli == nil)
                }
                Text(L10n.text(commandLine.bundledCli == nil ? "cli.session_length_unavailable" : "cli.session_length_note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onAppear {
                commandLine.refresh()
                commandLine.refreshSessionLength()
            }

            Section(L10n.text("agent.section")) {
                Toggle(L10n.text("agent.setting_toggle"), isOn: Binding(
                    get: { model.agentAccessEnabled },
                    set: { model.setAgentAccessEnabled($0) }
                ))
                Text(L10n.text("agent.setting_note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.text("browser_signin.title")) {
                Label(L10n.text("common.coming_soon"), systemImage: "clock")
                    .fontWeight(.semibold)
                Text(L10n.text("browser_signin.coming_soon"))
                    .foregroundStyle(.secondary)
            }

            Section(L10n.text("settings.shortcut")) {
                Text(L10n.text("settings.shortcut_description"))
                    .foregroundStyle(.secondary)

                LabeledContent(L10n.text("settings.shortcut_label")) {
                    ShortcutRecorderField(
                        displayValue: model.globalShortcut.displayString,
                        isRecording: isRecordingShortcut,
                        beginRecording: {
                            recorderError = nil
                            appliedShortcutMessage = nil
                            isRecordingShortcut = true
                        },
                        record: { event in
                            isRecordingShortcut = false
                            do {
                                try model.setGlobalShortcut(GlobalShortcut(recording: event))
                                appliedShortcutMessage = L10n.format("settings.shortcut_saved", model.globalShortcut.displayString)
                            } catch {
                                recorderError = L10n.text("settings.shortcut_error")
                            }
                        },
                        cancelRecording: {
                            isRecordingShortcut = false
                        }
                    )
                    .id(model.globalShortcut)
                    .frame(width: 180, height: 28)
                }

                HStack {
                    Button(L10n.text("settings.restore_default")) {
                        recorderError = nil
                        appliedShortcutMessage = nil
                        do {
                            try model.setGlobalShortcut(.default)
                            appliedShortcutMessage = L10n.format("settings.shortcut_restored", model.globalShortcut.displayString)
                        } catch {
                            recorderError = L10n.text("settings.shortcut_error")
                        }
                    }
                    .disabled(model.globalShortcut == .default && model.globalShortcutError == nil)

                    Spacer()

                    if model.globalShortcutError == nil, recorderError == nil {
                        Label(L10n.text("settings.active"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                if let error = recorderError ?? model.globalShortcutError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                } else {
                    Text(L10n.text("settings.shortcut_help"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let appliedShortcutMessage {
                        Label(appliedShortcutMessage, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.callout)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(20)
        .frame(width: 560)
    }

    private static func sessionLengthLabel(_ minutes: Int) -> String {
        if minutes == 60 { return L10n.text("cli.session_one_hour") }
        return minutes % 60 == 0
            ? L10n.format("cli.session_hours", minutes / 60)
            : L10n.format("cli.session_minutes", minutes)
    }
}

private struct ShortcutRecorderField: NSViewRepresentable {
    let displayValue: String
    let isRecording: Bool
    let beginRecording: () -> Void
    let record: (NSEvent) -> Void
    let cancelRecording: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ShortcutRecorderTextField {
        let field = ShortcutRecorderTextField()
        field.isEditable = false
        field.isSelectable = false
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.focusRingType = .default
        field.coordinator = context.coordinator
        return field
    }

    func updateNSView(_ field: ShortcutRecorderTextField, context: Context) {
        context.coordinator.isRecording = isRecording
        context.coordinator.beginRecording = beginRecording
        context.coordinator.record = record
        context.coordinator.cancelRecording = cancelRecording
        field.stringValue = isRecording ? L10n.text("settings.press_shortcut") : displayValue
        field.toolTip = isRecording ? L10n.text("settings.cancel_recording") : L10n.text("settings.record_shortcut")
        if isRecording, field.window?.firstResponder !== field {
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
            }
        }
    }

    final class Coordinator {
        var isRecording = false
        var beginRecording: (() -> Void)?
        var record: ((NSEvent) -> Void)?
        var cancelRecording: (() -> Void)?
    }
}

private final class ShortcutRecorderTextField: NSTextField {
    weak var coordinator: ShortcutRecorderField.Coordinator?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        coordinator?.beginRecording?()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        capture(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard coordinator?.isRecording == true else {
            return super.performKeyEquivalent(with: event)
        }
        capture(event)
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        guard coordinator?.isRecording == true else {
            super.cancelOperation(sender)
            return
        }
        coordinator?.cancelRecording?()
    }

    private func capture(_ event: NSEvent) {
        guard coordinator?.isRecording == true else { return }
        if event.keyCode == UInt16(kVK_Escape) {
            coordinator?.cancelRecording?()
        } else {
            coordinator?.record?(event)
        }
    }
}

/// Install result message plus the PATH line to copy when the link went to ~/.local/bin.
struct CommandLineResultView: View {
    @ObservedObject var commandLine: CommandLineToolModel

    var body: some View {
        if let message = commandLine.message {
            Text(message)
                .font(.callout)
        }
        if let hint = commandLine.pathHint {
            Text(hint)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
        }
    }
}
