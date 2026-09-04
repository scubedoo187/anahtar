# Anahtar product language guide

Anahtar's primary users are not expected to understand password-manager internals. Normal UI copy must describe the user's goal, result, and next step rather than the implementation.

## Supported languages

- English is the source language and should use short, plain sentences.
- Korean is a first-class localization and must contain the same keys as English.
- Settings offers **System Default**, **English**, and **한국어**. Changes apply immediately without restarting.
- **System Default** follows the macOS language preference.

Run `python3 scripts/check-localizations.py` whenever user-facing copy changes.

## Preferred terms

| Internal term | Normal UI |
|---|---|
| entry | item |
| group / group path | folder |
| KDBX database | password vault / vault file |
| backend / FFI / IPC / native host | Anahtar |
| TOTP | verification code |
| audit | security check |
| diagnostics | support information |
| assertion / signature | browser sign-in |
| RP ID / origin | website |
| credential ID / counter | do not show |
| in-memory session | do not show |

`Vault`, `passkey`, `key file`, and `clipboard` are acceptable where the user must recognize the concept. Key-file controls belong under **More options**.

## Error copy

- Say what could not be completed and give one safe next step.
- Do not expose Rust errors, file replacement internals, protocol values, identifiers, paths, or assertion material.
- Do not promise that data is intact unless that invariant is proven.
- Detailed troubleshooting belongs in privacy-safe support information, not a toast.

## Unreleased features

Browser sign-in is shown as **Coming Soon** in normal release UI. Development controls may appear only in DEBUG builds or a separately labeled developer artifact. Release builds must not start the development TCP passkey listener.
