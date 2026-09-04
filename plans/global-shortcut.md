# Anahtar global focus shortcut

## Goal

While Anahtar is running, `⌘⇧K` brings its existing main window (including an attached passkey approval sheet) to the foreground. The action is presentation-only: it does not unlock a vault, approve an assertion, sign, or read secrets.

## In scope

1. Register `⌘⇧K` with Carbon `RegisterEventHotKey` at app startup.
2. Persist one configurable shortcut as physical macOS virtual key code plus Command/Option/Shift/Control modifier mask in `UserDefaults`.
3. Add a SwiftUI `Settings` scene with a focused in-app recorder, registration status, and Restore Default action.
4. Change registration atomically from the user's perspective: if a replacement cannot register, restore and retain the previously working shortcut.
5. On activation: unhide Anahtar, activate it, restore a minimized window, and order the main window front. A pending approval is only shown; it is never approved by this action.
6. Add a pure/configuration harness and a manual release smoke checklist.

## Explicit boundaries

- The shortcut is available only while the Anahtar process is running. No Login Item, LaunchAgent, or relaunch-on-hotkey path is included.
- It does not use an event tap, keyboard monitoring, Accessibility permission, or Input Monitoring permission.
- macOS cannot reliably preflight every other app's local menu-equivalent shortcut. A failed global registration is surfaced in Settings; the active shortcut remains unchanged.
- No multi-shortcut profiles, iCloud sync, app-specific exclusions, or global conflict directory are included.

## Acceptance criteria

- A fresh install defaults to physical `K` with Command+Shift (`⌘⇧K`).
- A valid recorded shortcut applies immediately and survives relaunch.
- An invalid recording or failed registration leaves the former registered and persisted shortcut in place.
- The hotkey surfaces a hidden/minimized/inactive Anahtar window without changing vault lock state or accepting a passkey request.
- Configuration tests, Swift build, and a release manual smoke pass.

## Verification

- `AnahtarGlobalShortcutHarness`: default value, modifier normalization, invalid shortcut rejection, and isolated preference round trip.
- Release manual smoke: default `⌘⇧K` focused Anahtar from another app; recorded `⌘⇧V` applied; Restore Default immediately displayed and restored `⌘⇧K`; final default call passed.
