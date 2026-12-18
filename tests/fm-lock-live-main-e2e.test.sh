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
LAB_TOKEN="fm-lock-live-$$-$(basename "$LAB")"
ORIG_HOME=${HOME:-}
ORIG_MISE_DATA_DIR=${MISE_DATA_DIR:-${ORIG_HOME:+$ORIG_HOME/.local/share/mise}}
ORIG_MISE_CONFIG_DIR=${MISE_CONFIG_DIR:-${ORIG_HOME:+$ORIG_HOME/.config/mise}}
ORIG_MISE_TRUSTED=${MISE_TRUSTED_CONFIG_PATHS:-}
if [ -n "$ORIG_MISE_CONFIG_DIR" ]; then
  ORIG_MISE_TRUSTED="${ORIG_MISE_TRUSTED:+$ORIG_MISE_TRUSTED:}$ORIG_MISE_CONFIG_DIR"
  if [ -d "$ORIG_MISE_CONFIG_DIR" ]; then
    ORIG_MISE_CONFIG_REAL=$(cd "$ORIG_MISE_CONFIG_DIR" && pwd -P) || ORIG_MISE_CONFIG_REAL=
    if [ -n "$ORIG_MISE_CONFIG_REAL" ] && [ "$ORIG_MISE_CONFIG_REAL" != "$ORIG_MISE_CONFIG_DIR" ]; then
      ORIG_MISE_TRUSTED="$ORIG_MISE_TRUSTED:$ORIG_MISE_CONFIG_REAL"
    fi
  fi
fi
ACTIVE_LAUNCHER_PID=''
ACTIVE_TARPIT_PID=''

# Terminate any detached child process (for example opencode's setsid
# `serve --service` daemon) that carries this run's unique LAB_TOKEN.
# Never inspects or signals any process without exact FM_LOCK_LIVE_E2E_TOKEN.
cleanup_lab_processes() {
  [ -n "${LAB_TOKEN:-}" ] || return 0
  python3 - "$ROOT/bin" "$LAB_TOKEN" "$$" <<'PY'
import ctypes, os, signal, sys, time
from pathlib import Path

bin_dir, token, caller_pid = sys.argv[1], sys.argv[2], int(sys.argv[3])
sys.path.insert(0, bin_dir)
import fm_helm_process as processes

def list_pids():
    if sys.platform == 'linux':
        return [int(p.name) for p in Path('/proc').iterdir() if p.name.isdigit()]
    if sys.platform == 'darwin':
        libc = ctypes.CDLL(None, use_errno=True)
        libc.proc_listallpids.argtypes = [ctypes.c_void_p, ctypes.c_int]
        libc.proc_listallpids.restype = ctypes.c_int
        n = libc.proc_listallpids(None, 0)
        if n <= 0:
            return []
        buf = (ctypes.c_int * max(n * 2, 1024))()
        got = libc.proc_listallpids(buf, ctypes.sizeof(buf))
        return [buf[i] for i in range(max(got, 0)) if buf[i] > 0]
    return []

def read_env(pid):
    if sys.platform == 'linux':
        try:
            raw = (Path('/proc') / str(pid) / 'environ').read_bytes()
            return processes.pairs(raw.split(b'\0')) if raw and not raw.startswith(b'\0') else {}
        except OSError:
            return {}
    if sys.platform == 'darwin':
        try:
            _, env = processes.mac_args(pid)
            return env
        except OSError:
            return {}
    return {}

skip = {os.getpid(), caller_pid}
cur = os.getpid()
for _ in range(64):
    k = processes.kernel(cur)
    if not k or k['ppid'] <= 1 or k['ppid'] in skip:
        break
    cur = k['ppid']
    skip.add(cur)

uid = os.geteuid()
def find_matching():
    found = []
    for pid in list_pids():
        if pid in skip:
            continue
        k = processes.kernel(pid)
        if not k or k['uid'] != uid:
            continue
        if read_env(pid).get('FM_LOCK_LIVE_E2E_TOKEN') == token:
            found.append(pid)
    return found

victims = find_matching()
for sig, rounds in ((signal.SIGTERM, 10), (signal.SIGKILL, 20)):
    if not victims:
        break
    for pid in victims:
        try:
            os.kill(pid, sig)
        except OSError:
            pass
    for _ in range(rounds):
        time.sleep(0.1)
        victims = find_matching()
        if not victims:
            break

sys.exit(1 if victims else 0)
PY
}

