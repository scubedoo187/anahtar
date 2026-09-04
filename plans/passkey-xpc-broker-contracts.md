# Passkey XPC Broker Contracts — Slice B

## Status

Implemented as a macOS-only Swift protocol module. This slice is intentionally independent of Developer ID, LaunchAgent installation, real Mach services, FFI/KDBX, and persistent session credentials.

## Delivered module

`apps/anahtar-macos/Sources/AnahtarPasskeyXpcProtocol/`

- Bounded opaque `Data` request/response contract with a 1 MiB maximum.
- Metadata-only broker error DTOs.
- Three XPC protocol interfaces:
  - anonymous app endpoint (`forwardAssertion`);
  - named app registration service (`registerAnonymousEndpoint`, `deregisterAnonymousEndpoint`);
  - named host forwarding service (`forwardAssertion`).
- `NSXPCListenerEndpoint` allowlisting on the registration interface. The endpoint can traverse an existing XPC registration connection but is never serializable into a descriptor.
- `PasskeyBrokerStateMachine`: in-memory registration generation, endpoint-slot lease, one active opaque forward, stale deregistration protection, replacement handling, and broker-restart reset.

## State-machine contract

```text
empty
 └─ register generation N (> previous) ────────────────> registered(N, endpoint slot)
                                                           │
 host forward ────────────────────────────────────────────┼─> active request
 second forward ──────────────────────────────────────────┼─> request_in_progress
 matching app reply ──────────────────────────────────────┼─> registered
 newer registration ──────────────────────────────────────┼─> registered(N+1), old active request terminated
 deregister current generation / broker restart ──────────└─> empty
```

- A broker holds the actual anonymous endpoint in its own process memory, keyed by the state-machine endpoint slot ID.
- State-machine values contain no endpoint object, request bytes, session token, vault material, signing key, or assertion data.
- A stale app instance cannot deregister a newer app generation.
- Broker restart deliberately loses all registration; an unlocked app must re-register in Slice C.

## Verification

`AnahtarPasskeyBrokerStateHarness` is an executable test harness because the current local Command Line Tools installation has neither XCTest nor Swift Testing modules.

It verifies:

1. no forwarding without a registration;
2. one active request and `request_in_progress` for a second request;
3. late reply cannot release the current request;
4. stale generation/deregistration protection;
5. newer registration reports a replaced active request;
6. broker restart clears registration and active state;
7. opaque payload size cap and response round-trip;
8. all three XPC interface constructors initialize.

Run:

```bash
ANAHTAR_RUST_TARGET=aarch64-apple-darwin \
  swift run --package-path apps/anahtar-macos AnahtarPasskeyBrokerStateHarness
```

## Explicitly deferred

- Broker `NSXPCListener` implementation and named Mach service names.
- App anonymous listener registration/deregistration.
- Rust host → signed helper transport.
- Code-signing requirements, entitlements, LaunchAgent installation, notarization, and all production signed-client claims.

These remain Slice C/D/E work pending Apple Developer ID and final identifiers.
