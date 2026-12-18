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
# name never expires; only release clears it. Non-competing runs under one name
# (re-checks inside the sole live main, matching-receipt checks, or runs when
# no live main harness holds the home) pass; a competing acquire without a
# matching state/.lock-receipt outside a live main harness (or from a second
# live main harness) is refused read-only.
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
#   FM_LOCK_HOLDER=<name> FM_LOCK_RECEIPT=<old-receipt> fm-lock.sh handoff-receipt
#     Non-waiting conditional rotation of an existing receipt-backed named claim
#     (non-helm homes only), under the same claim mutex. Requires regular
#     non-symlink, single-link lock/receipt/session files matching both holder
#     and <old-receipt>. On a match, keeps the holder claimed, clears the old
#     trusted session, publishes a fresh v1 receipt, and prints it on stdout.
#     Exit 74 on any claim/path/helm mismatch; 75 on a busy mutex; 64 on bad input.
#   FM_LOCK_RECEIPT=<receipt> on ordinary acquisition or release
#     Wait for the claim mutex exactly as ordinary acquisition does, then, only
#     while holding it, require the holder AND receipt to match. Acquisition
#     publishes the adopting caller's trusted sidecar with the ordinary
#     ordering and keeps the receipt through startup and re-checks; release
#     removes the claim only on a match. No missing claim is reclaimed.
#     When ordinary acquisition (not release, and not a state/.helm managed
#     home) finds a regular matching holder:<name> lock with an absent
#     state/.lock-receipt pathname, it inspects the kernel process table for
#     live same-home verified harnesses (bin/fm_helm_process.py +
#     fm_harness_process_matches), excluding only the caller's own innermost
#     live main harness and non-interactive/sandbox helper subprocesses (such
#     as codex exec/e/review/sandbox, codex-linux-sandbox, omp worker daemons
#     and -p/--print, claude/pi/cursor-agent -p/--print, agy -p/--print/--prompt/
#     --bg-updater and non-interactive subcommands (e.g. login/usage/models),
#     opencode run / serve --stdio|--service, and grok -p/--single/--prompt-file/
#     --prompt-json/agent); if proven to be the sole live main, it re-adopts its
#     receipt into state/.lock-receipt instead of locking itself out read-only.
#     Another live main (including a parent/child nested main), a different or
#     unsafe receipt pathname, or unreadable kernel process inspection (including
#     an uninspectable verified or ambiguous harness) still refuses (exit 74)
#     unchanged; an uninspectable process showing no structural sign of being a
#     Firstmate harness does not block acquisition.
# Exit 64 means invalid arguments/holder/receipt; 73 means reserve found an
# existing lock pathname; 74 means a receipt/legacy operation found a missing,
# changed, unsafe or foreign claim; 1 means publication/I/O failure. Refusals
# (64/73/74/75) leave lock and sidecar untouched.
# The receipt is a cooperative claim identity, not authentication or process
# liveness proof. It is stored in state/.lock-receipt; state/.lock keeps its
# existing one-line holder format (startup consumers compare the whole file).
# Without FM_LOCK_RECEIPT, ordinary acquire still rewrites the one-line lock
# and invalidates any stale receipt when no other live main holds the home;
# whenever another live main runs for the home (whether state/.lock-receipt is
# present or absent) or kernel process inspection fails closed, a competing
# receipt-less acquire is refused read-only without changing state/.lock,
# state/.lock-session, or state/.lock-receipt. Ordinary release still checks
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
PRIOR_RECEIPT=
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
  handoff-receipt)
    RECEIPT_API=1
    RESERVATION=1
    if [ "$#" -ne 1 ] || [[ ! "${FM_LOCK_RECEIPT:-}" =~ ^v1:[0-9a-f]{32}$ ]]; then
      echo "error: usage: FM_LOCK_RECEIPT=v1:<32-hex> fm-lock.sh handoff-receipt" >&2
      exit 64
    fi
    PRIOR_RECEIPT=$FM_LOCK_RECEIPT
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

