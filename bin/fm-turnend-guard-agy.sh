#!/usr/bin/env bash
# Antigravity (agy) Stop-parked primary supervision hook (.agents/hooks.json).
#
# Antigravity evaluates project-local .agents/hooks.json (Stop event) at the
# end of every agent turn and awaits the hook synchronously. Like Cursor,
# Antigravity does not expose an asynchronous background rewake channel on
# Stop, so this hook parks the turn boundary on a tracked child, modeled on
# bin/fm-turnend-guard-cursor.sh:
#   - bin/fm-watch-arm.sh, or bin/fm-supervision-host.sh park when the home
#     runs the supervision host (fm_supervision_host_enabled ... agy).
#   - The child is polled every FM_AGY_PARK_POLL seconds (default 2) and the
#     park waits on it under the 28800s hooks.json timeout, so an idle cycle
#     spends no model turn. Only when FM_AGY_PARK_TIMEOUT is set to a positive
#     number of seconds, and that total wait across every attempt passes with
#     the child still running, is the child stopped and
#     {"decision":"continue","reason":"[supervision-park] ..."} returned so the
#     next turn boundary parks again.
#   - An actionable close (a signal:/stale:/check:/heartbeat line, or a
#     supervision-host: line in host mode) resets state/.turnend-blocks and
#     returns {"decision":"continue","reason":"<wake>"} on stdout.
#   - A non-actionable close beside a verified healthy watcher, or a host that
#     stood down, ends the turn with {}.
#   - In a secondmate home, a due steering-inbox record stops the child and
#     returns {"decision":"continue"} carrying the inbox doorbell. Antigravity
#     holds text typed while the hook runs, so the doorbell fm-send types would
#     otherwise wait until something in this home closed the park. A record is
#     due when no park has surfaced it, or when it is still unacknowledged one
#     inbox grace (fm_task_inbox_grace_secs) after its last surfacing and has
#     been surfaced fewer than fm_task_inbox_ring_max times; the parent's
#     re-ring ladder owns escalation past that. state/.agy-park-steers holds one
#     "<record>\t<surfacings>\t<epoch>" line per pending record.
#   - When the park cannot establish supervision after bounded attempts, the
#     shared bin/fm-turnend-guard.sh --agy owns the bounded repair nag.
#
# Guard rails before parking:
#   - Stand down in crewmate/scout linked worktrees (fm_primary_scope_matches).
#   - Pass through non-normal terminationReason values (anything non-empty
#     other than NO_TOOL_CALL) with {} without parking.
#   - Verify session-lock ownership via bin/fm-session-lock-lib.sh so a
#     read-only or foreign session never steals supervision.
#   - At executionNum == the loop ceiling (default 180, overridable via
#     FM_AGY_TURNEND_LOOP_CEILING) with supervision still needed, return one
#     loud ceiling notice; past the ceiling, pass through with {}.
#   - Record a unique claim in state/.agy-park-owner before parking and yield
#     cleanly with {} if a newer Stop hook superseded this park while waiting.
#     Catchable exits remove only this hook's claim; SIGKILL leaves a stale claim.
#
# Outside-process release (no model involvement):
#   FM_HOME=<home> bash bin/fm-turnend-guard-agy.sh --release CLAIM [SECONDS]
# Read CLAIM verbatim from state/.agy-park-owner; treat it as opaque. It binds
# pid, epoch, nonce and a checksum of fm_pid_identity (including process birth).
# FM_STATE_OVERRIDE is honored. SECONDS is a positive wait budget (default 15).
# --release never reads stdin and only requests this exact, live current park.
# It creates state/.agy-park-release.CLAIM/; the hook writes ack there only after
# stopping/reaping its child and choosing its Stop response. The caller removes
# that directory and prints one JSON object {"status":"...","claim":"CLAIM"}.
# Status / exit code: released / 0, invalid-arguments / 2, no-park / 3,
# stale / 4 (dead/reused pid, legacy claim or exit without ack), foreign / 5 (different current
# claim), wake-pending / 6, timeout / 7, busy / 8 (another requester), error / 9.
# Only released is an acknowledgement: it requires the hook's ack AND observed
# process exit (including a zombie awaiting its parent's reap), with no
# successor claim. Every other result forbids idle typing.
# Pending durable wakes, actionable child output and due steers win: Stop returns
# continue, the caller gets wake-pending (not a release ack), and no wake is
# consumed. A later wake remains durable; released is point-in-time proof that
# this Stop allowed idle, not a lease preventing a new turn or incoming input.
# Signals and supersession never manufacture release acknowledgements.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
GRACE=${FM_GUARD_GRACE:-300}
WATCH="$SCRIPT_DIR/fm-watch.sh"
ARM_ATTEMPTS=2

