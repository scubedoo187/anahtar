import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers
import AnahtarPasskeyIpcTransport
import AnahtarPasskeyApprovalLifecycle
import AnahtarGlobalShortcut
import AnahtarIdleLock
import AnahtarDiagnostics
import AnahtarEntryDestination
import AnahtarPasswordGenerator

// Clipboard copy with owned-value clearing, and minimize-after-copy.
extension AppModel {
    func minimizeAfterPasswordCopyIfEnabled() {
        guard minimizeAfterPasswordCopy else { return }
        DispatchQueue.main.async {
            let window = NSApp.mainWindow
                ?? NSApp.windows.first(where: { $0.isKeyWindow && !($0 is NSPanel) })
            window?.miniaturize(nil)
        }
    }

    func copyWithOwnedClear(_ value: String, label: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        clipboardClearTimer?.invalidate()
        clipboardClearTimer = nil
        guard let clearAfter = clipboardClearInterval.seconds else {
            ownedClipboardValue = nil
            statusMessage = L10n.format("status.copied_no_clear", label)
            return
        }
        ownedClipboardValue = value
        scheduleClipboardClear(after: clearAfter)
        statusMessage = L10n.format(
            "status.copied_clear",
            label,
            L10n.clipboardInterval(clipboardClearInterval)
        )
    }

    func scheduleClipboardClear(after seconds: TimeInterval) {
        clipboardClearTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.clearClipboardIfOwned()
            }
        }
    }

    private func clearClipboardIfOwned() {
        guard let ownedClipboardValue else { return }
        let pasteboard = NSPasteboard.general
        if pasteboard.string(forType: .string) == ownedClipboardValue {
            pasteboard.clearContents()
            statusMessage = L10n.text("status.clipboard_cleared")
        }
        self.ownedClipboardValue = nil
        clipboardClearTimer = nil
    }

    func clearClipboardTimer() {
        clipboardClearTimer?.invalidate()
        clipboardClearTimer = nil
        ownedClipboardValue = nil
    }
}