# Return 0 (and set OTHER_LIVE_MAIN_PID) when another live verified main
# harness carrying FM_LOCK_HOLDER for this state directory exists beyond this
# call's own innermost live main harness; return 1 when proven absent; return 2
# when kernel process inspection itself fails or an uninspectable process shows
# structural signs of being a verified or ambiguous harness (callers fail
# closed). An uninspectable process whose readable structural facts (owner UID,
# kernel comm, argv, exe, and cwd when argv is absent) show no sign of being a
# harness does not block the lock.
# Reads the kernel process table directly (Linux /proc, macOS proc_listallpids)
# via bin/fm_helm_process.py and bin/fm_path_identity.py, and classifies each
# candidate's kernel-read comm/argv/exe through the single owner
# fm_harness_process_matches in bin/fm-session-lock-lib.sh with zero extra ps
# calls.
fm_unreadable_argv_ambiguous_base() {  # <name-or-path>
  local base
  base=$(basename -- "$1")
  base=${base#-}
  case "$base" in
    *[Nn][Oo][Dd][Ee]*|*[Pp][Yy][Tt][Hh][Oo][Nn]*|*[Bb][Uu][Nn]*|[Aa][Gg][Ee][Nn][Tt]|[Mm]ain[Tt]hread)
      return 0 ;;
  esac
  [[ "$base" =~ ^[vV]?[0-9]+\.[0-9]+ ]]
}

fm_unreadable_argv_ambiguous_comm() {  # <comm> [exe]
  local comm=$1 exe=${2:-}
  [ -n "$comm" ] || return 0
  fm_unreadable_argv_ambiguous_base "$comm" && return 0
  [ -n "$exe" ] && fm_unreadable_argv_ambiguous_base "$exe" && return 0
  return 1
}

other_live_main_exists() {
  local scan_out rc=0 tag pid rank has_argv_field has_argv comm argv0 script_field script_arg exe_field exe cwd_field cwd_in_home args_field args saw_end=0
  local matched_harness
  local self_main='' self_rank=999999
  local -a live_pids=()
  OTHER_LIVE_MAIN_PID=
  scan_out=$(python3 - "$SCRIPT_DIR" "$STATE" "$$" <<'PY'
import ctypes
import errno
import os
from pathlib import Path
import struct
import sys
import time

script_dir, target_state, caller_pid_raw = sys.argv[1:4]
sys.path.insert(0, script_dir)
try:
    import fm_helm_process as processes
    from fm_path_identity import same_folder
except Exception:
    sys.exit(2)

if sys.platform not in ('linux', 'darwin'):
    sys.exit(2)


def clean_field(value):
    return str(value).replace('\t', ' ').replace('\r', ' ').replace('\n', ' ')


def interpreter_script_index(argv):
    skip_next = False
    after_dd = False
    for idx, tok in enumerate(argv[1:], 1):
        if skip_next:
            skip_next = False
            continue
        if not after_dd:
            if tok in ('-c', '-m', '-e', '--eval', '-p', '--print'):
                return -1
            if tok in ('-W', '-X', '-r', '--require', '--import', '--loader', '--conditions'):
                skip_next = True
                continue
            if tok == '--':
                after_dd = True
                continue
            if tok.startswith('-'):
                continue
        return idx
    return -1


def interpreter_script_arg(argv):
    idx = interpreter_script_index(argv)
    return argv[idx] if idx >= 0 else ''


def is_linux_setgid_nondumpable(pid):
    if sys.platform != 'linux':
        return False
    try:
        proc = Path('/proc') / str(pid)
        gids = [line.split()[1:] for line in (proc / 'status').read_bytes().splitlines()
                if line.startswith(b'Gid:')]
        if len(gids) != 1 or len(gids[0]) != 4:
            return False
        rgid, egid, sgid, _ = (int(x) for x in gids[0])
        if egid == rgid and sgid == rgid:
            return False
        return (proc / 'environ').stat().st_uid == 0
    except OSError:
        return False


def kernel_pids():
    if sys.platform == 'linux':
        return [int(entry.name) for entry in Path('/proc').iterdir()
                if entry.name.isdigit()]
    libc = ctypes.CDLL(None, use_errno=True)
    libc.proc_listallpids.argtypes = [ctypes.c_void_p, ctypes.c_int]
    libc.proc_listallpids.restype = ctypes.c_int
    count = libc.proc_listallpids(None, 0)
    if count <= 0:
        raise OSError('proc_listallpids count failed')
    cap = max(count * 2, 1024)
    for _ in range(4):
        buf = (ctypes.c_int * cap)()
        got = libc.proc_listallpids(buf, ctypes.sizeof(buf))
        if got <= 0:
            raise OSError('proc_listallpids failed')
        if got < cap:
            return [buf[i] for i in range(got) if buf[i] > 0]
        cap *= 2
    raise OSError('proc_listallpids overflow')


def kernel_comm(pid, fallback):
    if sys.platform == 'linux':
        try:
            text = (Path('/proc') / str(pid) / 'comm').read_text(errors='replace').strip()
            if text:
                return text
        except OSError:
            pass
        return fallback
    try:
        info = processes.BsdInfo()
        libc = ctypes.CDLL(None)
        size = libc.proc_pidinfo(pid, 3, ctypes.c_uint64(0),
                                 ctypes.byref(info), ctypes.sizeof(info))
        if size == ctypes.sizeof(info):
            for raw in (info.name, info.comm):
                text = os.fsdecode(raw).rstrip('\0').strip()
                if text:
                    return text
    except OSError:
        pass
    return fallback


def kernel_exe(pid):
    if sys.platform == 'linux':
        try:
            return os.readlink(f'/proc/{pid}/exe').removesuffix(' (deleted)')
        except OSError:
            return ''
    try:
        libc = ctypes.CDLL(None)
        libc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        libc.proc_pidpath.restype = ctypes.c_int
        buf = ctypes.create_string_buffer(4096)
        got = libc.proc_pidpath(pid, buf, ctypes.sizeof(buf))
        if got > 0:
            return os.fsdecode(buf.raw[:got]).rstrip('\0')
    except (OSError, AttributeError):
        pass
    return ''


def parse_linux_cmdline(raw):
    trimmed = raw.rstrip(b'\0')
    if not trimmed:
        return []
    argv = [os.fsdecode(v) for v in trimmed.split(b'\0')]
    if not argv or not argv[0]:
        return []
    return argv


def parse_linux_env(raw):
    if not raw:
        return {}
    if raw.startswith(b'\0'):
        return None
    try:
        return processes.pairs(raw.split(b'\0'))
    except OSError:
        return None


def mac_args_split(pid):
    libc = ctypes.CDLL(None, use_errno=True)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err) if err else 'kernel process arguments unavailable')
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err) if err else 'kernel process arguments unavailable')
    raw = buf.raw[:size.value]
    if len(raw) < 4:
        raise OSError('short kernel process arguments')
    argc = struct.unpack('=i', raw[:4])[0]
    exec_raw, sep, rest = raw[4:].partition(b'\0')
    values = rest.lstrip(b'\0').split(b'\0')
    if not sep or argc < 1 or len(values) <= argc:
        raise OSError('invalid kernel argument count')
    argv = [os.fsdecode(v) for v in values[:argc]]
    try:
        env = processes.pairs(values[argc:])
    except OSError:
        env = None
    return argv, env, os.fsdecode(exec_raw)


