# Using Anahtar from scripts and AI agents

`anahtar status`, `anahtar read`, and `anahtar run` let a script or an AI agent (Claude Code, Codex, …) use a password from your vault **only after you approve it in the Anahtar app**. The command never asks for, receives, or stores your master password.

## How it works

1. Anahtar is open and the vault is unlocked.
2. The command asks the app over a private local socket (`~/Library/Application Support/Anahtar/agent.sock`, readable only by you; it exists only while the vault is unlocked).
3. The app comes forward and shows who is asking (for example `anahtar ← zsh ← claude`), which item, and which field.
4. You choose **Deny**, **Allow Once**, or **Allow for 10 Minutes**. The 10-minute choice covers the same item and field for the same requesting program. Locking the vault cancels every grant.

Turn the feature off in **Settings > General > Allow command-line requests**.

## References

```
anahtar://<folder path>/<title>/<field>   anahtar://Web/GitHub/password
anahtar://<title>/<field>                 anahtar://GitHub/username   (any folder)
anahtar://<item id>/<field>               anahtar://78155276-…/password
```

Fields: `password`, `username`, `url`, `notes`, `totp` (the current verification code). Folder paths leave out `Root/`. Items in the recycle bin are found only by id. Use `%2F` for a `/` inside a title. Every `read` and `run` asks for approval first, even when the reference matches no item, more than one item, or an empty field: whether something exists in your vault is revealed only after you allow the request. After approval, a title that matches more than one item fails with exit code 7 and lists the ids; no match or an empty field gives exit code 6.

## Commands

```bash
anahtar status                     # is the app running and unlocked? never needs approval
anahtar status --wait 60           # wait up to 60 s for you to unlock

# Preferred: the value goes into the child's environment and is masked in its output
anahtar run --env GITHUB_TOKEN=anahtar://Web/GitHub/password -- gh repo list

# Put a value on the clipboard without printing it; cleared after 30 s (config clipboard-clear-after)
anahtar copy anahtar://Web/GitHub/password
anahtar copy anahtar://Web/GitHub/password --clear-after 0   # keep it

# Only when a value must be printed (it appears on stdout)
anahtar read anahtar://Web/GitHub/username
```

`run` fetches each reference once, starts the command with the variables set, replaces every fetched value in its stdout and stderr with `<concealed by anahtar>` (`--no-mask` turns this off), and exits with the command's exit code. Add `--json` to get Anahtar's own errors as JSON.

## Session without the app (`anahtar unlock`)

When the app is closed, or for a long scripted task, you can unlock a vault for the command line. While the session is open, `read`, `copy`, `run` and the read-only vault commands for that vault (`list`, `search`, `show`, `totp`, `group list`, `audit`, `copy-password`, `copy-username`, `copy-url`) use it instead of asking for the master password; commands that write the vault still ask.

```bash
anahtar unlock                     # asks for the master password once; default vault and key file from config
anahtar unlock --vault ~/v.kdbx --ttl 90m
anahtar status                     # shows the session (vault, time left) and the app
anahtar lock                       # ends the session
```

While the session runs, `read` and `run` get values from it **without asking**: any program running as you can read any item from that vault until the session ends. Use it only when you accept that, and run `anahtar lock` when you are done. The session ends by itself after its length (default 4 hours; 15 minutes to 12 hours with `--ttl`, or set the default with `anahtar config set session-ttl 2h` or in **Settings > General > Command Line**). It also ends when the vault file can no longer be opened with the same password, and it picks up changes to the vault file automatically.

`read` and `run` use the session when one is running and otherwise ask the app. `--via app` always asks the app; `--via session` never does and fails with exit code 4 when no session runs. References and exit codes are the same either way.

The session keeps the master password and the opened vault only in memory, in a background `anahtar` process with a private socket (`~/Library/Application Support/anahtar/session.sock`, readable only by you; connections from other user accounts are refused).

## Exit codes

| Code | Meaning | What an agent should do |
|---|---|---|
| 0 | ok | — |
| 1 | error | report it |
| 2 | bad arguments or reference | fix the command |
| 3 | Anahtar is not running | ask the user to open Anahtar |
| 4 | vault is locked (or `--via session` with no session) | ask the user to unlock, or retry with `--wait` |
| 5 | denied, or not answered in 2 minutes | do not retry on your own; ask the user |
| 6 | item or field not found | check the reference |
| 7 | more than one item matches | use `anahtar://<id>/<field>` from the listed ids |
| 8 | another request is waiting for approval | wait, then retry once |
| 9 | turned off in Settings | tell the user; do not try other ways |

## Guidance for agents

- Prefer `run` over `read`, so the secret never enters your context or logs.
- Never write a fetched value to files, commit messages, or chat output.
- Ask for the narrowest field you need, and ask once; repeated prompts annoy the user and a denial (5) is final for that task.
- Start with `anahtar status` to give the user a clear message when the app is closed (3) or locked (4).
- Never run `anahtar unlock` yourself; it is the user's decision to allow reads without approval.

## Limits

- Any program running as you can ask; the approval prompt and the shown process chain are the protection. Read the prompt before approving.
- The value travels in plain text over the local socket inside your own account, at the same trust level as the clipboard.
- The alpha build is not code-signed, so the app cannot yet verify that the caller is the genuine `anahtar` command.
