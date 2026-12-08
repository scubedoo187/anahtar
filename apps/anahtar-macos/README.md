# Anahtar Native macOS App

This is the native SwiftUI/AppKit transition app for Anahtar. It uses Rust through `crates/anahtar-ffi`; Swift owns native macOS UI only and must not reimplement KDBX logic.

## Build for development

```bash
# Apple Silicon
rustup target add aarch64-apple-darwin
cargo build -p anahtar-ffi --release --target aarch64-apple-darwin
ANAHTAR_RUST_TARGET=aarch64-apple-darwin swift build --package-path apps/anahtar-macos

# Intel Mac
rustup target add x86_64-apple-darwin
cargo build -p anahtar-ffi --release --target x86_64-apple-darwin
ANAHTAR_RUST_TARGET=x86_64-apple-darwin swift build --package-path apps/anahtar-macos
```

The Swift package links the Rust static library from `target/$ANAHTAR_RUST_TARGET/release`. Rebuild `anahtar-ffi` before Swift builds whenever Rust FFI symbols change.

## Build a local `.app`

```bash
apps/anahtar-macos/scripts/build-app.sh
open apps/anahtar-macos/build/Anahtar.app
```

The local bundle is unsigned and intended for alpha smoke testing only. Production signing/notarization is deferred. Normal release builds present browser sign-in as **Coming Soon** and do not start the development TCP listener. The developer preview requires an explicit `ANAHTAR_BROWSER_SIGNIN_PREVIEW=1` build.

A production XPC boundary requires a launchd-managed broker because an anonymous `NSXPCListenerEndpoint` cannot be serialized to a descriptor file. `AnahtarPasskeyXpcProtocol` currently contains only the shared bounded-data XPC contracts and an in-memory broker state machine; it does not start a broker or assert caller identities. Developer ID-dependent helper signing, LaunchAgent installation, and notarization are explicitly deferred. See `plans/passkey-xpc-production-boundary.md`.

## Native macOS Password AutoFill slice

`AnahtarCredentialProvider` is now a compile-checked, fail-closed `ASCredentialProviderViewController` target. Its shared `AutoFillBrokerContract` contains bounded list/provide messages; list metadata never contains a password. The extension is not embedded in the unsigned alpha `.app` and does not collect the master password. The production path remains blocked on the signed XPC broker and final extension signing identifiers.

The extension bundle templates are in `credential-provider/`. Validate a future `.appex` with:

```bash
apps/anahtar-macos/scripts/check-credential-provider-bundle.sh \
  /path/to/AnahtarCredentialProvider.appex
```

See `plans/macos-native-autofill-credential-provider.md` for the implementation sequence and Safari real-surface gates.

Run the no-XCTest broker and local-IPC state harnesses with:

```bash
ANAHTAR_RUST_TARGET=aarch64-apple-darwin \
  swift run --package-path apps/anahtar-macos AnahtarPasskeyBrokerStateHarness
ANAHTAR_RUST_TARGET=aarch64-apple-darwin \
  swift run --package-path apps/anahtar-macos AnahtarPasskeyIpcTransportHarness
ANAHTAR_RUST_TARGET=aarch64-apple-darwin \
  swift run --package-path apps/anahtar-macos AnahtarGlobalShortcutHarness
ANAHTAR_RUST_TARGET=aarch64-apple-darwin \
  swift run --package-path apps/anahtar-macos AnahtarIdleLockHarness
ANAHTAR_RUST_TARGET=aarch64-apple-darwin \
  swift run --package-path apps/anahtar-macos AnahtarDiagnosticsHarness
ANAHTAR_RUST_TARGET=aarch64-apple-darwin \
  swift run --package-path apps/anahtar-macos AnahtarKeymapHarness
```

## Keyboard shortcuts

The main window has two panes, folders and items; item details open in a separate window. Keys match the physical key position, so they keep working with a Korean or other non-Latin input source. Letters always type normally in text fields, sheets and alerts.

| Where | Key | Action |
|---|---|---|
| Folders, items | `j` / `↓`, `k` / `↑` | Move down / up |
| Folders, items | `g g`, `G` | First / last |
| Items | `h` / `←` | Go to folders |
| Folders | `l` / `→` / `Enter` | Go to items (moving between folders filters items right away) |
| Items | `Enter` | Copy password |
| Items | `⌃Enter` | Copy username |
| Items | `⌘Enter` | Open the detail window (raises it if already open) |
| Items, detail | `t`, `y` | Copy verification code, website |
| Items, detail | `e`, `d d` | Edit (sheet on the main window), move to trash (asks first; cursor moves to the next item) |
| Items | `a` | New item |
| Folders, items | `/` or `⌘F` | Search; `Enter` or `↓` jumps to the first result, `Esc` returns to the list |
| Detail | `j` / `k`, `Enter`, `Space`, `Esc` | Move between rows, copy the row, show or hide the password, close |

