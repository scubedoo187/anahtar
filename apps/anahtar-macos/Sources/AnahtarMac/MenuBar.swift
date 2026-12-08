import AppKit
import SwiftUI

/// Menu bar item: a template key silhouette that follows the light/dark menu bar.
struct AnahtarMenuBarContent: View {
    /// UserDefaults key for the Settings toggle; the icon is shown unless the user turns it off.
    static let visibleKey = "showMenuBarIcon"

    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    static let icon: NSImage = {
        let image = Bundle.module.image(forResource: "MenuBarIcon") ?? NSImage()
        image.isTemplate = true
        return image
    }()

    var body: some View {
        Button(L10n.text("menubar.open")) { showMainWindow() }
        Button(L10n.text("menu.focus_search")) {
            showMainWindow()
            model.focusSearch()
        }
        .disabled(!model.unlocked)
        Button(L10n.text("menu.lock")) { model.lockVault() }
            .disabled(!model.unlocked)
        Divider()
        Button(L10n.text("menubar.quit")) { NSApp.terminate(nil) }
    }

    private func showMainWindow() {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let window = DetailWindowRegistry.mainWindow {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: AnahtarApp.mainWindowID)
        }
    }
}
