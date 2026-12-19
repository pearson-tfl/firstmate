#!/usr/bin/env bash
# shellcheck disable=SC2034 # Probe/relaunch output globals are read by sourcing callers.
# fm-secondmate-liveness-lib.sh - shared persistent-secondmate endpoint liveness
# probing and recovery. bin/fm-bootstrap.sh owns the session-start sweep and
# bin/fm-watch.sh owns the ordinary-supervision poll tick; both drive this
# library so classification handling and the guarded relaunch path stay
# single-sourced here.
#
# A secondmate's recorded endpoint is the tmux window, herdr pane, T3 thread,
# or remote peer it runs in. Probing classifies that endpoint through the owning
# backend adapter's fm_backend_agent_state (local) or the remote control script's
# state verb (remote), which returns one of:
#
#   alive       - a primary-agent runtime is positively running
#   dead        - no agent remains in a pane, or T3 reports a failed run
#   missing     - the endpoint itself is gone
#   ambiguous   - backend inventory could not prove either way
#   unreadable  - backend state exists but could not be parsed
#   unverified  - the endpoint is recorded under a session this home does not
#                 own, so probing is not authorized
#
# Only `dead` and `missing` authorize recovery. The probe and recovery functions
# below own whether that means resuming the endpoint or proving its close before
# replacement; docs/t3code-backend.md owns T3's native status meanings.
# `ambiguous`, `unreadable`, and `unverified` leave the endpoint untouched -
# relaunching on inconclusive evidence could create a second endpoint beside a
# live one - and an unreachable remote host is never evidence of death, so a
# remote route is never replaced by a local endpoint.
#
# Transient remote unreadability: Herdr registers a newly started or rotating
# agent with placeholder `agent_status=unknown` until a lifecycle status settles
# (which `fm_backend_herdr_agent_state` reports as `unreadable`), and a single
# non-transport remote probe error can also happen transiently. A remote probe
# returning `unreadable` (or non-255 failure) sets FM_SM_LIVE_UNREADABLE_REMOTE=1.
# Callers holding fm_secondmate_liveness_lock call
# fm_secondmate_liveness_unreadable_check: any non-unreadable probe clears the
# strike marker and returns 1 (normal handling); the first remote unreadable
# read records state/.secondmate-unreadable-<id> and returns 0 so callers defer
# alerting without touching the endpoint; a second consecutive unreadable read
# (or an unsafe/unwritable marker) fails closed and returns 1 so callers alert
# as usual. Any readable verdict (alive, dead, missing, unreachable, ambiguous,
# unverified), captain stop, wake, or teardown clears the strike marker so
# proven dead/missing seats and unreachable hosts still act or alert on the
# first check and non-consecutive blips stay quiet.
#
# Replacement relaunch goes through `bin/fm-spawn.sh <id> --secondmate` with
# FM_SPAWN_NO_GUARD=1, the same guarded path every recovery uses. That path
# re-resolves placement from the task's own metadata and registry route, so a
# remote mate is relaunched on its recorded remote host through bin/fm-on.sh -
# never as a local replacement - behind fm-spawn's own readiness gate and
# per-task spawn lock.
#
# Modes:
#   full - session-start sweep: remote routes run the full readiness repair
#          sequence before probing (with one 1s-delayed read-only doctor
#          reconciliation if mutating `--fix` exits 255, never retrying `--fix`),
#          and an alive remote route is revalidated (route readable, expected
#          backend) so the sweep reports drift.
#   poll - watcher tick: remote routes take one read-only state probe per
#          check (with one 1s-delayed confirmation retry on SSH exit 255 via
#          fm_remote_readiness_run_readonly); a host whose probe still fails
#          with exit 255 is marked down in FM_SM_LIVE_DOWN_HOSTS and not asked
#          again until the next pass, bounding a down host to 2 SSH attempts
#          per pass regardless of seat count (2 * ConnectTimeout + 1s for
#          connection-setup timeouts; an established-connection drop is bounded
#          by ServerAliveInterval * ServerAliveCountMax per bin/fm-on.sh).
#          Repair still happens inside fm-spawn's launch gate only when a
#          relaunch is actually authorized.
#
# Concurrency: fm_secondmate_liveness_lock serializes probe+kill+relaunch per
# task across the bootstrap sweep and the watcher tick, so a concurrent
# relaunch can never be observed mid-flight as a dead endpoint and killed.
# A separate per-home lock serializes relaunches of different mates, since each
# fresh spawn owns the same task-set lock. The watcher uses its spawn timeout
# as the lock-wait bound; an untimed sweep defaults to 600 seconds.
# The attempt ledger (.secondmate-relaunch-<id>, one line per attempt plus one
# per outcome) is both the durable relaunch record and the input to the
# watcher's relaunch bound; teardown removes it.

set -u

FM_SM_LIVE_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

