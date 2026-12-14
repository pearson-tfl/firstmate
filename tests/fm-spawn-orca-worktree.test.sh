#!/usr/bin/env bash
# tests/fm-spawn-orca-worktree.test.sh - regression coverage for the
# backend=orca carve-outs in bin/fm-spawn.sh's worktree-entry proof (#4991,
# bacadc4).
#
# spawn_current_path (bin/fm-spawn.sh) has no `orca` case, because Orca hands
# back a terminal that is already bound to the worktree it just created -
# there is no shared pane whose cwd firstmate must poll for. Without an
# explicit skip, spawn_assert_agent_worktree's post-launch proof would poll
# spawn_current_path in a loop, read nothing but empty output every time, and
# hard-refuse EVERY Orca launch once its 20-read deadline elapsed. This test
# spawns a real (fake-Orca-backed) task and asserts it succeeds and records
# the worktree Orca actually created, proving the skip does not just avoid an
# error but lets a genuine Orca launch complete.
#
# The relaunch tests pin the Orca rebind: a recorded terminal proven gone gets
# one fresh terminal in the same worktree, and one that cannot be proven gone
# is refused before anything is created.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

SPAWN="$ROOT/bin/fm-spawn.sh"
# The Orca login shell is zsh; a host without zsh (the Linux CI runners) checks
# the same POSIX resume snippet under sh instead.
if command -v zsh >/dev/null 2>&1; then PIN_SHELL=(zsh -f); else PIN_SHELL=(sh); fi
TMP_ROOT=$(fm_test_tmproot fm-spawn-orca-worktree)

# make_orca_fakebin <dir>: a fake `orca` CLI that performs a REAL `git
# worktree add` for `worktree create` (so spawn_worktree_isolated's checks are
# exercised against a genuine, isolated worktree) and answers every other
# lifecycle call (status/repo/terminal/send) with the minimal JSON shape
# bin/backends/orca.sh's node-based parsers accept.
make_orca_fakebin() {
  local dir=$1 fb
  fb=$(fm_fakebin "$dir")
  printf '%s\n' "$$" > "$dir/create-process-id"
  cat > "$fb/orca" <<'SH'
#!/usr/bin/env bash
set -u
DIR="${FM_TEST_ORCA_DIR:?}"
term=
prev=
for a in "$@"; do
  [ "$prev" = --terminal ] && term=$a
  prev=$a
done
case "$1 $2" in
  "status --json")
    printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n'
    exit 0
    ;;
  "repo show")
    exit 1
    ;;
  "repo add")
    printf '{"ok":true,"result":{"repo":{"id":"repo1"}}}\n'
    exit 0
    ;;
  "worktree create")
    name=
    prev=
    for a in "$@"; do
      [ "$prev" = --name ] && name=$a
      prev=$a
    done
    wt="$DIR/orca-worktrees/$name"
    printf '%s\n' "$name" > "$DIR/worktree-name"
    mkdir -p "$DIR/orca-worktrees"
    git -C "$DIR/project" worktree add --quiet -b "orca-$name" "$wt" >&2 || exit 1
    printf 'wt-%s::%s\n' "$name" "$wt" > "$DIR/worktree-id"
    # Real Orca 1.4.282 opens its first terminal but returns no handle here.
    # Its login shell carries the terminal handle, which binds its identity.
    if [ "${FM_TEST_ORCA_FIRST_TERMINAL:-0}" = 1 ]; then
      printf '1\n' > "$DIR/terminal-count"
      (cd "$wt" && ORCA_TERMINAL_HANDLE=term-1 exec sleep 120) </dev/null >/dev/null 2>&1 &
      printf '%s\n' "$!" > "$DIR/first-terminal-pid"
    elif [ "${FM_TEST_ORCA_FIRST_TERMINAL:-0}" = env-hidden ] || [ "${FM_TEST_ORCA_FIRST_TERMINAL:-0}" = non-login ] || [ "${FM_TEST_ORCA_FIRST_TERMINAL:-0}" = non-login-nonempty-env ]; then
      printf '1\n' > "$DIR/terminal-count"
      first_cwd=${FM_TEST_ORCA_FIRST_CWD:-$wt}
      python3 "$DIR/orca-pty-shell.py" "$first_cwd" "$DIR/first-terminal-pid" "$FM_TEST_ORCA_FIRST_TERMINAL" "${FM_TEST_ORCA_FIRST_DELAY_MS:-0}" </dev/null >/dev/null 2>&1 &
      printf '%s\n' "$!" > "$DIR/first-host-pid"
      if [ "${FM_TEST_ORCA_FIRST_DELAY_MS:-0}" = 0 ]; then
        for _ in $(seq 1 50); do [ -s "$DIR/first-terminal-pid" ] && break; sleep 0.02; done
      fi
      if [ "${FM_TEST_ORCA_CONCURRENT_FOREIGN_IN_WT:-0}" = 1 ]; then
        python3 "$DIR/orca-pty-shell.py" "$wt" "$DIR/foreign-terminal-pid" env-hidden 0 </dev/null >/dev/null 2>&1 &
        printf '%s\n' "$!" > "$DIR/foreign-host-pid"
        for _ in $(seq 1 50); do [ -s "$DIR/foreign-terminal-pid" ] && break; sleep 0.02; done
      fi
      if [ "${FM_TEST_ORCA_UNREADABLE_IN_WT:-0}" = 1 ]; then
        python3 -c 'import ctypes, os, pathlib, sys, time; os.chdir(sys.argv[1]); assert ctypes.CDLL(None).prctl(4, 0) == 0; pathlib.Path(sys.argv[2]).write_text(f"{os.getpid()}\n"); time.sleep(120)' "$wt" "$DIR/opaque-pid" </dev/null >/dev/null 2>&1 &
        for _ in $(seq 1 50); do [ -s "$DIR/opaque-pid" ] && break; sleep 0.02; done
      fi
    fi
    printf '{"ok":true,"result":{"worktree":{"id":"wt-%s::%s","path":"%s"}}}\n' "$name" "$wt" "$wt"
    exit 0
    ;;
  "terminal create")
    touch "$DIR/terminal-created"
    count=$(cat "$DIR/terminal-count" 2>/dev/null || printf '0')
    count=$((count + 1))
    printf '%s\n' "$count" > "$DIR/terminal-count"
    printf '{"ok":true,"result":{"terminal":{"handle":"term-%s","executionHostId":"local","processId":%s}}}\n' "$count" "$(cat "$DIR/create-process-id")"
    exit 0
    ;;
  "terminal read")
    # FM_TEST_ORCA_STALE answers a read of the recorded term-old as an Orca that restarted.
    if [ "${FM_TEST_ORCA_STALE:-0}" = 1 ] && [[ " $* " == *" term-old "* ]]; then
      printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal_handle_stale"}}\n'
      exit 1
    fi
    # A bare prompt in the new worktree, which spawn requires before its first key.
    printf '{"ok":true,"result":{"terminal":{"handle":"%s","status":"running","source":"screen","tail":["➜  %s git:(task)"]}}}\n' "${term:-term-1}" "$(cat "$DIR/worktree-name")"
    exit 0
    ;;
  "terminal show")
    name=$(cat "$DIR/worktree-name")
    case "$name" in *::*) identity="wt-$name" ;; *) identity="wt-$name::$DIR/orca-worktrees/$name" ;; esac
    printf '{"ok":true,"result":{"terminal":{"handle":"%s","worktreeId":"%s","tabId":"tab-1","leafId":"leaf-1"}}}\n' "${term:-term-1}" "$identity"
    exit 0
    ;;
  "agent list")
    printf '{"ok":true,"result":{"agents":[]}}\n'
    exit 0
    ;;
  "worktree show")
    printf '{"ok":true,"result":{"worktree":{"id":"wt-1","path":"/orca/wt-1"}}}\n'
    exit 0
    ;;
  "terminal list")
    list_calls=$(cat "$DIR/list-calls" 2>/dev/null || printf '0')
    list_calls=$((list_calls + 1))
    printf '%s\n' "$list_calls" > "$DIR/list-calls"
    if [ -f "$DIR/terminal-count" ]; then
      printf '{"ok":true,"result":{"terminals":['
      for ((n=1; n<=$(cat "$DIR/terminal-count"); n++)); do
        [ "$n" = 1 ] || printf ','
        printf '{"handle":"term-%s","worktreeId":"%s"}' "$n" "$(cat "$DIR/worktree-id")"
      done
      if [ "${FM_TEST_ORCA_COMPANION_AFTER_FIRST:-0}" = 1 ] && [ "$list_calls" -ge 2 ]; then
        printf ',{"handle":"term-companion","worktreeId":"%s"}' "$(cat "$DIR/worktree-id")"
      fi
      printf ']}}\n'
    elif [ "${FM_TEST_ORCA_LIVE_TERMINALS:-0}" = 1 ]; then
      printf '{"ok":true,"result":{"terminals":[{"handle":"term-new","connected":true}]}}\n'
    elif [ "${FM_TEST_ORCA_OTHER_SEAT:-0}" = 1 ]; then
      # Another seat's pane, placed in the recorded worktree (#7081).
      printf '{"ok":true,"result":{"terminals":[{"handle":"term-other","connected":true,"orphaned":false,"worktreeId":"wt-%s","worktreePath":"/orca/wt-1","executionHostId":"local"}]}}\n' "$(cat "$DIR/worktree-name")"
    else
      printf '{"ok":true,"result":{"terminals":[]}}\n'
    fi
    exit 0
    ;;
  "terminal close")
    touch "$DIR/terminal-closed"
    exit 0
    ;;
  "terminal send")
    if [ "${FM_TEST_ORCA_ENTER_FAIL:-0}" = 1 ]; then
      prev=
      for a in "$@"; do
        if [ "$prev" = --text ] && [ "$a" = $'\r' ]; then
          printf '{"ok":false,"error":{"code":"invalid_argument","message":"synthetic Orca key send refused"}}\n'
          exit 1
        fi
        prev=$a
      done
    fi
    [ -z "${FM_TEST_ORCA_SEND_LOG:-}" ] || printf '%s\n' "$*" >> "$FM_TEST_ORCA_SEND_LOG"
    if [ -n "${FM_TEST_ORCA_LOG:-}" ]; then
      prev=
      for a in "$@"; do
        [ "$prev" != --text ] || printf '%s\n' "$a" >> "$FM_TEST_ORCA_LOG"
        prev=$a
      done
    fi
    # FM_TEST_ORCA_HOLD_TEXT holds the source-text delivery open after the
    # text arrived, so a test can interrupt the spawn before it sends Enter.
    if [ "${FM_TEST_ORCA_HOLD_TEXT:-0}" = 1 ]; then
      case "$*" in
        */launch.*)
          touch "$DIR/text-delivered"
          i=0
          while [ ! -e "$DIR/release" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
          ;;
      esac
    fi
    if [ "${FM_TEST_ORCA_SEND_FAIL:-0}" = 1 ]; then
      case "$*" in */launch.*) exit 1 ;; esac
    fi
    # FM_TEST_ORCA_CONSUME acts as the pane: it captures the staged file and its
    # mode, then unlinks it as the real launch line does, optionally after a delay.
    if [ "${FM_TEST_ORCA_CONSUME:-0}" = 1 ]; then
      prev=
      for a in "$@"; do
        if [ "$prev" = --text ]; then
          case "$a" in
            *"'"*/launch.*)
              f=${a#*"'"}; f=${f%%"'"*}
              (
                sleep "${FM_TEST_ORCA_CONSUME_DELAY:-0}"
                { stat -c '%a' "$f" 2>/dev/null || stat -f '%Lp' "$f"; } > "$f.mode"
                cp "$f" "$f.copy" && rm -f "$f"
              ) >/dev/null 2>&1 &
              ;;
          esac
        fi
        prev=$a
      done
    fi
    # FM_TEST_ORCA_RM_FAIL acts as a pane that sources the staged file with an
    # rm that always fails, then keeps running.
    if [ "${FM_TEST_ORCA_RM_FAIL:-0}" = 1 ]; then
      prev=
      for a in "$@"; do
        if [ "$prev" = --text ]; then
          case "$a" in
            *"'"*/launch.*)
              f=${a#*"'"}; f=${f%%"'"*}
              mkdir -p "$DIR/rmfail"
              printf '#!/bin/sh\nexit 1\n' > "$DIR/rmfail/rm"
              chmod +x "$DIR/rmfail/rm"
              # shellcheck disable=SC2016 # The pane shell expands its own arguments.
              PATH="$DIR/rmfail:$PATH" sh -c '. "$1"; echo "source-status=$?"; echo SHELL-STILL-ALIVE' _ "$f" > "$DIR/pane.out" 2>&1 &
              ;;
          esac
        fi
        prev=$a
      done
    fi
    printf '{"ok":true}\n'
    exit 0
    ;;
esac
exit 0
SH
  chmod +x "$fb/orca"
  ln -sf orca "$fb/orca-ide"
  printf '%s\n' "$fb"
}

