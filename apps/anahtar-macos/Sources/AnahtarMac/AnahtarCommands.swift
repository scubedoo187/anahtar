import SwiftUI

struct AnahtarCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(L10n.text("menu.new_vault")) { model.prepareCreateVault() }
                .keyboardShortcut("n", modifiers: [.command])
                .disabled(model.unlocked)
            Button(L10n.text("menu.open_vault")) { model.chooseVault() }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(model.unlocked)
            Button(L10n.text("menu.lock")) { model.lockVault() }
                .keyboardShortcut("l", modifiers: [.command])
                .disabled(!model.unlocked)
            Button(L10n.text("menu.refresh")) { model.refresh() }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(!model.unlocked)
            Button(L10n.text("menu.security_check")) { model.runAudit() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!model.unlocked)
            Divider()
            Button(L10n.text("menu.copy_support")) { model.copyDiagnostics() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Button(L10n.text("menu.focus_search")) { model.focusSearch() }
                .keyboardShortcut("f", modifiers: [.command])
        }
        SidebarCommands()
    }
}
