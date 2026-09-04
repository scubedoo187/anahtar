# Passkey IPC Lifecycle Hardening — Slice A1

## Scope

Implement only the first prerequisite for the launchd/XPC broker: a single, bounded native approval lifecycle in the existing app + local-only TCP bridge.

**Selected policy:** while any external passkey request is awaiting approval or signing, all later external requests return `request_in_progress` immediately. There is no queue.

## In scope

- `AppModel` external-request state only.
- A 5-minute app-side approval deadline while the native approval sheet is waiting; the host uses a 5-minute-15-second outer response deadline, reserving 15 seconds for delivery of the app timeout response.
- Centralized, exactly-once external reply/cleanup.
- Lock, user cancel, success, assertion failure, and timeout terminal states.
- Unit tests for the state machine and a manual native-host regression smoke.

## Out of scope

- TCP connection-cap and partial-frame DoS protection (Slice A2).
- Detecting native-host disconnect after the request has reached the approval sheet (Slice A2).
- Broker, XPC, LaunchAgent, code signing, or packaging.
- Browser WebAuthn interception.

## State machine

```text
idle
 └─ matching external request ───────────────→ awaitingApproval
                                                  │
                         second request ─────────┼──→ reply request_in_progress
                                                  │
 user Cancel ────────────────────────────────────┼──→ reply cancelled → idle
 user Sign ──────────────────────────────────────┼──→ signing
 timeout (5 min) ────────────────────────────────┼──→ reply approval_timeout → idle
 vault Lock ─────────────────────────────────────┼──→ reply locked → idle
                                                  │
 signing success ────────────────────────────────└──→ reply assertion → idle
 signing failure ───────────────────────────────────→ reply assertion_failed → idle
```

`signing` remains non-reentrant: a new external request is rejected until the persisted FFI operation and its original reply complete.

## Implementation design

### 1. Replace parallel pending fields with one lifecycle record

In `AppModel`, introduce a private record containing:

- request ID and sanitized request metadata;
- selected passkey metadata/entry ID;
- reply closure;
- monotonic generation/UUID;
- approval deadline task.

The record is the sole source of external request state. UI-derived fields (`selectedPasskeyForSign`, source label, origin, challenge, sheet visibility) are set from it but are never themselves used to infer request ownership.

### 2. Centralize terminal cleanup

Add one internal completion function that:

1. verifies request ID/generation still owns the lifecycle;
2. cancels the deadline task;
3. sends at most one structured response;
4. clears the lifecycle record and approval UI state;
5. restores the local-test approval label.

Every terminal path calls this function: explicit cancel, confirm success, FFI failure, timeout, and lock. A late timeout or late FFI completion is ignored when its generation no longer owns the record.

### 3. Reject concurrent requests before UI mutation

`handleExternalPasskeyAssertion` first checks whether the lifecycle record exists. If it does, reply:

```json
{"ok":false,"error":{"kind":"request_in_progress","message":"Another passkey request is awaiting approval."}}
```

Do not resolve credentials, replace the selected entry, change the sheet, or cancel the original request.

### 4. App-side approval deadline

When the request becomes `awaitingApproval`, create a `Task` that sleeps for five minutes and then completes the matching generation with:

```json
{"ok":false,"error":{"kind":"approval_timeout","message":"Passkey approval timed out."}}
```

The deadline starts when the app accepts the request, not when browser/native-host framing starts. It is cancelled when signing begins (so it cannot race a persisted signing operation) and before all other normal replies. The host's 15-second post-deadline delivery reserve bounds the full request/response exchange while ensuring the app's structured timeout reply wins.

### 5. Lock order

On lock:

1. complete the active lifecycle with `locked` while its reply is still retained;
2. clear the approval sheet/state;
3. stop the IPC listener and remove the token descriptor;
4. clear vault/session memory.

This guarantees an in-flight host receives a terminal result if its connection remains usable, while no signing can occur after lock begins.

## Test plan

Add a Swift test target for the extracted lifecycle coordinator (no FFI/KDBX dependency) and cover:

1. second request is rejected and does not replace the first reply/UI owner;
2. cancel emits exactly one `cancelled` reply;
3. timeout emits exactly one `approval_timeout` reply;
4. lock emits `locked` and suppresses a late timeout;
5. success suppresses the timeout and clears state;
6. a late success/failure after cancel or timeout cannot emit another reply.

Regression smoke with the existing browser/native-host harness:

- Debug builds may set `ANAHTAR_PASSKEY_APPROVAL_TIMEOUT_SECONDS` to an integer from 1 through 300 to exercise the app-side timeout path quickly. Release builds ignore it and always use the five-minute approval deadline.

1. submit first request and keep the approval sheet open;
2. submit a second request; verify `request_in_progress` and unchanged first sheet;
3. cancel first; verify `cancelled` and no counter increment;
4. submit and approve once; verify one counter increment;
5. leave a request open beyond the configured test deadline; verify `approval_timeout` and sheet closure;
6. lock while a request is pending; verify `locked`, listener removal, and no signing.

## Acceptance criteria

- No external request can overwrite or orphan another request's reply.
- Every accepted request has exactly one terminal path, unless its peer disconnected (addressed in Slice A2).
- Timeout/lock/cancel never call Rust signing and never increment the counter.
- Only approval success invokes the persisted assertion path once.
- No token, challenge, assertion, vault credential, or private key is added to logs/status/toasts.

## Next narrow slice (A2)

After A1 passes, add `PasskeyIpcServer` connection ownership: bounded active connections, partial-frame deadline, peer-disconnect propagation, and an app-level `request_disconnected` cleanup path.