test_orca_fresh_spawn_enters_the_worktree_it_created() {
  local case_dir home id=orca-fresh-a1 fb out status wt_recorded terminals first_terminal=${1:-0}
  case_dir="$TMP_ROOT/fresh-$first_terminal"
  home="$case_dir/home"
  mkdir -p "$home/data" "$home/projects" "$home/state" "$home/config"
  touch "$home/state/.last-watcher-beat"
  printf 'codex\n' > "$home/config/crew-harness"
  # A Claude pin must not block a different harness on Orca.
  printf 'ordinary\n' > "$home/config/claude-account"
  printf 'manual\n' > "$home/config/backlog-backend"
  fm_git_init_commit "$case_dir/project"
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise an Orca-backed spawn for $id.

## Firstmate spec
Confirm the launch enters the worktree Orca created for it.
EOF
  fb=$(make_orca_fakebin "$case_dir")

  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" FM_TEST_ORCA_LOG="$case_dir/terminal.log" FM_TEST_ORCA_FIRST_TERMINAL="$first_terminal" PATH="$fb:$PATH" \
    "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
  status=$?

  expect_code 0 "$status" "an Orca-backed spawn should succeed"$'\n'"$out"
  assert_contains "$out" "spawned $id" "spawn did not report success"$'\n'"$out"
  wt_recorded=$(grep '^worktree=' "$home/state/$id.meta" | cut -d= -f2-)
  [ -n "$wt_recorded" ] || fail "meta did not record a worktree"
  [ -d "$wt_recorded" ] || fail "the recorded worktree '$wt_recorded' does not exist"
  [ "$(cd "$wt_recorded" && git rev-parse --show-toplevel)" = "$(cd "$wt_recorded" && pwd -P)" ] \
    || fail "the recorded worktree is not the isolated worktree Orca created"
  assert_orca_codex_hook_flags "$case_dir/terminal.log"
  terminals=$(FM_TEST_ORCA_DIR="$case_dir" "$fb/orca-ide" terminal list --worktree "id:wt-fm-$id" --json)
  assert_equals 1 "$(printf '%s' "$terminals" | node -e 'console.log(JSON.parse(require("fs").readFileSync(0)).result.terminals.length)')" \
    "a fresh spawn must leave exactly the worker terminal (initial terminal=$first_terminal)"
  assert_grep 'terminal=term-1' "$home/state/$id.meta" "spawn must route to the sole worker terminal"
  if [ "$first_terminal" = 1 ]; then
    assert_equals "$(cat "$case_dir/first-terminal-pid")" "$(sed -n 's/^orca_process_id=//p' "$home/state/$id.meta")" \
      "a reused first terminal must record the kernel identity of the process carrying its handle"
  fi
  [ ! -f "$case_dir/first-terminal-pid" ] || kill "$(cat "$case_dir/first-terminal-pid")" 2>/dev/null
  pass "an Orca-backed fresh spawn enters its isolated worktree with exactly one worker terminal (initial terminal=$first_terminal)"
}

make_orca_pty_fixture() {
  local dir=$1
  cat > "$dir/orca-pty-shell.py" <<'PY'
#!/usr/bin/env python3
import os
from pathlib import Path
import pty
import shutil
import signal
import sys
import time

wt, pidfile, mode, delay_ms = sys.argv[1:5]
for fd in range(3, 64):
    try:
        os.close(fd)
    except OSError:
        pass
if int(delay_ms) > 0:
    time.sleep(int(delay_ms) / 1000.0)
pid, master_fd = pty.fork()
if pid == 0:
    os.chdir(wt)
    if mode == 'non-login':
        os.execve('/bin/sh', ['sh', '-c', 'sleep 120'], {})
    if mode == 'non-login-nonempty-env':
        os.execve('/bin/sh', ['sh', '-c', 'sleep 120'], {'PATH': '/usr/bin:/bin'})
    shell = shutil.which('bash') or shutil.which('zsh') or '/bin/sh'
    name = Path(shell).name
    if name == 'bash':
        argv = ['-bash', '--noprofile', '--norc', '-il']
    elif name == 'zsh':
        argv = ['-zsh', '-dfil']
    else:
        argv = ['-sh']
    os.execve(shell, argv, {})
with open(pidfile, 'w') as stream:
    stream.write(f'{pid}\n')


def cleanup(_sig, _frame):
    try:
        os.killpg(pid, signal.SIGHUP)
    except OSError:
        pass
    try:
        os.kill(pid, signal.SIGHUP)
    except OSError:
        pass
    try:
        os.close(master_fd)
    except OSError:
        pass
    raise SystemExit(0)


signal.signal(signal.SIGTERM, cleanup)
signal.signal(signal.SIGHUP, cleanup)
try:
    time.sleep(120)
finally:
    cleanup(None, None)
PY
  chmod +x "$dir/orca-pty-shell.py"
}

stop_fixture_pid() {
  local pid=${1:-} sig=${2:-TERM} i state
  [ -n "$pid" ] || return 0
  if kill -0 "$pid" 2>/dev/null; then
    kill "-$sig" "$pid" 2>/dev/null || true
    for i in $(seq 1 40); do
      state=$(ps -p "$pid" -o state= 2>/dev/null | tr -d '[:space:]')
      case "$state" in ''|Z*) wait "$pid" 2>/dev/null || true; break ;; esac
      sleep 0.05
    done
    state=$(ps -p "$pid" -o state= 2>/dev/null | tr -d '[:space:]')
    case "$state" in
      ''|Z*) wait "$pid" 2>/dev/null || true ;;
      *)
        kill -KILL "$pid" 2>/dev/null || true
        for i in $(seq 1 20); do
          state=$(ps -p "$pid" -o state= 2>/dev/null | tr -d '[:space:]')
          case "$state" in ''|Z*) wait "$pid" 2>/dev/null || true; break ;; esac
          sleep 0.05
        done
        ;;
    esac
  else
    wait "$pid" 2>/dev/null || true
  fi
  ! kill -0 "$pid" 2>/dev/null || fail "fixture process $pid did not exit"
}

# Regression: macOS 27 hides Apple login shells' environments (empty env), and a
# fresh worktree's login shell can also still be starting up right after
# `orca worktree create` returns. Without binding that sole newly born
# env-hidden PTY login-shell session via a pre-create kernel snapshot, spawn
# falls back to creating a second terminal and close_foreign_terminals raises a
# false unproven-shell alert in main's inbox for the implicit first tab while
# the worker succeeds. Genuinely unproven companion tabs, non-login command
# tabs, unreadable concurrent workspace processes, and foreign same-cwd shells
# (pre-existing or concurrent when the new terminal's shell changes directory
# or runs a non-login command with a non-empty environment) must never be
# falsely bound and must still retain and alert.
test_orca_fresh_spawn_reuses_env_hidden_first_terminal_without_false_alert() {
  local mode case_dir parent_home home id fb out status notes count
  local -a modes=(env-hidden delayed-env-hidden companion non-login foreign-same-cwd-preexisting foreign-same-cwd-concurrent foreign-same-cwd-nonempty-env)
  [ "$(uname -s)" != Linux ] || modes+=(unreadable-cwd)
  for mode in "${modes[@]}"; do
    case_dir="$TMP_ROOT/seat-alert-$mode"
    parent_home="$case_dir/main-home"
    home="$case_dir/sub-home"
    id="orca-alert-$mode"
    mkdir -p "$parent_home/state" "$parent_home/data" "$parent_home/config" "$parent_home/projects"
    mkdir -p "$home/data/$id" "$home/projects" "$home/state" "$home/config"
    cat > "$home/.fm-secondmate-parent" <<EOF
schema=fm-secondmate-parent.v1
route=local
parent_home=$parent_home
EOF
    touch "$home/state/.last-watcher-beat"
    printf 'codex\n' > "$home/config/crew-harness"
    printf 'manual\n' > "$home/config/backlog-backend"
    fm_git_init_commit "$case_dir/project"
    cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Verify Orca fresh-launch seat alert behavior for $mode.

## Firstmate spec
Reuse a newly born env-hidden PTY login shell without false alerts; retain and alert genuinely unproven tabs.
EOF
    fb=$(make_orca_fakebin "$case_dir")
    make_orca_pty_fixture "$case_dir"

    local first_mode=env-hidden delay_ms=0 companion_flag=0 wait_s=3
    local first_cwd="" concurrent_foreign=0 unreadable_wt=0 pre_foreign_host="" pre_foreign_pid=""
    case "$mode" in
      env-hidden) first_mode=env-hidden; delay_ms=0 ;;
      delayed-env-hidden) first_mode=env-hidden; delay_ms=600 ;;
      companion) first_mode=env-hidden; delay_ms=0; companion_flag=1 ;;
      non-login) first_mode=non-login; delay_ms=0; wait_s=0.3 ;;
      foreign-same-cwd-preexisting)
        first_mode=env-hidden; delay_ms=0; wait_s=0.3
        mkdir -p "$case_dir/elsewhere" "$case_dir/orca-worktrees/fm-$id"
        first_cwd="$case_dir/elsewhere"
        python3 "$case_dir/orca-pty-shell.py" "$case_dir/orca-worktrees/fm-$id" "$case_dir/foreign-terminal-pid" env-hidden 0 </dev/null >/dev/null 2>&1 &
        pre_foreign_host=$!
        for _ in $(seq 1 50); do [ -s "$case_dir/foreign-terminal-pid" ] && break; sleep 0.02; done
        [ -s "$case_dir/foreign-terminal-pid" ] || fail "pre-existing foreign PTY shell did not start"
        pre_foreign_pid=$(cat "$case_dir/foreign-terminal-pid")
        ;;
      foreign-same-cwd-concurrent)
        first_mode=env-hidden; delay_ms=0; wait_s=0.3
        mkdir -p "$case_dir/elsewhere"
        first_cwd="$case_dir/elsewhere"
        concurrent_foreign=1
        ;;
      foreign-same-cwd-nonempty-env)
        first_mode=non-login-nonempty-env; delay_ms=0; wait_s=0.3
        mkdir -p "$case_dir/elsewhere"
        first_cwd="$case_dir/elsewhere"
        concurrent_foreign=1
        ;;
      unreadable-cwd)
        first_mode=env-hidden; delay_ms=0; wait_s=0.3
        unreadable_wt=1
        ;;
    esac

    out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
      FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
      FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
      FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" \
      FM_TEST_ORCA_FIRST_TERMINAL="$first_mode" \
      FM_TEST_ORCA_FIRST_DELAY_MS="$delay_ms" \
      FM_TEST_ORCA_FIRST_CWD="$first_cwd" \
      FM_TEST_ORCA_CONCURRENT_FOREIGN_IN_WT="$concurrent_foreign" \
      FM_TEST_ORCA_UNREADABLE_IN_WT="$unreadable_wt" \
      FM_TEST_ORCA_COMPANION_AFTER_FIRST="$companion_flag" \
      FM_BACKEND_ORCA_FIRST_TERMINAL_WAIT_S="$wait_s" \
      PATH="$fb:$PATH" \
      bash "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
    status=$?

    local child_pid="" host_pid="" foreign_pid="" foreign_host="" opaque_pid="" wt_recorded=""
    [ ! -f "$case_dir/first-terminal-pid" ] || child_pid=$(cat "$case_dir/first-terminal-pid")
    [ ! -f "$case_dir/first-host-pid" ] || host_pid=$(cat "$case_dir/first-host-pid")
    [ ! -f "$case_dir/foreign-terminal-pid" ] || foreign_pid=$(cat "$case_dir/foreign-terminal-pid")
    [ ! -f "$case_dir/foreign-host-pid" ] || foreign_host=$(cat "$case_dir/foreign-host-pid")
    [ ! -f "$case_dir/opaque-pid" ] || opaque_pid=$(cat "$case_dir/opaque-pid")
    [ -z "$pre_foreign_host" ] || foreign_host=$pre_foreign_host
    [ -z "$pre_foreign_pid" ] || foreign_pid=$pre_foreign_pid

    # Assert signal divergence while the fixture processes are still alive.
    if [ "$mode" = env-hidden ]; then
      wt_recorded=$(sed -n 's/^worktree=//p' "$home/state/$id.meta")
      local blind_rc=0
      FM_BACKEND_ORCA_FIRST_TERMINAL_WAIT_S=0 \
        python3 "$ROOT/bin/fm-orca-agent-check.py" handle-root "$case_dir/no-precreate.json" term-1 "$wt_recorded" 2>/dev/null || blind_rc=$?
      expect_code 2 "$blind_rc" "env-hidden PTY shell must expose no ORCA_TERMINAL_HANDLE to handle-only lookup"
    elif [ "$mode" = unreadable-cwd ]; then
      [ -n "$opaque_pid" ] || fail "unreadable-cwd fixture did not record a PID"
      python3 - "$opaque_pid" <<'PY' || fail "nondumpable fixture cwd remained readable"
import os, sys
try:
    os.readlink(f'/proc/{sys.argv[1]}/cwd')
except PermissionError:
    pass
else:
    raise SystemExit('fixture cwd was unexpectedly readable')
