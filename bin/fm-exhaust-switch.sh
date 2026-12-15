#!/usr/bin/env bash
# fm-exhaust-switch.sh - move a seat off a login that has run out of usage,
# onto the best other login, on the same conversation.
#
# Usage:
#   fm-exhaust-switch.sh [check]   one pass over this home's local seats
#   fm-exhaust-switch.sh arm       run `check` on the watcher's check cycle
#   fm-exhaust-switch.sh arm --default   the same unless this home disarmed it
#                                  (bin/fm-bootstrap.sh runs this at every start)
#   fm-exhaust-switch.sh disarm    stop running it there and keep it off
#   fm-exhaust-switch.sh move <task-id> <login>   (internal: one detached move)
#   fm-exhaust-switch.sh --help
#
# docs/configuration.md "Exhausted-login switch" owns the operator contract;
# this header owns the mechanics.
#
# Detection reads each seat's own session file, never its screen:
#   omp     the file its spawn-written extension records
#           (bin/fm-omp-profile-lib.sh fm_omp_session_file). Exhausted when the
#           last assistant message ended in error with errorStatus 429 and a
#           retry-after-ms beyond FM_EXHAUST_MIN_WAIT_MS (default 300000, omp's
#           own retry.maxDelayMs default), so omp gave up retrying.
#   claude  ~/.claude/projects/*/<agent_session_id>.jsonl (the shared
#           transcript the `account` verb moves). Exhausted on Claude Code's
#           own usage-stop text, never its transient throttle (claude_exhaustion).
# A seat is moved only once its busy state reads idle (bin/fm-busy-lib.sh), so
# a seat still retrying or working is left until a later cycle, and each error
# is acted on once (state/<id>.exhaust-switch keeps its key; a failed record
# also holds its login until its `until`, compared with seat_login).
#
# The move records the login in the machine-wide exhausted-login record
# (bin/fm-worker-account-lib.sh), so no launch from any home picks it until its
# wait passes, then runs the existing control plane detached from the check,
# which the watcher bounds to FM_CHECK_TIMEOUT:
#   omp     bin/fm-control.sh <id> resume: the same session file on a profile
#           re-picked by usage (a pin yields while its login is exhausted).
#   claude  bin/fm-control.sh <id> account <num>: the identical conversation
#           on the cswap account fm_account_rules_pick ranks best.
# The launch owner appends the move to data/account-switches.log. Each start
# and each outcome prints one line, which the watcher turns into a wake,
# except a failure on a login the seat has already left.
# Remote secondmates and raw-command seats are skipped: the control plane
# cannot move them. A Claude seat pinned by a worker-account pin file
# (config/secondmate-accounts/<id>/claude-account or config/claude-account,
# read via bin/fm-worker-account-lib.sh fm_worker_account_pin) is never moved:
# check reports exhaustion once until the login's reset (status=pinned) with
# no control call, and move refuses it (including if a pin lands after check).
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
export FM_HOME
CHECK_ID=exhaust-switch
CHECK_SHIM="$STATE/$CHECK_ID.check.sh"
DISARMED="$STATE/$CHECK_ID.disarmed"
MIN_WAIT_MS=${FM_EXHAUST_MIN_WAIT_MS:-300000}
CONTROL_BIN="$SCRIPT_DIR/fm-control.sh"
# Test seam: an isolated suite may stand in for the control plane.
[ "${FM_TEST_SEAM:-}" != 1 ] || CONTROL_BIN=${FM_TEST_EXHAUST_CONTROL:-$CONTROL_BIN}
# Claude's stop names its reset only as text ("resets 8:50pm (Europe/London)");
# when none parses to a future time, hold its login this long instead.
CLAUDE_HOLD_SECONDS=${FM_EXHAUST_CLAUDE_HOLD_SECONDS:-18000}

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$SCRIPT_DIR/fm-busy-lib.sh"
# shellcheck source=bin/fm-omp-profile-lib.sh
. "$SCRIPT_DIR/fm-omp-profile-lib.sh"

# Test seam: an isolated suite may pin the clock the waits are measured from.
now_epoch() {
  if [ "${FM_TEST_SEAM:-}" = 1 ] && [ -n "${FM_TEST_EXHAUST_NOW:-}" ]; then
    printf '%s\n' "$FM_TEST_EXHAUST_NOW"
  else
    date +%s
  fi
}