Two-key sequences (`g g`, `d d`) wait 0.8 s for the second key. Copying an empty value leaves the clipboard unchanged and shows a short notice. Every key above except the arrows, `Esc` and menu shortcuts such as `⌘F` can be changed in `Settings › Keyboard`; changes are checked for conflicts within the same pane and stored in `UserDefaults` (only keys that differ from the defaults). After unlocking, the cursor returns to the folder and item it was on when that vault was last locked during this app session.

## Global focus shortcut

While Anahtar is running, `⌘⇧K` brings its existing window to the front. It only presents the app: it never unlocks a vault or accepts a passkey approval. Change or restore the shortcut in `Anahtar > Settings…`; the selection is stored locally in `UserDefaults` as a physical key code and modifier mask.

This uses macOS global hotkey registration, not keyboard monitoring, so it does not request Accessibility or Input Monitoring permissions. Another app or macOS may reserve a selected shortcut; Settings leaves the prior working shortcut active and shows the registration error.

## Idle auto-lock

An unlocked vault automatically locks after five minutes of system keyboard/mouse inactivity by default. Settings offers 1, 5, 15, or 30 minutes and an explicitly warned `Never` option; changes apply immediately. The countdown is visible in the main window, or shows that auto-lock is disabled. The deadline begins at unlock even if the Mac was already idle; any automatic lock uses the normal lock cleanup path, closes pending passkey approval without signing, stops IPC, and removes the per-unlock session descriptor. Anahtar reads aggregate system idle duration and does not install a keyboard event tap or request Input Monitoring permission.

Copied secrets clear after 30 seconds by default. Settings offers 10, 30, or 60 seconds and an explicitly warned `Never` option. Changing this setting applies immediately to a currently owned clipboard timer; selecting `Never` leaves the current clipboard value in place and drops Anahtar's in-memory ownership copy.

## Support information

Use `File > Copy Support Information` (`⌘⇧D`) for closed-alpha reports. The allowlisted JSON includes app/build/platform/architecture, locked state, coarse development transport state, reviewed feature flags, and an optional enum error kind. It excludes vault/recent paths, entries, usernames, RP/origin, request IDs, session tokens, challenges, clientDataJSON, credential IDs, signatures, user handles, passwords, and key-file material.

## User-facing language

Settings offers **System Default**, **English**, and **한국어**; changes apply immediately without restarting. System Default follows the macOS language preference. Normal UI uses user concepts such as items, folders, verification codes, and support information; implementation terms stay in developer documentation. English/Korean key parity and an English jargon gate run in `scripts/check-localizations.py`. See `docs/product-language-guide.md`.

## New vault creation

From the locked screen or `File > New Vault…` (`⌘N`), Anahtar can create a password-only KDBX 4.1 vault using AES-256 and Argon2id with the crate's default cost parameters. It asks for a new destination before password/confirmation, creates `General/Web`, verifies a reopen before atomically publishing the owner-only file, never overwrites an existing path, and automatically enters the normal unlocked session. Key-file creation/attachment and KDF customization are deferred.

## Current native alpha scope

- Native SwiftUI app shell with app menu commands.
- Native file picker for vault and key-file selection.
- Rust FFI bridge for unlock, item/folder management, verification codes, security checks, and writes.
- Clipboard copy uses `NSPasteboard` and clears only if Anahtar still owns the clipboard value.
- Writes go through Rust `AnahtarService`.
- Every write is a verified in-place write with a full-file backup in `anahtar-backups/`; only the newest 10 backups per vault are kept.
- Writes refuse to run if the vault file changed on disk since Anahtar last loaded it (sync clients, KeePassXC); the app reloads instead.
- Editing an item and changing its folder is saved in one write.
- Entry delete is a soft delete into the KDBX recycle bin, so KeePassXC/Strongbox see the same bin. A vault without one gets a `Recycle Bin` folder on first delete (an existing top-level `Trash` folder from earlier alpha builds is adopted instead). Recycle-bin items are hidden from All Items and from AutoFill.
- Vault access runs on one serial background queue; selecting an item uses details already loaded at unlock, and only revealing/copying a password or code reopens the vault.

## Safety reminders

- Master password is kept in process memory only for the current unlocked session.
- Recent vault paths are stored locally, while the normal recent-vault UI shows only the file and containing folder names.
- Do write testing against copied generated vaults, not the regenerated fixture or real vaults.