# shellcheck source=bin/fm-backend.sh
. "$FM_SM_LIVE_LIB_DIR/fm-backend.sh"
# shellcheck source=bin/fm-remote-readiness-lib.sh
. "$FM_SM_LIVE_LIB_DIR/fm-remote-readiness-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$FM_SM_LIVE_LIB_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-control-lib.sh
. "$FM_SM_LIVE_LIB_DIR/fm-control-lib.sh"
# shellcheck source=bin/fm-bot-alert-lib.sh
. "$FM_SM_LIVE_LIB_DIR/fm-bot-alert-lib.sh"

# Per-task probe+kill+relaunch serialization. A busy lock means another
# supervisor (the other sweep, or a racing tick) is mid-episode on this mate;
# callers skip and let that episode finish rather than probe a moving target.
# The lock helpers live in bin/fm-wake-lib.sh, which creates the state
# directory when sourced; load it only when a lock is actually taken so that
# sourcing this library stays side-effect free for read-only bootstrap runs.
fm_sm_live_require_locks() {
  command -v fm_lock_try_acquire >/dev/null 2>&1 && return 0
  # shellcheck source=bin/fm-wake-lib.sh
  . "$FM_SM_LIVE_LIB_DIR/fm-wake-lib.sh"
}

#
# The episode also holds the mate's control lock (taken first, the order
# fm-teardown takes the pair). bin/fm-control.sh holds it across a whole
# lifecycle action - an update-restart's exit and relaunch - whose endpoint
# reads dead mid-transaction, so liveness neither judges nor acts on a mate
# while a fresh control action owns it. On refusal FM_SM_LIVE_LOCK_REASON names
# which lock was busy. An episode claims its control hold already tagged with
# the secondmate-liveness role. Both that episode (the sweep racing the tick)
# and a lifecycle action set FM_SM_LIVE_LOCK_EPISODE=1 while their role-file
# mtime is under the 600-second untimed-sweep bound: callers skip without
# alerting and leave the in-flight action to finish. A hold at or beyond that
# bound, or whose age cannot be read while its lock stands, alerts with its
# age instead, so a stuck episode or lifecycle action cannot silence recovery.
fm_secondmate_liveness_lock() {  # <id>
  local role="$STATE/.control-$1.lock/role" claimed action='a liveness check'
  FM_SM_LIVE_LOCK_REASON='another liveness check is already in progress'
  FM_SM_LIVE_LOCK_EPISODE=0
  fm_sm_live_require_locks || return 1
  if ! FM_LOCK_CLAIM_ROLE=secondmate-liveness fm_lock_try_acquire "$STATE/.control-$1.lock"; then
    if [ "$(fm_lock_role "$STATE/.control-$1.lock" 2>/dev/null)" != secondmate-liveness ]; then
      action='a lifecycle action'
      FM_SM_LIVE_LOCK_REASON='a lifecycle action holds its control lock'
    fi
    if claimed=$(fm_path_mtime "$role"); then
      claimed=$(( $(date +%s) - claimed ))
      if [ "$claimed" -lt 600 ]; then
        FM_SM_LIVE_LOCK_EPISODE=1
      else
        FM_SM_LIVE_LOCK_REASON="$action has held its control lock for ${claimed}s"
      fi
    elif [ ! -e "$STATE/.control-$1.lock" ] && [ ! -L "$STATE/.control-$1.lock" ]; then
      # The lock itself is gone: that episode finished between the two reads.
      FM_SM_LIVE_LOCK_EPISODE=1
    else
      FM_SM_LIVE_LOCK_REASON="$action holds its control lock for an unreadable time"
    fi
    return 1
  fi
  local pending_account
  if pending_account=$(fm_control_pending_account_number "$STATE/$1.control-relaunch"); then
    FM_SM_LIVE_LOCK_REASON="unfinished account move to cswap:$pending_account; retry fm-control $1 account $pending_account"
    fm_lock_release "$STATE/.control-$1.lock" 2>/dev/null || true
    return 1
  fi
  fm_lock_try_acquire "$STATE/.secondmate-liveness-$1.lock" && return 0
  fm_lock_release "$STATE/.control-$1.lock" 2>/dev/null || true
  return 1
}

fm_secondmate_liveness_unlock() {  # <id>
  fm_sm_live_require_locks || return 0
  fm_lock_release "$STATE/.secondmate-liveness-$1.lock" 2>/dev/null || true
  fm_lock_release "$STATE/.control-$1.lock" 2>/dev/null || true
}

# True while the captain-stop record stands; bin/fm-secondmate-stop.sh's header
# owns that record. Only the deliberate wake clears it, never a live probe.
fm_secondmate_stopped() {  # <id>
  [ ! -e "$STATE/.secondmate-stopped-$1" ] && [ ! -L "$STATE/.secondmate-stopped-$1" ] || return 0
  # Historical captain stops predate the dedicated stopped marker. Automatic
  # parks contain an endpoint state instead, and must still alert main.
  local legacy tab
  legacy=$(cat "$STATE/.secondmate-relaunch-bound-$1" 2>/dev/null) || return 1
  tab=$(printf '\t')
  case "$legacy" in stopped-by-captain-*|*"$tab"captain) return 0 ;; esac
  return 1
}