POLL=${FM_AGY_PARK_POLL:-2}
PARK_TIMEOUT=${FM_AGY_PARK_TIMEOUT:-0}
LOOP_CEILING=${FM_AGY_TURNEND_LOOP_CEILING:-180}
case "$POLL" in ''|*[!0-9]*|0) POLL=2 ;; esac
case "$PARK_TIMEOUT" in ''|*[!0-9]*) PARK_TIMEOUT=0 ;; esac
case "$LOOP_CEILING" in ''|*[!0-9]*|0) LOOP_CEILING=180 ;; esac

allow_stop() {
  printf '{}\n'
  exit 0
}

continue_turn() {  # <reason>
  jq -cn --arg r "$1" '{decision:"continue",reason:$r}'
  exit 0
}

# shellcheck source=bin/fm-primary-scope-lib.sh
. "$SCRIPT_DIR/fm-primary-scope-lib.sh"
# shellcheck source=bin/fm-supervision-lib.sh
. "$SCRIPT_DIR/fm-supervision-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"
# shellcheck source=bin/fm-supervision-engine-lib.sh
. "$SCRIPT_DIR/fm-supervision-engine-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$SCRIPT_DIR/fm-task-inbox-lib.sh"
# shellcheck source=bin/fm-pending-reply-lib.sh
. "$SCRIPT_DIR/fm-pending-reply-lib.sh"

PARK_OWNER_FILE="$STATE/.agy-park-owner"
PARK_OWNER_LOCK="$STATE/.agy-park-owner.lock"

park_identity_checksum() {  # <pid>
  local identity
  identity=$(fm_pid_identity "$1" 2>/dev/null) || return 1
  printf '%s' "$identity" | cksum | awk '{print $1}'
}

park_process_exited() {  # <pid>
  local state
  fm_pid_alive "$1" || return 0
  # A synchronous parent can defer waitpid until its release caller returns.
  # Zombies have exited too; an unavailable kernel state is not exit proof.
  state=$(LC_ALL=C ps -p "$1" -o stat= 2>/dev/null) || return 1
  case "$state" in *Z*) return 0 ;; esac
  return 1
}

claim_alive() {  # <claim>
  local claim=$1 pid
  [[ "$claim" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-9]+$ ]] || return 1
  pid=${claim%%:*}
  park_process_exited "$pid" && return 1
  [ "$(park_identity_checksum "$pid")" = "${claim##*:}" ]
}

release_reply() {  # <status> <exit-code>
  jq -cn --arg s "$1" --arg c "$RELEASE_CLAIM" '{status:$s,claim:$c}' || exit 9
  exit "$2"
}

