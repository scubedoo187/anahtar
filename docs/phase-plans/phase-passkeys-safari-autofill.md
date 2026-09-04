# Safari/macOS AutoFill Provider Feasibility (Passkeys)

Status: evaluation draft

## Question

Can Anahtar be integrated as a Safari WebAuthn credential source via Safari AutoFill / macOS credential providers without first shipping a browser extension?

## Current evidence snapshot

- This project currently has native passkey creation/signing in Rust and local approval UX in Swift.
- Browser integration is currently planned around native messaging hosts (Chrome/Firefox).
- No macOS App Extension target or AutoFill provider is present today.

## Feasibility dimensions

### Technical feasibility

1. **Platform availability**
   - AutoFill providers require a credential provider extension and an app extension lifecycle.
   - Likely requires iOS/iCloud/ASCredentialProvider integration patterns not yet present in Anahtar.

2. **Credential model fit**
   - Passkey UX in Safari leans on platform-level APIs (e.g., credential provider services) with specific entitlement and UX expectations.
   - Anahtar’s current Rust-signature flow is compatible, but would need adaptation to ASCredentialProvider request/response envelopes.

3. **Approval UX**
   - Anahtar policy requires explicit per-assertion approval.
   - Need to decide whether AutoFill UX can safely surface the same explicit confirmation before each signature.

4. **Packaging complexity**
   - Requires app + app extension entitlements, signing, notarization, and distribution updates.
   - Adds build/test matrix for macOS sandboxed extension environments.

### Security/risk dimension

- Strong: local private key stays in KDBX protected field.
- Risk: broader credential-provider attack surface if entitlement and extension IDs are misconfigured.
- UX risk: bypassing existing explicit approval path if delegated to Safari-level chooser.

### Operational feasibility

- Requires new build artifacts and release pipeline changes.
- New test matrix: macOS versions, Safari versions, and extension runtime behavior.
- Possibly higher support burden than native messaging MVP.

## Recommendation

1. De-prioritize for initial phase.
2. Keep this as a separate later milestone after:
   - local signing harness is stable,
   - Chrome/Firefox native messaging flow is implemented,
   - approval semantics are proven in real browser assertions.
3. Re-open with prototype once the above passes and a clear threat model for AutoFill delegation is written.

## Packaging checklist (if implemented later)

- [ ] Add app extension target with required entitlements.
- [ ] Add secure host/extension signing and notarization path.
- [ ] Define AutoFill extension message envelope and verify signing fields.
- [ ] Add explicit user consent hook in Anahtar app for provider-originated requests.
- [ ] Add fallback/feature-flag path for environments without Safari provider support.
- [ ] Add release notes for manual migration + extension trust expectations.
