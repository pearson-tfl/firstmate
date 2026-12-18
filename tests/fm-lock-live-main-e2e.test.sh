#!/usr/bin/env bash
# tests/fm-lock-live-main-e2e.test.sh - default-on live-harness drift guard
# proving bin/fm-lock.sh's kernel live-main detector (other_live_main_exists +
# bin/fm-session-lock-lib.sh fm_harness_process_matches) detects every
# INSTALLED real harness, refuses competing receipt-carrying (exit 74) and
# receipt-less (exit 1) acquires while that harness holds a scratch home, and
# permits sole-caller receipt re-adoption once the harness exits.
#
# Why this file exists: harness process names and helper subprocess shapes are
# vendor-controlled surfaces. A stand-in fixture can only confirm the
# assumption written into the stand-in. Launching each installed harness bare
# in a detached PTY with no prompt consumes zero model tokens while exercising
# real kernel comm, argv, and environment classification.
#
# Portable regression coverage lives in tests/fm-lock-holder.test.sh and
# tests/fm-session-start-holder.test.sh. Run this guard after harness upgrades
# and before trusting refreshed per-harness evidence in
# docs/verification/runtime-backends.md.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate default-on FM_LOCK_LIVE_MAIN_E2E python3

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK_SH="$ROOT/bin/fm-lock.sh"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-cursor-lib.sh"

LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lock-live-main.XXXXXX") || { echo "skip: no scratch directory"; exit 0; }
ACTIVE_LAUNCHER_PID=''

cleanup_all() {
  local exit_rc=$? cleanup_rc=0
  if [ -n "${ACTIVE_LAUNCHER_PID:-}" ]; then
    fm_stop_process_group "$ACTIVE_LAUNCHER_PID" || cleanup_rc=1
    ACTIVE_LAUNCHER_PID=''
  fi
  if [ -n "${LAB:-}" ] && ! rm -rf "$LAB"; then
    printf 'error: cleanup failed to remove scratch dir %s\n' "$LAB" >&2
    cleanup_rc=1
  fi
  if [ "$cleanup_rc" -ne 0 ] && [ "$exit_rc" -eq 0 ]; then
    exit 1
  fi
}
trap cleanup_all EXIT

fail() { printf 'not ok - %s\n' "$1" >&2; cleanup_all; trap - EXIT; exit 1; }
pass() { printf 'ok - %s\n' "$1"; }
note() { printf '# %s\n' "$1"; }

resolve_harness_binary() {  # <harness>
  local harness=$1 candidate
  if [ "$harness" = cursor ]; then
    fm_cursor_resolve_binary 2>/dev/null && return 0
    return 1
  fi
  candidate=$(command -v "$harness" 2>/dev/null || true)
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    printf '%s\n' "$candidate"
    return 0
  fi
  if [ "$harness" = kimi ] && [ -n "${HOME:-}" ] && [ -x "$HOME/.kimi-code/bin/kimi" ]; then
    printf '%s\n' "$HOME/.kimi-code/bin/kimi"
    return 0
  fi
  return 1
}

