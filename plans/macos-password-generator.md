# Native macOS password generator — two-step delivery plan

## Goal

Give Anahtar users a credible password candidate instead of an unaided text field when they:

- add an item;
- edit an item's password; or
- create a vault.

Deliver this as two consecutive commits. Phase 1 establishes the final Rust/FFI contract and a fixed safe default. Phase 2 exposes customization without replacing that contract.

## Product comparison used for scope

- 1Password provides generated custom/random passwords for stored website credentials and a separate memorable-password mode for secrets people must remember.
- Strongbox advertises customizable password generation and Diceware generation on macOS.
- NIST SP 800-63B-4 prioritizes password length, discourages verifier-enforced composition rules, and recommends allowing password-manager generation and paste.

References:

- https://support.1password.com/generate-website-password/
- https://support.1password.com/getting-started-browser/
- https://strongboxsafe.com/comparison/
- https://pages.nist.gov/800-63-4/sp800-63b.html#passwords

## Decisions

- Rust remains the only random-password authority.
- Use the operating system cryptographic random source through `rand::rngs::OsRng`.
- Default random password length is 32 characters.
- The alphabets are fixed in Rust: lowercase `abcdefghijklmnopqrstuvwxyz`, uppercase `ABCDEFGHIJKLMNOPQRSTUVWXYZ`, digits `0123456789`, and symbols `!@#$%^&*()-_=+[]{};:,.?/`.
- Generation never automatically copies a candidate to the clipboard.
- Generated values are never logged, included in support information, status text, write reports, generator preferences, recent-vault metadata, or a separate generator history. Once the user saves an item, its password is persisted only as that vault item's protected password field.
- Draft cleanup clears generated values and generation metadata on save, cancel, lock, and vault close/change. A recoverable save/create error keeps the draft in the visible sheet so the user can retry or explicitly cancel. This limits lifetime but does not claim guaranteed memory erasure from Swift `String` storage.
- A nonempty value typed or pasted into the current draft is never replaced without explicit confirmation. In Edit Item, the existing protected password is intentionally not loaded into the draft; choosing Generate and then Save is itself the explicit replacement path.
- Do not display an invented strength score or guessed cracking time. Describe the candidate factually, for example, “32 random characters.”
- New-vault generation is allowed, but it carries a stronger recovery warning because Anahtar does not store or recover the vault password.
- Word-based/Diceware generation is deferred. It requires a separately reviewed word-list source, license, language policy, and entropy model; it must not be improvised from application-localized strings.
- Password history, breach lookup, website-specific recipes, PIN generation, and browser integration are out of scope for these two phases.

## Final Rust contract established in Phase 1

Create a generator module in `anahtar-core`, rather than exposing the CLI module.

```text
PasswordGeneratorOptions
- length: 8...256
- include_digits: Bool
- include_symbols: Bool
- exclude_ambiguous: Bool

GeneratedPassword
- password: String
- length: Int
```

Lowercase and uppercase letters remain enabled as separate classes in this two-phase scope. This prevents an empty alphabet and keeps the UI narrow. Digit and symbol controls are exposed in Phase 2. `exclude_ambiguous` removes exactly `I`, `l`, `1`, `O`, `o`, and `0` from every enabled class.

Generation rules:

1. Reject lengths outside 8–256.
2. Build the alphabet from lowercase and uppercase as separate always-enabled classes, plus enabled optional classes.
3. Use `SliceRandom::choose` and `SliceRandom::shuffle`, avoiding hand-written modulo indexing. The public production wrapper always supplies `OsRng`; a private generic RNG seam exists only so deterministic tests can cover selection paths.
4. Guarantee at least one lowercase and one uppercase character, plus one from every enabled optional class.
5. Shuffle with `OsRng` after satisfying enabled classes.
6. Move the candidate only through the synchronous core → FFI-owned response → decoded Swift draft → optional clipboard/save path. Minimize copies after each boundary finishes. The explicit exception is new-vault generation, where the active sheet intentionally holds equal password and confirmation strings until save or cleanup.

The macOS UI will expose 12–64 characters in Phase 2, while Rust retains 8–256 for compatibility with the existing CLI contract.

## Phase 1 — minimum credible generator

### Core and CLI

1. Add `crates/anahtar-core/src/passwords.rs` with the options type, generated result, default options, validation, and generator.
2. Re-export the safe generator API from `anahtar-core`.
3. Replace `crates/anahtar-cli/src/generator.rs` implementation with a thin call into `anahtar-core` so CLI behavior remains compatible.
4. Keep `anahtar generate`, `--length`, and `add --generate-password` behavior unchanged.

### FFI and Swift bridge

