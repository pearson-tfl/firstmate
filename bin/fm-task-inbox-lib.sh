#!/usr/bin/env bash
# fm-task-inbox-lib.sh - the per-task steering inbox: durable records plus a
# constant doorbell.
#
# ONE owner of the steering-inbox contract: the record format, sequence
# allocation, the idempotent re-enqueue dedup, the handled/ acknowledgement,
# the self-describing doorbell line, and the watcher's re-ring ladder policy.
# bin/fm-send.sh writes and rings locally, the host-local remote steer leg
# (bin/fm-remote-secondmate-control.sh cmd_send) writes idempotently and rings
# on the remote host, bin/fm-watch.sh polls and re-rings, and the brief
# scaffold (bin/fm-brief.sh) tells the worker how to read and acknowledge;
# none of them restates the format.
#
# Design (captain-adopted, data/fm-send-reliability-reframe-s1/report.md): the
# payload moves to the filesystem, which is reliable; the backend endpoint carries
# only a short constant doorbell line. While the endpoint remains available, that
# line does not need to be reliable because ringing it again is free. A
# duplicated doorbell is a no-op by construction (the worker finds the inbox
# empty or already handled), and a swallowed doorbell is detected by the
# absence of the worker's acknowledgement and re-rung on a bounded schedule.
# A positively dead or missing endpoint bypasses that schedule without being
# submitted to, and its unhandled record surfaces through the ordinary stale wake
# into stuck-crewmate-recovery.
#
# Layout under <state-dir>:
#   <task>.inbox/NNN.msg       one durable steer, numeric sequence, atomic rename
#   <task>.inbox/handled/      the worker's `mv` here IS the acknowledgement
#   <task>.inbox/.seq.lock     serializes sequence allocation across writers
#                              (the session and the away daemon)
#   <task>.inbox/.ring-state   "<msg>\t<count>\t<epoch>\t<result>"; result is
#                            attempted, composer-blocked, or send-failed.
#                            Legacy three-field records remain readable.
#   <task>.inbox/.busy-state   consecutive busy deferrals: "<msg>\t<count>"
#   <task>.inbox/.escalated    oldest-message name already surfaced as stale,
#                              so later polls suppress another escalation
#   <task>.inbox/.retry-ring   name of a fire-and-forget record still owed its
#                              one retry ring (fm_task_inbox_mark_retry)
#   <task>.inbox/.proof-pending names of records whose acknowledgement waits on
#                              required-skill start proof (fm_task_inbox_reopen_unproven)
#
# Record format (fm_task_inbox_write / fm_task_inbox_body):
#   schema=fm-task-inbox.v1
#   at=<utc timestamp>
#   body-terminator=1          present on records written with a synthetic final newline
#   event-id=<16hex>          optional identity for mechanical report retries;
#                            deduplicated by event ID and inbox recipient,
#                            even when a producer repeats it with changed text
#   delivery=fire-and-forget   present only when the re-ring ladder must ignore it
#                              (it still gets one retry ring; see below)
#   --
#   <exact message text; newlines are legal; a marked secondmate request keeps
#    its from-firstmate marker and corr token verbatim in this body>
#
# Sequence numbers are never reused within a task: allocation scans both the
# inbox root and handled/, so a message is processed at most once per worker
# lifetime even if every doorbell is duplicated. Concurrent writers serialize
# on .seq.lock; the worst racing outcome is ordering, never loss.
#
# Re-ring ladder (fm_task_inbox_due_action): an unhandled message older than
# FM_TASK_INBOX_GRACE_SECS is due one delivery attempt per grace period; an
# attempt may ring or be skipped to protect another draft in a proven pending
# composer; unsubmitted automation input is submitted first. After
# FM_TASK_INBOX_RING_MAX attempts without an acknowledgement it escalates. The
# caller owns the busy and recovery-grade endpoint checks: due actions deferred
# by the caller's delivery guard consume a separate durable consecutive-poll budget,
# FM_TASK_INBOX_BUSY_MAX. At that bound the same escalation path surfaces a
# stuck-busy reason without submission. An allowed due check or acknowledgement
# resets this budget. fm-busy-lib.sh owns the backend-specific delivery guard.
# Fire-and-forget retries remain outside escalation. A positively
# dead or missing endpoint skips delivery and the ladder and escalates directly.
# This library owns the schedule, durable budgets, and escalation marker.
# If delivery-attempt or busy-deferral bookkeeping fails while the record remains unhandled,
# the caller surfaces that failure instead of retrying silently; a concurrently
# removed inbox is a quiet no-op. Escalation deliberately queues the wake before
# writing the deduplication marker: normal polls surface a message once, while a
# crash or marker failure may produce a rare duplicate rather than silently lose
# a wake.
#
# Retry ring (fm_task_inbox_mark_retry): only while config/wait-no-turns is
# present. A fire-and-forget record never enters the ladder, but when
# fm-send's ring at enqueue did not land
# (fm_task_inbox_ring returned 1 or 2) it marks the record, and one grace later
# the due action is `retry`: once the worker has no open decision of its own,
# the watcher rings once more and spends the mark
# whatever the result, so the record never rings a third time and never
# escalates. A waiting worker does not poll its inbox (bin/fm-brief.sh), so
# without this retry the record could sit unread until a checkpoint. A pending ordinary record's
# ladder rings the same inbox, so the retry waits behind it, and an
# acknowledged record drops its mark. The remote steer leg has no watcher
# ladder and owes no retry.
#
# Inbox names containing bytes outside printable ASCII are unsupported. The
# doorbell refuses them rather than sending terminal control bytes to a pane.
#
# fm_task_inbox_ring requires bin/fm-backend.sh's dispatch (sourced below); the
# other helpers are dependency-light. Sourced by bin/fm-send.sh, bin/fm-watch.sh,
# and tests. No side effects on source beyond its sourced libraries.
#
# Tunables (env):
#   FM_TASK_INBOX_GRACE_SECS   default 90; delivery-attempt grace and spacing
#   FM_TASK_INBOX_RING_MAX     default 3; delivery attempts before escalation
#   FM_TASK_INBOX_BUSY_MAX     default 2; consecutive busy-deferred due polls before escalation