# Publish unavailable recovery to main's durable wake queue only, once per
# episode, shared by bootstrap and watcher. Main owns recovery and decides
# what needs John; this alert never sends to bot:firstmate. A seat episode ends only
# on a positive healthy probe, not a changed reason, drain, or successful spawn.
# SSH transport failure groups every non-stopped mate recorded on that machine
# under one host episode; a late join never resends it. Successful remote state
# contact ends the host episode, independently of endpoint health.
# A separate alert lock covers lifecycle-lock refusal too;
# fm_secondmate_liveness_lock owns which control-lock refusals are deferred
# without alerting and the age bound on that deferral.
# FM_SM_LIVE_ALERT_NEW tells a watcher whether this call queued a new alert.
# The existing down-note marker is empty after the early emergency note and
# contains `escalated` after the unavailable-recovery outcome has been queued.
# A full SHA-256 keeps long machine routes within the state filename limit.
fm_sm_live_host_key() {
  local digest
  # Match the platform SHA tools already used by fm_pi_extension_version.
  if command -v shasum >/dev/null 2>&1; then
    digest=$(printf '%s' "$1" | shasum -a 256) || return 1
  elif command -v sha256sum >/dev/null 2>&1; then
    digest=$(printf '%s' "$1" | sha256sum) || return 1
  else
    echo 'secondmate machine alert requires shasum or sha256sum' >&2
    return 1
  fi
  digest=${digest%% *}
  [ "${#digest}" = 64 ] || return 1
  case "$digest" in *[!0-9a-f]*) return 1 ;; esac
  printf 'host-%s\n' "$digest"
}

fm_secondmate_liveness_alert() {  # <id> <reason> [wake-key]
  local id=$1 reason=$2 marker key lock saved='' rc=0 host='' meta seat seats=''
  FM_SM_LIVE_ALERT_NEW=0
  FM_SM_LIVE_ALERT_REASON=$reason
  fm_secondmate_stopped "$id" && return 0
  # Group only a proven transport failure, never unrelated endpoint failures.
  host=${FM_SM_LIVE_UNREACHABLE_HOST:-}
  [ -z "$host" ] || [ "$(fm_meta_get "$STATE/$id.meta" remote_host)" = "$host" ] || host=''
  if [ -n "$host" ]; then
    for meta in "$STATE"/*.meta; do
      [ -f "$meta" ] || continue
      [ "$(fm_meta_get "$meta" kind)" = secondmate ] || continue
      [ "$(fm_meta_get "$meta" remote_host)" = "$host" ] || continue
      seat=${meta##*/}; seat=${seat%.meta}
      fm_secondmate_stopped "$seat" && continue
      seats="${seats:+$seats, }$seat"
    done
    id=$(fm_sm_live_host_key "$host") || return 1
    reason="check: secondmate machine $host unreachable; seats: $seats; recovery unavailable: $2"
    FM_SM_LIVE_ALERT_REASON=$reason
  fi
  fm_sm_live_require_locks || return 1
  lock="$STATE/.secondmate-alert-$id.lock"
  fm_lock_acquire_wait_bounded "$lock" 5 || return 1
  if fm_secondmate_stopped "$1"; then
    fm_lock_release "$lock"
    return $?
  fi
  marker="$STATE/.secondmate-down-noted-$id"
  if { [ -e "$marker" ] || [ -L "$marker" ]; } \
    && { [ ! -f "$marker" ] || [ -L "$marker" ]; }; then
    echo "secondmate $id recovery alert marker is not a regular file: $marker" >&2
    rc=1
  elif [ -e "$marker" ] && ! saved=$(cat "$marker" 2>/dev/null); then
    echo "secondmate $id recovery alert marker is unreadable: $marker" >&2
    rc=1
  elif [ -n "$saved" ] && [ "$saved" != escalated ]; then
    echo "secondmate $id recovery alert marker is invalid: $marker" >&2
    rc=1
  elif [ "$saved" != escalated ]; then
    key=${3:-secondmate-recovery-$id-$(date +%s)-$RANDOM}
    [ -z "$host" ] || key="secondmate-recovery-$id-$(date +%s)-$RANDOM"
    # The queue has its own wait: re-read the stop after that lock too, and
    # commit the episode marker while the drain cannot acknowledge the row.
    if fm_lock_acquire_wait "$FM_WAKE_QUEUE_LOCK"; then
      if fm_secondmate_stopped "$1"; then
        rc=0
        fm_lock_release "$FM_WAKE_QUEUE_LOCK" || rc=1
        fm_lock_release "$lock" || rc=1
        return "$rc"
      fi
      if fm_wake_append_locked check "$key" "$reason" && printf 'escalated\n' > "$marker"; then
        FM_SM_LIVE_ALERT_NEW=1
      else
        rc=1
      fi
      fm_lock_release "$FM_WAKE_QUEUE_LOCK" || rc=1
    else
      rc=1
    fi
  fi
  fm_lock_release "$lock" || rc=1
  return "$rc"
}

