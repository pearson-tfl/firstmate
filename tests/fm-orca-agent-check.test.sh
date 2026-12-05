#!/usr/bin/env bash
# Exact-handle kernel attribution and the owner resume API. Real processes,
# synthetic Orca listing; no live endpoint is sent input or modified.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
check() { python3 "$ROOT/bin/fm-orca-agent-check.py" "$@"; }
if [ "${1:-}" = --shell-proof ]; then
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 0 "$rc" "real idle login shell: $out"
  [ "$out" = shell ] || fail 'expected kernel shell verdict'
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" /dev/not-this-tty "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 2 "$rc" 'probe tty must match the kernel tty'
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" /); rc=$?
  expect_code 2 "$rc" 'probe shell must inhabit the recorded workspace'
  # Expand the inner PTY fixture's PID/tty/cwd, not the outer shell's.
  # shellcheck disable=SC2016
  FM_TEST_SHELL_CWD="$FM_TEST_SHELL_CWD" python3 "$ROOT/tests/orca-shell-fixture.py" term-other \
    bash -c 'python3 "$1/bin/fm-orca-agent-check.py" term-other shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD"' _ "$ROOT" > /dev/null
  expect_code 0 $? 'an unrelated terminal session in the same workspace must not block shell proof'
  python3 "$ROOT/tests/orca-shell-fixture.py" --send-command 'sleep 120 &' || fail 'start background child'
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 2 "$rc" 'background child must refuse despite shell retaining foreground'
  pass 'real PTY login shell accepts idle history and ignores separate terminal sessions; wrong tty/cwd and background children refuse'
  exit 0
fi
if [ "${1:-}" = --foreground-proof ]; then
  python3 "$ROOT/tests/orca-shell-fixture.py" --send-foreground 'sleep 120' || fail 'start foreground child'
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 2 "$rc" 'a foreground program must not count as an idle shell'
  pass 'foreground child refuses kernel adoption'
  exit 0
fi
if [ "${1:-}" = --restore-proof ]; then
  mkdir -p "$FM_TEST_SHELL_CWD/fakebin"
  export RESTORE_TEST_DIR="$FM_TEST_SHELL_CWD" RESTORE_TEST_ROOT="$ROOT"
  cat > "$FM_TEST_SHELL_CWD/fakebin/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RESTORE_TEST_DIR/calls"
case "$1 $2" in
  'terminal list') printf '{"ok":true,"result":{"terminals":[{"handle":"term-shell","worktreeId":"wt-shell","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}]}}\n' "$RESTORE_TEST_DIR" ;;
  'terminal show') printf '{"ok":true,"result":{"terminal":{"handle":"term-shell","worktreeId":"wt-shell","tabId":"tab","leafId":"leaf"}}}\n' ;;
  'agent list') printf '{"ok":true,"result":{"agents":[]}}\n' ;;
  'terminal send')
    [ "$RESTORE_TEST_MODE" = missing ] || python3 "$RESTORE_TEST_ROOT/tests/orca-shell-fixture.py" --send-probe "$6" || exit 1
    printf '{"ok":true}\n' ;;
  'terminal read') python3 -c '
import json, os
from pathlib import Path
p = Path(os.environ["FM_TEST_SHELL_CAPTURE"])
mode = os.environ["RESTORE_TEST_MODE"]
rows = ["Old trust refusal"] + ["zsh: command not found: FIRSTMATE_INBOX"] * 4
if p.exists():
    proof = p.read_text().strip()
    if mode == "wrong-tty": proof = proof.rsplit(":", 1)[0] + ":/dev/wrong-tty"
    if mode == "duplicate-nonce": rows += [proof]
    rows += [proof]