PY
    fi

    stop_fixture_pid "$host_pid" TERM
    stop_fixture_pid "$child_pid" HUP
    stop_fixture_pid "$foreign_host" TERM
    stop_fixture_pid "$foreign_pid" HUP
    stop_fixture_pid "$opaque_pid" TERM

    expect_code 0 "$status" "fresh Orca spawn ($mode) should succeed"$'\n'"$out"
    assert_contains "$out" "spawned $id" "fresh Orca spawn ($mode) did not report success"$'\n'"$out"
    assert_absent "$home/state/$id.orca-process.json.precreate" "pre-create snapshot must be cleaned up after spawn ($mode)"
    notes=$(find "$parent_home/state/inbox" "$home/state/inbox" -name '*.note' 2>/dev/null | sort)
    count=0
    if [ -n "$notes" ]; then
      count=$(printf '%s\n' "$notes" | xargs grep -l 'primary-prompt and empty input state are unproven' 2>/dev/null | wc -l | tr -d ' ')
    fi
    case "$mode" in
      env-hidden|delayed-env-hidden)
        assert_equals 0 "$count" "fresh Orca launch ($mode) must not file a false unproven-shell alert"$'\n'"$out"
        assert_absent "$case_dir/terminal-created" "fresh Orca launch ($mode) must reuse the implicit first terminal instead of opening a second one"
        assert_grep 'terminal=term-1' "$home/state/$id.meta" "spawn ($mode) must bind the reused implicit terminal"
        assert_equals "$child_pid" "$(sed -n 's/^orca_process_id=//p' "$home/state/$id.meta")" \
          "spawn ($mode) must record the env-hidden login shell's PID"
        ;;
      companion)
        assert_equals 1 "$count" "a genuinely unproven companion tab must still raise one durable alert in main's inbox"
        assert_absent "$case_dir/terminal-closed" "a genuinely unproven companion tab must be retained, never closed"
        assert_contains "$(cat "$parent_home"/state/inbox/*.note)" 'retained terminal term-companion: primary-prompt and empty input state are unproven' \
          "the parent-inbox alert must name the genuinely unproven companion tab"
        ;;
      non-login|unreadable-cwd)
        assert_equals 1 "$count" "an unproven tab ($mode) must not be falsely reused and must still alert"
        assert_present "$case_dir/terminal-created" "an unproven tab ($mode) must fall back to creating a dedicated worker terminal"
        assert_absent "$case_dir/terminal-closed" "an unproven tab ($mode) must be retained, never closed"
        assert_grep 'terminal=term-2' "$home/state/$id.meta" "spawn ($mode) must route to the dedicated second terminal"
        ;;
      foreign-same-cwd-preexisting|foreign-same-cwd-concurrent|foreign-same-cwd-nonempty-env)
        assert_equals 1 "$count" "a foreign same-cwd shell ($mode) must never bind term-1 and must still retain and alert term-1"
        assert_present "$case_dir/terminal-created" "an unproven term-1 ($mode) must open a dedicated worker terminal"
        assert_absent "$case_dir/terminal-closed" "an unproven term-1 ($mode) must be retained, never closed"
        assert_grep 'terminal=term-2' "$home/state/$id.meta" "spawn ($mode) must route to the dedicated second terminal"
        [ "$(sed -n 's/^orca_process_id=//p' "$home/state/$id.meta")" != "$foreign_pid" ] \
          || fail "spawn ($mode) falsely recorded the foreign shell PID $foreign_pid"
        assert_contains "$(cat "$parent_home"/state/inbox/*.note)" 'retained terminal term-1: primary-prompt and empty input state are unproven' \
          "the parent-inbox alert ($mode) must name the genuinely unproven retained term-1"
        ;;
    esac
  done
  pass "fresh Orca spawn reuses a newly born env-hidden PTY login shell without false alerts while retaining and alerting genuinely unproven tabs"
}

test_orca_failed_enter_surfaces_error_on_stderr() {
  local case_dir home id=orca-enter-fail fb out status
  case_dir="$TMP_ROOT/enter-fail"
  home="$case_dir/home"
  mkdir -p "$home/data/$id" "$home/projects" "$home/state" "$home/config"
  touch "$home/state/.last-watcher-beat"
  printf 'manual\n' > "$home/config/backlog-backend"
  fm_git_init_commit "$case_dir/project"
  cat > "$home/data/$id/brief.md" <<'EOF'
/implement

# Task
## Captain's intent
Exercise an Orca key-send failure.

## Firstmate spec
Report the Orca error on stderr when launch Enter fails.
EOF
  fb=$(make_orca_fakebin "$case_dir")
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" FM_TEST_ORCA_ENTER_FAIL=1 PATH="$fb:$PATH" \
    bash "$SPAWN" "$id" "$case_dir/project" --mode direct-PR --yolo off --backend orca --harness codex \
    2>"$case_dir/stderr")
  status=$?
  expect_code 1 "$status" "a refused launch Enter must fail: $out"
  assert_contains "$(cat "$case_dir/stderr")" "synthetic Orca key send refused" \
    "spawn must print Orca's failed key-send error on stderr"
  assert_not_contains "$out" "spawned $id" "a refused launch must not claim success"
  pass "Orca launch Enter failure surfaces the CLI error on stderr"
}

assert_orca_codex_hook_flags() {
  local staged launch
  staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$1" | tail -1)
  [ -f "$staged" ] || fail "Orca did not receive a staged launch"
  launch=$(cat "$staged")
  assert_contains "$launch" '-c features.hooks=false' "Orca Codex launch lost hook disablement"
  assert_not_contains "$launch" '--disable hooks' "Orca Codex launch retained the launch-only flag"
}

# Route A: the pane shell that sources an Orca launch file exits once the worker
# returns, so the Orca terminal ends with the agent and an ended agent reads as
# a gone endpoint rather than a live shell.
test_orca_launch_ends_the_terminal_with_the_worker() {
  local case_dir home id=orca-exit-a3 fb out status staged i result pane_shell
  case_dir="$TMP_ROOT/exit-with-worker"
  home="$case_dir/home"
  mkdir -p "$home/data/$id" "$home/projects" "$home/state" "$home/config"
  touch "$home/state/.last-watcher-beat"
  printf 'manual\n' > "$home/config/backlog-backend"
  fm_git_init_commit "$case_dir/project"
  cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise an Orca-backed spawn for $id.

## Firstmate spec
Confirm the terminal shell ends with the worker.
EOF
  fb=$(make_orca_fakebin "$case_dir")
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" FM_TEST_ORCA_LOG="$case_dir/terminal.log" \
    FM_TEST_ORCA_CONSUME=1 PATH="$fb:$PATH" \
    "$SPAWN" "$id" "$case_dir/project" --mode direct-PR --yolo off --backend orca \
    --harness "echo WORKER-RAN # a trailing comment" 2>&1)
  status=$?
  expect_code 0 "$status" "an Orca-backed spawn should succeed"$'\n'"$out"
  staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
  for i in $(seq 1 50); do [ -f "$staged.copy" ] && break; sleep 0.1; done
  [ -f "$staged.copy" ] || fail "Orca did not receive the staged launch path"
  for pane_shell in /bin/sh /bin/bash /bin/zsh; do
    [ -x "$pane_shell" ] || continue
    # shellcheck disable=SC2016 # The pane shell expands its own argument.
    result=$(env -i HOME="$case_dir/user-home" PATH="$PATH" TERM=xterm \
      "$pane_shell" -c '. "$1"; echo SHELL-OUTLIVED-WORKER' _ "$staged.copy" 2>&1)
    assert_contains "$result" WORKER-RAN "the launch file did not run the worker in $pane_shell"
    assert_not_contains "$result" SHELL-OUTLIVED-WORKER "the $pane_shell pane outlived its worker, so the Orca terminal would not end with the agent"
  done
  pass "an Orca launch ends the pane shell with its worker, even after a custom launch's trailing comment"
}

# orca_relaunch_case <name> <id>: a recorded Orca ship task whose terminal is
# term-old and whose worktree holds one uncommitted file. Prints the case dir.
orca_relaunch_case() {
  local case_dir=$TMP_ROOT/$1 id=$2 home proj wt
  home="$case_dir/home"
  proj="$case_dir/proj"
  wt="$case_dir/wt"
  mkdir -p "$home/data/$id" "$home/projects" "$home/state" "$home/config"
  touch "$home/state/.last-watcher-beat"
  printf 'manual\n' > "$home/config/backlog-backend"
  fm_git_worktree "$proj" "$wt" "task-$id" >/dev/null
  printf 'unlanded\n' > "$wt/unlanded.txt"
  # The fake's terminal show places a new terminal in wt-<this name>: the recorded worktree.
  printf '1::%s\n' "$wt" > "$case_dir/worktree-name"
  cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise a relaunch of a recorded Orca task.

## Firstmate spec
Relaunch in the recorded worktree.
EOF
  {
    echo "window=fm-$id"
    echo "endpoint_task_id=$id"
    echo "worktree=$wt"
    echo "project=$proj"
    echo "harness=codex"
    echo "kind=ship"
    echo "mode=direct-PR"
    echo "yolo=off"
    echo "branch=task-$id"
    echo "backend=orca"
    echo "orca_worktree_id=wt-1::$wt"
    echo "terminal=term-old"
  } > "$home/state/$id.meta"
  printf '%s' "$case_dir"
}

run_orca_relaunch() {  # <case-dir> <id> [env...]
  local case_dir=$1 id=$2 home fb
  shift 2
  home="$case_dir/home"
  fb=$(make_orca_fakebin "$case_dir")
  env FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" PATH="$fb:$PATH" "$@" \
    "$SPAWN" "$id" --relaunch 2>&1
}

test_orca_relaunch_rebinds_a_terminal_gone_in_an_orca_restart() {
  local id=orca-relaunch-a2 case_dir out status
  case_dir=$(orca_relaunch_case relaunch-gone "$id")
  out=$(run_orca_relaunch "$case_dir" "$id" FM_TEST_ORCA_STALE=1 FM_TEST_ORCA_LOG="$case_dir/terminal.log"); status=$?
  expect_code 0 "$status" "a relaunch whose Orca terminal is proven gone should succeed"$'\n'"$out"
  [ -e "$case_dir/terminal-created" ] || fail "the relaunch did not open a fresh Orca terminal"
  assert_contains "$(cat "$case_dir/home/state/$id.meta")" "terminal=term-1" "the record was not rebound to the fresh terminal"
  assert_contains "$(cat "$case_dir/home/state/$id.meta")" "worktree=$case_dir/wt" "the record left its worktree"
  assert_contains "$(cat "$case_dir/home/state/$id.meta")" "orca_worktree_id=wt-1::$case_dir/wt" "the record lost its Orca worktree id"
  [ "$(cat "$case_dir/wt/unlanded.txt")" = unlanded ] || fail "the relaunch touched the unlanded work"
  assert_orca_codex_hook_flags "$case_dir/terminal.log"
  pass "an Orca relaunch preserves unlanded work and sends resume-safe Codex hook flags"
}

test_orca_relaunch_refuses_while_the_worktree_has_a_live_terminal() {
  local id=orca-relaunch-a4 case_dir out status
  case_dir=$(orca_relaunch_case relaunch-live "$id")
  out=$(run_orca_relaunch "$case_dir" "$id" FM_TEST_ORCA_STALE=1 FM_TEST_ORCA_LIVE_TERMINALS=1); status=$?
  expect_code 1 "$status" "a stale handle beside a live terminal in the worktree must refuse"$'\n'"$out"
  assert_contains "$out" "may still run there under another handle" "the refusal should say why absence is unproven"
  [ ! -e "$case_dir/terminal-created" ] || fail "a refused relaunch opened a terminal"
  assert_contains "$(cat "$case_dir/home/state/$id.meta")" "terminal=term-old" "a refused relaunch rewrote the record"
  pass "an Orca relaunch refuses when the worktree still has a live terminal the old agent may run in"
}

# #7081: after an Orca restart the only connected pane in the recorded worktree
# is another seat's, whose live agent resumes a different session id. It
# cannot hold this task's session, so the endpoint is proven gone.
test_orca_relaunch_rebinds_beside_another_seats_session() {
  local id=orca-relaunch-a6 case_dir out status agent
  case_dir=$(orca_relaunch_case relaunch-other-seat "$id")
  echo 'agent_session_id=22222222-2222-4222-8222-222222222222' >> "$case_dir/home/state/$id.meta"
  printf '#include <unistd.h>\nint main(void){sleep(120);return 0;}\n' > "$case_dir/agent.c"
  cc "$case_dir/agent.c" -o "$case_dir/codex" || fail 'compile agent fixture'
  ORCA_TERMINAL_HANDLE=term-other "$case_dir/codex" resume 33333333-3333-4333-8333-333333333333 &
  agent=$!
  sleep 0.2
  out=$(run_orca_relaunch "$case_dir" "$id" FM_TEST_ORCA_STALE=1 FM_TEST_ORCA_OTHER_SEAT=1); status=$?
  kill "$agent"; wait "$agent" 2>/dev/null
  expect_code 0 "$status" "another seat's session must not keep the recorded terminal unproven"$'\n'"$out"
  [ -e "$case_dir/terminal-created" ] || fail "the relaunch did not open a fresh Orca terminal"
  assert_contains "$(cat "$case_dir/home/state/$id.meta")" "terminal=term-1" "the record was not rebound to the fresh terminal"
  pass "an Orca relaunch rebinds when the worktree's only live pane runs another seat's session"
}

test_orca_relaunch_refuses_a_terminal_orca_does_not_vouch_for() {
  local id=orca-relaunch-a5 case_dir out status
  case_dir=$(orca_relaunch_case relaunch-unvouched "$id")
  # Orca places the new terminal in another worktree, so the pre-key guard refuses it.
  printf 'elsewhere\n' > "$case_dir/worktree-name"
  out=$(run_orca_relaunch "$case_dir" "$id" FM_TEST_ORCA_STALE=1); status=$?
  expect_code 1 "$status" "a relaunch into a terminal Orca does not vouch for must refuse"$'\n'"$out"
  assert_contains "$out" "nothing was typed" "the refusal should come from the pre-key guard"
  [ ! -e "$case_dir/terminal-closed" ] || fail "the refused relaunch closed a terminal whose placement and emptiness were unproven"
  assert_contains "$(cat "$case_dir/home/state/$id.meta")" "terminal=term-old" "a refused relaunch rewrote the record"
  [ "$(cat "$case_dir/wt/unlanded.txt")" = unlanded ] || fail "the refused relaunch touched the unlanded work"
  pass "an Orca relaunch refuses without closing an unproven terminal when Orca does not vouch for its placement"
}

