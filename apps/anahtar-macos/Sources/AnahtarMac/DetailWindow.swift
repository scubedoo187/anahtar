import AppKit
import SwiftUI
import AnahtarKeymap

/// Weak references to the two windows, so the detail window can bring the main window forward (N11).
@MainActor
enum DetailWindowRegistry {
    static weak var mainWindow: NSWindow?
    static weak var detailWindow: NSWindow?
}

/// Attach to the main window's root: opens the detail window whenever `model.detailWindowRequest` is bumped.
struct DetailWindowOpener: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .background(WindowAccessor { DetailWindowRegistry.mainWindow = $0 })
            .onChange(of: model.detailWindowRequest) { _ in
                openWindow(id: DetailWindowView.windowID)
                // An already-open window is only ordered front; make it key so its keys work at once.
                DispatchQueue.main.async { DetailWindowRegistry.detailWindow?.makeKeyAndOrderFront(nil) }
            }
    }
}

/// One copyable line in the detail window.
private struct DetailWindowRow: Identifiable {
    let id: String
    let label: String
    let value: String
    let copy: () -> Void
}

@MainActor
private func detailWindowRows(_ detail: EntryDetail, model: AppModel) -> [DetailWindowRow] {
    let folder = displayFolder(detail.group_path)
    let notes = detail.notes ?? ""
    var rows = [
        DetailWindowRow(id: "folder", label: L10n.text("detail.folder"), value: folder) {
            model.copyValue(folder, label: L10n.text("copy.folder"))
        },
        DetailWindowRow(id: "username", label: L10n.text("detail.username"), value: detail.username ?? "") {
            model.copyUsername()
        },
        DetailWindowRow(
            id: "password",
            label: L10n.text("detail.password"),
            value: model.detailRevealed ? (detail.password ?? "") : L10n.text("detail.hidden")
        ) {
            model.copyPassword()
        },
        DetailWindowRow(id: "website", label: L10n.text("detail.website"), value: detail.url ?? "") {
            model.copyURL()
        },
        DetailWindowRow(
            id: "code",
            label: L10n.text("detail.verification_code"),
            value: detail.has_totp ? L10n.text("detail.code_available") : L10n.text("detail.no_code")
        ) {
            model.copyTotp()
        },
        DetailWindowRow(id: "notes", label: L10n.text("detail.notes"), value: notes) {
            model.copyValue(notes, label: L10n.text("copy.notes"))
        },
    ]
    rows += detail.custom_fields.enumerated().map { index, field in
        DetailWindowRow(id: "field-\(index)", label: field.key, value: field.value) {
            model.copyValue(field.value, label: field.key)
        }
    }
    return rows
}

private func displayFolder(_ path: String) -> String {
    let displayed = path.replacingOccurrences(of: "^Root/?", with: "", options: .regularExpression)
    return displayed.isEmpty ? "/" : displayed
}

struct DetailWindowView: View {
    static let windowID = "detail"

    @EnvironmentObject private var model: AppModel
    @StateObject private var controller = DetailWindowController()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Never render secrets while locked, even for the moment before the window closes.
            if model.unlocked, let detail = model.selectedDetail {
                Text(detail.title ?? L10n.text("common.untitled"))
                    .font(.title2)
                    .fontWeight(.semibold)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(detailWindowRows(detail, model: model).enumerated()), id: \.element.id) { index, row in
                            rowView(row, index: index)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "key")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(L10n.text("items.select_title"))
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text(L10n.text("items.select_subtitle"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(16)
        .frame(minWidth: 380, minHeight: 300, alignment: .topLeading)
        .background(WindowAccessor { controller.attach($0, model: model) })
        .onChange(of: model.selectedDetail?.id) { _ in controller.clampRow() }
        .onChange(of: model.unlocked) { unlocked in
            if !unlocked { controller.window?.close() }
        }
    }

    private func rowView(_ row: DetailWindowRow, index: Int) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.label)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 110, alignment: .leading)
                Text(row.value)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 4)
            .background(controller.row == index ? Color.accentColor.opacity(0.18) : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { row.copy() }
            .onTapGesture(count: 1) { controller.row = index }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.label)
            .accessibilityValue(row.value)
            .accessibilityHint(L10n.text("detail.window.copy_hint"))
            .accessibilityAddTraits(controller.row == index ? .isSelected : [])
            .accessibilityAction { row.copy() }
            Divider()
        }
    }
}