_FM_TASK_INBOX_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Both dependencies are canonical lint roots in their own right. Keep them as
# analysis boundaries here so ShellCheck's external-source traversal does not
# recursively duplicate the full backend graph for every inbox consumer.
# shellcheck source=/dev/null
. "$_FM_TASK_INBOX_LIB_DIR/fm-wake-lib.sh"
# shellcheck source=/dev/null
. "$_FM_TASK_INBOX_LIB_DIR/fm-backend.sh"
# shellcheck source=bin/fm-required-skill-lib.sh
. "$_FM_TASK_INBOX_LIB_DIR/fm-required-skill-lib.sh"
# shellcheck source=bin/fm-operational-input.sh
. "$_FM_TASK_INBOX_LIB_DIR/fm-operational-input.sh"

FM_TASK_INBOX_SCHEMA='fm-task-inbox.v1'
FM_TASK_INBOX_GRACE_DEFAULT=90
FM_TASK_INBOX_RING_MAX_DEFAULT=3
FM_TASK_INBOX_BUSY_MAX_DEFAULT=2
FM_TASK_INBOX_LOCK_WAIT_DEFAULT=5

fm_task_inbox_grace_secs() {
  local g=${FM_TASK_INBOX_GRACE_SECS:-$FM_TASK_INBOX_GRACE_DEFAULT}
  case "$g" in ''|*[!0-9]*) g=$FM_TASK_INBOX_GRACE_DEFAULT ;; esac
  printf '%s' "$g"
}

fm_task_inbox_ring_max() {
  local m=${FM_TASK_INBOX_RING_MAX:-$FM_TASK_INBOX_RING_MAX_DEFAULT}
  case "$m" in ''|*[!0-9]*) m=$FM_TASK_INBOX_RING_MAX_DEFAULT ;; esac
  printf '%s' "$m"
}

fm_task_inbox_busy_max() {
  local m=${FM_TASK_INBOX_BUSY_MAX:-$FM_TASK_INBOX_BUSY_MAX_DEFAULT}
  case "$m" in ''|*[!0-9]*) m=$FM_TASK_INBOX_BUSY_MAX_DEFAULT ;; esac
  # Check the length before numeric comparison so oversized input cannot overflow.
  if [ "${#m}" -gt 9 ] || [ "$m" -eq 0 ]; then
    m=$FM_TASK_INBOX_BUSY_MAX_DEFAULT
  fi
  printf '%s' "$m"
}

# Persist before returning the new count, so a fresh watcher continues the same
# bounded wait. A removed or acknowledged record is a quiet no-op.
fm_task_inbox_record_busy() {  # <state-dir> <task-id> <record-path>
  local dir base previous count
  dir=$(fm_task_inbox_dir "$1" "$2")
  base=${3##*/}
  { IFS=$(printf '\t') read -r previous count < "$dir/.busy-state"; } 2>/dev/null || true
  [ "${previous:-}" = "$base" ] || count=0
  case "${count:-}" in ''|*[!0-9]*) count=0 ;; esac
  [ -f "$3" ] || { printf '0'; return 0; }
  count=$((count + 1))
  if ! { printf '%s\t%s\n' "$base" "$count" > "$dir/.busy-state"; } 2>/dev/null; then
    [ -f "$3" ] || { printf '0'; return 0; }
    return 1
  fi
  printf '%s' "$count"
}

fm_task_inbox_clear_busy() {  # <state-dir> <task-id>
  local dir
  dir=$(fm_task_inbox_dir "$1" "$2")
  rm -f "$dir/.busy-state" 2>/dev/null
}

fm_task_inbox_dir() {  # <state-dir> <task-id>
  local dir
  fm_task_inbox_dir_to dir "$1" "$2"
  printf '%s' "$dir"
}

# fm_task_inbox_dir_to <var> <state-dir> <task-id>: the same path into <var>.
fm_task_inbox_dir_to() {  # <var> <state-dir> <task-id>
  printf -v "$1" '%s/%s.inbox' "$2" "$3"
}

fm_task_inbox_handled_dir() {  # <state-dir> <task-id>
  printf '%s/%s.inbox/handled' "$1" "$2"
}

# Numeric sequence of one record basename, or fail for a non-record name.
fm_task_inbox_seq_of() {  # <basename>
  local n=${1%.msg}
  [ "$n" != "$1" ] || return 1
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$((10#$n))"
}

# Next unused sequence, scanning the inbox root AND handled/ so an
# acknowledged sequence is never reissued. Caller must hold .seq.lock.
fm_task_inbox_next_seq() {  # <inbox-dir>
  local dir=$1 max=0 d f n
  for d in "$dir" "$dir/handled"; do
    for f in "$d"/*.msg; do
      [ -e "$f" ] || continue
      n=$(fm_task_inbox_seq_of "${f##*/}") || continue
      [ "$n" -le "$max" ] || max=$n
    done
  done
  printf '%03d' "$((max + 1))"
}

fm_task_inbox_lock_acquire() {  # <lock-path>
  local lock=$1 wait=${FM_TASK_INBOX_LOCK_WAIT_SECS:-$FM_TASK_INBOX_LOCK_WAIT_DEFAULT}
  local deadline probe
  case "$wait" in ''|*[!0-9]*) wait=$FM_TASK_INBOX_LOCK_WAIT_DEFAULT ;; esac
  probe=$(mktemp "${lock%/*}/.lock-probe.XXXXXX") || return 1
  rm -f "$probe" || return 1
  if [ ! -e "$lock" ] && [ ! -L "$lock" ]; then
    fm_lock_try_create "$lock" && return 0
  fi
  deadline=$(( $(date +%s) + wait ))
  while ! fm_lock_try_acquire "$lock"; do
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 0.1
  done
}