CODEX_VALUE_FLAGS = frozenset((
    '-c', '--config', '--enable', '--disable', '--remote',
    '--remote-auth-token-env', '--env', '-i', '--image',
    '-m', '--model', '--local-provider', '-p', '--profile',
    '-s', '--sandbox', '-C', '--cd', '--add-dir', '-a', '--ask-for-approval',
))
CODEX_MULTI_VALUE_FLAGS = frozenset(('-i', '--image'))
CLAUDE_VALUE_FLAGS = frozenset((
    '--add-dir', '--agent', '--agents', '--allowedTools', '--allowed-tools',
    '--append-system-prompt', '--autocompact', '--betas', '--debug-file',
    '--disallowedTools', '--disallowed-tools', '--effort', '--fallback-model',
    '--file', '--from-pr', '--input-format', '--json-schema', '--max-budget-usd',
    '--max-turns', '--mcp-config', '--model', '--name', '--output-format',
    '--permission-mode', '--plugin-dir', '--session-id', '--setting-sources',
    '--settings', '--system-prompt', '--system-prompt-file', '--tools',
))
AGY_VALUE_FLAGS = frozenset((
    '--add-dir', '--agent', '--conversation', '--effort', '--hub-port',
    '--input-format', '--json-schema', '--log-file', '--mode', '--model',
    '--output-format', '--print-timeout', '--project', '-i', '--prompt-interactive',
    '-r', '--resume', '--settings',
))
PI_VALUE_FLAGS = frozenset((
    '--provider', '--model', '--api-key', '--system-prompt',
    '--append-system-prompt', '--mode', '--session', '--session-id', '--fork',
    '--session-dir', '--name', '-n', '--models', '--tools', '--thinking',
    '-e', '--extension', '--skill', '--prompt-template', '--theme',
))
OMP_VALUE_FLAGS = frozenset((
    '--model', '--smol', '--slow', '--plan', '--goal', '--prewalk-into',
    '--plan-yolo-into', '--provider', '--api-key', '--system-prompt',
    '--system-prompt-template', '--append-system-prompt', '--profile', '--alias',
    '--cwd', '--mode', '--config', '--add-dir', '--restore', '--session-dir',
    '--models', '--tools', '--thinking', '--service-tier', '-e', '--extension',
))
CURSOR_VALUE_FLAGS = frozenset((
    '--api-key', '--api-key-file', '-H', '--header', '-e', '--endpoint',
    '--output-format', '--mode', '--model', '--sandbox', '--workspace',
    '--add-dir', '--plugin-dir',
))
OPENCODE_VALUE_FLAGS = frozenset((
    '--server', '--session', '-s', '--prompt', '--log-level', '--completions',
    '-m', '--model',
))
OPENCODE_SERVE_VALUE_FLAGS = frozenset((
    '--hostname', '--port', '--cors', '--completions', '--log-level',
))
GROK_VALUE_FLAGS = frozenset((
    '--add-dir', '--agent', '--agents', '--allow', '--allowedTools',
    '--allowed-tools', '--cwd', '--debug-file', '--deny', '--disallowedTools',
    '--disallowed-tools', '--json-schema', '--leader-socket', '-m', '--model',
    '--max-turns', '--output-format', '--permission-mode', '--reasoning-effort',
    '--effort', '--rules', '-s', '--session-id', '--sandbox', '--system-prompt',
    '--system-prompt-file', '--system-prompt-override', '--tools',
    '--worktree-ref', '--ref',
))
GROK_OPT_VALUE_FLAGS = frozenset(('-r', '--resume', '-w', '--worktree'))
HELPER_BASENAME_MAP = {
    'codex-linux-sandbox': 'codex-sandbox',
    'codex-linux-san': 'codex-sandbox',
    'claude': 'claude',
    'codex': 'codex',
    'cursor-agent': 'cursor',
    'pi': 'pi',
    'pi-signed': 'pi',
    'omp': 'omp',
    'agy': 'agy',
    'agy.vendor': 'agy',
    'opencode': 'opencode',
    'opencode.exe': 'opencode',
    'grok': 'grok',
    'grok-native': 'grok',
}
HELPER_PATH_COMPONENT_MAP = (
    ('claude', 'claude'),
    ('claude-code', 'claude'),
    ('codex', 'codex'),
    ('codex-cli', 'codex'),
    ('pi-coding-agent', 'pi'),
    ('oh-my-pi', 'omp'),
    ('opencode', 'opencode'),
    ('opencode-ai', 'opencode'),
    ('grok', 'grok'),
    ('grok-cli', 'grok'),
    ('agy', 'agy'),
)