# Call after the read-only probe; a reachable machine ends its outage even if
# its individual endpoints still need recovery. No transport evidence is guessed.
fm_secondmate_liveness_observe_host() {
  [ -n "${FM_SM_LIVE_REACHABLE_HOST:-}" ] || return 0
  fm_secondmate_liveness_host_healthy "$FM_SM_LIVE_REACHABLE_HOST"
}

fm_secondmate_liveness_host_healthy() {  # <host>; only a successful remote contact ends this episode
  local id lock rc=0
  id=$(fm_sm_live_host_key "$1") || return 1
  lock="$STATE/.secondmate-alert-$id.lock"
  fm_sm_live_require_locks || return 1
  fm_lock_acquire_wait_bounded "$lock" 5 || return 1
  rm -f "$STATE/.secondmate-down-noted-$id" || rc=1
  fm_bot_alert_clear "secondmate-$id" || rc=1
  fm_lock_release "$lock" || rc=1
  return "$rc"
}

fm_secondmate_liveness_healthy() {  # <id>
  local lock="$STATE/.secondmate-alert-$1.lock" rc=0
  fm_sm_live_require_locks || return 1
  fm_lock_acquire_wait_bounded "$lock" 5 || return 1
  rm -f "$STATE/.secondmate-down-noted-$1" "$STATE/.secondmate-unreadable-$1" || rc=1
  fm_bot_alert_clear "secondmate-$1" || rc=1
  fm_lock_release "$lock" || rc=1
  return "$rc"
}

