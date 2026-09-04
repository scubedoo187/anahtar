# Passkey IPC Lifecycle Hardening — Slice A2

## Decision and objective

**Selected disconnect policy:** if the browser/native-host TCP peer disconnects while its external assertion is still awaiting approval, immediately close the native approval sheet and discard the request. Rust signing must not be called for that request.

A2 hardens only the current local-only TCP transport. It follows A1 (`plans/passkey-ipc-lifecycle-hardening.md`) and remains a prerequisite for the launchd/XPC broker.

## Scope

- Per-connection ownership and terminal-state tracking in `PasskeyIpcServer`.
- Peer-disconnect propagation into the AppModel lifecycle.
- Bounded incomplete frames and bounded active connections.
- Cleanup of all tracked connections when IPC stops/locks.
- Focused unit tests for the transport state machine plus raw-TCP/native-host smoke tests.

## Non-goals

- Changing the one-request/no-queue AppModel policy.
- A persistent browser request queue or automatic retry.
- Cross-process authenticated identity; this remains TCP + per-unlock token until the XPC broker work.
- Changing the A1 approval-deadline contract: the app closes the sheet at 5 minutes and the native host retains a 15-second response-delivery reserve.

## Constants

| Limit | Value | Reason |
|---|---:|---|
| Active accepted connections | 4 | Allows transient host overlap, but bounds local slow-client resource use. |
| Incomplete-frame deadline | 10 seconds | A real native host sends its one JSON line immediately; an incomplete frame has no approval value. |
| Maximum request frame | 64 KiB | Bounds buffer memory and comfortably exceeds normal WebAuthn clientDataJSON. |
| Requests per connection | 1 | Existing protocol closes after one response; preserving this avoids request multiplexing ambiguity. |

Constants are private server implementation limits. They are not browser-controlled and must not be disabled in signed production builds.

## Connection state machine

```text
accepted
  ├─ cap exceeded ────────────────> best-effort server_busy reply → closed
  ├─ incomplete > 10 sec ─────────> request_timeout reply → closed
  ├─ frame > 64 KiB ──────────────> oversized_request reply → closed
  ├─ malformed / bad token ───────> structured error reply → closed
  └─ valid request ───────────────> forwardedAwaitingReply
                                      ├─ App reply → responding → closed
                                      ├─ peer disconnect, awaiting approval
                                      │     → request_disconnected to AppModel → closed
                                      └─ lock/server stop → lock reply or cancellation → closed
```

A `ConnectionContext` owns a generated connection ID, frame timer, optional request ID, and a serial terminal state (`reading`, `forwarded`, `responding`, `closed`). All transitions are synchronized on the server queue, so `NWConnection` state callbacks and AppModel reply callbacks cannot independently notify/cancel the same request.

## Implementation plan

### 1. Add a bounded connection registry

In `PasskeyIpcServer`, create a private registry managed only on `com.anahtar.passkey-ipc`:

- register a `ConnectionContext` before `connection.start`;
- reject a fifth connection with best-effort `server_busy`, then cancel it;
- retain each accepted `NWConnection` so `stop()` can cancel all of them;
- remove each context exactly once when it enters `closed`.

Use a single server queue for accepted connections instead of creating anonymous per-connection queues. This makes timer, read, state-update, send, and cleanup ordering explicit.

### 2. Bound frame parsing

For each accepted context:

- start a 10-second `DispatchWorkItem` before the first receive;
- retain at most 64 KiB while searching for the required newline;
- cancel the timer immediately when the first newline is found;
- on timeout send `id: "unknown"`, `kind: "request_timeout"`, then close;
- on size overflow send `oversized_request`, then close;
- on EOF/error before a complete request, close with no AppModel call.

The current effective 1 MiB aggregate buffer allowance is removed.

### 3. Forward only a live connection

After decoding and constant-time session-token validation, atomically transition `reading → forwarded` and record the request ID **before** invoking `AppModel` on the main actor. If the peer already transitioned to `closed`, do not call the AppModel.

The AppModel reply closure routes back through the context. It may send only after successfully transitioning `forwarded → responding`; late replies for a closed context are discarded. Sending a response marks the connection terminal before `NWConnection.cancel()` triggers its state callback.

### 4. Propagate disconnect while approval is pending

Add a narrowly scoped AppModel method, for example:

```swift
func cancelExternalPasskeyAssertionForDisconnectedPeer(requestID: String)
```

It verifies the active A1 lifecycle has the same request ID and is still `.awaitingApproval`, then completes it with `request_disconnected`. The callback may be invoked, but the transport context will discard it because the peer is closed. The method closes the approval UI and does not call Rust signing.

Important race rule:

- If disconnect is processed before user approval, cancellation wins and signing cannot start.
- If user approval has already moved the A1 lifecycle to `.signing`, the signing operation is committed and cannot be safely interrupted; disconnect is ignored. This narrow unavoidable race is documented and no successful response is sent to the disconnected peer.

### 5. Stop/lock cleanup

`PasskeyIpcServer.stop()` first marks all contexts terminal and cancels their timers/connections, then cancels the listener. `AppModel.lockVault()` retains its A1 order:

1. complete a pending request with `locked`;
2. stop server/session descriptor;
3. clear vault memory.

The `responding` marker prevents this expected cancellation from being mistaken for a peer disconnect and from overwriting `locked`.

### 6. Error contract

| Situation | Result |
|---|---|
| fifth connection | `server_busy` (best effort) |
| no newline in 10 sec | `request_timeout` |
| frame above 64 KiB | `oversized_request` |
| peer disconnect while awaiting approval | local cleanup with `request_disconnected`; no peer reply possible |
| late app reply after disconnect | silently discarded |

Do not log request IDs, session token, challenge, clientDataJSON, assertion data, vault credentials, or signing keys. Operational logs may contain only a connection ID and coarse error kind in debug builds.

## Verification

### Automated

Extract the registry/connection-transition logic behind a small transport seam and test:

1. cap admits four contexts and rejects the fifth; a closed context frees a slot;
2. incomplete-frame timer sends one timeout and cannot later forward;
3. oversize input sends one error and frees memory/context;
4. disconnect-before-forward prevents AppModel dispatch;
5. disconnect-after-forward emits one AppModel disconnect notification;
6. response-before-cancel does not emit a disconnect notification;
7. duplicate state callbacks and late app replies are no-ops;
8. server stop cancels every context/timer exactly once.

### Manual smoke

1. Unlock the smoke vault and start a valid native-host request.
2. Terminate the native-host process before pressing Sign. Verify the sheet closes, no counter increments, and a new request is accepted.
3. Use a raw local TCP client to send no newline for >10 seconds. Verify `request_timeout`; repeat four simultaneous clients and verify the fifth gets `server_busy`/closed; close one and verify capacity recovers.
4. Send a frame >64 KiB. Verify `oversized_request` and capacity recovers.
5. Re-run A1 cancel/approve/lock smoke. Verify no regressions, listener/descriptor removal, and counter behavior.

## Acceptance criteria

- An incomplete or abandoned local connection cannot hold memory, a connection slot, or an approval sheet indefinitely.
- A disconnected browser request cannot remain available for later user approval.
- At most four accepted TCP connections and one AppModel external approval can exist at once.
- Every connection/timer reaches a single terminal cleanup path.
- Lock continues to return `locked` to an already-connected peer when possible; it never signs after lock.
- Native host, extension, and UI receive no new secrets.

## Next slice

Slice B: shared XPC broker contracts and broker state-machine tests (`plans/passkey-xpc-production-boundary.md`).
