# Passkey XPC Production Boundary Plan

## Objective

Replace the development-only, local-only TCP bridge with a signed, per-user XPC broker **without moving vault credentials, key-file material, or passkey private keys out of the unlocked Anahtar app process**.

The selected installation policy is **explicit user installation**: the user opts in to install or remove the per-user LaunchAgent. No browser integration component is installed or started silently.

## Explicit deferral: Apple Developer ID release work

Apple Developer ID signing is not yet available. Therefore the following are deliberately **deferred** and must not be represented as production-ready: signed-client code-requirement enforcement, packaged broker/helper installation, LaunchAgent bootstrap/bootout UX, notarization, and signed end-to-end smoke tests.

Slice B may proceed now because it is an in-memory protocol/state-machine implementation with mock endpoints and no signing, LaunchAgent, FFI, KDBX, or persistent session-token dependency. Slice C code that depends on final signed identities and packaging remains blocked until the Team ID, Developer ID identity, and final identifiers are available. The current local-only TCP bridge remains development-only during this deferral.

## Why a broker is required

A direct `NSXPCListener.anonymous()` in the app cannot be used by the standalone browser native host: its `NSXPCListenerEndpoint` can only be transferred through an existing XPC connection and cannot be archived into the session descriptor. The broker supplies that existing named XPC boundary and keeps the endpoint in memory.

## Target architecture

```text
Browser extension
  │ native-message stdio
  ▼
Rust anahtar-native-host
  - validates request/RP/origin/clientDataJSON
  - reads only the per-unlock session token
  ▼ stdin/stdout
Signed AnahtarBrokerClient helper
  - named XPC client; no vault access
  ▼ named XPC (host service)
Signed per-user AnahtarPasskeyBroker LaunchAgent
  - accepts only signed host-client identity
  - retains one in-memory app endpoint/session
  ▼ anonymous XPC endpoint
Unlocked Anahtar app
  - validates session token
  - queues explicit approval
  - calls persisted Rust FFI assertion
```

The broker has **no** master password, key file, KDBX database, private key, or persistent session token.

## Components

### 1. App-owned anonymous endpoint

- On unlock, create a fresh 256-bit session token and an anonymous `NSXPCListener` in the app process.
- Its exported protocol accepts only a bounded assertion request `Data` payload and returns bounded assertion/error `Data`.
- Validate the session token before resolving credentials or presenting approval.
- Connect to the broker registration service and pass the `NSXPCListenerEndpoint` over that XPC connection; do not write the endpoint to disk.
- Write only the token/version to the owner-only session descriptor for the Rust host.
- On lock, cancel pending work, invalidate the anonymous listener, remove the token descriptor, and deregister from the broker.

### 2. Per-user LaunchAgent broker

- Install only after explicit user confirmation at `~/Library/LaunchAgents/<broker-id>.plist`.
- LaunchAgent exports two named Mach services in one broker process:
  - `<broker-id>.register` accepts the signed Anahtar app.
  - `<broker-id>.host` accepts the signed `AnahtarBrokerClient` helper.
- Configure a distinct code-signing requirement on each listener before resuming it:
  - app identity + `com.anahtar.passkey.broker-register` entitlement;
  - helper identity + `com.anahtar.passkey.broker-host` entitlement.
- Registration listener stores only the current anonymous endpoint and a monotonic generation in memory.
- Host listener rejects when no endpoint is registered, forwards one bounded request at a time, and returns the app response unchanged.
- A broker restart drops registration; the app detects invalidation and re-registers while unlocked, otherwise the host returns `app_unavailable`.

### 3. Browser native host and signed XPC helper

- Keep `anahtar-native-host` as the Rust native-message framing and validation authority.
- Add a small signed macOS `AnahtarBrokerClient` executable. It receives an already-sanitized app request from the Rust host on stdin, connects to the broker host Mach service, then writes only the structured response to stdout.
- The Rust host launches the packaged adjacent helper only in the signed production layout; no fallback to TCP in production.
- Browser and helper never receive vault credentials, token descriptor contents beyond the already-attached request token, or private-key material.

### 4. Request lifecycle policy

Implement before enabling production install:

- one active approval across TCP/XPC paths; later requests return `request_in_progress`;
- 5-minute app approval deadline, plus a 15-second host response-delivery reserve; the app timer cancels the sheet and replies `approval_timeout`;
- host/broker interruption cancels the pending app request without signing;
- lock replies `locked`, invalidates all endpoints, and removes the descriptor before clearing session state;
- 1 MiB message cap, low broker connection cap, and no request logging of challenge, token, assertion, or secrets.

## Packaging and signing

Build-time values are local/untracked configuration, never source-controlled:

- Team ID;
- app, broker, and helper identifiers;
- Developer ID Application signing identity;
- app-registration and host-helper requirement strings.

Packaging order:

1. Build Rust host, broker, helper, and macOS app.
2. Sign helper and broker with their respective entitlements and hardened runtime.
3. Verify each explicit requirement with `codesign -R`.
4. Sign the app bundle after embedded helpers.
5. Notarize/staple the bundle and verify signatures before presenting install UI.
6. The opt-in installer writes the LaunchAgent plist and uses `launchctl bootstrap gui/$UID`; uninstall uses `bootout` and removes only Anahtar-owned artifacts.

## Delivery slices

### Slice A — lifecycle hardening on current TCP bridge

- Slice A1 is narrowed in `plans/passkey-ipc-lifecycle-hardening.md`: app-level single-request state, timeout, lock cleanup, and tests.
- Slice A2 is narrowed in `plans/passkey-ipc-connection-hardening.md`: disconnect cleanup, incomplete-frame deadline, and connection caps.
- Preserve current browser smoke flow as regression coverage; the deterministic macOS harness/CI plan is `plans/passkey-ipc-automation.md`.
- Exit: competing request cannot replace a displayed approval or cause background signing.

### Slice B — shared XPC contracts and broker unit tests

- Implemented in `plans/passkey-xpc-broker-contracts.md`: a macOS-only shared protocol module for app registration, host forwarding, deregistration, and error DTOs.
- In-memory state machine verifies bounded payloads, generation, restart, and single-request behavior through a no-XCTest executable harness.
- Exit: broker contracts/state machine have no dependency on FFI/KDBX/session credentials.

### Slice C — app registration and signed helper (**deferred: Developer ID**)

- Blocked until final Team ID, Developer ID identity, bundle/helper/Mach-service identifiers, and entitlements are available.
- Then add anonymous app listener and registration/deregistration client.
- Add `AnahtarBrokerClient` and Rust-host production transport selection.
- Keep TCP only for unsigned development builds; signed production builds fail closed if broker/helper requirements are absent.
- Exit: signed local integration returns `credential_not_found` through XPC without a TCP listener.

### Slice D — explicit installer and signed end-to-end smoke (**deferred: Developer ID**)

- Implement install/status/uninstall UI or CLI with confirmation.
- Add LaunchAgent templating, signature preflight, and rollback.
- Verify extension approve/cancel/lock flows using a real Developer ID identity.
- Exit: host-side fake signature is rejected before it can forward a request; counter increments only after displayed approval.

### Slice E — release readiness (**deferred: Developer ID**)

- Notarization, update/rollback rules, broker crash recovery, and privacy-safe diagnostics.
- Document same-user residual risk: malware may execute the genuine helper and create a prompt, but cannot bypass explicit approval.

## Acceptance tests

1. Unsigned/fake helper fails broker code-signing requirement before dispatch.
2. Valid signed helper reaches the unlocked app with no `:47683` TCP listener.
3. Token mismatch reaches no approval sheet and returns `invalid_session`.
4. App lock removes descriptor, invalidates anonymous endpoint, deregisters broker state, and host returns `app_unavailable`.
5. Broker restart loses registration safely; app re-registers only while unlocked.
6. Approve returns valid assertion and increments the persisted counter once.
7. Cancel, timeout, disconnect, duplicate request, and lock return structured errors without incrementing the counter.
8. No process logs a token, challenge, clientDataJSON, signature, vault credentials, or private key.

## Open release inputs

- Final Apple Team ID and Developer ID identity.
- Final bundle/Mach-service/helper identifiers.
- User-facing installer wording and uninstall location.
- Notarization and update-channel policy.