# Record one consecutive transient remote-unreadable probe for <id>.
# Returns 0 on the first unreadable read so callers defer alerting until a
# second consecutive failure; returns 1 on a second (or later) consecutive
# unreadable read, or when the marker is unsafe or cannot be written (failing
# closed so a broken marker can never silence alerts). Caller must hold
# fm_secondmate_liveness_lock for <id>.
fm_secondmate_liveness_unreadable_defer() {  # <id>
  local marker="$STATE/.secondmate-unreadable-$1" tmp
  if [ -e "$marker" ] || [ -L "$marker" ]; then
    return 1
  fi
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || return 1
  tmp=$(umask 077; mktemp "$STATE/.secondmate-unreadable-$1.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n' "$(date +%s)" > "$tmp" 2>/dev/null && ln "$tmp" "$marker" 2>/dev/null; then
    rm -f "$tmp"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

fm_secondmate_liveness_unreadable_clear() {  # <id>
  local marker="$STATE/.secondmate-unreadable-$1"
  [ -e "$marker" ] || [ -L "$marker" ] || return 0
  rm -f "$marker"
}

# Shared consecutive-unreadable gate for callers holding
# fm_secondmate_liveness_lock <id> after fm_secondmate_liveness_probe.
# Clears any prior strike on non-unreadable probes and returns 1 so normal
# handling runs; on a remote unreadable probe returns 0 on the first strike
# (deferring the alert) and 1 on the second consecutive strike or an
# unsafe/unwritable marker (failing closed so callers alert).
fm_secondmate_liveness_unreadable_check() {  # <id>
  if [ "${FM_SM_LIVE_UNREADABLE_REMOTE:-0}" != 1 ]; then
    fm_secondmate_liveness_unreadable_clear "$1" || true
    return 1
  fi
  fm_secondmate_liveness_unreadable_defer "$1"
}

fm_sm_live_first_line() {
  printf '%s\n' "$1" | sed -n '1s/[[:space:]]\{1,\}/ /g;1p'
}

# One line per relaunch attempt and one per outcome, keyed by epoch, plus a
# `rearmed` row when a live probe lifts a parked mate. The watcher bound counts
# `attempt` rows inside its window and after the last `rearmed` row; the whole
# file is the durable per-mate relaunch record the captain can count to see
# frequency. Fails when the row cannot be appended.
fm_secondmate_liveness_ledger_add() {  # <id> <attempt|relaunched|failed|rearmed>
  printf '%s\t%s\n' "$(date +%s)" "$2" >> "$STATE/.secondmate-relaunch-$1" 2>/dev/null
}

# Count of attempt rows no older than <window-secs> that follow the last
# `rearmed` row. An absent ledger counts
# zero; an existing ledger that cannot be read fails rather than counting zero.
fm_secondmate_liveness_recent_attempts() {  # <id> <window-secs>
  local id=$1 window=$2 now cutoff ledger
  ledger="$STATE/.secondmate-relaunch-$id"
  if [ ! -e "$ledger" ] && [ ! -L "$ledger" ]; then
    printf '0\n'
    return 0
  fi
  now=$(date +%s)
  cutoff=$((now - window))
  awk -F '\t' -v cutoff="$cutoff" \
    '$2 == "rearmed" { n = 0; next } $1 ~ /^[0-9]+$/ && $1 >= cutoff && $2 == "attempt" { n++ } END { print n + 0 }' \
    "$ledger" 2>/dev/null
}

# fm_secondmate_liveness_probe <meta> <id> <full|poll>
#
# Read-only probe of one registered secondmate's recorded endpoint. Populates:
#
#   FM_SM_LIVE_STATUS  silent | alive | relaunchable | skipped
#   FM_SM_LIVE_STATE   the raw classifier/state word
#   FM_SM_LIVE_KILL    1 when relaunch must first kill a confirmed-dead local
#                      endpoint (its shell husk occupies the name)
#   FM_SM_LIVE_RESUME  1 when relaunch continues the endpoint in place instead
#                      of replacing it: a T3 thread whose last run failed is
#                      still readable and takes a new turn on its own
#                      transcript, so it is resumed, never replaced
#   FM_SM_LIVE_CAUSE   relaunch cause phrase, on relaunchable
#   FM_SM_LIVE_WHERE   backend=<b> or host=<h>, on relaunchable
#   FM_SM_LIVE_REASON  exact skip suffix, on skipped
#   FM_SM_LIVE_LINE    verbose already-live line body, on alive
#   FM_SM_LIVE_UNREACHABLE_HOST / FM_SM_LIVE_REACHABLE_HOST
#                     transport evidence consumed by alert/observe_host
#   FM_SM_LIVE_UNREADABLE_REMOTE
#                     1 when a remote state probe returned unreadable (or a
#                     non-255 probe failure); callers pass every probe through
#                     fm_secondmate_liveness_unreadable_check to defer the first
#                     strike and clear it on any non-unreadable read
#
# `silent` means the meta records no endpoint at all - that shape is owned by
# secondmate-provisioning recovery, not liveness; callers must alert main.
#
# The caller must hold fm_secondmate_liveness_lock for <id> whenever a
# relaunchable verdict could be acted on.
# Verify an alive remote endpoint's recorded backend in full mode. Retries once
# on SSH exit 255 via fm_remote_readiness_run_readonly; on persistent exit 255,
# clears FM_SM_LIVE_REACHABLE_HOST, marks the host down for the rest of this
# pass, and sets FM_SM_LIVE_UNREACHABLE_HOST/FM_SM_LIVE_REASON.
fm_sm_live_check_remote_route() {  # <id> <remote-host> <expected-backend>
  local id=$1 remote_host=$2 expected_backend=$3 remote_rc=0 route_out actual_backend
  fm_remote_readiness_run_readonly "$FM_SM_LIVE_LIB_DIR" "$id" \
    fm-remote-secondmate-control.sh route "$id" || remote_rc=$?
  route_out=$FM_REMOTE_READINESS_PROBE_OUT
  if [ "$remote_rc" -eq 255 ]; then
    FM_SM_LIVE_DOWN_HOSTS="${FM_SM_LIVE_DOWN_HOSTS:-} $remote_host"
    FM_SM_LIVE_REACHABLE_HOST='' FM_SM_LIVE_UNREACHABLE_HOST=$remote_host
    FM_SM_LIVE_REASON="remote host unavailable or endpoint route unknown; route preserved on $remote_host"
    return 1
  fi
  if [ "$remote_rc" -ne 0 ]; then
    FM_SM_LIVE_REASON="alive remote endpoint route is unreadable on $remote_host; inspect and migrate or retire it explicitly"
    return 1
  fi
  actual_backend=$(printf '%s\n' "$route_out" | sed -n 's/^backend=//p' | tail -1)
  if [ "$actual_backend" != "$expected_backend" ]; then
    FM_SM_LIVE_REASON="alive remote endpoint is recorded on backend '${actual_backend:-missing}'; migrate or retire it explicitly"
    return 1
  fi
  return 0
}

fm_secondmate_liveness_probe() {  # <meta> <id> <full|poll>
  local meta=$1 id=$2 mode=$3
  FM_SM_LIVE_STATUS=skipped FM_SM_LIVE_STATE=unknown FM_SM_LIVE_KILL=0 FM_SM_LIVE_RESUME=0
  FM_SM_LIVE_CAUSE='' FM_SM_LIVE_WHERE='' FM_SM_LIVE_REASON='' FM_SM_LIVE_LINE=''
  FM_SM_LIVE_UNREACHABLE_HOST='' FM_SM_LIVE_REACHABLE_HOST='' FM_SM_LIVE_UNREADABLE_REMOTE=0
  local window harness remote_host remote_rc out agent_state readiness_reason remote_backend
  window=$(fm_meta_get "$meta" window)
  [ -n "$window" ] || { FM_SM_LIVE_STATUS=silent; return 0; }
  harness=$(fm_meta_get "$meta" harness)
  remote_host=$(fm_meta_get "$meta" remote_host)
  if [ -n "$remote_host" ]; then
    # A confirmed transport failure (initial attempt + 1 confirmation retry)
    # answers for every other mate on that host in this pass, so a down host
    # costs at most 2 failed SSH attempts (2 * ConnectTimeout + 1s for
    # connection-setup timeouts; established-connection drops follow
    # bin/fm-on.sh's ServerAlive bound), not one per mate. A long-lived caller
    # (the watcher tick) clears FM_SM_LIVE_DOWN_HOSTS per pass.
    case " ${FM_SM_LIVE_DOWN_HOSTS:-} " in
      *" $remote_host "*)
        FM_SM_LIVE_UNREACHABLE_HOST=$remote_host
        FM_SM_LIVE_REASON="remote host unavailable earlier in this pass; route preserved on $remote_host"
        return 0
        ;;
    esac
    if [ "$mode" = full ]; then
      remote_rc=0
      fm_remote_readiness_ensure "$FM_SM_LIVE_LIB_DIR" "$id" || remote_rc=$?
      if [ "$remote_rc" -eq 255 ] && [ "${FM_REMOTE_READINESS_REPAIR_UNKNOWN:-0}" = 1 ]; then
        # Mutating `doctor --fix` returned 255 (completion unknown) and was not
        # retried. Reconcile once with a read-only doctor check before declaring
        # the whole host unreachable.
        sleep 1
        remote_rc=0
        FM_REMOTE_READINESS_OUT=$("$FM_SM_LIVE_LIB_DIR/fm-on.sh" "$id" fm-remote-doctor.sh < /dev/null 2>&1) || remote_rc=$?
      fi
      if [ "$remote_rc" -eq 255 ]; then
        FM_SM_LIVE_DOWN_HOSTS="${FM_SM_LIVE_DOWN_HOSTS:-} $remote_host"
        FM_SM_LIVE_UNREACHABLE_HOST=$remote_host
        FM_SM_LIVE_REASON="remote host unavailable or endpoint state unknown; route preserved on $remote_host"
        return 0
      fi
      if [ "$remote_rc" -ne 0 ]; then
        readiness_reason=$(printf '%s\n' "$FM_REMOTE_READINESS_OUT" \
          | awk '/^check [^=]+=(fixable|human):|^action:|^error:/ { print; exit }')
        [ -n "$readiness_reason" ] || readiness_reason=$(fm_sm_live_first_line "$FM_REMOTE_READINESS_OUT")
        [ -n "$readiness_reason" ] || readiness_reason="unknown readiness failure"
        FM_SM_LIVE_REASON="remote readiness failed on $remote_host: $readiness_reason"
        return 0
      fi
    fi
    remote_rc=0
    fm_remote_readiness_run_readonly "$FM_SM_LIVE_LIB_DIR" "$id" \
      fm-remote-secondmate-control.sh state "$id" || remote_rc=$?
    out=$FM_REMOTE_READINESS_PROBE_OUT
    if [ "$remote_rc" -eq 255 ]; then
      FM_SM_LIVE_DOWN_HOSTS="${FM_SM_LIVE_DOWN_HOSTS:-} $remote_host"
      FM_SM_LIVE_UNREACHABLE_HOST=$remote_host
      FM_SM_LIVE_REASON="remote host unavailable or endpoint state unknown; route preserved on $remote_host"
      return 0
    fi
    if [ "$remote_rc" -ne 0 ]; then
      FM_SM_LIVE_UNREADABLE_REMOTE=1
      FM_SM_LIVE_REASON="remote endpoint probe unreadable on $remote_host"
      return 0
    fi
    FM_SM_LIVE_REACHABLE_HOST=$remote_host
    agent_state=$(printf '%s\n' "$out" | tail -1)
    FM_SM_LIVE_STATE=$agent_state
    remote_backend=$(fm_meta_get "$meta" remote_backend)
    if [ "$remote_backend" = orca ]; then
      case "$agent_state" in
        alive)
          if [ "$mode" = full ]; then
            fm_sm_live_check_remote_route "$id" "$remote_host" orca || return 0
          fi
          FM_SM_LIVE_STATUS=alive
          FM_SM_LIVE_LINE="remote secondmate $id already live (host=$remote_host)"
          ;;
        ambiguous)
          FM_SM_LIVE_REASON="remote endpoint state is ambiguous on $remote_host"
          ;;
        unreadable)
          FM_SM_LIVE_UNREADABLE_REMOTE=1
          FM_SM_LIVE_REASON="Orca remote endpoint is $agent_state on $remote_host; it is not relaunched onto Herdr"
          ;;
        *)
          FM_SM_LIVE_REASON="Orca remote endpoint is $agent_state on $remote_host; it is not relaunched onto Herdr"
          ;;
      esac
      return 0
    fi
    case "$agent_state" in
      alive)
        if [ "$mode" = full ]; then
          fm_sm_live_check_remote_route "$id" "$remote_host" herdr || return 0
        fi
        FM_SM_LIVE_STATUS=alive
        FM_SM_LIVE_LINE="remote secondmate $id already live (host=$remote_host)"
        ;;
      dead|missing)
        FM_SM_LIVE_STATUS=relaunchable
        FM_SM_LIVE_CAUSE="remote endpoint $agent_state on its configured host"
        FM_SM_LIVE_WHERE="host=$remote_host"
        ;;
      unreadable)
        FM_SM_LIVE_UNREADABLE_REMOTE=1
        FM_SM_LIVE_REASON="remote endpoint state is $agent_state on $remote_host"
        ;;
      ambiguous|unverified)
        FM_SM_LIVE_REASON="remote endpoint state is $agent_state on $remote_host"
        ;;
      *)
        FM_SM_LIVE_REASON="remote endpoint returned an invalid state"
        ;;
    esac
    return 0
  fi

  local backend target
  backend=$(fm_backend_of_meta "$meta")
  target=$(fm_backend_target_of_meta "$meta")
  [ -n "$target" ] || target="$window"
  agent_state=$(fm_backend_agent_state "$backend" "$target" 2>/dev/null) || agent_state=unreadable
  # An Orca restart turns every old handle stale while the desktop app
  # re-attaches its terminals under new ones, so a missing seat is gone only
  # when Orca also lists no live terminal in the home's entry but other seats'
  # panes provably running another session.
  # fm_backend_agent_state loaded the adapter only in its own subshell.
  if [ "$backend" = orca ] && [ "$agent_state" = missing ] \
    && { ! fm_backend_source orca \
      || [ "$(fm_backend_orca_endpoint_absence_recheck "$target" "$(fm_meta_get "$meta" orca_worktree_id)" \
        "$harness" "$(fm_meta_get "$meta" agent_session_id)")" != gone ]; }; then
    agent_state=ambiguous
  fi
  case "$harness" in
    claude|codex|opencode|pi|pi-signed|grok|kimi|omp|agy) ;;
    *)
      case "$agent_state" in dead|missing) agent_state=unverified-harness ;; esac
      ;;
  esac
  FM_SM_LIVE_STATE=$agent_state
  case "$agent_state" in
    alive)
      FM_SM_LIVE_STATUS=alive
      FM_SM_LIVE_LINE="secondmate $id already live (backend=$backend)"
      ;;
    dead|missing)
      FM_SM_LIVE_STATUS=relaunchable
      if [ "$agent_state" = dead ] && [ "$backend" = t3code ]; then
        FM_SM_LIVE_RESUME=1
        FM_SM_LIVE_CAUSE="a failed run on its still-readable T3 thread, resumed in place"
      elif [ "$agent_state" = dead ]; then
        FM_SM_LIVE_KILL=1
        FM_SM_LIVE_CAUSE="confirmed agent absence on existing endpoint"
      else
        # A T3 thread reads missing once archived, which T3 may still be
        # finishing; its idempotent kill re-proves the close before a
        # replacement thread is launched.
        [ "$backend" != t3code ] || FM_SM_LIVE_KILL=1
        FM_SM_LIVE_CAUSE="recorded endpoint confidently missing"
      fi
      FM_SM_LIVE_WHERE="backend=$backend"
      ;;
    ambiguous)
      FM_SM_LIVE_REASON="existing endpoint has ambiguous agent process (backend=$backend)"
      ;;
    unreadable)
      FM_SM_LIVE_REASON="endpoint probe unreadable (backend=$backend)"
      ;;
    unverified-harness)
      FM_SM_LIVE_REASON="recorded harness '$harness' is unverified for recovery (backend=$backend)"
      ;;
    *)
      FM_SM_LIVE_REASON="agent recovery classifier unverified (backend=$backend)"
      ;;
  esac
  return 0
}

