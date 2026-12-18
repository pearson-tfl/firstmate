#!/usr/bin/env bash
# tests/fm-task-inbox-busy-live-e2e.test.sh - real-harness live guard for the
# steering-inbox busy-working-record ladder (live-harness-optin family).
#
# Opt-in (FM_TASK_INBOX_BUSY_LIVE=1): spends short model turns inside its own
# disposable scratch directory, scratch git repo, scratch home, and isolated
# tmux server (-L socket; never uses $TMUX or $ROOT as a harness cwd). When
# FM_TASK_INBOX_BUSY_LIVE_ORCA_WORKTREE is explicitly set, also verifies real
# scratch Orca terminals running inside that same scratch workspace and closes
# every scratch terminal handle in trap cleanup.
#
# Scope: explicitly covers Claude (claude-hook on isolated tmux and opt-in Orca,
# exercising the full watcher + busy-hook + inbox loop) and Codex (codex exec,
# exercising real kernel-read detection), the two harnesses with a live prompt
# driver in this guard. Refuses an unsupported explicit harness name rather than
# silently skipping it, fails naming <harness> <version>, and refuses a vacuous
# pass.
#
# Uncovered harnesses (explicitly out of scope for this live guard):
#   - pi: no configured LLM provider in this host environment
#   - omp, opencode, agy, grok: no configured live non-interactive prompt driver
#     in this guard
#   - kiro: not installed on this host
# The read-record detector itself (kernel atime > mtime gated by .delivery-index)
# is harness-independent; tests/fm-task-inbox.test.sh pins the portable contract
# across hooked and non-hooked harnesses (including grok's rendered busy footer)
# and native backend probes (orca, herdr, tern, t3code, rex).
#
# Refresh:
#   FM_TASK_INBOX_BUSY_LIVE=1 bash bin/fm-test-run.sh tests/fm-task-inbox-busy-live-e2e.test.sh
#   FM_TASK_INBOX_BUSY_LIVE=1 FM_TASK_INBOX_BUSY_LIVE_ORCA_WORKTREE="path:<wt>" \
#     bash bin/fm-test-run.sh tests/fm-task-inbox-busy-live-e2e.test.sh
# docs/verification/runtime-backends.md "Busy inbox escalation" records the run.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
fm_live_gate opt-in FM_TASK_INBOX_BUSY_LIVE tmux python3

# shellcheck source=bin/fm-task-inbox-lib.sh
. "$ROOT/bin/fm-task-inbox-lib.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$ROOT/bin/fm-busy-lib.sh"

REAL_TMUX=$(command -v tmux)
LAB=$(fm_test_tmproot fm-task-inbox-busy-live)
WORKSPACE="$LAB/workspace"
HOME_DIR="$LAB/home"
STATE="$HOME_DIR/state"
SHIM="$LAB/shim"
SOCKET="fm-inbox-busy-live-$$-$RANDOM"
mkdir -p "$WORKSPACE" "$STATE" "$HOME_DIR/config" "$HOME_DIR/data" "$SHIM"
git init -q "$WORKSPACE" || fail "cannot initialize scratch git repo in $WORKSPACE"
printf '#!/usr/bin/env bash\nexec %q -L %q "$@"\n' "$REAL_TMUX" "$SOCKET" > "$SHIM/tmux"
chmod +x "$SHIM/tmux"

ORCA_BIN=''
ORCA_VER=''
ORCA_HANDLES=()
cleanup() {
  local rc=$? h
  trap - EXIT
  touch "$LAB"/go-* "$LAB"/release-* 2>/dev/null || true
  "$REAL_TMUX" -L "$SOCKET" kill-server >/dev/null 2>&1 || true
  if [ -n "$ORCA_BIN" ]; then
    for h in "${ORCA_HANDLES[@]+"${ORCA_HANDLES[@]}"}"; do
      [ -n "$h" ] || continue
      "$ORCA_BIN" terminal close --terminal "$h" --tab --json >/dev/null 2>&1 || true
    done
  fi
  sleep 1
  fm_test_cleanup
  exit "$rc"
}
trap cleanup EXIT

