#!/usr/bin/env bash
# Pane-free Claude away supervision, owned by the asyncRewake Stop hook.
# Called only from fm-claude-stop-autoarm.sh after its foreign-host checks.
# On the first Stop after /afk or an away startup, start fm-afk-start.sh as a
# tracked child, then wait for its durable delivery spool. Existing queued
# messages are replayed first. Each accepted envelope is published as a Claude
# operational-inbox record, then emitted on stderr with exit 2 to wake a turn.
# Stop-hook feedback is automatic supervision, never the captain's return.
#
# One home-scoped lock admits one hook. Its own daemon is terminated and reaped
# on every exit, including cancellation and timeout; no detached child remains.
# No terminal, global process sweep, account setting, or host opt-out is used.
# A foreign lock, unrelated helm, absent away posture, or foreign host is inert.
# Startup is driven by the ordinary initial turn's Stop as well as /afk's Stop.
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FM_HOME=${FM_HOME:-$(cd "$DIR/.." && pwd)}
STATE=${FM_STATE_OVERRIDE:-$FM_HOME/state}
# shellcheck source=bin/fm-session-lock-lib.sh
. "$DIR/fm-session-lock-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-claude-primary-lib.sh
. "$DIR/fm-claude-primary-lib.sh"
# shellcheck source=bin/fm-operational-input.sh
. "$DIR/fm-operational-input.sh"
# shellcheck source=bin/fm-afk-contract.sh
. "$DIR/fm-afk-contract.sh"

fm_claude_pane_free_primary "$FM_HOME" "$STATE" || exit 0
[ -e "$STATE/.afk" ] || fm_afk_contract_present "$STATE" || exit 0
[ ! -e "$STATE/.afk-return-catchup" ] || exit 0
LOCK="$STATE/.claude-away-hook.lock"
fm_lock_try_acquire "$LOCK" || exit 0
DAEMON_PID=
cleanup() {
  local attempt=0
  if [ -n "$DAEMON_PID" ]; then
    # Return owns the daemon's shutdown flush. Do not send a second TERM into
    # its cleanup trap while the lifecycle owner is already stopping it.
    while [ -e "$STATE/.afk-return-catchup" ] && kill -0 "$DAEMON_PID" 2>/dev/null \
      && [ "$attempt" -lt 100 ]; do
      sleep 0.1
      attempt=$((attempt + 1))
    done
    if kill -0 "$DAEMON_PID" 2>/dev/null; then kill "$DAEMON_PID" 2>/dev/null || true; fi
    wait "$DAEMON_PID" 2>/dev/null || true
    # A host cancellation can bypass the child's trap. Remove only this
    # reaped child's stale pid record, never a successor daemon's record.
    if [ "$(head -n 1 "$STATE/.supervise-daemon.pid" 2>/dev/null)" = "$DAEMON_PID" ] \
      && ! kill -0 "$DAEMON_PID" 2>/dev/null; then
      rm -f "$STATE/.supervise-daemon.pid"
    fi
  fi
  if fm_claude_away_hook_alive "$STATE" "$$"; then
    rm -f "$STATE/.claude-away-hook-loaded"
  fi
  fm_lock_release "$LOCK"
}
trap cleanup EXIT
trap 'exit 0' TERM INT HUP
IDENTITY=$(fm_pid_identity "$$") || exit 0
MARKER=$(mktemp "$STATE/.claude-away-hook-loaded.XXXXXX") || exit 0
printf '%s\n%s\n' "$$" "$IDENTITY" > "$MARKER" && mv "$MARKER" "$STATE/.claude-away-hook-loaded" || exit 0
QUEUE="$STATE/extensions/claude-primary-watch/deliveries"

# Commit transport before acknowledging the spool. If publication fails, keep
# the message for replay; a duplicate after a crash is preferable to loss.
deliver() {
  local file message kind body doorbell
  for file in "$QUEUE"/*.msg; do
    [ -f "$file" ] || continue
    message=$(cat "$file") || return 1
    fm_operational_generic_kind "$message" kind || return 1
    fm_operational_input_body "$message" body || return 1
    fm_operational_record_write "$STATE" "$kind" "$body" doorbell || return 1
    fm_claude_pane_free_primary "$FM_HOME" "$STATE" || return 1
    mkdir -p "$QUEUE/handled" || return 1
    mv "$file" "$QUEUE/handled/$(basename "$file")" || return 1
    printf '%s\n%s\n' "$doorbell" \
      'Automatic away supervision, not the captain returning. Open the operational record named above, handle its events under the existing away posture, and keep the away record unless the actual captain returns.' >&2
    return 2
  done
  return 0
}

# Sourcing fm-afk-start below intentionally isolates its STATE and job-table
# changes; subsequent code uses this hook's original state and child pid.
# shellcheck disable=SC2031
while fm_claude_pane_free_primary "$FM_HOME" "$STATE"; do
  [ -e "$STATE/.afk" ] || fm_afk_contract_present "$STATE" || exit 0
  [ ! -e "$STATE/.afk-return-catchup" ] || exit 0
  deliver; RC=$?
  [ "$RC" -ne 2 ] || exit 2
  [ "$RC" -eq 0 ] || { printf 'Claude away supervision could not deliver its durable escalation; it remains queued.\n' >&2; exit 2; }
  if [ -z "$DAEMON_PID" ]; then
    # Refresh the flag from the record without clearing an interrupted daemon's
    # undelivered buffer. Isolate fm-afk-start's source-time shell options.
    (
      # The launcher owns the same lock during return. Recheck posture inside
      # that lock so a completed return cannot be undone by a late refresh.
      # shellcheck source=bin/fm-afk-launch.sh
      . "$DIR/fm-afk-launch.sh"
      fm_afk_launch_lock_acquire || exit 1
      trap fm_afk_launch_lock_release EXIT
      [ ! -e "$STATE/.afk-return-catchup" ] || exit 3
      [ -e "$STATE/.afk" ] || fm_afk_contract_present "$STATE" || exit 3
      fm_afk_launch_flag_write
    )
    PREPARED=$?
    [ "$PREPARED" -ne 3 ] || exit 0
    [ "$PREPARED" -eq 0 ] || { printf 'Claude away supervision could not prepare its posture flag.\n' >&2; exit 2; }
    [ ! -e "$STATE/.afk-return-catchup" ] || exit 0
    [ -e "$STATE/.afk" ] || fm_afk_contract_present "$STATE" || exit 0
    FM_AFK_STATE_PREPARED=1 FM_DAEMON_PRIMARY_HARNESS=claude \
      FM_SUPERVISOR_BACKEND=claude FM_SUPERVISOR_TARGET=$$ \
      "$DIR/fm-afk-start.sh" >> "$STATE/.claude-away-daemon.log" 2>&1 &
    DAEMON_PID=$!
  elif ! kill -0 "$DAEMON_PID" 2>/dev/null; then
    # Return writes this record before stopping the daemon, and clears the
    # posture only after its flush. That deliberate shutdown is not a failure.
    [ ! -e "$STATE/.afk-return-catchup" ] || exit 0
    [ -e "$STATE/.afk" ] || fm_afk_contract_present "$STATE" || exit 0
    printf 'Claude away supervision stopped unexpectedly; inspect state/.claude-away-daemon.log before restarting it.\n' >&2
    exit 2
  fi
  sleep 1
done
