#!/usr/bin/env bash
# Exact-handle kernel attribution and the owner resume API. Real processes,
# synthetic Orca listing; no live endpoint is sent input or modified.
set -u
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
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
check() { python3 "$ROOT/bin/fm-orca-agent-check.py" "$@"; }
out=$(check term-exact claude "$session"); rc=$?
expect_code 0 "$rc" "exact handle/session must be live: $out"
[ "$out" = alive ] || fail "live process: $out"
out=$(check term-other claude "$session"); rc=$?
expect_code 1 "$rc" "another pane cannot carry the agent: $out"
[ "$out" = empty ] || fail "other pane: $out"
out=$(check term-exact claude other-session); rc=$?
expect_code 2 "$rc" "a different session must refuse adoption: $out"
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
