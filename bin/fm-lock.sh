#!/usr/bin/env bash
# Acquire or inspect the per-home firstmate session lock.
#
# Line 1 of state/.lock is the owner: holder:<name>, written for a caller that
# sets FM_LOCK_HOLDER=<name>. Only a named holder acquires. An unnamed run of
# this script exits 1 and changes nothing; a legacy pid line left by an older
# build is refused while that pid is a live verified harness, and claimed once
# it is dead or not a harness. Readers that still need a pid on line 1 are
# inert under a named holder: task leases, the supervision host and
# bin/fm-supervision-handoff.sh off omp (#5138); the Pi primary's park proof and the
# omp primary's park proof and Cursor primary's extension and park proofs (#5137);
# the OpenCode primary's watch-arm
# ownership check (.opencode/plugins/fm-primary-watch-arm.js); and
# bin/fm-live-lab.sh's primary and mate checks.
#
# The trusted Claude session id (fm_session_lock_trusted_session_id in
# bin/fm-session-lock-lib.sh) is recorded beside the lock in
# state/.lock-session, a sidecar written only here and only under the claim
# lock: refreshed on every acquisition, removed when the acquiring session
# proves no trusted id, and left byte-identical when it already names that id.
#
# A named holder: with FM_LOCK_HOLDER=<name> set (letters, digits, dot,
# underscore, dash), acquisition claims line 1 as holder:<name> under the
# claim lock. A free, emptied or stale line 1, or this same name, is claimed
# and the sidecar is published or cleared as above; a live harness pid or
# another name is refused and nothing changes. The two-mains guard refuses
# every caller that is not the recorded holder with "main is held by <name>;
# read-only". A refusal because the prior session's startup sweep holds the
# claim lock exits 75: wait and retry rather than treating main as taken. A
# name never expires; only release clears it. Two runs under one name both
# pass.
#
# Usage: FM_LOCK_HOLDER=<name> fm-lock.sh
#                             acquire; exit 1 unless ownership is verified
#        fm-lock.sh status    print holder and liveness; always exits 0.
#                             A held lock is not proof the holder is consuming
#                             wakes. Machine-readable lock fields live on
#                             fm-inbox.sh ready, from the same inspect helper.
#        FM_LOCK_HOLDER=<name> fm-lock.sh release
#                             under the claim lock, remove state/.lock,
#                             state/.lock-session and state/.lock-receipt only
#                             when line 1 is holder:<name>; otherwise exit 1,
#                             changing nothing. Successful release renames
#                             the one-line holder record to .lock-released;
#                             acquisition clears that record under the claim
#                             lock before publishing a new claim. This lets
#                             the Claude turn-end guard recognize deliberate
#                             shutdown by the same holder, not mere lock loss.
#
# Launch handoff (both require FM_LOCK_HOLDER=<name>):
#   FM_LOCK_HOLDER=<name> fm-lock.sh reserve --absent-only
#     Under the claim mutex, refuse ANY existing lock pathname (including
#     empty/stale files, directories and dangling symlinks); otherwise claim
#     line 1 and clear the trusted sidecar. stdout is exactly one receipt:
#     v1:<32 lowercase hex digits>.
#     Reserve never waits for the mutex: exit 75 means busy, retry.
#   FM_LOCK_HOLDER=<name> fm-lock.sh handoff-legacy --expect-file <identity>
#     Non-waiting conditional reservation of a pre-receipt named claim, under
#     the same claim mutex. <identity> is dev:ino:ctime_ns:mtime_ns:size from
#     the caller's observed file stat (Python os.stat_result fields st_dev,
#     st_ino, st_ctime_ns, st_mtime_ns, st_size). The caller must have observed
#     exactly the bytes "holder:<name>\n" and no .lock-receipt pathname.
#     Require that exact identity and content, no receipt pathname, and regular
#     non-symlink, single-link lock/session files (session may be absent).
#     On a match, keep the holder claimed, clear the old trusted session and
#     print a fresh v1 receipt exactly as reserve does, without a free gap.
#     Exit 74 on any claim/path mismatch; 75 on a busy mutex; 64 on bad input.
#   FM_LOCK_RECEIPT=<receipt> on ordinary acquisition or release
#     Wait for the claim mutex exactly as ordinary acquisition does, then, only
#     while holding it, require the holder AND receipt to match. Acquisition
#     publishes the adopting caller's trusted sidecar with the ordinary
#     ordering and keeps the receipt through startup and re-checks; release
#     removes the claim only on a match. No missing claim is reclaimed.
#     When ordinary acquisition (not release, and not a state/.helm managed
#     home) finds a regular matching holder:<name> lock with an absent
#     state/.lock-receipt pathname, it checks live same-home verified harnesses
#     outside its own ancestry (bin/fm_helm_process.py + fm_harness_pid_alive);
#     if proven to be the sole live main, it re-adopts its receipt into
#     state/.lock-receipt instead of locking itself out read-only. Another live
#     main, a different or unsafe receipt pathname, or an unreadable process
#     inventory still refuses (exit 74) unchanged.
# Exit 64 means invalid arguments/holder/receipt; 73 means reserve found an
# existing lock pathname; 74 means a receipt/legacy operation found a missing,
# changed, unsafe or foreign claim; 1 means publication/I/O failure. Refusals
# (64/73/74/75) leave lock and sidecar untouched.
# The receipt is a cooperative claim identity, not authentication or process
# liveness proof. It is stored in state/.lock-receipt; state/.lock keeps its
# existing one-line holder format (startup consumers compare the whole file).
# Without FM_LOCK_RECEIPT, ordinary acquire still rewrites the one-line lock
# and invalidates any stale receipt when no other live main holds the home;
# when state/.lock-receipt is present and another live main runs for the home
# (or process inspection fails closed), an external receipt-less acquire is
# refused read-only without deleting the receipt. Ordinary release still checks
# only name.
# Consumers must carry FM_LOCK_RECEIPT through session startup/re-checks and
# independently confirm the launched process; a receipt alone proves no liveness.
#
# After a verified acquisition (the re-check a named holder runs before each
# drain, spawn or merge), a home with config/detector-notify (one argument per
# line) gets one row through that command when the hung-forwarder detector's
# beat is stale (bin/fm-forwarder-detector-lib.sh). It never changes the exit.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
LOCK="$STATE/.lock"
LOCK_SESSION="$STATE/.lock-session"
LOCK_RECEIPT="$STATE/.lock-receipt"
LOCK_RELEASED="$STATE/.lock-released"