iso_minute() { date -u -r "$1" +%Y-%m-%dT%H:%MZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%MZ; }

usage() { sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"; }

record_get() {  # <id> <key>
  [ -f "$STATE/$1.exhaust-switch" ] || return 0
  sed -n "s/^$2=//p" "$STATE/$1.exhaust-switch" | tail -n 1
}

record_set() {  # <id> <key=value>...
  local id=$1
  shift
  printf '%s\n' "$@" >> "$STATE/$id.exhaust-switch"
}

# omp_exhaustion <session-file>: "<error-key> <until-epoch>" for a long 429.
omp_exhaustion() {
  tail -n 400 "$1" | jq -c 'select(.type == "message" and .message.role == "assistant") | .message' 2>/dev/null \
    | jq -rs --argjson min "$MIN_WAIT_MS" '
      last // empty
      | select(.stopReason == "error" and .errorStatus == 429)
      | ((.errorMessage // "") | capture("retry-after-ms=(?<ms>[0-9]+)").ms | tonumber) as $ms
      | select($ms > $min)
      | "\(.timestamp) \(((.completedAt // .timestamp) + $ms) / 1000 | floor)"' 2>/dev/null
}

# claude_exhaustion <session-file>: "<error-key> <until-epoch>" for a usage stop.
# The accepted wording and the throttle it rejects are the dated record in
# docs/verification/runtime-backends.md "Exhausted-login signals".
claude_exhaustion() {
  local stop key now until
  stop=$(tail -n 400 "$1" | jq -rs '
    map(select(.type == "assistant")) | last // empty
    | select(.isApiErrorMessage == true and .error == "rate_limit")
    | ([.message.content[]? | select(.type == "text") | .text] | join("")) as $text
    | select($text | test("^You(\u0027ve| have) (hit|reached) your |^You\u0027re out of usage"))
    | "\(.timestamp)\t\((.timestamp // "" | tostring | sub("\\.[0-9]+"; "") | fromdateiso8601?) // "")\t\($text | gsub("\n"; " "))"' 2>/dev/null)
  [ -n "$stop" ] || return 0
  key=${stop%%$'\t'*}
  now=$(now_epoch)
  until=$(claude_reset "$(printf '%s' "$stop" | cut -f2)" "$now" "$(printf '%s' "$stop" | cut -f3-)") \
    || until=$(( now + CLAUDE_HOLD_SECONDS ))
  printf '%s %s\n' "$key" "$until"
}

# claude_reset <stop-epoch> <now-epoch> <text>: the epoch the stop's
# "resets [Mon D, |Mon D at ]H[:MM]am|pm (Zone)" names, as the first such
# time after the stop in that zone; fails when none parses or it has passed.
claude_reset() {
  perl -MPOSIX=mktime,tzset -e '
    my ($stop, $now, $text) = @ARGV;
    exit 1 unless $stop =~ /^\d+$/ && $now =~ /^\d+$/;
    $text =~ /resets\s+\**(?:([A-Za-z]{3})[a-z]*\.?\s+(\d{1,2})(?:,\s*|\s+at\s+|\s+))?(\d{1,2})(?::(\d{2}))?\s*([ap]m)\s*\(([A-Za-z][A-Za-z0-9_+\/-]*)\)/i or exit 1;
    my ($mon, $day, $h, $m, $ap, $tz) = ($1, $2, $3, $4 // 0, lc $5, $6);
    exit 1 if $h < 1 || $h > 12 || $m > 59 || $tz =~ /\.\./;
    exit 1 unless $tz eq "UTC" || -f "/usr/share/zoneinfo/$tz";
    $h = $h % 12 + ($ap eq "pm" ? 12 : 0);
    $ENV{TZ} = $tz;
    tzset();
    my @l = localtime($stop);
    my ($d, $mi, $y) = ($l[3], $l[4], $l[5]);
    if (defined $mon) {
      my %months;
      @months{qw(jan feb mar apr may jun jul aug sep oct nov dec)} = 0 .. 11;
      ($d, $mi) = ($day, $months{lc $mon});
      exit 1 unless defined $mi;
      # Only a late-year stop naming an early-year date crosses into the next year.
      $y++ if $mi < $l[4] - 6;
    }
    my $t = mktime(0, $m, $h, $d, $mi, $y, 0, 0, -1);
    $t = mktime(0, $m, $h, ++$d, $mi, $y, 0, 0, -1) if !defined $mon && defined $t && $t <= $stop;
    exit 1 unless defined $t;
    # mktime normalises Feb 30 and a clock-change gap; refuse a time that does not round-trip.
    my @r = localtime($t);
    exit 1 unless $r[1] == $m && $r[2] == $h && (!defined $mon || ($r[3] == $d && $r[4] == $mi));
    exit 1 unless defined $t && $t > $now;
    print "$t\n";' "$@"
}

claude_session_file() {  # <meta>
  local sid root
  sid=$(fm_meta_get "$1" agent_session_id)
  [ -n "$sid" ] || return 1
  root=$(fm_meta_get "$1" account_root)
  find "$HOME/.claude/projects" ${root:+"$root/projects"} -maxdepth 2 -name "$sid.jsonl" -type f 2>/dev/null \
    | head -n 1 | grep .
}

# claude_login <meta>: the seat's cswap account, else cswap's active login.
claude_login() {
  local account
  account=$(fm_meta_get "$1" account)
  case "$account" in
    cswap:*) printf '%s\n' "$account"; return 0 ;;
  esac
  fm_account_rules_list 2>/dev/null | jq -r 'first(.accounts[] | select(.active == true) | "cswap:\(.number)") // empty'
}

# seat_login <meta>: the login a local omp or Claude seat is on now.
seat_login() {
  case "$(fm_meta_get "$1" harness)" in
    # omp's unnamed default profile maps to its login too, so a named profile
    # sharing that login is not a move target.
    omp) fm_omp_profile_login "$(fm_meta_get "$1" omp_profile)" "$(fm_omp_cswap_list 2>/dev/null)" ;;
    claude) claude_login "$1" ;;
  esac
}

# seat_pin <meta> <id> <harness>: prints the worker-account pin path when the
# seat is pinned (return 0), returns 3 when unpinned, or 1 when unreadable.
seat_pin() {
  local mate=''
  [ "$(fm_meta_get "$1" kind)" != secondmate ] || mate=$2
  fm_worker_account_pin "$3" "$CONFIG" "$mate"
}

check_seat() {  # <meta>
  local meta=$1 id harness file found key until login verdict pin_path pin_rc meta_account pin_token
  id=$(basename "$meta" .meta)
  [ -z "$(fm_meta_get "$meta" remote_host)" ] || return 0
  harness=$(fm_meta_get "$meta" harness)
  case "$harness" in
    omp)
      file=$(fm_omp_session_file "$STATE" "$id") || return 0
      found=$(omp_exhaustion "$file")
      ;;
    claude)
      file=$(claude_session_file "$meta") || return 0
      found=$(claude_exhaustion "$file")
      ;;
    *) return 0 ;;
  esac
  [ -n "$found" ] || return 0
  key=${found%% *}
  until=${found#* }
  [ "$(record_get "$id" key)" != "$key" ] || return 0
  verdict=$(fm_busy_classify_meta "$meta" "$id" "$STATE")
  case "$verdict" in idle*) ;; *) return 0 ;; esac
  pin_rc=0
  pin_path=$(seat_pin "$meta" "$id" "$harness") || pin_rc=$?
  if [ "$pin_rc" -ne 3 ]; then
    meta_account=$(fm_meta_get "$meta" account)
    if [ -n "$meta_account" ]; then
      login=$meta_account
    else
      pin_token=
      [ "$pin_rc" -ne 0 ] || pin_token=$(fm_worker_account_read "$harness" "$pin_path" 2>/dev/null) || pin_token=
      login=${pin_token%%$'\t'*}
      [ -n "$login" ] || login=$(seat_login "$meta")
      [ -n "$login" ] || login=${pin_path:-unknown}
    fi
    case "$(record_get "$id" status)" in
      pinned|failed)
        if [ "$(record_get "$id" login)" = "$login" ] \
          && [ "$(now_epoch)" -lt "$(record_get "$id" until)" ] 2>/dev/null; then
          return 0
        fi
        ;;
    esac
    case "$login" in
      cswap:*)
        fm_login_exhausted_record "$login" "$until" "fm-exhaust-switch:$id" \
          || echo "warning: could not record $login as exhausted in $(fm_login_exhausted_file)" >&2
        ;;
    esac
    : > "$STATE/$id.exhaust-switch"
    if [ "$pin_rc" -eq 0 ]; then
      record_set "$id" "key=$key" "login=$login" "until=$until" "status=pinned" "at=$(date +%s)" "reported=1"
      printf 'exhaust-switch: %s ran out of usage on %s (wait until %s); seat is pinned by %s, so not moving it\n' \
        "$id" "$login" "$(iso_minute "$until")" "$pin_path"
    else
      record_set "$id" "key=$key" "login=$login" "until=$until" "status=failed" "detail=cannot verify worker account pin" "at=$(date +%s)" "reported=1"
      printf 'exhaust-switch: %s ran out of usage on %s (wait until %s); cannot verify worker account pin, so not moving it\n' \
        "$id" "$login" "$(iso_minute "$until")"
    fi
    return 0
  fi
  login=$(seat_login "$meta")
  [ -n "$login" ] || { record_set "$id" "key=$key" "status=failed" "detail=no cswap account is known for this Claude seat" "reported=0"; return 0; }
  # A move that failed to leave this login is not retried, or re-reported,
  # on each later stop before the login's reset.
  if [ "$(record_get "$id" status)" = failed ] && [ "$(record_get "$id" login)" = "$login" ] \
    && [ "$(now_epoch)" -lt "$(record_get "$id" until)" ] 2>/dev/null; then
    return 0
  fi
  fm_login_exhausted_record "$login" "$until" "fm-exhaust-switch:$id" \
    || echo "warning: could not record $login as exhausted in $(fm_login_exhausted_file)" >&2
  : > "$STATE/$id.exhaust-switch"
  record_set "$id" "key=$key" "login=$login" "until=$until" "status=moving" "at=$(date +%s)" "reported=1"
  # Detached into its own process group so the watcher's check timeout cannot
  # cut a move off halfway; fm-control's own lock serialises it per task.
  perl -e 'setpgrp(0, 0); exec @ARGV' -- \
    "$SCRIPT_DIR/fm-exhaust-switch.sh" move "$id" "$login" \
    > "$STATE/$id.exhaust-switch.log" 2>&1 < /dev/null &
  printf 'exhaust-switch: %s ran out of usage on %s (wait until %s); moving it to another login on the same conversation\n' \
    "$id" "$login" "$(iso_minute "$until")"
}