# Source values are synthetic and deliberately include shell syntax and trailing
# newlines. Removing the source overlay, ambient clearing, or quoting breaks
# these executions of the real staged spawn command.
test_orca_launch_uses_controlled_tmux_environment() {
  local setting case_dir home id fb out status staged staged_content result expected value pane_shell failbin delivered
  for setting in absent enabled empty unavailable malformed nonregular missing sendfail; do
    id="orca-env-$setting"
    case_dir="$TMP_ROOT/$id"
    home="$case_dir/home"
    mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects"
    touch "$home/state/.last-watcher-beat"
    printf 'manual\n' > "$home/config/backlog-backend"
    printf 'scoped-source\n' > "$home/config/launch-env-tmux-session"
    if [ "$setting" = malformed ]; then printf 'wrong:selector\n' > "$home/config/launch-env-tmux-session"; fi
    if [ "$setting" = nonregular ]; then rm "$home/config/launch-env-tmux-session"; mkdir "$home/config/launch-env-tmux-session"; fi
    case "$setting" in
      enabled|missing|sendfail) printf 'GH_TOKEN\nGH_CONFIG_DIR\nFM_TEST_NOT_SET\nLANG\n' > "$home/config/launch-env-allowlist" ;;
      empty) : > "$home/config/launch-env-allowlist" ;;
      absent) ;;
      *) printf 'GH_TOKEN\n' > "$home/config/launch-env-allowlist" ;;
    esac
    [ "$setting" != missing ] || printf 'FM_TEST_ABSENT\n' >> "$home/config/launch-env-allowlist"
    fm_git_init_commit "$case_dir/project"
    cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Verify the controlled Orca environment source.

## Firstmate spec
Execute read-only environment checks.
EOF
    cat > "$case_dir/probe.sh" <<'EOF'
#!/bin/sh
launch_file=$(cat "$1")
[ ! -e "$launch_file" ] || { echo 'launch file still contains credentials when the worker starts' >&2; exit 1; }
printf '%s\n' "${GH_TOKEN-unset}" "${GH_CONFIG_DIR-unset}" "${DATABASE_URL-unset}" "${FM_TEST_NOT_SET-unset}" "${FM_TEST_PERSONAL-unset}" "${GIT_CONFIG_NOSYSTEM-unset}" "${LANG-unset}"
EOF
    value="synthetic-' \$(touch $case_dir/injected) \`false\`"$'\nline\n\n'
    VALUE="$value" python3 - "$case_dir/source.json" <<'PY'
import json,os,sys
with open(sys.argv[1], 'w') as f:
 json.dump({'GH_TOKEN':os.environ['VALUE'], 'GH_CONFIG_DIR':'scoped-gh', 'DATABASE_URL':'readonly-db', 'FM_TEST_NOT_SET':None, 'LANG':None}, f)
PY
    fb=$(make_orca_fakebin "$case_dir")
    cat > "$fb/tmux" <<'EOF'
#!/usr/bin/env python3
import json,os,sys
if os.environ.get('FM_TEST_SOURCE_UNAVAILABLE') == '1': sys.exit(1)
if sys.argv[1:5] != ['-u','show-environment','-t','=scoped-source']: sys.exit(2)
with open(os.environ['FM_TEST_ORCA_DIR']+'/source.json') as f: data=json.load(f)
names=[sys.argv[5]] if len(sys.argv)>5 else data
for name in names:
 if name not in data: sys.exit(1)
 value=data[name]
 print('-'+name if value is None else name+'='+value)
EOF
    chmod +x "$fb/tmux"
    out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
      FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
      FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
      FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" \
      FM_TEST_ORCA_LOG="$case_dir/terminal.log" \
      FM_TEST_SOURCE_UNAVAILABLE="$([ "$setting" = unavailable ] && echo 1 || echo 0)" \
      FM_TEST_ORCA_SEND_FAIL="$([ "$setting" = sendfail ] && echo 1 || echo 0)" \
      FM_TEST_ORCA_CONSUME=1 \
      PATH="$fb:$PATH" "$SPAWN" "$id" "$case_dir/project" \
      --mode direct-PR --yolo off --backend orca --harness "/bin/sh '$case_dir/probe.sh' '$case_dir/stage-path'" 2>&1)
    status=$?
    if [ "$setting" = absent ] || [ "$setting" = unavailable ] || [ "$setting" = malformed ] || [ "$setting" = nonregular ] || [ "$setting" = missing ]; then
      expect_code 1 "$status" "unavailable source must refuse: $out"
      [ ! -d "$case_dir/orca-worktrees" ] || fail "source refusal allocated a worktree"
      [ ! -f "$home/state/$id.meta" ] || fail "source refusal published metadata"
      assert_not_contains "$out" synthetic "source refusal leaked a source value"
      pass "Orca refuses source=$setting before allocating resources"
      continue
    fi
    if [ "$setting" = sendfail ]; then
      expect_code 1 "$status" "undelivered controlled-source launch must fail: $out"
      for staged in /tmp/fm-"$id"+*/launch.*.sh; do
        [ ! -e "$staged" ] || fail "undelivered launch left credentials in $staged"
      done
      pass "Orca removes the credential launch file when the launch cannot be delivered"
      continue
    fi
    expect_code 0 "$status" "controlled-source spawn should succeed: $out"
    assert_not_contains "$out" "warning: backend=orca" "a configured source must not warn about ambient Orca values"
    staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
    [ -f "$staged.copy" ] || fail "Orca did not receive the staged launch path"
    [ ! -e "$staged" ] || fail "spawn returned before the pane consumed the launch file"
    [ "$(cat "$staged.mode")" = 600 ] || fail "credential launch file is not private"
    [ "$(stat -c '%a' "$(dirname "$staged")" 2>/dev/null || stat -f '%Lp' "$(dirname "$staged")")" = 700 ] || fail "credential launch directory is not private"
    assert_not_contains "$(cat "$case_dir/terminal.log")" synthetic "source values leaked into terminal input"
    staged_content=$(cat "$staged.copy")
    printf '%s\n' "$staged" > "$case_dir/stage-path"
    failbin=$(fm_fakebin "$case_dir/delete-refusal")
    printf '#!/bin/sh\nexit 1\n' > "$failbin/rm"
    chmod +x "$failbin/rm"
    case "$setting" in
      enabled) expected="$value"$'\nscoped-gh\nunset\nunset\nunset\n1\nunset' ;;
      empty) expected=$'unset\nunset\nunset\nunset\nunset\n1\npersonal-lang' ;;
    esac
    for pane_shell in /bin/sh /bin/bash /bin/zsh; do
      [ -x "$pane_shell" ] || continue
      (umask 077; printf '%s\n' "$staged_content" > "$staged")
      # shellcheck disable=SC2016 # The child pane expands the source path and its failure status.
      result=$(env -i HOME="$case_dir/user-home" PATH="$failbin:$PATH" TERM=xterm \
        "$pane_shell" -i -c '. "$1"; fm_status=$?; [ "$fm_status" -ne 0 ] || exit 2; printf "\nSHELL-STILL-ALIVE\n"' _ "$staged" 2>&1)
      expect_code 0 "$?" "failed deletion must preserve the interactive $pane_shell pane"
      assert_contains "$result" 'cannot remove private launch file' "deletion failure must refuse before worker execution"
      assert_contains "$result" SHELL-STILL-ALIVE "deletion refusal killed the interactive $pane_shell pane"
      [ -f "$staged" ] || fail "failed deletion unexpectedly removed the private launch file"
      mv "$staged" "$staged.reclaimed"
      # shellcheck disable=SC2016 # The child pane expands the source path and its failure status.
      result=$(env -i HOME="$case_dir/user-home" PATH="$PATH" TERM=xterm \
        "$pane_shell" -i -c '. "$1"; fm_status=$?; [ "$fm_status" -ne 0 ] || exit 2; printf "\nSHELL-STILL-ALIVE\n"' _ "$staged.reclaimed" 2>&1)
      expect_code 0 "$?" "a launch file reclaimed before the pane unlinked it must refuse the worker in $pane_shell"
      assert_contains "$result" 'cannot remove private launch file' "a reclaimed launch file must refuse before worker execution"
      assert_contains "$result" SHELL-STILL-ALIVE "a reclaimed launch file killed the interactive $pane_shell pane"
      mv "$staged.reclaimed" "$staged"
      # The line Orca actually received must keep an errexit pane open both when
      # its unlink fails and when the file was reclaimed before the pane opened it.
      delivered=$(grep "/launch\." "$case_dir/terminal.log" | tail -1)
      result=$(env -i HOME="$case_dir/user-home" PATH="$failbin:$PATH" TERM=xterm \
        "$pane_shell" -i -c "set -e; $delivered; printf '\nSHELL-STILL-ALIVE\n'" 2>&1)
      expect_code 0 "$?" "failed deletion must preserve an errexit $pane_shell pane"
      assert_contains "$result" 'cannot remove private launch file' "deletion failure under errexit must refuse before worker execution"
      assert_contains "$result" SHELL-STILL-ALIVE "deletion refusal killed the errexit $pane_shell pane"
      assert_not_contains "$result" 'launch file still contains credentials' "deletion refusal under errexit ran the worker in $pane_shell"
      mv "$staged" "$staged.reclaimed"
      result=$(env -i HOME="$case_dir/user-home" PATH="$PATH" TERM=xterm \
        "$pane_shell" -i -c "set -e; $delivered; printf '\nSHELL-STILL-ALIVE\n'" 2>&1)
      expect_code 0 "$?" "a launch file reclaimed before the pane opened it must preserve an errexit $pane_shell pane"
      assert_contains "$result" SHELL-STILL-ALIVE "a launch file reclaimed before sourcing killed the errexit $pane_shell pane"
      mv "$staged.reclaimed" "$staged"
      result=$(env -i HOME="$case_dir/user-home" PATH="$PATH" TERM=xterm \
        GH_TOKEN=personal-token GH_CONFIG_DIR=personal-gh FM_TEST_PERSONAL=personal-value \
        FM_TEST_NOT_SET=personal-value GIT_CONFIG_NOSYSTEM=0 LANG=personal-lang \
        "$pane_shell" -c ". '$staged'") || fail "controlled-source launch failed in $pane_shell"
      [ "$result" = "$expected" ] || fail "Orca source/allowlist=$setting lost isolation or values in $pane_shell"$'\n'"actual: $result"
      [ ! -e "$case_dir/injected" ] || fail "source value executed shell syntax"
      [ ! -e "$staged" ] || fail "secret-bearing launch file survived sourcing in $pane_shell"
    done
    pass "Orca source/allowlist=$setting preserves controlled values, clears ambient credentials and keeps values off terminal input"
  done
}

# A spawn that fails after Orca accepted the launch leaves the terminal open,
# and that pane may still be about to source the launch file, so abort cleanup
# must not delete it out from under the pending source. The fake Orca accepts
# input without executing it, and a failed backlog transition aborts the spawn
# after delivery.
test_orca_spawn_waits_for_a_slow_pane_before_a_later_failure() {
  local case_dir home id=orca-env-unsourced fb out status staged real_axi
  real_axi=$(command -v tasks-axi) || { pass "skipped live-terminal launch file case (tasks-axi is not installed)"; return 0; }
  case_dir="$TMP_ROOT/$id"
  home="$case_dir/home"
  mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects"
  touch "$home/state/.last-watcher-beat"
  printf 'codex\n' > "$home/config/crew-harness"
  printf 'scoped-source\n' > "$home/config/launch-env-tmux-session"
  printf 'GH_TOKEN\n' > "$home/config/launch-env-allowlist"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$home/data/backlog.md"
  printf 'backend = "markdown"\n\n[markdown]\npath = "data/backlog.md"\n' > "$home/.tasks.toml"
  "$real_axi" add "$id" "item for $id" --kind ship --file "$home/data/backlog.md" >/dev/null
  fm_git_init_commit "$case_dir/project"
  cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise a failed Orca spawn after launch delivery.

## Firstmate spec
Confirm a slow pane still receives the staged launch file before the spawn fails later.
EOF
  fb=$(make_orca_fakebin "$case_dir")
  printf '#!/bin/sh\necho "GH_TOKEN=synthetic-token"\n' > "$fb/tmux"
  cat > "$fb/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = start ]; then
  echo 'error: "backlog is unwritable"' >&2
  exit 1
fi
exec "$real_axi" "\$@"
SH
  chmod +x "$fb/tmux" "$fb/tasks-axi"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" \
    FM_TEST_ORCA_LOG="$case_dir/terminal.log" FM_TEST_ORCA_CONSUME=1 FM_TEST_ORCA_CONSUME_DELAY=3 \
    PATH="$fb:$PATH" "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "a spawn whose backlog transition failed reported success: $out"
  assert_contains "$out" "could not be moved to In flight" "the spawn did not fail at the backlog transition"
  staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
  [ -n "$staged" ] || fail "Orca did not receive the staged launch path: $out"
  [ -f "$staged.copy" ] || fail "spawn removed the launch file before a slow pane ran it: $staged"
  [ ! -e "$staged" ] || fail "the consumed launch file is still present: $staged"
  pass "an Orca spawn waits for a slow pane to consume its launch file before a later failure"
}