# Harness identity (FM_HARNESS_RE, holder liveness, trusted session id) is owned
# by the shared session-lock lib so the Claude Stop auto-arm applies the exact
# same identity contract.
# shellcheck source=bin/fm-path-lib.sh
. "$SCRIPT_DIR/fm-path-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"

if [ "${1:-}" = "status" ]; then
  fm_session_lock_inspect "$STATE"
  case "$FM_LOCK_INSPECT_STATE" in
    free) echo "lock: free" ;;
    unreadable) echo "lock: unreadable" ;;
    held)
      if [ -n "$FM_LOCK_INSPECT_HOLDER" ]; then
        echo "lock: held by $FM_LOCK_INSPECT_HOLDER"
      else
        echo "lock: held by live harness pid $FM_LOCK_INSPECT_PID"
      fi
      ;;
    *) echo "lock: stale (pid $FM_LOCK_INSPECT_PID dead or not a harness)" ;;
  esac
  exit 0
fi

OP=${1:-}
RECEIPT_API=0
RESERVATION=0
READOPT_RECEIPT=0
OTHER_LIVE_MAIN_PID=
LEGACY_IDENTITY=
HELM_CLAIM_VALUE=
RECEIPT=
case "$OP" in
  handoff-legacy)
    RECEIPT_API=1
    RESERVATION=1
    if [ "$#" -ne 3 ] || [ "$2" != --expect-file ] ||
       [[ ! "$3" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-9]+:[0-9]+$ ]] ||
       [ -n "${FM_LOCK_RECEIPT:-}" ]; then
      echo "error: usage: fm-lock.sh handoff-legacy --expect-file dev:ino:ctime_ns:mtime_ns:size (without FM_LOCK_RECEIPT)" >&2
      exit 64
    fi
    LEGACY_IDENTITY=$3
    ;;
  reserve)
    RECEIPT_API=1
    RESERVATION=1
    if [ "$#" -ne 2 ] || [ "$2" != --absent-only ]; then
      echo "error: usage: fm-lock.sh reserve --absent-only" >&2
      exit 64
    fi
    ;;
  *)
    if [ -n "${FM_LOCK_RECEIPT:-}" ]; then
      RECEIPT_API=1
      RECEIPT=$FM_LOCK_RECEIPT
      if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$OP" != release ]; }; then
        echo "error: receipt-aware ordinary operations take no arguments or release" >&2
        exit 64
      fi
    fi
    ;;
