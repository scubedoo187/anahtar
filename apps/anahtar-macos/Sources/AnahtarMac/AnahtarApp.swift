import SwiftUI

@main
struct AnahtarApp: App {
    static let mainWindowID = "main"

    @StateObject private var model = AppModel()
    @AppStorage(AnahtarMenuBarContent.visibleKey) private var showMenuBarIcon = true

    var body: some Scene {
        WindowGroup("Anahtar", id: Self.mainWindowID) {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
                .task { model.refreshBackendStatus() }
        }
        .commands {
            AnahtarCommands(model: model)
        }

        Window(L10n.text("detail.title"), id: DetailWindowView.windowID) {
            DetailWindowView()
                .environmentObject(model)
        }
        .defaultSize(width: 460, height: 520)

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            AnahtarMenuBarContent()
                .environmentObject(model)
        } label: {
            Image(nsImage: AnahtarMenuBarContent.icon)
                .accessibilityLabel("Anahtar")
        }

        Settings {
            AnahtarSettingsView()
                .environmentObject(model)
        }
    }
}
