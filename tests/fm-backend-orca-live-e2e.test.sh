#!/usr/bin/env bash
# Real-Orca test lane: drives the adapter in bin/backends/orca.sh against a
# disposable Orca runtime this guard starts and stops itself, so each Orca
# release can be proved against the backend. It spends no model tokens.
#
# Opt-in (FM_ORCA_LIVE_E2E=1 or FM_LIVE=1) although it is token-free: an Orca
# terminal starts the operator's login shell under the operator's real account,
# so a run that types into the wrong terminal reaches live sessions. The guard
# therefore runs only with these safeguards, and refuses rather than degrade:
#
# - It re-executes itself under `env -i` with a short allowlist, so the runtime
#   and every terminal it opens never see SSH_CONNECTION, SSH_CLIENT, SSH_TTY,
#   TMUX, TMUX_PANE or any inherited ORCA_* identity; a login-shell rule keyed
#   on them (for example an ssh-login tmux auto-attach) cannot fire.
# - It starts its own `orca serve` on a scratch profile (ORCA_USER_DATA_PATH),
#   scratch HOME and XDG folders, loopback only, no pairing, telemetry off, and
#   refuses every Orca call unless `orca status` reports the runtime id that
#   runtime printed at start.
# - SHELL names a guard-written plain sh whose prompt carries a fresh random
#   nonce. Before every key it sends, the guard reads the terminal and requires
#   the last non-empty row to begin with that prompt; anything else - a tmux
#   client, an agent composer, a login shell that ignored SHELL - stops the run
#   with nothing sent.
#
# FM_ORCA_LIVE_SHELL_WAIT_S bounds each wait for the terminal (default 30).
# Refresh: FM_ORCA_LIVE_E2E=1 bin/fm-test-run.sh tests/fm-backend-orca-live-e2e.test.sh
# docs/verification/runtime-backends.md "Orca" records its result;
# tests/fm-backend-orca-live-safety.test.sh pins the safeguards without Orca.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if [ "${FM_ORCA_LIVE_INNER:-}" != 1 ]; then
  fm_live_gate opt-in FM_ORCA_LIVE_E2E orca node git
  orca_bin=$(command -v orca)
  node_dir=$(dirname "$(command -v node)")
  git_dir=$(dirname "$(command -v git)")
  fm_test_cleanup
  # Only these names cross into the run; everything else is dropped.
  exec env -i \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin:$node_dir:$git_dir" \
    USER="${USER:-}" LOGNAME="${LOGNAME:-}" LANG=C TMPDIR=/tmp \
    FM_ORCA_LIVE_INNER=1 FM_ORCA_LIVE_BIN="$orca_bin" \
    FM_ORCA_LIVE_E2E="${FM_ORCA_LIVE_E2E:-}" FM_LIVE="${FM_LIVE:-}" \
    FM_ORCA_LIVE_SHELL_WAIT_S="${FM_ORCA_LIVE_SHELL_WAIT_S:-30}" \
    bash "${BASH_SOURCE[0]}"
fi

[ -n "${FM_ORCA_LIVE_BIN:-}" ] || fail "orca live: FM_ORCA_LIVE_BIN is unset; run this file directly, not its inner stage"
for v in $(compgen -e); do
  case "$v" in
    SSH_* | TMUX | TMUX_* | ORCA_*) fail "orca live: $v survived the environment reset" ;;
  esac
done

WAIT_S=${FM_ORCA_LIVE_SHELL_WAIT_S:-30}
SB=$(fm_test_tmproot fm-orca-live)
SERVE_PID=''
WT_ID=''
TERM_ID=''
AFK_HOME=''

stop_runtime() {
  local i
  if [ -n "$AFK_HOME" ]; then
    FM_HOME="$AFK_HOME" bash "$ROOT/bin/fm-afk-launch.sh" stop >/dev/null 2>&1 || true
  fi
  if [ -n "$WT_ID" ]; then
    orca worktree rm --worktree "id:$WT_ID" --force --json >/dev/null 2>&1 || true
  fi
  if [ -n "$SERVE_PID" ] && kill -0 "$SERVE_PID" 2>/dev/null; then
    # TERM, not INT: a background job of a non-interactive shell ignores SIGINT.
    kill -TERM "$SERVE_PID" 2>/dev/null
    for i in $(seq 1 50); do kill -0 "$SERVE_PID" 2>/dev/null || break; sleep 0.2; done
    kill -KILL "$SERVE_PID" 2>/dev/null || true
  fi
  fm_test_cleanup
}
trap stop_runtime EXIT