esac
if [ "$RECEIPT_API" -eq 1 ]; then
  if [ "$RESERVATION" -eq 0 ] && [[ ! "$RECEIPT" =~ ^v1:[0-9a-f]{32}$ ]]; then
    echo "error: receipt must be v1: followed by 32 lowercase hexadecimal digits" >&2
    exit 64
  fi
  case "${FM_LOCK_HOLDER:-}" in
    ''|*[!A-Za-z0-9._-]*)
      echo "error: receipt operations need a valid FM_LOCK_HOLDER" >&2
      exit 64 ;;
  esac
fi

HOLDER_NAME=${FM_LOCK_HOLDER:-}
if [ -z "$HOLDER_NAME" ]; then
  if [ "${1:-}" = "release" ]; then
    echo "error: release needs FM_LOCK_HOLDER set to the holder's name; nothing released" >&2
  elif held=$(fm_session_lock_recorded_holder "$STATE"); then
    # The two-mains guard, read without the claim lock: nothing is written.
    echo "error: main is held by $held; read-only" >&2
  else
    echo "error: acquiring the session lock needs FM_LOCK_HOLDER set to this session's holder name; nothing changed; operate read-only until resolved" >&2
  fi
  exit 1
fi
RELEASE=0
[ "${1:-}" = "release" ] && RELEASE=1
case "$HOLDER_NAME" in
  *[!A-Za-z0-9._-]*)
    echo "error: FM_LOCK_HOLDER must be letters, digits, dot, underscore or dash; operate read-only until resolved" >&2
    exit 1
    ;;
esac
me="holder:$HOLDER_NAME"
fm_state_dir_create "$STATE" 2>/dev/null || {
  echo "error: cannot create session-lock state directory $STATE; operate read-only until resolved" >&2
  exit 1
}
probe=$(mktemp "$STATE/.lock-write.XXXXXX" 2>/dev/null) || {
  echo "error: cannot write session lock; operate read-only until resolved" >&2
  exit 1
}
rm -f "$probe" 2>/dev/null || {
  echo "error: cannot clean session-lock publication probe; operate read-only until resolved" >&2
  exit 1
}
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
CLAIM_LOCK="$STATE/.lock.acquire"
CLAIM_LOCK_HELD=0
# PHASE 0: committed/none. 1: sidecar mutated, line 1 not written. 2: line 1 written, not verified.
# KIND 0: no backup. 1: restore $LOCK_SESSION_PREV. 2: sidecar was absent.
LOCK_SESSION_PHASE=0
LOCK_SESSION_KIND=0
LOCK_SESSION_PREV="$STATE/.lock-session.prev"
LOCK_LINE_PRE=
RECEIPT_PHASE=0
RECEIPT_KIND=0
RECEIPT_PREV="$STATE/.lock-receipt.prev"
release_claim_lock() {
  if [ "$CLAIM_LOCK_HELD" -eq 1 ]; then
    fm_lock_release "$CLAIM_LOCK"
    CLAIM_LOCK_HELD=0
  fi
}
restore_uncommitted_lock_session() {
  case "$LOCK_SESSION_PHASE" in
    1)
      case "$LOCK_SESSION_KIND" in
        1) mv -f "$LOCK_SESSION_PREV" "$LOCK_SESSION" 2>/dev/null || true ;;
        2) rm -f "$LOCK_SESSION" "$LOCK_SESSION_PREV" 2>/dev/null || true ;;
      esac
      ;;
    2) rm -f "$LOCK_SESSION" "$LOCK_SESSION_PREV" 2>/dev/null || true ;;
  esac
  LOCK_SESSION_PHASE=0
  LOCK_SESSION_KIND=0
}
commit_lock_session() {
  LOCK_SESSION_PHASE=0
  LOCK_SESSION_KIND=0
  rm -f "$LOCK_SESSION_PREV" 2>/dev/null || true
}
restore_uncommitted_receipt() {
  case "$RECEIPT_PHASE" in
    1)
      case "$RECEIPT_KIND" in
        1) mv -f "$RECEIPT_PREV" "$LOCK_RECEIPT" 2>/dev/null || true ;;
        2) rm -f "$LOCK_RECEIPT" "$RECEIPT_PREV" 2>/dev/null || true ;;
      esac
      ;;
    2) rm -f "$LOCK_RECEIPT" "$RECEIPT_PREV" 2>/dev/null || true ;;
  esac
}
on_lock_exit() {
  restore_uncommitted_receipt
  restore_uncommitted_lock_session
  [ -n "$LOCK_LINE_PRE" ] && rm -f "$LOCK_LINE_PRE"
  release_claim_lock
}
trap on_lock_exit EXIT
trap 'exit 1' HUP INT TERM