# Write one record into the next sequence slot: temp-write, then atomic
# rename. Prints the record path. Caller must hold .seq.lock.
_fm_task_inbox_write_record_locked() {  # <inbox-dir> <text> [delivery-mode] [event-id]
  local dir=$1 text=$2 delivery_mode=${3:-} event_id=${4:-} seq tmp rec status=0
  seq=$(fm_task_inbox_next_seq "$dir")
  rec="$dir/$seq.msg"
  # Index a start-proof record before it exists (see the header's proof gate),
  # so a failed index leaves no record the gate does not know about.
  if [ -n "$(fm_required_skills_from_text "$text")" ]; then
    { printf '%s\n' "$seq.msg" >> "$dir/.proof-pending"; } 2>/dev/null || return 1
  fi
  tmp=$(mktemp "$dir/.staging.XXXXXX") || return 1
  {
    printf 'schema=%s\n' "$FM_TASK_INBOX_SCHEMA"
    printf 'at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    [ -z "$event_id" ] || printf 'event-id=%s\n' "$event_id"
    case "$text" in
      *$'\n') : ;;
      *) printf 'body-terminator=1\n' ;;
    esac
    [ "$delivery_mode" != fire-and-forget ] || printf 'delivery=fire-and-forget\n'
    printf -- '--\n'
    case "$text" in
      *$'\n') printf '%s' "$text" ;;
      *) printf '%s\n' "$text" ;;
    esac
  } > "$tmp" && mv "$tmp" "$rec" || status=1
  [ "$status" -eq 0 ] || { rm -f "$tmp"; return 1; }
  printf '%s' "$rec"
}

# Durably enqueue one steer: temp-write, then atomic rename into the next
# sequence slot. Prints the record path. Fails without a partial record.
fm_task_inbox_write() {  # <state-dir> <task-id> <text> [delivery-mode]
  local state=$1 task=$2 text=$3 delivery_mode=${4:-} dir lock rec status=0
  dir=$(fm_task_inbox_dir "$state" "$task")
  mkdir -p "$dir/handled" || return 1
  lock="$dir/.seq.lock"
  fm_task_inbox_lock_acquire "$lock" || return 1
  rec=$(_fm_task_inbox_write_record_locked "$dir" "$text" "$delivery_mode") || status=1
  fm_lock_release "$lock"
  [ "$status" -eq 0 ] || return 1
  printf '%s' "$rec"
}

