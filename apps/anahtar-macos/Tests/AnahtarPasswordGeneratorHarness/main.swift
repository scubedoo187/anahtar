import Foundation
import AnahtarPasswordGenerator

@main
struct AnahtarPasswordGeneratorHarness {
    static func main() {
        var draft = PasswordDraftState()
        expect(!draft.requiresReplacementConfirmation, "an empty draft must not require replacement confirmation")

        draft.generated(with: .defaults)
        expect(draft.generatedOptions == .defaults, "generated drafts must retain options metadata")
        expect(!draft.isRevealed, "generation must conceal the candidate")

        draft.toggleReveal()
        expect(draft.isRevealed, "reveal toggle must reveal the candidate")
        draft.userEdited(hasValue: true)
        expect(draft.requiresReplacementConfirmation, "manual edits must require replacement confirmation")
        expect(draft.generatedOptions == nil, "manual edits must remove generated metadata")

        draft.failed(with: "safe error")
        expect(draft.error == "safe error", "a failure must be visible inline")
        draft.clear()
        expect(draft == PasswordDraftState(), "cleanup must remove draft metadata and errors")

        let suiteName = "AnahtarPasswordGeneratorHarness"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        expect(PasswordGeneratorPreferences.load(from: defaults) == .defaults, "missing preferences must default")
        let saved = PasswordGeneratorOptions(length: 24, includeDigits: false, includeSymbols: true, excludeAmbiguous: true)
        PasswordGeneratorPreferences.save(saved, to: defaults)
        expect(PasswordGeneratorPreferences.load(from: defaults) == saved, "valid options must round-trip")
        defaults.set(Data("{}".utf8), forKey: "AnahtarPasswordGeneratorOptions")
        expect(PasswordGeneratorPreferences.load(from: defaults) == .defaults, "partial preferences must default atomically")

        print("AnahtarPasswordGeneratorHarness: 11 passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }
}
