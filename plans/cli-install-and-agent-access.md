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