# A pane that accepts the source command but never runs it cannot unlink the
# credential-bearing file itself, so the spawn reclaims it and fails visibly.
test_orca_unrun_launch_file_is_reclaimed() {
  local case_dir home id=orca-env-unrun fb out status staged
  case_dir="$TMP_ROOT/$id"
  home="$case_dir/home"
  mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects"
  touch "$home/state/.last-watcher-beat"
  printf 'codex\n' > "$home/config/crew-harness"
  printf 'manual\n' > "$home/config/backlog-backend"
  printf 'scoped-source\n' > "$home/config/launch-env-tmux-session"
  printf 'GH_TOKEN\n' > "$home/config/launch-env-allowlist"
  fm_git_init_commit "$case_dir/project"
  cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise an Orca pane that never runs the launch command.

## Firstmate spec
Confirm the staged credential file is reclaimed.
EOF
  fb=$(make_orca_fakebin "$case_dir")
  printf '#!/bin/sh\necho "GH_TOKEN=synthetic-token"\n' > "$fb/tmux"
  chmod +x "$fb/tmux"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" FM_ORCA_LAUNCH_CONSUME_POLLS=2 \
    FM_TEST_ORCA_LOG="$case_dir/terminal.log" PATH="$fb:$PATH" \
    "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
  status=$?
  expect_code 1 "$status" "a spawn whose pane never ran the launch command must fail: $out"
  assert_contains "$out" "did not run the launch command" "the failure must name the unrun launch command"
  staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
  [ -n "$staged" ] || fail "Orca did not receive the staged launch path: $out"
  [ ! -e "$staged" ] || fail "an unrun launch left credentials in $staged"
  assert_contains "$(cat "$home/state/$id.status")" "did not run the launch command" "the failure must reach the task status"
  [ ! -e "$case_dir/terminal-closed" ] || fail "an unrun launch closed the Orca terminal"
  pass "an Orca spawn reclaims a launch file its pane never ran and fails visibly"
}

# A pane that unlinks the launch file after the spawn's last existence check but
# before its reclaim wins the race and launches the worker, so the spawn must
# treat the launch as consumed. The fake rm stands in for that pane.
test_orca_pane_wins_launch_file_race_at_deadline() {
  local case_dir home id=orca-env-race fb out status staged real_rm
  case_dir="$TMP_ROOT/$id"
  home="$case_dir/home"
  mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects"
  touch "$home/state/.last-watcher-beat"
  printf 'codex\n' > "$home/config/crew-harness"
  printf 'manual\n' > "$home/config/backlog-backend"
  printf 'scoped-source\n' > "$home/config/launch-env-tmux-session"
  printf 'GH_TOKEN\n' > "$home/config/launch-env-allowlist"
  fm_git_init_commit "$case_dir/project"
  cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise an Orca pane that unlinks the launch file at the reclaim deadline.

## Firstmate spec
Confirm the spawn treats the launch as consumed.
EOF
  fb=$(make_orca_fakebin "$case_dir")
  real_rm=$(command -v rm)
  printf '#!/bin/sh\necho "GH_TOKEN=synthetic-token"\n' > "$fb/tmux"
  cat > "$fb/rm" <<SH
#!/bin/sh
if [ "\$#" -eq 2 ] && [ "\$1" = -- ]; then
  case "\$2" in
    /tmp/fm-$id+*/launch.*.sh) "$real_rm" -f -- "\$2"; exit 1 ;;
  esac
fi
exec "$real_rm" "\$@"
SH
  chmod +x "$fb/tmux" "$fb/rm"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" FM_ORCA_LAUNCH_CONSUME_POLLS=2 \
    FM_TEST_ORCA_LOG="$case_dir/terminal.log" PATH="$fb:$PATH" \
    "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
  status=$?
  expect_code 0 "$status" "a spawn whose pane won the launch-file race must succeed: $out"
  assert_contains "$out" "spawned $id" "the spawn must report success when the pane consumed the launch file"
  staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
  [ -n "$staged" ] || fail "Orca did not receive the staged launch path: $out"
  [ ! -e "$staged" ] || fail "the launch file survived the race: $staged"
  assert_not_contains "$(cat "$home/state/$id.status" 2>/dev/null)" "refused the worker launch" "the spawn refused a launch the pane consumed"
  pass "an Orca spawn treats a launch file the pane unlinked at the deadline as consumed"
}

# A pane that sources the launch file but cannot unlink it refuses the worker
# and stays interactive; the spawn reclaims the file, fails, and must leave the
# Orca terminal open.
test_orca_launch_file_delete_failure_keeps_terminal() {
  local case_dir home id=orca-env-rmfail fb out status staged
  case_dir="$TMP_ROOT/$id"
  home="$case_dir/home"
  mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects"
  touch "$home/state/.last-watcher-beat"
  printf 'codex\n' > "$home/config/crew-harness"
  printf 'manual\n' > "$home/config/backlog-backend"
  printf 'scoped-source\n' > "$home/config/launch-env-tmux-session"
  printf 'GH_TOKEN\n' > "$home/config/launch-env-allowlist"
  fm_git_init_commit "$case_dir/project"
  cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise an Orca pane that cannot remove the launch file.

## Firstmate spec
Confirm the worker is refused and the terminal stays open.
EOF
  fb=$(make_orca_fakebin "$case_dir")
  printf '#!/bin/sh\necho "GH_TOKEN=synthetic-token"\n' > "$fb/tmux"
  chmod +x "$fb/tmux"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" FM_ORCA_LAUNCH_CONSUME_POLLS=10 \
    FM_TEST_ORCA_LOG="$case_dir/terminal.log" FM_TEST_ORCA_RM_FAIL=1 PATH="$fb:$PATH" \
    "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
  status=$?
  expect_code 1 "$status" "a spawn whose pane could not remove the launch file must fail: $out"
  assert_contains "$(cat "$case_dir/pane.out")" 'cannot remove private launch file' "the pane must refuse the worker launch"
  assert_contains "$(cat "$case_dir/pane.out")" SHELL-STILL-ALIVE "the deletion refusal must keep the pane shell running"
  assert_contains "$(cat "$home/state/$id.status")" "could not remove the launch file" "the failure must reach the task status"
  staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
  [ -n "$staged" ] || fail "Orca did not receive the staged launch path: $out"
  [ ! -e "$staged" ] || fail "the spawn did not reclaim the launch file: $staged"
  [ ! -e "$case_dir/terminal-closed" ] || fail "a launch-file deletion failure closed the Orca terminal"
  pass "an Orca pane that cannot remove its launch file refuses the worker and keeps its terminal"
}

# A spawn interrupted after delivering the launch command is the last owner of
# the credential-bearing file, so it must reclaim it with the same arbitration
# as the consume deadline and leave the terminal open. Each case interrupts the
# real spawn either while it waits for the pane to consume the file or while the
# source text has been delivered but Enter has not. The copy taken before the
# signal stands in for a pane that opened the file just before the reclaim.
test_orca_interrupted_spawn_reclaims_launch_file() {
  local phase sig id case_dir home fb pid status staged i want delivered result
  for phase in consume enter; do
    for sig in TERM HUP INT; do
      id="orca-env-interrupt-$phase-$sig"
      case_dir="$TMP_ROOT/$id"
      home="$case_dir/home"
      mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects"
      touch "$home/state/.last-watcher-beat"
      printf 'manual\n' > "$home/config/backlog-backend"
      printf 'scoped-source\n' > "$home/config/launch-env-tmux-session"
      printf 'GH_TOKEN\n' > "$home/config/launch-env-allowlist"
      fm_git_init_commit "$case_dir/project"
      cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise an interrupted Orca spawn after launch delivery.

## Firstmate spec
Confirm the staged credential file is reclaimed.
EOF
      fb=$(make_orca_fakebin "$case_dir")
      printf '#!/bin/sh\necho "GH_TOKEN=synthetic-interrupt-token"\n' > "$fb/tmux"
      chmod +x "$fb/tmux"
      # A background job ignores SIGINT on entry; restore the default so the
      # spawn receives INT as an interactive caller would deliver it.
      FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
        FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
        FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
        FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" \
        FM_TEST_ORCA_LOG="$case_dir/terminal.log" \
        FM_TEST_ORCA_HOLD_TEXT="$([ "$phase" = enter ] && echo 1 || echo 0)" \
        PATH="$fb:$PATH" python3 -c 'import os,signal,sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
        "$SPAWN" "$id" "$case_dir/project" --mode direct-PR --yolo off --backend orca \
        --harness "touch '$case_dir/worker-ran'" > "$case_dir/spawn.log" 2>&1 &
      pid=$!
      for ((i = 0; i < 300; i++)); do
        if [ "$phase" = enter ]; then
          [ ! -e "$case_dir/text-delivered" ] || break
        elif [ -f "$case_dir/terminal.log" ] &&
          [ "$(grep -A1 "/launch\." "$case_dir/terminal.log" | sed -n 2p)" = $'\r' ] &&
          [ "$(grep -A1 "/launch\." "$case_dir/terminal.log" | wc -l | tr -d ' ')" = 2 ]; then
          break
        fi
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
      done
      staged=
      [ ! -f "$case_dir/terminal.log" ] || staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
      if [ -z "$staged" ] || [ ! -f "$staged" ] || ! kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null
        touch "$case_dir/release"
        wait "$pid"
        fail "$phase/$sig: the spawn was not waiting on a delivered launch file: $(cat "$case_dir/spawn.log")"
      fi
      cp "$staged" "$case_dir/opened-launch.sh"
      kill -"$sig" "$pid"
      touch "$case_dir/release"
      wait "$pid"
      status=$?
      case "$sig" in TERM) want=143 ;; HUP) want=129 ;; INT) want=130 ;; esac
      expect_code "$want" "$status" "$phase/$sig: interrupted spawn must exit with the signal status: $(cat "$case_dir/spawn.log")"
      [ ! -e "$staged" ] || fail "$phase/$sig: interrupted spawn left credentials in $staged"
      [ ! -e "$case_dir/terminal-closed" ] || fail "$phase/$sig: interrupted spawn closed the Orca terminal"
      assert_contains "$(cat "$home/state/$id.status" 2>/dev/null)" "refused the worker launch" "$phase/$sig: the reclaim must reach the task status"
      if [ "$phase" = enter ]; then
        [ "$(grep -A1 "/launch\." "$case_dir/terminal.log" | wc -l | tr -d ' ')" = 1 ] || fail "$phase/$sig: spawn sent Enter after the interrupt"
      fi
      delivered=$(grep "/launch\." "$case_dir/terminal.log" | tail -1)
      result=$(env -i HOME="$case_dir/user-home" PATH="$PATH" TERM=xterm \
        /bin/sh -c "set -e; $delivered; echo SHELL-STILL-ALIVE" 2>&1)
      assert_contains "$result" SHELL-STILL-ALIVE "$phase/$sig: the delivered line killed the pane after the reclaim"
      # shellcheck disable=SC2016 # The pane shell expands its own argument.
      result=$(env -i HOME="$case_dir/user-home" PATH="$PATH" TERM=xterm \
        /bin/sh -c '. "$1" || true; echo SHELL-STILL-ALIVE' _ "$case_dir/opened-launch.sh" 2>&1)
      assert_contains "$result" 'cannot remove private launch file' "$phase/$sig: a pane that opened the file before the reclaim must refuse"
      assert_contains "$result" SHELL-STILL-ALIVE "$phase/$sig: the refusal killed the pane"
      [ ! -e "$case_dir/worker-ran" ] || fail "$phase/$sig: the worker ran after the spawn reclaimed its launch file"
      pass "an Orca spawn interrupted by $sig during the $phase step reclaims its launch file and refuses the worker"
    done
  done
}