# fm_secondmate_liveness_relaunch <meta> <id> [timeout-secs]
#
# Acts on a `relaunchable` probe verdict for <id>: takes the per-home relaunch
# lock, records the attempt, kills a confirmed-dead local endpoint if required
# (FM_SM_LIVE_KILL), runs the guarded spawn, then records its outcome.
# On t3code a close that cannot be proven stops there: the thread and its
# metadata stay as recorded, the verdict becomes skipped, and nothing is
# spawned, because a second thread beside a live one is the duplicate
# supervisor recovery must never create. Other backends keep their existing
# best-effort kill. FM_SM_LIVE_RESUME instead sends the endpoint's backend
# resume turn and spawns nothing.
# The header owns the lock-wait bounds. A positive timeout separately
# wraps the spawn in fm_run_timed so a watcher poll stays bounded; 124/137 mean
# the bound fired. Returns the spawn exit status; combined spawn output is in
# FM_SM_LIVE_OUT and the status in FM_SM_LIVE_RC. When the lock wait expires,
# the ledger cannot be read, or the attempt row cannot be appended, nothing is
# killed or spawned and no attempt is recorded: the verdict becomes
# FM_SM_LIVE_STATUS=skipped with FM_SM_LIVE_REASON set and this returns 1;
# FM_SM_LIVE_BUSY=1 marks the lock-wait expiry, where another relaunch is
# in flight. Caller holds the liveness lock and owns reporting.
fm_secondmate_liveness_relaunch() {  # <meta> <id> [timeout-secs]
  local meta=$1 id=$2 timeout=${3:-} relaunch_lock wait_seconds rc=0 owner
  FM_SM_LIVE_OUT='' FM_SM_LIVE_RC=0 FM_SM_LIVE_BUSY=0
  if ! fm_secondmate_liveness_recent_attempts "$id" 0 >/dev/null; then
    FM_SM_LIVE_STATUS=skipped
    FM_SM_LIVE_REASON="relaunch ledger $STATE/.secondmate-relaunch-$id is unreadable; endpoint left $FM_SM_LIVE_STATE"
    FM_SM_LIVE_RC=1
    return 1
  fi
  fm_sm_live_require_locks || return 1
  relaunch_lock="$STATE/.secondmate-relaunch.lock"
  wait_seconds=${timeout:-600}
  if ! fm_lock_acquire_wait_bounded "$relaunch_lock" "$wait_seconds"; then
    FM_SM_LIVE_STATUS=skipped FM_SM_LIVE_BUSY=1
    FM_SM_LIVE_REASON="another secondmate relaunch still owns the per-home relaunch lock after ${wait_seconds}s; endpoint left $FM_SM_LIVE_STATE"
    FM_SM_LIVE_RC=1
    return 1
  fi
  if ! fm_secondmate_liveness_ledger_add "$id" attempt; then
    fm_lock_release "$relaunch_lock" || true
    FM_SM_LIVE_STATUS=skipped
    FM_SM_LIVE_REASON="relaunch ledger $STATE/.secondmate-relaunch-$id is unwritable; endpoint left $FM_SM_LIVE_STATE"
    FM_SM_LIVE_RC=1
    return 1
  fi
  if [ "$FM_SM_LIVE_KILL" = 1 ]; then
    local backend target window
    backend=$(fm_backend_of_meta "$meta")
    target=$(fm_backend_target_of_meta "$meta")
    if [ -z "$target" ]; then
      window=$(fm_meta_get "$meta" window)
      target=$window
    fi
    if [ "$backend" != t3code ]; then
      if [ -n "$target" ]; then
        if [ "$backend" = rex ]; then
          local home
          home=$(fm_meta_get "$meta" home)
          [ -n "$home" ] || home=$(fm_meta_get "$meta" worktree)
          ( unset FM_ROOT_OVERRIDE; FM_HOME="$home" FM_ROOT="$home" STATE="$home/state" fm_backend_kill "$backend" "$target" ) 2>/dev/null || true
        else
          fm_backend_kill "$backend" "$target" 2>/dev/null || true
        fi
      fi
    elif [ -n "$target" ] && ! fm_backend_kill "$backend" "$target" 2>/dev/null; then
      fm_secondmate_liveness_ledger_add "$id" failed || true
      FM_SM_LIVE_STATUS=skipped
      fm_lock_release "$relaunch_lock" || true
      FM_SM_LIVE_REASON="could not prove the old $backend endpoint $target closed; it and its record are left in place, not replaced"
      FM_SM_LIVE_RC=1
      return 1
    fi
  fi
  if [ "$FM_SM_LIVE_RESUME" = 1 ]; then
    local target
    target=$(fm_backend_target_of_meta "$meta")
    if fm_backend_source t3code && FM_SM_LIVE_OUT=$(fm_backend_t3code_resume_failed "$target" 2>&1); then
      fm_secondmate_liveness_ledger_add "$id" relaunched || true
    else
      rc=$?
      FM_SM_LIVE_RC=$rc
      fm_secondmate_liveness_ledger_add "$id" failed || true
    fi
    fm_lock_release "$relaunch_lock" || true
    return "$rc"
  fi
  # Orca is never auto-detected, so a seat recorded there is relaunched there.
  local -a spawn_backend=()
  [ "$(fm_backend_of_meta "$meta")" != orca ] || spawn_backend=(--backend orca)
  # The caller's control-lock hold delegates an Orca restore handoff to owner resume.
  fm_current_pid owner || owner=
  if [ -n "$timeout" ]; then
    FM_SM_LIVE_OUT=$(FM_CONTROL_LOCK_OWNER=$owner FM_SPAWN_NO_GUARD=1 fm_run_timed "$timeout" "$FM_ROOT/bin/fm-spawn.sh" "$id" --secondmate ${spawn_backend[@]+"${spawn_backend[@]}"} 2>&1) || rc=$?
  else
    FM_SM_LIVE_OUT=$(FM_CONTROL_LOCK_OWNER=$owner FM_SPAWN_NO_GUARD=1 "$FM_ROOT/bin/fm-spawn.sh" "$id" --secondmate ${spawn_backend[@]+"${spawn_backend[@]}"} 2>&1) || rc=$?
  fi
  FM_SM_LIVE_RC=$rc
  if [ "$rc" -eq 0 ]; then
    fm_secondmate_liveness_ledger_add "$id" relaunched || true
  else
    fm_secondmate_liveness_ledger_add "$id" failed || true
  fi
  fm_lock_release "$relaunch_lock" || true
  return "$rc"
}