# Durably enqueue one steer at most once: when a record with the exact same
# body and delivery mode already exists, unhandled or acknowledged in handled/,
# no new record is written and the existing record's path is printed instead.
# This is the enqueue primitive for a transport that can fail with completion
# unknown (the remote steer leg over ssh): the caller's safe recovery is to run
# the same enqueue again, and this dedup is what makes the re-run land on the
# same record instead of a duplicate the worker would act on twice. Two
# distinct logical requests never collapse in practice because a marked
# secondmate request embeds a per-request correlation token in its body. The
# local plane keeps plain fm_task_inbox_write: its outcome is synchronous, so
# a repeated identical local steer is a deliberate new instruction.
fm_task_inbox_write_idempotent() {  # <state-dir> <task-id> <text> [delivery-mode] [event-id]
  local state=$1 task=$2 text=$3 delivery_mode=${4:-} event_id=${5:-} dir lock want have f rec='' status=0
  local first_line=${3%%$'\n'*} scan_dir
  local -a event_records=()
  dir=$(fm_task_inbox_dir "$state" "$task")
  mkdir -p "$dir/handled" || return 1
  lock="$dir/.seq.lock"
  [ -z "$event_id" ] || [[ "$event_id" =~ ^[a-f0-9]{16}$ ]] || return 1
  fm_task_inbox_lock_acquire "$lock" || return 1
  if [ -n "$event_id" ]; then
    # Header-only identity lookup, not a match against quoted body content.
    for f in "$dir"/*.msg "$dir/handled"/*.msg; do
      [ ! -L "$f" ] || { fm_lock_release "$lock"; return 1; }
      [ ! -f "$f" ] || event_records+=("$f")
    done
    if [ "${#event_records[@]}" -gt 0 ]; then
      if ! rec=$(LC_ALL=C awk -v id="$event_id" '
        FNR == 1 { header=1 }
        header && $0 == "--" { header=0 }
        header && $0 == "event-id=" id { print FILENAME; exit }
      ' "${event_records[@]}"); then
        fm_lock_release "$lock"
        return 1
      fi
    fi
    if [ -z "$rec" ]; then
      rec=$(_fm_task_inbox_write_record_locked "$dir" "$text" "$delivery_mode" "$event_id") || status=1
    fi
    fm_lock_release "$lock"
    [ "$status" -eq 0 ] || return 1
    printf '%s' "$rec"
    return 0
  fi
  if want=$(mktemp "$dir/.dedup.XXXXXX") && have=$(mktemp "$dir/.dedup.XXXXXX"); then
    if printf '%s' "$text" > "$want"; then
      # One grep per directory replaces per-record parsing of unrelated history.
      # Header/other-line hits are harmless: mode and exact body still decide.
      # Empty bodies also match the separator, including empty legacy records.
      [ -n "$text" ] || first_line=--
      while IFS= read -r -d '' f; do
        if [ ! -e "$f" ]; then
          case "$f" in
            "$dir"/*.msg)
              f="$dir/handled/${f##*/}"
              [ -e "$f" ] || continue
              ;;
            *) continue ;;
          esac
        fi
        if [ "$delivery_mode" = fire-and-forget ]; then
          fm_task_inbox_is_fire_and_forget "$f" || continue
        elif fm_task_inbox_is_fire_and_forget "$f"; then
          continue
        fi
        if ! fm_task_inbox_body "$f" > "$have" 2>/dev/null; then
          case "$f" in
            "$dir"/*.msg)
              f="$dir/handled/${f##*/}"
              fm_task_inbox_body "$f" > "$have" 2>/dev/null || continue
              ;;
            *) continue ;;
          esac
        fi
        cmp -s "$want" "$have" || continue
        [ ! -e "$dir/handled/${f##*/}" ] || f="$dir/handled/${f##*/}"
        rec=$f
        break
      done < <(
        # Expand handled/ only AFTER scanning pending records: an acknowledgement
        # racing grep must remain visible even if its original path disappeared.
        for scan_dir in "$dir" "$dir/handled"; do
          # A read/argument-limit error must not turn an exact retry into a new
          # request. Fall back to the original scan only on error, not no-match.
          LC_ALL=C grep -lFx --null -- "$first_line" "$scan_dir"/*.msg 2>/dev/null || {
            [ "$?" -eq 1 ] || printf '%s\0' "$scan_dir"/*.msg
          }
        done
      )
    else
      status=1
    fi
    rm -f "$want" "$have"
  else
    rm -f "${want:-}" 2>/dev/null || true
    status=1
  fi
  if [ "$status" -eq 0 ] && [ -z "$rec" ]; then
    rec=$(_fm_task_inbox_write_record_locked "$dir" "$text" "$delivery_mode") || status=1
  fi
  fm_lock_release "$lock"
  [ "$status" -eq 0 ] || return 1
  printf '%s' "$rec"
}

# The record framing, one owner for fm_task_inbox_body and
# fm_task_inbox_body_lines: feed fm_task_inbox_frame each line from the top
# until it returns 1 at the header's "--" line; fm_task_inbox_count(<total
# bytes>) is then the body's byte count, or -1 for a record that frames none.
# The body starts at byte fm_tib_offset.
_FM_TASK_INBOX_FRAME_AWK='
function fm_task_inbox_frame(line) {
  fm_tib_offset += length(line) + 1
  if (line == "body-terminator=1") fm_tib_synthetic = 1
  return line == "--"
}
function fm_task_inbox_count(total, c) {
  c = total - fm_tib_offset
  if (fm_tib_synthetic) { if (c <= 0) return -1; c-- }
  return c < 0 ? -1 : c
}'

# The exact enqueued text back out of a record.
fm_task_inbox_body() {  # <record-path>
  local meta body_offset count total
  [ -f "$1" ] || return 1
  total=$(wc -c < "$1") || return 1
  meta=$(LC_ALL=C awk -v total="$total" "$_FM_TASK_INBOX_FRAME_AWK"'
    fm_task_inbox_frame($0) { printf "%d\t%d\n", fm_tib_offset, fm_task_inbox_count(total); exit }
  ' "$1") || return 1
  IFS=$(printf '\t') read -r body_offset count <<EOF
$meta
EOF
  case "$body_offset" in ''|*[!0-9]*) return 1 ;; esac
  case "$count" in ''|*[!0-9]*) return 1 ;; esac
  tail -c +"$((body_offset + 1))" "$1" | head -c "$count"
}

# Bulk line view of many records for scans that need no exact bytes. Reads
# record paths on stdin, one per line, and for each record fm_task_inbox_body
# can frame prints "<path><TAB><seq><TAB><n>" then the n lines of that body
# (its final newline not represented), seq as fm_task_inbox_seq_of gives it or
# 0. A fixed number of processes for the whole set.
fm_task_inbox_body_lines() {
  local paths
  paths=$(cat) || return 1
  [ -n "$paths" ] || return 0
  {
    printf '%s\n' "$paths" | tr '\n' '\0' | xargs -0 wc -c 2>/dev/null
    printf '\n%s\n' "$paths"
  } | LC_ALL=C awk "$_FM_TASK_INBOX_FRAME_AWK"'
    !listing {
      if ($0 == "") listing = 1
      else if (match($0, /^ *[0-9]+ /)) size[substr($0, RLENGTH + 1)] = substr($0, 1, RLENGTH) + 0
      next
    }
    {
      file = $0
      if (!(file in size)) next
      fm_tib_offset = 0; fm_tib_synthetic = 0; framed = 0; text = ""
      while ((getline line < file) > 0) {
        if (framed) text = text line "\n"
        else framed = fm_task_inbox_frame(line)
      }
      close(file)
      if (!framed || (count = fm_task_inbox_count(size[file])) < 0) next
      text = substr(text, 1, count)
      n = 0
      if (text != "") { n = split(text, body, "\n"); if (substr(text, length(text)) == "\n") n-- }
      seq = file; sub(/.*\//, "", seq)
      if (sub(/\.msg$/, "", seq) && seq ~ /^[0-9]+$/) { sub(/^0+/, "", seq); if (seq == "") seq = 0 }
      else seq = 0
      printf "%s\t%s\t%d\n", file, seq, n
      for (i = 1; i <= n; i++) print body[i]
    }'
}

# The constant self-describing doorbell line for the inbox containing a record.
# It names the empty-safe list command owned by bin/fm-inbox.sh and the
# literal "$FM_TASK_INBOX", which bin/fm-spawn.sh exports as the inbox's
# absolute path along with the owning FM_HOME, so the worker can
# resolve it from its own environment even after losing its brief context.
# The short `<task>.inbox` name follows as the fallback for a worker launched
# before that export, whose brief carries the full path (bin/fm-dod-lib.sh
# role contract, bin/fm-brief.sh inbox section). No absolute path is printed,
# so the line's length never grows with the home's depth: a long line wraps
# past what a harness composer read can prove, and a Herdr submit then reports
# it did not reach the pane on every re-ring. The leading `: ` is the POSIX
# shell no-op, so the same line typed into a pane whose agent has exited (a
# bare shell) runs nothing; see the dead-pane note in the header. A
# non-printable inbox name fails without output so terminal controls never
# reach the pane's line discipline.
fm_task_inbox_doorbell_line() {  # <record-path>
  local dir=${1%/*} abs name quoted LC_ALL=C
  abs=$(cd "$dir" 2>/dev/null && pwd) || abs=$dir
  abs=${abs%/handled}
  name=${abs##*/}
  case "$name" in
    ''|*[![:print:]]*) return 1 ;;
  esac
  quoted=$(printf '%s' "$name" | sed "s/'/'\\\\''/g")
  printf ": Firstmate instruction waiting: list with bash \"\$FM_HOME/bin/fm-inbox.sh\" list --task-inbox \"\$FM_TASK_INBOX\" in your '%s' steering inbox, read/act in numeric order, mv to handled/." \
    "$quoted"
}

