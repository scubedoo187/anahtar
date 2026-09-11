# Per-item password generator rules

## Goal

Let each saved item retain the random-password settings that generated its password. A rule belongs to one KDBX item, not to a website domain, so two accounts at the same site can differ safely.

## Scope

- New item: start from the app-wide generator defaults; store a rule only when Anahtar generates that item's password.
- Edit item: load its saved rule when present; otherwise start from app-wide defaults. Store the currently used rule only when Anahtar generates a replacement password.
- New vault: remains app-wide because it has no saved website item.
- Existing CLI behavior remains unchanged and never creates generator rules.

## Storage and privacy contract

- Store one unprotected but KDBX-encrypted internal custom field, `Anahtar.PasswordGenerator.Rule`.
- Its JSON contains schema version 1 plus length, number, symbol, and ambiguous-character settings; it never contains a password or generated candidate.
- Rust validates the stored options on every read. Missing, malformed, unsupported, or invalid data is ignored and falls back to app-wide defaults.
- The field is hidden from normal item details, search, audit, support information, and write reports.
- Normal UI calls the behavior a saved password setting, never exposes the internal KDBX field name or JSON.

## Implementation order

1. Extend Rust add/edit requests and entry detail with optional generator options.
2. Persist and validate the versioned internal field during KDBX writes; exclude it from displayed custom fields.
3. Carry the optional rule through FFI and Swift.
4. Give Add Item and Edit Item independent option drafts. Their option changes affect only that item draft, not global defaults.
5. On editing, seed the draft from the saved rule if valid; otherwise use global defaults.
6. Verify save/reopen, malformed-rule fallback, FFI response safety, and macOS UI behavior.

## Acceptance gates

- A generated new item reopens with exactly the rule used to generate it.
- A generated edit replaces the item's rule; an edit without generation preserves its existing rule.
- Changing a draft option does not alter global defaults or another item.
- No rule includes or reveals a password candidate.
- A malformed internal field cannot crash, affect generation, or appear in normal UI.
- Full alpha preflight and a real app smoke pass.
