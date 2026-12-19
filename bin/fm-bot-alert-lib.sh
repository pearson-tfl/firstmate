#!/usr/bin/env bash
# Shared outage delivery to the supervising home's inbox.
# Source under bash; set STATE to the owning home's state directory.
# fm_bot_alert <episode-key> <subject> <body> [secondmate-id] posts one
# fm-inbox.sh note per episode to the supervising home (local parent walk,
# otherwise this home). Keys contain only A-Za-z0-9._-.
# The optional seat guard uses fm_secondmate_stopped, re-read after locking
# and before every attempt; its owner must be loaded when retrying that note.
# Each call tries twice; a saved note is delivery, including exit 3 (saved,
# wake not announced). An unsaved note leaves episode state and one durable
# check on this home so the alert is not dropped.
# fm_bot_alert_clear <key> ends the current episode after positive recovery:
# delivered state is removed, undelivered state is atomically retired to the
# backlog, independently of the next outage. It never recreates an absent home.
# fm_bot_alert_retry_pending [key] drains retired episodes (all, or one key).
# A new alert also retries its key's older episodes. Failed/stopped notes stay.
# Per-key active locks and per-retired-event locks serialize delivery/retirement.
# FM_BOT_ALERT_FAILURE_NEW reports a newly queued local failure notice.
# FM_BOT_ALERT_PENDING=1 after a failed fm_bot_alert means only sends failed:
# the alert's own send failed with a failure notice stored, or only a
# retired retry failed. FM_BOT_ALERT_SEND_FAILED marks a delivery that tried.
# FM_BOT_ALERT_SUBJECT_PREFIX may mark isolated live proofs as TEST.

FM_BOT_ALERT_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

fm_bot_alert_require() {
  # shellcheck source=bin/fm-wake-lib.sh
  command -v fm_lock_acquire_wait_bounded >/dev/null 2>&1 || . "$FM_BOT_ALERT_LIB_DIR/fm-wake-lib.sh"
  # shellcheck source=bin/fm-secondmate-parent-lib.sh
  . "$FM_BOT_ALERT_LIB_DIR/fm-secondmate-parent-lib.sh"
}

fm_bot_alert_key_valid() {
  case "$1" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
}

# Walk explicit local parent bindings only; no personal home is hardcoded.
# A remaining remote parent is not a local supervising home.
fm_bot_alert_destination_home() {
  local home
  [ -n "$STATE" ] || return 1
  home=$(cd -- "$(dirname -- "$STATE")" && pwd -P) || return 1
  home=$(fm_secondmate_parent_walk_local "$home") || return 1
  if fm_secondmate_parent_record_parse "$home/.fm-secondmate-parent" \
    && [ "$FM_SECONDMATE_PARENT_ROUTE" = remote ]; then
    return 1
  fi
  printf '%s\n' "$home"
}

fm_bot_alert_seat_allowed() {
  [ -n "$1" ] || return 0
  if ! command -v fm_secondmate_stopped >/dev/null 2>&1; then
    echo "bot alert deferred: secondmate stop policy unavailable for $1" >&2
    return 1
  fi
  ! fm_secondmate_stopped "$1"
}

fm_bot_alert_state_valid() {
  local base=$1 path
  [ -d "$base" ] && [ ! -L "$base" ] || return 1
  for path in key subject body seat request sent failure-noted; do
    if [ -L "$base/$path" ] || { [ -e "$base/$path" ] && [ ! -f "$base/$path" ]; }; then
      echo "bot alert state is not a regular file: $base/$path" >&2
      return 1
    fi
  done
  [ -r "$base/key" ] && [ -r "$base/subject" ] && [ -r "$base/body" ]
}

fm_bot_alert_remove_state() {
  local base=$1
  fm_bot_alert_state_valid "$base" || return 1
  rm -f "$base/key" "$base/subject" "$base/body" "$base/seat" "$base/request" \
    "$base/sent" "$base/failure-noted" && rmdir "$base"
}