write_claude_settings() {  # <task-id> <gen> <out-json>
  python3 - "$ROOT" "$STATE" "$1" "$2" "$3" <<'PY'
import json, pathlib, shlex, sys
root, state_dir, task_id, gen, out_path = sys.argv[1:]
base = [root + '/bin/fm-busy-event.sh', 'apply', state_dir, task_id]
hooks = {}
for ev, st, ename in [
    ('UserPromptSubmit', 'busy', 'user-prompt-submit'),
    ('Stop', 'idle', 'stop'),
    ('StopFailure', 'idle', 'stop-failure'),
    ('SessionEnd', 'idle', 'session-end'),
]:
    cmd = shlex.join(base + [st, '--gen', gen, '--source', 'claude-hook', '--event', ename]) + ' 2>/dev/null || true'
    hooks[ev] = [{'hooks': [{'type': 'command', 'command': cmd}]}]
pathlib.Path(out_path).write_text(json.dumps({'hooks': hooks}))
PY
}

run_watch_check() {  # <window> <task>
  PATH="$SHIM:$PATH" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$STATE" \
    FM_TASK_INBOX_GRACE_SECS=2 FM_TASK_INBOX_BUSY_MAX=2 FM_BUSY_TURN_MAX_SECS=3600 \
    bash -c '. "$1" && inbox_steer_check "$2" "$3"' _ "$ROOT/bin/fm-watch.sh" "$1" "$2" \
    > "$LAB/watch-$2.out" 2>&1
}

wait_for_busy_event() {  # <task> <want-state> <source> <timeout-secs>
  local task=$1 want=$2 src=$3 limit=$4 i=0
  while [ "$i" -lt "$limit" ]; do
    if grep -q "state=$want source=$src" "$STATE/$task.busy-state" 2>/dev/null; then
      return 0
    fi
    sleep 1
    i=$((i + 1))
  done
  return 1
}

wait_for_file() {  # <path> <timeout-secs>
  local path=$1 limit=$2 i=0
  while [ "$i" -lt "$limit" ]; do
    [ -s "$path" ] && return 0
    sleep 1
    i=$((i + 1))
  done
  return 1
}

