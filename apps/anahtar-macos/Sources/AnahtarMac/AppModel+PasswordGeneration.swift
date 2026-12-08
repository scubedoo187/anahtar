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

// Password generator rules and draft password handling for item and vault sheets.
extension AppModel {
    func setNewEntryPasswordGeneratorOptions(_ options: PasswordGeneratorOptions) {
        guard options.isValidForUI else { return }
        newEntryPasswordGeneratorOptions = options
    }

    func setEditEntryPasswordGeneratorOptions(_ options: PasswordGeneratorOptions) {
        guard options.isValidForUI else { return }
        editEntryPasswordGeneratorOptions = options
    }

    func noteNewEntryPasswordEdited(_ value: String) {
        newEntryPassword = value
        newEntryPasswordDraft.userEdited(hasValue: !value.isEmpty)
    }

    func noteEditEntryPasswordEdited(_ value: String) {
        editEntryPassword = value
        editEntryPasswordDraft.userEdited(hasValue: !value.isEmpty)
    }

    func noteNewVaultPasswordEdited(_ value: String) {
        newVaultPassword = value
        newVaultPasswordDraft.userEdited(hasValue: !value.isEmpty)
        newVaultRecoveryAcknowledged = false
    }

    func noteNewVaultPasswordConfirmationEdited(_ value: String) {
        newVaultPasswordConfirmation = value
        newVaultConfirmationWasEdited = !value.isEmpty
        newVaultRecoveryAcknowledged = false
    }

    func generateNewEntryPassword() {
        guard confirmPasswordReplacementIfNeeded(newEntryPasswordDraft) else { return }
        generatePassword(options: newEntryPasswordGeneratorOptions) { [weak self] generated, options in
            self?.newEntryPassword = generated
            self?.newEntryPasswordDraft.generated(with: options)
        } onFailure: { [weak self] message in
            self?.newEntryPasswordDraft.failed(with: message)
        }
    }

    func generateEditEntryPassword() {
        guard confirmPasswordReplacementIfNeeded(editEntryPasswordDraft) else { return }
        generatePassword(options: editEntryPasswordGeneratorOptions) { [weak self] generated, options in
            self?.editEntryPassword = generated
            self?.editEntryPasswordDraft.generated(with: options)
        } onFailure: { [weak self] message in
            self?.editEntryPasswordDraft.failed(with: message)
        }
    }

    func generateNewVaultPassword() {
        let needsReplacementConfirmation = newVaultPasswordDraft.requiresReplacementConfirmation
            || newVaultConfirmationWasEdited
        if needsReplacementConfirmation, !confirm(
            title: L10n.text("password.replace_title"),
            message: L10n.text("password.replace_message")
        ) {
            return
        }
        generatePassword(options: passwordGeneratorOptions) { [weak self] generated, options in
            guard let self else { return }
            self.newVaultPassword = generated
            self.newVaultPasswordConfirmation = generated
            self.newVaultPasswordDraft.generated(with: options)
            self.newVaultConfirmationWasEdited = false
            self.newVaultUsedGenerator = true
            self.newVaultRecoveryAcknowledged = false
        } onFailure: { [weak self] message in
            self?.newVaultPasswordDraft.failed(with: message)
        }
    }

    func copyNewEntryPasswordCandidate() {
        copyDraftPassword(newEntryPassword)
    }

    func copyEditEntryPasswordCandidate() {
        copyDraftPassword(editEntryPassword)
    }

    func copyNewVaultPasswordCandidate() {
        copyDraftPassword(newVaultPassword)
    }

    private func copyDraftPassword(_ value: String) {
        guard !value.isEmpty else { return }
        copyWithOwnedClear(value, label: L10n.text("copy.password"))
    }

    private func generatePassword(
        options: PasswordGeneratorOptions,
        onSuccess: (String, PasswordGeneratorOptions) -> Void,
        onFailure: (String) -> Void
    ) {
        do {
            let generated = try backend.generatePassword(PasswordGeneratorFfiRequest(
                length: options.length,
                include_digits: options.includeDigits,
                include_symbols: options.includeSymbols,
                exclude_ambiguous: options.excludeAmbiguous
            ))
            onSuccess(generated.password, options)
        } catch {
            onFailure(error.localizedDescription)
        }
    }

    private func confirmPasswordReplacementIfNeeded(_ draft: PasswordDraftState) -> Bool {
        guard draft.requiresReplacementConfirmation else { return true }
        return confirm(
            title: L10n.text("password.replace_title"),
            message: L10n.text("password.replace_message")
        )
    }
}
