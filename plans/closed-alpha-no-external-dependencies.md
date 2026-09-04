# Closed Alpha Readiness — No External Dependency Plan

## Objective

Raise the current unsigned native `.app` from a developer smoke build to a **controlled closed-alpha build** without waiting for Apple Developer ID, notarization, a LaunchAgent broker, or browser-store review.

This plan does **not** claim public-distribution readiness. It removes the implementation gaps that can be closed entirely in this repository and on local macOS/Chrome-for-Testing infrastructure.

## Explicitly excluded blockers

- Developer ID signing, hardened-runtime distribution, notarization, and trusted update delivery.
- Production signed-client XPC broker / LaunchAgent installer.
- Firefox WebAuthn interception until an official equivalent API is verified.
- User-verification-required, WebAuthn extensions, conditional mediation, and multiple eligible credentials until their UX/security policy is designed.

## Priority 0 — make the alpha safe to exercise

### A1. Separate developer smoke output from alpha UI

**Why:** The current popup intentionally displays raw assertion fields for bridge debugging. That is inappropriate for alpha testers even though it does not expose vault secrets.

**Implement:**

- Keep the existing popup as an explicitly named developer smoke surface.
- Add an alpha-facing status view that shows only outcome category, RP ID, and a redacted credential suffix; never display challenge, clientDataJSON, authenticatorData, signature, user handle, session token, or full credential ID.
- Add a build/runtime `development smoke` label and a hard warning that the raw-response inspector is not for normal testing.
- Keep native approval as the sole signing confirmation; no extension setting may suppress it.

**Acceptance:** an alpha tester cannot accidentally copy assertion material from the normal extension UI; the debug inspector requires an intentional developer-only action.

### A2. Add automatic lock policy and visible session state

**Progress:** implemented a five-minute default system-idle policy using read-only CoreGraphics idle duration, bounded by time since unlock so pre-session idle cannot instantly lock a new session. Settings offers 1/5/15/30 minutes plus an explicitly red-warned `Never`; changes apply immediately. The native UI shows a non-secret countdown or disabled state. Auto-lock reuses the explicit lock path, cancelling pending approval, stopping IPC, removing the session descriptor, and clearing session state. `AnahtarIdleLockHarness` covers policy and preference boundaries. DEBUG-only timeout smoke verified ordinary and pending-approval auto-lock; RP received `locked`, descriptor/listener disappeared, and fixture counter remained `2`.

**Why:** Explicit lock exists, but alpha operation needs a defensible idle/session boundary.

**Implement:**

- Add an app-owned inactivity monitor reset by user interaction.
- Lock the vault and stop IPC after the selected idle deadline.
- Show a non-secret countdown/status before automatic lock and never keep an approval sheet alive after it.
- Ensure native host receives `locked`/`app_unavailable`; counters never change.

**Selected alpha default:** five-minute idle deadline; an active approval is cancelled rather than delaying a lock. The user-requested `Never` setting is allowed only with a persistent red warning in Settings.

**Acceptance:** inactivity locks the vault, clears session/UI state, removes descriptor/listener, and rejects a native-host request; keyboard/mouse activity resets only while unlocked.

### A3. Add privacy-safe local diagnostics export

**Progress:** implemented `Copy Privacy-Safe Diagnostics` as a fixed allowlist JSON DTO containing only schema/app/build/platform/architecture, locked state, coarse development transport state, reviewed feature flags, and an optional enum error kind. The DTO has no fields for vault paths, entries, RP/origin, request IDs, tokens, credentials, or assertion material. `AnahtarDiagnosticsHarness` enforces exact keys, bounded public metadata, and secret-sentinel exclusion. A locked release smoke produced the expected privacy-safe JSON.

**Why:** Closed-alpha feedback needs reproducibility without collecting secrets.

**Implement:**

- Add “Copy Diagnostics” to the native app.
- Include app/build version, platform, feature flags, locked/unlocked boolean, coarse transport state, and error kind only.
- Exclude vault path, recent-vault list, username, group/title, RP ID, origin, request ID, token, challenge, clientDataJSON, credential ID, signature, and user handle.
- Add snapshot tests/harness assertions for the redaction contract.

