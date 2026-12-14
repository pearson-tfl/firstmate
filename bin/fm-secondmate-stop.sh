#!/usr/bin/env bash
# fm-secondmate-stop.sh - stop a persistent secondmate on the captain's word and
# keep it stopped until the captain wakes it.
#
# Usage: fm-secondmate-stop.sh <secondmate-id>
#
# Writes the captain-stop record state/.secondmate-stopped-<id> in this parent
# home, then stops the mate's agent: a local mate through
# bin/fm-control.sh <id> exit, a remote one through
# bin/fm-on.sh <id> fm-remote-secondmate-control.sh stop <id>. A local tmux or
# Herdr endpoint is then closed before a relaunch. Orca retains an unproven
# remaining shell under its backend cleanup admission limit, so a later wake
# may refuse rather than launch over it. Nothing else is torn down: the mate's
# home, worktrees, endpoint record,
# registry route, and unlanded work all stay. While the record stands, the bootstrap
# liveness sweep and the watcher liveness tick leave the mate down
# (bin/fm-secondmate-liveness-lib.sh fm_secondmate_stopped).
# Wake it with bin/fm-spawn.sh <id> --secondmate, which clears the record.
#
# The record is written before the stop, so a liveness pass can never relaunch
# the mate between its exit and the record. It stays when the stop fails,
# because the captain's intent stands: rerun this command to retry the stop.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { printf 'error: %s\n' "$1" >&2; exit 1; }
usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; }

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
[ "$#" -eq 1 ] && [ -n "$1" ] || { usage >&2; exit 2; }
ID=$1
case "$ID" in *[!A-Za-z0-9._-]*) die "invalid secondmate id: $ID" ;; esac
[ -n "${FM_HOME:-}" ] && [ -d "$FM_HOME" ] || die "FM_HOME must name this parent firstmate home"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
META="$STATE/$ID.meta"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"

[ -f "$META" ] && [ "$(fm_meta_get "$META" kind)" = secondmate ] \
  || die "no secondmate '$ID' in $STATE"

printf '%s\tcaptain\n' "$(date +%s)" > "$STATE/.secondmate-stopped-$ID" \
  || die "could not write the captain-stop record for $ID"
unreadable_clear_rc=0
rm -f "$STATE/.secondmate-unreadable-$ID" 2>/dev/null || unreadable_clear_rc=1

rc=0
if [ -n "$(fm_meta_get "$META" remote_host)" ]; then
  "$SCRIPT_DIR/fm-on.sh" "$ID" fm-remote-secondmate-control.sh stop "$ID" < /dev/null || rc=$?
else
  fm_backend_validate_task_endpoint "$META" "$ID" || exit 1
  BACKEND=$FM_BACKEND_VALIDATED_BACKEND TARGET=$FM_BACKEND_VALIDATED_TARGET
  fm_backend_source "$BACKEND" || exit 1
  endpoint_state() { fm_backend_agent_state "$BACKEND" "$TARGET" 2>/dev/null || true; }
  case "$BACKEND:$(endpoint_state)" in
    # An earlier stop already closed this endpoint (below), the same evidence
    # liveness would relaunch on, so a repeat stop has nothing left to do.
    tmux:missing|herdr:missing|orca:missing) echo "already-stopped $ID (endpoint $TARGET is closed)" ;;
    *)
      "$SCRIPT_DIR/fm-control.sh" "$ID" exit || rc=$?
      # A tmux or Herdr endpoint keeps the agent's shell after the exit; close it
      # once the agent is proven gone, so the ordinary spawn can wake the mate.
      case "$rc:$BACKEND" in
        0:tmux|0:herdr)
          if [ "$(endpoint_state)" = dead ] && ! fm_backend_kill "$BACKEND" "$TARGET" 2>/dev/null; then
            echo "warning: the agent-less endpoint $TARGET could not be closed; close it before waking $ID" >&2
          fi
          ;;
        0:orca)
          if [ "$(endpoint_state)" != missing ]; then
            if ! fm_backend_orca_close_empty "$TARGET" "$(fm_meta_get "$META" orca_worktree_id)" \
              "$(fm_meta_get "$META" worktree)"; then
              fm_backend_orca_seat_alert empty "$TARGET" \
                "Orca seat $ID retained terminal $TARGET in workspace $(fm_meta_get "$META" orca_worktree_id): emptiness could not be proven; no probe or close was sent." >&2 || true
            else
              fm_backend_orca_alert_clear empty "$TARGET" || true
            fi
          fi
          ;;
      esac
      ;;
  esac
fi
[ "$rc" -eq 0 ] || die "secondmate $ID did not confirm its stop (exit $rc); it stays recorded as stopped, so liveness will not relaunch it - rerun this command to retry, or wake it with bin/fm-spawn.sh $ID --secondmate"
[ "$unreadable_clear_rc" -eq 0 ] || die "secondmate $ID stopped, but $STATE/.secondmate-unreadable-$ID could not be cleared"
echo "stopped: $ID (wake with bin/fm-spawn.sh $ID --secondmate)"