1. Add `anahtar_generate_password_json` with request JSON `{ "length": 32, "include_digits": true, "include_symbols": true, "exclude_ambiguous": false }` and response data `{ "password": "…", "length": 32 }` inside the existing `FfiResponse` envelope.
2. Accept the complete options object from the start, even though Phase 1 macOS calls only the default.
3. Return a dedicated generated-password response; do not reuse a write report.
4. Use the existing `anahtar_string_free` ownership rule for the returned C string. Map ordinary generator errors to `generation_failed`; an unwinding panic caught by the existing FFI boundary maps to the same generic localized generation error in Swift. An unrecoverable process abort cannot be converted into a response and is not claimed otherwise. RNG failure must fail closed and preserve no partial candidate. Never surface raw details in normal UI.
5. Add matching request/result types and `BackendBridge.generatePassword`.

### macOS UI

Create one reusable password-helper row and use it in:

- `AddEntrySheet`;
- `EditEntrySheet`; and
- `CreateVaultSheet`.

Phase 1 controls:

- **Generate Secure Password** — generates the default 32-character candidate.
- **Generate Again** — replaces a candidate that Anahtar generated in the current draft.
- **Show/Hide** — explicitly reveals or conceals the current field.
- **Copy** — explicit only, using the existing timed clipboard-clear policy.
- A factual caption shown only for a generated candidate: **Generated: 32 random characters**. Manual values receive no generated-password claim.

Replacement and edit-state behavior:

- Empty field: generate immediately.
- Candidate generated by Anahtar in this draft: regenerate immediately.
- Nonempty manually entered value: show **Replace the password you entered?** before generating.
- Candidate source is event-based, not inferred by comparing strings: a successful Generate sets `generated(metadata)`; any later typed/pasted edit sets `manual`, even if the user restores identical text. In the new-vault sheet, editing either primary or confirmation text causes the next Generate action to confirm before replacing both fields.
- A generation request is transactional: on failure, existing field values, candidate source/metadata, reveal state, acknowledgment, and clipboard remain unchanged; only a localized inline error changes.
- Every successful Generate conceals the new primary candidate, even if the previous value was revealed. Show reveals only the primary password field; the new-vault confirmation field remains concealed.
- Copy always copies the primary password field, never confirmation. It is available for any nonempty primary value, generated or manual, and always uses timed clipboard clearing.

New-vault behavior:

- Generation fills both password and confirmation fields because the generated strings cannot differ through typing.
- Show the generated candidate only after an explicit **Show** action.
- Before **Create Vault** becomes available for a generated candidate, require acknowledgment: **I saved this vault password somewhere safe. Anahtar cannot recover it.**
- Once generation has been used in a new-vault sheet, that sheet requires recovery acknowledgment until it is closed, even if the candidate is later edited. Generating again or changing either password field invalidates the current acknowledgment. Editing the primary password changes the current candidate state to manual and restores ordinary confirmation matching; editing confirmation alone does not mislabel the primary value.

Draft state to track separately for add, edit, and create flows:

- candidate source: `empty`, `manual`, or `generated(metadata)`; manual edit events never automatically restore generated state;
- the options snapshot inside generated metadata, used only for that candidate's visible caption;
- whether it is revealed;
- generation error;
- for new vault only, a sticky `usedGenerator` flag and whether recovery acknowledgment is currently checked.

All of this state is reset through each flow's existing success/cancel cleanup, `lockVault`, and vault close/change. Recoverable save/create errors preserve the current visible draft.

### Phase 1 acceptance gate

Automated:

- Deterministic tests through the private RNG seam cover bounds and every class-selection path, including exact alphabets, separate lowercase/uppercase guarantees, optional classes, and ambiguous-character exclusion. Production-wrapper tests provide sampled invariant checks. Source review confirms the public path always supplies `OsRng`; neither sample output nor tests are described as proof of cryptographic quality.
- Existing CLI tests continue to assert exact length, all four default classes, and the 8/256 bounds through the shared implementation. CLI output shape and flags remain unchanged; random byte-for-byte output is not a compatibility promise.
- FFI tests parse the response, assert only its length/class invariants, free it through `anahtar_string_free`, and confirm `generation_failed` maps to localized copy. Test diagnostics must not print the candidate on success or failure.
- Sentinel-based diagnostics and preference tests, plus code review of all generator call sites, provide bounded assurance that candidates do not enter support information, status messages, auxiliary persistence, or logs.
- Swift harness tests replacement state, transactional failure behavior, reveal reset, cleanup transitions, and the new-vault acknowledgment policy independently of SwiftUI.
- Full `scripts/alpha-preflight.sh` passes.

Real-surface smoke with a disposable vault:

1. Generate and save a new item; retain the candidate separately for the test, lock/reopen, and assert exact round-trip equality through the reveal action.
2. Edit an existing item's password using generation; retain the candidate separately, lock/reopen, and assert exact round-trip equality.
3. Exercise **Generate Again** and confirm it replaces the active generated draft and metadata without touching the clipboard. Automated policy tests use injected fixed candidates to verify replacement; the real `OsRng` smoke does not fail solely because two samples happen to match.
4. Confirm explicit **Copy** follows the configured clear interval and clears only an unchanged copied value.
5. Create a disposable vault with a generated password, quit, and reopen it with the separately retained candidate.
6. Cancel, lock, and change/close the vault from every applicable sheet. A policy harness inspects internal draft values and metadata after each transition; the UI smoke separately confirms no candidate returns visibly.