export HOME="$SB/home" XDG_CONFIG_HOME="$SB/home/.config" XDG_DATA_HOME="$SB/home/.local/share"
export XDG_CACHE_HOME="$SB/home/.cache" XDG_STATE_HOME="$SB/home/.local/state" CFFIXED_USER_HOME="$SB/home"
export ORCA_USER_DATA_PATH="$SB/userdata" ORCA_SERVE_RUNTIME=orcad ORCA_TELEMETRY_DISABLED=1 DO_NOT_TRACK=1
mkdir -p "$HOME" "$ORCA_USER_DATA_PATH" "$SB/bin"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$FM_ORCA_LIVE_BIN" > "$SB/bin/orca"
NONCE=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
PROMPT="fm-orca-live-$NONCE\$"
cat > "$SB/bin/fm-orca-live-shell" <<SH
#!/bin/sh
unset ENV
PS1='$PROMPT '
export PS1
if [ -x /bin/bash ]; then
  exec /bin/bash --noprofile --norc -il
fi
exec /bin/sh -i
SH
chmod +x "$SB/bin/orca" "$SB/bin/fm-orca-live-shell"
# The adapter prefers `orca-ide`, so the wrapper must shadow a host install under that name too.
ln -s orca "$SB/bin/orca-ide"
export SHELL="$SB/bin/fm-orca-live-shell" PATH="$SB/bin:$PATH"

VERSION=$(orca --version 2>/dev/null | head -1)

orca serve --bind 127.0.0.1 --no-pairing --json > "$SB/serve.out" 2> "$SB/serve.err" &
SERVE_PID=$!
ready=''
for _ in $(seq 1 $((WAIT_S * 5))); do
  ready=$(grep -m1 orca_server_ready "$SB/serve.out" 2>/dev/null) && break
  kill -0 "$SERVE_PID" 2>/dev/null || break
  sleep 0.2
done
[ -n "$ready" ] || fail "Orca $VERSION: the scratch runtime never reported ready: $(tail -3 "$SB/serve.err")"

field() {  # <json> <dotted key>
  node -e 'const d=JSON.parse(process.argv[1]); const v=process.argv[2].split(".").reduce((o,k)=>o==null?o:o[k], d); process.stdout.write(v==null?"":String(v))' "$1" "$2"
}
RUNTIME_ID=$(field "$ready" runtimeId)
[ -n "$RUNTIME_ID" ] || fail "Orca $VERSION: the ready line named no runtime id: $ready"
reached=$(field "$(orca status --json 2>/dev/null)" result.runtime.runtimeId)
assert_equals "$RUNTIME_ID" "$reached" "Orca $VERSION: the CLI must reach the scratch runtime, never another Orca"

# shellcheck source=bin/backends/orca.sh
. "$ROOT/bin/backends/orca.sh"

fm_backend_orca_runtime_check || fail "Orca $VERSION: the adapter readiness gate refused the scratch runtime"

REPO="$SB/repo"
git init -q -b main "$REPO"
printf 'scratch\n' > "$REPO/README.md"
git -C "$REPO" add README.md
git -C "$REPO" -c user.name=fm-test -c user.email=fm-test@example.invalid commit -q -m init
repo_id=$(fm_backend_orca_repo_ensure "$REPO") || fail "Orca $VERSION: repo registration failed"
assert_equals "$repo_id" "$(fm_backend_orca_repo_ensure "$REPO")" "Orca $VERSION: a second registration must find the same repo"

created=$(fm_backend_orca_worktree_create "$REPO" fm-orca-live "$SB/first-terminal.json") || fail "Orca $VERSION: worktree create failed"
WT_ID=$(printf '%s' "$created" | cut -f1)
wt_path=$(printf '%s' "$created" | cut -f2)
TERM_ID=$(printf '%s' "$created" | cut -f3)
assert_equals "$wt_path" "$(fm_backend_orca_worktree_path "$WT_ID")" "Orca $VERSION: worktree show must return the created path"
[ -f "$wt_path/.git" ] || fail "Orca $VERSION: the worktree is not a linked git worktree"
assert_equals "$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)" \
  "$(git -C "$wt_path" rev-parse --path-format=absolute --git-common-dir)" \
  "Orca $VERSION: the worktree must share the project's git common dir"