# The spawn owns the credential-bearing file from the moment it publishes it, so
# an interrupt before the launch command is sent must still remove it. A fake
# sleep holds the spawn in the pause right after publishing.
test_orca_interrupted_spawn_before_send_removes_launch_file() {
  local sig id case_dir home fb pid status staged i want
  for sig in TERM HUP INT; do
    id="orca-env-interrupt-publish-$sig"
    case_dir="$TMP_ROOT/$id"
    home="$case_dir/home"
    mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects"
    touch "$home/state/.last-watcher-beat"
    printf 'manual\n' > "$home/config/backlog-backend"
    printf 'scoped-source\n' > "$home/config/launch-env-tmux-session"
    printf 'GH_TOKEN\n' > "$home/config/launch-env-allowlist"
    fm_git_init_commit "$case_dir/project"
    cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise an Orca spawn interrupted before launch delivery.

## Firstmate spec
Confirm the staged credential file is removed.
EOF
    fb=$(make_orca_fakebin "$case_dir")
    printf '#!/bin/sh\necho "GH_TOKEN=synthetic-interrupt-token"\n' > "$fb/tmux"
    cat > "$fb/sleep" <<SH
#!/bin/sh
if [ "\$1" = 0.3 ] && [ ! -e '$case_dir/published' ]; then
  for f in /tmp/fm-$id+*/launch.*.sh; do
    [ -f "\$f" ] || continue
    printf '%s\n' "\$f" > '$case_dir/published'
    i=0
    while [ ! -e '$case_dir/release' ] && [ "\$i" -lt 100 ]; do /bin/sleep 0.1; i=\$((i + 1)); done
  done
fi
exec /bin/sleep "\$@"
SH
    chmod +x "$fb/tmux" "$fb/sleep"
    FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
      FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
      FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
      FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" \
      FM_TEST_ORCA_LOG="$case_dir/terminal.log" \
      PATH="$fb:$PATH" python3 -c 'import os,signal,sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
      "$SPAWN" "$id" "$case_dir/project" --mode direct-PR --yolo off --backend orca \
      --harness "touch '$case_dir/worker-ran'" > "$case_dir/spawn.log" 2>&1 &
    pid=$!
    for ((i = 0; i < 300; i++)); do
      [ ! -s "$case_dir/published" ] || break
      kill -0 "$pid" 2>/dev/null || break
      /bin/sleep 0.1
    done
    staged=$(cat "$case_dir/published" 2>/dev/null)
    if [ -z "$staged" ] || [ ! -f "$staged" ] || ! kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null
      touch "$case_dir/release"
      wait "$pid"
      fail "$sig: the spawn was not paused after publishing its launch file: $(cat "$case_dir/spawn.log")"
    fi
    kill -"$sig" "$pid"
    touch "$case_dir/release"
    wait "$pid"
    status=$?
    case "$sig" in TERM) want=143 ;; HUP) want=129 ;; INT) want=130 ;; esac
    expect_code "$want" "$status" "publish/$sig: interrupted spawn must exit with the signal status: $(cat "$case_dir/spawn.log")"
    [ ! -e "$staged" ] || fail "publish/$sig: interrupted spawn left credentials in $staged"
    ! grep -q "/launch\." "$case_dir/terminal.log" 2>/dev/null || fail "publish/$sig: spawn sent the launch command after the interrupt"
    [ ! -e "$case_dir/worker-ran" ] || fail "publish/$sig: the worker ran after the interrupt"
    pass "an Orca spawn interrupted by $sig before sending the launch command removes its launch file"
  done
}

# tmux versions differ on whether they keep invalid UTF-8, so pin the adapter
# itself: whatever bytes tmux reports must reach the shell assignment unchanged.
test_orca_snapshot_keeps_raw_bytes_tmux_reports() {
  local case_dir fb assignments
  case_dir="$TMP_ROOT/raw-bytes"
  mkdir -p "$case_dir"
  fb=$(fm_fakebin "$case_dir")
  cat > "$fb/tmux" <<'EOF'
#!/bin/sh
[ "$#" -ge 5 ] || exit 0
printf 'GH_TOKEN=raw-\377\376-'"'"'q\n'
EOF
  chmod +x "$fb/tmux"
  printf 'raw-\377\376-'"'"'q' > "$case_dir/expected"
  # shellcheck disable=SC2016 # The child shell expands its own arguments.
  assignments=$(PATH="$fb:$PATH" bash -c '. "$1"; fm_backend_orca_launch_env_args scoped GH_TOKEN' _ "$ROOT/bin/backends/orca.sh") \
    || fail "snapshot refused a value with bytes that are not valid UTF-8"
  # shellcheck disable=SC2016 # The child shell expands the exported value.
  sh -c "export $assignments; printf %s \"\$GH_TOKEN\"" > "$case_dir/observed"
  cmp -s "$case_dir/expected" "$case_dir/observed" || fail "snapshot altered bytes tmux reported"
  pass "the Orca snapshot passes through bytes tmux reports even when they are not valid UTF-8"
}

# Without a configured source, a nonempty allowlist on Orca still resolves from
# the Orca terminal; the spawn proceeds unchanged but says so on stderr.
test_orca_allowlist_without_source_warns() {
  local allowlist case_dir home id fb out status
  for allowlist in named empty; do
    id="orca-warn-$allowlist"
    case_dir="$TMP_ROOT/$id"
    home="$case_dir/home"
    mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects"
    touch "$home/state/.last-watcher-beat"
    printf 'codex\n' > "$home/config/crew-harness"
    printf 'manual\n' > "$home/config/backlog-backend"
    if [ "$allowlist" = named ]; then
      printf 'GH_TOKEN\n' > "$home/config/launch-env-allowlist"
    else
      : > "$home/config/launch-env-allowlist"
    fi
    fm_git_init_commit "$case_dir/project"
    cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Exercise an Orca allowlist without a configured source.

## Firstmate spec
Confirm the spawn reports where allowlisted values come from.
EOF
    fb=$(make_orca_fakebin "$case_dir")
    out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
      FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
      FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
      FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" PATH="$fb:$PATH" \
      "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
    status=$?
    expect_code 0 "$status" "an Orca allowlist without a source should still spawn"$'\n'"$out"
    if [ "$allowlist" = named ]; then
      assert_contains "$out" "warning: backend=orca resolves config/launch-env-allowlist names from the Orca terminal" \
        "a named allowlist without a source must not fall back silently"
    else
      assert_not_contains "$out" "warning: backend=orca" "an empty allowlist forwards no credentials and must not warn"
    fi
  done
  pass "Orca warns when allowlisted names would resolve from the Orca terminal, and stays quiet for an empty allowlist"
}

# The real tmux client sanitizes control characters without UTF-8 mode. A
# private socket and synthetic environment catch corruption the stub cannot.
test_orca_source_preserves_values_without_utf8_locale() {
  local real_tmux case_dir
  real_tmux=$(command -v tmux) || fail "tmux is required for the Orca source locale regression"
  case_dir=$(TMPDIR=/tmp fm_test_tmproot oenv)
  if ! python3 - "$real_tmux" "$case_dir" "$ROOT/bin/backends/orca.sh" <<'PY'
import os, pathlib, shlex, shutil, subprocess, sys
tmux, directory, adapter = sys.argv[1:]
root = pathlib.Path(directory)
socket = str(root / 'tmux.sock')
env = {'PATH': os.environ['PATH'], 'HOME': directory, 'TERM': 'xterm'}
value = "synthetic-' $(false) `false`\nFM_TEST_PHANTOM=evil-é\n\n"
snapshot = '. "$1"; fm_backend_orca_launch_env_args scoped-source "$2"'
def call(args, environment=env):
    return subprocess.run(args, env=environment, capture_output=True, text=True,
                          check=True, timeout=10).stdout
try:
    call([tmux, '-S', socket, '-f', '/dev/null', 'new-session', '-d',
          '-s', 'scoped-source', 'sleep 60'], dict(env, SSH_AUTH_SOCK='/tmp/fm-test-personal-agent'))
    call([tmux, '-S', socket, 'set-environment', '-t', '=scoped-source', 'GH_TOKEN', value])
    call([tmux, '-S', socket, 'set-environment', '-r', '-t', '=scoped-source', 'FM_TEST_NOT_SET'])
    raw = b"synthetic-\xff\xfe-'not-utf8"
    subprocess.run([tmux, '-S', socket, 'set-environment', '-t', '=scoped-source', 'FM_TEST_RAW', raw],
                   env=env, check=True, timeout=10)
    call([tmux, '-S', socket, 'set-environment', '-g', 'FM_TEST_ABSENT', 'personal-global'])
    if call([tmux, '-u', '-S', socket, 'show-environment', '-t', '=scoped-source', 'SSH_AUTH_SOCK']) != 'SSH_AUTH_SOCK=/tmp/fm-test-personal-agent\n':
        raise AssertionError('real tmux did not automatically populate the synthetic personal agent')
    fakebin = root / 'bin'
    fakebin.mkdir()
    wrapper = fakebin / 'tmux'
    wrapper.write_text('#!/bin/sh\nexec '+shlex.quote(tmux)+' -S '+shlex.quote(socket)+' "$@"\n')
    wrapper.chmod(0o755)
    for locale in ['absent', 'C']:
        source_env = dict(env, PATH=str(fakebin)+os.pathsep+env['PATH'])
        if locale == 'C':
            source_env.update(LANG='C', LC_ALL='C', LC_CTYPE='C')
        for names in ['GH_TOKEN', 'GH_TOKEN\nFM_TEST_NOT_SET']:
            assignments = call(['bash', '-c', snapshot, '_', adapter, names], source_env)
            for shell in ['sh', 'bash', 'zsh']:
                if shell == 'zsh' and not shutil.which(shell):
                    continue
                observed = call([shell, '-c', 'export '+assignments+'; test "${SSH_AUTH_SOCK-unset}" = unset && test "${FM_TEST_NOT_SET-unset}" = unset && printf %s "$GH_TOKEN"'], env)
                if observed != value:
                    raise AssertionError('tmux source corrupted the synthetic value: locale='+locale+', shell='+shell)
        raw_assignments = subprocess.run(['bash', '-c', snapshot, '_', adapter, 'FM_TEST_RAW'], env=source_env,
                                         capture_output=True, check=True, timeout=10).stdout
        # tmux versions differ on invalid UTF-8, so compare against the exact
        # bytes this tmux reports rather than the bytes that were set.
        record = subprocess.run(['tmux', '-u', 'show-environment', '-t', '=scoped-source', 'FM_TEST_RAW'],
                                env=source_env, capture_output=True, check=True, timeout=10).stdout
        if not record.startswith(b'FM_TEST_RAW=') or not record.endswith(b'\n'):
            raise AssertionError('real tmux did not report the synthetic raw value')
        reported = record[len(b'FM_TEST_RAW='):-1]
        for shell in ['sh', 'bash', 'zsh']:
            if shell == 'zsh' and not shutil.which(shell):
                continue
            observed = subprocess.run([shell, '-c', b'export '+raw_assignments+b'; printf %s "$FM_TEST_RAW"'], env=env,
                                      capture_output=True, check=True, timeout=10).stdout
            if observed != reported:
                raise AssertionError('tmux source altered the bytes tmux reported: locale='+locale+', shell='+shell)
        for names in ['FM_TEST_ABSENT', 'FM_TEST_PHANTOM']:
            result = subprocess.run(['bash', '-c', snapshot, '_', adapter, names],
                                    env=source_env, capture_output=True, text=True, timeout=10)
            if result.returncode == 0:
                raise AssertionError('missing session-local name was accepted: '+names)
            if 'evil' in result.stderr or 'personal-global' in result.stderr:
                raise AssertionError('snapshot refusal echoed a source value')
finally:
    subprocess.run([tmux, '-S', socket, 'kill-server'], env=env,
                   capture_output=True, timeout=10, check=False)
PY
  then fail "real-tmux source must preserve exact values and refuse missing names"; fi
  pass "real tmux preserves absent/C locale values and reported raw bytes, rejects missing/phantom names and excludes the automatic SSH agent"
}

# The vault source (config/launch-env-vault) delivers keys with no tmux at all:
# a tmux on PATH that records any call must stay untouched, the values must
# reach the worker through the staged launch file only, and every refusal must
# stop before Orca allocates anything, without echoing a key. A fake security
# and uname stand in for the macOS Keychain, so no case reads the real one.
test_orca_launch_uses_vault_without_tmux() {
  local setting case_dir home id fb out status staged value result expected
  for setting in enabled both no-allowlist undeclared unreadable malformed value-field unsupported; do
    id="orca-vault-$setting"
    case_dir="$TMP_ROOT/$id"
    home="$case_dir/home"
    mkdir -p "$home/data/$id" "$home/state" "$home/config" "$home/projects" "$case_dir/keychain"
    touch "$home/state/.last-watcher-beat"
    printf 'manual\n' > "$home/config/backlog-backend"
    [ "$setting" = no-allowlist ] || printf 'GH_TOKEN\nGH_CONFIG_DIR\n' > "$home/config/launch-env-allowlist"
    [ "$setting" != both ] || printf 'scoped-source\n' > "$home/config/launch-env-tmux-session"
    case "$setting" in
      undeclared) printf '{"GH_TOKEN":{"source":"macos-keychain","service":"fm-test-gh"}}\n' ;;
      malformed) printf '{"GH_TOKEN":\n' ;;
      value-field) printf '{"GH_TOKEN":{"source":"macos-keychain","service":"fm-test-gh","value":"synthetic-inline"},"GH_CONFIG_DIR":{"source":"macos-keychain","service":"fm-test-dir"}}\n' ;;
      *) printf '{"GH_TOKEN":{"source":"macos-keychain","service":"fm-test-gh"},"GH_CONFIG_DIR":{"source":"macos-keychain","service":"fm-test-dir","account":"worker"}}\n' ;;
    esac > "$home/config/launch-env-vault"
    value="synthetic-' \$(touch $case_dir/injected) \`false\`"
    printf '%s\n' "$value" > "$case_dir/keychain/fm-test-gh"
    [ "$setting" = unreadable ] || printf 'synthetic-dir\n' > "$case_dir/keychain/fm-test-dir"
    fm_git_init_commit "$case_dir/project"
    cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
Verify the Orca vault environment source.

## Firstmate spec
Execute read-only environment checks.
EOF
    cat > "$case_dir/probe.sh" <<'EOF'
#!/bin/sh
printf '%s\n' "${GH_TOKEN-unset}" "${GH_CONFIG_DIR-unset}" "${FM_TEST_PERSONAL-unset}" "${GIT_CONFIG_NOSYSTEM-unset}"
EOF
    fb=$(make_orca_fakebin "$case_dir")
    printf '#!/bin/sh\necho "$*" >> "%s/tmux-called"\nexit 1\n' "$case_dir" > "$fb/tmux"
    # Fake Darwin for the credential adapter; the spawn below explicitly
    # declares its Keychain dependency to satisfy Mac-only placement too.
    # shellcheck disable=SC2016 # The fake's own shell expands these.
    printf '#!/bin/sh\nif [ "${1:-}" = -s ]; then echo "${FM_TEST_UNAME:-Darwin}"; else exec %s "$@"; fi\n' "$(command -v uname)" > "$fb/uname"
    cat > "$fb/security" <<'EOF'
