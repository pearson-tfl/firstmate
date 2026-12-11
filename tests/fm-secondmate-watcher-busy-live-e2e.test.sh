#!/usr/bin/env bash
# Real Claude hook-to-parent-watcher guard. Submits one condition-monitor prompt, so it
# is opt-in. The portable watcher suite covers other semantic-source verdicts;
# this guard refreshes only Claude's real UserPromptSubmit/Stop busy evidence.
# FM_SECONDMATE_WATCHER_LIVE=1 bash bin/fm-test-run.sh tests/fm-secondmate-watcher-busy-live-e2e.test.sh
# FM_SECONDMATE_WATCHER_LIVE_GRACE (default 300) scales the no-beat horizon.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
fm_live_gate opt-in FM_SECONDMATE_WATCHER_LIVE claude tmux python3

LAB=$(fm_test_tmproot fm-secondmate-watcher-live)
PARENT="$LAB/parent"
MATE="$LAB/mate"
SOCKET="fm-sm-watcher-$$"
REAL_TMUX=$(command -v tmux)
GRACE=${FM_SECONDMATE_WATCHER_LIVE_GRACE:-300}
case "$GRACE" in ''|*[!0-9]*) fail "live grace must be a positive integer" ;; esac
[ "$GRACE" -gt 0 ] || fail "live grace must be positive"
WATCH_PID=
cleanup() {
  "$REAL_TMUX" -L "$SOCKET" kill-server >/dev/null 2>&1 || true
  if [ -n "$WATCH_PID" ]; then
    kill "$WATCH_PID" 2>/dev/null || true
    wait "$WATCH_PID" 2>/dev/null || true
  fi
  fm_test_cleanup
}
trap cleanup EXIT
mkdir -p "$PARENT/state" "$PARENT/config" "$PARENT/data" "$MATE/state" "$LAB/shim"
printf 'livebeat\n' > "$MATE/.fm-secondmate-home"
printf 'Isolated hook test. Follow the explicit condition-monitor prompt.\n' > "$MATE/CLAUDE.md"
printf 'window=firstmate:fm-livebeat\nkind=secondmate\nharness=claude\nbackend=tmux\nhome=%s\n' \
  "$MATE" > "$PARENT/state/livebeat.meta"
printf '#!/usr/bin/env bash\nexec %q -L %q "$@"\n' "$REAL_TMUX" "$SOCKET" > "$LAB/shim/tmux"
chmod +x "$LAB/shim/tmux"
GEN=$(bash "$ROOT/bin/fm-busy-event.sh" arm "$PARENT/state" livebeat) || fail "busy arm failed"
python3 - "$ROOT" "$PARENT" "$GEN" "$LAB/settings.json" <<'PY' || exit 1
import json, pathlib, shlex, sys
root, parent, gen, settings = sys.argv[1:]
base = [root + '/bin/fm-busy-event.sh', 'apply', parent + '/state', 'livebeat']
hooks = {}
for event, state in [('UserPromptSubmit', 'busy'), ('Stop', 'idle'), ('SessionEnd', 'idle')]:
    command = shlex.join(base + [state, '--gen', gen, '--source', 'claude-hook', '--event', event])
    hooks[event] = [{'hooks': [{'type': 'command', 'command': command}]}]
pathlib.Path(settings).write_text(json.dumps({'hooks': hooks}))
PY
VERSION=$(claude --version) || fail "Claude version probe failed"
live_fail() {
  "$REAL_TMUX" -L "$SOCKET" capture-pane -p -t firstmate:fm-livebeat -S -30 2>/dev/null || true
  fail "$VERSION: $1"
}
printf '# real harness: %s\n' "$VERSION"
"$REAL_TMUX" -L "$SOCKET" new-session -d -s firstmate -n fm-livebeat -c "$MATE" \
  env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT claude -p --settings "$LAB/settings.json" --setting-sources '' \
  --dangerously-skip-permissions --tools Bash --allowedTools Bash --model claude-haiku-5-5 \
  "Live test: use one foreground Bash condition monitor: until test -f '$LAB/release'; do sleep 1; done . Set timeout to $(((GRACE + 120) * 1000)) ms and run_in_background=false. The external test creates that file after about $((GRACE + 5)) seconds. Do not create the file, do not use a background task or Monitor, and do not end your turn until the condition is met. Then reply DONE. Do nothing else." \
  || fail "$VERSION: real launch failed"
