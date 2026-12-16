# Anahtar

Anahtar is a native macOS password manager that stores data in KeePass-compatible vault files. The current build is an unsigned closed alpha for controlled testing; it is not ready for public distribution or a user's only copy of important passwords. A Rust command-line app remains available for development and advanced workflows.

## Current status

Completed:

- Phase 1: read-only CLI
- Phase 2: non-destructive KDBX4.1 `upgrade` / save-as flow
- Phase 3: minimal write commands with save-as
- Phase 4: daily-use CLI polish
- Phase 5: CLI password-manager productization
  - password-only and password + key-file unlock
  - safe in-place writes with backup/temp/final verification
  - explicit selectors
  - group management and entry move
  - non-secret audit reports
  - shell completions and CI
- Phase 5.5: UI-readiness cleanup
  - `anahtar-app` service facade for GUI/CLI reuse
  - GUI API contract
  - stronger CI/product smoke checks

Current macOS alpha:

- Create and open password vaults.
- Manage saved items and folders.
- Copy passwords and verification codes with configurable clipboard clearing.
- Automatically lock after inactivity.
- English and Korean user-facing text.

Current limitations:

- Browser sign-in is **Coming Soon** in normal builds. An explicit developer-preview build exists for test accounts only.
- No mobile app.
- No sync engine.
- No background unlock daemon.
- Windows replacement semantics need dedicated validation before Windows-first use.

When `--output` is omitted, write commands update the target vault in place using backup + temp save + reopen verification. Explicit `--output` keeps non-mutating save-as behavior.

## Safety model

See `docs/threat-model.md` for the detailed threat model.

- Do not commit real `.kdbx`, `.kdb`, `.key`, or `.keyx` files.
- `assets/` is ignored and is intended only for local/private vault copies.
- Generated test vault binaries are ignored and can be regenerated locally.
- Passwords are prompted through TTY, not accepted as plain CLI arguments.
- Write commands use temp-file save + reopen verification before final rename.
- Existing output files are protected unless `--force` is passed.
- `input == output` is rejected for write commands.

## Installation

Requirements: macOS 13 or later on Apple silicon, Rust (stable, via `rustup`), and Xcode Command Line Tools (`xcode-select --install`).

### 1. Install the app

```bash
git clone git@github.com:scubedoo187/anahtar.git
cd anahtar
scripts/build-alpha.sh
scripts/install.sh
open /Applications/Anahtar.app
```

`scripts/install.sh` copies the newest `dist/anahtar-closed-alpha-*/Anahtar.app` (or a path you pass) to `/Applications` and links the `anahtar` command (step 2). If Anahtar is running from `/Applications`, it asks before quitting it (`--yes` skips the question). Options: `--app-dir DIR` installs the app elsewhere, `--prefix DIR` links the command into `DIR`, `--no-cli` skips the command.

The alpha app is unsigned. If macOS blocks the first launch, allow it once in **System Settings > Privacy & Security** (only for a build you built or trust). To update, run `scripts/build-alpha.sh` and `scripts/install.sh` again; settings and recent vaults are kept.

### 2. Install the `anahtar` command

The app carries the command at `Anahtar.app/Contents/Helpers/anahtar`, so it updates with the app. Link it with either:

- **The app:** **Settings > General > Command Line > Install** (the unlock screen also offers it until it is installed), or
- **The script:** `scripts/install.sh` does it after copying the app.

Both create a symlink named `anahtar` in `/usr/local/bin`. If that folder is not writable, you are asked once for your administrator password; if you decline, the link goes to `~/.local/bin` and you are shown the one line to add to your shell settings. Neither touches your shell files, and an `anahtar` that belongs to another program is never replaced. **Uninstall** in Settings removes only the Anahtar link.

```bash
anahtar --version
```

Developer route (builds the CLI from source into `~/.cargo/bin`, which `rustup` adds to `PATH`):

```bash
cargo install --path crates/anahtar-cli
```

Optional shell completions (zsh example):

```bash
mkdir -p ~/.zfunc && anahtar completions zsh > ~/.zfunc/_anahtar
# add once to ~/.zshrc, before compinit:  fpath=(~/.zfunc $fpath)
```

### 3. Set a default vault

So that commands work without `--vault`:

```bash
anahtar config set vault ~/path/to/vault.kdbx
anahtar config set key-file ~/path/to/vault.keyx   # only if your vault uses a key file
anahtar config show
anahtar list                                       # uses the default vault
```