**Acceptance:** an exported diagnostic blob has a documented schema and cannot contain an injected secret sentinel.

## Priority 1 — finish deterministic correctness coverage

### B1. Approval lifecycle harness

**Progress:** implemented `AnahtarPasskeyApprovalLifecycle` and `AnahtarPasskeyApprovalLifecycleHarness`. AppModel now uses the pure lease/phase state machine for external request ownership, and macOS CI runs the harness. Timer/signing integration remains owned by AppModel; the harness verifies the deterministic ownership transitions.

The transport harness already covers local TCP ownership. Extract the A1 approval state transitions into a pure coordinator with an injectable clock and signer/reply fakes.

**Cases:**

- one active owner; second request `request_in_progress`;
- cancel, timeout, lock, and disconnect make zero signer calls;
- success makes one signer call and one response;
- late timer/signer/reply is ignored;
- signing state cannot be cancelled by a later disconnect;
- active approval is cancelled on automatic lock.

Use the same no-XCTest executable-harness pattern and add it to the macOS CI job.

### B2. Fault-injection and KDBX regression corpus

**Progress:** added the self-contained `passkey_regression_corpus` integration suite. It generates and reopens empty/malformed vaults, preserves 128 KiB notes and 64 KiB custom fields through passkey writes, verifies persisted counters, proves validation failure creates no output and leaves the source counter unchanged, and rejects ambiguous same-RP credentials without mutation. Existing core tests separately verify protected private-key fields and cryptographic assertion validity. Process-interruption/fault injection around final replacement remains.

- Generate/copy vault fixtures for empty vault, multiple groups, multiple passkeys for one RP, protected private key, large notes/attributes, malformed passkey metadata, and save/reopen counter persistence.
- Add Rust integration tests for unlock/list/create/assert/save/reopen and failure-without-counter-increment.
- Add process-interruption tests around the write/backup path where existing core abstractions permit it.

**Acceptance:** all alpha-supported KDBX flows are fixture-backed and have a counter/non-secret invariant check.

### B3. CI gate and local alpha preflight

**Progress:** implemented `scripts/alpha-preflight.sh`. It rejects debug timeout overrides, runs workspace tests/example checks, all six Swift harnesses, browser/RP verifier and syntax/manifest gates, builds native host/FFI/release app, scans the binary for debug timeout hooks, and rejects bundled vault/key/session material. A full local run passed.

- Retain the macOS broker/IPC harness job.
- Add approval lifecycle harness, fixture corpus tests, extension adapter tests, shell/manifest preparation tests, and a clean release `.app` build.
- Add `scripts/alpha-preflight.sh`: run deterministic checks, ensure no debug timeout override is present, and print an artifact manifest/checksum.

**Acceptance:** a tester artifact is produced only after every no-interaction gate passes.

## Priority 2 — complete Chrome assertion alpha path

### C1. Native cancellation propagation

**Progress:** implemented a bounded `anahtar.passkey.cancel` message across native host → local IPC transport → AppModel. Cancellation is exact-ID and awaiting-only; the original assertion receives `cancelled`, while the cancellation caller receives an acknowledgement. The Chrome controller and adapter tests cover browser cancel and late native response suppression.

Browser cancellation must terminate the pending native approval before signing.

- Extend the native host/app IPC contract with a bounded cancellation request keyed by the original opaque request ID.
- Add AppModel exact-ID cancellation that only affects `.awaitingApproval`.
- Wire Chrome `onRequestCanceled` to that message; ignore a cancellation after signing has committed.
- Test cancel-before-sign, cancel-after-sign race, host disconnect, and lock.

**Acceptance:** closing/navigating the browser request closes the native approval sheet and does not increment the counter when cancellation wins.

### C2. Explicit Chrome proxy enable/disable UX