def is_bare_interpreter(value):
    base = os.path.basename(value).lower().lstrip('-')
    return any(tok in base for tok in ('node', 'python', 'bun'))


def has_cli_flag(args, target_flags, prefix_flags=(), value_flags=()):
    skip_next = False
    for tok in args:
        if skip_next:
            skip_next = False
            continue
        if tok == '--':
            return False
        if tok in target_flags or any(tok.startswith(p) for p in prefix_flags):
            return True
        if tok.startswith('-') and '=' not in tok and tok in value_flags:
            skip_next = True
    return False


def first_subcommand_with_index(args, value_flags, multi_value_flags=(), optional_value_flags=()):
    skip_next = False
    skip_multi = False
    skip_opt = False
    for idx, tok in enumerate(args):
        if skip_next:
            skip_next = False
            continue
        if tok == '--':
            return '', -1
        if tok.startswith('-'):
            skip_multi = False
            skip_opt = False
            if '=' not in tok:
                if tok in multi_value_flags:
                    skip_next = True
                    skip_multi = True
                elif tok in value_flags:
                    skip_next = True
                elif tok in optional_value_flags:
                    skip_opt = True
            continue
        if skip_multi:
            continue
        if skip_opt:
            skip_opt = False
            continue
        return tok, idx
    return '', -1


def first_subcommand(args, value_flags, multi_value_flags=(), optional_value_flags=()):
    return first_subcommand_with_index(args, value_flags, multi_value_flags, optional_value_flags)[0]


def cursor_entrypoint_index(args):
    # Real cursor-agent execs its bundled Node binary with leading Node flags
    # (e.g. --disable-sigusr1 --use-system-ca) followed by
    # .../cursor-agent/versions/<ver>/index.js before the CLI arguments.
    for idx, tok in enumerate(args):
        if tok == '--':
            return -1
        if tok.startswith('-'):
            continue
        if '/cursor-agent/versions/' in tok:
            return idx
        return -1
    return -1