rows += [{"composer": "❯ waiting", "program": "sleep 120"}.get(mode, "➜  restored git:(task)")]
print(json.dumps({"ok":True,"result":{"terminal":{"source":"screen","tail":rows}}}))
' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FM_TEST_SHELL_CWD/fakebin/orca-ide"
  export PATH="$FM_TEST_SHELL_CWD/fakebin:$PATH"
  for mode in history wrong-tty missing duplicate-nonce composer program; do
    export RESTORE_TEST_MODE=$mode
    rm -f "$FM_TEST_SHELL_CAPTURE" "$FM_TEST_SHELL_CWD/calls"
    out=$(bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_restore_shell term-shell wt-shell "$2" claude' _ "$ROOT" "$FM_TEST_SHELL_CWD" 2>&1); rc=$?
    if [ "$mode" = history ]; then
      expect_code 0 "$rc" "restored historical screen must adopt: $out"
    else
      expect_code 1 "$rc" "$mode must refuse: $out"
    fi
    case "$mode" in
      composer|program) if grep -q 'terminal send' "$FM_TEST_SHELL_CWD/calls"; then fail "$mode must not receive even a probe"; fi ;;
    esac
    if grep -Eq 'terminal (create|close)' "$FM_TEST_SHELL_CWD/calls"; then fail 'proof must not replace terminals'; fi
  done
  pass 'exact-handle nonce accepts historical prompt, refuses missing/duplicate nonce and wrong tty; no input to composer/program'
  exit 0