"$REAL_TMUX" -L "$SOCKET" set-window-option -t firstmate:fm-livebeat remain-on-exit on \
  || fail "$VERSION: could not retain live pane"
n=0
until grep -q 'state=busy source=claude-hook' "$PARENT/state/livebeat.busy-state" 2>/dev/null; do
  sleep 1; n=$((n + 1))
  [ "$n" -lt 60 ] || live_fail "real UserPromptSubmit never opened the busy contract"
done
touch "$PARENT/state/.secondmate-liveness-tick"
env PATH="$LAB/shim:$PATH" TMUX='' FM_BACKEND=tmux FM_HOME="$PARENT" FM_ROOT_OVERRIDE="$ROOT" \
  FM_STATE_OVERRIDE="$PARENT/state" FM_SECONDMATE_LIVENESS_SECS=999999 \
  FM_POLL=1 FM_POLL_IDLE_MAX=1 FM_WATCHER_STALE_GRACE="$GRACE" FM_SIGNAL_GRACE=0 \
  FM_BUSY_TURN_MAX_SECS="$((GRACE + 180))" \
  FM_STALE_SECS=999999 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
  bash "$ROOT/bin/fm-watch.sh" > "$LAB/watch.out" 2> "$LAB/watch.err" &
WATCH_PID=$!
START=$(date +%s)
while [ "$(( $(date +%s) - START ))" -lt "$((GRACE + 5))" ]; do
  kill -0 "$WATCH_PID" 2>/dev/null || fail "$VERSION: watcher exited during the real busy turn: $(cat "$LAB/watch.out" "$LAB/watch.err")"
  grep -q 'state=busy source=claude-hook' "$PARENT/state/livebeat.busy-state" \
    || live_fail "real turn ended before the missing-beat horizon"
  sleep 1
done
[ ! -s "$PARENT/state/.wake-queue" ] || fail "$VERSION: busy turn queued an alarm"
[ ! -e "$MATE/state/.last-watcher-beat" ] || fail "parent manufactured a child beat"
# Read the same public semantic classifier as the parent, after the horizon.
# shellcheck source=bin/fm-backend.sh
. "$ROOT/bin/fm-backend.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$ROOT/bin/fm-busy-lib.sh"
VERDICT=$(fm_busy_classify_meta "$PARENT/state/livebeat.meta" livebeat "$PARENT/state")
[ "$VERDICT" = 'busy claude-hook' ] || live_fail "past-horizon classifier read $VERDICT"
printf '# after %ss: busy-lib=%s, queued checks=0, child beacon=absent\n' "$((GRACE + 5))" "$VERDICT"
pass "$VERSION: $((GRACE + 5))s real busy turn without a watcher beat raises no alarm (grace=${GRACE}s)"
touch "$LAB/release" || fail "could not release the foreground monitor"
n=0
until grep -q 'state=idle source=claude-hook' "$PARENT/state/livebeat.busy-state"; do
  sleep 1; n=$((n + 1))
  [ "$n" -lt 120 ] || fail "$VERSION: real Stop never closed the busy contract"
done
n=0
while kill -0 "$WATCH_PID" 2>/dev/null; do
  sleep 1; n=$((n + 1))
  [ "$n" -lt 30 ] || fail "$VERSION: idle without a watcher remained invisible"
done
wait "$WATCH_PID" || fail "$VERSION: parent watcher failed: $(cat "$LAB/watch.err")"
WATCH_PID=
grep -F 'check: secondmate watcher unhealthy: mate=livebeat' "$LAB/watch.out" \
  || fail "$VERSION: no idle-no-watcher alarm"
[ "$(awk -F '\t' '$3 == "check" && $4 == "secondmate-watcher-livebeat" { n++ } END { print n+0 }' "$PARENT/state/.wake-queue")" -eq 1 ] \
  || fail "$VERSION: idle alarm was not one durable check"
[ ! -e "$MATE/state/.last-watcher-beat" ] || fail "parent manufactured a child beat"
pass "$VERSION: real idle with no watcher raises one durable alarm"
