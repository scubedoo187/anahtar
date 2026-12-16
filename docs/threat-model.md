# Anahtar threat model

Anahtar is a local KeePass/KDBX password-manager CLI. This document describes what it is intended to protect and the risks users still need to manage.

## In scope

Anahtar aims to protect secrets stored in KDBX vaults by:

- using the existing `keepass` crate instead of custom cryptography,
- prompting for the master password through the terminal instead of CLI args,
- supporting optional key-file material,
- avoiding password output by default,
- using timed clipboard clearing for copy workflows,
- writing KDBX output through backup/temp/reopen verification flows.

## Out of scope

Anahtar does not protect against:

- malware or keyloggers on the local machine,
- a compromised terminal emulator or shell,
- a compromised OS clipboard service,
- malicious shell history/scrollback capture,
- an attacker who can read the unlocked vault contents from process memory,
- cloud sync conflicts created outside Anahtar,
- loss of both vault and backups.

## Master password handling

The master password is prompted through TTY using hidden input. It should not be passed as a command-line argument. Anahtar may keep the password in process memory while the command is running.

## Key-file handling

Key-file paths may be stored in Anahtar config as canonical absolute paths. The path itself is treated as local configuration, not as secret material. The key-file contents are sensitive and must be protected and backed up separately.

## Clipboard risks

Copy commands place secrets in the OS clipboard. Anahtar waits for the configured timeout and clears the clipboard only if it still contains the exact value Anahtar copied. Other applications may still read clipboard contents before the clear happens. Settings permits an explicitly warned `Never` option; when selected, Anahtar retains no in-memory ownership copy and the clipboard value remains until another app replaces it or the user clears it manually.

Headless or SSH-only environments may not have a usable clipboard.

## Terminal output and scrollback risks

`show --reveal-password` and JSON detail output that includes revealed password data can persist in terminal scrollback, shell logs, screen recordings, or command capture tools. Prefer copy commands for secrets.

## Safe write model

New password-only vault creation writes KDBX 4.1 to an owner-only temporary file in the destination directory, reopens and verifies its version/group/entry counts, and publishes it with an atomic no-clobber hard link. It never overwrites an existing destination. The master password and confirmation exist only in the native UI/session memory and are not returned in the creation response.

In-place writes create a timestamped backup before replacing the target vault. The write path uses a temporary output, reopens it for verification, replaces the target, then reopens the final target. Backups are retained after success.

If a preflight failure occurs before replacement, the original vault should remain unchanged. If a failure happens during OS-level file replacement, recovery may require using the backup.

## Backups

By default, backups are stored under `anahtar-backups/` next to the vault. A config override may point backups elsewhere. Users should ensure backups are included in their normal backup strategy and not accidentally exposed.

## Passkey handling

Passkey credential private keys are authentication secrets. Anahtar stores `Anahtar.Passkey.PrivateKey` only as protected KDBX field material and must not return it through entry detail DTOs, FFI responses, native UI, logs, toasts, screenshots, crash reports, or browser/native-messaging payloads.

Passkey assertions must validate the RP ID and parsed HTTPS origin before signing. Successful UI signing should use the persisted assertion path so `Anahtar.Passkey.SignatureCounter` is incremented and written back using the same safe write helpers as other vault mutations.

Browser/native-messaging integrations must not transfer the vault master password, key-file contents, or passkey private key. Browser requests are received by `anahtar-native-host` as native-message framed non-secret WebAuthn assertion metadata and forwarded over a local app/session IPC boundary to an already-unlocked Anahtar app for explicit user approval. The IPC endpoint must be active only while unlocked, and lock/cancel paths must return structured errors without signing.

The native alpha app automatically locks after five minutes of system input inactivity by default. Settings permits 1, 5, 15, or 30 minutes and an explicitly warned `Never` choice. It reads only aggregate CoreGraphics idle duration rather than monitoring key contents. Automatic lock uses the explicit lock cleanup path: pending passkey approval is cancelled, IPC/session descriptors are removed, and no assertion counter changes. Selecting `Never` removes this unattended-exposure mitigation until the user manually locks or quits Anahtar; it does not weaken the explicit lock cleanup path.