def classify_helper_harness(comm, argv0, script_arg, exe, cursor_entry_idx):
    primary = (script_arg, comm, exe) if script_arg else (argv0, comm, exe)
    for w in primary:
        if not w:
            continue
        base = os.path.basename(w).lower().lstrip('-')
        if base in HELPER_BASENAME_MAP:
            return HELPER_BASENAME_MAP[base]
        stem, ext = os.path.splitext(base)
        if ext in ('.js', '.mjs', '.cjs', '.py') and stem in HELPER_BASENAME_MAP:
            return HELPER_BASENAME_MAP[stem]
    if cursor_entry_idx >= 0:
        return 'cursor'
    for w in primary:
        if not w:
            continue
        if '/cursor-agent/versions/' in w:
            return 'cursor'
    if argv0 and '/' in argv0:
        try:
            real_a0 = os.path.realpath(argv0)
        except OSError:
            real_a0 = ''
        if real_a0 and (os.path.basename(real_a0) == 'cursor-agent'
                        or '/cursor-agent/versions/' in real_a0):
            return 'cursor'
    for w in primary:
        if not w:
            continue
        parts = set(w.split('/'))
        for comp, name in HELPER_PATH_COMPONENT_MAP:
            if comp in parts:
                return name
    for w in (argv0, comm):
        if w and 'claude' in os.path.basename(w).lower():
            return 'claude'
    return ''


def is_helper_subprocess(comm, argv, exe=''):
    if not argv:
        return False
    raw_pre_dd = argv[1:argv.index('--')] if '--' in argv[1:] else argv[1:]
    if '__omp_worker_daemon' in raw_pre_dd[:2]:
        return True
    script_arg = ''
    if is_bare_interpreter(argv[0]):
        script_idx = interpreter_script_index(argv)
        if script_idx < 0:
            return False
        script_arg = argv[script_idx]
        harness_args = argv[script_idx + 1:]
    else:
        harness_args = argv[1:]
    pre_dd = harness_args[:harness_args.index('--')] if '--' in harness_args else harness_args
    if '__omp_worker_daemon' in pre_dd[:2]:
        return True
    cursor_entry_idx = -1 if script_arg else cursor_entrypoint_index(harness_args)
    kind = classify_helper_harness(comm, argv[0], script_arg, exe, cursor_entry_idx)
    if not kind:
        return False
    if kind == 'codex-sandbox':
        return True
    if kind == 'codex':
        if has_cli_flag(harness_args, ('--apply-seccomp-then-exec', '--sandbox-policy-cwd'),
                        ('--sandbox-policy-cwd=',), CODEX_VALUE_FLAGS):
            return True
        return first_subcommand(harness_args, CODEX_VALUE_FLAGS, CODEX_MULTI_VALUE_FLAGS) in (
            'exec', 'e', 'review', 'sandbox',
        )
    if kind == 'claude':
        return has_cli_flag(harness_args, ('-p', '--print'), (), CLAUDE_VALUE_FLAGS)
    if kind == 'agy':
        if has_cli_flag(harness_args, ('-p', '--print', '--prompt', '--bg-updater'),
                        ('-p=', '--print=', '--prompt='), AGY_VALUE_FLAGS):
            return True
        return first_subcommand(harness_args, AGY_VALUE_FLAGS) in (
            'login', 'logout', 'models', 'usage', 'help', 'update', 'changelog',
            'mcp', 'plugin', 'plugins',
        )
    if kind == 'pi':
        return has_cli_flag(harness_args, ('-p', '--print'), (), PI_VALUE_FLAGS)
    if kind == 'omp':
        return has_cli_flag(harness_args, ('-p', '--print'), (), OMP_VALUE_FLAGS)
    if kind == 'cursor':
        cursor_args = harness_args[cursor_entry_idx + 1:] if cursor_entry_idx >= 0 else harness_args
        return has_cli_flag(cursor_args, ('-p', '--print'), (), CURSOR_VALUE_FLAGS)
    if kind == 'opencode':
        sub, sub_idx = first_subcommand_with_index(harness_args, OPENCODE_VALUE_FLAGS)
        if sub == 'run':
            return True
        if sub == 'serve' and sub_idx >= 0:
            return has_cli_flag(
                harness_args[sub_idx + 1:], ('--stdio', '--service'), (),
                OPENCODE_SERVE_VALUE_FLAGS,
            )
        return False
    if kind == 'grok':
        if has_cli_flag(harness_args, ('-p', '--single', '--prompt-file', '--prompt-json'),
                        ('--single=', '--prompt-file=', '--prompt-json='), GROK_VALUE_FLAGS):
            return True
        return first_subcommand(harness_args, GROK_VALUE_FLAGS, (), GROK_OPT_VALUE_FLAGS) == 'agent'
    return False


