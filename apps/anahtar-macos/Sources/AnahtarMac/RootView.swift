import SwiftUI
import AnahtarPasswordGenerator

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if model.unlocked {
                splitView
            } else {
                UnlockView()
            }
        }
        .overlay(alignment: .topTrailing) {
            if let toast = model.toastMessage {
                ToastView(message: toast)
                    .padding(.top, 16)
                    .padding(.trailing, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.unlocked, let idleLockStatus = model.idleLockStatus {
                Label(idleLockStatus, systemImage: "lock.clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.regularMaterial)
                    .clipShape(Capsule())
                    .padding(12)
                    .accessibilityLabel(idleLockStatus)
            }
        }
        .sheet(isPresented: $model.showAuditWindow) {
            AuditResultsWindow()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showPasskeyApprovalSheet) {
            PasskeyApprovalSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showCreateVaultSheet) {
            CreateVaultSheet()
                .environmentObject(model)
        }
        .animation(.easeOut(duration: 0.18), value: model.toastMessage)
        .modifier(DetailWindowOpener())
    }

    private var splitView: some View {
        NavigationSplitView {
            GroupListView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } detail: {
            EntryListView()
        }
        .background(
            KeyEventMonitorView(active: true) { event, window in
                model.handleMainWindowKey(event, window: window)
            }
            .frame(width: 0, height: 0)
        )
    }

}



private struct KeyEventMonitorView: NSViewRepresentable {
    var active: Bool
    /// Called only for key events aimed at the window hosting this view.
    let handler: (NSEvent, NSWindow) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.view = nsView
        context.coordinator.handler = handler
        context.coordinator.setActive(active)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.setActive(false)
    }

    @MainActor
    final class Coordinator {
        var handler: ((NSEvent, NSWindow) -> Bool)?
        weak var view: NSView?
        private var monitor: Any?

        func setActive(_ active: Bool) {
            if active, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    let consumed = MainActor.assumeIsolated { () -> Bool in
                        guard let self, let window = self.view?.window, (event.window ?? NSApp.keyWindow) === window else { return false }
                        return self.handler?(event, window) == true
                    }
                    return consumed ? nil : event
                }
            } else if !active, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

struct ToastView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.callout)
            .lineLimit(3)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 420, alignment: .leading)
            .background(.regularMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(radius: 8, y: 3)
    }
}

