#!/usr/bin/env bash
# fm-parent-channel-lib.sh - the one owner of a secondmate home's parent channel.
#
# WHY THIS EXISTS. A secondmate is a firstmate in its own home, and nobody reads
# its chat: the captain and the main firstmate see only what is appended to the
# parent channel. A mate can satisfy AGENTS.md's address rule in local chat
# while skipping the charter's return-channel instruction, so a PR-ready result,
# finding, decision, blocker, or failure never reaches the parent.
# Four such misses were observed on 2026-09-02 across two mate homes; the
# watcher had delivered the parent's request each time and the work was done.
# The problem is therefore not one missed PR notice but every captain-facing
# outcome that depends on the model remembering to write to the channel.
# The fix is structural: every script that RECORDS a captain-facing outcome in a
# mate home publishes it on the parent channel itself, so delivery never
# depends on the model. This library owns where that channel lives and how a
# line is appended to it. The publishers are:
#   - bin/fm-inactive-reconcile.sh   a direct child's terminal done or failed
#                                    ledger line, on every watcher poll, plus
#                                    the silent-ledger inactive-outcome fallback
#   - bin/fm-pr-check.sh             a registered PR-ready line carrying the
#                                    canonical URL
#   - bin/fm-captain-hold.sh         a task held for the captain and its answer
#   - bin/fm-merge-outcome-lib.sh    a merged PR
#   - bin/fm-teardown.sh             the child's final ledger line, refusing to
#                                    remove the child while it is undelivered
#   - bin/fm-secondmate-report.sh     a marked request's correlated answer,
#                                    with this resolver choosing its destination
# The mate's own appends are reserved for judgement (bin/fm-brief.sh charter).
# docs/secondmate-parent-channel.md records the design and its coverage.
#
# THE CHANNEL. It is resolved from the home's own durable identity and parent
# binding, never from a caller's choice:
#   - the .fm-secondmate-home marker names the mate's id in its parent home;
#   - the .fm-secondmate-parent record (bin/fm-secondmate-parent-lib.sh) names
#     the route: a local route reports into the parent home's
#     state/<mate-id>.status, a remote route into this home's own
#     state/parent-replies.status, which the parent's remote reply adapter
#     mirrors line for line into that same parent file
#     (docs/remote-secondmates.md).
# The parent watcher classifies lines there exactly as it classifies any
# crewmate's status stream, so a captain-relevant line becomes a parent wake.
#
# Line syntax and retry equivalence are owned by fm-classify-lib.sh.
# An existing destination must be a regular, non-symlinked file; a missing one
# is created with its directory.
#
# Return codes, shared by every entry point that resolves the channel:
#   0  resolved, or appended / already present
#   1  this is a main home (no .fm-secondmate-home marker): nothing to report
#   2  the identity marker exists but is unusable (symlink, NUL, bad id)
#   3  the parent binding is missing or unreadable
#   4  the append itself failed
# A caller that has already recorded the outcome locally must surface a
# non-zero return rather than treat it as delivered.
#
# Sourced by the publishers above and by tests. No side effects on source.

_FM_PARENT_CHANNEL_LIB_DIR="$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)"
# shellcheck source=bin/fm-secondmate-parent-lib.sh
. "$_FM_PARENT_CHANNEL_LIB_DIR/fm-secondmate-parent-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$_FM_PARENT_CHANNEL_LIB_DIR/fm-classify-lib.sh"

# shellcheck disable=SC2034 # Output globals read by sourcing callers.
FM_PARENT_CHANNEL_ID=
# shellcheck disable=SC2034 # Output globals read by sourcing callers.
FM_PARENT_CHANNEL_ROUTE=

