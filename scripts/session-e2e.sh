#!/bin/bash
# End-to-end check of `anahtar unlock` sessions (plans/cli-install-and-agent-access.md, Phase 2).
# Uses a copy of the public test vault, a temp HOME, and temp sockets: never the real
# config, sockets, or vaults. Needs `expect`. Usage: scripts/session-e2e.sh [path/to/anahtar]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${1:-$ROOT/target/debug/anahtar}"
SOURCE_VAULT="$ROOT/test-vaults/generated/phase3-base.kdbx"
[[ -x "$BIN" ]] || { echo "missing $BIN (cargo build -p anahtar-cli)"; exit 2; }
[[ -f "$SOURCE_VAULT" ]] || { echo "missing $SOURCE_VAULT"; exit 2; }

WORK="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/anahtar-session-e2e.XXXXXX")" && pwd -P)"
export HOME="$WORK/home"
export ANAHTAR_SESSION_SOCKET="$WORK/run/session.sock"
export ANAHTAR_AGENT_SOCKET="$WORK/agent.sock"
VAULT="$WORK/v.kdbx"
SOCK="$ANAHTAR_SESSION_SOCKET"
mkdir -p "$HOME"
cp "$SOURCE_VAULT" "$VAULT"

session_pids() { pgrep -f "session-serve .*--socket $SOCK" || true; }
cleanup() {
    local pids
    pids="$(session_pids)"
    [[ -n "$pids" ]] && kill $pids 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

FAILED=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILED=1; }

# run_with_password <password> <args...>: answers the master password prompt; output in $OUT.
run_with_password() {
    local password="$1"; shift
    OUT="$(expect -c "
        set timeout 60
        spawn -noecho {$BIN} $(printf '{%s} ' "$@")
        expect \"password:\"
        send \"$password\r\"
        expect eof
        catch wait result
        exit [lindex \$result 3]" 2>&1)"
    CODE=$?
}

# check <name> <expected exit code> <expected output substring> <args...>
check() {
    local name="$1" want_code="$2" want_text="$3"; shift 3
    OUT="$("$BIN" "$@" 2>&1)"; CODE=$?
    if [[ "$CODE" == "$want_code" && "$OUT" == *"$want_text"* ]]; then
        pass "$name"
    else
        fail "$name (exit $CODE, want $want_code; output: $OUT)"
    fi
}

wait_gone() {
    for _ in $(seq 1 40); do
        [[ ! -e "$SOCK" && -z "$(session_pids)" ]] && return 0
        sleep 0.25
    done
    return 1
}

ID=78155276-e381-4deb-b806-ee7fc8f27dbc

run_with_password wrong unlock --vault "$VAULT"
[[ "$CODE" == 1 && ! -e "$SOCK" ]] && pass "wrong password starts no session" || fail "wrong password (exit $CODE: $OUT)"

run_with_password testpass unlock --vault "$VAULT" --ttl 1h
if [[ "$CODE" == 0 && "$OUT" == *"Unlocked v.kdbx until"* && "$OUT" == *"without asking"* ]]; then
    pass "unlock"
else
    fail "unlock (exit $CODE: $OUT)"
fi
[[ "$(stat -f %Lp "$SOCK")" == 600 && "$(stat -f %Lp "$(dirname "$SOCK")")" == 700 ]] \
    && pass "socket 0600, directory 0700" || fail "socket permissions"
[[ "$(session_pids | wc -l | tr -d ' ')" == 1 ]] && pass "one detached session process" || fail "session process count: $(session_pids | tr "\n" " ") / $(pgrep -fl session-serve)"

check "status shows the session" 0 "Session: v.kdbx unlocked, 1h left" status
check "status --json" 0 '"expires_at"' status --json
check "read title only" 0 "github-user" read "anahtar://Github Test/username"
check "read folder path" 0 "https://github.com" read "anahtar://General/Web/Github Test/url"
check "read id" 0 "github-user" read "anahtar://$ID/username"
check "read ambiguous" 7 "anahtar://353b8a6c-cbd6-4379-87fd-347cef2d443c/<field>" read "anahtar://Duplicate Title/username"
check "read not found" 6 "No item matches" read "anahtar://General/Nope/password"
check "read missing totp" 6 "has no totp" read "anahtar://Github Test/totp"
check "read bad reference" 2 "Invalid reference" read "anahtar://Github Test/secret"
check "run masks the value" 0 "user=<concealed by anahtar>" \
    run --env U="anahtar://Github Test/username" -- /bin/sh -c 'echo "user=$U"; test "$U" = github-user'
check "run returns the child's exit code" 3 "" \
    run --env U="anahtar://Github Test/username" -- /bin/sh -c 'exit 3'
OUT="$("$BIN" read --via app "anahtar://Github Test/username" 2>&1)"; CODE=$?
[[ "$CODE" == 3 || "$CODE" == 4 ]] && pass "--via app skips the session (exit $CODE)" || fail "--via app (exit $CODE: $OUT)"

run_with_password testpass edit --vault "$VAULT" --title "Github Test" --set-username edited-user --notes ""
[[ "$CODE" == 0 ]] && pass "edit the vault file" || fail "edit (exit $CODE: $OUT)"
check "read after edit (reopened)" 0 "edited-user" read "anahtar://Github Test/username"
check "empty field is not found" 6 "has no notes" read "anahtar://Github Test/notes"

OLD_PID="$(session_pids)"
run_with_password testpass unlock --vault "$VAULT"
if [[ "$CODE" == 0 && "$OUT" == *"Ended the previous session."* && "$OUT" == *"(4h from now)"* ]] \
    && ! kill -0 "$OLD_PID" 2>/dev/null && [[ -e "$SOCK" ]]; then
    pass "unlock again replaces the session (default 4h)"
else
    fail "replace session (exit $CODE: $OUT)"
fi

check "lock" 0 "Session ended." lock
wait_gone && pass "lock removes socket and process" || fail "lock cleanup"
check "lock with no session" 0 "No session was running." lock
check "--via session without a session" 4 "anahtar unlock" read --via session "anahtar://Github Test/username"
OUT="$("$BIN" status 2>&1)"; CODE=$?
[[ "$CODE" == 3 || "$CODE" == 4 ]] && pass "status without session or app (exit $CODE)" || fail "status fallback (exit $CODE: $OUT)"

export ANAHTAR_SESSION_TTL_SECS_FOR_TESTS=2
run_with_password testpass unlock --vault "$VAULT"
unset ANAHTAR_SESSION_TTL_SECS_FOR_TESTS
[[ "$CODE" == 0 ]] && check "short session answers" 0 "edited-user" read "anahtar://Github Test/username" || fail "short unlock"
sleep 2.5
wait_gone && pass "session exits at expiry and removes socket" || fail "expiry"

run_with_password testpass unlock --vault "$VAULT"
kill -TERM "$(session_pids)" 2>/dev/null
wait_gone && pass "SIGTERM ends the session and removes socket" || fail "SIGTERM"

if [[ "$FAILED" == 0 ]]; then echo "All session checks passed."; else echo "Some session checks failed."; fi
exit "$FAILED"