[ -n "$TERM_ID" ] || TERM_ID=$(fm_backend_orca_worktree_terminal "$WT_ID" "$wt_path" "$SB/first-terminal.json") ||
  fail "Orca $VERSION: first terminal lookup failed"
[ -n "$TERM_ID" ] || TERM_ID=$(fm_backend_orca_terminal_create "$WT_ID" fm-orca-live) ||
  fail "Orca $VERSION: terminal create failed"
terminal_inventory=$(orca terminal list --worktree "id:$WT_ID" --json) ||
  fail "Orca $VERSION: terminal inventory failed"
assert_equals 1 "$(printf '%s' "$terminal_inventory" | fm_backend_orca_agent_json live-terminals)" \
  "Orca $VERSION: a new task worktree must have exactly one worker terminal"
# Production spawn's pre-key check must accept a real fresh Orca shell.
fm_backend_orca_fresh_shell "$TERM_ID" "$WT_ID" || fail "Orca $VERSION: spawn's fresh-shell check refused this guard's own new terminal"
fm_backend_orca_close_foreign_terminals "$WT_ID" "$TERM_ID" ||
  fail "Orca $VERSION: closing extra terminals in the new worktree failed"
listed=$(orca terminal list --worktree "id:$WT_ID" --json) || fail "Orca $VERSION: terminal list after extra close failed"
assert_equals 1 "$(printf '%s' "$listed" | fm_backend_orca_agent_json live-terminals)" \
  "Orca $VERSION: the new worktree must hold only the worker terminal after extra close"

last_row() {
  fm_backend_orca_capture "$TERM_ID" 20 2>/dev/null | awk 'NF { row = $0 } END { print row }'
}

# own_shell <idle|busy>: idle wants the bare nonce prompt, busy accepts a
# command still running after it, with or without the space Orca 1.4.271's
# read drops after the prompt. Polls up to WAIT_S, then refuses.
own_shell() {
  local want=$1 row=''
  for _ in $(seq 1 $((WAIT_S * 5))); do
    row=$(last_row)
    row=${row%"${row##*[![:space:]]}"}
    case "$want:$row" in
      idle:"$PROMPT") return 0 ;;
      busy:"$PROMPT"?*) return 0 ;;
    esac
    sleep 0.2
  done
  fail "Orca $VERSION: refusing to send - terminal $TERM_ID is not this guard's own $want shell (last row: '${row:0:120}')"
}

# saw <text>: an output row (not the echoed command) equal to <text>.
saw() {
  for _ in $(seq 1 $((WAIT_S * 5))); do
    fm_backend_orca_capture "$TERM_ID" 20 2>/dev/null | grep -qx -- "$1" && return 0
    sleep 0.2
  done
  fail "Orca $VERSION: '$1' never appeared in terminal $TERM_ID"
}

# The terminal's shell, not this one, expands each $((...)) below.
own_shell idle
# shellcheck disable=SC2016
fm_backend_orca_send_text_line "$TERM_ID" 'echo fm-line-$((6*7))' || fail "Orca $VERSION: text line send failed"
saw fm-line-42

own_shell idle
# shellcheck disable=SC2016
fm_backend_orca_send_literal "$TERM_ID" 'echo fm-literal-$((6*8))' || fail "Orca $VERSION: literal send failed"
own_shell busy
fm_backend_orca_send_key "$TERM_ID" Enter || fail "Orca $VERSION: Enter failed"
saw fm-literal-48

own_shell idle
fm_backend_orca_send_text_line "$TERM_ID" 'sleep 300' || fail "Orca $VERSION: sleep send failed"
own_shell busy
fm_backend_orca_send_key "$TERM_ID" C-c || fail "Orca $VERSION: Ctrl-C failed"
# Text typed while sleep still ran would wait 300 s, so its output proves the interrupt.
own_shell idle
# shellcheck disable=SC2016
fm_backend_orca_send_text_line "$TERM_ID" 'echo fm-after-interrupt-$((6*9))' || fail "Orca $VERSION: send after interrupt failed"
saw fm-after-interrupt-54