struct UnlockView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var commandLine = CommandLineToolModel.shared
    @AppStorage(CommandLineToolModel.cardDismissedKey) private var cliCardDismissed = false
    @FocusState private var passwordFocused: Bool
    @State private var showMoreOptions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if let logo = Bundle.module.image(forResource: "Logo") {
                    Image(nsImage: logo)
                        .resizable()
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                }
                Text("Anahtar")
                    .font(.largeTitle)
                    .fontWeight(.bold)
            }
            Text(L10n.text("unlock.subtitle"))
                .foregroundStyle(.secondary)
            if !cliCardDismissed, commandLine.bundledCli != nil, !commandLine.isInstalled || commandLine.message != nil {
                cliCard
            }

            LabeledContent(L10n.text("unlock.vault_file")) {
                HStack {
                    TextField(L10n.text("unlock.vault_placeholder"), text: $model.vaultPath)
                    Button(L10n.text("unlock.choose")) { model.chooseVault() }
                }
            }
            DisclosureGroup(L10n.text("unlock.more_options"), isExpanded: $showMoreOptions) {
                LabeledContent(L10n.text("unlock.key_file")) {
                    HStack {
                        TextField(L10n.text("unlock.key_placeholder"), text: $model.keyFilePath)
                        Button(L10n.text("unlock.choose")) { model.chooseKeyFile() }
                    }
                }
                .padding(.top, 6)
            }
            LabeledContent(L10n.text("unlock.password")) {
                SecureField(L10n.text("unlock.password_placeholder"), text: $model.masterPassword)
                    .focused($passwordFocused)
                    .onSubmit { model.unlockVault() }
            }
            HStack {
                Button(L10n.text("unlock.open")) { model.unlockVault() }
                    .keyboardShortcut(.return, modifiers: [])
                    .disabled(model.backendBusy)
                Button(L10n.text("unlock.new")) { model.prepareCreateVault() }
                if model.backendBusy {
                    ProgressView().controlSize(.small)
                }
            }

            if !model.recentVaults.isEmpty {
                Divider()
                HStack {
                    Text(L10n.text("unlock.recent"))
                        .font(.headline)
                    Spacer()
                    Button(L10n.text("unlock.clear_recent")) { model.clearRecentVaults() }
                        .buttonStyle(.borderless)
                }
                VStack(spacing: 0) {
                    ForEach(model.recentVaults) { recent in
                        Button {
                            model.selectRecentVault(recent)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(recent.displayName)
                                    .fontWeight(.semibold)
                                HStack(spacing: 6) {
                                    Text(L10n.format("unlock.saved_in", recent.locationName))
                                    if recent.keyFilePath != nil {
                                        Text("·")
                                        Text(L10n.text("unlock.uses_key_file"))
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            showMoreOptions = !model.keyFilePath.isEmpty
            commandLine.refresh()
            requestPasswordFocus()
        }
        .onChange(of: model.keyFilePath) { newValue in
            if !newValue.isEmpty { showMoreOptions = true }
        }
        .onChange(of: model.unlockPasswordFocusRequest) { _ in
            requestPasswordFocus()
        }
    }

    private var cliCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "terminal")
                    .accessibilityHidden(true)
                Text(L10n.text("cli.card_title"))
                    .fontWeight(.semibold)
                Spacer()
                if !commandLine.isInstalled {
                    Button(L10n.text("cli.install")) { commandLine.install() }
                        .disabled(commandLine.busy)
                }
                Button {
                    cliCardDismissed = true
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.text("cli.card_dismiss"))
                .help(L10n.text("cli.card_dismiss"))
            }
            if commandLine.message == nil {
                Text(commandLine.statusText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            CommandLineResultView(commandLine: commandLine)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func requestPasswordFocus() {
        passwordFocused = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            passwordFocused = true
        }
    }
}

struct CreateVaultSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("create.title"))
                .font(.title2)
                .fontWeight(.semibold)
            Text(L10n.text("create.subtitle"))
                .foregroundStyle(.secondary)

            LabeledContent(L10n.text("create.location")) {
                Text(model.newVaultPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            PasswordGeneratorField(
                label: L10n.text("create.password"),
                placeholder: L10n.text("create.password_placeholder"),
                text: Binding(
                    get: { model.newVaultPassword },
                    set: { model.noteNewVaultPasswordEdited($0) }
                ),
                draft: $model.newVaultPasswordDraft,
                options: Binding(
                    get: { model.passwordGeneratorOptions },
                    set: { model.setPasswordGeneratorOptions($0) }
                ),
                scopeNote: L10n.text("password.default_rule_note"),
                generate: model.generateNewVaultPassword,
                copy: model.copyNewVaultPasswordCandidate
            )
            LabeledContent(L10n.text("create.confirm")) {
                SecureField(L10n.text("create.confirm_placeholder"), text: Binding(
                    get: { model.newVaultPasswordConfirmation },
                    set: { model.noteNewVaultPasswordConfirmationEdited($0) }
                ))
                .onSubmit { model.createVault() }
            }

            Text(L10n.text("create.recovery_warning"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.newVaultUsedGenerator {
                Toggle(L10n.text("create.recovery_acknowledgment"), isOn: $model.newVaultRecoveryAcknowledged)
                    .toggleStyle(.checkbox)
            }

            if let error = model.newVaultError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(L10n.text("common.cancel")) { model.cancelCreateVault() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("create.action")) { model.createVault() }
                    .keyboardShortcut(.return, modifiers: [])
                    .disabled(
                        model.backendBusy
                            || model.newVaultPassword.isEmpty
                            || model.newVaultPasswordConfirmation.isEmpty
                            || (model.newVaultUsedGenerator && !model.newVaultRecoveryAcknowledged)
                    )
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 600)
        .interactiveDismissDisabled()
    }
}

struct GroupListView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.text("folders.title"))
                    .font(.headline)
                Spacer()
                Button("＋") { model.addGroupPrompt() }
                    .help(L10n.text("folders.add"))
                    .accessibilityLabel(L10n.text("folders.add"))
                Button(L10n.text("folders.rename")) { model.renameSelectedGroupPrompt() }
                    .disabled(model.selectedGroup == nil)
                Button(L10n.text("folders.delete")) { model.deleteSelectedGroup() }
                    .disabled(model.selectedGroup == nil)
                if model.isRecycleBinSelected {
                    Button(L10n.text("folders.empty_bin")) { model.emptyRecycleBin() }
                        .disabled(model.recycleBinEntryCount == 0)
                }
            }
            .buttonStyle(.borderless)
            .padding(8)
            Divider()
            List(selection: $model.selectedGroupSelection) {
                Text(L10n.format("folders.all_items", model.allItemsCount))
                    .tag(GroupSelection.allEntries)
                ForEach(model.groups.compactMap { groupView($0) }, id: \.path) { group in
                    Text("\(group.name) (\(group.count))")
                        .padding(.leading, CGFloat(group.depth * 10))
                        .tag(GroupSelection.group(group.path))
                }
            }
            .listStyle(.sidebar)
            .simultaneousGesture(TapGesture().onEnded { model.focus = .groups })
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(model.focus == .groups ? Color.accentColor : Color.clear)
                    .frame(width: 3)
            }
        }
    }

    private func groupView(_ group: GroupSummary) -> (path: String, name: String, depth: Int, count: Int)? {
        let path = model.normalizeGroupPath(group.path)
        guard !path.isEmpty else { return nil }
        let name = group.name.isEmpty ? path.split(separator: "/").last.map(String.init) ?? path : group.name
        let depth = max(path.split(separator: "/").count - 1, 0)
        let count = model.entries.filter { entry in
            let entryPath = model.normalizeGroupPath(entry.group_path)
            return entryPath == path || entryPath.hasPrefix("\(path)/")
        }.count
        return (path, name, depth, count)
    }
}
struct EntryListView: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ZStack(alignment: .trailing) {
                    TextField(L10n.text("items.search_placeholder"), text: $model.searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .focused($searchFocused)
                        .onSubmit { model.search() }
                        .onChange(of: model.searchQuery) { _ in model.updateSearchResults() }

                    if !model.searchQuery.isEmpty {
                        Button {
                            model.resetList()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text("items.clear_search"))
                        .accessibilityLabel(L10n.text("items.clear_search"))
                        .padding(.trailing, 6)
                    }
                }
                Button(L10n.text("items.search")) { model.search() }
            }
            .padding(8)
            Divider()
            HStack(spacing: 8) {
                Button("＋") { model.prepareAddEntry() }
                    .help(L10n.text("items.add"))
                    .accessibilityLabel(L10n.text("items.add"))
                // Mouse path for e / dd; these lived in the removed detail pane.
                Button("✎") { model.prepareEditEntry() }
                    .help(L10n.text("detail.edit"))
                    .accessibilityLabel(L10n.text("detail.edit"))
                    .disabled(model.selectedDetail == nil)
                Button("⌫") { model.deleteSelectedEntry() }
                    .help(L10n.text("detail.trash"))
                    .accessibilityLabel(L10n.text("detail.trash"))
                    .disabled(model.selectedEntryID == nil)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.filteredEntries) { entry in
                            entryRow(entry).id(entry.id)
                        }
                    }
                }
                .onChange(of: model.selectedEntryID) { id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
        .onAppear { searchFocused = model.focus == .search }
        .onChange(of: model.focus) { focus in
            searchFocused = focus == .search
        }
        .onChange(of: searchFocused) { focused in
            if focused {
                model.focus = .search
            } else if model.focus == .search {
                model.focus = .items
            }
        }
        .sheet(isPresented: $model.showAddEntrySheet) {
            AddEntrySheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showEditEntrySheet) {
            EditEntrySheet()
                .environmentObject(model)
        }
    }

    private func entryRow(_ entry: EntrySummary) -> some View {
        VStack(spacing: 0) {
            Button {
                model.selectEntry(entry.id)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title ?? L10n.text("common.untitled"))
                        .fontWeight(model.selectedEntryID == entry.id ? .semibold : .regular)
                    if !entrySubtitle(entry).isEmpty {
                        Text(entrySubtitle(entry))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background(entryBackground(entry))
            }
            .buttonStyle(.plain)
            Divider()
        }
    }

    private func entrySubtitle(_ entry: EntrySummary) -> String {
        [entry.username, entry.url]
            .compactMap { value in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            .joined(separator: " · ")
    }

    private func entryBackground(_ entry: EntrySummary) -> Color {
        if model.selectedEntryID == entry.id {
            return Color.accentColor.opacity(model.focus == .items ? 0.22 : 0.12)
        }
        return Color.clear
    }
}