def cwd_matches_target(pid):
    if sys.platform != 'linux':
        return False
    try:
        proc_cwd = str(Path('/proc', str(pid), 'cwd').resolve(strict=True))
    except OSError:
        return False
    return same_folder(os.path.join(proc_cwd, 'state'), target_state)


try:
    owner_uid = os.geteuid()
    caller_pid = int(caller_pid_raw)
    self_py_pid = os.getpid()
    chain_rank = {}
    cur = caller_pid
    rank = 0
    while cur and cur not in chain_rank and rank < 128:
        chain_rank[cur] = rank
        rank += 1
        info = processes.kernel(cur)
        cur = info['ppid'] if info else None

    all_pids = kernel_pids()
    pid_set = set(all_pids)
    if caller_pid not in pid_set and self_py_pid not in pid_set:
        sys.exit(2)

    manager = [False]

    def safe_kernel(pid):
        try:
            return processes.kernel(pid)
        except OSError:
            if sys.platform == 'linux' and not (Path('/proc') / str(pid)).exists():
                return None
            time.sleep(0.02)
            return processes.kernel(pid)

    def can_skip_unreadable(pid):
        if sys.platform != 'linux':
            return False
        if manager[0] is False:
            manager[0] = processes.user_manager(owner_uid)
        try:
            return processes.root_created(pid, manager[0]) or is_linux_setgid_nondumpable(pid)
        except OSError:
            return False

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
            if safe_kernel(pid) is None:
                return ''
            return None

    def read_proc_fields(pid, k):
        if sys.platform == 'linux':
            proc = Path('/proc') / str(pid)
            for attempt in range(3):
                try:
                    raw_cmd = (proc / 'cmdline').read_bytes()
                except (FileNotFoundError, ProcessLookupError):
                    return None
                except OSError:
                    argv = []
                else:
                    argv = parse_linux_cmdline(raw_cmd)
                try:
                    raw_env = (proc / 'environ').read_bytes()
                except (FileNotFoundError, ProcessLookupError):
                    return None
                except OSError:
                    env = None
                else:
                    env = parse_linux_env(raw_env)
                comm = kernel_comm(pid, '')
                exe = kernel_exe(pid)
                after = safe_kernel(pid)
                if not after or not processes.same(k, after):
                    return None
                # On Linux, a process in do_exit() after exit_mm() or mid-execve
                # momentarily exposes an empty cmdline before becoming a zombie
                # or finishing exec; re-check briefly so exiting transients are
                # never misclassified as persistent empty-argv processes.
                if not argv and attempt + 1 < 3:
                    time.sleep(0.05)
                    continue
                return argv, env, exe, comm
            return [], None, '', ''
        for attempt in range(3):
            try:
                argv, env, exec_path = mac_args_split(pid)
                comm = kernel_comm(pid, '')
                exe = exec_path or kernel_exe(pid)
                after = safe_kernel(pid)
                if not after or not processes.same(k, after):
                    return None
                return argv, env, exe, comm
            except OSError as err:
                after = safe_kernel(pid)
                if not after or not processes.same(k, after):
                    return None
                if err.errno in (errno.EPERM, errno.EACCES):
                    break
                if err.errno == errno.ESRCH:
                    return None
                if attempt + 1 < 3:
                    time.sleep(0.05)
        comm = kernel_comm(pid, '')
        exe = kernel_exe(pid)
        after = safe_kernel(pid)
        if not after or not processes.same(k, after):
            return None
        return [], None, exe, comm

    def read_env_only(pid, k):
        if sys.platform == 'linux':
            try:
                raw_env = (Path('/proc') / str(pid) / 'environ').read_bytes()
            except OSError:
                return None
            try:
                after = safe_kernel(pid)
            except OSError:
                return None
            if not after or not processes.same(k, after):
                return None
            return parse_linux_env(raw_env)
        try:
            _, env, _ = mac_args_split(pid)
            after = safe_kernel(pid)
        except OSError:
            return None
        if not after or not processes.same(k, after):
            return None
        return env

    def ancestor_fm_env(pid, k):
        # Positive-only same-session ancestor attribution: can confirm an
        # uninspectable harness belongs to target_state (to report its PID),
        # never exonerate one (a child may unset FM_TASK_ID or change FM_HOME).
        cur_anc = k['ppid']
        seen_anc = {pid}
        hops = 0
        while cur_anc and cur_anc > 1 and cur_anc not in seen_anc and hops < 16:
            seen_anc.add(cur_anc)
            hops += 1
            try:
                anc_k = safe_kernel(cur_anc)
            except OSError:
                break
            if not anc_k or anc_k['uid'] != owner_uid or anc_k['sid'] != k['sid']:
                break
            anc_env = read_env_only(cur_anc, anc_k)
            if anc_env:
                if anc_env.get('FM_TASK_ID') or anc_env.get('FM_LOCK_HOLDER'):
                    return anc_env
                # A readable non-empty ancestor without FM_TASK_ID or
                # FM_LOCK_HOLDER cannot pass down an older ancestor's values.
                break
            cur_anc = anc_k['ppid']
        return None

    def emit(tag, pid, k, argv, exe, comm, has_argv, cwd_in_home=False):
        if tag == 'UNATTRIBUTED':
            after = safe_kernel(pid)
            if not after or not processes.same(k, after):
                return
        comm_val = comm or (argv[0] if has_argv else exe)
        if has_argv and is_helper_subprocess(comm_val, argv, exe):
            return
        argv0 = argv[0] if has_argv else exe
        script_arg = interpreter_script_arg(argv) if has_argv else ''
        args_str = clean_field(' '.join(argv)) if has_argv else ''
        r = chain_rank.get(pid, -1)
        print('\t'.join((
            tag,
            str(pid),
            str(r),
            'H:' + ('1' if has_argv else '0'),
            'C:' + clean_field(comm_val),
            'A:' + clean_field(argv0),
            'S:' + clean_field(script_arg),
            'E:' + clean_field(exe),
            'D:' + ('1' if cwd_in_home else '0'),
            'G:' + args_str,
        )))

    for pid in all_pids:
        if pid == self_py_pid or pid == caller_pid:
            continue
        try:
            k = safe_kernel(pid)
        except OSError:
            if sys.platform == 'linux':
                try:
                    st = (Path('/proc') / str(pid)).stat()
                except (FileNotFoundError, ProcessLookupError):
                    continue
                except OSError:
                    pass
                else:
                    if st.st_uid != owner_uid:
                        continue
            if can_skip_unreadable(pid):
                continue
            sys.exit(2)
        if not k or k['uid'] != owner_uid:
            continue
        obs = read_proc_fields(pid, k)
        if obs is None:
            continue
        argv, env, exe, comm = obs
        has_argv = bool(argv)
        if env is None:
            if can_skip_unreadable(pid):
                continue
            comm_val = comm or (argv[0] if has_argv else exe)
            if has_argv and is_helper_subprocess(comm_val, argv, exe):
                continue
            anc_env = ancestor_fm_env(pid, k)
            if anc_env and anc_env.get('FM_LOCK_HOLDER') and not anc_env.get('FM_TASK_ID'):
                anc_state = state_for(pid, anc_env)
                if anc_state == '':
                    continue
                if anc_state and same_folder(anc_state, target_state):
                    emit('ITEM', pid, k, argv, exe, comm, has_argv,
                         cwd_in_home=(not has_argv and cwd_matches_target(pid)))
                    continue
            emit('UNATTRIBUTED', pid, k, argv, exe, comm, has_argv,
                 cwd_in_home=(not has_argv and cwd_matches_target(pid)))
            continue
        if not env.get('FM_LOCK_HOLDER') or env.get('FM_TASK_ID'):
            continue
        state_path = state_for(pid, env)
        if state_path == '':
            continue
        if state_path is None:
            emit('UNATTRIBUTED', pid, k, argv, exe, comm, has_argv,
                 cwd_in_home=(not has_argv and cwd_matches_target(pid)))
            continue
        if not same_folder(state_path, target_state):
            continue
        emit('ITEM', pid, k, argv, exe, comm, has_argv,
             cwd_in_home=(not has_argv and cwd_matches_target(pid)))
    print('END')