cleanup_all() {
  local exit_rc=$? cleanup_rc=0
  if [ -n "${ACTIVE_LAUNCHER_PID:-}" ]; then
    fm_stop_process_group "$ACTIVE_LAUNCHER_PID" || cleanup_rc=1
    ACTIVE_LAUNCHER_PID=''
  fi
  if [ -n "${ACTIVE_TARPIT_PID:-}" ]; then
    fm_stop_process_group "$ACTIVE_TARPIT_PID" || cleanup_rc=1
    ACTIVE_TARPIT_PID=''
  fi
  cleanup_lab_processes || cleanup_rc=1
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

# Prepare and export an isolated per-launch vendor profile tree under LAB so
# probes, bare interactive harnesses, and orphaned helpers never write to the
# user's live HOME, XDG, or vendor profile directories. Call only inside a
# subshell.
export_isolated_profile_env() {  # <profile-dir>
  local p=$1
  mkdir -p "$p/config" "$p/data" "$p/state" "$p/cache" "$p/runtime" \
    "$p/codex" "$p/claude" "$p/pi" "$p/omp" "$p/grok" "$p/cursor" "$p/opencode" \
    "$p/agy" "$p/mise-state" "$p/mise-cache"
  chmod 0700 "$p/runtime"
  unset CLAUDE_CODE_SESSION_ID CLAUDE_PID CLAUDE_CODE_PLUGIN_DIRS \
    FM_LOCK_RECEIPT FM_TASK_ID FM_CONFIG_OVERRIDE FM_DATA_OVERRIDE \
    FM_PROJECTS_OVERRIDE FM_ROOT_OVERRIDE \
    AGY_LOGIN_REGISTRY ANTIGRAVITY_AGENT ANTIGRAVITY_CONVERSATION_ID \
    ANTIGRAVITY_CSRF_TOKEN ANTIGRAVITY_LS_ADDRESS ANTIGRAVITY_PROJECT_ID \
    ANTIGRAVITY_ROOT_CONVERSATION_ID ANTIGRAVITY_SOURCE_METADATA \
    ANTIGRAVITY_TRAJECTORY_ID
  export HOME="$p"
  export XDG_CONFIG_HOME="$p/config" XDG_DATA_HOME="$p/data"
  export XDG_STATE_HOME="$p/state" XDG_CACHE_HOME="$p/cache"
  export XDG_RUNTIME_DIR="$p/runtime"
  export CODEX_HOME="$p/codex" CLAUDE_CONFIG_DIR="$p/claude"
  export PI_CODING_AGENT_DIR="$p/pi" OMP_CODING_AGENT_DIR="$p/omp"
  export GROK_HOME="$p/grok" CURSOR_CONFIG_DIR="$p/cursor"
  export OPENCODE_CONFIG_DIR="$p/opencode" ANTIGRAVITY_APP_DATA_DIR="$p/agy"
  export MISE_STATE_DIR="$p/mise-state" MISE_CACHE_DIR="$p/mise-cache"
  export FM_LOCK_LIVE_E2E_TOKEN="$LAB_TOKEN" DISABLE_AUTOUPDATER=1
  [ -n "$ORIG_MISE_DATA_DIR" ] && export MISE_DATA_DIR="$ORIG_MISE_DATA_DIR"
  [ -n "$ORIG_MISE_CONFIG_DIR" ] && export MISE_CONFIG_DIR="$ORIG_MISE_CONFIG_DIR"
  [ -n "$ORIG_MISE_TRUSTED" ] && export MISE_TRUSTED_CONFIG_PATHS="$ORIG_MISE_TRUSTED"
}

resolve_harness_binary() {  # <harness>
  local harness=$1 candidate
  if [ "$harness" = cursor ]; then
    (
      [ -n "$ORIG_HOME" ] && PATH="$PATH:$ORIG_HOME/.local/bin"
      export PATH
      export_isolated_profile_env "$LAB/profile-probe-cursor"
      cd "$LAB" || exit 1
      fm_cursor_resolve_binary 2>/dev/null
    ) && return 0
    return 1
  fi
  candidate=$(command -v "$harness" 2>/dev/null || true)
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    printf '%s\n' "$candidate"
    return 0
  fi
  if [ "$harness" = kimi ] && [ -n "$ORIG_HOME" ] && [ -x "$ORIG_HOME/.kimi-code/bin/kimi" ]; then
    printf '%s\n' "$ORIG_HOME/.kimi-code/bin/kimi"
    return 0
  fi
  return 1
}

# Launch a bare harness in a detached PTY process group with no prompt (zero
# model tokens). Prints the launcher pid (whose pgid owns the harness tree).
start_bare_harness_pty() {  # <home> <cwd> <ready-file> <bin> [args...]
  local home=$1 cwd=$2 ready=$3 bin=$4 prof="$LAB/profile-bare-$HARNESS_HOLDER"
  shift 4
  rm -f "$ready"
  (
    export_isolated_profile_env "$prof"
    export FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$HARNESS_HOLDER"
    exec python3 - "$cwd" "$ready" "$bin" "$@" <<'PY'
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
  ) >/dev/null 2>&1 &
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

# Verify a real orphaned helper invocation of the current loop harness
# (HARNESS_NAME, HARNESS_VERSION, HARNESS_HOME, HARNESS_RECEIPT) carrying
# FM_HOME and FM_LOCK_HOLDER stays alive without spending tokens or touching
# live user profiles, and allows BOTH plain acquire (exit 0) and absent-receipt
# re-adoption (exit 0).
verify_live_helper_excluded() {  # <label> <hold-stdin:0|1> <expect-linux-sandbox:0|1> <bin> [args...]
  local label=$1 hold_stdin=$2 expect_lsb=$3 h_bin=$4
  shift 4
  local h=$HARNESS_NAME ver=$HARNESS_VERSION h_home=$HARNESS_HOME h_rcpt=$HARNESS_RECEIPT
  local h_wd="$LAB/helper-$h-$label" h_prof="$LAB/profile-helper-$h-$label" h_ready="$h_home/helper-$label.ready"
  local h_pid saw_lsb=0 rc_plain=0 out_plain rc_rcpt=0 out_rcpt
  local -a orphan_opts=(--pid-file)
  [ "$hold_stdin" -eq 1 ] && orphan_opts+=(--hold-stdin)
  mkdir -p "$h_wd"

  # Establish absent .lock-receipt before launching helper.
  env -u FM_LOCK_RECEIPT -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
    FM_HOME="$h_home" FM_STATE_OVERRIDE="$h_home/state" FM_LOCK_HOLDER="$h" \
    bash "$LOCK_SH" >/dev/null 2>&1 \
    || fail "$h ($ver) [$label]: setup receipt-less acquire failed"
  [ ! -e "$h_home/state/.lock-receipt" ] \
    || fail "$h ($ver) [$label]: setup acquire kept .lock-receipt"

  # Launch real orphaned helper under isolated scratch profile dirs with external
  # network/API blocked so zero tokens are spent and live user profiles stay untouched.
  # When CURSOR_API_ENDPOINT already points to our localhost tarpit, clear proxy
  # vars so Cursor's Node HTTP client connects directly to the local tarpit.
  h_pid=$(
    export_isolated_profile_env "$h_prof"
    if [ -n "${CURSOR_API_ENDPOINT:-}" ]; then
      unset HTTP_PROXY HTTPS_PROXY http_proxy https_proxy
    else
      export HTTP_PROXY=http://127.0.0.1:1 HTTPS_PROXY=http://127.0.0.1:1 NO_PROXY='127.0.0.1,localhost'
      export OPENAI_BASE_URL=http://127.0.0.1:1 ANTHROPIC_BASE_URL=http://127.0.0.1:1 XAI_BASE_URL=http://127.0.0.1:1
    fi
    fm_start_orphaned_process "${orphan_opts[@]}" "$h_home" "$h_wd" "$h_ready" "$h" "$h_bin" "$@"
  ) || fail "$h ($ver) [$label]: orphaned real helper failed to start"
  ACTIVE_LAUNCHER_PID=$h_pid

  if [ "$expect_lsb" -eq 1 ] && [ "$(uname -s)" = Linux ]; then
    for _ in $(seq 1 40); do
      if python3 - "$h_pid" <<'PY'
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
        saw_lsb=1
        break
      fi
      kill -0 "$h_pid" 2>/dev/null || break
      sleep 0.1
    done
    if [ "$saw_lsb" -ne 1 ]; then
      fm_stop_process_group "$ACTIVE_LAUNCHER_PID" || true
      ACTIVE_LAUNCHER_PID=''
      fail "$h ($ver) [$label]: real orphaned codex sandbox did not spawn codex-linux-sandbox"
    fi
  else
    # Let the binary finish exec/startup (e.g. mise shim, Node wrapper, PR_SET_DUMPABLE=0).
    sleep 1.0
  fi

  kill -0 "$h_pid" 2>/dev/null \
    || fail "$h ($ver) [$label]: orphaned real helper pid $h_pid exited before lock check"

  out_plain=$(env -u FM_LOCK_RECEIPT -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
    FM_HOME="$h_home" FM_STATE_OVERRIDE="$h_home/state" FM_LOCK_HOLDER="$h" \
    bash "$LOCK_SH" 2>&1) || rc_plain=$?
  out_rcpt=$(env -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID \
    FM_HOME="$h_home" FM_STATE_OVERRIDE="$h_home/state" FM_LOCK_HOLDER="$h" \
    FM_LOCK_RECEIPT="$h_rcpt" bash "$LOCK_SH" 2>&1) || rc_rcpt=$?
  # Confirm helper was STILL alive after both lock checks so the pass cannot be vacuous.
  local alive_after=0
  kill -0 "$h_pid" 2>/dev/null && alive_after=1
  fm_stop_process_group "$ACTIVE_LAUNCHER_PID" \
    || fail "$h ($ver) [$label]: cleanup failed to terminate helper group $ACTIVE_LAUNCHER_PID"
  ACTIVE_LAUNCHER_PID=''
  cleanup_lab_processes \
    || fail "$h ($ver) [$label]: cleanup failed to terminate detached helper children"

  [ "$alive_after" -eq 1 ] \
    || fail "$h ($ver) [$label]: orphaned real helper exited during lock check (vacuous pass prevented)"
  [ "$rc_plain" -eq 0 ] \
    || fail "HELPER EXCLUSION DRIFT: $h ($ver) [$label] blocked plain acquire (rc=$rc_plain out=$out_plain)"
  [ "$rc_rcpt" -eq 0 ] \
    || fail "HELPER EXCLUSION DRIFT: $h ($ver) [$label] blocked receipt re-adoption (rc=$rc_rcpt out=$out_rcpt)"
  [ "$(cat "$h_home/state/.lock-receipt" 2>/dev/null)" = "$h_rcpt" ] \
    || fail "$h ($ver) [$label]: receipt re-adoption did not restore .lock-receipt"
  if [ "$saw_lsb" -eq 1 ]; then
    note "$h ($ver): orphaned real helper [$label] allowed plain acquire and receipt re-adoption (saw_linux_sandbox=1)"
  else
    note "$h ($ver): orphaned real helper [$label] allowed plain acquire and receipt re-adoption"
  fi
}

# Start a localhost-only TCP tarpit (zero external traffic) for cursor-agent -p,
# which connects to CURSOR_API_ENDPOINT before reading stdin. Prints "<pid> <port>".
start_local_tarpit() {  # <port-file>
  local port_file=$1 tpid i=0 port
  rm -f "$port_file"
  python3 - "$port_file" <<'PY' >/dev/null 2>&1 &
import os, signal, socket, sys, time
os.setsid()
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.bind(('127.0.0.1', 0))
srv.listen(8)
with open(sys.argv[1], 'w') as fh:
    fh.write(f'{srv.getsockname()[1]}\n')
conns = []
def stop(*_):
    for c in conns:
        try: c.close()
        except OSError: pass
    try: srv.close()
    except OSError: pass
    os._exit(0)
signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
while True:
    try:
        c, _ = srv.accept()
        conns.append(c)
    except OSError:
        time.sleep(0.1)
PY
  tpid=$!
  while [ "$i" -lt 100 ] && [ ! -s "$port_file" ]; do sleep 0.05; i=$((i + 1)); done
  [ -s "$port_file" ] || { fm_stop_process_group "$tpid" || true; return 1; }
  port=$(tr -d ' \n' < "$port_file")
  printf '%s %s\n' "$tpid" "$port"
}

CHECKED=0
SKIPPED=

for harness in claude codex opencode pi omp agy cursor grok kimi; do
  if ! bin_path=$(resolve_harness_binary "$harness"); then
    SKIPPED="$SKIPPED $harness"
    note "skip: $harness is not installed on this machine, so live lock detection is unverified here"
    continue
  fi

  version=$(
    export_isolated_profile_env "$LAB/profile-version-$harness"
    cd "$LAB" || exit 1
    "$bin_path" --version 2>/dev/null | head -1 | tr -d '\r'
  ) || version=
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
  cleanup_lab_processes \
    || fail "$harness ($version): cleanup failed to terminate detached background children"

  # Token-free live helper drift guards: every installed harness's non-interactive
  # or sandbox helper mode runs orphaned carrying FM_HOME and FM_LOCK_HOLDER and
  # must allow both plain acquire (exit 0) and absent-receipt re-adoption (exit 0).
  HARNESS_NAME=$harness
  HARNESS_VERSION=$version
  HARNESS_HOME=$home
  HARNESS_RECEIPT=$receipt
  case "$harness" in
    claude)
      verify_live_helper_excluded "claude-print" 1 0 "$bin_path" -p
      ;;
    codex)
      verify_live_helper_excluded "codex-exec" 1 0 \
        "$bin_path" exec -s workspace-write --ephemeral -
      verify_live_helper_excluded "codex-review" 1 0 \
        "$bin_path" review -
      if [ "$(uname -s)" = Darwin ]; then
        verify_live_helper_excluded "codex-sandbox" 0 0 \
          "$bin_path" sandbox macos -- sleep 60
      else
        verify_live_helper_excluded "codex-sandbox" 0 1 \
          "$bin_path" sandbox -- sleep 60
      fi
      ;;
    opencode)
      verify_live_helper_excluded "opencode-run" 1 0 "$bin_path" run
      ;;
    pi)
      verify_live_helper_excluded "pi-print" 1 0 \
        "$bin_path" -p --mode json --no-extensions
      ;;
    omp)
      verify_live_helper_excluded "omp-print" 1 0 "$bin_path" -p
      ;;
    agy)
      # If agy is wrapped by a stdin-buffering launcher, invoke sibling agy.vendor
      # so --input-format stream-json blocks directly on the vendor binary's stdin.
      agy_helper_bin=$bin_path
      if [ -x "$(dirname "$bin_path")/agy.vendor" ]; then
        agy_helper_bin="$(dirname "$bin_path")/agy.vendor"
      elif command -v agy.vendor >/dev/null 2>&1; then
        agy_helper_bin=$(command -v agy.vendor)
      fi
      verify_live_helper_excluded "agy-print" 1 0 \
        "$agy_helper_bin" -p "" --input-format stream-json --output-format stream-json
      ;;
    cursor)
      tarpit_info=$(start_local_tarpit "$home/cursor-tarpit.port") \
        || fail "$harness ($version): failed to start localhost tarpit for cursor -p check"
      ACTIVE_TARPIT_PID=${tarpit_info%% *}
      tarpit_port=${tarpit_info##* }
      CURSOR_API_KEY=dummy-zero-token-live-guard CURSOR_API_ENDPOINT="http://127.0.0.1:$tarpit_port" \
        verify_live_helper_excluded "cursor-print" 1 0 \
        "$bin_path" -p --trust --sandbox enabled --output-format text
      fm_stop_process_group "$ACTIVE_TARPIT_PID" \
        || fail "$harness ($version): cleanup failed to stop localhost tarpit"
      ACTIVE_TARPIT_PID=''
      ;;
    grok)
      verify_live_helper_excluded "grok-print" 1 0 "$bin_path" -p
      XAI_API_KEY=dummy-zero-token-live-guard \
        verify_live_helper_excluded "grok-agent" 1 0 "$bin_path" agent stdio
      ;;
  esac

  note "$harness ($version): receipt_refusal='$out_receipt' plain_refusal='$out_plain'"
  pass "lock live main: $harness ($version) detected and refused competing acquires, then re-adopted after exit"
  CHECKED=$((CHECKED + 1))
done

[ "$CHECKED" -gt 0 ] || fail "no verified harness is installed here, so this run proved nothing"
[ -z "$SKIPPED" ] || note "unverified on this machine (not installed):$SKIPPED"
note "checked $CHECKED installed harness(es)"
echo FM_TEST_COMPLETE
