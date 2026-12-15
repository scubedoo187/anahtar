# CLI install, agent access, and permanent delete

Status: approved for autonomous implementation (2026-12-15). Ledger: `plans/cli-agent-ledger.html`.

## Goals

1. The `anahtar` command works after a normal install, without Cargo.
2. Install is light and fast: one button in the app, or one script line.
3. An AI agent (or any script) can fetch a secret through the CLI only after the user approves it in the running app. The CLI never sees the master password.
4. Items in the recycle bin can be deleted for good, and the bin can be emptied.

Non-goals now: Homebrew cask, signing/notarization, XPC broker, Windows/Linux.

## Decisions

| # | Topic | Decision |
|---|---|---|
| D1 | CLI location | `Anahtar.app/Contents/Helpers/anahtar` (release build of `anahtar-cli`), so app and CLI update together |
| D2 | PATH link | Symlink `anahtar` → the bundled CLI. Try `/usr/local/bin` (create dir if missing); if not writable, ask once for an admin password (`osascript … with administrator privileges`); if refused, use `~/.local/bin` and show the one PATH line to add. Never edit shell rc files |
| D3 | Link ownership | Install/uninstall only touch a link that points into an `Anahtar.app`; an unrelated `anahtar` file is reported, never replaced |
| D4 | Install UI | Settings › General › 「Command Line」 section: status, Install, Uninstall. A dismissible card on the unlock screen while the command is not installed |
| D5 | Script install | `scripts/install.sh`: copy `Anahtar.app` from `dist/` (or a given path) to `/Applications`, then link the CLI with the D2 order. `--no-cli`, `--prefix DIR` |
| D6 | Agent transport | Unix domain socket `~/Library/Application Support/Anahtar/agent.sock`, directory 0700, socket 0600. Exists only while a vault is unlocked; removed on lock/quit |
| D7 | Caller identity | App reads the peer pid (`LOCAL_PEERPID`) and shows the process chain up to 4 parents (e.g. `anahtar ← zsh ← claude`) in the approval prompt |
| D8 | Approval | One approval sheet at a time (others get `busy`). Choices: Deny, Allow once, Allow 10 minutes. A 10-minute grant covers the same entry + field + top requesting program (the outermost non-shell ancestor shown). Lock clears all grants |
| D9 | Setting | Settings › General › 「Allow command-line requests」, default on. Off → socket not created, CLI gets `disabled` |
| D10 | Secret reference | `anahtar://<group path>/<title>/<field>` (group path without `Root/`) or `anahtar://<entry-uuid>/<field>`. Fields: `password`, `username`, `url`, `notes`, `totp` (current code). Ambiguous title → `ambiguous` error listing ids |
| D11 | CLI commands | `anahtar status`, `anahtar read <ref>`, `anahtar run --env NAME=<ref> … -- <cmd>`. All take `--json`, `--wait <sec>` (wait for unlock), `--no-input` is implied: these commands never prompt |
| D12 | Masking | `run` pipes child stdout/stderr and replaces every fetched secret value with `<concealed by anahtar>`; `--no-mask` turns it off. Exit code of `run` = child's |
| D13 | Exit codes | 0 ok · 1 error · 2 usage · 3 app not running · 4 locked · 5 denied · 6 not found · 7 ambiguous · 8 busy · 9 disabled |
| D14 | Permanent delete | Deleting an item that is already in the recycle bin deletes it for good after a stronger confirm ("can't be undone"). Recycle bin folder gets 「Empty Recycle Bin」 (confirm with count). Backups are still written as for every save |
| D15 | Agent docs | `docs/cli-agent-access.md`: how agents should use `run` first, `read` only when needed; exit codes; threat model notes |

## Agent protocol (v1)

One JSON request per connection, newline-terminated, max 16 KiB; one JSON response, then close. 30 s read timeout on the request; approval may take up to 120 s, then `denied` with `reason: "timeout"`.

Request:

```json
{"v":1,"op":"status"}
{"v":1,"op":"read","ref":"anahtar://Web/GitHub/password","client":{"name":"anahtar","version":"0.1.0","purpose":"run"}}
```

Response:

```json
{"v":1,"ok":true,"status":{"unlocked":true,"vault":"My Passwords.kdbx"}}
{"v":1,"ok":true,"value":"…","entry_id":"…","field":"password"}
{"v":1,"ok":false,"error":{"kind":"denied|locked|not_found|ambiguous|busy|disabled|bad_request","message":"…","candidates":[{"id":"…","path":"Web/GitHub"}]}}
```

`status` never needs approval and never returns secrets; `vault` is the file name only. `run` sends one `read` per distinct ref (a 10-minute grant avoids repeated prompts).

When the socket is missing: CLI checks whether the app is running (`pgrep`-equivalent via `NSRunningApplication` is not available in Rust → check for the process by bundle path with `ps`); running → `locked` (4), else `app not running` (3). `--wait N` polls for the socket every 0.5 s up to N seconds.

### Implementation notes (lane C)