# Launch a bare harness in a detached PTY process group with no prompt (zero
# model tokens). Prints the launcher pid (whose pgid owns the harness tree).
start_bare_harness_pty() {  # <home> <cwd> <ready-file> <bin> [args...]
  local home=$1 cwd=$2 ready=$3 bin=$4
  shift 4
  rm -f "$ready"
  env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID -u FM_LOCK_RECEIPT -u FM_TASK_ID \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$HARNESS_HOLDER" \
    DISABLE_AUTOUPDATER=1 \
    python3 - "$cwd" "$ready" "$bin" "$@" <<'PY' >/dev/null 2>&1 &
import os, pty, select, signal, subprocess, sys, time

cwd, ready, exe = sys.argv[1], sys.argv[2], sys.argv[3]
extra = sys.argv[4:]
os.setsid()
master, slave = pty.openpty()
proc = subprocess.Popen(
    [exe, *extra],
    stdin=slave,
    stdout=slave,
    stderr=slave,
    cwd=cwd,
    close_fds=True,
)
os.close(slave)
with open(ready, 'w') as fh:
    fh.write(str(proc.pid) + '\n')

def handle_term(_sig, _frame):
    try:
        proc.terminate()
    except OSError:
        pass
    time.sleep(0.2)
    try:
        proc.kill()
    except OSError:
        pass
    os._exit(0)

signal.signal(signal.SIGTERM, handle_term)
signal.signal(signal.SIGINT, handle_term)

while proc.poll() is None:
    try:
        r, _, _ = select.select([master], [], [], 0.2)
        if r:
            os.read(master, 4096)
    except OSError:
        break
os.close(master)
PY
  local launcher_pid=$! i=0
  while [ "$i" -lt 100 ] && [ ! -f "$ready" ]; do
    sleep 0.05
    i=$((i + 1))
  done
  if [ ! -f "$ready" ]; then
    fm_stop_process_group "$launcher_pid" || true
    return 1
  fi
  printf '%s\n' "$launcher_pid"
}

CHECKED=0
SKIPPED=

for harness in claude codex opencode pi omp agy cursor grok kimi; do
  if ! bin_path=$(resolve_harness_binary "$harness"); then
    SKIPPED="$SKIPPED $harness"
    note "skip: $harness is not installed on this machine, so live lock detection is unverified here"
    continue
  fi

  version=$("$bin_path" --version 2>/dev/null | head -1 | tr -d '\r') || version=
  [ -n "$version" ] || version="unknown"

  home="$LAB/$harness"
  cwd="$LAB/wt-$harness"
  mkdir -p "$home/state" "$cwd"
  HARNESS_HOLDER=$harness

  # Establish holder:<harness> with an absent .lock-receipt (exact incident state).
  receipt=$(env -u FM_LOCK_RECEIPT -u FM_TASK_ID -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
    bash "$LOCK_SH" reserve --absent-only) \
    || fail "$harness ($version): could not reserve scratch lock"
  env -u FM_LOCK_RECEIPT -u FM_TASK_ID -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
    bash "$LOCK_SH" >/dev/null 2>&1 \
    || fail "$harness ($version): setup receipt-less acquire failed"
  [ ! -e "$home/state/.lock-receipt" ] \
    || fail "$harness ($version): setup ordinary acquire kept .lock-receipt"

  extra_args=()
  [ "$harness" = cursor ] && extra_args=(--trust)
  launcher_pid=$(start_bare_harness_pty "$home" "$cwd" "$home/harness.ready" "$bin_path" ${extra_args[@]+"${extra_args[@]}"}) \
    || fail "$harness ($version): failed to start bare PTY process"
  ACTIVE_LAUNCHER_PID=$launcher_pid

  # Poll until the real harness process is running and fm-lock.sh refuses a
  # competing receipt-carrying acquire (exit 74).
  rc_receipt=0
  out_receipt=
  detected=0
  for _ in $(seq 1 60); do
    rc_receipt=0
    out_receipt=$(env -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
      FM_LOCK_RECEIPT="$receipt" bash "$LOCK_SH" 2>&1) || rc_receipt=$?
    if [ "$rc_receipt" -eq 74 ] && printf '%s' "$out_receipt" | grep -q 'another live main pid'; then
      detected=1
      break
    fi
    # If the harness has not finished launching yet, the re-adoption above may
    # have created .lock-receipt; remove it while polling only if launcher is
    # still alive and keep waiting.
    if [ "$rc_receipt" -eq 0 ]; then
      rm -f "$home/state/.lock-receipt"
    fi
    kill -0 "$launcher_pid" 2>/dev/null || break
    sleep 0.25
  done

  if [ "$detected" -ne 1 ]; then
    if fm_stop_process_group "$ACTIVE_LAUNCHER_PID"; then
      ACTIVE_LAUNCHER_PID=''
    fi
    fail "LOCK DETECTION DRIFT: $harness ($version) at $bin_path was not detected as a live main by bin/fm-lock.sh (last rc=$rc_receipt out=$out_receipt)"
  fi

  # While the real harness is still running, a competing receipt-less acquire
  # must also be refused read-only (exit 1).
  rc_plain=0
  out_plain=$(env -u FM_LOCK_RECEIPT -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
    bash "$LOCK_SH" 2>&1) || rc_plain=$?
  fm_stop_process_group "$ACTIVE_LAUNCHER_PID" \
    || fail "$harness ($version): cleanup failed to terminate process group $ACTIVE_LAUNCHER_PID"
  ACTIVE_LAUNCHER_PID=''

  if [ "$rc_plain" -ne 1 ] || ! printf '%s' "$out_plain" | grep -q 'live main pid'; then
    fail "LOCK DETECTION DRIFT: $harness ($version) allowed or misreported competing receipt-less acquire (rc=$rc_plain out=$out_plain)"
  fi
  [ ! -e "$home/state/.lock-receipt" ] \
    || fail "$harness ($version): refused competing acquire created .lock-receipt"

  # Once the real harness exits, sole-caller receipt re-adoption must succeed
  # and restore state/.lock-receipt.
  rc_after=0
  out_after=$(env -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
    FM_LOCK_RECEIPT="$receipt" bash "$LOCK_SH" 2>&1) || rc_after=$?
  [ "$rc_after" -eq 0 ] \
    || fail "$harness ($version): re-adoption after real harness exit failed (rc=$rc_after out=$out_after)"
  [ "$(cat "$home/state/.lock-receipt" 2>/dev/null)" = "$receipt" ] \
    || fail "$harness ($version): re-adoption after exit did not restore .lock-receipt"

  # Token-free live guard for Codex's real sandbox helper tree (codex sandbox +
  # bwrap + codex-linux-sandbox): an orphaned real sandbox carrying FM_HOME and
  # FM_LOCK_HOLDER must NOT block plain acquire or absent-receipt re-adoption.
  if [ "$harness" = codex ]; then
    sandbox_wd="$LAB/rev-codex-sandbox"
    sandbox_ready="$home/sandbox.ready"
    mkdir -p "$sandbox_wd"
    env -u FM_LOCK_RECEIPT -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
      bash "$LOCK_SH" >/dev/null 2>&1 \
      || fail "$harness ($version): setup receipt-less acquire before sandbox check failed"
    [ ! -e "$home/state/.lock-receipt" ] \
      || fail "$harness ($version): setup acquire before sandbox check kept .lock-receipt"

    rm -f "$sandbox_ready"
    env -u FM_LOCK_RECEIPT -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
      python3 - "$sandbox_wd" "$sandbox_ready" "$bin_path" <<'PY'