remember_lock_session() {
  [ "$LOCK_SESSION_PHASE" -eq 0 ] || return 0
  if [ -e "$LOCK_SESSION" ] || [ -L "$LOCK_SESSION" ]; then
    rm -f "$LOCK_SESSION_PREV" 2>/dev/null || true
    cp -P "$LOCK_SESSION" "$LOCK_SESSION_PREV" 2>/dev/null || return 1
    LOCK_SESSION_KIND=1
  else
    LOCK_SESSION_KIND=2
  fi
  LOCK_SESSION_PHASE=1
}

# Record the trusted session id beside the lock, or remove a sidecar that no
# trusted id backs. Called only while the claim lock is held. A sidecar already
# naming this id is left untouched, so a same-session confirmation keeps it
# byte-identical.
publish_lock_session() {
  local trusted recorded tmp
  trusted=
  if [ "$RESERVATION" -eq 0 ]; then
    if [ -n "$HELM_CLAIM_VALUE" ]; then
      # Validated under the claim mutex from the owned native event journal;
      # never synthesize vendor identity environment for the legacy resolver.
      trusted=$HELM_CLAIM_VALUE
    else
      trusted=$(fm_session_lock_trusted_session_id) || trusted=
    fi
  fi
  if [ -n "$trusted" ]; then
    if recorded=$(fm_session_lock_recorded_session_id "$STATE") && [ "$recorded" = "$trusted" ]; then
      return 0
    fi
    remember_lock_session || return 1
    tmp=$(mktemp "$STATE/.lock-session.XXXXXX" 2>/dev/null) || return 1
    if ! { printf '%s\n' "$trusted" > "$tmp" && mv -f "$tmp" "$LOCK_SESSION"; } 2>/dev/null; then
      rm -f "$tmp" 2>/dev/null
      return 1
    fi
    return 0
  fi
  if [ -e "$LOCK_SESSION" ] || [ -L "$LOCK_SESSION" ]; then
    remember_lock_session || return 1
    rm -f "$LOCK_SESSION" 2>/dev/null || return 1
  fi
  return 0
}

publish_lock_session_or_die() {
  publish_lock_session && return 0
  echo "error: cannot record the session identity beside the lock; operate read-only until resolved" >&2
  exit 1
}

# Ordinary claims invalidate prior receipts, including same-name acquisitions.
# Conditional adoption keeps its matching receipt untouched. Reserve and
# sole-main absent-receipt re-adoption publish the receipt before line 1, with
# the same rollback boundary as the trusted sidecar.
publish_lock_receipt() {
  local tmp write_receipt=0
  if [ "$RESERVATION" -eq 1 ] || [ "$READOPT_RECEIPT" -eq 1 ]; then
    write_receipt=1
  fi
  [ "$write_receipt" -eq 1 ] || [ "$RECEIPT_API" -eq 0 ] || return 0
  if [ -e "$LOCK_RECEIPT" ] || [ -L "$LOCK_RECEIPT" ]; then
    cp -P "$LOCK_RECEIPT" "$RECEIPT_PREV" 2>/dev/null || return 1
    RECEIPT_KIND=1
  else
    [ "$write_receipt" -eq 1 ] || return 0
    RECEIPT_KIND=2
  fi
  RECEIPT_PHASE=1
  if [ "$write_receipt" -eq 1 ]; then
    tmp=$(mktemp "$STATE/.lock-receipt.XXXXXX" 2>/dev/null) || return 1
    if ! { printf '%s\n' "$RECEIPT" > "$tmp" && mv -f "$tmp" "$LOCK_RECEIPT"; } 2>/dev/null; then
      rm -f "$tmp" 2>/dev/null || true
      return 1
    fi
  else
    rm -f "$LOCK_RECEIPT" 2>/dev/null || return 1
  fi
}