private struct PasswordGeneratorField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    @Binding var draft: PasswordDraftState
    @Binding var options: PasswordGeneratorOptions
    let scopeNote: String
    let generate: () -> Void
    let copy: () -> Void
    @State private var showOptions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(label) {
                HStack(spacing: 8) {
                    if draft.isRevealed {
                        TextField(placeholder, text: $text)
                    } else {
                        SecureField(placeholder, text: $text)
                    }
                    Button(draft.isRevealed ? L10n.text("password.hide") : L10n.text("password.show")) {
                        draft.toggleReveal()
                    }
                    .disabled(text.isEmpty)
                }
            }

            HStack(spacing: 8) {
                Button(
                    draft.generatedOptions == nil
                        ? L10n.text("password.generate")
                        : L10n.text("password.generate_again")
                ) {
                    generate()
                }
                Button(L10n.text("password.copy")) {
                    copy()
                }
                .disabled(text.isEmpty)
                Button(L10n.text("password.options")) {
                    showOptions = true
                }
                .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                    PasswordGeneratorOptionsView(options: $options, scopeNote: scopeNote)
                        .padding(16)
                        .frame(width: 290)
                }
            }
            .buttonStyle(.borderless)

            if let generatedOptions = draft.generatedOptions {
                Text(generatedSummary(generatedOptions))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(nextSummary(options))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = draft.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func generatedSummary(_ options: PasswordGeneratorOptions) -> String {
        L10n.format("password.generated_summary", options.length)
    }

    private func nextSummary(_ options: PasswordGeneratorOptions) -> String {
        L10n.format("password.next_summary", options.length)
    }
}