# A real daemon runs in a separate hidden background terminal on headless
# Orca, with its exact lifecycle owned by the launcher in an isolated FM_HOME.
if [ "$(field "$(orca status --json)" result.runtime.remoteUpdateSupport.installMode)" = unsupported-headless-serve ]; then
  AFK_HOME="$SB/away-home"
  mkdir -p "$AFK_HOME/config" "$AFK_HOME/state"
  for mode in away quiet; do
    afk_launch() {
      FM_HOME="$AFK_HOME" FM_CONFIG_OVERRIDE="$AFK_HOME/config" FM_TEST_SEAM=1 FM_TEST_HARNESS=codex \
        FM_SUPERVISOR_TARGET="$TERM_ID" FM_SUPERVISOR_BACKEND=orca FM_AFK_MODE="$mode" \
        bash "$ROOT/bin/fm-afk-launch.sh" "$@"
    }
    afk_launch enter --words 'isolated Orca lifecycle check' >/dev/null || fail "Orca $VERSION: $mode entry failed"
    afk_launch start || fail "Orca $VERSION: hidden $mode daemon start failed"
    daemon_term=$(cut -f2 "$AFK_HOME/state/.afk-daemon-terminal")
    [ -n "$daemon_term" ] && [ "$daemon_term" != "$TERM_ID" ] || fail "Orca $VERSION: daemon used the captain terminal"
    assert_equals running "$(field "$(orca terminal read --terminal "$daemon_term" --limit 10 --json)" result.terminal.status)" \
      "Orca $VERSION: the hidden $mode terminal must run"
    grep -F "target=$TERM_ID;" "$AFK_HOME/state/.supervise-daemon.log" >/dev/null || fail "Orca $VERSION: daemon did not target the captain"
    afk_launch start || fail "Orca $VERSION: $mode refresh failed"
    assert_equals "$daemon_term" "$(cut -f2 "$AFK_HOME/state/.afk-daemon-terminal")" "Orca $VERSION: refresh created another terminal"
    afk_launch stop || fail "Orca $VERSION: $mode stop failed"
    assert_equals exited "$(field "$(orca terminal read --terminal "$daemon_term" --limit 1 --json)" result.terminal.status)" \
      "Orca $VERSION: the hidden $mode terminal must exit"
    [ ! -e "$AFK_HOME/state/.afk" ] && [ ! -e "$AFK_HOME/state/.afk-daemon-terminal" ] \
      && [ ! -e "$AFK_HOME/state/.afk-contract" ] || fail "Orca $VERSION: $mode lifecycle state survived stop"
    own_shell idle
    pass "orca live: hidden $mode daemon starts, targets captain, refreshes, and stops by exact id"
  done
  AFK_HOME=''
else
  echo "skip: hidden away/quiet launch requires a headless-serve runtime"
fi

# Real-Orca unlisted-agent doorbell proof: Orca's agent list reports none for
# this terminal throughout. Bare shell, agy --bg-updater helper, and a stopped
# interactive agy must each refuse (rc=3) without typing; a live interactive
# agy process in the terminal must receive the real doorbell line on stdin.
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$ROOT/bin/fm-task-inbox-lib.sh"
mkdir -p "$SB/inbox-state/seat.inbox/handled"
DOORBELL_REC="$SB/inbox-state/seat.inbox/001.msg"
printf 'hello unlisted seat\n' > "$DOORBELL_REC"
assert_equals none "$(fm_backend_orca_agent_probe "$TERM_ID")" \
  "Orca $VERSION: live doorbell fixture expects an unlisted terminal"

own_shell idle
ring_rc=0
fm_task_inbox_ring orca "$TERM_ID" "$DOORBELL_REC" || ring_rc=$?
assert_equals 3 "$ring_rc" "Orca $VERSION: bare idle shell must refuse unlisted doorbell"
own_shell idle

# Helper process (agy --bg-updater) must be refused while running in the terminal.
fm_backend_orca_send_text_line "$TERM_ID" \
  'bash -c '\''echo HELPER_READY; exec -a agy python3 -c "import time; time.sleep(120)" --bg-updater'\''' \
  || fail "Orca $VERSION: helper launch send failed"