# Ring best-effort. Orca requires positive live-agent proof
# (fm_backend_orca_doorbell_agent_live: Orca's agent listing, or for an
# unlisted local connected writable terminal a live harness process attributed
# to that exact terminal), skips a proven pending composer, then types the
# doorbell in one `terminal send --enter`.
# Native orchestration mail cannot
# wake a terminal TUI from a host-local job worker: without a caller terminal
# it fails `no_active_sender_terminal`, and with `--from` it queues until a
# shell prompt while a program is running. The doorbell's leading `: ` is the
# POSIX no-op if the agent exits between the listing and the send. Other
# backends use one liveness pre-check, an advisory composer check and a
# minimal submit retry budget.
# Returns 0 rang, 1 skipped because the composer PROVENLY holds pending text
# that is not provably automation's own (the watcher re-rings later), 2 the backend send
# failed, 3 skipped because the endpoint is positively dead/missing or Orca
# cannot positively confirm an agent (nothing typed; recovery owns the record).
# No return value is delivery proof; acknowledgement is the only delivery signal.
# The following composer policy applies to the non-Orca typed path only.
# Its skip is deliberately narrow: only an exact `pending` verdict can defer,
# because there our Enter could submit someone's real half-typed content.
# `pending-unproven` and `unknown` still ring - the worst outcome is a garbled
# CONSTANT line the worker recovers semantically, while skipping on ambiguous
# verdicts would starve a harness whose idle screen the classifier cannot
# positively identify (that classifier is advisory here by design).
# A pending composer holding text that is provably automation's own
# (fm_task_inbox_held_by_automation) is stuck input whose Enter never landed,
# so on an agent not reported busy it is submitted rather than skipped;
# skipping it would block every later ring. When that text is exactly this
# doorbell, its submission is the ring, and a lost first Enter gets one
# confirmed retry. Other automation text is submitted first, and this doorbell
# rings only once the composer no longer reads pending. Text a human may have
# typed is never submitted.
fm_task_inbox_ring() {  # <backend> <target> <record-path> [expected-label]
  local backend=$1 target=$2 rec=$3 label=${4:-} line cstate verdict held
  # Orca can retain an agent-less PTY whose kernel tree is unreadable. Its
  # absence from agent list is not permission to type a doorbell into a shell;
  # fm_backend_orca_doorbell_agent_live accepts only a listed agent or a local
  # connected writable terminal proven to hold a live harness process.
  if [ "$backend" = orca ]; then
    fm_backend_source orca || return 3
    fm_backend_orca_doorbell_agent_live "$target" || return 3
    line=$(fm_task_inbox_doorbell_line "$rec") || return 2
    cstate=$(fm_backend_composer_state orca "$target" "$label" 2>/dev/null) || cstate=unknown
    [ "$cstate" != pending ] || return 1
    # Positive live-agent proof is the guard. Type the doorbell in one send so
    # a running TUI receives it; `: ` keeps a raced shell a no-op.
    fm_backend_orca_send_text_line "$target" "$line" >/dev/null 2>&1 || return 2
    return 0
  fi
  case "$(fm_backend_agent_state "$backend" "$target" 2>/dev/null || true)" in
    dead|missing) return 3 ;;
  esac
  if ! line=$(fm_task_inbox_doorbell_line "$rec"); then
    return 2
  fi
  cstate=$(fm_backend_composer_state "$backend" "$target" "$label" 2>/dev/null) || cstate=unknown
  case "$cstate" in
    pending)
      held=$(fm_task_inbox_composer_text "$backend" "$target" "$label") \
        && fm_task_inbox_held_by_automation "$held" \
        && [ "$(fm_backend_busy_state "$backend" "$target" 2>/dev/null)" != busy ] \
        || return 1
      fm_backend_send_key "$backend" "$target" Enter "$label" >/dev/null 2>&1 || return 2
      sleep 0.3
      if [ "$(fm_task_inbox_squash "$held")" = "$(fm_task_inbox_squash "$line")" ]; then
        fm_task_inbox_composer_holds "$backend" "$target" "$line" "$label" || return 0
        fm_backend_send_key "$backend" "$target" Enter "$label" >/dev/null 2>&1 || return 2
        return 0
      fi
      cstate=$(fm_backend_composer_state "$backend" "$target" "$label" 2>/dev/null) || cstate=unknown
      [ "$cstate" != pending ] || return 1
      ;;
  esac
  # Accepted non-Orca residual race: input and Enter are separate delivery
  # steps, so an agent exiting after the liveness check could leave a bare
  # shell only a suffix; the `: ` prefix protects complete lines only. Do not
  # add process-bound atomic delivery here unless an incident reopens this.
  if ! verdict=$(fm_backend_send_text_submit "$backend" "$target" "$line" 2 0.4 0.3 "$label" 2>/dev/null); then
    return 2
  fi
  # The verdict is read only to report a failed keystroke; every other value
  # (empty, pending, unknown, ...) is deliberately ignored, never proof.
  [ "$verdict" != send-failed ] || return 2
  return 0
}