release_request() {  # <claim> <seconds>
  RELEASE_CLAIM=$1
  local budget=$2 current request ack start=$SECONDS
  case "$budget" in ''|*[!0-9]*|0) release_reply invalid-arguments 2 ;; esac
  current=$(cat "$PARK_OWNER_FILE" 2>/dev/null || true)
  [ -n "$current" ] || release_reply no-park 3
  [ "$current" = "$RELEASE_CLAIM" ] || release_reply foreign 5
  claim_alive "$RELEASE_CLAIM" || release_reply stale 4
  request="$STATE/.agy-park-release.$RELEASE_CLAIM"
  mkdir "$request" 2>/dev/null || release_reply busy 8
  trap 'rm -f "$request/ack"; rmdir "$request" 2>/dev/null || true' EXIT
  trap 'exit 143' TERM
  trap 'exit 130' INT
  trap 'exit 129' HUP
  while [ $((SECONDS - start)) -lt "$budget" ]; do
    current=$(cat "$PARK_OWNER_FILE" 2>/dev/null || true)
    [ -z "$current" ] || [ "$current" = "$RELEASE_CLAIM" ] || release_reply foreign 5
    if park_process_exited "${RELEASE_CLAIM%%:*}"; then
      ack=$(cat "$request/ack" 2>/dev/null || true)
      current=$(cat "$PARK_OWNER_FILE" 2>/dev/null || true)
      [ -z "$current" ] || [ "$current" = "$RELEASE_CLAIM" ] || release_reply foreign 5
      case "$ack" in
        released) release_reply released 0 ;;
        wake-pending) release_reply wake-pending 6 ;;
        *) release_reply stale 4 ;;
      esac
    fi
    if ! claim_alive "$RELEASE_CLAIM"; then
      # Exit may have landed between the two probes; read its ack next pass.
      park_process_exited "${RELEASE_CLAIM%%:*}" && continue
      release_reply stale 4
    fi
    sleep 0.1
  done
  release_reply timeout 7
}

case "${1:-}" in
  --help|-h)
    # The header is the sole protocol owner, also used verbatim for --help.
    awk 'NR == 1 {next} /^#/ {sub(/^# ?/, ""); print; next} {exit}' "${BASH_SOURCE[0]}"
    exit 0 ;;
  --release)
    RELEASE_CLAIM=${2:-}
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || release_reply invalid-arguments 2
    release_request "$RELEASE_CLAIM" "${3:-15}" ;;
  '') ;;
  *) RELEASE_CLAIM=; release_reply invalid-arguments 2 ;;
esac

PAYLOAD=$(cat 2>/dev/null || true)
[ -n "$PAYLOAD" ] || allow_stop
command -v jq >/dev/null 2>&1 || allow_stop

fm_primary_scope_matches "$FM_ROOT" "$STATE" || allow_stop

TERM_REASON=$(printf '%s' "$PAYLOAD" | jq -r '.terminationReason // empty' 2>/dev/null || true)
if [ -n "$TERM_REASON" ] && [ "$TERM_REASON" != "NO_TOOL_CALL" ]; then
  allow_stop
fi

EXEC_NUM=$(printf '%s' "$PAYLOAD" | jq -r 'if (.executionNum | type) == "number" then (.executionNum | floor | tostring) else "" end' 2>/dev/null || true)

if ! fm_session_lock_owned_by_self "$STATE"; then
  LOCK_PID=$(cat "$STATE/.lock" 2>/dev/null || true)
  fm_session_pid_valid "$LOCK_PID" || allow_stop
  fm_harness_pid_alive "$LOCK_PID" && allow_stop
  "$SCRIPT_DIR/fm-lock.sh" >/dev/null 2>&1 || allow_stop
  fm_session_lock_owned_by_self "$STATE" || allow_stop
fi

# Away mode owns the watcher and its own triage; never park and never wake.
[ -e "$STATE/.afk" ] && allow_stop

# The ceiling bounds hook-driven turns. Reaching it while supervision is still
# needed is told once, loudly, instead of supervision going quiet unannounced.
if [ -n "$EXEC_NUM" ] && [ "$EXEC_NUM" -ge "$LOOP_CEILING" ]; then
  [ "$EXEC_NUM" -eq "$LOOP_CEILING" ] || allow_stop
  fm_supervision_needed "$STATE" "$GRACE" || allow_stop
  continue_turn "FIRSTMATE SUPERVISION FOLLOW-UP CEILING REACHED - this session has taken $EXEC_NUM consecutive hook-driven turns, so automatic wake delivery stops here to bound the loop. Queued wakes stay durable: run $(fm_wake_drain_cmd), handle them, and run its exact WAKE_ACK_REQUIRED command. Supervision resumes automatically at the next turn end after the captain's next message."