private struct PasswordGeneratorOptionsView: View {
    @Binding var options: PasswordGeneratorOptions
    let scopeNote: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("password.options_title"))
                .font(.headline)
            Text(scopeNote)
                .font(.caption)
                .foregroundStyle(.secondary)
            Stepper(
                L10n.format("password.length", options.length),
                value: optionBinding(\.length),
                in: 12...64
            )
            Toggle(L10n.text("password.include_numbers"), isOn: optionBinding(\.includeDigits))
            Toggle(L10n.text("password.include_symbols"), isOn: optionBinding(\.includeSymbols))
            Toggle(L10n.text("password.exclude_ambiguous"), isOn: optionBinding(\.excludeAmbiguous))
            if (12...14).contains(options.length) {
                Text(L10n.text("password.short_note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(L10n.text("password.use_defaults")) {
                options = .defaults
            }
        }
    }

    private func optionBinding<Value>(_ keyPath: WritableKeyPath<PasswordGeneratorOptions, Value>) -> Binding<Value> {
        Binding(
            get: { options[keyPath: keyPath] },
            set: { newValue in
                var updated = options
                updated[keyPath: keyPath] = newValue
                options = updated
            }
        )
    }
}

struct AddEntrySheet: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("items.new_title"))
                .font(.title2)
                .fontWeight(.semibold)
            Picker(L10n.text("items.folder"), selection: $model.newEntryGroup) {
                ForEach(model.availableEntryGroupPaths, id: \.self) { path in
                    Text(path).tag(path)
                }
            }
            LabeledContent(L10n.text("items.title")) {
                TextField(L10n.text("items.title"), text: $model.newEntryTitle)
                    .focused($titleFocused)
            }
            LabeledContent(L10n.text("items.username")) {
                TextField(L10n.text("items.username"), text: $model.newEntryUsername)
            }
            PasswordGeneratorField(
                label: L10n.text("items.password"),
                placeholder: L10n.text("items.password"),
                text: Binding(
                    get: { model.newEntryPassword },
                    set: { model.noteNewEntryPasswordEdited($0) }
                ),
                draft: $model.newEntryPasswordDraft,
                options: Binding(
                    get: { model.newEntryPasswordGeneratorOptions },
                    set: { model.setNewEntryPasswordGeneratorOptions($0) }
                ),
                scopeNote: L10n.text("password.item_rule_note"),
                generate: model.generateNewEntryPassword,
                copy: model.copyNewEntryPasswordCandidate
            )
            LabeledContent(L10n.text("items.website")) {
                TextField(L10n.text("items.website"), text: $model.newEntryURL)
            }
            LabeledContent(L10n.text("items.notes")) {
                TextField(L10n.text("items.notes"), text: $model.newEntryNotes)
            }

            if let error = model.newEntryError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(L10n.text("common.cancel")) { model.cancelAddEntry() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("common.save")) { model.saveNewEntry() }
                    .keyboardShortcut(.return, modifiers: [])
                    .disabled(!model.canSaveNewEntry)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled()
        .onAppear { titleFocused = true }
        .onChange(of: model.newEntryGroup) { _ in model.newEntryError = nil }
        .onChange(of: model.newEntryTitle) { _ in model.newEntryError = nil }
    }
}