The app generates a fresh 256-bit IPC session token for each unlock, writes its versioned descriptor to `~/Library/Application Support/Anahtar/passkey-session.json` with owner-only permissions, and deletes it on lock. The native host reads that descriptor locally and injects the token only into its app IPC request; the browser extension never receives it. The app rejects missing or mismatched tokens before showing approval. The loopback TCP listener is configured local-only; this prevents unauthenticated callers that cannot read the per-user descriptor, but does not establish a trustworthy same-user process identity. It accepts at most four active TCP connections, bounds an incomplete request frame to 64 KiB and 10 seconds, and allows one request per connection. At most one external approval may be active: a second request is rejected, and a native-host disconnect while approval is pending closes the sheet without signing.

A production XPC boundary needs a launchd-managed broker: anonymous `NSXPCListenerEndpoint` objects may only be transferred through an existing XPC connection and cannot be serialized into the session descriptor. A broker can retain the app's endpoint, authenticate signed clients with a code-signing requirement, and forward requests without receiving vault credentials. This still cannot prove which process invoked the genuine native host; explicit approval and clear RP/origin/entry presentation remain required defenses against same-user malware.

## Command-line and agent requests

`anahtar status`, `read`, and `run` talk to the running app over a Unix domain socket in `~/Library/Application Support/Anahtar/` (directory 0700, socket 0600). The socket exists only while a vault is unlocked and the setting **Allow command-line requests** is on; it is removed on lock, auto-lock, setting off, and quit. Requests are bounded (16 KiB, one per connection, 30 s to send). The CLI never handles the master password or key file.

Every value request needs approval in the app, including references that match no item, several items, or an empty field; not-found, ambiguous (with candidate ids and folders), and empty-field answers are sent only after approval, so an unapproved caller cannot probe which items or fields exist. The prompt shows the requesting process chain (peer pid from `LOCAL_PEERPID`, up to four ancestors), the item, folder, and field. Only one prompt can be open; others get `busy`. Unanswered prompts are denied after 120 seconds. The default button is not Return, so typing in another app while Anahtar comes forward cannot approve. "Allow for 10 Minutes" is keyed by item, field, and the nearest non-shell requesting program, and every grant is cleared on lock.

Residual risks: any same-user process can connect and ask, so the prompt is the defense; approved values cross the socket in plain text within the user's account (the clipboard has the same trust level); `read` prints the value to stdout, so agents are told to prefer `run`, which injects values into a child's environment and masks them in its output (masking is best effort and does not cover values the child transforms or writes elsewhere). The unsigned alpha cannot verify the caller's code signature.

## Command-line session (`anahtar unlock`)

`anahtar unlock` asks for the master password on the terminal, verifies it, and passes it over a pipe (never argv or the environment) to a detached session process that keeps the credentials (zeroized on exit) and the opened vault in memory. The process serves `status`, `read`, and the read-only vault queries behind `list`, `search`, `show`, `totp`, `group list`, and `audit` (only for its own vault path) on `~/Library/Application Support/anahtar/session.sock` (directory 0700, socket 0600), rejects peers with another uid (`getpeereid`), and exits at an absolute expiry (default 4 hours, 15 minutes to 12 hours, `session_ttl_minutes`), on `anahtar lock`, on SIGTERM/SIGINT, or when the vault can no longer be opened; it removes its socket on exit and reopens the vault when the file changes.

Unlike the app path, a session does **not** ask for approval: while it is open, any process running as the user can read any item in that vault, including whether items exist. This is an explicit user choice for unattended agent work. Mitigations are the expiry, `anahtar lock`, the warning printed by `unlock`, and agent guidance that agents must never run `unlock` themselves. The session holds secrets in process memory, which an attacker able to read the user's process memory could extract (out of scope above).

## Public repo hygiene

Do not commit real `.kdbx`, `.kdb`, `.key`, or `.keyx` files. Do not commit private vault paths, screenshots, copied secrets, or generated output containing real credentials.