/// Owns the detail window's key monitor, focus tracking and row cursor.
@MainActor
final class DetailWindowController: ObservableObject {
    @Published var row = 0
    private(set) weak var window: NSWindow?
    private weak var model: AppModel?
    private var matcher = KeySequenceMatcher()
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    func attach(_ window: NSWindow, model: AppModel) {
        guard self.window !== window else { return }
        detach()
        self.window = window
        self.model = model
        DetailWindowRegistry.detailWindow = window
        window.setFrameAutosaveName("AnahtarDetailWindow")
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model?.focus = .detail }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.matcher.reset()
                    if self?.model?.focus == .detail { self?.model?.focus = .items }
                }
            },
            // Keep the monitor on close: SwiftUI reopens the same NSWindow without re-running attach.
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.matcher.reset()
                    if self?.model?.focus == .detail { self?.model?.focus = .items }
                }
            },
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Pass only Sendable values into the main-actor hop; NSEvent itself is not Sendable.
            let eventWindowID = event.window.map(ObjectIdentifier.init)
            let stroke = KeyStroke(keyCode: event.keyCode, modifiers: Self.modifiers(event.modifierFlags))
            let handled = MainActor.assumeIsolated { () -> Bool in
                // A key event without a window goes to the key window, same as the main-window router.
                let windowID = eventWindowID ?? NSApp.keyWindow.map(ObjectIdentifier.init)
                return self?.handle(stroke, from: windowID) == true
            }
            return handled ? nil : event
        }
        if !model.unlocked {
            // A window restored at launch, or opened while locked, must not stay.
            DispatchQueue.main.async { window.close() }
        } else if window.isKeyWindow {
            model.focus = .detail
        }
    }

    private func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
        matcher.reset()
    }

    func clampRow() {
        guard let model, let detail = model.selectedDetail else { return }
        if row >= detailWindowRows(detail, model: model).count { row = 0 }
    }

    private func handle(_ stroke: KeyStroke, from windowID: ObjectIdentifier?) -> Bool {
        // Key events are already routed to the key window; matching the window is enough.
        guard let window, windowID == ObjectIdentifier(window),
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              let model, model.unlocked
        else { return false }
        if Keymap.isEscape(stroke) {
            matcher.reset()
            window.close()
            return true
        }
        switch matcher.handle(stroke, in: .detail, keymap: model.keymap, now: ProcessInfo.processInfo.systemUptime) {
        case .pending:
            return true
        case .none:
            return false
        case .action(let action):
            perform(action, model: model)
            return true
        }
    }

    private func perform(_ action: KeyAction, model: AppModel) {
        guard let detail = model.selectedDetail else { return }
        let rows = detailWindowRows(detail, model: model)
        switch action {
        case .moveDown: row = min(row + 1, rows.count - 1)
        case .moveUp: row = max(row - 1, 0)
        case .detailCopyRow: if rows.indices.contains(row) { rows[row].copy() }
        case .detailToggleReveal: model.toggleRevealPassword()
        case .copyCode: model.copyTotp()
        case .copyURL: model.copyURL()
        case .editItem:
            model.prepareEditEntry()
            DetailWindowRegistry.mainWindow?.makeKeyAndOrderFront(nil)
        case .trashItem: model.deleteSelectedEntry()
        default: break
        }
    }

    nonisolated private static func modifiers(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var result: KeyModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        return result
    }
}

/// Reports the hosting NSWindow once the view is placed in one.
private struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> AccessorView {
        let view = AccessorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: AccessorView, context: Context) {
        nsView.onWindow = onWindow
    }

    final class AccessorView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