Do not infer randomness quality from attractive-looking samples or a flaky uniqueness test. The security claim is bounded to the reviewed `OsRng` construction and deterministic alphabet/length invariants.

### Phase 1 commit

```text
Add native secure password generation
```

## Phase 2 — random-password options without redesign

Build directly on the Phase 1 request object and helper row.

### UI additions

Add an **Options…** popover to the shared helper:

- Length: stepper and slider, 12–64, default 32.
- Include numbers: on by default.
- Include symbols: on by default.
- Avoid similar-looking characters: off by default to preserve existing CLI output behavior.
- Before generation, a next-generation summary such as **Next password: 24 characters · numbers · symbols**.
- After generation, a separate immutable candidate summary captured with that candidate, such as **Generated: 32 characters · numbers · symbols**. Later option changes do not relabel the existing candidate.
- **Use Defaults** resets to 32 characters with numbers and symbols enabled.

Changing an option generates nothing by itself. The user must choose **Generate** or **Generate Again**, preventing silent replacement of a visible draft.

### Preference behavior

- Persist only generator options in `UserDefaults`; never persist generated candidates or candidate metadata.
- Treat the known preference fields atomically: if any required field is missing, has the wrong type, or is out of range, replace the entire option set with defaults. Ignore unknown keys for forward compatibility.
- Use one option set across add, edit, and new-vault flows for predictable behavior.
- Apply option changes immediately to the next generation.
- Reject corrupted/out-of-range persisted values and fall back to defaults.
- Language changes update labels immediately without changing options or regenerating a password.

### Compatibility behavior

- Letter characters are always enabled.
- Turning symbols off supports websites that reject punctuation.
- Turning numbers off is allowed.
- The UI minimum of 12 supports restrictive sites, but mark 12–14 with a neutral “shorter than Anahtar's 32-character default” note rather than a strength score. This is a generator compatibility control, not a claim that 12 characters satisfies NIST's single-factor verifier minimum.
- The default remains 32 even though NIST's minimum guidance is lower; NIST's minimum is not presented as an Anahtar strength rating.

### Phase 2 acceptance gate

Automated:

- Every option combination produces only its exact permitted alphabet and includes lowercase, uppercase, and each enabled optional class.
- Invalid persisted settings fall back safely.
- Option changes do not generate, replace, copy, save, or reveal a candidate.
- Localization parity and jargon checks pass in English and Korean.
- The Phase 1 policy harness verifies that manual primary or confirmation edits require replacement confirmation, generated-vault creation remains disabled before acknowledgment, regeneration invalidates acknowledgment, and cancel/lock/vault-change actions leave empty draft values and metadata.
- A real SwiftUI smoke confirms those policy states are wired to the visible buttons and sheets.
- The Phase 1 cleanup, diagnostics, and clipboard tests continue to pass.
- Full `scripts/alpha-preflight.sh` passes.

Real-surface smoke:

1. Generate with default options in all three forms.
2. Generate 12- and 64-character boundary candidates.
3. Generate without symbols, without numbers, and with ambiguous characters excluded.
4. Restart Anahtar and confirm only options—not candidates—return.
5. Switch English/Korean while the options popover is open and confirm immediate relabeling without regeneration.

### Phase 2 commit

```text
Add configurable random password options
```

## Files expected to change

- `crates/anahtar-core/src/passwords.rs`
- `crates/anahtar-core/src/lib.rs`
- `crates/anahtar-core/src/types.rs` or direct module re-exports
- `crates/anahtar-cli/src/generator.rs`
- `crates/anahtar-ffi/src/lib.rs`
- `apps/anahtar-macos/Package.swift`
- `apps/anahtar-macos/Sources/AnahtarMac/AppModel.swift`
- `apps/anahtar-macos/Sources/AnahtarMac/BackendBridge.swift`
- `apps/anahtar-macos/Sources/AnahtarMac/RootView.swift`
- `apps/anahtar-macos/Sources/AnahtarMac/SettingsView.swift` only if a global default entry point is needed
- English/Korean `Localizable.strings`
- a pure Swift password-helper policy module and harness
- `scripts/alpha-preflight.sh`

## Stop conditions

Stop before committing if any of these occur:

- a candidate enters logs, support information, a write report, recent state, or persisted preferences;
- new-vault generation can complete without the recovery acknowledgment;
- replacing a manually entered value requires no confirmation;
- Generate or option changes copy automatically;
- app, CLI, and FFI use different random generators;
- normal UI exposes raw backend errors;
- a real create/save/lock/reopen smoke fails.