fi

if ! fm_supervision_needed "$STATE" "$GRACE"; then
  rm -f "$STATE/.turnend-blocks" 2>/dev/null || true
  allow_stop
fi

mkdir -p "$STATE" 2>/dev/null || true
ARM_OUT=
ARM_PID=
PARK_OWNER=
RELEASE_RESULT=
OWNER_LOCKED=0

park_still_ours() {
  [ -n "$PARK_OWNER" ] && [ "$(cat "$PARK_OWNER_FILE" 2>/dev/null || true)" = "$PARK_OWNER" ]
}

stop_park_child() {
  if [ -n "$ARM_PID" ]; then
    kill "$ARM_PID" 2>/dev/null || true
    wait "$ARM_PID" 2>/dev/null || true
    ARM_PID=
  fi
}

# shellcheck disable=SC2329 # Invoked by the EXIT trap.
cleanup_park() {
  stop_park_child
  [ -z "$ARM_OUT" ] || rm -f "$ARM_OUT" 2>/dev/null
  if [ "$OWNER_LOCKED" -eq 1 ] || fm_lock_acquire_wait_max "$PARK_OWNER_LOCK" 5; then
    if park_still_ours; then
      rm -f "$PARK_OWNER_FILE"
      if [ -n "$RELEASE_RESULT" ] && [ -d "$STATE/.agy-park-release.$PARK_OWNER" ]; then
        printf '%s\n' "$RELEASE_RESULT" > "$STATE/.agy-park-release.$PARK_OWNER/ack"
      fi
    fi
    fm_lock_release "$PARK_OWNER_LOCK"
  fi
  :
}
trap cleanup_park EXIT
trap 'RELEASE_RESULT=; exit 143' TERM
trap 'RELEASE_RESULT=; exit 130' INT
trap 'RELEASE_RESULT=; exit 129' HUP

IDENTITY=$(park_identity_checksum "$$") || allow_stop
fm_lock_acquire_wait_max "$PARK_OWNER_LOCK" 5 || allow_stop
OWNER_LOCKED=1
PRIOR_OWNER=$(cat "$PARK_OWNER_FILE" 2>/dev/null || true)
fm_park_output_sweep "$STATE" agy "${PRIOR_OWNER%%:*}"
PARK_OWNER="$$:$(date +%s):${RANDOM:-0}:$IDENTITY"
printf '%s\n' "$PARK_OWNER" > "$PARK_OWNER_FILE"
fm_lock_release "$PARK_OWNER_LOCK"
OWNER_LOCKED=0

# A main home has no steering inbox, so it never takes the steer path.
STEER_INBOX=$(fm_pending_reply_mate_inbox_dir "$FM_HOME" "$STATE" 2>/dev/null) || STEER_INBOX=
STEERS_SURFACED="$STATE/.agy-park-steers"

STEER_GRACE=$(fm_task_inbox_grace_secs)
STEER_MAX=$(fm_task_inbox_ring_max)

# Set STEER_COUNT and STEER_AT from <record>'s surfacing line, 0 when absent or
# malformed.
steer_mark() {  # <record>
  local line
  line=$(awk -F '\t' -v r="$1" '$1 == r { print $2 " " $3; exit }' "$STEERS_SURFACED" 2>/dev/null)
  read -r STEER_COUNT STEER_AT <<EOF_MARK
$line
EOF_MARK
  case "${STEER_COUNT:-}:${STEER_AT:-}" in
    *[!0-9:]*|:*|*:) STEER_COUNT=0 STEER_AT=0 ;;
  esac
}

