import AuthenticationServices
import Foundation

/// Compile-time provider shell for the first native AutoFill slice.
///
/// It is intentionally fail-closed until the signed broker endpoint is wired.
/// This target must not be embedded into the normal alpha app bundle yet.
public final class AnahtarCredentialProviderViewController: ASCredentialProviderViewController {
    public override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        // The production list operation is added only after the signed broker is
        // available. Never show a fabricated credential in a real AutoFill UI.
        cancel(code: 101) // ASExtensionErrorCodeCredentialIdentityNotFound
    }

    public override func provideCredentialWithoutUserInteraction(
        for credentialIdentity: ASPasswordCredentialIdentity
    ) {
        // A locked/unavailable broker must not be confused with a successful
        // fill. The future endpoint will map this to userInteractionRequired.
        cancel(code: 100) // ASExtensionErrorCodeUserInteractionRequired
    }

    public override func prepareInterfaceToProvideCredential(
        for credentialIdentity: ASPasswordCredentialIdentity
    ) {
        // No master-password UI is implemented in the extension. Until the app
        // activation/retry flow is wired, fail closed rather than collecting
        // vault credentials here.
        cancel(code: 100) // ASExtensionErrorCodeUserInteractionRequired
    }

    private func cancel(code: Int) {
        extensionContext.cancelRequest(
            withError: NSError(
                domain: ASExtensionErrorDomain,
                code: code,
                userInfo: nil
            )
        )
    }
}