fm_task_inbox_squash() {  # <text>
  printf '%s' "$1" | tr -d '[:space:]'
}

# The composer's selected content, or fail when it cannot be read or the
# screen is a blocking dialog or any modal picker (its last line ends with
# Claude's picker footer "Esc to cancel": trust, exit, /model) whose next Enter
# would answer it.
fm_task_inbox_composer_text() {  # <backend> <target> [expected-label]
  local cap caps=styled=0
  fm_backend_source "$1" || return 1
  [ "$1" != orca ] || caps=$(fm_backend_orca_composer_caps)
  cap=$(fm_backend_capture "$1" "$2" "$FM_COMPOSER_CAPTURE_LINES" "${3:-}" 2>/dev/null) || return 1
  ! fm_composer_blocking_dialog "$cap" >/dev/null || return 1
  ! printf '%s\n' "$cap" | fm_composer_strip_ansi | LC_ALL=C awk '
    /[^ \t\r]/ { last = $0 }
    END { exit !(last ~ /Esc to cancel[ \t\r]*$/) }' || return 1
  fm_composer_extract_selected_content "$caps" "$cap"
}

# Whether the composer's content, ignoring line wrapping, is exactly <line>.
fm_task_inbox_composer_holds() {  # <backend> <target> <line> [expected-label]
  local held
  held=$(fm_task_inbox_composer_text "$1" "$2" "${4:-}") || return 1
  [ -n "$held" ] && [ "$(fm_task_inbox_squash "$held")" = "$(fm_task_inbox_squash "$3")" ]
}

# Whether unsent composer text is provably automation's own, so a ring may
# submit it (issue #6252). Two cases, and nothing else:
#   - the whole text, ignoring line wrapping, is one or more steering-inbox
#     doorbell lines for any inbox (lost Enters stack them); text a human added
#     before, between, or after them fails the match;
#   - this home declares config/unattended-input: no human ever types into its
#     agents (the Dell homes), so any unsent text there was typed by
#     automation, such as a rotation command.
# Everywhere else a human draft is never touched.
fm_task_inbox_held_by_automation() {  # <held-text>
  [ -n "$(fm_task_inbox_squash "$1")" ] || return 1
  [ ! -e "${FM_CONFIG_OVERRIDE:-${FM_HOME:-}/config}/unattended-input" ] || return 0
  fm_task_inbox_held_doorbells_only "$1"
}

# The first case above alone: the whole text, ignoring line wrapping, is one or
# more steering-inbox doorbell lines. With `operational`, it may also hold
# operational-input doorbells (bin/fm-operational-input.sh) naming a record that
# exists, the first optionally behind its skill invocation, as an interrupted
# Claude restores its launch or resume prompt. bin/fm-control.sh's stop step
# clears only this, because the record each doorbell announces stays durable.
fm_task_inbox_held_doorbells_only() {  # <held-text> [operational]
  local s doorbell pre suf opre osuf rest name lead kind inbox path
  s=$(fm_task_inbox_squash "$1")
  [ -n "$s" ] || return 1
  doorbell=$(fm_task_inbox_squash "$(fm_task_inbox_doorbell_line /fm-no-such-dir/@/0.msg)") || return 1
  pre=${doorbell%%"'@'"*}"'"
  suf="'"${doorbell#*"'@'"}
  opre=$(fm_task_inbox_squash "$FM_OPERATIONAL_DOORBELL_PREFIX")
  osuf=$(fm_task_inbox_squash "$FM_OPERATIONAL_DOORBELL_SUFFIX")
  # The skill invocation is the first unsquashed word, so "/fix the bug" before
  # a doorbell is a draft rather than the skill "/fixthebug".
  lead=${1#"${1%%[![:space:]]*}"}
  lead=${lead%%[[:space:]]*}
  case "${2-}:$s" in
    operational:/*)
      if fm_skill_name "$lead" >/dev/null; then
        case "${s#"$lead"}" in "$opre"*) s=${s#"$lead"} ;; esac
      fi
      ;;
  esac
  while [ -n "$s" ]; do
    case "${2-}:$s" in
      operational:"$opre"*)
        rest=${s#"$opre"}
        name=${rest%%"$osuf"*}
        [ "$name" != "$rest" ] || return 1
        # Squashing drops spaces from the record path; this home's own inbox
        # restores them.
        inbox=$(cd -P "$(fm_operational_home_state)/$FM_OPERATIONAL_RECORD_DIRNAME" 2>/dev/null && pwd -P) || inbox=
        path=$name
        [ -z "$inbox" ] || [ "$(fm_task_inbox_squash "$inbox")" != "${name%/*}" ] || path="$inbox/${name##*/}"
        fm_operational_doorbell_record_kind \
          "$FM_OPERATIONAL_DOORBELL_PREFIX$path$FM_OPERATIONAL_DOORBELL_SUFFIX" kind || return 1
        s=${rest#"$name$osuf"}
        continue
        ;;
    esac
    case "$s" in "$pre"*) ;; *) return 1 ;; esac
    rest=${s#"$pre"}
    case "$rest" in *"$suf"*) ;; *) return 1 ;; esac
    name=${rest%%"$suf"*}
    case "$name" in ''|*"'"*) return 1 ;; esac
    s=${rest#"$name$suf"}
  done
}