# Print the first due pending steering-inbox record (see the header).
due_steer() {
  local rec now
  [ -n "$STEER_INBOX" ] || return 1
  now=$(date +%s)
  for rec in "$STEER_INBOX"/*.msg; do
    [ -f "$rec" ] || continue
    steer_mark "$rec"
    if [ "$STEER_COUNT" -eq 0 ] \
      || { [ "$STEER_COUNT" -lt "$STEER_MAX" ] && [ $((now - STEER_AT)) -ge "$STEER_GRACE" ]; }; then
      printf '%s' "$rec"
      return 0
    fi
  done
  return 1
}

# The doorbell names the whole inbox, so every pending record counts as surfaced.
record_steers_surfaced() {
  local rec now tmp
  now=$(date +%s)
  tmp=$(mktemp "$STATE/.agy-park-steers.XXXXXX") || return 0
  for rec in "$STEER_INBOX"/*.msg; do
    [ -f "$rec" ] || continue
    steer_mark "$rec"
    printf '%s\t%s\t%s\n' "$rec" "$((STEER_COUNT + 1))" "$now"
  done > "$tmp"
  mv -f "$tmp" "$STEERS_SURFACED" 2>/dev/null || rm -f "$tmp"
}

ACTIONABLE=0
HEALTHY=0
HOST_MODE=0
ACTIONABLE_RE='^(signal:|stale:|check:|heartbeat($|:))'
if fm_supervision_host_enabled "$CONFIG" agy; then
  HOST_MODE=1
  ACTIONABLE_RE='^(signal:|stale:|check:|heartbeat($|:)|supervision-host:)'
fi

continue_for_due_steer() {
  local steer
  steer=$(due_steer) || return 0
  [ ! -d "$STATE/.agy-park-release.$PARK_OWNER" ] || RELEASE_RESULT=wake-pending
  stop_park_child
  record_steers_surfaced
  rm -f "$STATE/.turnend-blocks" 2>/dev/null || true
  continue_turn "firstmate steer waiting - your parent's steering inbox $STEER_INBOX holds an unacknowledged record, and the doorbell typed for it stays queued until this turn.
$(fm_task_inbox_doorbell_line "$steer")
This Stop hook owns watcher continuity: when the handling turn ends, the next needed cycle parks automatically."
}

release_park_if_requested() {
  [ -d "$STATE/.agy-park-release.$PARK_OWNER" ] || return 0
  stop_park_child
  park_still_ours || allow_stop
  fm_session_lock_owned_by_self "$STATE" || allow_stop
  [ ! -e "$STATE/.afk" ] || allow_stop
  # Stopping the child can take time; a steer arriving during shutdown wins too.
  continue_for_due_steer
  if [ -s "$FM_WAKE_QUEUE" ] || grep -Eq "$ACTIONABLE_RE" "$ARM_OUT" 2>/dev/null; then
    RELEASE_RESULT=wake-pending
    rm -f "$STATE/.turnend-blocks" 2>/dev/null || true
    continue_turn "firstmate watcher wake - release deferred because supervision work is pending.
$(grep -E "$ACTIONABLE_RE" "$ARM_OUT" 2>/dev/null | head -8)
Run $(fm_wake_drain_cmd) first, handle the wake, then run its exact WAKE_ACK_REQUIRED --ack-through command. Queued wakes remain durable. The next needed cycle parks automatically."
  fi
  RELEASE_RESULT=released
  allow_stop
}

waited=0
attempt=0
while [ "$attempt" -lt "$ARM_ATTEMPTS" ]; do
  [ "$PARK_TIMEOUT" -eq 0 ] || [ "$waited" -lt "$PARK_TIMEOUT" ] || break
  attempt=$((attempt + 1))
  ARM_OUT=$(fm_park_output_new "$STATE" agy) || { ARM_OUT=; break; }
  if [ "$HOST_MODE" -eq 1 ]; then
    FM_SUPERVISION_HOST_PRIMARY=agy "$SCRIPT_DIR/fm-supervision-host.sh" park >"$ARM_OUT" 2>&1 &
  else
    "$SCRIPT_DIR/fm-watch-arm.sh" >"$ARM_OUT" 2>&1 &
  fi
  ARM_PID=$!
  while kill -0 "$ARM_PID" 2>/dev/null; do
    # Stand down when a newer Stop claimed the baton, the session lock moved,
    # or away mode started and its daemon now owns the watcher.
    if ! park_still_ours || ! fm_session_lock_owned_by_self "$STATE" || [ -e "$STATE/.afk" ]; then
      allow_stop
    fi
    continue_for_due_steer
    release_park_if_requested
    if [ "$PARK_TIMEOUT" -gt 0 ] && [ "$waited" -ge "$PARK_TIMEOUT" ]; then
      stop_park_child
      continue_turn "[supervision-park] No actionable wake arrived within ${PARK_TIMEOUT}s while supervision is still needed. End your turn briefly so the Antigravity Stop hook can re-park on the next turn boundary."
    fi
    sleep "$POLL"
    waited=$((waited + POLL))
  done
  HOST_RC=0
  wait "$ARM_PID" 2>/dev/null || HOST_RC=$?
  ARM_PID=

  park_still_ours || allow_stop
  [ -e "$STATE/.afk" ] && allow_stop

  if grep -Eq "$ACTIONABLE_RE" "$ARM_OUT" 2>/dev/null; then
    ACTIONABLE=1
    break
  fi

  if [ "$HOST_MODE" -eq 1 ]; then
    # The host stood down because this session no longer owns supervision.
    grep -q '^supervision-host stood down:' "$ARM_OUT" 2>/dev/null && allow_stop
    # A host that died without a close is retried so the next host can stop
    # what it left and own a fresh cycle.
    if [ "$HOST_RC" -gt 128 ] || [ ! -s "$ARM_OUT" ]; then
      rm -f "$ARM_OUT" 2>/dev/null
      ARM_OUT=
      continue
    fi
  fi

  # A non-actionable close is benign when another verified watcher already owns
  # this home and is still beating inside the shared grace window.
  if fm_watcher_healthy "$STATE" "$WATCH" "$GRACE" "$FM_HOME"; then
    HEALTHY=1
    break
  fi
  [ "$attempt" -lt "$ARM_ATTEMPTS" ] || break
  rm -f "$ARM_OUT" 2>/dev/null
  ARM_OUT=
done

# The need may have vanished while parked: nothing left to supervise.
if ! fm_supervision_needed "$STATE" "$GRACE"; then
  rm -f "$STATE/.turnend-blocks" 2>/dev/null || true
  allow_stop
fi

if [ "$ACTIONABLE" -eq 1 ]; then
  if [ "$HOST_MODE" -eq 1 ]; then
    WAKE=$(awk '/^supervision-host:/ { print; next } /^(signal:|stale:|check:|heartbeat)/ && shown++ < 8' "$ARM_OUT" 2>/dev/null)
  else
    WAKE=$(grep -E '^(signal:|stale:|check:|heartbeat)' "$ARM_OUT" 2>/dev/null | head -8)
  fi
  rm -f "$STATE/.turnend-blocks" 2>/dev/null || true
  continue_turn "firstmate watcher wake - one supervision event needs a handling turn now.
$WAKE

Run $(fm_wake_drain_cmd) first, handle the wake, then run its exact WAKE_ACK_REQUIRED --ack-through command. Until that post-handling acknowledgement, interruption leaves the wake durable for idempotent re-handling. This Stop hook owns watcher continuity: when the handling turn ends, the next needed cycle parks automatically - do NOT run bin/fm-watch-arm.sh after an ordinary wake."
fi

if [ "$HEALTHY" -eq 1 ]; then
  rm -f "$STATE/.turnend-blocks" 2>/dev/null || true
  allow_stop
fi

# The park could not establish supervision: the shared guard owns the bounded
# repair nag and its {} fail-open.
printf '%s' "$PAYLOAD" | "$SCRIPT_DIR/fm-turnend-guard.sh" --agy
exit 0