# Return 0 (and set OTHER_LIVE_MAIN_PID) when another live verified harness
# carrying FM_LOCK_HOLDER for this state directory exists outside this call's
# ancestry (and outside any child subtree of this call's own verified live
# main harness, such as MCP servers spawned by Claude); return 1 when proven
# absent; return 2 when process inspection is unavailable or unreadable
# (callers fail closed).
# Reuses bin/fm_helm_process.py (kernel argv/env/ancestry),
# bin/fm_path_identity.py (folder identity), and bin/fm-session-lock-lib.sh's
# fm_harness_pid_alive (and FM_HARNESS_RE / FM_HARNESS_NAMES).
other_live_main_exists() {
  local pids pid self_anc rc=0 harness_names
  OTHER_LIVE_MAIN_PID=
  harness_names=$(printf '%s\n' "${FM_HARNESS_NAMES[@]}")
  pids=$(python3 - "$SCRIPT_DIR" "$STATE" "$$" "$FM_HARNESS_RE" "$harness_names" <<'PY'
import os
import re
import subprocess
import sys

script_dir, target_state, caller_pid_raw, harness_re_raw, harness_names_raw = sys.argv[1:6]
sys.path.insert(0, script_dir)
try:
    import fm_helm_process as processes
    from fm_path_identity import same_folder
except Exception:
    sys.exit(2)

if sys.platform not in ('linux', 'darwin'):
    sys.exit(2)

harness_re = re.compile(harness_re_raw)
harness_parts = set(harness_names_raw.splitlines()) | {'cursor-agent'}
interp_re = re.compile(r'^(?:node|bun|python|agent|MainThread)(?:[0-9._-].*)?$')
version_re = re.compile(r'^v?[0-9]+\.[0-9]+')


def maybe_harness(comm):
    base = os.path.basename(comm).lstrip('-')
    if harness_re.search(base) or interp_re.match(base) or version_re.match(base):
        return True
    return any(part in harness_parts for part in comm.split('/'))


def is_claude_print(comm, argv):
    rest = argv[1:]
    if '--' in rest:
        rest = rest[:rest.index('--')]
    if not any(flag in rest for flag in ('-p', '--print')):
        return False
    head = [comm] + argv[:2]
    return any('claude' in os.path.basename(word).lower()
               or 'claude' in word.split('/') for word in head)


def state_for(pid, env):
    if env.get('FM_STATE_OVERRIDE'):
        return env['FM_STATE_OVERRIDE']
    if env.get('FM_HOME'):
        return os.path.join(env['FM_HOME'], 'state')
    if env.get('FM_ROOT_OVERRIDE'):
        return os.path.join(env['FM_ROOT_OVERRIDE'], 'state')
    try:
        return os.path.join(processes.cwd(pid), 'state')
    except OSError:
        if processes.kernel(pid) is None:
            return ''
        sys.exit(2)


try:
    owner_uid = os.geteuid()
    caller_pid = int(caller_pid_raw)
    ancestors = {os.getpid(), caller_pid}
    cur = caller_pid
    seen = set()
    while cur and cur not in seen and len(seen) < 128:
        seen.add(cur)
        ancestors.add(cur)
        info = processes.kernel(cur)
        cur = info['ppid'] if info else None

    out = subprocess.check_output(['ps', '-axo', 'pid=,uid=,comm='],
                                  text=True, timeout=5)
    seen_pids = set()
    comm_by_pid = {}
    rows = []
    for line in out.splitlines():
        if not line.strip():
            continue
        parts = line.split(None, 2)
        if len(parts) != 3 or not parts[0].isdigit() \
                or not parts[1].removeprefix('-').isdigit():
            sys.exit(2)
        pid, uid, comm = int(parts[0]), int(parts[1]), parts[2].strip()
        seen_pids.add(pid)
        if uid == owner_uid:
            comm_by_pid[pid] = comm
            if pid not in ancestors and maybe_harness(comm):
                rows.append((pid, comm))
    if caller_pid not in seen_pids and os.getpid() not in seen_pids:
        sys.exit(2)

    manager = [False]

    def read_process(pid):
        try:
            return processes.process(pid)
        except OSError:
            if manager[0] is False:
                manager[0] = processes.user_manager(owner_uid) if sys.platform == 'linux' else None
            if processes.root_created(pid, manager[0]):
                return None
            sys.exit(2)

    self_home_ancestors = []
    for apid in sorted(ancestors - {os.getpid(), caller_pid}):
        acomm = comm_by_pid.get(apid)
        if not acomm or not maybe_harness(acomm):
            continue
        item = read_process(apid)
        if not item or item['uid'] != owner_uid:
            continue
        env = item['env']
        if not env.get('FM_LOCK_HOLDER') or env.get('FM_TASK_ID'):
            continue
        if same_folder(state_for(apid, env), target_state):
            self_home_ancestors.append(apid)

    for pid, comm in rows:
        item = read_process(pid)
        if not item or item['uid'] != owner_uid:
            continue
        env = item['env']
        if not env.get('FM_LOCK_HOLDER') or env.get('FM_TASK_ID'):
            continue
        if not same_folder(state_for(pid, env), target_state):
            continue
        if is_claude_print(comm, item['argv']):
            continue
        self_anc = 0
        for apid in self_home_ancestors:
            if processes.ancestor(apid, pid):
                self_anc = apid
                break
        print(f'{pid} {self_anc}')
except (OSError, ValueError, subprocess.SubprocessError):
    sys.exit(2)
PY
) || rc=$?
  [ "$rc" -eq 0 ] || return 2
  while IFS=' ' read -r pid self_anc; do
    [ -n "$pid" ] || continue
    fm_harness_pid_alive "$pid" || continue
    if [ "${self_anc:-0}" != "0" ] && fm_harness_pid_alive "$self_anc"; then
      continue
    fi
    OTHER_LIVE_MAIN_PID=$pid
    return 0
  done <<< "$pids"
  return 1
}