fm_task_inbox_is_fire_and_forget() {  # <record-path>
  local rec=$1
  if [ ! -f "$rec" ]; then
    rec="${rec%/*}/handled/${rec##*/}"
    [ -f "$rec" ] || return 1
  fi
  awk '
    $0 == "--" { exit }
    $0 == "delivery=fire-and-forget" { found=1 }
    END { exit(found ? 0 : 1) }
  ' "$rec"
}

# Oldest escalation-tracked unhandled record, or fail when none is due.
fm_task_inbox_oldest_unhandled() {  # <state-dir> <task-id>
  local dir best='' best_n=0 f n
  dir=$(fm_task_inbox_dir "$1" "$2")
  for f in "$dir"/*.msg; do
    [ -e "$f" ] || continue
    fm_task_inbox_is_fire_and_forget "$f" && continue
    n=$(fm_task_inbox_seq_of "${f##*/}") || continue
    if [ -z "$best" ] || [ "$n" -lt "$best_n" ]; then
      best=$f
      best_n=$n
    fi
  done
  [ -n "$best" ] || return 1
  printf '%s' "$best"
}

# Owe a fire-and-forget record its one retry ring (see the header). A newer
# mark replaces an older one: a ring names the whole inbox, not one record.
fm_task_inbox_mark_retry() {  # <state-dir> <task-id> <record-path>
  local dir
  dir=$(fm_task_inbox_dir "$1" "$2")
  { printf '%s\n' "${3##*/}" > "$dir/.retry-ring"; } 2>/dev/null
}

# Spend the retry mark after its ring, only while it still names that record:
# a newer mark written meanwhile is owed its own retry and survives. Fails only
# when the processed record's mark stays behind.
fm_task_inbox_clear_retry() {  # <state-dir> <task-id> <record-path>
  local dir
  dir=$(fm_task_inbox_dir "$1" "$2")
  [ "$(cat "$dir/.retry-ring" 2>/dev/null)" = "${3##*/}" ] || return 0
  rm -f "$dir/.retry-ring" 2>/dev/null
}

# The re-ring ladder decision for one task. Prints exactly one of:
#   quiet                     nothing due (healthy, within grace or spacing,
#                             or already escalated for the current oldest)
#   ring <record-path>        one doorbell re-ring is due
#   escalate <record-path> <count>   attempt budget spent; surface as stale
#   recover <record-path>     escalated composer block; only a positively empty
#                             composer permits one recovery ring
#   retry <record-path>       a fire-and-forget record's one retry ring is due
# An empty inbox also resets the ladder bookkeeping so the next message starts
# a fresh ladder.
# fm_task_inbox_idle <state-dir> <task-id>: 0 only when fm_task_inbox_due_action
# would print quiet and change nothing - no record at all, no start-proof index,
# no ladder bookkeeping to reset, and no retry ring armed - decided with shell
# tests alone, so a poll of an empty inbox forks nothing.
fm_task_inbox_idle() {  # <state-dir> <task-id>
  local dir
  fm_task_inbox_dir_to dir "$1" "$2"
  [ ! -e "${FM_CONFIG_OVERRIDE:-${FM_HOME:-}/config}/wait-no-turns" ] || return 1
  [ ! -s "$dir/.proof-pending" ] || return 1
  [ ! -e "$dir/.ring-state" ] && [ ! -e "$dir/.escalated" ] && [ ! -e "$dir/.busy-state" ] || return 1
  ! compgen -G "$dir/*.msg" >/dev/null
}

# fm_task_inbox_settled <state-dir> <task-id>: 0 when fm_task_inbox_due_action
# is quiet for a reason elapsed time cannot end - the oldest unhandled record
# is already escalated and not composer-blocked - so the inbox needs nothing
# until a record or its bookkeeping changes. Any other quiet is a ladder grace
# that time ends, so a poller may back off only on this one.
fm_task_inbox_settled() {  # <state-dir> <task-id>
  local dir esc oldest rec_base result
  fm_task_inbox_dir_to dir "$1" "$2"
  [ ! -e "${FM_CONFIG_OVERRIDE:-${FM_HOME:-}/config}/wait-no-turns" ] || return 1
  [ ! -s "$dir/.proof-pending" ] || return 1
  { IFS= read -r esc < "$dir/.escalated"; } 2>/dev/null || return 1
  oldest=$(fm_task_inbox_oldest_unhandled "$1" "$2") || return 1
  [ "${oldest##*/}" = "$esc" ] || return 1
  rec_base='' result=''
  { IFS=$'\t' read -r rec_base _ _ result < "$dir/.ring-state"; } 2>/dev/null || true
  [ "$rec_base" != "$esc" ] || [ "$result" != composer-blocked ]
}