- Ref resolution: `anahtar://<title>/<field>` (no folder) matches the title in any folder, so a title used twice returns `ambiguous` with candidate ids. Path refs skip the recycle bin; id refs do not. Segments may be percent-encoded (`%2F` for a `/` in a title).
- D8 "top requesting program": the grant is tied to the *nearest* non-shell ancestor of the CLI (`claude` in `anahtar ← zsh ← claude ← Terminal`), not the outermost one shown, so a grant never covers a whole terminal app.
- D9 "disabled": while the setting is off the app keeps an empty marker `<socket path>.disabled` (removed when the setting is on and on quit). With no socket, the CLI answers 3 if no `Anahtar` process runs, else 9 if the marker exists, else 4.
- `ANAHTAR_AGENT_SOCKET` overrides the socket path for both app and CLI (tests never touch the real path).
- Approval comes before any lookup answer: `not_found`, `ambiguous` (with candidates), and empty-field replies are sent only after Allow, so a caller cannot enumerate items without the user (fixed 2026-12-15 after hands-on testing). An unmatched request cannot get a 10-minute grant.
- App-side read failures after approval come back as `not_found` (exit 6). `bad_request` from the app exits 1; CLI-side syntax errors exit 2.
- The approval alert has no Return default (Deny answers Escape) because the app comes forward while the user may be typing elsewhere.

## Threat notes

- Same-user malware can connect to the socket like any program; the approval prompt with the process chain is the defense. Grants are short and cleared on lock.
- The value crosses the socket in plain text inside the user's own account (same trust level as the clipboard path).
- `read` prints the secret to stdout; agents should prefer `run` so the value goes into the child's environment and is masked in output.
- Ad-hoc signing means no code-signature check of the CLI for now; revisit with signing.

## Phase 2: CLI session without the app (2026-12-15)

User decision: add an unlocked CLI session (option 2, `ssh-agent` style) so `read`/`run` work without the Anahtar app. Expiry has a default and is configurable in app Settings and in the CLI config.

| # | Topic | Decision |
|---|---|---|
| S1 | Commands | `anahtar unlock [--vault P] [--key-file K] [--ttl 4h]` asks the master password once (terminal prompt), verifies it, and starts a background session process; `anahtar lock` ends it; `anahtar status` shows the session (vault file name, time left) as well as the app |
| S2 | Expiry | Absolute expiry, default **4 hours**. Allowed: 1h, 2h, 4h, 8h, 12h (CLI also accepts minutes 15–720 via `--ttl 90m`). Config key `session_ttl_minutes` (`anahtar config set session-ttl 4h`); app Settings › General › Command Line shows a picker that writes the same config key (via the bundled CLI) |
| S3 | Where values come from | `read`/`run` use the session when one is running; otherwise they fall back to the app approval path (phase 1). `--via app` / `--via session` forces one |
| S4 | Session process | Re-exec of the same binary (hidden subcommand), detached (`setsid`), password passed over a pipe, never argv/env. Holds credentials in memory (zeroized on exit) and the opened vault; reopens when the vault file's mtime/size changes. Exits at expiry, on `anahtar lock`, on SIGTERM, or if the vault can no longer be opened |
| S5 | Socket | `~/Library/Application Support/anahtar/session.sock` (dir 0700, socket 0600), same JSON protocol v1 (`status`, `read`). Rejects peers with a different uid (`getpeereid`). Override `ANAHTAR_SESSION_SOCKET` for tests |
| S6 | Resolution | Same reference rules as the app (folder/title, title-only, id; recycle bin only by id; `%2F`), implemented in Rust, with not-found / ambiguous / empty-field answers |
| S7 | No approval | While a session is open any program running as the user can read any item without a prompt. This is the user's explicit choice; docs and the `unlock` output say so, and recommend `anahtar lock` when done |
| S8 | Never written | The master password and decrypted vault are never written to disk, logs, or the socket except the requested field value |

### Implementation notes (lane session, T13–T16)

- Code: `crates/anahtar-cli/src/session.rs` (unlock, lock, session process, Rust port of `AgentSecretRef`/`AgentEntryResolver`), client side in `agent.rs` (`Client::choose`, `--via`, combined `status`). E2E: `scripts/session-e2e.sh` (temp HOME and sockets, copy of the public test vault, `expect` for the password).
- The session socket lives next to `config.toml` (`BaseDirs::config_dir()/anahtar/session.sock`, lower-case `anahtar`, unlike the app's `Anahtar/agent.sock`).
- Extra protocol op `lock` (session socket only): the session removes its socket, answers `{"ok":true}`, and exits. `unlock` uses it to replace a running session; the socket is removed only if it is still the same inode, so a replacing session is never unlinked by the old one.
- `unlock` verifies the password itself, then starts the session, which opens the vault again (two KDF runs) and answers `status` before `unlock` returns.
- The session process marks inherited file descriptors close-on-exec, so `x=$(anahtar unlock)`-style callers are not held open by it.
- Requests are served one at a time (10 s read timeout, 16 KiB); a peer with a different uid is closed without an answer. Reopen check is lazy (on each `read`); a failed reopen answers `locked` (exit 4) and ends the session.
- `status` exit: 0 when either the session or the app can serve, else the app path's code; `--wait` applies to the app only when no session runs. JSON keeps `status` (app) and adds `session`.
- Test-only env `ANAHTAR_SESSION_TTL_SECS_FOR_TESTS` overrides the session length in seconds.
- App picker (Settings › General › Command Line, "Command-line session length", 1/2/4/8/12 h): reads `anahtar config get session-ttl` and writes `anahtar config set session-ttl <N>h` through the bundled CLI; a value set from Terminal that is not a preset (say 90m) is kept as an extra choice. Disabled with a note when there is no bundled CLI (debug run).