**Progress:** implemented prepared Chrome/Firefox manifests, an explicit non-persistent popup Enable/Disable control, attach/detach controller, and native cancellation path. The control remains fixture-only until C3 succeeds.

- Use the browser-specific prepared Chrome manifest with `webAuthenticationProxy` permission; preserve the Firefox smoke manifest without that permission.
- Add an explicit, non-persistent-per-worker Enable/Disable action.
- On enable, attach Chrome’s proxy; on disable, detach and restore normal browser WebAuthn.
- Present supported scope: assertions only, ES256, exact origin/RP, one/zero allowed credential, no UV-required/extensions/conditional mediation.

**Acceptance:** proxy is disabled by default; enable/disable state is visible; detach restores Chrome’s ordinary authenticator selection.

### C3. HTTPS fixture RP end-to-end test

**Progress:** implemented the fixed `passkey.test` HTTPS fixture, disposable KDBX/passkey generator, short-lived certificate and SPKI-pinned Chrome-for-Testing launcher, browser credential page, and independent server-side ES256/WebAuthn verifier with Node tests. Chrome for Testing 145 returned a real `PublicKeyCredential` and passed ES256 verification. UV-required, explicit AbortSignal cancellation, lock, and detach fallback smokes passed with the persisted counter unchanged after negative flows. Timeout and broader repeated automation remain.

- Check in a local HTTPS fixture RP and Chrome-for-Testing launcher script using a test hostname resolver rule.
- Feed a successful native assertion through `completeGetRequest` in Chrome’s required JSON shape.
- Verify the page received a browser-created `PublicKeyCredential` and verify ES256 server-side.
- Test approval, cancel, timeout, lock, unsupported request, and normal-browser fallback after detach.

**Acceptance:** a real page call to `navigator.credentials.get()` succeeds only after native approval and verifies the returned assertion; all negative paths return no partial credential.

## Priority 3 — controlled alpha artifact and tester operations

### D1. Reproducible unsigned alpha artifact

**Progress:** implemented `scripts/build-alpha.sh`, gated by the full preflight. It creates a clean labeled `dist/anahtar-closed-alpha-<version>-<arch>` directory with app file SHA-256 values, semantic version, git revision/dirty flag, UTC timestamp, architecture/platform, and a separately verified manifest checksum. The artifact scan rejects vault/key/session material. The executable remains ad-hoc linker-signed only, with no Team ID or trusted distribution signature.

- Add `scripts/build-alpha.sh` to create a clean `Anahtar.app` plus a manifest containing semantic version, git revision, build timestamp, target architecture, and SHA-256 checksums.
- Ship no default/test vault, session descriptor, browser profile, host manifest, or credentials.
- Keep the artifact labeled `UNSIGNED CLOSED ALPHA`; document macOS installation warning handling and uninstall/removal paths.

### D2. Tester checklist and feedback template

**Progress:** published `docs/closed-alpha-tester-guide.md` with artifact verification, copied-vault/backup rules, safe first launch, browser scope and Chrome 145 cancellation caveat, privacy-safe feedback fields/prohibitions, and lock/disable/remove/restore incident steps.

- Publish a one-page checklist: copied vault only, no real high-value accounts, backup before write tests, explicit lock after use, browser alpha scope, known unsupported options, and rollback/removal.
- Publish a structured feedback form using the diagnostics blob plus reproduction steps; prohibit vault files, passwords, key files, screenshots of secrets, and raw assertion output.
- Maintain a known-issues list and an incident response rule: lock vault, stop browser proxy, remove descriptor/host manifest, replace copied test vault.

## Recommended implementation order

1. B1 approval lifecycle harness
2. A1 alpha-safe extension UI
3. C1 browser cancellation propagation
4. C2 explicit proxy toggle
5. C3 local HTTPS RP success/negative suite
6. A2 automatic lock (after idle-policy decision)
7. A3 diagnostics export
8. B2/B3 fixture corpus and alpha preflight
9. D1/D2 alpha artifact + tester operations

This order leaves Developer ID/XPC production work untouched while making every enabled alpha surface bounded, testable, and clearly disclosed.