fm_task_inbox_due_action() {  # <state-dir> <task-id>
  local dir oldest base now grace max ladder rec_base count last result
  dir=$(fm_task_inbox_dir "$1" "$2")
  fm_task_inbox_reopen_unproven "$1" "$2" || true
  if ! oldest=$(fm_task_inbox_oldest_unhandled "$1" "$2"); then
    rm -f "$dir/.ring-state" "$dir/.escalated" "$dir/.busy-state" 2>/dev/null || true
    # The one retry ring exists only while config/wait-no-turns is present.
    # Absent, a mark is left untouched and the inbox stays quiet, as before.
    if [ -e "${FM_CONFIG_OVERRIDE:-${FM_HOME:-}/config}/wait-no-turns" ]; then
      base=$(cat "$dir/.retry-ring" 2>/dev/null || true)
      if ! fm_task_inbox_seq_of "$base" >/dev/null || [ ! -f "$dir/$base" ]; then
        rm -f "$dir/.retry-ring" 2>/dev/null || true
      elif [ "$(fm_path_age "$dir/.retry-ring")" -ge "$(fm_task_inbox_grace_secs)" ]; then
        printf 'retry %s' "$dir/$base"
        return 0
      fi
    fi
    printf 'quiet'
    return 0
  fi
  base=${oldest##*/}
  grace=$(fm_task_inbox_grace_secs)
  if [ "$(fm_path_age "$oldest")" -lt "$grace" ]; then
    printf 'quiet'
    return 0
  fi
  count=0
  last=0
  ladder=$(cat "$dir/.ring-state" 2>/dev/null || true)
  IFS=$(printf '\t') read -r rec_base count last result <<EOF
$ladder
EOF
  if [ -n "$rec_base" ] && [ "$rec_base" != "$base" ]; then
    count=0
    last=0
  fi
  case "$count" in ''|*[!0-9]*) count=0 ;; esac
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  if [ "$(cat "$dir/.escalated" 2>/dev/null || true)" = "$base" ]; then
    if [ "$rec_base" = "$base" ] && [ "$result" = composer-blocked ]; then
      printf 'recover %s' "$oldest"
    else
      printf 'quiet'
    fi
    return 0
  fi
  max=$(fm_task_inbox_ring_max)
  if [ "$count" -ge "$max" ]; then
    printf 'escalate %s %s' "$oldest" "$count"
    return 0
  fi
  now=$(date +%s)
  if [ "$((now - last))" -lt "$grace" ]; then
    printf 'quiet'
    return 0
  fi
  printf 'ring %s' "$oldest"
}

# The start-proof gate (bin/fm-required-skill-lib.sh owns the proof forms).
# A record whose body carries the required-skills machine line is indexed in
# .proof-pending when written. Its acknowledgement counts only once the task's
# status file holds a start proof for every listed skill inside the task's
# proof window - carrying the request's corr= token when the record is a
# marked secondmate request - so an
# acknowledged but unproven record is moved back out of handled/ and the
# ordinary ladder above keeps ringing it and then escalates. Proven or vanished
# entries leave the index. Runs under .seq.lock so it never races an enqueue.
fm_task_inbox_reopen_unproven() {  # <state-dir> <task-id>
  local state=$1 task=$2 dir idx lock name body list corr window keep='' status=0
  dir=$(fm_task_inbox_dir "$state" "$task")
  idx="$dir/.proof-pending"
  [ -s "$idx" ] || return 0
  window=$(fm_required_skills_window_from_meta "$state/$task.meta")
  # Lazy and undirected: only a task with a start-proof record pays for it.
  # shellcheck source=/dev/null
  declare -F fm_pending_reply_extract_corr >/dev/null ||
    . "$_FM_TASK_INBOX_LIB_DIR/fm-pending-reply-lib.sh"
  lock="$dir/.seq.lock"
  fm_task_inbox_lock_acquire "$lock" || return 1
  while IFS= read -r name; do
    fm_task_inbox_seq_of "$name" >/dev/null || continue
    if [ -f "$dir/$name" ]; then
      keep="$keep$name"$'\n'
      continue
    fi
    [ -f "$dir/handled/$name" ] || continue
    body=$(fm_task_inbox_body "$dir/handled/$name") || { keep="$keep$name"$'\n'; continue; }
    list=$(fm_required_skills_from_text "$body")
    corr=$(fm_pending_reply_extract_corr "$body")
    [ -n "$(fm_required_skills_missing "$state/$task.status" start "$list" "$corr" "$window")" ] || continue
    mv "$dir/handled/$name" "$dir/$name" || status=1
    keep="$keep$name"$'\n'
  done < "$idx"
  if [ -n "$keep" ]; then
    { printf '%s' "$keep" > "$idx.tmp" && mv "$idx.tmp" "$idx"; } 2>/dev/null || status=1
  else
    rm -f "$idx" 2>/dev/null || status=1
  fi
  fm_lock_release "$lock"
  return "$status"
}

# 0 when <record-path> is still waiting on its start proof (see above).
fm_task_inbox_awaits_proof() {  # <record-path>
  grep -qxF -- "${1##*/}" "${1%/*}/.proof-pending" 2>/dev/null
}

# Advance the ladder after a delivery attempt. A failed ring or a composer-
# protected skip still consumes budget so neither an unreadable pane nor a
# permanently blocked composer can retry silently forever. A positively dead or
# missing endpoint never enters the ladder: the watcher escalates it directly.
# A concurrently removed inbox is a successful no-op; otherwise failure means
# the caller must surface the unwritable ladder while the record remains
# unhandled.
fm_task_inbox_record_ring() {  # <state-dir> <task-id> <record-path> [result]
  local dir base ladder rec_base count last result
  dir=$(fm_task_inbox_dir "$1" "$2")
  base=${3##*/}
  count=0
  ladder=$(cat "$dir/.ring-state" 2>/dev/null || true)
  IFS=$(printf '\t') read -r rec_base count last result <<EOF
$ladder
EOF
  [ "$rec_base" = "$base" ] || count=0
  case "$count" in ''|*[!0-9]*) count=0 ;; esac
  [ -d "$dir" ] || return 0
  if ! { printf '%s\t%s\t%s\t%s\n' "$base" "$((count + 1))" "$(date +%s)" "${4:-attempted}" > "$dir/.ring-state"; } 2>/dev/null; then
    [ -d "$dir" ] || return 0
    return 1
  fi
}

# Mark the current oldest as escalated after its stale wake is durably queued,
# suppressing another wake on later polls. Wake-before-marker ordering favors
# at-least-once recovery: a crash or marker failure can cause a rare duplicate;
# stuck-crewmate-recovery owns the message from here.
fm_task_inbox_record_escalated() {  # <state-dir> <task-id> <record-path>
  local dir
  dir=$(fm_task_inbox_dir "$1" "$2")
  [ -d "$dir" ] || return 0
  if ! { printf '%s\n' "${3##*/}" > "$dir/.escalated"; } 2>/dev/null; then
    [ -d "$dir" ] || return 0
    return 1
  fi
}