#!/bin/sh
[ "$1" = find-generic-password ] || exit 2
shift
service=
while [ $# -gt 0 ]; do
  case "$1" in
    -s) service=$2; shift 2 ;;
    -a) shift 2 ;;
    -w) shift ;;
    *) exit 2 ;;
  esac
done
[ -r "$FM_TEST_ORCA_DIR/keychain/$service" ] || exit 44
cat "$FM_TEST_ORCA_DIR/keychain/$service"
EOF
    chmod +x "$fb/tmux" "$fb/uname" "$fb/security"
    out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
      FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
      FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
      FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" \
      FM_TEST_ORCA_LOG="$case_dir/terminal.log" FM_TEST_ORCA_CONSUME=1 \
      FM_TEST_UNAME="$([ "$setting" = unsupported ] && echo Linux || echo Darwin)" \
      PATH="$fb:$PATH" "$SPAWN" "$id" "$case_dir/project" \
      --mode direct-PR --yolo off --backend orca --mac-reason 'account: macOS Keychain credential fixture' \
      --harness "/bin/sh '$case_dir/probe.sh'" 2>&1)
    status=$?
    [ ! -e "$case_dir/tmux-called" ] || fail "vault source/$setting called tmux: $(cat "$case_dir/tmux-called")"
    assert_not_contains "$out" synthetic "vault source/$setting leaked a key into spawn output"
    if [ "$setting" != enabled ]; then
      expect_code 1 "$status" "vault source/$setting must refuse: $out"
      [ ! -d "$case_dir/orca-worktrees" ] || fail "vault refusal/$setting allocated a worktree"
      [ ! -f "$home/state/$id.meta" ] || fail "vault refusal/$setting published metadata"
      case "$setting" in
        undeclared) assert_contains "$out" "declares no source for allowlisted name GH_CONFIG_DIR" "undeclared name must be named" ;;
        unreadable) assert_contains "$out" "cannot read GH_CONFIG_DIR" "unreadable key must name its variable" ;;
        both) assert_contains "$out" "alternative Orca environment sources" "both selectors must refuse" ;;
      esac
      pass "Orca vault source refuses $setting before allocating resources, without tmux or leaking a key"
      continue
    fi
    expect_code 0 "$status" "vault-source spawn should succeed: $out"
    assert_not_contains "$out" "warning: backend=orca" "a configured vault must not warn about ambient Orca values"
    assert_not_contains "$(cat "$case_dir/terminal.log")" synthetic "vault values leaked into terminal input"
    staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
    [ -f "$staged.copy" ] || fail "Orca did not receive the staged launch path"
    [ ! -e "$staged" ] || fail "spawn returned before the pane consumed the launch file"
    [ "$(cat "$staged.mode")" = 600 ] || fail "vault launch file is not private"
    expected="$value"$'\nsynthetic-dir\nunset\n1'
    cp "$staged.copy" "$staged"
    result=$(env -i HOME="$case_dir/user-home" PATH="$PATH" TERM=xterm \
      GH_TOKEN=personal-token GH_CONFIG_DIR=personal-gh FM_TEST_PERSONAL=personal-value \
      /bin/sh -c ". '$staged'") || fail "vault-source launch failed"
    [ "$result" = "$expected" ] || fail "vault source lost isolation or values"$'\n'"actual: $result"
    [ ! -e "$case_dir/injected" ] || fail "vault value executed shell syntax"
    [ ! -e "$staged" ] || fail "key-bearing launch file survived sourcing"
    pass "Orca vault source delivers declared keys through the private launch file with no tmux, clearing ambient credentials"
  done
}

# An ordinary Claude pin is ~/.claude with CLAUDE_CONFIG_DIR unset. Orca types
# plain claude --resume over its managed profile, so spawn writes a `default`
# record and the resume snippet unsets the inherited variable.
test_orca_ordinary_claude_pin_writes_default_record() {
  local case_dir home id=orca-pin-ordinary fb out status wt resume_dir
  case_dir="$TMP_ROOT/$id"
  home="$case_dir/home"
  fm_test_spawn_home "$home" claude
  fm_git_init_commit "$case_dir/project"
  fm_test_spawn_brief "$home" "$id"
  fb=$(make_orca_fakebin "$case_dir")
  fm_test_cswap_fakes "$fb" "$case_dir"
  mkdir -p "$case_dir/user-home/.claude"
  printf '{}\n' > "$case_dir/user-home/.claude/.credentials.json"
  printf 'ordinary\n' > "$home/config/claude-account"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 XDG_STATE_HOME="$case_dir/xdg-state" \
    FM_TEST_ORCA_DIR="$case_dir" FM_TEST_ORCA_LOG="$case_dir/terminal.log" \
    FM_TEST_ORCA_CONSUME=1 PATH="$fb:$PATH" \
    bash "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
  status=$?
  expect_code 0 "$status" "Orca must launch an ordinary-pinned Claude seat: $out"
  wt=$(grep '^worktree=' "$home/state/$id.meta" | cut -d= -f2-)
  [ -n "$wt" ] || fail "meta did not record a worktree"
  grep -RFx default "$case_dir/xdg-state/firstmate/orca-claude-pin" >/dev/null \
    || fail "the pin record for an ordinary pin must be 'default'"
  # shellcheck disable=SC2016 # the pin shell must expand $1/$2, not this test shell
  resume_dir=$(
    env CLAUDE_CONFIG_DIR=/orca/managed ORCA_TERMINAL_HANDLE=term-1 XDG_STATE_HOME="$case_dir/xdg-state" \
      HOME="$case_dir/user-home" \
      "${PIN_SHELL[@]}" -c 'cd -- "$1" && . "$2" && printf %s "${CLAUDE_CONFIG_DIR-unset}"' \
      zsh "$wt" "$ROOT/bin/fm-orca-claude-pin.sh"
  )
  [ "$resume_dir" = unset ] || fail "a default record must unset CLAUDE_CONFIG_DIR, got $resume_dir"
  pass "Orca ordinary Claude pin writes a default record the resume snippet turns into an unset CLAUDE_CONFIG_DIR"
}

# The record writer and the resume snippet, directly: an absolute root is
# exported, `default` unsets, a malformed record changes nothing, and the
# writer refuses a relative root.
test_orca_pin_record_formats() {
  local case_dir dir out
  case_dir="$TMP_ROOT/orca-pin-formats"
  dir="$case_dir/seat"
  mkdir -p "$dir"
  snippet() {
    local snip=$case_dir/xdg-state/firstmate/orca-claude-pin.sh
    [ -r "$snip" ] || { printf missing-snippet; return 0; }
    # shellcheck disable=SC2016 # sh -c must expand $1/$2, not this test shell
    env CLAUDE_CONFIG_DIR=/orca/managed ORCA_TERMINAL_HANDLE=term-1 XDG_STATE_HOME="$case_dir/xdg-state" \
      /bin/sh -c 'cd -- "$1" && . "$2" && printf %s "${CLAUDE_CONFIG_DIR-unset}"' sh "$dir" "$snip"
  }
  write() {
    XDG_STATE_HOME="$case_dir/xdg-state" bash -c '. "$1" && fm_worker_account_orca_pin_write "$2" "$3"' \
      bash "$ROOT/bin/fm-worker-account-lib.sh" "$dir" "$1" 2>&1
  }
  write /pinned/root >/dev/null || fail "the writer must accept an absolute root"
  [ "$(snippet)" = /pinned/root ] || fail "an absolute record must be exported"
  write default >/dev/null || fail "the writer must accept default"
  [ "$(snippet)" = unset ] || fail "a default record must unset CLAUDE_CONFIG_DIR"
  out=$(write relative/root) && fail "the writer must refuse a relative root"
  assert_contains "$out" "absolute path or 'default'" "the writer refusal must name the accepted forms"
  [ "$(snippet)" = unset ] || fail "a refused write must keep the previous record"
  printf 'relative/root\n' > "$(find "$case_dir/xdg-state/firstmate/orca-claude-pin" -type f)"
  [ "$(snippet)" = /orca/managed ] || fail "a malformed record must change nothing"
  [ -r "$case_dir/xdg-state/firstmate/orca-claude-pin.sh" ] \
    || fail "writing a pin record must install the login-shell snippet next to the records"
  pass "Orca pin records: absolute exports, default unsets, malformed is inert, the writer refuses a relative root"
}

# Orca's posix `claude` wrapper (claude-shell-function.js): pass through only
# when CLAUDE_CONFIG_DIR is set, differs from the injected profile, and is not
# the user-default home. Otherwise it execs with the pointer's profile.
orca_wrapper_chosen_dir() {
  local pointer=${ORCA_CLAUDE_PROFILE_POINTER-} home
  if [ -z "$pointer" ]; then
    printf %s "${CLAUDE_CONFIG_DIR-unset}"
    return 0
  fi
  home=$(cat "$pointer" 2>/dev/null || :)
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ "$CLAUDE_CONFIG_DIR" != "${ORCA_CLAUDE_INJECTED_CONFIG_DIR:-}" ] &&
    { [ -z "${ORCA_CLAUDE_USER_CONFIG_DIR:-}" ] || [ "${CLAUDE_CONFIG_DIR%/}" != "${ORCA_CLAUDE_USER_CONFIG_DIR%/}" ]; }; then
    printf %s "$CLAUDE_CONFIG_DIR"
    return 0
  fi
  if [ -z "$home" ] && [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ -n "${ORCA_CLAUDE_USER_CONFIG_DIR:-}" ]; then
    printf %s "$ORCA_CLAUDE_USER_CONFIG_DIR"
    return 0
  fi
  if [ -z "$home" ]; then
    printf unset
    return 0
  fi
  printf %s "$home"
}

# An Orca login shell sources ~/.zshenv with PWD still the operator home;
# ORCA_WORKTREE_ID already names the seat. The snippet must still apply the pin.
test_orca_pin_snippet_uses_worktree_id_when_cwd_is_not_the_seat() {
  local case_dir seat other out
  case_dir="$TMP_ROOT/orca-pin-worktree-id"
  seat="$case_dir/seat"
  other="$case_dir/not-the-seat"
  mkdir -p "$seat" "$other"
  XDG_STATE_HOME="$case_dir/xdg-state" bash -c '. "$1" && fm_worker_account_orca_pin_write "$2" "$3"' \
    bash "$ROOT/bin/fm-worker-account-lib.sh" "$seat" /pinned/root >/dev/null \
    || fail "the writer must accept an absolute root"
  # shellcheck disable=SC2016 # sh -c must expand $1/$2, not this test shell
  out=$(
    env CLAUDE_CONFIG_DIR=/orca/injected ORCA_CLAUDE_INJECTED_CONFIG_DIR=/orca/injected \
      ORCA_CLAUDE_USER_CONFIG_DIR=/Users/me/.claude ORCA_TERMINAL_HANDLE=term-1 \
      ORCA_WORKTREE_ID="repo-id::$seat" XDG_STATE_HOME="$case_dir/xdg-state" \
      /bin/sh -c 'cd -- "$1" && . "$2" && printf %s "${CLAUDE_CONFIG_DIR-unset}"' \
      sh "$other" "$ROOT/bin/fm-orca-claude-pin.sh"
  )
  [ "$out" = /pinned/root ] || fail "ORCA_WORKTREE_ID must select the pin when PWD is not the seat, got $out"
  pass "Orca pin snippet applies the seat record via ORCA_WORKTREE_ID when PWD is not the seat"
}

# When cwd has its own pin, the seat named in ORCA_WORKTREE_ID still wins.
test_orca_pin_snippet_prefers_worktree_id_over_cwd_record() {
  local case_dir seat other out
  case_dir="$TMP_ROOT/orca-pin-worktree-id-wins"
  seat="$case_dir/seat"
  other="$case_dir/not-the-seat"
  mkdir -p "$seat" "$other"
  XDG_STATE_HOME="$case_dir/xdg-state" bash -c '. "$1" && fm_worker_account_orca_pin_write "$2" "$3"' \
    bash "$ROOT/bin/fm-worker-account-lib.sh" "$other" /cwd/root >/dev/null \
    || fail "the writer must accept an absolute root for cwd"
  XDG_STATE_HOME="$case_dir/xdg-state" bash -c '. "$1" && fm_worker_account_orca_pin_write "$2" "$3"' \
    bash "$ROOT/bin/fm-worker-account-lib.sh" "$seat" /seat/root >/dev/null \
    || fail "the writer must accept an absolute root for the seat"
  # shellcheck disable=SC2016 # sh -c must expand $1/$2, not this test shell
  out=$(
    env CLAUDE_CONFIG_DIR=/orca/injected ORCA_CLAUDE_INJECTED_CONFIG_DIR=/orca/injected \
      ORCA_TERMINAL_HANDLE=term-1 ORCA_WORKTREE_ID="repo-id::$seat" \
      XDG_STATE_HOME="$case_dir/xdg-state" \
      /bin/sh -c 'cd -- "$1" && . "$2" && printf %s "${CLAUDE_CONFIG_DIR-unset}"' \
      sh "$other" "$ROOT/bin/fm-orca-claude-pin.sh"
  )
  [ "$out" = /seat/root ] || fail "ORCA_WORKTREE_ID must beat a different cwd pin, got $out"
  pass "Orca pin snippet prefers the ORCA_WORKTREE_ID seat over a cwd pin"
}