report_outcomes() {
  local f id status reset now_login
  for f in "$STATE"/*.exhaust-switch; do
    [ -f "$f" ] || continue
    id=$(basename "$f" .exhaust-switch)
    [ "$(record_get "$id" reported)" = 0 ] || continue
    status=$(record_get "$id" status)
    reset=$(record_get "$id" until)
    [ -z "$reset" ] || reset="; $(record_get "$id" login) resets $(iso_minute "$reset")"
    case "$status" in
      done) printf 'exhaust-switch: %s moved from %s to %s on the same conversation%s\n' "$id" "$(record_get "$id" login)" "$(record_get "$id" to)" "$reset" ;;
      failed)
        # The seat has left that login another way, so the failure is moot.
        now_login=$(seat_login "$STATE/$id.meta")
        if [ -n "$now_login" ] && [ "$now_login" != "$(record_get "$id" login)" ]; then
          record_set "$id" "reported=1"
          continue
        fi
        printf 'exhaust-switch: %s could not be moved off %s: %s%s (log: %s)\n' "$id" "$(record_get "$id" login)" "$(record_get "$id" detail)" "$reset" "$STATE/$id.exhaust-switch.log" ;;
      *) continue ;;
    esac
    record_set "$id" "reported=1"
  done
}

action_check() {
  local meta
  [ -d "$STATE" ] || return 0
  report_outcomes
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] || continue
    check_seat "$meta"
  done
}

# move_pin_refusal <meta> <id> <harness> <login>: prints an error and returns 0
# when the seat is pinned (or its pin cannot be verified), else returns 1.
move_pin_refusal() {
  local meta=$1 id=$2 harness=$3 login=$4 pin_path pin_rc=0
  pin_path=$(seat_pin "$meta" "$id" "$harness") || pin_rc=$?
  if [ "$pin_rc" -eq 0 ]; then
    printf 'error: %s pins %s; refusing to move it off %s\n' "$pin_path" "$id" "$login"
    return 0
  elif [ "$pin_rc" -ne 3 ]; then
    printf 'error: cannot verify worker account pin for %s; refusing to move it off %s\n' "$id" "$login"
    return 0
  fi
  return 1
}

action_move() {  # <id> <login>
  local id=$1 login=$2 meta="$STATE/$1.meta" out rc target to project list mate harness
  harness=$(fm_meta_get "$meta" harness)
  if out=$(move_pin_refusal "$meta" "$id" "$harness" "$login"); then
    rc=1
  else
    case "$harness" in
      omp)
        list=$(fm_omp_cswap_list 2>/dev/null)
        if [ -z "$(fm_omp_profile_logins "$list")" ]; then
          # Without a named profile the resume would land on the same login.
          out="error: no omp profile under $(fm_omp_root)/profiles has a login to move to"
          rc=1
        else
          out=$("$CONTROL_BIN" "$id" resume \
            --note "Firstmate moved this seat to another login because $login ran out of usage; carry on with your task." 2>&1)
          rc=$?
          to="omp:$(fm_meta_get "$meta" omp_profile)"
          if [ "$rc" -eq 0 ] && [ "$(fm_omp_profile_login "$(fm_meta_get "$meta" omp_profile)" "$list")" = "$login" ]; then
            out="error: the resumed seat is still on $login"
            rc=1
          fi
        fi
        ;;
      claude)
        project=$(fm_worker_account_project "$(fm_meta_get "$meta" project)")
        mate=
        [ "$(fm_meta_get "$meta" kind)" != secondmate ] || mate=$id
        if target=$(fm_account_rules_pick "$CONFIG" "$project" "${login#cswap:}" "$mate" 2>&1); then
          if out=$(move_pin_refusal "$meta" "$id" "$harness" "$login"); then
            rc=1
          else
            out=$("$CONTROL_BIN" "$id" account "$target" 2>&1)
            rc=$?
            to="cswap:$target"
          fi
        else
          out=$target
          rc=1
        fi
        ;;
      *) out="unsupported harness"; rc=1 ;;
    esac
  fi
  printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    record_set "$id" "status=done" "to=$to" "reported=0"
  else
    record_set "$id" "status=failed" "detail=$(printf '%s\n' "$out" | grep -m1 '^error:' | cut -c1-300)" "reported=0"
  fi
  return "$rc"
}

action_arm() {
  local home tmp
  if [ "${1:-}" = --default ]; then
    [ ! -e "$DISARMED" ] || return 0
  fi
  home=$(CDPATH='' cd -- "$FM_HOME" 2>/dev/null && pwd -P) || { echo "error: cannot resolve FM_HOME $FM_HOME" >&2; return 1; }
  [ -d "$STATE" ] && [ ! -L "$STATE" ] && [ ! -L "$CHECK_SHIM" ] || { echo "error: $CHECK_SHIM is unsafe to write" >&2; return 1; }
  tmp=$(umask 077; mktemp "$STATE/.fm-exhaust-switch-check.XXXXXX") || return 1
  printf '%s\n' '#!/usr/bin/env bash' \
    '# Auto-generated by fm-exhaust-switch.sh - exhausted-login switch shim.' \
    "export FM_HOME=$(printf '%q' "$home")" \
    "exec $(printf '%q' "$SCRIPT_DIR/fm-exhaust-switch.sh") check" > "$tmp" || { rm -f -- "$tmp"; return 1; }
  if ! chmod 0700 "$tmp" || ! mv -f -- "$tmp" "$CHECK_SHIM"; then
    rm -f -- "$tmp"
    return 1
  fi
  # An unregistered shim makes the watcher raise an untrusted-check alarm.
  FM_HOME="$home" "$SCRIPT_DIR/fm-check-register.sh" "$CHECK_ID" >/dev/null \
    || { rm -f -- "$CHECK_SHIM"; echo "error: could not register $CHECK_SHIM" >&2; return 1; }
  rm -f -- "$DISARMED"
  printf 'armed: state/%s.check.sh\n' "$CHECK_ID"
}

case "${1:-check}" in
  check) action_check ;;
  move) [ "$#" -eq 3 ] || { usage >&2; exit 2; }; action_move "$2" "$3" ;;
  arm) action_arm "${2:-}" ;;
  disarm)
    : > "$DISARMED" && "$SCRIPT_DIR/fm-check-unregister.sh" "$CHECK_ID" \
      && printf 'disarmed: state/%s.check.sh\n' "$CHECK_ID"
    ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
