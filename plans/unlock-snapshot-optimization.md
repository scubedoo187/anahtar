# Single-open vault unlock optimization

## Decision

Optimize native macOS unlock without changing KDBX KDF parameters, storing derived credentials, or adding biometric persistence.

## Implementation

- Add `AnahtarService::unlock_snapshot`, opening the KDBX database exactly once and deriving entries, groups, and passkey metadata from the same in-memory `Database`.
- Add the compatible `anahtar_unlock_snapshot_json` FFI endpoint. Keep existing list/groups/passkeys endpoints for other callers.
- Use the snapshot endpoint for macOS initial unlock, refresh, and post-write reload.
- Return only the same safe DTOs already exposed separately; no passwords, protected passkey private keys, or session credentials are added.

## Verification

- App and FFI tests cover complete snapshot shape, wrong-password failure, and absence of the test password from JSON.
- Release Rust measurement against the disposable WebAuthn fixture:
  - previous three opens: 137–145 ms;
  - one snapshot open: 47–54 ms.
- The roughly 90 ms absolute saving on this lightweight fixture was not perceptible in manual UI smoke. Vaults with more expensive KDF settings should avoid two full additional KDF executions, while the required single KDF remains intentionally costly.

## Deferred

- Touch ID/Keychain credential persistence.
- Long-lived Rust database sessions or retained derived keys.
- Lowering KDF cost for UI performance.
- Moving all FFI operations off the main UI thread with progress presentation.
