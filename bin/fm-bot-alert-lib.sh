#!/usr/bin/env bash
# fm-bot-alert-lib.sh - shared bot:firstmate outage delivery.
# Source under bash; set STATE to the owning home's state directory.
# fm_bot_alert <episode-key> <subject> <body> sends a handoff once per episode.
# Keys contain only A-Za-z0-9._-; callers own grouping and call
# fm_bot_alert_clear <episode-key> only after positive recovery evidence.
# Each call tries twice; failed delivery stays pending for the next check.
# Main gets one durable check on transport failure, independently of delivery.
# Success, failure notification and retry receipt are serialized per key.
# A failed send's Orca request id and original payload survive later checks;
# retries replay that receipt instead of risking a second accepted message.
# FM_BOT_ALERT_SUBJECT_PREFIX may mark an isolated live proof as TEST.

FM_BOT_ALERT_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

fm_bot_alert_require() {
  # shellcheck source=bin/fm-wake-lib.sh
  command -v fm_lock_acquire_wait_bounded >/dev/null 2>&1 || . "$FM_BOT_ALERT_LIB_DIR/fm-wake-lib.sh"
  # shellcheck source=bin/fm-backend.sh
  . "$FM_BOT_ALERT_LIB_DIR/fm-backend.sh"
  fm_backend_source orca
}

fm_bot_alert_key_valid() {
  case "$1" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
}

fm_bot_alert_request_id() {
  python3 -c '
import json, re, sys
text = sys.stdin.read()
for match in re.finditer(r"\{", text):
    try:
        obj, _ = json.JSONDecoder().raw_decode(text[match.start():])
        value = obj.get("error", {}).get("data", {}).get("orchestrationRequestId", "")
        if isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9._-]+", value):
            print(value)
            break
    except (ValueError, AttributeError):
        continue
'
}

fm_bot_alert() {  # <episode-key> <subject> <body>
  local key=$1 subject=$2 body=$3 base lock rc=1 attempt out cli path request=''
  local -a retry=()
  FM_BOT_ALERT_FAILURE_NEW=0
  fm_bot_alert_key_valid "$key" || return 1
  fm_bot_alert_require || return 1
  base="$STATE/.bot-alert-$key"
  lock="$base.lock"
  fm_lock_acquire_wait_bounded "$lock" 5 || return 1
  if [ -f "$base.sent" ] && [ ! -L "$base.sent" ]; then
    fm_lock_release "$lock"
    return $?
  fi
  # Refuse unexpected state rather than following a symlink or suppressing mail.
  for path in "$base.sent" "$base.failure-noted" "$base.subject" "$base.body" "$base.request"; do
    if [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then
      fm_lock_release "$lock" || true
      return 1
    fi
  done
  if [ ! -e "$base.subject" ] && [ ! -e "$base.body" ]; then
    if ! printf '%s' "${FM_BOT_ALERT_SUBJECT_PREFIX:-}$subject" > "$base.subject" \
      || ! printf '%s' "$body" > "$base.body"; then
      fm_lock_release "$lock" || true
      return 1
    fi
  fi
  if ! subject=$(cat "$base.subject") || ! body=$(cat "$base.body"); then
    fm_lock_release "$lock" || true
    return 1
  fi
  if [ -e "$base.request" ]; then
    if ! request=$(cat "$base.request") || ! fm_bot_alert_key_valid "$request"; then
      fm_lock_release "$lock" || true
      return 1
    fi
  fi
  cli=${ORCA_CLI_COMMAND:-}
  [ -n "$cli" ] || cli=$(fm_backend_orca_bin) || cli=''
  # shellcheck source=bin/fm-timeout-lib.sh
  . "$FM_BOT_ALERT_LIB_DIR/fm-timeout-lib.sh"
  for attempt in 1 2; do
    retry=()
    [ -z "$request" ] || retry=(--retry-request "$request")
    out=''
    if [ -n "$cli" ] && out=$(fm_run_timed 20 "$cli" orchestration send --to bot:firstmate --type handoff \
      --subject "$subject" --body-file "$base.body" ${retry[@]+"${retry[@]}"} --json 2>&1); then
      if printf '%s\n' "$out" > "$base.sent"; then rc=0; fi
      break
    fi
    if [ -z "$request" ]; then
      request=$(printf '%s' "$out" | fm_bot_alert_request_id) || break
      if [ -n "$request" ]; then
        printf '%s\n' "$request" > "$base.request" || break
      fi
    fi
    if [ ! -e "$base.failure-noted" ]; then
      if fm_wake_append check "bot-alert-failed-$key-$(date +%s)-$RANDOM" \
        "check: bot:firstmate alert delivery failed; retry pending: $subject; $body" \
        && printf 'notified\n' > "$base.failure-noted"; then
        FM_BOT_ALERT_FAILURE_NEW=1
      else
        break
      fi
    fi
  done
  fm_lock_release "$lock" || rc=1
  return "$rc"
}

fm_bot_alert_clear() {  # <episode-key>
  local key=$1 base lock rc=0
  fm_bot_alert_key_valid "$key" || return 1
  # Retirement may already have removed this home; locking must not revive it.
  if [ ! -e "$STATE" ] && [ ! -L "$STATE" ]; then return 0; fi
  [ -d "$STATE" ] || return 1
  fm_bot_alert_require || return 1
  base="$STATE/.bot-alert-$key"
  lock="$base.lock"
  fm_lock_acquire_wait_bounded "$lock" 5 || return 1
  rm -f "$base.sent" "$base.failure-noted" "$base.subject" "$base.body" "$base.request" || rc=1
  fm_lock_release "$lock" || rc=1
  return "$rc"
}