# Take the claim lock. When the prior session's bounded startup sweep holds it,
# refuse with exit 75 so that refusal reads as wait-and-retry rather than as
# another owner. A reservation never waits: it exits 75 on any contention.
take_claim_lock() {
  local sweep_pid
  if ! fm_lock_try_acquire "$CLAIM_LOCK"; then
    if [ "$RESERVATION" -eq 1 ]; then
      echo "error: session claim mutex is busy; retry the reservation" >&2
      exit 75
    fi
    sweep_pid=$(sed -n 's/^pid=//p' "$STATE/.startup-network.status" 2>/dev/null | tail -1)
    if [ -n "${FM_LOCK_HELD_PID:-}" ] && [ "$FM_LOCK_HELD_PID" = "$sweep_pid" ]; then
      echo "error: the prior session's bounded startup sweep is finishing; wait and retry once it releases the fleet lock" >&2
      exit 75
    fi
    fm_lock_acquire_wait "$CLAIM_LOCK"
  fi
  CLAIM_LOCK_HELD=1
  # Managed coordinators carry a receipt AND a kernel/ancestry binding. Check
  # under the existing claim mutex so a same-name caller cannot invalidate it.
  if [ -e "$STATE/.helm" ] || [ -L "$STATE/.helm" ]; then
    HELM_CLAIM_VALUE=$(python3 "$SCRIPT_DIR/fm_helm.py" lock-check --operation "${OP:-acquire}") || exit 74
  fi
}

# The two-mains guard: a lock already held by a named holder refuses every
# caller that is not that holder. Read under the claim lock.
refuse_other_holder() {
  local held
  held=$(fm_session_lock_recorded_holder "$STATE") || return 0
  [ "$held" = "$HOLDER_NAME" ] && return 0
  echo "error: main is held by $held; read-only" >&2
  exit 1
}

# Under the claim lock: a free lock, a hand-cleared or stale line 1, or this
# holder's own name is claimed; another name or a legacy pid line naming a live
# harness is refused and nothing changes.
named_claim_check_or_refuse() {
  local recorded other_rc
  [ -e "$LOCK" ] || [ -L "$LOCK" ] || return 0
  if [ ! -f "$LOCK" ] || [ -L "$LOCK" ]; then
    echo "error: session lock is not a regular file; operate read-only until resolved" >&2
    exit 1
  fi
  recorded=$(head -n 1 "$LOCK" 2>/dev/null) || {
    echo "error: session lock is unreadable; operate read-only until resolved" >&2
    exit 1
  }
  refuse_other_holder
  if [ "$recorded" = "$me" ]; then
    if [ -e "$LOCK_RECEIPT" ] || [ -L "$LOCK_RECEIPT" ]; then
      other_rc=0
      other_live_main_exists || other_rc=$?
      if [ "$other_rc" -eq 0 ]; then
        echo "error: main is held by $HOLDER_NAME (live receipt owner pid $OTHER_LIVE_MAIN_PID); read-only" >&2
        exit 1
      elif [ "$other_rc" -ne 1 ]; then
        echo "error: main is held by $HOLDER_NAME (receipt present; cannot verify no other live main exists); read-only" >&2
        exit 1
      fi
    fi
    return 0
  fi
  if fm_harness_pid_alive "$recorded"; then
    refuse_live_owner "$recorded"
  fi
  return 0
}