import os, subprocess, sys
cwd, ready, exe = sys.argv[1:4]
cmd = [exe, 'sandbox', '--', 'sleep', '60']
if sys.platform == 'darwin':
    cmd = [exe, 'sandbox', 'macos', '--', 'sleep', '60']
pid = os.fork()
if pid == 0:
    os.setsid()
    p = subprocess.Popen(
        cmd,
        cwd=cwd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    with open(ready, 'w') as fh:
        fh.write(str(p.pid) + '\n')
    os._exit(0)
os.waitpid(pid, 0)
PY
    s_i=0
    while [ "$s_i" -lt 100 ] && [ ! -s "$sandbox_ready" ]; do sleep 0.05; s_i=$((s_i + 1)); done
    [ -s "$sandbox_ready" ] || fail "$harness ($version): orphaned real codex sandbox failed to record pid"
    sandbox_pid=$(tr -d ' \n' < "$sandbox_ready")
    ACTIVE_LAUNCHER_PID=$sandbox_pid

    # Wait briefly for the real codex-linux-sandbox descendant on Linux so both
    # codex sandbox and codex-linux-sandbox are live during the lock check.
    saw_linux_sandbox=0
    if [ "$(uname -s)" = Linux ]; then
      for _ in $(seq 1 40); do
        if python3 - "$sandbox_pid" <<'PY'
import os, sys
from pathlib import Path
root = int(sys.argv[1])
children = {}
for p in Path('/proc').iterdir():
    if not p.name.isdigit():
        continue
    try:
        stat = (p / 'stat').read_bytes()
        ppid = int(stat[stat.rfind(b')') + 1:].split()[1])
        children.setdefault(ppid, []).append(int(p.name))
    except OSError:
        continue
q = [root]
seen = {root}
found = False
while q:
    cur = q.pop(0)
    try:
        raw = (Path('/proc') / str(cur) / 'cmdline').read_bytes().rstrip(b'\0')
        argv = [os.fsdecode(x) for x in raw.split(b'\0')] if raw else []
    except OSError:
        argv = []
    if argv and os.path.basename(argv[0]) == 'codex-linux-sandbox':
        found = True
        break
    for nxt in children.get(cur, ()):
        if nxt not in seen:
            seen.add(nxt)
            q.append(nxt)
sys.exit(0 if found else 1)
PY
        then
          saw_linux_sandbox=1
          break
        fi
        kill -0 "$sandbox_pid" 2>/dev/null || break
        sleep 0.1
      done
    else
      sleep 0.3
    fi
    kill -0 "$sandbox_pid" 2>/dev/null \
      || fail "$harness ($version): real orphaned codex sandbox pid $sandbox_pid exited before lock check"
    if [ "$(uname -s)" = Linux ] && [ "$saw_linux_sandbox" -ne 1 ]; then
      fm_stop_process_group "$ACTIVE_LAUNCHER_PID" || true
      ACTIVE_LAUNCHER_PID=''
      fail "$harness ($version): real orphaned codex sandbox did not spawn codex-linux-sandbox before lock check"
    fi

    rc_sb_plain=0
    out_sb_plain=$(env -u FM_LOCK_RECEIPT -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
      bash "$LOCK_SH" 2>&1) || rc_sb_plain=$?
    rc_sb_rcpt=0
    out_sb_rcpt=$(env -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$harness" \
      FM_LOCK_RECEIPT="$receipt" bash "$LOCK_SH" 2>&1) || rc_sb_rcpt=$?
    fm_stop_process_group "$ACTIVE_LAUNCHER_PID" \
      || fail "$harness ($version): cleanup failed to terminate real sandbox group $ACTIVE_LAUNCHER_PID"
    ACTIVE_LAUNCHER_PID=''

    [ "$rc_sb_plain" -eq 0 ] \
      || fail "SANDBOX HELPER DRIFT: $harness ($version) orphaned real codex sandbox blocked plain acquire (rc=$rc_sb_plain out=$out_sb_plain)"
    [ "$rc_sb_rcpt" -eq 0 ] \
      || fail "SANDBOX HELPER DRIFT: $harness ($version) orphaned real codex sandbox blocked receipt re-adoption (rc=$rc_sb_rcpt out=$out_sb_rcpt)"
    [ "$(cat "$home/state/.lock-receipt" 2>/dev/null)" = "$receipt" ] \
      || fail "$harness ($version): receipt re-adoption with real codex sandbox did not restore .lock-receipt"
    note "$harness ($version): orphaned real codex sandbox (saw_linux_sandbox=$saw_linux_sandbox) allowed plain acquire and receipt re-adoption"
  fi

  note "$harness ($version): receipt_refusal='$out_receipt' plain_refusal='$out_plain'"
  pass "lock live main: $harness ($version) detected and refused competing acquires, then re-adopted after exit"
  CHECKED=$((CHECKED + 1))
done

[ "$CHECKED" -gt 0 ] || fail "no verified harness is installed here, so this run proved nothing"
[ -z "$SKIPPED" ] || note "unverified on this machine (not installed):$SKIPPED"
note "checked $CHECKED installed harness(es)"
echo FM_TEST_COMPLETE