# A mate id is used as a file-name component in the parent home, so it is
# accepted only when it is path-safe: no empty value, leading dot, slash, or
# character outside [A-Za-z0-9._-].
_fm_parent_channel_id_valid() {  # <id>
  local id=${1-}
  local LC_ALL=C
  case "$id" in
    ''|.*|*/*|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
}

# The secondmate identity of <home>, printed, or non-zero for a main home (1)
# or an unusable identity marker (2).
fm_parent_channel_home_id() {  # <home>
  local home=$1 marker id
  marker="$home/.fm-secondmate-home"
  if [ ! -e "$marker" ] && [ ! -L "$marker" ]; then
    return 1
  fi
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 2
  [ "$(wc -c < "$marker")" -eq "$(LC_ALL=C tr -d '\0' < "$marker" | wc -c)" ] || return 2
  id=$(cat "$marker" 2>/dev/null) || return 2
  _fm_parent_channel_id_valid "$id" || return 2
  printf '%s\n' "$id"
}

# Resolve the channel destination for <home> whose state dir is <state>.
# Prints the destination path and sets FM_PARENT_CHANNEL_ID and
# FM_PARENT_CHANNEL_ROUTE. Returns 1 for a main home, 2 for an unusable
# marker, 3 for a missing or unreadable parent binding.
fm_parent_channel_destination() {  # <home> <state>
  local home=$1 state=$2 id rc=0
  FM_PARENT_CHANNEL_ID=
  FM_PARENT_CHANNEL_ROUTE=
  id=$(fm_parent_channel_home_id "$home") || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  fm_secondmate_parent_record_parse "$home/.fm-secondmate-parent" || return 3
  case "$FM_SECONDMATE_PARENT_ROUTE" in
    local)
      [ -n "$FM_SECONDMATE_PARENT_HOME" ] || return 3
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ID=$id
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ROUTE=local
      printf '%s/state/%s.status\n' "$FM_SECONDMATE_PARENT_HOME" "$id"
      ;;
    remote)
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ID=$id
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ROUTE=remote
      printf '%s/parent-replies.status\n' "$state"
      ;;
    *) return 3 ;;
  esac
}

# The outbound parent-channel status path that lives INSIDE <state>, printed,
# when <home> is a remote mate; non-zero for a main home, a local mate, or an
# unusable identity or binding. Only the remote route resolves the channel into
# the mate's own state dir, so parent-replies.status there is the mate's parent
# channel rather than a self-home task status file: a home's own status scans
# and decision folds exclude exactly this resolved path (the same special case
# fm-pending-reply-lib.sh's wrong-home detection applies). A local mate's
# channel lives in the parent home's state/<id>.status, which the parent's
# scans must keep classifying, so only the remote route resolves here.
fm_parent_channel_outbound_status() {  # <home> <state>
  local home=$1 state=$2 destination rc=0
  destination=$(fm_parent_channel_destination "$home" "$state") || rc=$?
  [ "$rc" -eq 0 ] || return 1
  # The substitution above ran the resolver in a subshell, so its route global
  # died with it; resolve once more in this shell (stdout discarded, the same
  # shape fm-pending-reply-lib.sh's wrong-home detection uses) so the route
  # check reads the resolver's own verdict rather than re-deriving it.
  fm_parent_channel_destination "$home" "$state" >/dev/null || return 1
  [ "$FM_PARENT_CHANNEL_ROUTE" = remote ] || return 1
  printf '%s\n' "$destination"
}

# Fold <text> onto one bounded line, so a note copied from a child ledger or a
# hold reason cannot break the channel's line framing.
fm_parent_channel_clean_note() {  # <text>
  printf '%s' "$1" | LC_ALL=C tr '\t\r\n' '   ' | cut -c1-1200
}

# Append <line> once, using fm-classify-lib.sh's retry contract. Time-insensitive:
# the caller declaring a new event is the one that stamps it.
fm_parent_channel_append_once() {  # <path> <line> [source-home] [source-state]
  local path=$1 line=$2 home=${3:-${FM_HOME:-}} state=${4:-${FM_STATE_OVERRIDE:-}} outbound
  if [ -e "$path" ] || [ -L "$path" ]; then
    [ -f "$path" ] && [ ! -L "$path" ] || return 1
  else
    mkdir -p "$(dirname "$path")" || return 1
  fi
  if ! status_event_recorded "$path" "$line"; then
    printf '%s\n' "$line" >> "$path" || return 1
  fi
  # Remote outbound lines are queued by the receiving mirror. A local report
  # is spooled before returning, so retiring its source cannot lose delivery.
  fm_report_delivery_fields "$line" || return 0
  if [ -n "$home" ] && outbound=$(fm_parent_channel_outbound_status "$home" "${state:-$home/state}") \
    && [ "$path" = "$outbound" ]; then
    return 0
  fi
  fm_report_delivery_collect "${path%/*}" "$line"
}

# Publish one parent-facing line from <home>. See the return codes above.
fm_parent_channel_report() {  # <home> <state> <line>
  local home=$1 state=$2 line=$3 destination rc=0
  destination=$(fm_parent_channel_destination "$home" "$state") || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  fm_parent_channel_append_once "$destination" "$(status_stamp_line "$line")" "$home" "$state" || return 4
}

# Addressed reports: [to=<seat[,seat...]>] [event=<16 lowercase hex>]
# are fixed fields in the status PREFIX, never inferred from report prose.
# main names this routing home's primary seat; other IDs must resolve uniquely
# in its existing secondmate registry. fm-send --report queues into the seat's
# existing fm-inbox note channel with request-id=report-<event>-<recipient>.
# The note's handled/ move is the recipient acknowledgement, not enqueue or a
# successful SSH return. No prompt, endpoint read, or model is on this path.
#
# The retry outbox reuses fm-task-inbox records under state/report-delivery,
# indexed by recipient and event ID; only an acknowledgement moves a record to
# handled/. The source log may then disappear without losing pending delivery.
# The existing watcher starts --deliver off its critical path, at most once per
# FM_REPORT_RETRY_SECS (default 90), with one bounded attempt per pending report.
# There is no timer, busy loop, retry limit, or silent expiry here.
fm_report_delivery_recipients_valid() {
  local rest=${1:-} seat
  while :; do
    seat=${rest%%,*}
    _fm_parent_channel_id_valid "$seat" || return 1
    case "$rest" in
      *,*) rest=${rest#*,} ;;
      *) return 0 ;;
    esac
  done
}

fm_report_delivery_fields() {  # <status-line>; output globals
  local prefix=${1%%:*} to_re='\[to=([^]]+)\]' event_re='\[event=([a-f0-9]{16})\]'
  FM_REPORT_TO=''
  FM_REPORT_EVENT=''
  [[ "$prefix" =~ $to_re ]] || return 1
  FM_REPORT_TO=${BASH_REMATCH[1]}
  fm_report_delivery_recipients_valid "$FM_REPORT_TO" || return 1
  prefix=${prefix/"[to=$FM_REPORT_TO]"/}
  [[ ! "$prefix" =~ $to_re ]] || return 1
  [[ "$prefix" =~ $event_re ]] || return 1
  FM_REPORT_EVENT=${BASH_REMATCH[1]}
  prefix=${prefix/"[event=$FM_REPORT_EVENT]"/}
  [[ ! "$prefix" =~ $event_re ]]
}

# Re-read at the receiving publication boundary as well as before transport:
# stdin consumption or other publication work may wait while a home is replaced.
fm_report_delivery_recipient_matches() {  # <home> <seat>
  local destination=$1 seat=$2 identity
  [ -d "$destination/state" ] && [ ! -L "$destination" ] || return 1
  if [ "$seat" = main ]; then
    [ ! -e "$destination/.fm-secondmate-home" ] && [ ! -L "$destination/.fm-secondmate-home" ]
  else
    identity=$(fm_parent_channel_home_id "$destination") || return 1
    [ "$identity" = "$seat" ]
  fi
}

# stdin is forwarded verbatim; stdout is queued or acknowledged.
fm_report_delivery_send() {  # <--report|--report-receive> <seat> <event>
  local mode=$1 seat=$2 event=$3 destination=${FM_HOME:?} result
  fm_report_delivery_recipients_valid "$seat" && [[ "$seat" != *,* ]] \
    && [[ "$event" =~ ^[a-f0-9]{16}$ ]] || return 2
  if [ "$mode" = --report ] && [ "$seat" != main ]; then
    # shellcheck source=bin/fm-secondmate-registry-lib.sh
    . "$_FM_PARENT_CHANNEL_LIB_DIR/fm-secondmate-registry-lib.sh"
    secondmate_registry_line_for_id "${FM_DATA_OVERRIDE:-$FM_HOME/data}/secondmates.md" "$seat" || return 1
    if [ "$SECONDMATE_REGISTRY_REMOTE" = 1 ]; then
      # shellcheck source=bin/fm-timeout-lib.sh
      . "$_FM_PARENT_CHANNEL_LIB_DIR/fm-timeout-lib.sh"
      # The timeout owner's asynchronous mechanisms close stdin. Preserve the
      # report on fd 3 and reopen it inside the bounded command, on every host.
      fm_run_timed 5 bash -c 'exec "$@" <&3' _ env FM_HOME="$FM_HOME" \
        "$_FM_PARENT_CHANNEL_LIB_DIR/fm-on.sh" --stdin --id "$seat" fm-send.sh --report-receive "$seat" "$event" 3<&0
      return $?
    fi
    destination=$SECONDMATE_REGISTRY_HOME
  fi
  # Do not recreate an absent/offline local home or enqueue to a different seat.
  fm_report_delivery_recipient_matches "$destination" "$seat" || return 1
  result=$(fm_run_timed 5 bash -c 'exec "$@" <&3' _ \
    env FM_HOME="$destination" FM_INBOX_EXPECTED_SEAT="$seat" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    "$_FM_PARENT_CHANNEL_LIB_DIR/fm-inbox.sh" note --request-id "report-$event-$seat" --json - 3<&0) || return 1
  printf '%s' "$result" | python3 -c '
import json, sys
r = json.load(sys.stdin)
if not r.get("saved"):
    sys.exit(1)
print("acknowledged" if r.get("acknowledged") else "queued")'
}

fm_report_delivery_collect() {  # <state-dir> <line>
  local state=$1 line=$2 seat rest record marker
  local STATE FM_WAKE_QUEUE FM_WAKE_QUEUE_LOCK
  STATE=$state
  fm_report_delivery_fields "$line" || return 0
  # No imports or queue writes for ordinary unaddressed status lines.
  if ! declare -F fm_task_inbox_write_idempotent >/dev/null; then
    # shellcheck source=/dev/null
    . "$_FM_PARENT_CHANNEL_LIB_DIR/fm-task-inbox-lib.sh"
  fi
  rest=$FM_REPORT_TO
  while [ -n "$rest" ]; do
    seat=${rest%%,*}
    case "$rest" in *,*) rest=${rest#*,} ;; *) rest= ;; esac
    [ ! -L "$state/report-delivery" ] || return 1
    marker="$state/report-delivery/.collected-$FM_REPORT_EVENT-$seat"
    [ ! -L "$marker" ] || return 1
    [ ! -f "$marker" ] || continue
    record=$(fm_task_inbox_write_idempotent "$state/report-delivery" "$seat" "$line" fire-and-forget "$FM_REPORT_EVENT") || return 1
    [ -n "$record" ] || return 1
    : > "$marker" || return 1
  done
}

fm_report_delivery_tick() {  # <home> <state-dir>
  local home=$1 state=$2 dir lock log line record seat event result scanned rc=0 now previous=0 interval
  local STATE FM_WAKE_QUEUE FM_WAKE_QUEUE_LOCK
  STATE=$state
  # The same durable inbox owner supplies queue framing, locking and event dedup.
  # shellcheck source=/dev/null
  . "$_FM_PARENT_CHANNEL_LIB_DIR/fm-task-inbox-lib.sh"
  dir="$state/report-delivery"
  [ ! -L "$dir" ] || return 1
  mkdir -p "$dir" || return 1
  lock="$dir/.delivery.lock"
  fm_task_inbox_lock_acquire "$lock" || return 1
  now=$(date +%s)
  interval=${FM_REPORT_RETRY_SECS:-90}
  case "$interval" in ''|*[!0-9]*) interval=90 ;; esac
  if [ -f "$dir/.attempt" ]; then IFS= read -r previous < "$dir/.attempt" || previous=0; fi
  case "$previous" in ''|*[!0-9]*) previous=0 ;; esac
  if [ "$((now - previous))" -lt "$interval" ]; then
    fm_lock_release "$lock"
    return 0
  fi
  printf '%s\n' "$now" > "$dir/.attempt" || { fm_lock_release "$lock"; return 1; }
  # Source collection precedes transport and copies to the durable outbox. The
  # remote mate's outbound log is collected at the parent's mirror, not here.
  for log in "$state"/*.status; do
    [ -f "$log" ] && [ ! -L "$log" ] || continue
    if [ "$log" = "$state/parent-replies.status" ] && fm_parent_channel_outbound_status "$home" "$state" >/dev/null; then
      continue
    fi
    if ! scanned=$(python3 - "$log" <<'PY'
import sys
with open(sys.argv[1], encoding='utf-8', errors='replace') as source:
    for line in source:
        if line.endswith('\n') and '[to=' in line.partition(':')[0]:
            sys.stdout.write(line)
PY
    ); then
      rc=1
      continue
    fi
    while IFS= read -r line; do
      fm_report_delivery_collect "$state" "$line" || rc=1
    done <<< "$scanned"
  done
  for record in "$dir"/*.inbox/*.msg; do
    [ -f "$record" ] && [ ! -L "$record" ] || continue
    seat=${record%/*.msg}; seat=${seat##*/}; seat=${seat%.inbox}
    line=$(fm_task_inbox_body "$record") || { rc=1; continue; }
    fm_report_delivery_fields "$line" || { rc=1; continue; }
    event=$FM_REPORT_EVENT
    if result=$(printf '%s' "$line" | env FM_HOME="$home" FM_STATE_OVERRIDE="$state" \
      "$_FM_PARENT_CHANNEL_LIB_DIR/fm-send.sh" --report "$seat" "$event"); then
      case "$result" in
        acknowledged) mv "$record" "${record%/*}/handled/" || rc=1 ;;
        queued) : ;;
        *) rc=1 ;;
      esac
    else
      rc=1
    fi
  done
  fm_lock_release "$lock"
  return "$rc"
}