struct EditEntrySheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("items.edit_title"))
                .font(.title2)
                .fontWeight(.semibold)
            Text(L10n.text("items.keep_password"))
                .foregroundStyle(.secondary)
            TextField(L10n.text("items.folder"), text: $model.editEntryGroup)
            TextField(L10n.text("items.title"), text: $model.editEntryTitle)
            TextField(L10n.text("items.username"), text: $model.editEntryUsername)
            PasswordGeneratorField(
                label: L10n.text("items.password"),
                placeholder: L10n.text("items.password"),
                text: Binding(
                    get: { model.editEntryPassword },
                    set: { model.noteEditEntryPasswordEdited($0) }
                ),
                draft: $model.editEntryPasswordDraft,
                options: Binding(
                    get: { model.editEntryPasswordGeneratorOptions },
                    set: { model.setEditEntryPasswordGeneratorOptions($0) }
                ),
                scopeNote: L10n.text("password.item_rule_note"),
                generate: model.generateEditEntryPassword,
                copy: model.copyEditEntryPasswordCandidate
            )
            TextField(L10n.text("items.website"), text: $model.editEntryURL)
            TextField(L10n.text("items.notes"), text: $model.editEntryNotes)
            HStack {
                Button(L10n.text("common.save")) { model.saveEditedEntry() }
                    .keyboardShortcut(.return, modifiers: [])
                Button(L10n.text("common.cancel")) { model.cancelEditEntry() }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled()
    }
}


struct AuditResultsWindow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("security.title"))
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text(L10n.text("security.subtitle"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.text("common.close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()

            if model.auditFindings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "checkmark.shield")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(L10n.text("security.none"))
                        .font(.headline)
                }
                .padding(20)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.auditFindings) { finding in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(finding.userFacingKind)
                                        .font(.caption)
                                        .fontWeight(.bold)
                                        .textCase(.uppercase)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(finding.group_path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text(finding.title ?? L10n.text("common.untitled"))
                                    .fontWeight(.semibold)
                                Text(finding.userFacingMessage)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(minWidth: 620, minHeight: 420)
    }
}


struct PasskeyApprovalSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let passkey = model.selectedPasskeyForSign {
                HStack {
                    Text(L10n.text("browser_signin.approval_title"))
                        .font(.title2)
                        .fontWeight(.semibold)
                    Spacer()
                    Button(L10n.text("common.cancel")) {
                        model.cancelPasskeyAssertion()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                Text(L10n.text("browser_signin.approval_message"))
                    .foregroundStyle(.secondary)
                LabeledContent(L10n.text("browser_signin.account")) {
                    Text(passkey.user_name)
                }
                LabeledContent(L10n.text("browser_signin.website")) {
                    Text(model.passkeyOrigin.isEmpty ? passkey.rp_id : model.passkeyOrigin)
                        .textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    Button(L10n.text("browser_signin.approve")) {
                        model.confirmPasskeyAssertion()
                    }
                    .keyboardShortcut(.return, modifiers: [])
                }
                .padding(.top, 8)
            } else {
                Text(L10n.text("browser_signin.no_account"))
                HStack {
                    Spacer()
                    Button(L10n.text("common.close")) {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
            Spacer()
        }
        .padding(16)
        .frame(minWidth: 420, minHeight: 240)
    }
}

struct DetailAttributeRow<Actions: View>: View {
    let label: String
    let value: String
    let copy: () -> Void
    let onFocus: () -> Void
    let actions: Actions
    @State private var focused = false

    init(
        label: String,
        value: String,
        copy: @escaping () -> Void,
        onFocus: @escaping () -> Void,
        @ViewBuilder actions: () -> Actions
    ) {
        self.label = label
        self.value = value
        self.copy = copy
        self.onFocus = onFocus
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 90, alignment: .leading)
                Text(value)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    actions
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 4)
            .background(focused ? Color.accentColor.opacity(0.14) : Color.clear)
            .contentShape(Rectangle())
            .focusable(true)
            .onTapGesture(count: 1) {
                focused = true
                onFocus()
            }
            .onTapGesture(count: 2) { copy() }
            Divider()
        }
    }
}