fi
T=$(fm_test_tmproot fm-orca-agent-check)
mkdir -p "$T"
pid=
trap '[ -z "$pid" ] || { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; }; fm_test_cleanup' EXIT
cat > "$T/agent.c" <<'C'
#include <unistd.h>
int main(void) { sleep(120); return 0; }
C
cc "$T/agent.c" -o "$T/claude" || fail 'compile process fixture'
session=11111111-1111-4111-8111-111111111111
ORCA_TERMINAL_HANDLE=term-exact "$T/claude" --resume "$session" &
pid=$!
sleep 0.1
out=$(check term-exact claude "$session"); rc=$?
expect_code 0 "$rc" "exact handle/session must be live: $out"
[ "$out" = alive ] || fail "live process: $out"
out=$(check term-other claude "$session"); rc=$?
expect_code 1 "$rc" "another pane cannot carry the agent: $out"
[ "$out" = empty ] || fail "other pane: $out"
out=$(check term-exact claude other-session); rc=$?
expect_code 2 "$rc" "a different session must refuse adoption: $out"
# A backend move asks where the session runs at all, on any endpoint or none.
mkdir -p "$T/seat-home"
out=$(check session-census claude "$session" "$T/seat-home"); rc=$?
expect_code 0 "$rc" "census must find the live session: $out"
[ "$out" = "$pid" ] || fail "census must print exactly the live session's pid, got '$out'"
out=$(check session-census claude 22222222-2222-4222-8222-222222222222 "$T/seat-home"); rc=$?
expect_code 0 "$rc" "census of an absent session must succeed empty: $out"
[ -z "$out" ] || fail "census of an absent session must print nothing, got '$out'"
out=$(check session-census pi "$session" "$T/seat-home" 2>&1); rc=$?
expect_code 2 "$rc" "census must refuse a harness whose processes it cannot attribute: $out"
# A bare `claude --resume` (Orca's own reopen) names no session, so working in
# the seat home it could be running this one; elsewhere it cannot.
( cd "$T/seat-home" && exec "$T/claude" --resume ) &
bare=$!
sleep 0.2
out=$(check session-census claude 22222222-2222-4222-8222-222222222222 "$T/seat-home" 2>&1); rc=$?
expect_code 2 "$rc" "an unidentified claude in the seat home must refuse the census: $out"
assert_contains "$out" "$bare" 'the refusal must name the unidentified process'
out=$(check session-census claude 22222222-2222-4222-8222-222222222222 "$T"); rc=$?
expect_code 0 "$rc" "an unidentified claude outside the seat home cannot hold its session: $out"
kill "$bare"; wait "$bare" 2>/dev/null
# Claude also resumes by conversation NAME, which could select this session.
( cd "$T/seat-home" && exec "$T/claude" --resume seat-conversation ) &
bare=$!
sleep 0.2
out=$(check session-census claude 22222222-2222-4222-8222-222222222222 "$T/seat-home" 2>&1); rc=$?
expect_code 2 "$rc" "a claude resuming by name in the seat home must refuse the census: $out"
kill "$bare"; wait "$bare" 2>/dev/null
# The recorded pane can still be listed (an idle shell left behind) while the
# recorded session runs in another pane of the same workspace. The live session
# wins, so no restore resumes a second copy into the recorded shell.
row() { printf '{"handle":"%s","worktreeId":"wt","worktreePath":"/ws","executionHostId":"local","connected":true,"orphaned":false}' "$1"; }
listing="{\"ok\":true,\"result\":{\"terminals\":[$(row term-stale),$(row term-exact)]}}"
out=$(printf '%s' "$listing" | check restore-pick wt /ws term-stale claude "$session"); rc=$?
expect_code 0 "$rc" "the pane running the recorded session must be picked: $out"
[ "$out" = $'term-exact\tfalse' ] || fail "a listed recorded shell must not outrank the live session: $out"
out=$(printf '%s' "$listing" | check restore-pick wt /ws term-stale claude other-session 2>&1); rc=$?
expect_code 1 "$rc" "an unverified agent in the workspace must refuse rather than fall back: $out"
assert_contains "$out" 'term-exact' 'the refusal must name the unverified pane'
listing="{\"ok\":true,\"result\":{\"terminals\":[$(row term-stale),$(row term-idle)]}}"
out=$(printf '%s' "$listing" | check restore-pick wt /ws term-stale claude "$session"); rc=$?
expect_code 0 "$rc" "with the session proven absent the recorded pane stays the target: $out"
[ "$out" = $'term-stale\tfalse' ] || fail "recorded pane expected without a live session: $out"
# Orca may list the recorded workspace under a second name: a symlink, or a
# bind mount such as /Users/<user> over /home/<user>. Placement compares the
# folder, not its spelling; a different folder still refuses.
ln -s "$T/seat-home" "$T/seat-link"
named() { printf '{"ok":true,"result":{"terminals":[{"handle":"term-stale","worktreeId":"wt","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}]}}' "$1"; }
out=$(named "$T/seat-link" | check restore-pick wt "$T/seat-home" term-stale); rc=$?
expect_code 0 "$rc" "a symlinked workspace name must place the recorded pane: $out"
[ "$out" = $'term-stale\tfalse' ] || fail "symlinked workspace name: $out"
out=$(named "$T/seat-bind" | fm_test_bind_alias_python "$T/seat-home" "$T/seat-bind" "$ROOT/bin/fm-orca-agent-check.py" restore-pick wt "$T/seat-home" term-stale); rc=$?
expect_code 0 "$rc" "a bind-mounted workspace name must place the recorded pane: $out"
[ "$out" = $'term-stale\tfalse' ] || fail "bind-mounted workspace name: $out"
out=$(named "$T" | check restore-pick wt "$T/seat-home" term-stale 2>&1); rc=$?
expect_code 1 "$rc" "a different workspace folder must refuse: $out"
# Drive the owner API, not an internal rebind helper: a stale address adopts
# the live restored pane without exit, input, or creating another terminal.
mkdir -p "$T/home/state" "$T/home/config" "$T/fakebin"
cat > "$T/home/state/seat.meta" <<EOF
window=fm-seat
endpoint_task_id=seat
backend=orca
terminal=term-stale
orca_worktree_id=wt::$T
worktree=$T
project=$T
kind=ship
harness=claude
mode=direct-main
yolo=on
model=default
effort=default
agent_session_id=$session
EOF
cat > "$T/fakebin/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RESTORE_TEST_DIR/calls"
[ "$1 $2" = 'terminal list' ] || exit 1
printf '{"ok":true,"result":{"terminals":[{"handle":"term-exact","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}]}}\n' "$RESTORE_TEST_DIR" "$RESTORE_TEST_DIR"
SH
chmod +x "$T/fakebin/orca-ide"
out=$(RESTORE_TEST_DIR="$T" FM_HOME="$T/home" PATH="$T/fakebin:$PATH" bash "$ROOT/bin/fm-control.sh" seat resume 2>&1); rc=$?
expect_code 0 "$rc" "owner resume should adopt the restored live process: $out"
assert_contains "$out" 'already-resumed seat' 'live restore is idempotent'
assert_grep 'terminal=term-exact' "$T/home/state/seat.meta" 'owner rebinds stale handle'
if grep -Eq 'send|create|close' "$T/calls"; then fail 'adopting a live session must not send input or open another terminal'; fi
kill "$pid" || fail 'stop fixture'
wait "$pid" 2>/dev/null || true
pid=
out=$(check term-exact claude "$session"); rc=$?
expect_code 1 "$rc" "a dead process must not count: $out"
pass 'kernel liveness requires a live process on the exact handle/session; owner resume rebinds without starting a copy'
python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --shell-proof || fail 'real PTY shell proof'
FM_TEST_SHELL=/bin/bash python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --shell-proof || fail 'real bash login shell proof'
python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --foreground-proof || fail 'foreground refusal proof'
python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --restore-proof || fail 'exact-handle nonce proof'
