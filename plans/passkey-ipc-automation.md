# Passkey IPC Automated Verification Plan

## Goal

Turn the completed A1/A2 manual smokes into deterministic macOS regression coverage without requiring Apple Developer ID, a signed app bundle, a real vault, or an interactive approval sheet.

**Progress:** the local TCP transport has been extracted into `AnahtarPasskeyIpcTransport`; `AnahtarPasskeyIpcTransportHarness` now covers frame timeout, connection cap/recovery, oversize and token rejection, disconnect/late reply, response-before-close/stop, and listener restart. The macOS CI job runs it with the existing broker harness. Approval-lifecycle extraction remains the next item in this plan.

The current host machine has Command Line Tools only and exposes neither XCTest nor Swift Testing. The plan therefore uses executable harnesses (as Slice B already does), then runs the same harnesses on a GitHub macOS runner.

## Scope

- Local TCP transport: framing, resource caps, peer disconnect, response/close ordering, and stop cleanup.
- App approval lifecycle: single in-flight ownership, cancel, timeout, lock, and late-completion suppression.
- Native-host framing/validation regression in Rust.
- Build/static checks for the browser extension.

## Out of scope

- UI automation of the real approval sheet in pull-request CI.
- Real KDBX assertion/signing in transport harnesses.
- Developer ID, XPC broker, LaunchAgent, or notarization tests.

## Design

### A. Extract a testable local transport module

Move the stateful `PasskeyIpcTransport` and IPC DTOs out of `PasskeyIpcServer.swift` into a macOS-only package target, while keeping `PasskeyIpcServer` as the thin AppModel binding:

```text
AnahtarPasskeyIpcTransport
  - request/response DTOs
  - bounded local TCP connection registry
  - injectable limits and dispatcher callbacks
  - no AppModel, FFI, vault, or UI dependency

AnahtarMac / PasskeyIpcServer
  - fixed production limits (4 connections, 64 KiB, 10 sec)
  - session descriptor lifecycle
  - dispatch to AppModel and disconnect cancellation
```

The production server receives fixed limits only. The harness receives shorter deadline values and an ephemeral listener port; these controls are not browser input and do not ship as production configuration.

### B. Add two no-XCTest executable harnesses

1. `AnahtarPasskeyIpcTransportHarness`
   - uses loopback TCP and a fake app dispatcher;
   - owns no vault/test password;
   - emits a concise pass/fail result and exits non-zero on failure.

2. `AnahtarPasskeyApprovalLifecycleHarness`
   - extracts the A1 ownership/terminal-state rules behind an injectable clock and fake reply/signer;
   - verifies exactly-once completion without opening SwiftUI or invoking Rust.

Use the existing `AnahtarPasskeyBrokerStateHarness` as the same pattern for Slice B.

### C. Required transport cases

| Case | Expected result |
|---|---|
| 5th active connection | `server_busy`; no dispatcher call |
| no newline before short harness deadline | `request_timeout`; slot reclaimed |
| > configured frame cap | `oversized_request`; slot reclaimed |
| invalid token | `invalid_session`; no dispatcher call |
| peer closes after forwarding | exactly one disconnect callback |
| app response then connection closes | no disconnect callback |
| late app response after peer close | silently discarded |
| server stop | all timers/connections released; no disconnect callback |
| listener restart on same port | a new server accepts a valid request |

### D. Required approval-lifecycle cases

| Case | Expected result |
|---|---|
| second external request | `request_in_progress`; first owner unchanged |
| cancel / timeout / lock | one terminal response; no signer call |
| success | one signer call and one response |
| late timeout or signer result | no second response |
| disconnect while awaiting | `request_disconnected`, UI ownership cleared |
| disconnect after signing begins | no cancellation of the committed signer operation |

### E. CI job

Add a macOS job to `.github/workflows/ci.yml`:

1. install Rust target and build `anahtar-ffi` for runner architecture;
2. `swift build --package-path apps/anahtar-macos`;
3. run broker, IPC transport, and approval lifecycle harnesses;
4. `cargo test -p anahtar-native-host`;
5. run `node --test` adapter tests and existing JS/shell syntax checks;
6. run `git diff --check` only where appropriate in developer workflows, not as a CI assertion against a checkout.

Keep interactive smoke separate from PR CI. A documented local release-candidate checklist continues to verify real approval, counter persistence, five-minute timeout, disconnect, and lock against a copied vault.

## Acceptance criteria

- A PR can regress no A1/A2 terminal-state or bounded-resource invariant without a failing deterministic macOS job.
- Test seams contain no vault credential, descriptor token, assertion, or private key.
- Production defaults remain immutable in app code.
- Manual smoke remains required only for the native UI/FFI boundary, not basic lifecycle correctness.