The path is stored as an absolute path in `~/Library/Application Support/anahtar/config.toml`, so it works from any directory. `--vault <path>` on any command still overrides it. See [Config and default vault](#config-and-default-vault) for all settings.

### 4. Let scripts and AI agents use a password (optional)

With Anahtar open and unlocked, a script or agent can ask for a value; Anahtar shows who is asking and waits for your approval.

```bash
anahtar status
anahtar run --env GITHUB_TOKEN=anahtar://Web/GitHub/password -- gh repo list   # value masked in output
anahtar read anahtar://Web/GitHub/username                                     # prints the value
anahtar copy anahtar://Web/GitHub/password                                     # to the clipboard, cleared after 30 s
```

References, exit codes, and agent guidance: [`docs/cli-agent-access.md`](docs/cli-agent-access.md). Turn it off in **Settings > General > Allow command-line requests**.

Without the app, open a time-limited command-line session instead (no approval prompts while it is open):

```bash
anahtar unlock                     # asks the master password once; default 4 hours
anahtar read anahtar://Web/GitHub/username
anahtar list                       # list, search, show, totp, group list, audit, copy-* use it too
anahtar lock                       # end it early
anahtar config set session-ttl 8h  # or Settings > General > Command Line (1-12 hours)
```

While a session is open, any program running as you can read items from that vault without asking. Lock it when you are done.

### Uninstall

Use **Settings > General > Command Line > Uninstall** first to remove the command link, then:

```bash
rm -rf /Applications/Anahtar.app
cargo uninstall anahtar-cli                      # only if you used the developer route
rm -rf ~/Library/Application\ Support/anahtar   # CLI config (vault files are not touched)
```

## Build, test, and install

```bash
cargo fmt --all -- --check
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
cargo check --workspace --examples
```

Run the CLI through Cargo:

```bash
cargo run -q -p anahtar-cli -- --help
```

Install locally:

```bash
cargo install --path crates/anahtar-cli
anahtar --version
```

Generate shell completions:

```bash
anahtar completions zsh > _anahtar
anahtar completions bash > anahtar.bash
anahtar completions fish > anahtar.fish
```

Release builds should use Cargo's release profile:

```bash
cargo build --release -p anahtar-cli
```

Product smoke check:

```bash
tmp="$(mktemp -d)"
cargo install --path crates/anahtar-cli --root "$tmp" --quiet
"$tmp/bin/anahtar" --version
"$tmp/bin/anahtar" completions bash >/tmp/anahtar-completions.bash
rm -rf "$tmp"
```

Dependency security tools such as `cargo audit`/`cargo deny` are deferred to a later security-hardening pass so policy tuning does not block product work.

## Unsigned macOS closed alpha

Run every non-interactive gate and build the local app:

```bash
scripts/alpha-preflight.sh
```

Produce a labeled app directory with per-file checksums and an artifact-manifest checksum:

```bash
scripts/build-alpha.sh
```

The output under `dist/` is unsigned/not notarized and not suitable for public distribution. Follow `docs/closed-alpha-tester-guide.md`; diagnostics schema is documented in `docs/privacy-safe-diagnostics.md`.

## Generate synthetic Phase 3 test vault

The generated test vault contains only fake credentials and uses the public test password `testpass`.

```bash
cargo run -q -p anahtar-core --example generate_phase3_vault
```

Output:

```text
test-vaults/generated/phase3-base.kdbx
```

This path is ignored by git.

## Config and default vault

Set a default vault:

```bash
cargo run -q -p anahtar-cli -- config set vault test-vaults/generated/phase3-base.kdbx
```

`config set vault` requires the vault file to exist and stores its canonical absolute path. This makes the default vault stable when Anahtar is run from another working directory.

Show config:

```bash
cargo run -q -p anahtar-cli -- config show
```

Set defaults:

```bash
cargo run -q -p anahtar-cli -- config set generator-length 32
cargo run -q -p anahtar-cli -- config set clipboard-clear-after 30
```

All vault commands accept `--vault <path>` to override the default.

If your KeePass vault uses a key file, configure it once:

```bash
cargo run -q -p anahtar-cli -- config set key-file /path/to/vault.keyx
```

Or pass it per command:

```bash
cargo run -q -p anahtar-cli -- list --key-file /path/to/vault.keyx
```

`config set key-file` requires the key file to exist and stores its canonical absolute path, matching the default vault path behavior. The key-file path is local configuration, not secret material, but the key-file contents must still be protected.

## Clipboard behavior

Clipboard commands use the operating system clipboard through `arboard`, so they require a desktop/session environment with clipboard access. Headless CI or SSH-only environments may not support clipboard commands.

Copy commands intentionally wait until the clear timeout expires. Anahtar only clears the clipboard if it still contains the exact value Anahtar copied.

For faster shell workflows, lower the timeout:

```bash
cargo run -q -p anahtar-cli -- config set clipboard-clear-after 10
```

## CLI examples

Inspect header without unlocking:

```bash
cargo run -q -p anahtar-cli -- inspect --vault test-vaults/generated/phase3-base.kdbx
```

List entries:

```bash
cargo run -q -p anahtar-cli -- list --vault test-vaults/generated/phase3-base.kdbx
```

Search entries:

```bash
cargo run -q -p anahtar-cli -- search --vault test-vaults/generated/phase3-base.kdbx github
```

Show an entry without revealing its password. Explicit selectors are preferred for duplicate-safe workflows:

```bash
cargo run -q -p anahtar-cli -- show --vault test-vaults/generated/phase3-base.kdbx --title "Github Test"
cargo run -q -p anahtar-cli -- show --id '<entry-uuid>'
```

Copy fields:

```bash
cargo run -q -p anahtar-cli -- copy-password --vault test-vaults/generated/phase3-base.kdbx --title "Github Test"
cargo run -q -p anahtar-cli -- copy-username --vault test-vaults/generated/phase3-base.kdbx --id '<entry-uuid>'
cargo run -q -p anahtar-cli -- copy-url --vault test-vaults/generated/phase3-base.kdbx --url 'https://github.com'
```

Generate a password:

```bash
cargo run -q -p anahtar-cli -- generate
cargo run -q -p anahtar-cli -- generate --length 40
cargo run -q -p anahtar-cli -- generate --copy
```

Show a TOTP code without exposing the OTP URI:

```bash
cargo run -q -p anahtar-cli -- totp --vault path/to/vault-with-otp.kdbx --title "Entry Title"
```

Add an entry. When `--output` is omitted, Anahtar safely updates the configured/resolved vault in place by creating a backup, writing a verified temp output, replacing the target, and reopening the final target.

```bash
cargo run -q -p anahtar-cli -- add \
  --group 'General/Web' \
  --title 'Anahtar Test Entry' \
  --username 'anahtar@example.com' \
  --generate-password \
  --url 'https://example.com'
```

Use explicit save-as by passing `--output`:

```bash
cargo run -q -p anahtar-cli -- add \
  --vault test-vaults/generated/phase3-base.kdbx \
  --output test-vaults/generated/outputs/phase3-add.kdbx \
  --group 'General/Web' \
  --title 'Anahtar Test Entry' \
  --username 'anahtar@example.com' \
  --generate-password \
  --url 'https://example.com'
```

Edit an entry using save-as:

```bash
cargo run -q -p anahtar-cli -- edit \
  --vault test-vaults/generated/outputs/phase3-add.kdbx \
  '<entry-uuid>' \
  --output test-vaults/generated/outputs/phase3-edit.kdbx \
  --set-username 'updated-anahtar@example.com'
```

Delete an entry by UUID using save-as:

```bash
cargo run -q -p anahtar-cli -- delete \
  --vault test-vaults/generated/outputs/phase3-edit.kdbx \
  '<entry-uuid>' \
  --output test-vaults/generated/outputs/phase3-delete.kdbx
```

Group and organization commands:

```bash
cargo run -q -p anahtar-cli -- group list
cargo run -q -p anahtar-cli -- group add 'General/API'
cargo run -q -p anahtar-cli -- group rename 'General/API' 'Services'
cargo run -q -p anahtar-cli -- group delete 'General/Old' --yes
cargo run -q -p anahtar-cli -- move --id '<entry-uuid>' --group 'General/API'
```

Audit without printing secrets:

```bash
cargo run -q -p anahtar-cli -- audit
cargo run -q -p anahtar-cli -- audit --json
```

Upgrade/save-as to KDBX4.1:

```bash
cargo run -q -p anahtar-cli -- upgrade \
  --vault path/to/input.kdbx \
  --output path/to/output.kdbx
```

## Project layout

```text
crates/
  anahtar-core/   # KDBX domain operations and safe public DTOs
  anahtar-app/    # stateless GUI/CLI application service facade
  anahtar-cli/    # CLI product surface, prompts, config, printing, clipboard
docs/             # roadmap, phase plans, threat model, GUI API contract
spikes/           # research/prototype code
test-vaults/      # README plus ignored local/generated fixtures
```

Local `journals/` are intentionally ignored and are not part of the public repository.

## Planning docs

- `PLAN.md`
- `docs/anahtar-roadmap.md`
- `docs/anahtar-final-goals.md`
- `docs/threat-model.md`
- `docs/gui-api-contract.md`
- `docs/phase-plans/phase-5-cli-password-manager-productization.md`
- `docs/phase-plans/phase-5-5-ui-readiness-cleanup.md`
- `docs/phase-plans/phase-6-gui-alpha.md`

Older phase plan files remain as historical implementation records.