saw HELPER_READY
sleep 0.2
ring_rc=0
fm_task_inbox_ring orca "$TERM_ID" "$DOORBELL_REC" || ring_rc=$?
assert_equals 3 "$ring_rc" "Orca $VERSION: agy --bg-updater helper must refuse unlisted doorbell"
fm_backend_orca_send_key "$TERM_ID" C-c || fail "Orca $VERSION: Ctrl-C helper failed"
own_shell idle

# Stopped interactive agy (SIGSTOP) must be refused (rc=3).
fm_backend_orca_send_text_line "$TERM_ID" \
  "bash -c 'exec -a agy python3 -u -c \"import os,time; open(\\\"$SB/stop-agy.pid\\\",\\\"w\\\").write(str(os.getpid())); print(\\\"AGY_STOP_READY\\\",flush=True); time.sleep(120)\"'" \
  || fail "Orca $VERSION: stopped agy launch send failed"
saw AGY_STOP_READY
stop_agy_pid=$(cat "$SB/stop-agy.pid" 2>/dev/null || true)
[ -n "$stop_agy_pid" ] || fail "Orca $VERSION: stopped agy fixture did not write its PID"
assert_equals none "$(fm_backend_orca_agent_probe "$TERM_ID")" \
  "Orca $VERSION: stopped stand-in must remain unlisted in orca agent list"
kill -STOP "$stop_agy_pid" || fail "Orca $VERSION: could not SIGSTOP interactive agy fixture"
sleep 0.2
ring_rc=0
fm_task_inbox_ring orca "$TERM_ID" "$DOORBELL_REC" || ring_rc=$?
kill -KILL "$stop_agy_pid" 2>/dev/null || true
assert_equals 3 "$ring_rc" "Orca $VERSION: stopped interactive agy must refuse unlisted doorbell"
own_shell idle

# Fresh foreground live interactive agy (still unlisted in orca agent list)
# must accept the real doorbell and read the exact doorbell line from stdin.
fm_backend_orca_send_text_line "$TERM_ID" \
  "bash -c 'exec -a agy python3 -u -c \"import sys; print(\\\"AGY_INTERACTIVE_READY\\\",flush=True); line=sys.stdin.readline().strip(); print(\\\"AGY_GOT_DOORBELL:\\\"+line,flush=True)\"'" \
  || fail "Orca $VERSION: live interactive agy launch send failed"
saw AGY_INTERACTIVE_READY
assert_equals none "$(fm_backend_orca_agent_probe "$TERM_ID")" \
  "Orca $VERSION: interactive stand-in must remain unlisted in orca agent list"
ring_rc=0
fm_task_inbox_ring orca "$TERM_ID" "$DOORBELL_REC" || ring_rc=$?
assert_equals 0 "$ring_rc" "Orca $VERSION: live unlisted interactive agy must accept doorbell"
doorbell_seen=0
for _ in $(seq 1 $((WAIT_S * 5))); do
  if fm_backend_orca_capture "$TERM_ID" 20 2>/dev/null | grep -Fq 'AGY_GOT_DOORBELL:: Firstmate instruction'; then
    doorbell_seen=1
    break
  fi
  sleep 0.2
done
assert_equals 1 "$doorbell_seen" "Orca $VERSION: live unlisted interactive agy must receive the doorbell line on stdin"
own_shell idle
pass "orca live: unlisted terminal refuses shell, agy --bg-updater, and stopped agy, and delivers doorbell to live interactive agy"

# The close is checked against a running program, and a re-close still succeeds.
own_shell idle
fm_backend_orca_send_text_line "$TERM_ID" 'sleep 300' || fail "Orca $VERSION: sleep send failed"
own_shell busy
fm_backend_orca_kill "$TERM_ID" || fail "Orca $VERSION: terminal close failed"
closed=$(orca terminal read --terminal "$TERM_ID" --limit 1 --json 2>/dev/null)
assert_equals exited "$(field "$closed" result.terminal.status)" "Orca $VERSION: a closed terminal must read as exited"
fm_backend_orca_kill "$TERM_ID" || fail "Orca $VERSION: a re-close of a closed terminal must succeed"