refuse_live_owner() {  # <recorded-pid>
  local recorded
  if recorded=$(fm_session_lock_recorded_session_id "$STATE"); then
    echo "error: another live firstmate session holds the lock (pid $1, session $recorded); operate read-only until resolved" >&2
  else
    echo "error: another live firstmate session holds the lock (pid $1); operate read-only until resolved" >&2
  fi
  exit 1
}

# Only called while holding the ordinary claim mutex. O_NOFOLLOW and the fd
# stat bind the read to the observed regular file, not a symlink target. The
# timestamps also reject in-place rewrites and immediate inode reuse.
legacy_claim_check() {
  python3 - "$LOCK" "$LOCK_SESSION" "$LOCK_RECEIPT" "$LEGACY_IDENTITY" "$me" <<'PY'
import os
import stat
import sys

lock, session, receipt, identity, holder = sys.argv[1:]
try:
    if os.path.lexists(receipt):
        raise ValueError("receipt present")
    for path in (lock, session):
        if path == session and not os.path.lexists(path):
            continue
        s = os.lstat(path)
        if not stat.S_ISREG(s.st_mode) or s.st_nlink != 1:
            raise ValueError("unsafe claim pathname")
    fd = os.open(lock, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as claim:
        s = os.fstat(claim.fileno())
        current = f"{s.st_dev}:{s.st_ino}:{s.st_ctime_ns}:{s.st_mtime_ns}:{s.st_size}"
        expected = (holder + "\n").encode("ascii")
        if current != identity or claim.read(len(expected) + 1) != expected:
            raise ValueError("legacy claim changed")
except (OSError, ValueError):
    sys.exit(1)
PY
}

# Receipt checks belong inside the same mutex as ordinary claims. In
# particular, never check a receipt before a potentially waiting acquisition.
if [ "$RECEIPT_API" -eq 1 ]; then
  take_claim_lock
  if [ "$RESERVATION" -eq 1 ]; then
    if [ "$OP" = handoff-legacy ]; then
      if ! legacy_claim_check; then
        echo "error: legacy session claim no longer matches the observation; nothing changed" >&2
        exit 74
      fi
    elif [ -e "$LOCK" ] || [ -L "$LOCK" ]; then
      echo "error: session lock pathname already exists; nothing reserved" >&2
      exit 73
    fi
    if [ -n "$HELM_CLAIM_VALUE" ]; then
      # The guarded pre-exec journal durably chose this nonce before minting.
      # Only its exact live kernel/ancestry can obtain it from lock-check.
      RECEIPT=$HELM_CLAIM_VALUE
      if [[ ! "$RECEIPT" =~ ^v1:[0-9a-f]{32}$ ]]; then
        echo "error: invalid planned helm receipt" >&2
        exit 74
      fi
    else
      RECEIPT=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
      if [[ ! "$RECEIPT" =~ ^[0-9a-f]{32}$ ]]; then
        echo "error: cannot generate claim receipt" >&2
        exit 1
      fi
      RECEIPT="v1:$RECEIPT"
    fi
  else
    if [ ! -f "$LOCK" ] || [ -L "$LOCK" ] ||
       ! recorded=$(cat "$LOCK" 2>/dev/null) || [ "$recorded" != "$me" ]; then
      echo "error: session claim no longer matches holder and receipt; nothing changed" >&2
      exit 74
    fi
    if [ -e "$LOCK_RECEIPT" ] || [ -L "$LOCK_RECEIPT" ]; then
      if [ ! -f "$LOCK_RECEIPT" ] || [ -L "$LOCK_RECEIPT" ] ||
         ! recorded=$(cat "$LOCK_RECEIPT" 2>/dev/null) || [ "$recorded" != "$RECEIPT" ]; then
        echo "error: session claim no longer matches holder and receipt; nothing changed" >&2
        exit 74
      fi
    elif [ "$RELEASE" -eq 1 ]; then
      echo "error: session claim no longer matches holder and receipt; nothing changed" >&2
      exit 74
    else
      other_rc=0
      other_live_main_exists || other_rc=$?
      if [ "$other_rc" -eq 0 ]; then
        echo "error: session claim no longer matches holder and receipt (another live main pid $OTHER_LIVE_MAIN_PID holds this home); nothing changed" >&2
        exit 74
      elif [ "$other_rc" -ne 1 ]; then
        echo "error: session claim no longer matches holder and receipt (cannot verify no other live main exists); nothing changed" >&2
        exit 74
      fi
      READOPT_RECEIPT=1
    fi
  fi
fi

# Release, under the claim lock: only the named holder recorded on line 1 may
# clear the lock and its sidecar; anything else exits 1 and changes nothing.
if [ "$RELEASE" -eq 1 ]; then
  [ "$CLAIM_LOCK_HELD" -eq 1 ] || take_claim_lock
  if ! held=$(fm_session_lock_recorded_holder "$STATE") || [ "$held" != "$HOLDER_NAME" ]; then
    echo "error: the session lock is not held by $HOLDER_NAME; nothing released" >&2
    exit 1
  fi
  if ! rm -f "$LOCK_RECEIPT" 2>/dev/null ||
     ! rm -f "$LOCK_SESSION" 2>/dev/null || ! rm -f "$LOCK_RELEASED" 2>/dev/null ||
     ! mv -f "$LOCK" "$LOCK_RELEASED" 2>/dev/null; then
    echo "error: cannot clear the session lock; operate read-only until resolved" >&2
    exit 1
  fi
  release_claim_lock
  echo "lock released: holder $HOLDER_NAME"
  exit 0
fi

if [ "$RECEIPT_API" -eq 0 ]; then
  take_claim_lock
  named_claim_check_or_refuse
fi

# Revoke the deliberate-shutdown exception before publishing any new claim.
if ! rm -f "$LOCK_RELEASED" 2>/dev/null; then
  echo "error: cannot write session lock; operate read-only until resolved" >&2
  exit 1
fi

# The sidecar goes first: this holder beside a previous session's id would let
# that session's resume own this lock. If the sidecar changes before line 1 is
# written, a failure restores the previous sidecar. If line 1 is written but
# not yet verified, a failure removes the sidecar. After line 1 verifies as
# this holder, a later signal leaves the published pair in place.
publish_lock_session_or_die
if ! publish_lock_receipt; then
  echo "error: cannot publish or invalidate the claim receipt" >&2
  exit 1
fi
if [ -f "$LOCK" ]; then
  LOCK_LINE_PRE=$(mktemp "$STATE/.lock.pre.XXXXXX") || {
    echo "error: cannot write session lock; operate read-only until resolved" >&2
    exit 1
  }
  if ! cp "$LOCK" "$LOCK_LINE_PRE" 2>/dev/null; then
    echo "error: cannot write session lock; operate read-only until resolved" >&2
    exit 1
  fi
fi
LOCK_SESSION_PHASE=2
[ "$RECEIPT_KIND" -eq 0 ] || RECEIPT_PHASE=2
if ! { printf '%s\n' "$me" > "$LOCK"; } 2>/dev/null; then
  lock_unchanged=0
  if [ -n "$LOCK_LINE_PRE" ] && cmp -s "$LOCK_LINE_PRE" "$LOCK"; then
    lock_unchanged=1
  elif [ -z "$LOCK_LINE_PRE" ] && [ ! -e "$LOCK" ] && [ ! -L "$LOCK" ]; then
    lock_unchanged=1
  fi
  if [ "$lock_unchanged" -eq 1 ]; then
    [ "$RECEIPT_KIND" -eq 0 ] || RECEIPT_PHASE=1
    if [ "$LOCK_SESSION_KIND" -ne 0 ]; then
      LOCK_SESSION_PHASE=1
    else
      LOCK_SESSION_PHASE=0
    fi
  fi
  echo "error: cannot write session lock; operate read-only until resolved" >&2
  exit 1
fi
written=$(cat "$LOCK" 2>/dev/null) || {
  echo "error: cannot verify session lock ownership; operate read-only until resolved" >&2
  exit 1
}
if [ ! -f "$LOCK" ] || [ -L "$LOCK" ] || [ "$written" != "$me" ]; then
  echo "error: session lock ownership verification failed; operate read-only until resolved" >&2
  exit 1
fi
commit_lock_session
RECEIPT_PHASE=0
[ "$RECEIPT_KIND" -eq 0 ] || rm -f "$RECEIPT_PREV" 2>/dev/null || true
release_claim_lock
if [ "$RESERVATION" -eq 1 ]; then
  printf '%s\n' "$RECEIPT"
  exit 0
fi
echo "lock acquired: holder $HOLDER_NAME"
# The re-check also watches the hung-forwarder detector: one row per stale
# detector beat to the command in config/detector-notify, if the home has one.
# shellcheck source=bin/fm-forwarder-detector-lib.sh
. "$SCRIPT_DIR/fm-forwarder-detector-lib.sh"
if fm_detector_notify_load "$FM_HOME/config/detector-notify"; then
  fm_detector_beat_check "${FM_DETECTOR_NOTIFY[@]}"
fi
