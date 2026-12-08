# macOS native Password AutoFill provider

## Objective

Make Anahtar appear in the macOS Password AutoFill provider list for Safari and other apps that support Apple's credential-provider extension, while keeping Rust as the KDBX authority and keeping browser sign-in disabled in normal unsigned releases.

This is distinct from the Chrome/Firefox extension path. Chrome and Firefox browser-field filling remain separate work and must not be described as native macOS AutoFill support.

## Verified platform model

Apple supports third-party password managers through an AuthenticationServices Credential Provider Extension. The extension receives website/app service identifiers, presents credential choices, and returns an `ASPasswordCredential` only after the user selects one. Credential identities can be published separately so the system can index website and username metadata without storing passwords in the index.

Sources:

- [Apple Platform Security — Credential provider extensions](https://support.apple.com/guide/security/credential-provider-extensions-sec6319ac7b9/web)
- [ASCredentialProviderViewController](https://developer.apple.com/documentation/authenticationservices/ascredentialproviderviewcontroller/)
- [AutoFill Credential Provider entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.authentication-services.autofill-credential-provider)
- [prepareCredentialList(for:)](https://developer.apple.com/documentation/authenticationservices/ascredentialproviderviewcontroller/preparecredentiallist(for:))
- [provideCredentialWithoutUserInteraction(for:)](https://developer.apple.com/documentation/authenticationservices/ascredentialproviderviewcontroller/providecredentialwithoutuserinteraction(for:)-3mo23)
- [1Password macOS AutoFill](https://support.1password.com/macos-autofill/)

## Non-goals

- Do not attempt to insert Anahtar into Chrome's private/native password-manager list.
- Do not monkey-patch page JavaScript or `navigator.credentials`.
- Do not unlock a vault silently from the extension.
- Do not put passwords in `ASCredentialIdentityStore`, shared preferences, logs, diagnostics, or the browser extension.
- Do not enable the feature in normal unsigned alpha builds.
- Do not move KDBX parsing, password verification, or protected-field handling into Swift.
- Do not support subdomain matching until the existing exact host/RP policy is deliberately revised.

## Architecture decision

The extension cannot read `AppModel.sessionPassword` directly. It must use the production signed per-user XPC broker boundary already specified in `plans/passkey-xpc-production-boundary.md`.

```text
Safari / compatible app
  │ macOS Password AutoFill
  ▼
AnahtarCredentialProvider.appex
  - AuthenticationServices UI
  - receives service identifiers and selected identity
  - holds no vault password or KDBX state
  ▼ signed XPC broker
  - authenticated app/extension identity
  - bounded request/response only
  ▼ unlocked Anahtar app
  - owns session and approval policy
  - asks Rust for exact candidate metadata or one selected password
  ▼ Rust core/FFI
  - opens KDBX and returns safe data
```

The extension may return one selected username/password to the operating system because that is the purpose of the credential-provider API. It must never receive the master password, key-file contents, passkey private key, session token, or raw KDBX errors.

## Data contracts

Add a dedicated `AnahtarAutoFill` protocol module rather than reusing passkey assertion payloads.

### Candidate listing request

```text
AutoFillListRequest
- request_id: bounded random identifier
- service_kind: domain | url
- identifiers: all domain/URL identifiers supplied by AuthenticationServices for this request
- The first release accepts only domain/URL service identifiers and canonicalizes each to an exact host. Native app-specific identifiers are deferred until an actual target app supplies a reviewed mapping.
- The extension does not provide a generation value. The broker attaches and validates its current registration generation before forwarding.
```

### Candidate listing response

```text
AutoFillCandidate
- identity_record_id: opaque stable identifier for the credential identity store
- service_identifier: exact host or app identifier
- user: username/email displayed by the OS
- display_name: safe item title, only if the API surface supports it
```

No password is present in candidate responses.

### Selected credential request

```text
AutoFillProvideRequest
- request_id: bounded random identifier
- identity_record_id: opaque identifier
- identity_service_kind: domain | url
- identity_service_identifier: exact domain or URL stored in the selected ASPasswordCredentialIdentity
- interactive: Bool
```

The provide callbacks receive the selected identity, not an independent current-page host. Therefore the app treats the selected identity's service identifier as the authorization binding and verifies that it matches the identity record's stored exact host. The list callback checks every supplied service identifier; it returns only candidates matching an exact host in the safe request set. If the set cannot be canonicalized safely, it returns no candidates. The broker attaches its current registration generation; the extension never invents or persists one.

Separately, each identity record is bound in the app to a random, session-scoped vault-session nonce and the current broker registration generation. A broker restart, vault change, or lock invalidates the mapping and creates new opaque record IDs before republication. An old system-index record can therefore never alias a new session mapping.

Response is either:

- selected username + password, only for the selected identity; or
- `locked`, `not_found`, `stale_identity`, `user_interaction_required`, `app_unavailable`, or generic failure.

All payload sizes, strings, and deadlines are bounded. The extension maps internal errors to plain user-facing messages and never renders backend text.

## Build-system prerequisite

The current project is a Swift Package plus a hand-built `.app`; it has no Xcode project or extension target. Before implementing the provider UI, create a reproducible extension packaging path.

### Preferred path

Add a small Xcode project/workspace or an equivalent checked-in build description containing:

- host application target `Anahtar`;
- app-extension target `AnahtarCredentialProvider`;
- shared Swift protocol target;
- Rust FFI linkage for the host only, not the extension;
- extension embedded at `Anahtar.app/Contents/PlugIns/AnahtarCredentialProvider.appex`.

Keep the existing SwiftPM build for the app and harnesses only if the new packaging path can reproduce the same release app; otherwise migrate the app bundle build to one canonical path instead of maintaining two divergent packagers.

### Bundle requirements to verify

- Extension target subclasses `ASCredentialProviderViewController`.
- Extension `Info.plist` declares `NSExtensionPointIdentifier = com.apple.authentication-services-credential-provider-ui`.
- The AutoFill Credential Provider entitlement is enabled on both host app and extension:
  `com.apple.developer.authentication-services.autofill-credential-provider = true`.
- Final bundle identifiers, Team ID, keychain/app-group choices, and XPC Mach-service names come from the production signing configuration; do not invent production identifiers in source.
- App extension signing occurs before host-app signing.
- Unsigned local packaging may be used only as a development spike; it must not be presented as a functioning production AutoFill provider.

## Delivery slices

### Slice 0 — platform and packaging spike

1. Confirm the intended minimum macOS version for AuthenticationServices on macOS 13 and later, including whether the first supported release must be macOS 14 to match current vendor behavior.
2. Build a no-secrets provider extension that displays a fixed test candidate and completes an `ASPasswordCredential` request in a disposable test app/Safari fixture.
3. Verify extension discovery, provider enablement in **System Settings → General → AutoFill & Passwords**, selection, cancellation, and completion.
4. Decide whether the canonical build should remain SwiftPM-plus-packaging or move to an Xcode project. Record the decision before adding production behavior.
5. Add bundle inspection checks to reject missing extension point, entitlement, embedded extension, or wrong bundle identifiers.

Exit gate: a clean-machine local spike proves the extension is discovered and can return a fake test credential without any Anahtar vault or real password.

### Slice 1 — broker contract and app endpoint

1. Extend the production XPC boundary with AutoFill list/provide operations, separate from passkey assertion operations.
2. Add request caps, generation checks, timeout/cancellation, broker restart handling, and explicit locked/app-unavailable states.
3. Add app-owned endpoint handlers that call Rust only after validating the request and exact service identifier.
4. For listing, return only safe metadata: exact host and username/item label.
5. For providing, require an explicit provider selection or interactive request; never satisfy a no-UI request by unlocking.
6. Ensure lock, vault change, and app termination invalidate identities and outstanding provider requests.

Exit gate: protocol harness covers valid flow, locked flow, stale identity, wrong host, broker restart, cancellation, oversized payload, and no password/token leakage.

### Slice 2 — Rust-backed identity and credential flow

1. Add a Rust/app read operation that finds entries by exact website host and returns safe candidate metadata.
2. Add a Rust/app selected-entry operation that returns username and password only for the selected opaque entry identity.
3. Reuse existing exact host normalization and protected-field handling; do not duplicate KDBX logic in Swift.
4. Reject ambiguous or stale entry identities and never silently choose among multiple matches. The app, not the extension, owns the mapping from opaque identity record to the active vault-session generation and entry ID.
5. Add tests proving the selected password is absent from list responses, identity records, diagnostics, and errors.

Exit gate: disposable KDBX tests prove exact host matching, multiple-account selection, stale identity rejection, and password retrieval only after selection.

### Slice 3 — real Credential Provider UI

Implement `AnahtarCredentialProviderViewController`:

- `prepareCredentialList(for:)` converts service identifiers into one exact-host list request.
- `provideCredentialWithoutUserInteraction(for:)` returns the selected credential only if the already-unlocked session permits it; otherwise completes with `userInteractionRequired`.
- `prepareInterfaceToProvideCredential(for:)` is the interactive callback. It shows only account/status UI and uses the approved app/broker flow; it must not contain KDBX logic.
- The extension never collects or handles the master password. If the vault is locked, the interactive UI offers **Open Anahtar and unlock** and a separate **Try Again** action. The first action may activate the host app; the second starts a fresh bounded broker request after the user has unlocked. If the user cancels, the extension returns the platform's user-cancelled error. It must not loop by repeatedly returning `userInteractionRequired` from the interactive callback.
- Interactive selection and cancellation paths clear transient state and complete exactly once. No pending provider request carries a master password across the unlock/retry boundary.
- On success, call `completeRequest(withSelectedCredential:completionHandler:)` with one `ASPasswordCredential`.
- On failure, use safe localized messages and an actionable return-to-Anahtar path.

Use exact host matching. A website with no matching item shows no candidate. Multiple matching accounts show usernames for user selection. Never auto-submit forms.

Exit gate: real Safari smoke with disposable credentials, including no-match, one-match, multiple-match, locked, cancel, timeout, lock-during-request, and wrong-host cases.

### Slice 4 — identity-store lifecycle

1. Publish `ASPasswordCredentialIdentity` records only while a vault is unlocked and the provider is enabled.
2. Use exact host service identifiers and random session-scoped opaque record identifiers; never put passwords in identity metadata. Keep the identity-to-vault-session mapping in app memory, not in the system record.
3. Remove or invalidate records on lock, vault change, logout, broker restart, and detected stale generation. Generate a new session nonce and new record IDs after each invalidation; never reuse IDs across sessions.
4. Reconcile identities on every app launch/unlock. After a crash or broker restart, an old system record may remain visually indexed, but the provider must deny it as stale and never return a password until a fresh vault session republishes valid identities.
5. Keep identities limited to supported password items; passkeys and verification codes remain separate features.

Exit gate: identity-store tests prove no password fields, no key-file data, no master-password data, no stale-vault reuse, and correct removal after lock.

### Slice 5 — signed distribution gate

This slice is blocked until Apple Developer ID details and final identifiers are available.

1. Add production entitlements and code-signing requirements for host app, extension, broker, and helper.
2. Sign embedded extension before host app; verify requirements with `codesign -R`.
3. Test provider enablement and operation on a clean macOS machine after notarized installation.
4. Test update, uninstall, lock, broker restart, and rollback without orphaned identities or services.
5. Keep the provider unavailable in unsigned alpha artifacts and show the existing **Coming Soon** state where applicable.

## Privacy and security gates

- Candidate listing never contains passwords.
- The identity store contains only exact domain/URL service identifier, username, and opaque record identifier.
- The selected password exists only in the provider request path long enough to complete the OS request; no application log or persisted cache retains it.
- Locked app returns `userInteractionRequired`/safe locked state; the extension only directs the user to Anahtar and retries after a fresh user action. It never asks the extension to collect or handle the master password.
- The provider never accepts arbitrary page-provided URLs beyond the exact service identifiers supplied by AuthenticationServices.
- No raw backend errors, internal IDs, session tokens, challenges, assertion data, or KDBX paths appear in provider UI or diagnostics.
- All asynchronous callbacks are bounded and complete once, including cancellation and broker invalidation.
- A failed or cancelled fill does not alter vault data.

## Test matrix

### Unit and protocol

- service identifier exact-host normalization;
- no match, one match, multiple matches;
- opaque identity lookup and stale generation;
- locked/app-unavailable/user-interaction-required mapping;
- cancellation, timeout, broker restart, and duplicate callback suppression;
- candidate/list payload never includes password;
- selected response never reaches logs, diagnostics, identity store, or browser extension state.

### Bundle and packaging

- extension point and entitlement presence;
- extension embedded in `Contents/PlugIns`;
- host/extension bundle IDs and signing requirements;
- app-only alpha build rejects or omits provider activation;
- release artifact contains no vault, key file, or session descriptor.

### Real surface

- Safari with exact host and disposable credentials;
- compatible macOS app with a login field;
- provider disabled/enabled by the user;
- locked Anahtar;
- multiple accounts at one host;
- wrong host/subdomain;
- cancel, timeout, app quit, lock during request, and broker restart;
- password returned only after explicit credential selection.

## Current blockers

- Developer ID signing, final Team ID, production bundle identifiers, entitlements, and signed XPC deployment are not available yet.
- The first native provider scope is exact website domain/URL identifiers. Native app-specific service mapping is a later extension once a concrete compatible app and identifier contract are tested.
- Identity IDs are session-scoped, not stable across lock/unlock or broker restart; the system index may retain stale display metadata temporarily, but stale records can never authorize a credential.
- The current SwiftPM hand-built app has no extension target or canonical extension packaging path.
- Real Chrome/Firefox native-list integration is not established by this plan; those browsers require their separate extension path unless they later expose a supported provider API.

## Completion definition

The feature is complete only when a notarized clean-machine build lets a user enable Anahtar in macOS AutoFill settings, select an exact matching account in Safari, receive one credential, and pass all lock/cancel/stale-identity/privacy gates. A local fake-extension spike is not completion.