except (OSError, ValueError):
    sys.exit(2)
PY
) || rc=$?
  [ "$rc" -eq 0 ] || return 2
  local -a unattr_pids=()
  while IFS=$'\t' read -r tag pid rank has_argv_field comm argv0 script_field exe_field cwd_field args_field; do
    [ -n "$tag" ] || continue
    if [ "$tag" = END ]; then
      saw_end=1
      break
    fi
    if [ "$tag" != ITEM ] && [ "$tag" != UNATTRIBUTED ]; then
      return 2
    fi
    case "$pid" in ''|*[!0-9]*) return 2 ;; esac
    case "$rank" in -1|[0-9]|[0-9][0-9]|[0-9][0-9][0-9]) ;; *) return 2 ;; esac
    case "$has_argv_field" in H:0|H:1) has_argv=${has_argv_field#H:} ;; *) return 2 ;; esac
    case "$comm" in C:*) comm=${comm#C:} ;; *) return 2 ;; esac
    case "$argv0" in A:*) argv0=${argv0#A:} ;; *) return 2 ;; esac
    case "$script_field" in S:*) script_arg=${script_field#S:} ;; *) return 2 ;; esac
    case "$exe_field" in E:*) exe=${exe_field#E:} ;; *) return 2 ;; esac
    case "$cwd_field" in D:0|D:1) cwd_in_home=${cwd_field#D:} ;; *) return 2 ;; esac
    case "$args_field" in G:*) args=${args_field#G:} ;; *) return 2 ;; esac
    matched_harness=0
    if { [ -n "$comm" ] || [ -n "$argv0" ]; } &&
       fm_harness_process_matches "$comm" "$args" "$argv0" "$script_arg"; then
      matched_harness=1
    elif [ -n "$exe" ] && [ "$exe" != "$argv0" ] &&
         fm_harness_process_matches "$comm" "$args" "$exe" "$script_arg"; then
      matched_harness=1
    fi
    if [ "$matched_harness" -eq 1 ]; then
      if [ "$tag" = UNATTRIBUTED ]; then
        unattr_pids+=("$pid")
      else
        live_pids+=("$pid")
      fi
      if [ "$rank" -ge 0 ] && [ "$rank" -lt "$self_rank" ]; then
        self_rank=$rank
        self_main=$pid
      fi
    elif [ "$has_argv" -eq 0 ] &&
         { [ "$cwd_in_home" -eq 1 ] || fm_unreadable_argv_ambiguous_comm "$comm" "$exe"; }; then
      unattr_pids+=("$pid")
    fi
  done <<< "$scan_out"
  [ "$saw_end" -eq 1 ] || return 2
  for pid in "${live_pids[@]+"${live_pids[@]}"}"; do
    if [ "$pid" != "$self_main" ]; then
      OTHER_LIVE_MAIN_PID=$pid
      return 0
    fi
  done
  for pid in "${unattr_pids[@]+"${unattr_pids[@]}"}"; do
    if [ "$pid" != "$self_main" ]; then
      return 2
    fi
  done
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
    if [ "${OP:-}" = handoff-receipt ]; then
      echo "error: handoff-receipt is not permitted on a managed helm home; nothing changed" >&2
      exit 74
    fi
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
    other_rc=0
    other_live_main_exists || other_rc=$?
    if [ "$other_rc" -eq 0 ]; then
      echo "error: main is held by $HOLDER_NAME (live main pid $OTHER_LIVE_MAIN_PID); read-only" >&2
      exit 1
    elif [ "$other_rc" -ne 1 ]; then
      echo "error: main is held by $HOLDER_NAME (cannot verify no other live main exists); read-only" >&2
      exit 1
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

# Only called while holding the ordinary claim mutex. Verifies regular
# non-symlink single-link lock, receipt, and optional session files match both
# holder and prior receipt without following symlinks.
receipt_claim_check() {
  python3 - "$LOCK" "$LOCK_SESSION" "$LOCK_RECEIPT" "$PRIOR_RECEIPT" "$me" <<'PY'
import os
import stat
import sys

lock, session, receipt, prior_receipt, holder = sys.argv[1:]
try:
    for path in (lock, receipt, session):
        if path == session and not os.path.lexists(path):
            continue
        s = os.lstat(path)
        if not stat.S_ISREG(s.st_mode) or s.st_nlink != 1:
            raise ValueError("unsafe claim pathname")
    fd_lock = os.open(lock, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd_lock, "rb") as claim:
        expected_holder = (holder + "\n").encode("ascii")
        if claim.read(len(expected_holder) + 1) != expected_holder:
            raise ValueError("holder claim changed")
    fd_receipt = os.open(receipt, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd_receipt, "rb") as rfile:
        expected_receipt = (prior_receipt + "\n").encode("ascii")
        if rfile.read(len(expected_receipt) + 1) != expected_receipt:
            raise ValueError("receipt claim changed")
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
    elif [ "$OP" = handoff-receipt ]; then
      if ! receipt_claim_check; then
        echo "error: receipt session claim no longer matches holder and receipt; nothing changed" >&2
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