# Unsetting CLAUDE_CONFIG_DIR for a default record is required (#6627 / Keychain).
# Orca's wrapper then treats that as "use the selected profile" unless the snippet
# also disarms the pointer. After the snippet, the wrapper must not force inject.
test_orca_pin_snippet_stops_wrapper_forcing_injected_profile() {
  local case_dir dir pointer out
  case_dir="$TMP_ROOT/orca-pin-wrapper"
  dir="$case_dir/seat"
  pointer="$case_dir/selected-host"
  mkdir -p "$dir"
  printf '%s\n' /orca/injected > "$pointer"
  XDG_STATE_HOME="$case_dir/xdg-state" bash -c '. "$1" && fm_worker_account_orca_pin_write "$2" "$3"' \
    bash "$ROOT/bin/fm-worker-account-lib.sh" "$dir" default >/dev/null \
    || fail "the writer must accept default"
  out=$(
    CLAUDE_CONFIG_DIR=/orca/injected
    ORCA_CLAUDE_INJECTED_CONFIG_DIR=/orca/injected
    ORCA_CLAUDE_USER_CONFIG_DIR=/Users/me/.claude
    ORCA_CLAUDE_PROFILE_POINTER=$pointer
    ORCA_TERMINAL_HANDLE=term-1
    XDG_STATE_HOME=$case_dir/xdg-state
    export CLAUDE_CONFIG_DIR ORCA_CLAUDE_INJECTED_CONFIG_DIR ORCA_CLAUDE_USER_CONFIG_DIR \
      ORCA_CLAUDE_PROFILE_POINTER ORCA_TERMINAL_HANDLE XDG_STATE_HOME
    ( cd -- "$dir" && . "$ROOT/bin/fm-orca-claude-pin.sh" && orca_wrapper_chosen_dir )
  )
  [ "$out" = unset ] || fail "a default pin must keep the ordinary login through Orca's wrapper, got $out"
  XDG_STATE_HOME="$case_dir/xdg-state" bash -c '. "$1" && fm_worker_account_orca_pin_write "$2" "$3"' \
    bash "$ROOT/bin/fm-worker-account-lib.sh" "$dir" /pinned/root >/dev/null \
    || fail "the writer must accept an absolute root"
  out=$(
    CLAUDE_CONFIG_DIR=/orca/injected
    ORCA_CLAUDE_INJECTED_CONFIG_DIR=/orca/injected
    ORCA_CLAUDE_USER_CONFIG_DIR=/Users/me/.claude
    ORCA_CLAUDE_PROFILE_POINTER=$pointer
    ORCA_TERMINAL_HANDLE=term-1
    XDG_STATE_HOME=$case_dir/xdg-state
    export CLAUDE_CONFIG_DIR ORCA_CLAUDE_INJECTED_CONFIG_DIR ORCA_CLAUDE_USER_CONFIG_DIR \
      ORCA_CLAUDE_PROFILE_POINTER ORCA_TERMINAL_HANDLE XDG_STATE_HOME
    ( cd -- "$dir" && . "$ROOT/bin/fm-orca-claude-pin.sh" && orca_wrapper_chosen_dir )
  )
  [ "$out" = /pinned/root ] || fail "an absolute pin must keep the chosen root through Orca's wrapper, got $out"
  pass "Orca pin snippet stops the claude wrapper forcing the injected profile"
}

# A cswap lane pin has its own config root. Spawn must wrap the launch with
# cswap run and write a pin record the resume snippet exports as CLAUDE_CONFIG_DIR.
test_orca_cswap_pin_reaches_launch_and_resume_env() {
  local case_dir home id=orca-pin-lane fb out status wt staged i pin_root resume_dir
  case_dir="$TMP_ROOT/$id"
  home="$case_dir/home"
  fm_test_spawn_home "$home" claude
  fm_git_init_commit "$case_dir/project"
  fm_test_spawn_brief "$home" "$id"
  fb=$(make_orca_fakebin "$case_dir")
  fm_test_cswap_fakes "$fb" "$case_dir"
  fm_test_cswap_accounts "$case_dir" 1 1:0:0 2:0:0
  mkdir -p "$case_dir/user-home/.claude"
  printf '{}\n' > "$case_dir/user-home/.claude/.credentials.json"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_CONTROL_ACCOUNT=cswap:2 FM_SPAWN_NO_GUARD=1 XDG_STATE_HOME="$case_dir/xdg-state" \
    FM_TEST_ORCA_DIR="$case_dir" FM_TEST_ORCA_LOG="$case_dir/terminal.log" \
    FM_TEST_ORCA_CONSUME=1 PATH="$fb:$PATH" \
    bash "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off --backend orca 2>&1)
  status=$?
  expect_code 0 "$status" "Orca must launch a cswap-pinned Claude seat: $out"
  assert_contains "$out" "spawned $id" "spawn did not report success"$'\n'"$out"
  wt=$(grep '^worktree=' "$home/state/$id.meta" | cut -d= -f2-)
  [ -n "$wt" ] || fail "meta did not record a worktree"
  staged=$(sed -n "s/^[^']*'\([^']*\/launch\.[^'\/]*\.sh\)'.*$/\1/p" "$case_dir/terminal.log" | tail -1)
  for i in $(seq 1 50); do [ -f "$staged.copy" ] && break; sleep 0.1; done
  [ -f "$staged.copy" ] || fail "Orca did not receive the staged launch path"
  assert_contains "$(cat "$staged.copy")" 'cswap run 2 --share-history --' "the launch must wrap claude with the cswap pin"
  assert_contains "$(cat "$staged.copy")" '-u ORCA_CLAUDE_PROFILE_POINTER' "the launch must drop Orca's profile pointer so the wrapper cannot re-force it"
  assert_contains "$(cat "$staged.copy")" '-u ORCA_CLAUDE_INJECTED_CONFIG_DIR' "the launch must drop Orca's injected config dir so the wrapper cannot re-force it"
  pin_root=$case_dir/sessions/2
  [ -d "$case_dir/xdg-state/firstmate/orca-claude-pin" ] || fail "spawn did not write an Orca Claude pin record directory"
  grep -RFx "$pin_root" "$case_dir/xdg-state/firstmate/orca-claude-pin" >/dev/null \
    || fail "the pin record must contain the cswap root $pin_root"
  # shellcheck disable=SC2016 # the pin shell must expand $1/$2, not this test shell
  resume_dir=$(
    env -u CLAUDE_CONFIG_DIR ORCA_TERMINAL_HANDLE=term-1 XDG_STATE_HOME="$case_dir/xdg-state" \
      HOME="$case_dir/user-home" \
      "${PIN_SHELL[@]}" -c 'cd -- "$1" && . "$2" && printf %s "${CLAUDE_CONFIG_DIR-}"' \
      zsh "$wt" "$ROOT/bin/fm-orca-claude-pin.sh"
  )
  [ "$resume_dir" = "$pin_root" ] || fail "the resume snippet must export the pinned root, got ${resume_dir:-<empty>}"
  # shellcheck disable=SC2016 # the pin shell must expand $1/$2, not this test shell
  resume_dir=$(
    env -u CLAUDE_CONFIG_DIR -u ORCA_TERMINAL_HANDLE XDG_STATE_HOME="$case_dir/xdg-state" \
      HOME="$case_dir/user-home" \
      "${PIN_SHELL[@]}" -c 'cd -- "$1" && . "$2" && printf %s "${CLAUDE_CONFIG_DIR-}"' \
      zsh "$wt" "$ROOT/bin/fm-orca-claude-pin.sh"
  )
  [ -z "$resume_dir" ] || fail "the resume snippet must be inert without ORCA_TERMINAL_HANDLE, got $resume_dir"
  pass "Orca cswap pin reaches the launch wrap and the resume CLAUDE_CONFIG_DIR export"
}

test_orca_pinned_claude_relaunch_preserves_existing_work() {
  local case_dir home id=orca-pin-relaunch fb out status before
  case_dir=$(orca_relaunch_case pin-relaunch "$id")
  home="$case_dir/home"
  printf 'relative/root\n' > "$home/config/claude-account"
  mkdir -p "$case_dir/user-home/.claude"
  printf '{}\n' > "$case_dir/user-home/.claude/.credentials.json"
  fb=$(make_orca_fakebin "$case_dir")
  fm_test_cswap_fakes "$fb" "$case_dir"
  before=$(cat "$home/state/$id.meta")
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_TEST_ORCA_DIR="$case_dir" FM_TEST_ORCA_STALE=1 PATH="$fb:$PATH" \
    bash "$SPAWN" "$id" --relaunch --harness claude 2>&1)
  status=$?
  expect_code 1 "$status" "an unresolvable Claude pin relaunch on Orca must refuse: $out"
  assert_contains "$out" "must hold 'ordinary' or one absolute path" "relaunch must explain the refusal"
  [ "$(cat "$home/state/$id.meta")" = "$before" ] || fail "a refused relaunch replaced existing metadata"
  [ "$(cat "$case_dir/wt/unlanded.txt")" = unlanded ] || fail "a refused relaunch changed unlanded work"
  assert_absent "$case_dir/terminal-created" "a refused relaunch must not create a replacement terminal"
  assert_absent "$case_dir/claude-worker" "a refused relaunch must not run a worker"
  pass "Orca refuses an unresolvable pinned Claude relaunch while preserving existing metadata and unlanded work"
}


test_orca_control_unresolvable_pin_relaunch_refuses_before_stop() {
  local case_dir home id=orca-control-pin-bad fb out status before brief_before
  case_dir=$(orca_relaunch_case "$id" "$id")
  home="$case_dir/home"
  fb=$(make_orca_fakebin "$case_dir")
  fm_test_cswap_fakes "$fb" "$case_dir"
  mkdir -p "$case_dir/user-home/.claude"
  printf '{}\n' > "$case_dir/user-home/.claude/.credentials.json"
  printf 'relative/root\n' > "$home/config/claude-account"
  before=$(cat "$home/state/$id.meta")
  brief_before=$(cat "$home/data/$id/brief.md")
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$case_dir/user-home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    XDG_STATE_HOME="$case_dir/xdg-state" \
    FM_TEST_ORCA_DIR="$case_dir" FM_TEST_ORCA_SEND_LOG="$case_dir/terminal.log" PATH="$fb:$PATH" \
    bash "$ROOT/bin/fm-control.sh" "$id" relaunch --harness claude --note 'Preserve the running worker' 2>&1)
  status=$?
  expect_code 1 "$status" "control must refuse an unresolvable pin before stopping: $out"
  assert_contains "$out" "must hold 'ordinary' or one absolute path" "control must report the pin refusal"
  [ "$(cat "$home/state/$id.meta")" = "$before" ] || fail "control changed metadata"
  [ "$(cat "$home/data/$id/brief.md")" = "$brief_before" ] || fail "control changed the brief"
  [ "$(cat "$case_dir/wt/unlanded.txt")" = unlanded ] || fail "control changed unlanded work"
  assert_absent "$case_dir/terminal.log" "control must not send stop commands or keys"
  assert_absent "$case_dir/terminal-closed" "control must not close the old worker terminal"
  assert_absent "$case_dir/terminal-created" "control must not create a replacement terminal"
  pass "control rejects an unresolvable Orca Claude pin before stopping the worker"
}

test_orca_fresh_spawn_enters_the_worktree_it_created 1
test_orca_fresh_spawn_enters_the_worktree_it_created
test_orca_fresh_spawn_reuses_env_hidden_first_terminal_without_false_alert
test_orca_failed_enter_surfaces_error_on_stderr
test_orca_control_unresolvable_pin_relaunch_refuses_before_stop

test_orca_pinned_claude_relaunch_preserves_existing_work
test_orca_ordinary_claude_pin_writes_default_record
test_orca_pin_record_formats
test_orca_pin_snippet_uses_worktree_id_when_cwd_is_not_the_seat
test_orca_pin_snippet_prefers_worktree_id_over_cwd_record
test_orca_pin_snippet_stops_wrapper_forcing_injected_profile
test_orca_cswap_pin_reaches_launch_and_resume_env
test_orca_source_preserves_values_without_utf8_locale
test_orca_launch_uses_controlled_tmux_environment
test_orca_launch_uses_vault_without_tmux
test_orca_allowlist_without_source_warns
test_orca_spawn_waits_for_a_slow_pane_before_a_later_failure
test_orca_unrun_launch_file_is_reclaimed
test_orca_interrupted_spawn_reclaims_launch_file
test_orca_interrupted_spawn_before_send_removes_launch_file
test_orca_launch_file_delete_failure_keeps_terminal
test_orca_pane_wins_launch_file_race_at_deadline
test_orca_snapshot_keeps_raw_bytes_tmux_reports
test_orca_launch_ends_the_terminal_with_the_worker
test_orca_relaunch_rebinds_a_terminal_gone_in_an_orca_restart
test_orca_relaunch_refuses_while_the_worktree_has_a_live_terminal
test_orca_relaunch_rebinds_beside_another_seats_session
test_orca_relaunch_refuses_a_terminal_orca_does_not_vouch_for

echo "# all fm-spawn-orca-worktree tests passed"