fm_bot_alert_episode_request_id() {  # <base> <key> -> id on stdout
  local base=$1 key=$2 request
  if [ -e "$base/request" ]; then
    request=$(cat "$base/request") && fm_bot_alert_key_valid "$request" || return 1
    printf '%s\n' "$request"
    return 0
  fi
  request="bot-alert-$key-$(date +%s)-$RANDOM"
  fm_bot_alert_key_valid "$request" || return 1
  printf '%s\n' "$request" > "$base/request" || return 1
  printf '%s\n' "$request"
}

# Caller holds the active-key or retired-event lock throughout this operation.
fm_bot_alert_deliver_locked() {
  local base=$1 key subject body seat='' dest out rc=1 _ note_rc request
  FM_BOT_ALERT_SEND_FAILED=0
  fm_bot_alert_state_valid "$base" || return 1
  [ ! -e "$base/sent" ] || return 0
  key=$(cat "$base/key") && fm_bot_alert_key_valid "$key" || return 1
  subject=$(cat "$base/subject") && body=$(cat "$base/body") || return 1
  if [ -e "$base/seat" ]; then
    seat=$(cat "$base/seat") && fm_bot_alert_key_valid "$seat" || return 1
  fi
  request=$(fm_bot_alert_episode_request_id "$base" "$key") || return 1
  dest=$(fm_bot_alert_destination_home) || dest=
  for _ in 1 2; do
    fm_bot_alert_seat_allowed "$seat" || return 0
    out=''
    note_rc=1
    if [ -n "$dest" ]; then
      note_rc=0
      out=$(env FM_HOME="$dest" FM_STATE_OVERRIDE="$dest/state" \
        FM_DATA_OVERRIDE="$dest/data" FM_CONFIG_OVERRIDE="$dest/config" \
        bash "$FM_BOT_ALERT_LIB_DIR/fm-inbox.sh" note \
        --request-id "$request" --json -- "${subject}: ${body}" 2>&1) || note_rc=$?
    fi
    # 0 = saved and announced; 3 = saved, wake not announced. Both keep the note.
    case "$note_rc" in
      0|3)
        FM_BOT_ALERT_SEND_FAILED=0
        if printf '%s\n' "$out" > "$base/sent"; then rc=0; fi
        break
        ;;
    esac
    FM_BOT_ALERT_SEND_FAILED=1
    if [ ! -e "$base/failure-noted" ]; then
      fm_lock_acquire_wait "$FM_WAKE_QUEUE_LOCK" || break
      if ! fm_bot_alert_seat_allowed "$seat"; then
        fm_lock_release "$FM_WAKE_QUEUE_LOCK" || return 1
        return 0
      fi
      if fm_wake_append_locked check "bot-alert-failed-$key-$(date +%s)-$RANDOM" \
        "check: supervising-home inbox note failed; retry pending: $subject; $body" \
        && printf 'notified\n' > "$base/failure-noted"; then
        FM_BOT_ALERT_FAILURE_NEW=1
      else
        fm_lock_release "$FM_WAKE_QUEUE_LOCK" || true
        break
      fi
      fm_lock_release "$FM_WAKE_QUEUE_LOCK" || break
    fi
  done
  return "$rc"
}

fm_bot_alert_retry_pending() {  # [episode-key filter]
  local filter=${1:-} backlog="$STATE/.bot-alert-backlog" base key lock rc=0
  FM_BOT_ALERT_FAILURE_NEW=0
  [ -z "$filter" ] || fm_bot_alert_key_valid "$filter" || return 1
  [ ! -L "$backlog" ] || return 1
  [ -e "$backlog" ] || return 0
  [ -d "$backlog" ] || return 1
  fm_bot_alert_require || return 1
  for base in "$backlog"/episode-*; do
    [ -e "$base" ] || [ -L "$base" ] || continue
    case "$base" in *.lock) continue ;; esac
    lock="$base.lock"
    if ! fm_lock_acquire_wait_bounded "$lock" 5; then rc=1; continue; fi
    # Another drainer can have delivered and removed it during the wait.
    if [ ! -e "$base" ] && [ ! -L "$base" ]; then
      fm_lock_release "$lock" || rc=1
      continue
    fi
    if ! fm_bot_alert_state_valid "$base" \
      || ! key=$(cat "$base/key") || ! fm_bot_alert_key_valid "$key"; then
      rc=1
    elif [ -z "$filter" ] || [ "$key" = "$filter" ]; then
      fm_bot_alert_deliver_locked "$base" || rc=1
      if [ -f "$base/sent" ] && [ ! -L "$base/sent" ]; then
        fm_bot_alert_remove_state "$base" || rc=1
      fi
    fi
    fm_lock_release "$lock" || rc=1
  done
  return "$rc"
}