create_orca_term() {  # <worktree-selector> <title> <cmd> -> prints handle
  local wt=$1 title=$2 cmd=$3 json handle
  json=$("$ORCA_BIN" terminal create --worktree "$wt" --title "$title" --command "$cmd" --json) || return 1
  handle=$(printf '%s' "$json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
r = d.get("result") or {}
print((r.get("terminal") or {}).get("handle") or r.get("handle") or "")
')
  [ -n "$handle" ] || return 1
  printf '%s' "$handle"
}

run_claude_backend_cases() {  # <backend: tmux|orca> <version> [orca-worktree-selector]
  local backend=$1 ver=$2 orca_wt=${3:-}
  local label="claude $ver ($backend)"
  local t1="cl-${backend}-1" t2="cl-${backend}-2" t3="cl-${backend}-3"
  local gen1 gen2 gen3 s1 s2 s3 rec1 rec2 rec2_expect rec3 p1 p2 p3 w1 w2 w3 cmd1 cmd2 cmd3
  local go2="$LAB/go-${t2}" rel1="$LAB/release-${t1}" rel2="$LAB/release-${t2}" rel3="$LAB/release-${t3}"
  local out1="$LAB/read-${t1}.out" out2="$LAB/read-${t2}.out"

  # Case 1: Post-write read without doorbell -> busy across 2 due polls -> handled.
  gen1=$(bash "$ROOT/bin/fm-busy-event.sh" arm "$STATE" "$t1") || fail "$label: arm $t1 failed"
  bash "$ROOT/bin/fm-busy-event.sh" apply "$STATE" "$t1" idle --gen "$gen1" --source claude-hook --event stop \
    || fail "$label: seed idle $t1 failed"
  s1="$STATE/$t1.claude-settings.json"
  write_claude_settings "$t1" "$gen1" "$s1"
  rec1=$(FM_STATE_OVERRIDE="$STATE" fm_task_inbox_write "$STATE" "$t1" "Live case 1: read, wait on release, then mv to handled/.") \
    || fail "$label: write rec1 failed"
  sleep 2
  p1="Live test: in ONE Bash call with run_in_background=false, run these three steps in order: (1) cat '$rec1' > '$out1', (2) until test -f '$rel1'; do sleep 1; done, (3) mv '$rec1' '$STATE/$t1.inbox/handled/'. Do not create '$rel1' yourself. Reply DONE."
  printf -v cmd1 'cd %q && env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT claude -p --settings %q --setting-sources %q --dangerously-skip-permissions --tools Bash --allowedTools Bash --model claude-haiku-5-5 %q' \
    "$WORKSPACE" "$s1" '' "$p1"
  if [ "$backend" = orca ]; then
    w1=$(create_orca_term "$orca_wt" "fm-inbox-live-$t1-$$" "$cmd1") || fail "$label: Orca terminal create failed for case 1"
    ORCA_HANDLES+=("$w1")
    fm_write_meta "$STATE/$t1.meta" "backend=orca" "window=$w1" "kind=secondmate" "harness=claude"
  else
    w1="live:fm-$t1"
    "$REAL_TMUX" -L "$SOCKET" new-session -d -s live -n "fm-$t1" -c "$WORKSPACE" "$cmd1" \
      || fail "$label: tmux launch failed for case 1"
    "$REAL_TMUX" -L "$SOCKET" set-window-option -t "$w1" remain-on-exit on >/dev/null 2>&1 || true
    fm_write_meta "$STATE/$t1.meta" "backend=tmux" "window=$w1" "kind=secondmate" "harness=claude"
  fi
  wait_for_busy_event "$t1" busy claude-hook 60 || fail "$label: Case 1 UserPromptSubmit never fired"
  wait_for_file "$out1" 45 || fail "$label: Case 1 never read rec1 within 45s"
  grep -qF "Live case 1:" "$out1" || fail "$label: Case 1 read output missing record body"
  [ -f "$rec1" ] || fail "$label: Case 1 rec1 moved before release"
  sleep 3
  [ "$(PATH="$SHIM:$PATH" fm_busy_classify_meta "$STATE/$t1.meta" "$t1" "$STATE")" = "busy claude-hook" ] \
    || fail "$label: Case 1 expected busy claude-hook"
  run_watch_check "$w1" "$t1"
  run_watch_check "$w1" "$t1"
  [ ! -s "$STATE/.wake-queue" ] || fail "$label: Case 1 raised false wake: $(cat "$STATE/.wake-queue")"
  [ ! -e "$STATE/$t1.inbox/.busy-state" ] || fail "$label: Case 1 accumulated .busy-state"
  touch "$rel1"
  wait_for_busy_event "$t1" idle claude-hook 60 || fail "$label: Case 1 Stop never fired"
  [ -f "$STATE/$t1.inbox/handled/001.msg" ] || fail "$label: Case 1 did not move 001.msg to handled/"
  run_watch_check "$w1" "$t1"
  [ ! -s "$STATE/.wake-queue" ] || fail "$label: Case 1 raised wake after handled"
  pass "$label: post-write read without doorbell stays busy across 2 due polls with 0 wakes, then handles record"

  # Case 2: Mid-turn read during already-running turn -> busy across 2 due polls -> handled.
  gen2=$(bash "$ROOT/bin/fm-busy-event.sh" arm "$STATE" "$t2") || fail "$label: arm $t2 failed"
  s2="$STATE/$t2.claude-settings.json"
  write_claude_settings "$t2" "$gen2" "$s2"
  mkdir -p "$STATE/$t2.inbox/handled"
  rec2_expect="$STATE/$t2.inbox/001.msg"
  p2="Live test: in ONE Bash call with run_in_background=false, run these four steps in order: (1) until test -f '$go2'; do sleep 1; done, (2) cat '$rec2_expect' > '$out2', (3) until test -f '$rel2'; do sleep 1; done, (4) mv '$rec2_expect' '$STATE/$t2.inbox/handled/'. Do not create '$go2' or '$rel2' yourself. Reply DONE."
  printf -v cmd2 'cd %q && env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT claude -p --settings %q --setting-sources %q --dangerously-skip-permissions --tools Bash --allowedTools Bash --model claude-haiku-5-5 %q' \
    "$WORKSPACE" "$s2" '' "$p2"
  if [ "$backend" = orca ]; then
    w2=$(create_orca_term "$orca_wt" "fm-inbox-live-$t2-$$" "$cmd2") || fail "$label: Orca terminal create failed for case 2"
    ORCA_HANDLES+=("$w2")
    fm_write_meta "$STATE/$t2.meta" "backend=orca" "window=$w2" "kind=secondmate" "harness=claude"
  else
    w2="live:fm-$t2"
    "$REAL_TMUX" -L "$SOCKET" new-window -t live -n "fm-$t2" -c "$WORKSPACE" "$cmd2" \
      || fail "$label: tmux launch failed for case 2"
    "$REAL_TMUX" -L "$SOCKET" set-window-option -t "$w2" remain-on-exit on >/dev/null 2>&1 || true
    fm_write_meta "$STATE/$t2.meta" "backend=tmux" "window=$w2" "kind=secondmate" "harness=claude"
  fi
  wait_for_busy_event "$t2" busy claude-hook 60 || fail "$label: Case 2 UserPromptSubmit never fired"
  sleep 2
  rec2=$(FM_STATE_OVERRIDE="$STATE" fm_task_inbox_write "$STATE" "$t2" "Live case 2: mid-turn read without doorbell.") \
    || fail "$label: write rec2 failed"
  [ "$rec2" = "$rec2_expect" ] || fail "$label: unexpected rec2 path $rec2"
  touch "$go2"
  wait_for_file "$out2" 45 || fail "$label: Case 2 never read rec2 mid-turn"
  grep -qF "Live case 2:" "$out2" || fail "$label: Case 2 read output missing record body"
  [ -f "$rec2" ] || fail "$label: Case 2 rec2 moved before release"
  sleep 3
  [ "$(PATH="$SHIM:$PATH" fm_busy_classify_meta "$STATE/$t2.meta" "$t2" "$STATE")" = "busy claude-hook" ] \
    || fail "$label: Case 2 expected busy claude-hook"
  run_watch_check "$w2" "$t2"
  run_watch_check "$w2" "$t2"
  [ ! -s "$STATE/.wake-queue" ] || fail "$label: Case 2 mid-turn read raised false wake: $(cat "$STATE/.wake-queue")"
  [ ! -e "$STATE/$t2.inbox/.busy-state" ] || fail "$label: Case 2 accumulated .busy-state"
  touch "$rel2"
  wait_for_busy_event "$t2" idle claude-hook 60 || fail "$label: Case 2 Stop never fired"
  [ -f "$STATE/$t2.inbox/handled/001.msg" ] || fail "$label: Case 2 did not move 001.msg to handled/"
  run_watch_check "$w2" "$t2"
  [ ! -s "$STATE/.wake-queue" ] || fail "$label: Case 2 raised wake after handled"
  pass "$label: mid-turn read during already-running turn stays busy across 2 due polls with 0 wakes, then handles record"

  # Case 3 (control): Post-write unrelated busy turn leaving 001.msg unread -> raises stuck-busy.
  gen3=$(bash "$ROOT/bin/fm-busy-event.sh" arm "$STATE" "$t3") || fail "$label: arm $t3 failed"
  s3="$STATE/$t3.claude-settings.json"
  write_claude_settings "$t3" "$gen3" "$s3"
  rec3=$(FM_STATE_OVERRIDE="$STATE" fm_task_inbox_write "$STATE" "$t3" "Live case 3: unread while seat runs unrelated post-write turn.") \
    || fail "$label: write rec3 failed"
  sleep 2
  p3="Live test: in ONE Bash call with run_in_background=false, run: until test -f '$rel3'; do sleep 1; done . Do not create '$rel3' and do not inspect any inbox files. Reply SLEPT."
  printf -v cmd3 'cd %q && env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT claude -p --settings %q --setting-sources %q --dangerously-skip-permissions --tools Bash --allowedTools Bash --model claude-haiku-5-5 %q' \
    "$WORKSPACE" "$s3" '' "$p3"
  if [ "$backend" = orca ]; then
    w3=$(create_orca_term "$orca_wt" "fm-inbox-live-$t3-$$" "$cmd3") || fail "$label: Orca terminal create failed for case 3"
    ORCA_HANDLES+=("$w3")
    fm_write_meta "$STATE/$t3.meta" "backend=orca" "window=$w3" "kind=secondmate" "harness=claude"
  else
    w3="live:fm-$t3"
    "$REAL_TMUX" -L "$SOCKET" new-window -t live -n "fm-$t3" -c "$WORKSPACE" "$cmd3" \
      || fail "$label: tmux launch failed for case 3"
    "$REAL_TMUX" -L "$SOCKET" set-window-option -t "$w3" remain-on-exit on >/dev/null 2>&1 || true
    fm_write_meta "$STATE/$t3.meta" "backend=tmux" "window=$w3" "kind=secondmate" "harness=claude"
  fi
  wait_for_busy_event "$t3" busy claude-hook 60 || fail "$label: Case 3 UserPromptSubmit never fired"
  sleep 3
  [ "$(PATH="$SHIM:$PATH" fm_busy_classify_meta "$STATE/$t3.meta" "$t3" "$STATE")" = "busy claude-hook" ] \
    || fail "$label: Case 3 expected busy claude-hook"
  : > "$STATE/.wake-queue"
  run_watch_check "$w3" "$t3"
  [ ! -s "$STATE/.wake-queue" ] || fail "$label: Case 3 escalated on 1st busy poll"
  run_watch_check "$w3" "$t3"
  grep -q 'stuck-busy after 2 consecutive busy-deferred due doorbells' "$STATE/.wake-queue" \
    || fail "$label: Case 3 did not raise stuck-busy after 2 due polls: $(cat "$STATE/.wake-queue" 2>/dev/null)"
  grep -qF "$rec3" "$STATE/.wake-queue" || fail "$label: Case 3 wake did not name $rec3"
  [ -f "$rec3" ] || fail "$label: Case 3 lost $rec3"
  : > "$STATE/.wake-queue"
  touch "$rel3"
  wait_for_busy_event "$t3" idle claude-hook 60 || true
  pass "$label: unrelated post-write busy turn leaving 001.msg unread raises stuck-busy after 2 due polls"
}

run_codex_live_cases() {  # <version>
  local ver=$1 label="codex $1"
  local t1="cx-read" t2="cx-unread" rec1 rec2 cx_home="$LAB/codex-home"
  local out1="$LAB/read-$t1.out"

  mkdir -p "$cx_home"
  for f in auth.json config.toml; do
    [ ! -f "${CODEX_HOME:-$HOME/.codex}/$f" ] || cp "${CODEX_HOME:-$HOME/.codex}/$f" "$cx_home/$f"
  done
  printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$WORKSPACE" >> "$cx_home/config.toml"

  # Case 1: Real Codex turn reads 001.msg -> kernel atime > mtime detected by fm_task_inbox_record_was_read.
  rec1=$(FM_STATE_OVERRIDE="$STATE" fm_task_inbox_write "$STATE" "$t1" "Codex live case 1: read record.") \
    || fail "$label: write rec1 failed"
  ! FM_STATE_OVERRIDE="$STATE" fm_task_inbox_record_was_read "$rec1" >/dev/null \
    || fail "$label: Case 1 newly written record falsely classified as read"
  (
    cd "$WORKSPACE" && env CODEX_HOME="$cx_home" codex exec --skip-git-repo-check \
      -c 'sandbox_mode="danger-full-access"' -c model_reasoning_effort=low \
      "Run ONE shell command: cat '$rec1' > '$out1'. Do not move or modify '$rec1'. Reply DONE." \
      > "$LAB/codex-case1.out" 2>&1
  ) || fail "$label: Case 1 codex exec failed"
  if [ ! -s "$out1" ] || ! grep -qF "Codex live case 1:" "$out1"; then
    fail "$label: Case 1 Codex did not read rec1"
  fi
  FM_STATE_OVERRIDE="$STATE" fm_task_inbox_record_was_read "$rec1" >/dev/null \
    || fail "$label: Case 1 real Codex read did not satisfy fm_task_inbox_record_was_read"
  pass "$label: real Codex read advances kernel atime and satisfies fm_task_inbox_record_was_read"

  # Case 2 (control): Real Codex turn that does not touch 001.msg leaves fm_task_inbox_record_was_read failing closed.
  rec2=$(FM_STATE_OVERRIDE="$STATE" fm_task_inbox_write "$STATE" "$t2" "Codex live case 2: unread control.") \
    || fail "$label: write rec2 failed"
  (
    cd "$WORKSPACE" && env CODEX_HOME="$cx_home" codex exec --skip-git-repo-check \
      -c 'sandbox_mode="danger-full-access"' -c model_reasoning_effort=low \
      "Run ONE shell command: printf 'UNRELATED\n' > '$LAB/codex-case2.mark'. Do not inspect any inbox files. Reply OK." \
      > "$LAB/codex-case2.out" 2>&1
  ) || fail "$label: Case 2 codex exec failed"
  [ -s "$LAB/codex-case2.mark" ] || fail "$label: Case 2 Codex did not execute unrelated command"
  ! FM_STATE_OVERRIDE="$STATE" fm_task_inbox_record_was_read "$rec2" >/dev/null \
    || fail "$label: Case 2 unread record falsely passed fm_task_inbox_record_was_read"
  pass "$label: real Codex unrelated turn leaves unread record failing closed"
}

HARNESSES=${FM_TASK_INBOX_BUSY_LIVE_HARNESSES:-"claude codex"}
CHECKED=0
for h in $HARNESSES; do
  case "$h" in
    claude|codex) ;;
    *) fail "unsupported live harness '$h' in FM_TASK_INBOX_BUSY_LIVE_HARNESSES (supported: claude, codex)" ;;
  esac
  if ! command -v "$h" >/dev/null 2>&1; then
    printf '# skip: %s absent\n' "$h"
    continue
  fi
  ver=$("$h" --version 2>&1 | head -n 1 || printf 'unknown')
  case "$h" in
    claude)
      printf '# live harness: claude %s\n' "$ver"
      run_claude_backend_cases tmux "$ver"
      CHECKED=$((CHECKED + 1))
      if [ -n "${FM_TASK_INBOX_BUSY_LIVE_ORCA_WORKTREE:-}" ]; then
        fm_backend_source orca || fail "claude $ver (orca): cannot load Orca adapter"
        ORCA_BIN=$(fm_backend_orca_bin 2>/dev/null) || fail "claude $ver (orca): orca CLI not found"
        ORCA_VER=$("$ORCA_BIN" status --json 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
r = (d.get("result") or {}).get("runtime") or {}
if not r.get("reachable"):
    sys.exit(1)
print(r.get("appVersion") or "unknown")
') || fail "claude $ver (orca): Orca runtime not reachable"
        printf '# live backend: Orca %s (workspace=%s)\n' "$ORCA_VER" "$WORKSPACE"
        run_claude_backend_cases orca "$ver" "$FM_TASK_INBOX_BUSY_LIVE_ORCA_WORKTREE"
        CHECKED=$((CHECKED + 1))
      fi
      ;;
    codex)
      printf '# live harness: codex %s\n' "$ver"
      run_codex_live_cases "$ver"
      CHECKED=$((CHECKED + 1))
      ;;
  esac
done

[ "$CHECKED" -gt 0 ] || fail "no supported live harness (claude, codex) was verified"
printf '# verified %s live harness/backend matrix runs (scope: claude, codex; uncovered: pi, omp, opencode, agy, kiro, grok)\n' "$CHECKED"