wt_branch=$(git -C "$wt_path" rev-parse --abbrev-ref HEAD)
fm_backend_orca_remove_worktree "$WT_ID" || fail "Orca $VERSION: worktree removal failed"
[ ! -e "$wt_path" ] || fail "Orca $VERSION: worktree removal left $wt_path"
WT_ID=''
git -C "$REPO" rev-parse --verify -q "refs/heads/$wt_branch" >/dev/null ||
  fail "Orca $VERSION: a release without delete-branch must keep $wt_branch"

# Teardown on real Orca: a ship task whose work landed loses its branch through
# Orca's safe deletion; a forced teardown of work that has not landed keeps it.
FMH="$SB/fm-home"
mkdir -p "$FMH/root/bin" "$FMH/state" "$FMH/data" "$FMH/config"
printf '#!/bin/sh\nexit 0\n' > "$FMH/root/bin/fm-guard.sh"
chmod +x "$FMH/root/bin/fm-guard.sh"
touch "$FMH/state/.last-watcher-beat"
teardown_case() {  # <name> <landed|unlanded>
  local name=$1 kind=$2 c id path term branch force='' out
  c=$(fm_backend_orca_worktree_create "$REPO" "$name" "$SB/$name-terminal.json") || fail "Orca $VERSION: worktree create failed for $name"
  id=$(printf '%s' "$c" | cut -f1); path=$(printf '%s' "$c" | cut -f2); term=$(printf '%s' "$c" | cut -f3)
  WT_ID=$id
  [ -n "$term" ] || term=$(fm_backend_orca_worktree_terminal "$id" "$path" "$SB/$name-terminal.json") || fail "Orca $VERSION: first terminal lookup failed for $name"
  [ -n "$term" ] || term=$(fm_backend_orca_terminal_create "$id" "$name") || fail "Orca $VERSION: terminal create failed for $name"
  branch=$(git -C "$path" rev-parse --abbrev-ref HEAD)
  printf '%s\n' "$name" > "$path/$name.txt"
  git -C "$path" add "$name.txt"
  git -C "$path" -c user.name=fm-test -c user.email=fm-test@example.invalid commit -q -m "$name"
  if [ "$kind" = landed ]; then
    git -C "$REPO" merge -q --ff-only "$branch" || fail "Orca $VERSION: could not land $branch"
  else
    force=--force
  fi
  mkdir -p "$FMH/data/$name"
  fm_write_meta "$FMH/state/$name.meta" \
    "window=fm-$name" "endpoint_task_id=$name" "terminal=$term" "worktree=$path" "project=$REPO" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off" \
    "backend=orca" "orca_worktree_id=$id"
  out=$(FM_ROOT_OVERRIDE="$FMH/root" FM_STATE_OVERRIDE="$FMH/state" FM_DATA_OVERRIDE="$FMH/data" \
    FM_CONFIG_OVERRIDE="$FMH/config" "$ROOT/bin/fm-teardown.sh" "$name" $force 2>&1) ||
    fail "Orca $VERSION: fm-teardown.sh $name $force failed: $out"
  WT_ID=''
  assert_equals exited "$(field "$(orca terminal read --terminal "$term" --limit 1 --json 2>/dev/null)" result.terminal.status)" \
    "Orca $VERSION: teardown of $name must leave its terminal exited"
  [ ! -e "$path" ] || fail "Orca $VERSION: teardown of $name left $path"
  [ ! -e "$FMH/state/$name.meta" ] || fail "Orca $VERSION: teardown of $name kept its record"
  if git -C "$REPO" rev-parse --verify -q "refs/heads/$branch" >/dev/null; then
    [ "$kind" = unlanded ] || fail "Orca $VERSION: teardown kept the landed branch $branch"
  else
    [ "$kind" = landed ] || fail "Orca $VERSION: forced teardown deleted the unlanded branch $branch"
  fi
}
teardown_case fm-orca-td-landed landed
teardown_case fm-orca-td-forced unlanded

pass "orca live lane: Orca $VERSION runtime $RUNTIME_ID passes register, worktree, own-shell send, Enter, Ctrl-C, checked close, release, and teardown's branch choice"