fm_bot_alert() {  # <episode-key> <subject> <body> [secondmate-id]
  local key=$1 subject=$2 body=$3 seat=${4:-} base lock rc=0
  # shellcheck disable=SC2034
  FM_BOT_ALERT_FAILURE_NEW=0 FM_BOT_ALERT_PENDING=0
  fm_bot_alert_key_valid "$key" || return 1
  [ -z "$seat" ] || fm_bot_alert_key_valid "$seat" || return 1
  fm_bot_alert_require || return 1
  fm_bot_alert_retry_pending "$key" || rc=1
  base="$STATE/.bot-alert-$key"
  lock="$base.lock"
  fm_lock_acquire_wait_bounded "$lock" 5 || return 1
  if ! fm_bot_alert_seat_allowed "$seat"; then
    fm_lock_release "$lock"
    return $?
  fi
  if [ -L "$base" ] || { [ -e "$base" ] && [ ! -d "$base" ]; }; then
    fm_lock_release "$lock" || true
    return 1
  fi
  if [ ! -e "$base" ]; then
    if ! mkdir "$base" || ! printf '%s' "$key" > "$base/key" \
      || ! printf '%s' "${FM_BOT_ALERT_SUBJECT_PREFIX:-}$subject" > "$base/subject" \
      || ! printf '%s' "$body" > "$base/body"; then
      fm_lock_release "$lock" || true
      return 1
    fi
  fi
  if ! fm_bot_alert_state_valid "$base"; then
    fm_lock_release "$lock" || true
    return 1
  fi
  if [ -n "$seat" ] && ! printf '%s' "$seat" > "$base/seat"; then
    rc=1
  else
    if ! fm_bot_alert_deliver_locked "$base"; then
      rc=1
      if [ "$FM_BOT_ALERT_SEND_FAILED" = 1 ] && [ -f "$base/failure-noted" ]; then
        FM_BOT_ALERT_PENDING=1
      fi
    elif [ "$rc" -ne 0 ]; then
      FM_BOT_ALERT_PENDING=1
    fi
  fi
  # shellcheck disable=SC2034 # Output global, read by the sourcing caller.
  fm_lock_release "$lock" || { rc=1; FM_BOT_ALERT_PENDING=0; }
  return "$rc"
}

fm_bot_alert_clear() {  # <episode-key>
  local key=$1 base lock backlog target rc=0
  fm_bot_alert_key_valid "$key" || return 1
  if [ ! -e "$STATE" ] && [ ! -L "$STATE" ]; then return 0; fi
  [ -d "$STATE" ] || return 1
  fm_bot_alert_require || return 1
  base="$STATE/.bot-alert-$key"
  lock="$base.lock"
  fm_lock_acquire_wait_bounded "$lock" 5 || return 1
  if [ ! -e "$base" ] && [ ! -L "$base" ]; then
    :
  elif ! fm_bot_alert_state_valid "$base"; then
    rc=1
  elif [ -e "$base/sent" ]; then
    fm_bot_alert_remove_state "$base" || rc=1
  else
    backlog="$STATE/.bot-alert-backlog"
    target="$backlog/episode-$key-$(date +%s)-${BASHPID:-$$}-$RANDOM"
    if [ -L "$backlog" ] || { [ -e "$backlog" ] && [ ! -d "$backlog" ]; } \
      || [ -e "$target" ] || [ -L "$target" ]; then
      rc=1
    elif ! mkdir -p "$backlog" || ! mv "$base" "$target"; then
      rc=1
    fi
  fi
  fm_lock_release "$lock" || rc=1
  return "$rc"
}
