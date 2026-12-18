#!/usr/bin/env bash
# tests/fm-task-inbox.test.sh - the per-task steering inbox
# (bin/fm-task-inbox-lib.sh) and the watcher's re-ring ladder.
#
# The inbox+doorbell design replaces typed steer payloads with durable
# sequenced records acknowledged by an atomic mv into handled/; the terminal
# carries only a constant doorbell line, and the watcher re-rings an
# unacknowledged message before escalating once as an ordinary stale wake.
# These tests pin the semantics with real processes:
#   1. A message is written durably and appears in the inbox, byte-exact
#      including newlines, with a doorbell naming the inbox glob, numeric order,
#      and handled/.
#   2. Sequencing dedups per worker lifetime: the handled mv retires a record,
#      re-acking it is a no-op, and an acknowledged sequence is never reissued.
#      The idempotent enqueue (the remote steer leg's primitive) additionally
#      dedups an exact-body re-run onto the existing record, handled or not.
#   3. Concurrent writers serialize on the sequence lock: no clobbered records.
#   4. The re-ring ladder: within grace is quiet, past grace rings, ring
#      spacing holds, a spent budget escalates exactly once, and an
#      acknowledgement resets the ladder for the next message.
#   5. A real fm-watch.sh subprocess re-rings the doorbell for an unhandled
#      aged message on an idle pane WITHOUT waking firstmate, waits on a busy
#      pane, stays silent on a healthy/empty inbox, surfaces unwritable ladder
#      bookkeeping only while its record remains unhandled, and emits exactly
#      one stale wake once the ring budget is spent.
#   6. Dead panes: the doorbell line is a shell no-op when executed by a bare
#      shell, the ring skips an agent the backend classifies dead, and the
#      watcher surfaces such a record exactly once instead of re-ringing.
#   7. A fire-and-forget record stays outside the ladder, but one whose first
#      ring did not land gets exactly one retry ring and never escalates. The
#      retry waits while the worker has an open decision of its own.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

WATCH="$ROOT/bin/fm-watch.sh"
TMP_ROOT=$(fm_test_tmproot fm-task-inbox)
# The doorbell line canonicalizes its paths, so keep the fixture root
# canonical too (a trailing-slash TMPDIR otherwise yields a double slash).
TMP_ROOT=$(cd "$TMP_ROOT" && pwd)

# Run one library function against a state dir through a subshell that sources
# the production library, so the tests exercise the executable surface rather
# than re-implementing any format knowledge here.
inbox_lib() {  # <state> <function> [args...]
  local state=$1
  shift
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fn=$2
    shift 2
    "$fn" "$@"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$@"
}

# A fake tmux for the watcher cases: capture-pane replays FM_FAKE_TMUX_CAPTURE,
# display-message yields a numeric cursor row, and every literal send-keys is
# logged to FM_SEND_LOG so a doorbell ring is observable. With
# FM_FAKE_TMUX_AGENT set, the inventory lists window fm-t1 and its
# #{pane_current_command} answers with that value, so `zsh` makes
# fm_backend_tmux_agent_state read the pane as a dead bare shell.
make_watch_stubs() {  # <dir> -> echoes fakebin dir
  local dir=$1 fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-}" in
  send-keys)
    if [ "${FM_FAKE_TMUX_SEND_FAIL:-0}" = 1 ]; then
      printf 'send failed\n' >> "${FM_SEND_LOG:-/dev/null}"
      exit 1
    fi
    shift
    literal=0
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) shift 2 ;;
        -l) literal=1; shift ;;
        *) break ;;
      esac
    done
    if [ "$literal" = 1 ]; then
      printf '%s\n' "${1:-}" >> "${FM_SEND_LOG:-/dev/null}"
      if [ -n "${FM_ACK_RECORD:-}" ] && [ -f "$FM_ACK_RECORD" ]; then
        mv "$FM_ACK_RECORD" "${FM_ACK_RECORD%/*}/handled/"
      fi
      # A concurrent fire-and-forget send marking its newer record mid-ring.
      if [ -n "${FM_RING_MARKS_RETRY:-}" ]; then
        printf '%s\n' "${FM_RING_MARKS_RETRY##*/}" > "${FM_RING_MARKS_RETRY%/*}/.retry-ring"
      fi
    fi
    exit 0 ;;
  display-message)
    for a in "$@"; do
      case "$a" in
        *cursor_y*) printf '1\n'; exit 0 ;;
        *pane_current_command*) [ -z "${FM_FAKE_TMUX_AGENT:-}" ] || { printf '%s\n' "$FM_FAKE_TMUX_AGENT"; exit 0; } ;;
        *pane_tty*) [ -z "${FM_FAKE_TMUX_AGENT:-}" ] || { printf '\n'; exit 0; } ;;
      esac
    done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane)
    if [ -n "${FM_FAKE_TMUX_CAPTURE:-}" ] && [ -f "$FM_FAKE_TMUX_CAPTURE" ]; then
      cat "$FM_FAKE_TMUX_CAPTURE"
    else
      printf '╭────╮\n│    │\n╰────╯\n'
    fi
    exit 0 ;;
  list-windows) [ "${FM_FAKE_TMUX_MISSING:-0}" = 1 ] || printf 'fm-t1\n'; exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"
  make_fake_crew_state "$fb" >/dev/null
  printf '%s\n' "$fb"
}

watch_bg() {  # <state> <fakebin> <out> [extra env assignments...]
  local state=$1 fakebin=$2 out=$3
  shift 3
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" \
    FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh" \
    FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)' \
    FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
    FM_TASK_INBOX_GRACE_SECS=1 \
    env "$@" "$WATCH" > "$out" 2>/dev/null &
}

wait_watcher_gone() {  # <pid> [limit-ticks]
  local pid=$1 limit=${2:-120} i=0
  while [ "$i" -lt "$limit" ]; do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

age_path() {  # <path>  (set mtime well past any grace under test)
  touch -t 202001010000 "$1"
}

# fm_task_inbox_settled: only an escalation of the oldest unread record that
# is not composer-blocked is settled; a ladder grace, an escalation of another
# record, and a composer-blocked escalation are not.
test_settled_only_for_an_escalated_oldest_record() {
  local state="$TMP_ROOT/settled/state" rec
  mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "first") || fail "could not write the fixture record"
  ! inbox_lib "$state" fm_task_inbox_settled "$state" t1 || fail "an unescalated record inside its grace is not settled"
  inbox_lib "$state" fm_task_inbox_record_escalated "$state" t1 "$rec" || fail "could not record the escalation"
  inbox_lib "$state" fm_task_inbox_settled "$state" t1 || fail "an escalated oldest record should be settled"
  [ "$(inbox_lib "$state" fm_task_inbox_due_action "$state" t1)" = quiet ] \
    || fail "a settled inbox should be one fm_task_inbox_due_action leaves quiet"
  printf '%s\tescalated\t0\tcomposer-blocked\n' "${rec##*/}" > "$state/t1.inbox/.ring-state"
  ! inbox_lib "$state" fm_task_inbox_settled "$state" t1 || fail "a composer-blocked escalation awaits a recovery ring, so it is not settled"
  rm -f "$state/t1.inbox/.ring-state"
  mv "$rec" "$state/t1.inbox/handled/"
  inbox_lib "$state" fm_task_inbox_write "$state" t1 "second" >/dev/null || fail "could not write the second record"
  ! inbox_lib "$state" fm_task_inbox_settled "$state" t1 || fail "an escalation naming a handled record does not settle the new oldest one"
  pass "inbox: settled only while the oldest unread record is already escalated and not composer-blocked"
}

test_write_is_durable_and_exact() {
  local state rec rec2 doorbell doorbell2 doorbell3 expected actual expected2 actual2 last_byte text
  state="$TMP_ROOT/write/state"; mkdir -p "$state"
  text=$'line one\nline two with  spaces\n/slash body\n\n'
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "$text") \
    || fail "inbox write failed"
  [ -f "$rec" ] || fail "inbox write printed a path that does not exist: $rec"
  case "$rec" in
    "$state/t1.inbox/001.msg") : ;;
    *) fail "first record should be 001.msg under the task inbox, got $rec" ;;
  esac
  expected="$state/expected.body"
  actual="$state/actual.body"
  printf '%s' "$text" > "$expected"
  inbox_lib "$state" fm_task_inbox_body "$rec" > "$actual" \
    || fail "record body could not be read"
  cmp -s "$expected" "$actual" \
    || fail "record body did not preserve trailing and blank-line bytes"
  rec2=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "no trailing newline") \
    || fail "second inbox write failed"
  last_byte=$(LC_ALL=C tail -c 1 "$rec2" | od -An -t x1 | tr -d '[:space:]')
  [ "$last_byte" = 0a ] \
    || fail "a newly written record must end with a newline, got final byte $last_byte"
  expected2="$state/expected-no-newline.body"
  actual2="$state/actual-no-newline.body"
  printf '%s' "no trailing newline" > "$expected2"
  inbox_lib "$state" fm_task_inbox_body "$rec2" > "$actual2" \
    || fail "second record body could not be read"
  cmp -s "$expected2" "$actual2" \
    || fail "record body added a trailing newline"
  printf 'schema=fm-task-inbox.v1\nat=2020-01-01T00:00:00Z\n--\nlegacy record without terminator' \
    > "$state/legacy.msg"
  expected="$state/expected-legacy.body"
  actual="$state/actual-legacy.body"
  printf '%s' 'legacy record without terminator' > "$expected"
  inbox_lib "$state" fm_task_inbox_body "$state/legacy.msg" > "$actual" \
    || fail "a legacy record without a final newline could not be read"
  cmp -s "$expected" "$actual" \
    || fail "legacy record body was not preserved byte-exact"
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  doorbell2=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec2")
  [ "$doorbell" = "$doorbell2" ] \
    || fail "every record in one inbox should ring the same drain-all doorbell"
  assert_contains "$doorbell" "bash \"\$FM_HOME/bin/fm-inbox.sh\" list --task-inbox \"\$FM_TASK_INBOX\"" \
    "doorbell should name the empty-safe steering inbox command"
  local listing listed
  listing=${doorbell#*list with }
  listing=${listing% in your *}
  listed=$(FM_HOME="$ROOT" FM_TASK_INBOX="$state/t1.inbox" bash -c "$listing") \
    || fail "the doorbell's listing command should run"
  [ "$listed" = "$(printf '%s\n' "$rec" "$rec2")" ] \
    || fail "the doorbell's command did not list pending records in numeric order"
  assert_contains "$doorbell" "'t1.inbox' steering inbox" "doorbell should quote and name the inbox"
  assert_contains "$doorbell" "numeric order" "doorbell should require ordered processing"
  assert_contains "$doorbell" "handled/" "doorbell should name the handled dir"
  assert_contains "$doorbell" "Firstmate instruction waiting" "doorbell should be self-describing"
  case "$doorbell" in
    *$'\n'*) fail "the doorbell must be a single line" ;;
  esac
  mkdir -p "$state/t1.inbox/handled"
  mv -f "$rec2" "$state/t1.inbox/handled/${rec2##*/}"
  doorbell3=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$state/t1.inbox/handled/${rec2##*/}")
  [ "$doorbell3" = "$doorbell" ] \
    || fail "a record already acknowledged into handled/ must still ring its own inbox, got: $doorbell3"
  mv "$rec" "$state/t1.inbox/handled/"
  listed=$(FM_HOME="$ROOT" FM_TASK_INBOX="$state/t1.inbox" bash -c "$listing") \
    || fail "the doorbell's listing must succeed after every record is handled"
  [ -z "$listed" ] || fail "an empty inbox listed records: $listed"
  pass "inbox: a steer round-trips byte-exact with a self-describing, empty-safe doorbell"
}

# The doorbell may land in a pane whose agent has exited, where it is a shell
# command line. Execute the real line in real shells and assert it is inert:
# exit 0, no output, and nothing in the inbox touched.
test_doorbell_is_a_shell_noop() {
  local state task rec doorbell sh out before after marker
  state="$TMP_ROOT/noop/state"
  task="x; touch marker; #'s space"
  marker="$state/marker"
  mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" "$task" "please continue")
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  case "$doorbell" in
    ': '*) ;;
    *) fail "the doorbell must start with the shell no-op prefix, got: $doorbell" ;;
  esac
  assert_contains "$doorbell" "'\\''s space.inbox'" \
    "the doorbell should escape an embedded single quote in its quoted inbox name"
  before=$(ls -R "$state/$task.inbox")
  for sh in sh bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    out=$(cd "$state" && FM_TASK_INBOX="$state/$task.inbox" "$sh" -c "$doorbell" 2>&1) \
      || fail "$sh executed the hostile-path doorbell with a non-zero status: $out"
    [ -z "$out" ] || fail "$sh produced output while executing the hostile-path doorbell: $out"
    [ ! -e "$marker" ] || fail "$sh executed shell syntax embedded in the inbox name"
  done
  # An interactive-style zsh with the line fed on stdin, the closest portable
  # stand-in for a dead pane's login shell reading typed keystrokes.
  if command -v zsh >/dev/null 2>&1; then
    out=$(cd "$state" && printf '%s\n' "$doorbell" | FM_TASK_INBOX="$state/$task.inbox" zsh -s 2>&1) \
      || fail "zsh reading the hostile-path doorbell from stdin failed: $out"
    [ -z "$out" ] || fail "zsh printed while reading the hostile-path doorbell: $out"
    [ ! -e "$marker" ] || fail "zsh executed shell syntax from the stdin doorbell"
  fi
  after=$(ls -R "$state/$task.inbox")
  [ "$before" = "$after" ] || fail "executing the doorbell changed the inbox:"$'\n'"$after"
  [ -f "$rec" ] || fail "executing the doorbell removed the unhandled record"
  pass "inbox: a hostile-name doorbell executes as a no-op in bare shells"
}

test_doorbell_rejects_terminal_controls() {
  local dir state task rec doorbell control label log marker rc
  dir="$TMP_ROOT/control-path"
  state="$dir/state"
  marker="$dir/marker"
  mkdir -p "$state"
  make_watch_stubs "$dir" >/dev/null
  for label in etx esc; do
    case "$label" in
      etx) control=$'\003' ;;
      esc) control=$'\033' ;;
    esac
    task="${control}touch marker; # $label"
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" "$task" "please continue")
    doorbell=
    rc=0
    doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec") || rc=$?
    [ "$rc" -ne 0 ] || fail "a $label inbox name should make doorbell construction fail"
    [ -z "$doorbell" ] || fail "a rejected $label inbox name emitted doorbell bytes"
    log="$dir/$label.send.log"; : > "$log"
    rc=0
    PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" \
      inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1 || rc=$?
    [ "$rc" = 2 ] || fail "a rejected $label inbox name should return send-failed status 2, got $rc"
    [ ! -s "$log" ] || fail "a $label inbox name reached send-keys:"$'\n'"$(cat "$log")"
    [ ! -e "$marker" ] || fail "a $label inbox name executed its crafted command"
    [ -f "$rec" ] || fail "rejecting a $label inbox name removed the durable record"
  done
  pass "inbox: terminal-control inbox names are rejected without typing"
}

# fm_task_inbox_ring against a backend whose agent classifies dead or missing:
# nothing is typed and the distinct return code lets callers route to recovery.
# An unreadable endpoint still rings, so a blind classifier never starves a
# live worker.
test_ring_skips_dead_agent() {
  local dir state rec log rc
  dir="$TMP_ROOT/ring-dead"
  state="$dir/state"
  mkdir -p "$state"
  make_watch_stubs "$dir" >/dev/null
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  log="$dir/send.log"; : > "$log"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_TMUX_AGENT=zsh \
    inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 3 ] || fail "a dead agent should return 3 from the ring, got $rc"
  [ ! -s "$log" ] || fail "a dead pane was typed into:"$'\n'"$(cat "$log")"
  [ -f "$rec" ] || fail "skipping the ring must leave the durable record in place"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_TMUX_MISSING=1 \
    inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 3 ] || fail "a missing endpoint should return 3 from the ring, got $rc"
  [ ! -s "$log" ] || fail "a missing endpoint was typed into:"$'\n'"$(cat "$log")"
  [ -f "$rec" ] || fail "skipping a missing endpoint must leave the durable record in place"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_TMUX_AGENT=claude \
    inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 0 ] || fail "a live agent should still be rung, got $rc"
  grep -qF 'Firstmate instruction waiting' "$log" || fail "a live agent did not receive the doorbell"
  : > "$log"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" \
    inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 0 ] || fail "an endpoint the classifier cannot see should still be rung, got $rc"
  grep -qF 'Firstmate instruction waiting' "$log" || fail "an unclassifiable endpoint did not receive the doorbell"
  pass "inbox: the ring skips dead or missing endpoints and still rings live or unclassifiable endpoints"
}

# A fake tmux whose pane is a Claude-style composer that keeps its content in
# FM_FAKE_COMPOSER: literal input appends to it, capture renders it wrapped
# between rules, and Enter submits it (logged as SUBMIT) unless
# FM_FAKE_DROP_ENTERS still holds a count of Enters to swallow.
make_composer_stub() {  # <dir>
  mkdir -p "$1/fakebin"
  cat > "$1/fakebin/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-}" in
  send-keys)
    [ -z "${FM_FAKE_SCREEN:-}" ] || printf 'SENT: %s\n' "$*" >> "$FM_SEND_LOG"
    shift
    literal=0
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) shift 2 ;;
        -l) literal=1; shift ;;
        *) break ;;
      esac
    done
    if [ "$literal" = 1 ]; then
      printf '%s' "$1" >> "$FM_FAKE_COMPOSER"
    elif [ "${1:-}" = Enter ]; then
      drops=$(cat "$FM_FAKE_DROP_ENTERS" 2>/dev/null || echo 0)
      if [ "$drops" -gt 0 ]; then
        echo $((drops - 1)) > "$FM_FAKE_DROP_ENTERS"
      elif [ -s "$FM_FAKE_COMPOSER" ]; then
        printf 'SUBMIT: %s\n' "$(cat "$FM_FAKE_COMPOSER")" >> "$FM_SEND_LOG"
        : > "$FM_FAKE_COMPOSER"
      fi
    fi
    exit 0 ;;
  display-message)
    case "$*" in *cursor_y*) printf '2\n'; exit 0 ;; esac
    printf 'fakepane\n'; exit 0 ;;
  capture-pane)
    [ -z "${FM_FAKE_SCREEN:-}" ] || { cat "$FM_FAKE_SCREEN"; exit 0; }
    rule=$(printf '─%.0s' $(seq 64))
    printf '● done\n%s\n' "$rule"
    if [ -s "$FM_FAKE_COMPOSER" ]; then
      fold -w 60 "$FM_FAKE_COMPOSER" | awk 'NR == 1 { print "❯ " $0; next } { print "  " $0 }'
    else
      printf '❯ \n'
    fi
    printf '%s\n  ? for shortcuts\n' "$rule"
    exit 0 ;;
  list-windows) printf 'fm-t1\n'; exit 0 ;;
esac
exit 0
SH
  chmod +x "$1/fakebin/tmux"
}

# The stuck-doorbell deadlock: a doorbell whose Enter never landed sits in the
# composer, and a ring that skipped every pending composer blocked all later
# rings. Our own exact doorbell is submitted instead; any other pending text
# still skips untouched; and a lost Enter after typing gets one retry.
test_ring_submits_its_own_stuck_doorbell() {
  local dir state rec doorbell log composer drops rc other
  dir="$TMP_ROOT/ring-stuck"
  state="$dir/state"
  mkdir -p "$state"
  make_composer_stub "$dir"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  log="$dir/send.log"; composer="$dir/composer"; drops="$dir/drops"
  ring() {
    PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_COMPOSER="$composer" \
      FM_FAKE_DROP_ENTERS="$drops" FM_CONFIG_OVERRIDE="$dir/no-config" \
      inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1
  }

  : > "$log"; printf '%s' "$doorbell" > "$composer"
  rc=0; ring || rc=$?
  [ "$rc" = 0 ] || fail "a composer holding our own stuck doorbell should be submitted, got rc $rc"
  [ "$(cat "$log")" = "SUBMIT: $doorbell" ] \
    || fail "the stuck doorbell should be submitted exactly once, not retyped:"$'\n'"$(cat "$log")"
  [ ! -s "$composer" ] || fail "the stuck doorbell was left in the composer"

  : > "$log"; printf '%s' "$doorbell" > "$composer"; echo 1 > "$drops"
  rc=0; ring || rc=$?
  [ "$rc" = 0 ] || fail "a stuck doorbell whose first Enter is lost should still report rung, got rc $rc"
  [ "$(cat "$log")" = "SUBMIT: $doorbell" ] \
    || fail "the retry Enter should submit the stuck doorbell once, not retype it:"$'\n'"$(cat "$log")"
  [ ! -s "$composer" ] || fail "a lost Enter left the stuck doorbell unsubmitted"

  for other in 'a half-typed draft' "$doorbell and a draft"; do
    : > "$log"; printf '%s' "$other" > "$composer"
    rc=0; ring || rc=$?
    [ "$rc" = 1 ] || fail "other pending text should skip the ring, got rc $rc for: $other"
    [ ! -s "$log" ] || fail "other pending text was submitted:"$'\n'"$(cat "$log")"
    [ "$(cat "$composer")" = "$other" ] || fail "other pending text was changed: $(cat "$composer")"
  done

  : > "$log"; : > "$composer"; echo 1 > "$drops"
  rc=0; ring || rc=$?
  [ "$rc" = 0 ] || fail "a ring whose first Enter is lost should still report rung, got rc $rc"
  [ "$(cat "$log")" = "SUBMIT: $doorbell" ] \
    || fail "the retry Enter should submit the doorbell once:"$'\n'"$(cat "$log")"
  [ ! -s "$composer" ] || fail "a lost Enter left the doorbell unsubmitted"
  pass "inbox: the ring submits its own stuck doorbell, skips other pending text, and retries a lost Enter once on both paths"
}

# Stuck input that is automation's own but not this exact doorbell (another
# inbox's doorbell, stacked copies after lost Enters, or anything at all in a
# home declaring config/unattended-input) is submitted first, then this
# doorbell rings; without that declaration a non-doorbell line is never touched.
test_ring_clears_stuck_automation_input_then_rings() {
  local dir state rec doorbell other_doorbell log composer cfg rc stuck
  dir="$TMP_ROOT/ring-automation"
  state="$dir/state"; cfg="$dir/config"
  mkdir -p "$state" "$cfg"
  make_composer_stub "$dir"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  other_doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line \
    "$(inbox_lib "$state" fm_task_inbox_write "$state" t2 "other")")
  log="$dir/send.log"; composer="$dir/composer"
  ring() {
    PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_COMPOSER="$composer" \
      FM_FAKE_DROP_ENTERS="$dir/drops" FM_CONFIG_OVERRIDE="$cfg" \
      inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1
  }

  for stuck in "$other_doorbell" "$doorbell$doorbell"; do
    : > "$log"; printf '%s' "$stuck" > "$composer"
    rc=0; ring || rc=$?
    [ "$rc" = 0 ] || fail "stuck doorbell text should be submitted and then rung, got rc $rc for: $stuck"
    [ "$(cat "$log")" = "SUBMIT: $stuck"$'\n'"SUBMIT: $doorbell" ] \
      || fail "stuck doorbell text should be submitted, then this doorbell rung:"$'\n'"$(cat "$log")"
  done

  : > "$log"; printf '/clear' > "$composer"
  rc=0; ring || rc=$?
  [ "$rc" = 1 ] || fail "a non-doorbell line outside an unattended home must skip, got rc $rc"
  [ ! -s "$log" ] && [ "$(cat "$composer")" = /clear ] \
    || fail "a non-doorbell line outside an unattended home was touched:"$'\n'"$(cat "$log")"

  : > "$cfg/unattended-input"
  rc=0; ring || rc=$?
  [ "$rc" = 0 ] || fail "any stuck line in an unattended-input home should be submitted then rung, got rc $rc"
  [ "$(cat "$log")" = "SUBMIT: /clear"$'\n'"SUBMIT: $doorbell" ] \
    || fail "the unattended home should submit the stuck line, then ring:"$'\n'"$(cat "$log")"
  pass "inbox: stuck automation input is submitted before ringing; only an unattended-input home treats any line as automation's"
}

# The stop step may clear an interrupted Claude's restored operational-input
# doorbell, alone or behind its skill invocation, but only when the record it
# names exists; any added text, a bare slash command, or a draft whose first
# word only squashes into a skill name is someone's and stays. The ring still
# treats only steering doorbells as automation's own.
test_held_doorbells_recognise_only_firstmate_operational_lines() {
  local state op steer held spaced
  state="$TMP_ROOT/held-operational/state"
  mkdir -p "$state"
  op=$(printf 'x' | FM_STATE_OVERRIDE="$state" bash "$ROOT/bin/fm-operational-input.sh" record watcher) \
    || fail "the operational doorbell could not be written"
  steer=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$state/t1.inbox/001.msg")
  for held in "$op" "/implement"$'\n'"$op" "/implement $op" "$steer"$'\n'"$op" "$op$op"; do
    inbox_lib "$state" fm_task_inbox_held_doorbells_only "$held" operational \
      || fail "firstmate's own lines should be clearable: $held"
  done
  for held in "$op/exit" "$op and also fix the docs" "/exit" "/implement" "/fix the bug $op" \
    "${op/.msg/-gone.msg}"; do
    if inbox_lib "$state" fm_task_inbox_held_doorbells_only "$held" operational; then
      fail "text beyond firstmate's own doorbells must never be clearable: $held"
    fi
  done
  # Squashing drops a space in this home's own inbox path; the clear restores it.
  spaced="$TMP_ROOT/held operational/state"
  mkdir -p "$spaced"
  op=$(printf 'x' | FM_STATE_OVERRIDE="$spaced" bash "$ROOT/bin/fm-operational-input.sh" record watcher) \
    || fail "the spaced operational doorbell could not be written"
  inbox_lib "$spaced" fm_task_inbox_held_doorbells_only "$op" operational \
    || fail "a doorbell naming this home's own record under a spaced path should be clearable"
  if inbox_lib "$state" fm_task_inbox_held_doorbells_only "$op" operational; then
    fail "a spaced path outside this home's own inbox must not be clearable"
  fi
  if inbox_lib "$state" fm_task_inbox_held_by_automation "$op"; then
    fail "the ring must not treat an operational doorbell as a stuck steering doorbell"
  fi
  pass "inbox: only firstmate's own operational and steering doorbell lines are clearable"
}

# A modal picker is not input-box text: even in an unattended-input home the
# ring must not press Enter on Claude's background-task exit picker, whose
# selected row would exit the agent and stop its background work.
test_ring_never_confirms_exit_picker_in_unattended_home() {
  local dir state rec log cfg screen rc
  dir="$TMP_ROOT/ring-exit-picker"
  state="$dir/state"; cfg="$dir/config"
  mkdir -p "$state" "$cfg"
  make_composer_stub "$dir"
  : > "$cfg/unattended-input"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  log="$dir/send.log"; : > "$log"
  screen="$dir/screen"
  printf '%s\n' \
    'Background work is running' \
    '❯ 1. Exit and stop tasks' \
    'The following will stop when you exit:' \
    'shell · sleep 300' \
    '  2. Move to background and exit' \
    '  3. Stay' \
    'Enter to confirm · Esc to cancel' > "$screen"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_COMPOSER="$dir/composer" \
    FM_FAKE_SCREEN="$screen" FM_CONFIG_OVERRIDE="$cfg" \
    inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 1 ] || fail "the exit picker should skip the ring, got rc $rc"
  [ ! -s "$log" ] || fail "the ring sent keys to the exit picker:"$'\n'"$(cat "$log")"
  pass "inbox: an unattended-input home never presses Enter on the exit picker"
}

test_ring_never_confirms_trust_picker_in_unattended_home() {
  local dir state rec log cfg screen rc
  dir="$TMP_ROOT/ring-trust-picker"
  state="$dir/state"; cfg="$dir/config"
  mkdir -p "$state" "$cfg"
  make_composer_stub "$dir"
  : > "$cfg/unattended-input"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  log="$dir/send.log"; : > "$log"
  screen="$dir/screen"
  printf '%s\n' \
    ' Security guide' \
    ' ❯ No, exit' \
    '   Yes, I trust this folder' \
    ' Enter to confirm · Esc to cancel' \
    '' > "$screen"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_COMPOSER="$dir/composer" \
    FM_FAKE_SCREEN="$screen" FM_CONFIG_OVERRIDE="$cfg" \
    inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 1 ] || fail "the trust picker should skip the ring, got rc $rc"
  [ ! -s "$log" ] || fail "the ring sent keys to the trust picker:"$'\n'"$(cat "$log")"
  pass "inbox: an unattended-input home never presses Enter on the folder-trust picker"
}

test_ring_never_confirms_model_picker_in_unattended_home() {
  local dir state rec log cfg screen rc
  dir="$TMP_ROOT/ring-model-picker"
  state="$dir/state"; cfg="$dir/config"
  mkdir -p "$state" "$cfg"
  make_composer_stub "$dir"
  : > "$cfg/unattended-input"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  log="$dir/send.log"; : > "$log"
  screen="$dir/screen"
  # Claude's /model picker footer differs from the confirm footer; Enter here
  # would change the default model for new sessions.
  printf '%s\n' \
    ' Select model' \
    ' ❯ 1. Default (recommended)' \
    '   2. Opus' \
    ' Enter to set as default · s to use this session only · Esc to cancel' \
    '' > "$screen"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_COMPOSER="$dir/composer" \
    FM_FAKE_SCREEN="$screen" FM_CONFIG_OVERRIDE="$cfg" \
    inbox_lib "$state" fm_task_inbox_ring tmux sess:fm-t1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 1 ] || fail "the /model picker should skip the ring, got rc $rc"
  [ ! -s "$log" ] || fail "the ring sent keys to the /model picker:"$'\n'"$(cat "$log")"
  pass "inbox: an unattended-input home never presses Enter on the /model picker"
}

test_idempotent_write_dedups_exact_body() {
  local state r1 r2 r3 r4 count text
  state="$TMP_ROOT/idem/state"; mkdir -p "$state"
  text=$'re-runnable steer\nsecond line'
  r1=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "idempotent write failed"
  [ "$r1" = "$state/t1.inbox/001.msg" ] || fail "first idempotent write should create 001.msg, got $r1"
  # Re-running the same enqueue (the safe recovery after an ambiguous remote
  # transport failure) lands on the SAME record, never a duplicate.
  r2=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "idempotent re-run failed"
  [ "$r2" = "$r1" ] || fail "an identical re-run should return the existing record, got $r2"
  count=$(find "$state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 1 ] || fail "an identical re-run must not enqueue a duplicate, found $count records"
  # A different body - two logical requests differ at least by their embedded
  # correlation token - still enqueues normally.
  r3=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 $'re-runnable steer\nsecond line changed') \
    || fail "idempotent write of a different body failed"
  [ "$r3" = "$state/t1.inbox/002.msg" ] || fail "a different body should enqueue a new record, got $r3"
  # A body the worker already acknowledged still dedups: the re-run reports
  # the handled record rather than re-delivering an instruction that was
  # already acted on.
  mv "$r1" "$state/t1.inbox/handled/"
  r4=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "idempotent re-run after the ack failed"
  [ "$r4" = "$state/t1.inbox/handled/001.msg" ] \
    || fail "a re-run of an acknowledged steer should land on the handled record, got $r4"
  count=$(find "$state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 1 ] || fail "a re-run of an acknowledged steer must not re-enqueue it, found $count unhandled records"
  pass "inbox: the idempotent enqueue dedups an exact re-run onto the same record, handled or not"
}

# Count expensive operations through the real public enqueue path, including
# subprocesses, rather than asserting how the prefilter is implemented.
counted_idempotent_write() {  # <state> <text> <delivery-mode> <log>
  FM_STATE_OVERRIDE="$1" bash -c '
    . "$1"
    for fn in fm_task_inbox_body fm_task_inbox_is_fire_and_forget; do
      eval "$(declare -f "$fn" | sed "1s/$fn/_original_$fn/")"
    done
    fm_task_inbox_body() {
      printf "body\n" >> "$operation_log"
      _original_fm_task_inbox_body "$@"
    }
    fm_task_inbox_is_fire_and_forget() {
      printf "mode\n" >> "$operation_log"
      _original_fm_task_inbox_is_fire_and_forget "$@"
    }
    cmp() {
      printf "cmp\n" >> "$operation_log"
      command cmp "$@"
    }
    operation_log=$5
    fm_task_inbox_write_idempotent "$2" t1 "$3" "$4"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$@"
}

test_idempotent_write_prefilters_history() {
  local state dir i dest mode location text rec result log kind count before after
  state="$TMP_ROOT/idem-scale/state"
  dir="$state/t1.inbox"
  mkdir -p "$dir/handled"
  # Most records have unrelated first lines, in both pending and handled history.
  for ((i=1; i<=1000; i++)); do
    dest="$dir"
    [ "$i" -le 500 ] || dest="$dir/handled"
    printf 'schema=fm-task-inbox.v1\nat=2020-01-01T00:00:00Z\n--\nunrelated %s\n' "$i" > "$dest/$i.msg"
  done
  text=$'-literal [.*] needle\nsecond line\n\n'
  for mode in '' fire-and-forget; do
    for location in pending handled; do
      rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "$text" "$mode")
      if [ "$location" = handled ]; then
        mv "$rec" "$dir/handled/"
        rec="$dir/handled/${rec##*/}"
      fi
      before=$(find "$dir" -name '*.msg' -exec cksum {} + | LC_ALL=C sort)
      log="$state/operations"
      : > "$log"
      result=$(counted_idempotent_write "$state" "$text" "$mode" "$log") \
        || fail "large-history retry failed ($mode/$location)"
      [ "$result" = "$rec" ] || fail "large-history retry returned $result instead of $rec"
      for kind in mode body cmp; do
        count=$(grep -cFx "$kind" "$log" || true)
        [ "$count" -le 4 ] || fail "unrelated history caused $count $kind operations"
      done
      after=$(find "$dir" -name '*.msg' -exec cksum {} + | LC_ALL=C sort)
      [ "$before" = "$after" ] || fail "retry changed or pruned durable history"
      # Keep each exact target unique while exercising both locations and modes.
      text="${text}next"$'\n'
    done
  done
  pass "inbox: unrelated pending and handled history avoids per-record parsing and comparison"
}

test_idempotent_write_prefilter_preserves_exact_bodies() {
  local state mode text rec result previous count
  state="$TMP_ROOT/idem-prefilter-bodies/state"
  mkdir -p "$state/t1.inbox/handled"
  # Legacy records include an empty body and an unterminated final line.
  printf 'schema=fm-task-inbox.v1\nat=2020-01-01T00:00:00Z\n--\n' > "$state/t1.inbox/handled/001.msg"
  printf 'schema=fm-task-inbox.v1\nat=2020-01-01T00:00:00Z\n--\nlegacy\nunterminated' > "$state/t1.inbox/002.msg"
  result=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 '')
  [ "$result" = "$state/t1.inbox/handled/001.msg" ] || fail "empty legacy retry did not dedup"
  result=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 $'legacy\nunterminated')
  [ "$result" = "$state/t1.inbox/002.msg" ] || fail "unterminated legacy retry did not dedup"
  for text in '' $'\n' $'\nleading blank' 'same first line' $'same first line\ndifferent body' $'same first line\ndifferent body\n\n' '--' 'schema=fm-task-inbox.v1'; do
    previous=''
    for mode in '' fire-and-forget; do
      rec=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text" "$mode") \
        || fail "exact-body fixture write failed"
      [ "$rec" != "$previous" ] || fail "different delivery modes collapsed"
      result=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text" "$mode")
      [ "$result" = "$rec" ] || fail "exact-body pending retry did not dedup"
      case "$rec" in
        */handled/*) ;;
        *) mv "$rec" "$state/t1.inbox/handled/" ;;
      esac
      previous="$state/t1.inbox/handled/${rec##*/}"
      result=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text" "$mode")
      [ "$result" = "$state/t1.inbox/handled/${rec##*/}" ] || fail "exact-body handled retry did not dedup"
    done
  done
  count=$(find "$state/t1.inbox" -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 17 ] || fail "distinct bodies or modes collapsed: found $count records"
  pass "inbox: prefilter preserves multiline, blank, legacy and delivery-mode exact matching"
}

test_idempotent_write_prefilter_error_preserves_retry() {
  local state rec handled result
  # 1. Pending digest prefilter failure with writable .delivery-index:
  #    safely marks unread pending record untracked before fallback scan,
  #    dedups without duplicating, and fails closed on worker-read detection.
  state="$TMP_ROOT/idem-prefilter-error-digest/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 'retry after digest error')
  result=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_task_inbox_body_sha256() { return 1; }
    fm_task_inbox_write_idempotent "$2" t1 "retry after digest error"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state") \
    || fail "digest prefilter error prevented a safe retry"
  [ "$result" = "$rec" ] || fail "digest prefilter error duplicated the request: $result"
  ! inbox_lib "$state" fm_task_inbox_record_was_read "$rec" >/dev/null \
    || fail "fallback scan after digest prefilter error falsely marked unread record read"

  # 2. Pending digest prefilter failure with read-only .delivery-index:
  #    refuses safely without opening or duplicating the unread tracked record.
  state="$TMP_ROOT/idem-prefilter-error-ro/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 'retry ro index')
  chmod 0444 "$state/t1.inbox/.delivery-index"
  if FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_task_inbox_body_sha256() { return 1; }
    fm_task_inbox_write_idempotent "$2" t1 "retry ro index"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state" >/dev/null 2>&1; then
    chmod 0644 "$state/t1.inbox/.delivery-index"
    fail "digest fallback proceeded despite read-only .delivery-index"
  fi
  chmod 0644 "$state/t1.inbox/.delivery-index"
  [ "$(find "$state/t1.inbox" -name '*.msg' | wc -l | tr -d ' ')" = 1 ] \
    || fail "refused digest fallback duplicated the record"
  ! inbox_lib "$state" fm_task_inbox_record_was_read "$rec" >/dev/null \
    || fail "refused digest fallback opened the unread tracked record"

  # 3. Handled-dir grep prefilter error (exit 2) falls back without duplicating.
  state="$TMP_ROOT/idem-prefilter-error-handled/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 'retry after handled grep error')
  mv "$rec" "$state/t1.inbox/handled/"
  handled="$state/t1.inbox/handled/${rec##*/}"
  result=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    grep() {
      case "$1" in
        -lFx) return 2 ;;
        *) command grep "$@" ;;
      esac
    }
    fm_task_inbox_write_idempotent "$2" t1 "retry after handled grep error"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state") \
    || fail "handled grep prefilter error prevented a safe retry"
  [ "$result" = "$handled" ] || fail "handled grep prefilter error duplicated the request: $result"

  # 4. Unindexed legacy pending record + grep prefilter error (exit 2) falls back safely.
  state="$TMP_ROOT/idem-prefilter-error-legacy/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 'retry after legacy grep error')
  rm -f "$state/t1.inbox/.delivery-index"
  result=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    grep() {
      case "$1" in
        -lFx) return 2 ;;
        *) command grep "$@" ;;
      esac
    }
    fm_task_inbox_write_idempotent "$2" t1 "retry after legacy grep error"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state") \
    || fail "legacy grep prefilter error prevented a safe retry"
  [ "$result" = "$rec" ] || fail "legacy grep prefilter error duplicated the request: $result"
  pass "inbox: digest and grep prefilter errors fall back or refuse safely without duplicating an exact retry"
}

test_idempotent_write_follows_ack_before_prefilter_open() {
  local state dir mode rec handled result text log before after count
  text=$'acknowledge before prefilter resolves pending\nexact body\n\n'
  for mode in '' fire-and-forget; do
    # A. Indexed pending prefilter: worker acknowledges right before the pending
    #    glob/join runs -> pending scan precedes handled/ grep and finds handled/.
    state="$TMP_ROOT/idem-ack-before-index-${mode:-ordinary}/state"
    dir="$state/t1.inbox"
    mkdir -p "$dir/handled"
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "$text" "$mode") \
      || fail "indexed prefilter race fixture write failed"
    handled="$dir/handled/${rec##*/}"
    inbox_lib "$state" fm_task_inbox_write "$state" t1 'unrelated pending' >/dev/null
    result=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 'unrelated handled')
    mv "$result" "$dir/handled/"
    before=$(find "$dir" -name '*.msg' -exec cksum {} + | awk '{print $1, $2}' | LC_ALL=C sort)
    log="$state/prefilter-order"
    result=$(FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"
      pending=$4
      handled="$pending"
      handled="${pending%/*}/handled/${pending##*/}"
      log=$6
      eval "$(declare -f fm_task_inbox_body_sha256 | sed "1s/fm_task_inbox_body_sha256/_orig_sha256/")"
      eval "$(declare -f fm_task_inbox_index_join_pending | sed "1s/fm_task_inbox_index_join_pending/_orig_join/")"
      fm_task_inbox_body_sha256() {
        # Acknowledge right before pending glob/index scan so the pending
        # prefilter misses the moved file and handled/ grep must find it.
        [ -f "$pending" ] && [ ! -e "$handled" ] || return 99
        mv "$pending" "$handled" || return 99
        printf "ack-before-pending-glob\n" >> "$log"
        _orig_sha256 "$@"
      }
      fm_task_inbox_index_join_pending() {
        printf "pending-index\n" >> "$log"
        _orig_join "$@"
      }
      grep() {
        [ "${1:-}" = -lFx ] || { command grep "$@"; return $?; }
        printf "handled-grep\n" >> "$log"
        command grep "$@"
      }
      fm_task_inbox_write_idempotent "$2" t1 "$3" "$5"
    ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state" "$text" "$rec" "$mode" "$log") \
      || fail "indexed retry failed during ack before pending prefilter ($mode)"
    [ "$(cat "$log")" = $'ack-before-pending-glob\npending-index\nhandled-grep' ] \
      || fail "indexed prefilter did not run pending index before handled grep ($mode): $(cat "$log")"
    [ "$result" = "$handled" ] || fail "indexed retry did not return acknowledged record ($mode): $result"
    inbox_lib "$state" fm_task_inbox_body "$handled" > "$state/body"
    printf '%s' "$text" > "$state/expected-body"
    cmp -s "$state/expected-body" "$state/body" || fail "indexed ack race changed exact body ($mode)"
    count=$(find "$dir" -name '*.msg' | wc -l | tr -d ' ')
    [ "$count" = 3 ] || fail "indexed ack race created or removed a record ($mode): $count"
    after=$(find "$dir" -name '*.msg' -exec cksum {} + | awk '{print $1, $2}' | LC_ALL=C sort)
    [ "$before" = "$after" ] || fail "indexed ack race changed durable record history ($mode)"

    # B. Unindexed legacy inbox: pending grep precedes handled grep across ack-before-open.
    state="$TMP_ROOT/idem-ack-before-grep-${mode:-ordinary}/state"
    dir="$state/t1.inbox"
    mkdir -p "$dir/handled"
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "$text" "$mode") \
      || fail "legacy prefilter race fixture write failed"
    handled="$dir/handled/${rec##*/}"
    inbox_lib "$state" fm_task_inbox_write "$state" t1 'unrelated pending' >/dev/null
    result=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 'unrelated handled')
    mv "$result" "$dir/handled/"
    rm -f "$dir/.delivery-index"
    before=$(find "$dir" -name '*.msg' -exec cksum {} + | awk '{print $1, $2}' | LC_ALL=C sort)
    log="$state/prefilter-order"
    result=$(FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"
      pending=$4
      inbox=${pending%/*}
      handled="$inbox/handled/${pending##*/}"
      log=$6
      grep() {
        [ "${1:-}" = -lFx ] || { command grep "$@"; return $?; }
        local arg location= saw_pending=0 rc=0
        for arg in "$@"; do
          case "${arg%/*}" in
            "$inbox") location=pending ;;
            "$inbox/handled") location=handled ;;
          esac
          [ "$arg" != "$pending" ] || saw_pending=1
        done
        printf "%s\n" "$location" >> "$log"
        if [ "$location" = pending ]; then
          [ "$saw_pending" = 1 ] && [ -f "$pending" ] && [ ! -e "$handled" ] || return 99
          mv "$pending" "$handled" || return 99
          printf "ack-before-open\n" >> "$log"
        fi
        command grep "$@" || rc=$?
        if [ "$location" = pending ] && [ "$rc" = 2 ] && [ ! -e "$pending" ] && [ -f "$handled" ]; then
          printf "pending-open-missed\n" >> "$log"
        fi
        return "$rc"
      }
      fm_task_inbox_write_idempotent "$2" t1 "$3" "$5"
    ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state" "$text" "$rec" "$mode" "$log") \
      || fail "legacy retry failed during ack before prefilter open ($mode)"
    [ "$(cat "$log")" = $'pending\nack-before-open\npending-open-missed\nhandled' ] \
      || fail "legacy prefilter did not scan pending before handled ($mode): $(cat "$log")"
    [ "$result" = "$handled" ] || fail "legacy retry did not return acknowledged record ($mode): $result"
    count=$(find "$dir" -name '*.msg' | wc -l | tr -d ' ')
    [ "$count" = 3 ] || fail "legacy ack race created or removed a record ($mode): $count"
    after=$(find "$dir" -name '*.msg' -exec cksum {} + | awk '{print $1, $2}' | LC_ALL=C sort)
    [ "$before" = "$after" ] || fail "legacy ack race changed durable record history ($mode)"
  done
  pass "inbox: pending prefilter (indexed digest and legacy grep) precedes handled and follows ack races in both modes"
}

test_idempotent_write_follows_concurrent_ack() {
  local state rec result count text
  text="acknowledge while dedup scans"
  # A. Indexed pending record moved to handled/ during the .delivery-index join.
  state="$TMP_ROOT/idem-ack-race-indexed/state"; mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "indexed race fixture write failed"
  result=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    eval "$(declare -f fm_task_inbox_index_join_pending | sed "1s/fm_task_inbox_index_join_pending/_orig_join/")"
    pending=$4
    fm_task_inbox_index_join_pending() {
      mv "$pending" "${pending%/*}/handled/" || return 1
      _orig_join "$@"
    }
    fm_task_inbox_write_idempotent "$2" t1 "$3"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state" "$text" "$rec") \
    || fail "indexed idempotent enqueue failed during concurrent ack"
  [ "$result" = "$state/t1.inbox/handled/${rec##*/}" ] \
    || fail "indexed dedup did not follow concurrently acknowledged record: $result"
  count=$(find "$state/t1.inbox" -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 1 ] || fail "indexed concurrent ack created a duplicate record"

  # B. Unindexed legacy pending record moved to handled/ during fm_task_inbox_body.
  state="$TMP_ROOT/idem-ack-race/state"; mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "race fixture write failed"
  rm -f "$state/t1.inbox/.delivery-index"
  result=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    eval "$(declare -f fm_task_inbox_body | sed "1s/fm_task_inbox_body/_original_fm_task_inbox_body/")"
    fm_task_inbox_body() {
      candidate=$1
      case "$candidate" in
        */handled/*) ;;
        *) mv "$candidate" "${candidate%/*}/handled/" || return 1
           candidate="${candidate%/*}/handled/${candidate##*/}" ;;
      esac
      _original_fm_task_inbox_body "$candidate"
    }
    fm_task_inbox_write_idempotent "$2" t1 "$3"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state" "$text") \
    || fail "legacy idempotent enqueue failed while acknowledgement moved its candidate"
  [ "$result" = "$state/t1.inbox/handled/${rec##*/}" ] \
    || fail "legacy dedup did not follow concurrently acknowledged record: $result"
  count=$(find "$state/t1.inbox" -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 1 ] || fail "legacy acknowledgement racing dedup created a duplicate record"
  pass "inbox: idempotent enqueue follows a record concurrently moved to handled (indexed and legacy)"
}

test_handled_mv_dedups_by_sequence() {
  local state r1 r2 oldest r3
  state="$TMP_ROOT/dedup/state"; mkdir -p "$state"
  r1=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "first")
  r2=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "second")
  [ "$r2" = "$state/t1.inbox/002.msg" ] || fail "second record should be 002.msg, got $r2"
  oldest=$(inbox_lib "$state" fm_task_inbox_oldest_unhandled "$state" t1)
  [ "$oldest" = "$r1" ] || fail "oldest unhandled should be 001, got $oldest"
  mv "$r1" "$state/t1.inbox/handled/"
  oldest=$(inbox_lib "$state" fm_task_inbox_oldest_unhandled "$state" t1)
  [ "$oldest" = "$r2" ] || fail "after the ack mv the oldest should advance to 002, got $oldest"
  # Re-acking the same message is a no-op: the record is already retired and
  # nothing re-lists it as unhandled.
  mv "$state/t1.inbox/001.msg" "$state/t1.inbox/handled/" 2>/dev/null \
    && fail "a second mv of an acked record should find nothing to move"
  mv "$r2" "$state/t1.inbox/handled/"
  if inbox_lib "$state" fm_task_inbox_oldest_unhandled "$state" t1 >/dev/null; then
    fail "a fully handled inbox should report no unhandled record"
  fi
  # An acknowledged sequence is never reissued, so a message is processed at
  # most once per worker lifetime even if every doorbell is duplicated.
  r3=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "third")
  [ "$r3" = "$state/t1.inbox/003.msg" ] || fail "a handled sequence was reissued: $r3"
  pass "inbox: the handled mv is the idempotent ack and sequences are never reissued"
}

test_concurrent_writers_never_clobber() {
  local state i pids=() count
  state="$TMP_ROOT/race/state"; mkdir -p "$state"
  for i in 1 2 3 4 5 6; do
    inbox_lib "$state" fm_task_inbox_write "$state" t1 "steer number $i" >/dev/null &
    pids+=($!)
  done
  for i in "${pids[@]}"; do
    wait "$i" || fail "a concurrent inbox write failed"
  done
  count=$(find "$state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 6 ] || fail "6 concurrent writes should yield 6 records, got $count:"$'\n'"$(ls "$state/t1.inbox")"
  for i in 1 2 3 4 5 6; do
    grep -rqF "steer number $i" "$state/t1.inbox" \
      || fail "steer number $i was lost in the concurrent write race"
  done
  pass "inbox: concurrent writers serialize on the sequence lock and lose nothing"
}

test_writer_retries_after_a_vanished_lock_collision() {
  local state fakebin marker rec real_ln
  state="$TMP_ROOT/vanished-lock-race/state"
  fakebin="$TMP_ROOT/vanished-lock-race/fakebin"
  marker="$TMP_ROOT/vanished-lock-race/first-ln-failed"
  mkdir -p "$state" "$fakebin"
  real_ln=$(command -v ln)
  cat > "$fakebin/ln" <<'SH'
#!/usr/bin/env bash
set -u
if [ ! -e "$FM_FAKE_LN_MARKER" ]; then
  : > "$FM_FAKE_LN_MARKER"
  exit 1
fi
exec "$FM_REAL_LN" "$@"
SH
  chmod +x "$fakebin/ln"

  rec=$(PATH="$fakebin:$PATH" FM_REAL_LN="$real_ln" FM_FAKE_LN_MARKER="$marker" \
    inbox_lib "$state" fm_task_inbox_write "$state" t1 "steer after collision") \
    || fail "a writer abandoned an acquisition whose competing lock had already vanished"
  [ -f "$rec" ] || fail "the retry after a vanished lock collision did not write its record"
  pass "inbox: a writer retries when a competing lock vanishes after its failed claim"
}

test_ladder_writes_ignore_vanished_inbox() {
  local state rec
  state="$TMP_ROOT/vanished/state"; mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "retired task")
  rm -rf "$state/t1.inbox"
  inbox_lib "$state" fm_task_inbox_record_ring "$state" t1 "$rec" \
    || fail "ring bookkeeping should ignore a concurrently removed inbox"
  inbox_lib "$state" fm_task_inbox_record_escalated "$state" t1 "$rec" \
    || fail "escalation bookkeeping should ignore a concurrently removed inbox"
  [ ! -e "$state/t1.inbox" ] || fail "bookkeeping recreated a retired task inbox"
  pass "inbox: ladder bookkeeping ignores a concurrently removed inbox"
}

test_fire_and_forget_records_never_enter_the_ladder() {
  local state fire tracked action
  state="$TMP_ROOT/fire-and-forget/state"; mkdir -p "$state"
  fire=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  action=$(FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=0 \
    inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a fire-and-forget record entered the re-ring ladder: $action"
  tracked=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "tracked steer")
  age_path "$tracked"
  action=$(FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=0 \
    inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "escalate $tracked 0" ] \
    || fail "a fire-and-forget record hid the later tracked steer: $action"
  [ -f "$fire" ] || fail "excluding fire-and-forget from escalation removed its durable record"
  pass "inbox: fire-and-forget records stay durable and outside the ladder"
}

test_fire_and_forget_retry_is_owed_once() {
  local state fire tracked action
  state="$TMP_ROOT/faf-retry/state"; mkdir -p "$state" "$TMP_ROOT/faf-retry/config"
  : > "$TMP_ROOT/faf-retry/config/wait-no-turns"
  export FM_CONFIG_OVERRIDE="$TMP_ROOT/faf-retry/config"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  action=$(FM_TASK_INBOX_GRACE_SECS=3600 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a retry inside grace should be quiet, got: $action"
  age_path "$state/t1.inbox/.retry-ring"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "retry $fire" ] || fail "an aged retry mark should be due its ring, got: $action"
  # An ordinary record's ladder rings the same inbox, so the retry waits behind it.
  tracked=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "tracked steer")
  age_path "$tracked"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "ring $tracked" ] || fail "a pending ordinary record should own the ring, got: $action"
  mv "$tracked" "$state/t1.inbox/handled/"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "retry $fire" ] || fail "the retry should resume once the ordinary record is handled, got: $action"
  # Once spent, the record is quiet for good: no second retry and no escalation.
  inbox_lib "$state" fm_task_inbox_clear_retry "$state" t1 "$fire"
  action=$(FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=0 \
    inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a spent retry rang or escalated again: $action"
  # An acknowledged record drops its mark.
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  mv "$fire" "$state/t1.inbox/handled/"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "an acknowledged record's retry should be dropped, got: $action"
  [ ! -e "$state/t1.inbox/.retry-ring" ] || fail "an acknowledged record kept its retry mark"
  unset FM_CONFIG_OVERRIDE
  pass "inbox: a fire-and-forget record whose ring did not land is owed exactly one retry"
}

# A retry mark is ignored while config/wait-no-turns is absent.
test_fire_and_forget_retry_is_quiet_without_the_flag() {
  local state fire action
  state="$TMP_ROOT/faf-retry-off/state"; mkdir -p "$state" "$TMP_ROOT/faf-retry-off/config"
  export FM_CONFIG_OVERRIDE="$TMP_ROOT/faf-retry-off/config"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "an absent flag still owed a retry ring, got: $action"
  [ -e "$state/t1.inbox/.retry-ring" ] || fail "an absent flag removed a retry mark it should have left"
  unset FM_CONFIG_OVERRIDE
  pass "inbox: without config/wait-no-turns a fire-and-forget retry mark stays quiet"
}

test_ring_ladder_policy() {
  local state rec action
  state="$TMP_ROOT/ladder/state"; mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "do the thing")
  # Within grace: quiet.
  action=$(FM_TASK_INBOX_GRACE_SECS=3600 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a fresh unhandled message inside grace should be quiet, got: $action"
  # Past grace: one ring is due.
  age_path "$rec"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "ring $rec" ] || fail "an aged unhandled message should be due a ring, got: $action"
  # A just-recorded ring holds the spacing: quiet until another grace elapses.
  inbox_lib "$state" fm_task_inbox_record_ring "$state" t1 "$rec"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a ring within the spacing window should be quiet, got: $action"
  # Backdate the ladder: the next ring becomes due, and at the budget the
  # action turns into a single escalation.
  printf '001.msg\t1\t100\n' > "$state/t1.inbox/.ring-state"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 FM_TASK_INBOX_RING_MAX=3 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "ring $rec" ] || fail "an aged ladder should ring again, got: $action"
  printf '001.msg\t3\t100\n' > "$state/t1.inbox/.ring-state"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 FM_TASK_INBOX_RING_MAX=3 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "escalate $rec 3" ] || fail "a spent ring budget should escalate, got: $action"
  # Escalation fires at most once per message.
  inbox_lib "$state" fm_task_inbox_record_escalated "$state" t1 "$rec"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 FM_TASK_INBOX_RING_MAX=3 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "an escalated message should stay quiet for recovery, got: $action"
  # The acknowledgement resets the ladder: the next message starts fresh.
  mv "$rec" "$state/t1.inbox/handled/"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a handled inbox should be quiet, got: $action"
  [ ! -e "$state/t1.inbox/.escalated" ] || fail "the ack should clear the escalation marker"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "next thing")
  age_path "$rec"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 FM_TASK_INBOX_RING_MAX=3 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "ring $rec" ] || fail "the next message should start a fresh ladder, got: $action"
  pass "inbox: the re-ring ladder paces by grace, escalates once, and resets on ack"
}

setup_watch_case() {  # <name> -> echoes case dir; state in <dir>/state
  local name=$1 dir
  dir="$TMP_ROOT/$name"
  mkdir -p "$dir/state"
  make_watch_stubs "$dir" >/dev/null
  fm_write_meta "$dir/state/t1.meta" "window=sess:fm-t1" "kind=ship" "harness=grok"
  printf '%s\n' "$dir"
}

idle_capture() {  # <dir>
  printf '╭────╮\n│    │\n╰────╯\n' > "$1/idle.capture"
  printf '%s\n' "$1/idle.capture"
}

test_watcher_rerings_idle_pane_quietly() {
  local dir state out log pid rec
  dir=$(setup_watch_case rering)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_TMUX_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=99
  pid=$!
  local i=0
  while [ "$i" -lt 100 ]; do
    grep -qF 'Firstmate instruction waiting' "$log" 2>/dev/null && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  grep -qF "Firstmate instruction waiting: list with bash \"\$FM_HOME/bin/fm-inbox.sh\" list --task-inbox \"\$FM_TASK_INBOX\" in your 't1.inbox' steering inbox" "$log" \
    || { kill "$pid" 2>/dev/null; fail "the watcher never re-rang the doorbell:"$'\n'"$(cat "$log")"; }
  kill -0 "$pid" 2>/dev/null \
    || fail "a healthy re-ring must not wake firstmate (watcher exited):"$'\n'"$(cat "$out")"
  [ ! -s "$state/.wake-queue" ] \
    || { kill "$pid" 2>/dev/null; fail "a healthy re-ring queued a wake:"$'\n'"$(cat "$state/.wake-queue")"; }
  # The acknowledgement silences the ladder: no further doorbells after the mv.
  mv "$rec" "$state/t1.inbox/handled/"
  sleep 2.5
  : > "$log"
  sleep 2.5
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  [ ! -s "$log" ] || fail "the watcher kept ringing after the ack:"$'\n'"$(cat "$log")"
  pass "watcher: an unhandled aged message on an idle pane re-rings without waking firstmate, and the ack silences it"
}

# A fresh process for each check proves the busy budget survives watcher restarts.
busy_steer_check() {  # <case-dir> [capture] [busy-max]
  PATH="$1/fakebin:$PATH" FM_STATE_OVERRIDE="$1/state" FM_SEND_LOG="$1/send.log" \
    FM_FAKE_TMUX_CAPTURE="${2:-$1/busy.capture}" FM_BUSY_REGEX=BUSYTOKEN \
    FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_BUSY_MAX="${3-2}" \
    bash -c '. "$1" && inbox_steer_check sess:fm-t1 t1' _ "$WATCH" > "$1/check.out" 2>&1
}

busy_case() {
  local dir rec
  dir=$(setup_watch_case "$1")
  printf 'some output\nBUSYTOKEN active\n' > "$dir/busy.capture"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "please continue")
  age_path "$rec"
  printf '%s' "$dir"
}

test_watcher_waits_on_busy_pane() {
  local dir wakes
  dir=$(busy_case busywait)
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "first busy deferral must wait"
  busy_steer_check "$dir"
  grep -q 'stuck-busy' "$dir/state/.wake-queue" \
    || fail "consecutive busy deferrals did not escalate across watcher restart"
  [ ! -s "$dir/send.log" ] || fail "busy escalation typed into the pane"
  wakes=$(wc -l < "$dir/state/.wake-queue")
  busy_steer_check "$dir"
  [ "$(wc -l < "$dir/state/.wake-queue")" = "$wakes" ] || fail "busy escalation repeated"
  [ -f "$dir/state/t1.inbox/001.msg" ] || fail "busy escalation lost the steer"
  pass "watcher: busy deferrals survive restart, escalate once at the bound, and never type"
}

test_watcher_busy_budget_resets_on_ring_and_ack() {
  local dir rec
  dir=$(busy_case busy-reset)
  busy_steer_check "$dir"
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  grep -q 'Firstmate instruction waiting' "$dir/send.log" || fail "idle transition did not ring"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "delivered ring did not reset busy budget"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "next steer")
  mv "$dir/state/t1.inbox/001.msg" "$dir/state/t1.inbox/handled/"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "ack did not reset busy budget for already queued successor"
  mv "$rec" "$dir/state/t1.inbox/handled/"
  busy_steer_check "$dir"
  [ ! -e "$dir/state/t1.inbox/.busy-state" ] || fail "empty inbox retained busy budget"
  pass "watcher: delivery and acknowledgement reset the durable busy budget"
}

test_watcher_busy_bookkeeping_failure_surfaces() {
  local dir
  dir=$(busy_case busy-unwritable)
  mkdir "$dir/state/t1.inbox/.busy-state"
  busy_steer_check "$dir"
  grep -q 'bookkeeping unwritable' "$dir/state/.wake-queue" \
    || fail "unwritable busy budget silently deferred forever"
  [ ! -s "$dir/send.log" ] || fail "bookkeeping failure typed into busy pane"
  pass "watcher: unwritable busy bookkeeping surfaces without typing"
}

# Fail only the busy-state unlink, leaving reads and escalation-marker writes
# available. Unlike directory permissions, this fault also works as root in CI.
block_busy_reset() {  # <case-dir>
  local real_rm
  real_rm=$(command -v rm)
  cat > "$1/fakebin/rm" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  case "\$arg" in */t1.inbox/.busy-state) exit 1 ;; esac
done
exec "$real_rm" "\$@"
SH
  chmod +x "$1/fakebin/rm"
}

test_watcher_successor_busy_reset_failure_surfaces() {
  local mode=$1 dir rec check capture
  dir=$(busy_case "successor-reset-failure-$mode")
  busy_steer_check "$dir"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "queued successor")
  mv "$dir/state/t1.inbox/001.msg" "$dir/state/t1.inbox/handled/"
  block_busy_reset "$dir"
  capture=$(idle_capture "$dir")
  [ "$mode" != busy ] || capture="$dir/busy.capture"
  for check in 1 2 3; do
    busy_steer_check "$dir" "$capture"
    if [ "$mode" = busy ] && [ "$check" = 1 ]; then
      [ ! -s "$dir/state/.wake-queue" ] || fail "successor inherited its predecessor's busy count"
      continue
    fi
    [ "$(wc -l < "$dir/state/.wake-queue" 2>/dev/null | tr -d ' ')" = 1 ] \
      || fail "$mode successor must surface once, including check $check"
  done
  [ "$(cat "$dir/state/t1.inbox/.escalated")" = "${rec##*/}" ] \
    || fail "reset failure did not mark the successor as escalated"
  case "$mode" in
    idle)
      grep -q 'steering-inbox busy bookkeeping unwritable' "$dir/state/.wake-queue" || fail "successor lost the reset failure reason"
      [ "$(cut -f1 "$dir/state/t1.inbox/.busy-state")" = 001.msg ] || fail "successor fixture did not retain predecessor state"
      ;;
    busy)
      grep -q 'stuck-busy after 2 consecutive' "$dir/state/.wake-queue" || fail "successor did not get its own busy budget"
      ;;
  esac
  [ ! -s "$dir/send.log" ] || fail "reset failure tried delivery before reporting the error"
  [ -f "$rec" ] || fail "reset failure lost the queued successor"
  pass "watcher: $mode successor surfaces once despite unremovable predecessor bookkeeping"
}

test_watcher_nonbusy_reset_failure_escalates_once() {
  local mode=$1 dir rec capture check
  dir=$(busy_case "reset-failure-$mode")
  rec="$dir/state/t1.inbox/001.msg"
  busy_steer_check "$dir"
  block_busy_reset "$dir"
  capture=$(idle_capture "$dir")
  if [ "$mode" = protected ]; then
    printf '╭──────────────────╮\n│ captain draft    │\n╰──────────────────╯\n' > "$capture"
  fi
  for check in 1 2 3; do
    busy_steer_check "$dir" "$capture"
    [ "$(grep -c 'steering-inbox busy bookkeeping unwritable' "$dir/state/.wake-queue" 2>/dev/null)" = 1 ] \
      || fail "$mode reset failure repeated or lost its wake on check $check"
  done
  [ "$(cat "$dir/state/t1.inbox/.escalated")" = 001.msg ] || fail "$mode reset failure was not marked escalated"
  [ ! -s "$dir/send.log" ] || fail "$mode reset failure typed into the pane"
  [ -f "$rec" ] || fail "$mode reset failure lost the unhandled instruction"
  # The marker belongs to this record, not the next one after repair and ack.
  rm "$dir/fakebin/rm"
  mv "$rec" "$dir/state/t1.inbox/handled/"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "after repair")
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  grep -q 'Firstmate instruction waiting' "$dir/send.log" || fail "$mode repair did not restore delivery"
  [ "$(cut -f1 "$dir/state/t1.inbox/.ring-state")" = "${rec##*/}" ] || fail "$mode repair lost the delivery ladder"
  pass "watcher: persistent $mode busy-reset failure escalates once and later instructions still deliver"
}

test_watcher_busy_limit_validation() {
  local limit=$1 expected=$2 dir check
  dir=$(busy_case "busy-limit-$limit")
  for ((check=1; check<expected; check++)); do
    busy_steer_check "$dir" "$dir/busy.capture" "$limit"
    [ ! -s "$dir/state/.wake-queue" ] || fail "busy limit '$limit' escalated early at $check"
  done
  busy_steer_check "$dir" "$dir/busy.capture" "$limit"
  grep -q "stuck-busy after $expected consecutive" "$dir/state/.wake-queue" 2>/dev/null \
    || fail "busy limit '$limit' did not escalate at $expected"
  busy_steer_check "$dir" "$dir/busy.capture" "$limit"
  [ "$(wc -l < "$dir/state/.wake-queue" | tr -d ' ')" = 1 ] || fail "busy limit '$limit' repeated escalation"
  [ ! -s "$dir/send.log" ] || fail "busy limit '$limit' typed into the pane"
  pass "watcher: busy limit '$limit' escalates exactly once at $expected"
}

test_watcher_retry_ignores_busy_reset_failure() {
  local dir rec check
  dir=$(busy_case retry-reset-failure)
  busy_steer_check "$dir"
  mv "$dir/state/t1.inbox/001.msg" "$dir/state/t1.inbox/handled/"
  mkdir -p "$dir/config"
  : > "$dir/config/wait-no-turns"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "one-shot steer" fire-and-forget)
  inbox_lib "$dir/state" fm_task_inbox_mark_retry "$dir/state" t1 "$rec"
  block_busy_reset "$dir"
  for check in 1 2 3; do
    FM_CONFIG_OVERRIDE="$dir/config" busy_steer_check "$dir" "$(idle_capture "$dir")"
    [ ! -s "$dir/state/.wake-queue" ] || fail "fire-and-forget retry escalated a busy reset failure on check $check"
  done
  [ "$(grep -c 'Firstmate instruction waiting' "$dir/send.log")" = 1 ] || fail "fire-and-forget retry did not ring exactly once"
  [ ! -e "$dir/state/t1.inbox/.retry-ring" ] || fail "fire-and-forget retry kept its retry mark"
  [ ! -e "$dir/state/t1.inbox/.escalated" ] || fail "fire-and-forget retry entered escalation"
  [ -f "$rec" ] || fail "fire-and-forget retry lost its instruction"
  pass "watcher: unremovable obsolete busy state does not block or escalate a fire-and-forget retry"
}

test_watcher_successor_escalation_stays_quiet() {
  local mode=$1 dir rec agent='' missing=0 check
  dir=$(busy_case "successor-$mode")
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  grep -q 'Firstmate instruction waiting' "$dir/send.log" || fail "predecessor did not ring"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "queued successor")
  mv "$dir/state/t1.inbox/001.msg" "$dir/state/t1.inbox/handled/"
  case "$mode" in
    busy)
      busy_steer_check "$dir"
      [ ! -s "$dir/state/.wake-queue" ] || fail "successor escalated on its first busy check"
      ;;
    dead) agent=zsh ;;
    missing) missing=1 ;;
    unwritable) mkdir "$dir/state/t1.inbox/.busy-state" ;;
  esac
  FM_FAKE_TMUX_AGENT="$agent" FM_FAKE_TMUX_MISSING="$missing" busy_steer_check "$dir"
  grep -qF "$rec" "$dir/state/.wake-queue" || fail "$mode successor did not escalate"
  for check in 1 2 3; do
    FM_FAKE_TMUX_AGENT="$agent" FM_FAKE_TMUX_MISSING="$missing" busy_steer_check "$dir"
    [ "$(wc -l < "$dir/state/.wake-queue" | tr -d ' ')" = 1 ] \
      || fail "$mode successor escalation repeated on check $check with stale predecessor ring history"
  done
  [ "$(cut -f1 "$dir/state/t1.inbox/.ring-state")" = 001.msg ] \
    || fail "$mode successor changed the predecessor's delivery history"
  [ "$(wc -l < "$dir/send.log" | tr -d ' ')" = 1 ] || fail "$mode successor was typed into"
  [ -f "$rec" ] || fail "$mode successor lost its unhandled instruction"
  mv "$rec" "$dir/state/t1.inbox/handled/"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "next instruction")
  [ "$(FM_TASK_INBOX_GRACE_SECS=0 inbox_lib "$dir/state" fm_task_inbox_due_action "$dir/state" t1)" = "ring $rec" ] \
    || fail "$mode successor escalation suppressed the next instruction"
  pass "watcher: $mode successor escalates once despite stale predecessor ring history"
}

test_watcher_nonbusy_attempt_resets_busy_streak() {
  local mode=$1 dir capture send_fail=0
  dir=$(busy_case "busy-reset-$mode")
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "$mode first busy check escalated"
  capture=$(idle_capture "$dir")
  case "$mode" in
    protected)
      printf '╭──────────────────╮\n│ captain draft    │\n╰──────────────────╯\n' > "$capture"
      ;;
    failed) send_fail=1 ;;
  esac
  FM_FAKE_TMUX_SEND_FAIL="$send_fail" busy_steer_check "$dir" "$capture"
  case "$mode" in
    protected) [ ! -s "$dir/send.log" ] || fail "protected composer was typed into" ;;
    failed) grep -q '^send failed$' "$dir/send.log" || fail "delivery failure was not exercised" ;;
  esac
  [ "$(cut -f2 "$dir/state/t1.inbox/.ring-state")" = 1 ] \
    || fail "$mode delivery did not consume one ordinary attempt"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "$mode non-busy delivery did not reset the busy streak"
  busy_steer_check "$dir"
  grep -q 'stuck-busy after 2 consecutive' "$dir/state/.wake-queue" \
    || fail "$mode fresh busy streak did not escalate at the bound"
  [ "$(cut -f2 "$dir/state/t1.inbox/.ring-state")" = 1 ] \
    || fail "$mode busy checks changed the ordinary attempt ladder"
  [ -f "$dir/state/t1.inbox/001.msg" ] || fail "$mode lost the unhandled instruction"
  pass "watcher: a non-busy $mode delivery breaks the busy streak and preserves the attempt ladder"
}

test_watcher_quiet_on_healthy_inbox() {
  local dir state out log pid
  dir=$(setup_watch_case healthy)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  mkdir -p "$state/t1.inbox/handled"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_TMUX_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=99
  pid=$!
  sleep 4
  kill -0 "$pid" 2>/dev/null || fail "the watcher exited on a healthy empty inbox:"$'\n'"$(cat "$out")"
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  [ ! -s "$log" ] || fail "an empty inbox rang a doorbell:"$'\n'"$(cat "$log")"
  [ ! -s "$state/.wake-queue" ] || fail "an empty inbox queued a wake:"$'\n'"$(cat "$state/.wake-queue")"
  pass "watcher: a healthy or empty inbox stays completely silent"
}

test_watcher_ack_silences_unwritable_ladder() {
  local dir state out log pid rec rings i=0
  dir=$(setup_watch_case ack-unwritable-ladder)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  mkdir "$state/t1.inbox/.ring-state"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_TMUX_CAPTURE="$(idle_capture "$dir")" \
    FM_ACK_RECORD="$rec" FM_TASK_INBOX_RING_MAX=99
  pid=$!
  while [ "$i" -lt 100 ]; do
    [ -f "$state/t1.inbox/handled/001.msg" ] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  [ -f "$state/t1.inbox/handled/001.msg" ] \
    || { kill "$pid" 2>/dev/null; fail "the doorbell stub did not acknowledge the record"; }
  sleep 2
  kill -0 "$pid" 2>/dev/null \
    || fail "the watcher escalated ladder failure after the record was acknowledged:"$'\n'"$(cat "$out")"
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "acknowledgement should silence retries, got $rings doorbells:"$'\n'"$(cat "$log")"
  [ ! -s "$state/.wake-queue" ] \
    || fail "an acknowledged record queued a bookkeeping wake:"$'\n'"$(cat "$state/.wake-queue")"
  pass "watcher: acknowledgement silences an unwritable ladder without a stale wake"
}

test_watcher_surfaces_unwritable_ladder() {
  local dir state out log pid rec rings wakes
  dir=$(setup_watch_case unwritable-ladder)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  mkdir "$state/t1.inbox/.ring-state"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_TMUX_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=99
  pid=$!
  wait_watcher_gone "$pid" \
    || { kill "$pid" 2>/dev/null; fail "the watcher silently retried with unwritable ladder bookkeeping"; }
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected one doorbell before the bookkeeping wake, got $rings:"$'\n'"$(cat "$log")"
  wakes=$(grep -cF 'steering-inbox ladder bookkeeping unwritable' "$state/.wake-queue" || true)
  [ "$wakes" = 1 ] \
    || fail "expected exactly one bookkeeping-unwritable stale wake, got $wakes:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  grep -qF "$state/t1.inbox/.ring-state cannot be written" "$state/.wake-queue" \
    || fail "the stale wake did not identify the unwritable ladder:"$'\n'"$(cat "$state/.wake-queue")"
  [ -f "$rec" ] || fail "the unhandled record disappeared during bookkeeping failure"
  grep -qF 'stale:' "$out" \
    || fail "the watcher should exit through the ordinary stale wake:"$'\n'"$(cat "$out")"
  pass "watcher: unwritable ladder bookkeeping surfaces a stale wake after the doorbell"
}

test_watcher_pays_fire_and_forget_retry_once() {
  local dir state out log pid fire rings i=0
  dir=$(setup_watch_case faf-retry)
  mkdir -p "$dir/config"
  : > "$dir/config/wait-no-turns"
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_CONFIG_OVERRIDE="$dir/config" \
    FM_SEND_LOG="$log" FM_FAKE_TMUX_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=1
  pid=$!
  while [ "$i" -lt 100 ]; do
    grep -qF 'Firstmate instruction waiting' "$log" 2>/dev/null && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  sleep 3
  kill -0 "$pid" 2>/dev/null \
    || fail "a fire-and-forget retry must not wake firstmate (watcher exited):"$'\n'"$(cat "$out")"
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected exactly one retry ring, got $rings:"$'\n'"$(cat "$log")"
  [ ! -s "$state/.wake-queue" ] || fail "a fire-and-forget retry queued a wake:"$'\n'"$(cat "$state/.wake-queue")"
  [ ! -e "$state/t1.inbox/.retry-ring" ] || fail "the watcher did not spend the retry mark"
  [ ! -e "$state/t1.inbox/.ring-state" ] || fail "a fire-and-forget retry entered the re-ring ladder"
  [ -f "$fire" ] || fail "the retry ring removed the durable record"
  pass "watcher: a fire-and-forget record's owed retry rings exactly once and never escalates"
}

# One watcher inbox check against an idle pane, through the production watcher
# functions, so a status log the case writes is not also read as a wake.
steer_check_once() {  # <case-dir>
  PATH="$1/fakebin:$PATH" FM_STATE_OVERRIDE="$1/state" FM_SEND_LOG="$1/send.log" \
    FM_FAKE_TMUX_CAPTURE="$(idle_capture "$1")" FM_TASK_INBOX_GRACE_SECS=1 \
    bash -c '. "$1" && inbox_steer_check sess:fm-t1 t1' _ "$WATCH" >/dev/null 2>&1
}

test_watcher_holds_retry_while_the_worker_decides() {
  local dir state log fire rings
  dir=$(setup_watch_case faf-retry-decision)
  mkdir -p "$dir/config"
  : > "$dir/config/wait-no-turns"
  export FM_CONFIG_OVERRIDE="$dir/config"
  state="$dir/state"; log="$dir/send.log"; : > "$log"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  printf 'needs-decision [key=pick]: ship alpha or beta?\n' > "$state/t1.status"
  steer_check_once "$dir"
  steer_check_once "$dir"
  [ ! -s "$log" ] || fail "the retry rang a worker waiting on its own decision:"$'\n'"$(cat "$log")"
  [ -e "$state/t1.inbox/.retry-ring" ] || fail "the held retry lost its mark"

  printf 'resolved [key=pick]: alpha\n' >> "$state/t1.status"
  steer_check_once "$dir"
  steer_check_once "$dir"
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected exactly one retry ring once the decision closed, got $rings:"$'\n'"$(cat "$log")"
  [ ! -e "$state/t1.inbox/.retry-ring" ] || fail "the watcher did not spend the retry mark"
  unset FM_CONFIG_OVERRIDE
  pass "watcher: a fire-and-forget retry waits out the worker's own decision, then rings once"
}

test_watcher_retry_keeps_a_newer_mark() {
  local dir state log fire newer rings
  dir=$(setup_watch_case faf-retry-newer)
  mkdir -p "$dir/config"
  : > "$dir/config/wait-no-turns"
  export FM_CONFIG_OVERRIDE="$dir/config"
  state="$dir/state"; log="$dir/send.log"; : > "$log"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  newer=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "newer steer" fire-and-forget)
  FM_RING_MARKS_RETRY="$newer" steer_check_once "$dir"
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected the owed retry to ring once, got $rings:"$'\n'"$(cat "$log")"
  [ "$(cat "$state/t1.inbox/.retry-ring" 2>/dev/null)" = "${newer##*/}" ] \
    || fail "the spent retry removed a newer record's mark written during its ring"
  age_path "$state/t1.inbox/.retry-ring"
  steer_check_once "$dir"
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 2 ] || fail "the newer record's retry did not ring, got $rings:"$'\n'"$(cat "$log")"
  [ ! -e "$state/t1.inbox/.retry-ring" ] || fail "the watcher did not spend the newer retry mark"
  unset FM_CONFIG_OVERRIDE
  pass "watcher: spending a retry keeps a newer record's mark written during its ring"
}

test_watcher_escalates_once_after_budget() {
  local dir state out log pid rec rings
  dir=$(setup_watch_case escalate)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_TMUX_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=1
  pid=$!
  wait_watcher_gone "$pid" \
    || { kill "$pid" 2>/dev/null; fail "the watcher never escalated a spent ring budget"; }
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected exactly 1 doorbell before escalation, got $rings:"$'\n'"$(cat "$log")"
  grep -qF 'unread firstmate instruction' "$state/.wake-queue" \
    || fail "the escalation should queue a stale wake naming the unread instruction:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  grep -qF "$rec" "$state/.wake-queue" \
    || fail "the stale wake should name the record path:"$'\n'"$(cat "$state/.wake-queue")"
  [ "$(grep -cF 'unread firstmate instruction' "$state/.wake-queue")" = 1 ] \
    || fail "the escalation must fire exactly once:"$'\n'"$(cat "$state/.wake-queue")"
  grep -qF 'stale:' "$out" || fail "the watcher should exit through the ordinary stale wake:"$'\n'"$(cat "$out")"
  pass "watcher: a spent ring budget emits exactly one ordinary stale wake for recovery"
}

test_watcher_dead_pane_escalates_once_without_ringing() {
  local dir state out log pid rec
  dir=$(setup_watch_case dead-pane)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_TMUX_CAPTURE="$(idle_capture "$dir")" \
    FM_FAKE_TMUX_AGENT=zsh FM_TASK_INBOX_RING_MAX=99
  pid=$!
  wait_watcher_gone "$pid" \
    || { kill "$pid" 2>/dev/null; fail "the watcher never surfaced a dead pane's unhandled instruction"; }
  [ ! -s "$log" ] || fail "a dead pane was typed into:"$'\n'"$(cat "$log")"
  [ "$(grep -cF 'unread firstmate instruction' "$state/.wake-queue" 2>/dev/null || true)" = 1 ] \
    || fail "a dead pane should surface exactly one stale wake:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  grep -qF "agent has exited" "$state/.wake-queue" \
    || fail "the stale wake should say the agent has exited:"$'\n'"$(cat "$state/.wake-queue")"
  grep -qF "$rec" "$state/.wake-queue" || fail "the stale wake should name the record path"
  [ -f "$rec" ] || fail "the durable record must survive for recovery"
  [ "$(cat "$state/t1.inbox/.escalated")" = "${rec##*/}" ] \
    || fail "the escalation marker should suppress further surfacing of this record"
  [ ! -e "$state/t1.inbox/.ring-state" ] || fail "a dead pane must not enter the re-ring ladder"
  # The ladder is capped: nothing further is due for this record, so no later
  # poll rings the dead pane or queues a second wake.
  [ "$(inbox_lib "$state" fm_task_inbox_due_action "$state" t1)" = quiet ] \
    || fail "a dead pane already surfaced must be quiet on later polls"
  pass "watcher: a positively dead pane is never typed into and surfaces exactly one stale wake"
}

test_watcher_dead_pane_ignores_stale_busy_state() {
  local dir state out log pid rec
  dir=$(setup_watch_case dead-pane-busy)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  printf 'some output\nBUSYTOKEN active\n' > "$dir/busy.capture"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_TMUX_CAPTURE="$dir/busy.capture" \
    FM_FAKE_TMUX_AGENT=zsh FM_BUSY_REGEX=BUSYTOKEN FM_TASK_INBOX_RING_MAX=99
  pid=$!
  wait_watcher_gone "$pid" \
    || { kill "$pid" 2>/dev/null; fail "stale busy state hid a dead pane's unhandled instruction"; }
  [ ! -s "$log" ] || fail "a busy-marked dead pane was typed into:"$'\n'"$(cat "$log")"
  [ "$(grep -cF 'unread firstmate instruction' "$state/.wake-queue" 2>/dev/null || true)" = 1 ] \
    || fail "a busy-marked dead pane should surface exactly once:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  [ -f "$rec" ] || fail "the durable record must survive stale busy-state recovery"
  [ "$(cat "$state/t1.inbox/.escalated")" = "${rec##*/}" ] \
    || fail "stale busy-state recovery should suppress repeated surfacing"
  pass "watcher: dead-pane recovery overrides stale busy state"
}

test_write_is_durable_and_exact
test_doorbell_is_a_shell_noop
test_doorbell_rejects_terminal_controls
test_ring_skips_dead_agent
test_ring_submits_its_own_stuck_doorbell
test_ring_clears_stuck_automation_input_then_rings
test_held_doorbells_recognise_only_firstmate_operational_lines
test_ring_never_confirms_exit_picker_in_unattended_home
test_ring_never_confirms_trust_picker_in_unattended_home
test_ring_never_confirms_model_picker_in_unattended_home
test_idempotent_write_dedups_exact_body
test_idempotent_write_prefilters_history
test_idempotent_write_prefilter_preserves_exact_bodies
test_idempotent_write_prefilter_error_preserves_retry
test_idempotent_write_follows_ack_before_prefilter_open
test_idempotent_write_follows_concurrent_ack
test_handled_mv_dedups_by_sequence
test_concurrent_writers_never_clobber
test_writer_retries_after_a_vanished_lock_collision
test_ladder_writes_ignore_vanished_inbox
test_fire_and_forget_records_never_enter_the_ladder
test_fire_and_forget_retry_is_owed_once
test_fire_and_forget_retry_is_quiet_without_the_flag
test_ring_ladder_policy
test_watcher_rerings_idle_pane_quietly
test_watcher_waits_on_busy_pane
test_watcher_busy_budget_resets_on_ring_and_ack
test_watcher_busy_bookkeeping_failure_surfaces
test_watcher_successor_busy_reset_failure_surfaces idle
test_watcher_successor_busy_reset_failure_surfaces busy
test_watcher_nonbusy_reset_failure_escalates_once idle
test_watcher_nonbusy_reset_failure_escalates_once protected
test_watcher_busy_limit_validation 999999999999999999999999999999 2
test_watcher_busy_limit_validation 1000000000 2
test_watcher_busy_limit_validation 0 2
test_watcher_busy_limit_validation 000 2
test_watcher_busy_limit_validation '' 2
test_watcher_busy_limit_validation invalid 2
test_watcher_busy_limit_validation 1 1
test_watcher_busy_limit_validation 3 3
test_watcher_retry_ignores_busy_reset_failure
test_watcher_successor_escalation_stays_quiet busy
test_watcher_successor_escalation_stays_quiet dead
test_watcher_successor_escalation_stays_quiet missing
test_watcher_successor_escalation_stays_quiet unwritable
test_watcher_nonbusy_attempt_resets_busy_streak protected
test_watcher_nonbusy_attempt_resets_busy_streak failed
test_watcher_quiet_on_healthy_inbox
test_watcher_ack_silences_unwritable_ladder
test_watcher_surfaces_unwritable_ladder
test_watcher_pays_fire_and_forget_retry_once
test_watcher_holds_retry_while_the_worker_decides
test_watcher_retry_keeps_a_newer_mark
test_watcher_escalates_once_after_budget
test_watcher_dead_pane_escalates_once_without_ringing
test_watcher_dead_pane_ignores_stale_busy_state

# Escalation names the guard that blocked delivery. A subsequent verified empty
# composer permits one ring, without treating that attempt as acknowledgement.
test_composer_block_recovery() {
  local dir capture rec i
  dir=$(busy_case composer-recovery)
  capture="$dir/protected.capture"
  printf '╭──────────────────╮\n│ captain draft    │\n╰──────────────────╯\n' > "$capture"
  rec="$dir/state/t1.inbox/001.msg"
  for i in 1 2 3 4; do busy_steer_check "$dir" "$capture"; done
  grep -q 'composer-blocked' "$dir/state/.wake-queue" || fail "composer block was not named"
  [ ! -s "$dir/send.log" ] || fail "protected composer was typed into"
  busy_steer_check "$dir" "$capture"
  [ ! -s "$dir/send.log" ] || fail "escalated protected composer was typed into"
  printf 'unreadable fixture\n' > "$dir/unknown.capture"
  busy_steer_check "$dir" "$dir/unknown.capture"
  [ ! -s "$dir/send.log" ] || fail "unknown composer counted as recovery"
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  grep -q 'Firstmate instruction waiting' "$dir/send.log" || fail "empty composer did not receive recovery ring"
  [ -f "$rec" ] || fail "ring was treated as acknowledgement"
  : > "$dir/send.log"
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  [ ! -s "$dir/send.log" ] || fail "recovery ring repeated after budget spent"
  mv "$rec" "$dir/state/t1.inbox/handled/"
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  [ ! -e "$dir/state/t1.inbox/.ring-state" ] || fail "ack did not reset recovery"
  pass "watcher: composer-blocked escalation recovers once only after positive empty proof; ack remains required"
}
test_composer_block_recovery
test_settled_only_for_an_escalated_oldest_record

# Stubbed Orca backend + helpers for testing when a busy seat is actively
# working a record it already read vs genuinely stuck busy.
make_orca_watch_stub() {  # <dir> -> echoes fakebin dir
  local dir=$1 fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/orca" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-} ${2:-}" in
  "status "*)
    printf '%s\n' '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}'
    exit 0 ;;
  "terminal show")
    printf '%s\n' '{"ok":true,"result":{"terminal":{"handle":"term_523b3194","worktreeId":"wt_1","tabId":"tab_1","leafId":"leaf_1","status":"running","connected":true,"writable":true,"executionHostId":"local","worktreePath":"/tmp"}}}'
    exit 0 ;;
  "agent list")
    if [ "${FM_FAKE_ORCA_AGENT_STATE:-working}" = FAIL ]; then
      exit 1
    elif [ "${FM_FAKE_ORCA_AGENT_STATE:-working}" = none ]; then
      printf '%s\n' '{"ok":true,"result":{"agents":[]}}'
    else
      printf '{"ok":true,"result":{"agents":[{"kind":"terminal","paneKey":"tab_1:leaf_1","state":"%s","updatedAt":1797553600000}]}}\n' "${FM_FAKE_ORCA_AGENT_STATE:-working}"
    fi
    exit 0 ;;
  "terminal read")
    if [ "${FM_FAKE_ORCA_READ_EMPTY:-0}" = 1 ]; then
      printf '%s\n' '{"ok":true,"result":{"terminal":{"status":"running","source":"stream","tail":[]}}}'
    elif [ -n "${FM_FAKE_ORCA_CAPTURE:-}" ] && [ -f "$FM_FAKE_ORCA_CAPTURE" ]; then
      python3 -c '
import json, sys
lines = open(sys.argv[1]).read().splitlines()
print(json.dumps({"ok": True, "result": {"terminal": {"status": "running", "source": "screen", "tail": lines}}}))
' "$FM_FAKE_ORCA_CAPTURE"
    else
      printf '%s\n' '{"ok":true,"result":{"terminal":{"status":"running","source":"screen","tail":["Working on record..."]}}}'
    fi
    exit 0 ;;
  "terminal send")
    printf 'SEND: %s\n' "$*" >> "${FM_SEND_LOG:-/dev/null}"
    printf '%s\n' '{"ok":true,"result":{}}'
    exit 0 ;;
esac
printf '%s\n' '{"ok":true,"result":{}}'
exit 0
SH
  chmod +x "$fb/orca"
  ln -sf orca "$fb/orca-ide"
  printf '%s\n' "$fb"
}

set_path_unread_ns() {  # <path> <epoch-sec> [nanosec]
  python3 -c '
import os, sys
m = int(sys.argv[2]) * 1_000_000_000 + int(sys.argv[3])
os.utime(sys.argv[1], ns=(m - 1_000_000_000, m))
' "$1" "$2" "${3:-0}"
}

set_path_times_ns() {  # <path> <atime-sec> <atime-ns> <mtime-sec> <mtime-ns>
  python3 -c '
import os, sys
a = int(sys.argv[2]) * 1_000_000_000 + int(sys.argv[3])
m = int(sys.argv[4]) * 1_000_000_000 + int(sys.argv[5])
os.utime(sys.argv[1], ns=(a, m))
' "$1" "$2" "$3" "$4" "$5"
}

write_busy_record_at() {  # <state> <task> <gen> <state-word> <source> <event> <epoch-sec>
  local state=$1 task=$2 gen=$3 st=$4 src=$5 ev=$6 ep=$7
  local rec="$state/$task.busy-state"
  printf 'v1 gen=%s seq=2 state=%s source=%s event=%s ts=%s\n' "$gen" "$st" "$src" "$ev" "$ep" > "$rec"
  set_path_times_ns "$rec" "$ep" 0 "$ep" 0
}

# Shared Orca busy fixture setup: echoes "<case-dir> <gen>".
setup_orca_busy_case() {  # <name> <task> [kind] [harness] [busy-epoch]
  local name=$1 task=$2 kind=${3:-secondmate} harness=${4:-claude} busy_ep=${5:-}
  local dir="$TMP_ROOT/$name" state gen
  state="$dir/state"
  mkdir -p "$state"
  make_orca_watch_stub "$dir" >/dev/null
  fm_write_meta "$state/$task.meta" "backend=orca" "window=term_523b3194" "kind=$kind" "harness=$harness"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" "$task")
  if [ -n "$busy_ep" ]; then
    write_busy_record_at "$state" "$task" "$gen" busy claude-hook user-prompt-submit "$busy_ep"
  fi
  printf '%s %s' "$dir" "$gen"
}

orca_steer_check() {  # <case-dir> <task> [grace] [busy-max] [turn-max] [agent-state] [capture] [read-empty]
  local dir=$1 task=$2 grace=${3:-90} bmax=${4:-2} tmax=${5:-3600} astate=${6:-working} cap=${7:-} empty=${8:-0}
  PATH="$dir/fakebin:$PATH" FM_HOME="$dir" FM_STATE_OVERRIDE="$dir/state" \
    FM_SEND_LOG="$dir/send.log" FM_FAKE_ORCA_AGENT_STATE="$astate" \
    FM_FAKE_ORCA_CAPTURE="$cap" FM_FAKE_ORCA_READ_EMPTY="$empty" \
    FM_TASK_INBOX_GRACE_SECS="$grace" FM_TASK_INBOX_BUSY_MAX="$bmax" \
    FM_BUSY_TURN_MAX_SECS="$tmax" \
    bash -c '. "$1" && inbox_steer_check term_523b3194 "$2"' _ "$WATCH" "$task" > "$dir/check.out" 2>&1
}

# Regression for the 2026-12-17 ahr false alarm: a busy seat that already read
# the pending record without a doorbell (post-write turn OR mid-turn read) is
# not reported stuck-busy, while a busy seat that never read the record (even if
# its turn started after the record was written) still raises stuck-busy after
# FM_TASK_INBOX_BUSY_MAX consecutive due polls.
test_watcher_busy_working_read_record_no_false_alarm() {
  local now pair dir gen state rec
  now=$(date +%s)

  # A. Original incident: idle -> record written -> seat reads without doorbell
  #    and goes busy -> stays busy across 3 due polls -> moves to handled.
  pair=$(setup_orca_busy_case orca-working-read-record ahr secondmate claude)
  dir=${pair% *}; gen=${pair#* }; state="$dir/state"
  write_busy_record_at "$state" ahr "$gen" idle claude-hook stop "$((now - 180))"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" ahr "act on this steer")
  set_path_unread_ns "$rec" "$((now - 120))"
  cat "$rec" >/dev/null
  write_busy_record_at "$state" ahr "$gen" busy claude-hook user-prompt-submit "$((now - 115))"

  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  [ ! -s "$state/.wake-queue" ] \
    || fail "seat busy working a read record raised a false wake:"$'\n'"$(cat "$state/.wake-queue")"
  [ ! -s "$dir/send.log" ] || fail "busy working seat was typed into:"$'\n'"$(cat "$dir/send.log")"
  [ ! -e "$state/ahr.inbox/.busy-state" ] || fail "working read record accumulated busy deferrals"

  mv "$rec" "$state/ahr.inbox/handled/"
  write_busy_record_at "$state" ahr "$gen" idle claude-hook stop "$now"
  orca_steer_check "$dir" ahr
  [ ! -s "$state/.wake-queue" ] || fail "handled read record raised a wake"
  [ ! -e "$state/ahr.inbox/.delivery-index" ] || fail "empty inbox retained .delivery-index"

  # B. Mid-turn read: seat ALREADY busy before record write reads record
  #    mid-turn without a doorbell -> stays busy across 3 due polls -> handled.
  pair=$(setup_orca_busy_case orca-midturn-read ahr secondmate claude "$((now - 200))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" ahr "mid-turn steer")
  set_path_unread_ns "$rec" "$((now - 120))"
  cat "$rec" >/dev/null

  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  [ ! -s "$state/.wake-queue" ] \
    || fail "mid-turn read during already-running turn raised false wake:"$'\n'"$(cat "$state/.wake-queue")"
  [ ! -s "$dir/send.log" ] || fail "mid-turn busy seat was typed into"
  mv "$rec" "$state/ahr.inbox/handled/"
  orca_steer_check "$dir" ahr
  [ ! -s "$state/.wake-queue" ] || fail "mid-turn handled record raised a wake"

  # C. Post-write unrelated busy turn (NEVER reads record): MUST escalate at 2.
  pair=$(setup_orca_busy_case orca-postwrite-unread ahr secondmate claude)
  dir=${pair% *}; gen=${pair#* }; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" ahr "unread during post-write turn")
  set_path_unread_ns "$rec" "$((now - 120))"
  write_busy_record_at "$state" ahr "$gen" busy claude-hook user-prompt-submit "$((now - 115))"

  orca_steer_check "$dir" ahr
  [ ! -s "$state/.wake-queue" ] || fail "post-write unread control escalated on first poll"
  orca_steer_check "$dir" ahr
  grep -q 'stuck-busy after 2 consecutive busy-deferred due doorbells' "$state/.wake-queue" \
    || fail "post-write unrelated busy turn with unread record did not escalate:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  [ ! -s "$dir/send.log" ] || fail "post-write unread control typed into busy pane"

  # D. Pre-write stuck-busy control (never reads record): MUST escalate at 2.
  pair=$(setup_orca_busy_case orca-stuck-busy-control ahr secondmate claude "$((now - 200))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" ahr "unread while stuck")
  set_path_unread_ns "$rec" "$((now - 120))"

  orca_steer_check "$dir" ahr
  [ ! -s "$state/.wake-queue" ] || fail "stuck control escalated on first busy poll"
  orca_steer_check "$dir" ahr
  grep -q 'stuck-busy after 2 consecutive busy-deferred due doorbells' "$state/.wake-queue" \
    || fail "genuinely stuck-busy seat did not escalate after 2 due polls:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  [ ! -s "$dir/send.log" ] || fail "stuck control typed into busy pane"

  # E. Non-hooked harness (grok on tmux with rendered busy footer): reading the
  #    record avoids stuck-busy; leaving it unread still escalates at 2.
  dir=$(busy_case grok-read-record)
  fm_write_meta "$dir/state/t1.meta" "window=sess:fm-t1" "kind=ship" "harness=grok"
  set_path_unread_ns "$dir/state/t1.inbox/001.msg" "$((now - 120))"
  cat "$dir/state/t1.inbox/001.msg" >/dev/null
  busy_steer_check "$dir"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] \
    || fail "non-hooked harness reading its record raised false stuck-busy:"$'\n'"$(cat "$dir/state/.wake-queue")"

  dir=$(busy_case grok-unread-record)
  fm_write_meta "$dir/state/t1.meta" "window=sess:fm-t1" "kind=ship" "harness=grok"
  set_path_unread_ns "$dir/state/t1.inbox/001.msg" "$((now - 120))"
  busy_steer_check "$dir"
  busy_steer_check "$dir"
  grep -q 'stuck-busy after 2 consecutive busy-deferred due doorbells' "$dir/state/.wake-queue" \
    || fail "non-hooked harness with unread record did not escalate stuck-busy"

  pass "watcher: read-and-busy seats (post-write, mid-turn, non-hooked) avoid false stuck-busy while unread busy seats still escalate"
}

# Guardrails ensuring kernel read-evidence deferral can never hide a genuinely
# stuck seat or get polluted by Firstmate's own scans.
test_watcher_busy_read_record_guardrails() {
  local now pair dir gen state rec rec2 picker idle_cap bad_ring
  now=$(date +%s)

  # 1. Subsecond ordering: atime <= mtime escalates (covers unread & noatime);
  #    atime 10ms after mtime does not.
  pair=$(setup_orca_busy_case read-subsec-equal t1 ship claude "$((now - 120))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "equal atime mtime")
  set_path_times_ns "$rec" "$((now - 120))" 200000000 "$((now - 120))" 200000000
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "equal atime == mtime (noatime shape) did not fail closed"

  pair=$(setup_orca_busy_case read-subsec-after t1 ship claude "$((now - 120))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "subsec after")
  set_path_times_ns "$rec" "$((now - 120))" 210000000 "$((now - 120))" 200000000
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  [ ! -s "$state/.wake-queue" ] \
    || fail "same-second read 10ms after write raised false stuck-busy:"$'\n'"$(cat "$state/.wake-queue")"

  # 2. Firstmate's own scans never pollute unread atime or erase worker reads:
  #    oldest_unhandled, is_fire_and_forget, write_idempotent (event-id and
  #    body-digest), and pending-reply local-inbox/mate-requests scans keep an
  #    indexed record unread and tracked without opening pending .msg files.
  dir="$TMP_ROOT/no-atime-pollution"; state="$dir/state"; mkdir -p "$state/t1.inbox/handled"
  local fm_mark
  fm_mark=$(bash -c '. "$1" && printf "%s" "$FM_FROMFIRST_MARK"' _ "$ROOT/bin/fm-operational-input.sh")
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "${fm_mark}corr=0123456789abcdef check me"$'\n'"Required skills: diagnosing-bugs")
  set_path_unread_ns "$rec" "$((now - 120))"
  # Legacy hand-written record without a .delivery-index row (pre-upgrade shape).
  rec2="$state/t1.inbox/002.msg"
  printf 'schema=fm-task-inbox.v1\nat=2020-01-01T00:00:00Z\n--\nlegacy body\n' > "$rec2"
  set_path_unread_ns "$rec2" "$((now - 120))"
  inbox_lib "$state" fm_task_inbox_oldest_unhandled "$state" t1 >/dev/null
  ! inbox_lib "$state" fm_task_inbox_is_fire_and_forget "$rec"
  ! inbox_lib "$state" fm_task_inbox_is_fire_and_forget "$rec2"
  inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "event body" '' 0123456789abcdef >/dev/null
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    . "$2"
    fm_pending_reply_local_inbox_unhandled "$3" t1 0123456789abcdef
    reqs=$(fm_pending_reply_mate_requests "$3/t1.inbox")
    case "$reqs" in *0123456789abcdef*diagnosing-bugs*) ;; *) exit 2 ;; esac
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$ROOT/bin/fm-pending-reply-lib.sh" "$state" \
    || fail "indexed pending-reply scans did not match marked corr and skills"
  ! inbox_lib "$state" fm_task_inbox_record_was_read "$rec" \
    || fail "Firstmate internal scans polluted unread atime on indexed record"
  ! inbox_lib "$state" fm_task_inbox_record_was_read "$rec2" \
    || fail "pre-upgrade legacy record was falsely classified as read"
  # Worker now reads rec -> becomes read; a subsequent body-dedup idempotent
  # write preserves BOTH the already-read record AND the unread sibling's
  # tracked status (without opening 003.msg), so a later worker read of 003.msg
  # is still detected.
  cat "$rec" >/dev/null
  inbox_lib "$state" fm_task_inbox_record_was_read "$rec" >/dev/null \
    || fail "worker read after internal scans was not detected"
  inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "unrelated body steer" >/dev/null
  inbox_lib "$state" fm_task_inbox_record_was_read "$rec" >/dev/null \
    || fail "already-read record lost read status after body-dedup write"
  ! inbox_lib "$state" fm_task_inbox_record_was_read "$state/t1.inbox/003.msg" \
    || fail "unread sibling record was falsely marked read by body-dedup write"
  cat "$state/t1.inbox/003.msg" >/dev/null
  inbox_lib "$state" fm_task_inbox_record_was_read "$state/t1.inbox/003.msg" >/dev/null \
    || fail "unread sibling record lost tracking after body-dedup write"

  # 2b. Pre-upgrade legacy record (absent from .delivery-index) whose atime was
  #     advanced by an older watcher's awk scan still fails closed and raises
  #     stuck-busy after 2 due polls.
  pair=$(setup_orca_busy_case read-legacy-preupgrade t1 secondmate claude "$((now - 200))")
  dir=${pair% *}; state="$dir/state"
  mkdir -p "$state/t1.inbox/handled"
  rec="$state/t1.inbox/001.msg"
  printf 'schema=fm-task-inbox.v1\nat=2020-01-01T00:00:00Z\n--\npre-upgrade unread steer\n' > "$rec"
  set_path_times_ns "$rec" "$((now - 100))" 0 "$((now - 120))" 0
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "pre-upgrade unindexed record with advanced atime suppressed stuck-busy"

  # 2d. Idempotent retry on an unread pending record keeps it tracked and unread:
  #     if the worker later reads it without a doorbell, 0 wakes; if the worker
  #     never reads it, 2 busy due polls still escalate stuck-busy.
  pair=$(setup_orca_busy_case read-after-idem-retry ahr secondmate claude "$((now - 115))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" ahr "remote retry body")
  set_path_unread_ns "$rec" "$((now - 120))"
  rec2=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" ahr "remote retry body")
  [ "$rec2" = "$rec" ] || fail "idempotent retry did not reuse $rec: $rec2"
  ! inbox_lib "$state" fm_task_inbox_record_was_read "$rec" >/dev/null \
    || fail "idempotent retry falsely marked unread record read"
  cat "$rec" >/dev/null
  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  [ ! -s "$state/.wake-queue" ] \
    || fail "worker read after idempotent retry raised false stuck-busy:"$'\n'"$(cat "$state/.wake-queue")"

  pair=$(setup_orca_busy_case unread-after-idem-retry ahr secondmate claude "$((now - 115))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" ahr "remote retry unread")
  set_path_unread_ns "$rec" "$((now - 120))"
  inbox_lib "$state" fm_task_inbox_write_idempotent "$state" ahr "remote retry unread" >/dev/null
  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "unread record after idempotent retry did not escalate stuck-busy"

  # 2e. Read-only, unreadable, or corrupt .delivery-index fails closed without
  #     opening unread pending records or hiding stuck-busy seats.
  pair=$(setup_orca_busy_case ro-index-idem ahr secondmate claude "$((now - 115))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" ahr "ro index retry")
  set_path_unread_ns "$rec" "$((now - 120))"
  chmod 0444 "$state/ahr.inbox/.delivery-index"
  # Same-body retry uses digest index without writing or opening 001.msg.
  rec2=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" ahr "ro index retry")
  [ "$rec2" = "$rec" ] || { chmod 0644 "$state/ahr.inbox/.delivery-index"; fail "ro index same-body retry failed"; }
  # Distinct new write refuses safely on unwritable .delivery-index.
  if inbox_lib "$state" fm_task_inbox_write "$state" ahr "new steer on ro index" >/dev/null 2>&1; then
    chmod 0644 "$state/ahr.inbox/.delivery-index"
    fail "fm_task_inbox_write succeeded on read-only .delivery-index"
  fi
  chmod 0644 "$state/ahr.inbox/.delivery-index"
  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "unread record behind read-only .delivery-index failed to escalate stuck-busy"

  # Indexed record lacking a body digest ('-') with read-only .delivery-index:
  # idempotent write refuses safely without opening 001.msg.
  pair=$(setup_orca_busy_case ro-index-nodigest ahr secondmate claude "$((now - 115))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" ahr "nodigest body")
  set_path_unread_ns "$rec" "$((now - 120))"
  printf '001.msg\tordinary\ttracked\t-\t-\t-\t-\n' > "$state/ahr.inbox/.delivery-index"
  chmod 0444 "$state/ahr.inbox/.delivery-index"
  if inbox_lib "$state" fm_task_inbox_write_idempotent "$state" ahr "nodigest body" >/dev/null 2>&1; then
    chmod 0644 "$state/ahr.inbox/.delivery-index"
    fail "idempotent write opened unread tracked record despite read-only .delivery-index"
  fi
  chmod 0644 "$state/ahr.inbox/.delivery-index"
  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "unread record after refused nodigest retry did not escalate stuck-busy"

  # Unreadable (chmod 000) .delivery-index refuses idempotent scan without touching 001.msg.
  pair=$(setup_orca_busy_case unreadable-index-idem ahr secondmate claude "$((now - 115))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" ahr "unreadable index body")
  set_path_unread_ns "$rec" "$((now - 120))"
  chmod 0000 "$state/ahr.inbox/.delivery-index"
  if inbox_lib "$state" fm_task_inbox_write_idempotent "$state" ahr "unreadable index body" >/dev/null 2>&1; then
    chmod 0644 "$state/ahr.inbox/.delivery-index"
    fail "idempotent write opened pending record with unreadable .delivery-index"
  fi
  chmod 0644 "$state/ahr.inbox/.delivery-index"
  orca_steer_check "$dir" ahr
  orca_steer_check "$dir" ahr
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "unread record behind unreadable .delivery-index failed to escalate after permissions restored"

  # Symlinked .delivery-index is refused even when Required skills: - skips indexing.
  dir="$TMP_ROOT/symlink-index-dash-skill"; state="$dir/state"; mkdir -p "$state/ahr.inbox/handled"
  : > "$dir/index.target"
  ln -s "$dir/index.target" "$state/ahr.inbox/.delivery-index"
  if inbox_lib "$state" fm_task_inbox_write "$state" ahr $'Required skills: -\nbody' >/dev/null 2>&1; then
    fail "fm_task_inbox_write bypassed symlinked .delivery-index for Required skills: -"
  fi
  [ ! -e "$state/ahr.inbox/001.msg" ] || fail "refused symlink-index write created 001.msg"

  # 2f. Truncated, extra-column, or malformed .delivery-index rows (including
  #     form-feed/vertical-tab whitespace in skills) fail closed on read
  #     detection while pending-reply scans fall back cleanly so correlated
  #     requests never disappear.
  local bad_idx_row bad_idx_n=0
  for bad_idx_row in \
    $'001.msg\tordinary\ttracked' \
    $'001.msg\tordinary\ttracked\t-\t-\t-\t-\textra' \
    $'001.msg\tbadmode\ttracked\t-\t-\t-\t-' \
    $'001.msg\tordinary\ttracked\tNOTHEX\t-\t-\t-' \
    $'001.msg\tordinary\ttracked\t-\tskill\fname\t-\t-' \
    $'001.msg\tordinary\ttracked\t-\tskill\vname\t-\t-'; do
    bad_idx_n=$((bad_idx_n + 1))
    pair=$(setup_orca_busy_case "bad-index-$bad_idx_n" t1 secondmate claude "$((now - 115))")
    dir=${pair% *}; state="$dir/state"
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "${fm_mark}corr=fedcba9876543210 keep visible")
    set_path_unread_ns "$rec" "$((now - 120))"
    cat "$rec" >/dev/null
    printf '%s\n' "$bad_idx_row" >> "$state/t1.inbox/.delivery-index"
    ! inbox_lib "$state" fm_task_inbox_record_was_read "$rec" >/dev/null \
      || fail "corrupt .delivery-index row ($bad_idx_row) did not fail closed on record_was_read"
    FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"
      . "$2"
      fm_pending_reply_local_inbox_unhandled "$3" t1 fedcba9876543210
      reqs=$(fm_pending_reply_mate_requests "$3/t1.inbox")
      case "$reqs" in *fedcba9876543210*) ;; *) exit 2 ;; esac
    ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$ROOT/bin/fm-pending-reply-lib.sh" "$state" \
      || fail "corrupt .delivery-index row ($bad_idx_row) hid a pending correlated request"
    orca_steer_check "$dir" t1
    orca_steer_check "$dir" t1
    grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
      || fail "corrupt .delivery-index row ($bad_idx_row) suppressed stuck-busy"
  done

  # 2g. fm_pending_reply_mate_requests and fm_pending_reply_local_inbox_unhandled
  #     join .delivery-index in one linear pass (never calling per-record lookup
  #     and never opening indexed pending .msg files).
  dir="$TMP_ROOT/linear-index-scan"; state="$dir/state"; mkdir -p "$state"
  local idx_i corr_hex
  for ((idx_i=1; idx_i<=20; idx_i++)); do
    printf -v corr_hex '%016x' "$idx_i"
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "${fm_mark}corr=$corr_hex linear $idx_i")
    set_path_unread_ns "$rec" "$((now - 120))"
  done
  : > "$dir/join.log"
  : > "$dir/lookup.log"
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    . "$2"
    eval "$(declare -f fm_task_inbox_index_join_pending | sed "1s/fm_task_inbox_index_join_pending/_orig_join/")"
    join_log=$4
    lookup_log=$5
    fm_task_inbox_index_join_pending() {
      printf "join\n" >> "$join_log"
      _orig_join "$@"
    }
    fm_task_inbox_index_lookup() {
      printf "lookup\n" >> "$lookup_log"
      return 99
    }
    out=$(fm_pending_reply_mate_requests "$3/t1.inbox")
    [ "$(printf "%s\n" "$out" | wc -l | tr -d " ")" -eq 20 ] || exit 21
    fm_pending_reply_local_inbox_unhandled "$3" t1 0000000000000014 || exit 23
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$ROOT/bin/fm-pending-reply-lib.sh" "$state" "$dir/join.log" "$dir/lookup.log" \
    || fail "pending-reply linear index scan failed (rc=$?)"
  [ "$(wc -l < "$dir/join.log" | tr -d ' ')" -eq 2 ] \
    || fail "expected 1 index join per 20-record scan (2 total), got $(wc -l < "$dir/join.log")"
  [ ! -s "$dir/lookup.log" ] \
    || fail "pending-reply bulk scan called per-record index lookup"
  ! inbox_lib "$state" fm_task_inbox_record_was_read "$state/t1.inbox/020.msg" >/dev/null \
    || fail "linear pending-reply scan polluted unread atime"

  # 2c. Tern and Rex native probes fail closed on unknown/empty/dead/blocked/error
  #     and allow only positively supported readable states.
  dir="$TMP_ROOT/read-tern-rex-failclosed"; state="$dir/state"; mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "tern rex check")
  set_path_unread_ns "$rec" "$((now - 120))"
  cat "$rec" >/dev/null
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_backend_source() { return 0; }
    fm_backend_tern_target_ready() { FM_BACKEND_TERN_BLOCK_ID=42; return 0; }
    # Tern: bad/unknown/dead/waiting_input/corrupt JSON must all fail closed.
    for json in \
      "not-json" \
      "[{\"pane\":42,\"alive\":true,\"state\":\"unknown\"}]" \
      "[{\"pane\":42,\"alive\":true,\"state\":\"waiting_input\"}]" \
      "[{\"pane\":42,\"alive\":false,\"state\":\"working\"}]"; do
      fm_backend_tern_agents_json() { printf "%s" "$json"; }
      ! fm_task_inbox_busy_working_record "$2" t1 "$3" tern s/42 "busy screen" || exit 11
    done
    for json in \
      "[{\"pane\":42,\"alive\":true,\"state\":\"working\"}]" \
      "[{\"pane\":42,\"alive\":true,\"state\":\"idle\"}]" \
      "[]"; do
      fm_backend_tern_agents_json() { printf "%s" "$json"; }
      fm_task_inbox_busy_working_record "$2" t1 "$3" tern s/42 "busy screen" || exit 12
    done
    # Rex: unreadable/empty/blocked/error/unknown state must fail closed.
    FM_BACKEND_REX_MARK_APP=firstmate-mark
    fm_backend_rex_live_pids() { printf "[100]"; }
    for st in \
      "" \
      "not-json" \
      "{}" \
      "{\"records\":[{\"app\":\"claude\",\"owner\":{\"pid\":100},\"state\":\"blocked\"}]}" \
      "{\"records\":[{\"app\":\"claude\",\"owner\":{\"pid\":100},\"state\":\"error\"}]}" \
      "{\"records\":[{\"app\":\"claude\",\"owner\":{\"pid\":100},\"state\":\"mystery\"}]}"; do
      fm_backend_rex_block_call() { [ -n "$st" ] && printf "%s" "$st"; }
      ! fm_task_inbox_busy_working_record "$2" t1 "$3" rex b1 "busy screen" || exit 13
    done
    fm_backend_rex_live_pids() { return 1; }
    fm_backend_rex_block_call() { printf "{\"records\":[]}"; }
    ! fm_task_inbox_busy_working_record "$2" t1 "$3" rex b1 "busy screen" || exit 14
    fm_backend_rex_live_pids() { printf "[100]"; }
    for st in \
      "{\"records\":[]}" \
      "{\"records\":[{\"app\":\"claude\",\"owner\":{\"pid\":100},\"state\":\"working\"}]}" \
      "{\"records\":[{\"app\":\"claude\",\"owner\":{\"pid\":100},\"state\":\"idle\"}]}"; do
      fm_backend_rex_block_call() { printf "%s" "$st"; }
      fm_task_inbox_busy_working_record "$2" t1 "$3" rex b1 "busy screen" || exit 15
    done
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state" "$rec" \
    || fail "Tern/Rex native-state fail-closed check failed (rc=$?)"

  # 3. Native blocked, waiting, and unreadable/failed Orca probes fail closed.
  for bad_state in blocked waiting FAIL; do
    pair=$(setup_orca_busy_case "read-orca-$bad_state" t1 secondmate claude "$((now - 115))")
    dir=${pair% *}; state="$dir/state"
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "orca $bad_state")
    set_path_unread_ns "$rec" "$((now - 120))"
    cat "$rec" >/dev/null
    orca_steer_check "$dir" t1 90 2 3600 "$bad_state"
    orca_steer_check "$dir" t1 90 2 3600 "$bad_state"
    grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
      || fail "Orca native state '$bad_state' did not fail closed on read record"
  done

  # 4. Failed / non-screen pane capture fails closed, while a readable blank
  #    pane (e.g. claude -p in tmux with hooks) passes.
  pair=$(setup_orca_busy_case read-empty-capture t1 secondmate claude "$((now - 115))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "unreadable screen")
  set_path_unread_ns "$rec" "$((now - 120))"
  cat "$rec" >/dev/null
  orca_steer_check "$dir" t1 90 2 3600 working '' 1
  orca_steer_check "$dir" t1 90 2 3600 working '' 1
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "unreadable/empty Orca screen capture did not fail closed"

  dir="$TMP_ROOT/read-blank-tmux"; state="$dir/state"; mkdir -p "$state"
  make_watch_stubs "$dir" >/dev/null
  fm_write_meta "$state/t1.meta" "window=sess:fm-t1" "kind=secondmate" "harness=claude"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" t1)
  write_busy_record_at "$state" t1 "$gen" busy claude-hook user-prompt-submit "$((now - 115))"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "readable blank pane")
  set_path_unread_ns "$rec" "$((now - 120))"
  cat "$rec" >/dev/null
  : > "$dir/blank.capture"
  busy_steer_check "$dir" "$dir/blank.capture" 2
  busy_steer_check "$dir" "$dir/blank.capture" 2
  [ ! -s "$state/.wake-queue" ] \
    || fail "readable blank tmux pane with claude-hook busy raised false wake"

  # 5. Blocking modal dialog in pane tail overrides read record (Orca and tmux).
  picker="$TMP_ROOT/shared-picker.capture"
  printf '%s\n' \
    'Background work is running' \
    '❯ 1. Exit and stop tasks' \
    '  2. Move to background and exit' \
    '  3. Stay' \
    'Enter to confirm · Esc to cancel' > "$picker"
  pair=$(setup_orca_busy_case read-orca-dialog t1 secondmate claude "$((now - 115))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "orca modal")
  set_path_unread_ns "$rec" "$((now - 120))"
  cat "$rec" >/dev/null
  orca_steer_check "$dir" t1 90 2 3600 working "$picker"
  orca_steer_check "$dir" t1 90 2 3600 working "$picker"
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "blocking modal dialog on Orca did not fail closed"

  dir="$TMP_ROOT/read-tmux-dialog"; state="$dir/state"; mkdir -p "$state"
  make_watch_stubs "$dir" >/dev/null
  fm_write_meta "$state/t1.meta" "window=sess:fm-t1" "kind=ship" "harness=claude"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" t1)
  write_busy_record_at "$state" t1 "$gen" busy claude-hook user-prompt-submit "$((now - 115))"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "tmux modal")
  set_path_unread_ns "$rec" "$((now - 120))"
  cat "$rec" >/dev/null
  FM_BUSY_TURN_MAX_SECS=3600 busy_steer_check "$dir" "$picker" 2
  FM_BUSY_TURN_MAX_SECS=3600 busy_steer_check "$dir" "$picker" 2
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "blocking modal dialog on tmux did not fail closed"

  # 6. Existing FM_BUSY_TURN_MAX_SECS caps silent hang after read (secondmates too).
  pair=$(setup_orca_busy_case read-over-turn-max t1 secondmate claude "$((now - 150))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "silent hang after read")
  set_path_times_ns "$rec" "$((now - 150))" 0 "$((now - 200))" 0
  orca_steer_check "$dir" t1 90 2 100 working
  orca_steer_check "$dir" t1 90 2 100 working
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "read record past FM_BUSY_TURN_MAX_SECS did not escalate stuck-busy"

  # 7. Future-skewed atime fails closed.
  pair=$(setup_orca_busy_case read-future-skew t1 ship claude "$((now - 115))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "future skew")
  set_path_times_ns "$rec" "$((now + 60))" 0 "$((now - 120))" 0
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "future-skewed atime was not rejected"

  # 8. Malformed, corrupt, or symlinked .ring-state fails closed.
  local bad_ring_n=0
  for bad_ring in \
    'garbage' \
    $'001.msg\tNOT_A_COUNT\t'"$((now - 150))"$'\tattempted' \
    $'001.msg\t1\tnotanumber\tattempted' \
    $'001.msg\t1\t'"$((now - 150))"$'\tunknown-mode' \
    $'001.msg\t1\t'"$((now - 150))"$'\tattempted\textra' \
    $'001.msg\t1\t'"$((now - 150))"$'\tattempted\n002.msg\t1\t'"$((now - 150))"$'\tattempted' \
    'SYMLINK'; do
    bad_ring_n=$((bad_ring_n + 1))
    pair=$(setup_orca_busy_case "read-bad-ring-$bad_ring_n" t1 ship claude "$((now - 115))")
    dir=${pair% *}; state="$dir/state"
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "bad ring state")
    set_path_unread_ns "$rec" "$((now - 120))"
    cat "$rec" >/dev/null
    if [ "$bad_ring" = SYMLINK ]; then
      printf '001.msg\t1\t%s\tattempted\n' "$((now - 150))" > "$dir/ring.target"
      ln -s "$dir/ring.target" "$state/t1.inbox/.ring-state"
    else
      printf '%s\n' "$bad_ring" > "$state/t1.inbox/.ring-state"
    fi
    orca_steer_check "$dir" t1
    orca_steer_check "$dir" t1
    grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
      || fail "malformed .ring-state ($bad_ring) did not fail closed"
  done

  # 9. Attempted ring invalidates a pre-ring read; re-reading after ring clears it;
  #    composer-blocked ring does not invalidate a read.
  pair=$(setup_orca_busy_case read-ring-resets t1 ship claude "$((now - 200))")
  dir=${pair% *}; gen=${pair#* }; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "ring resets unread")
  set_path_unread_ns "$rec" "$((now - 300))"
  cat "$rec" >/dev/null
  # Seat goes idle without acking -> watcher rings (resets unread + records ring_at).
  write_busy_record_at "$state" t1 "$gen" idle claude-hook stop "$((now - 250))"
  idle_cap="$dir/idle.capture"
  printf '╭────╮\n│    │\n╰────╯\n' > "$idle_cap"
  orca_steer_check "$dir" t1 90 2 3600 'done' "$idle_cap"
  grep -q 'Firstmate instruction waiting' "$dir/send.log" || fail "idle pre-ring fixture did not ring"
  # Backdate .ring-state so the next poll is due again.
  printf '001.msg\t1\t%s\tattempted\n' "$((now - 120))" > "$state/t1.inbox/.ring-state"
  # Seat goes busy without re-reading -> must escalate stuck-busy at 2.
  write_busy_record_at "$state" t1 "$gen" busy claude-hook user-prompt-submit "$((now - 100))"
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "ignored attempted ring did not escalate stuck-busy"

  # Re-reading AFTER the attempted ring restores deferral.
  pair=$(setup_orca_busy_case read-after-ring t1 ship claude "$((now - 100))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "read after ring")
  set_path_unread_ns "$rec" "$((now - 300))"
  printf '001.msg\t1\t%s\tattempted\n' "$((now - 120))" > "$state/t1.inbox/.ring-state"
  cat "$rec" >/dev/null
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  [ ! -s "$state/.wake-queue" ] \
    || fail "post-ring read raised false stuck-busy:"$'\n'"$(cat "$state/.wake-queue")"

  # Explicit read_at < last_ring fails closed even if atime > mtime.
  pair=$(setup_orca_busy_case read-older-than-ring t1 ship claude "$((now - 100))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "read older than ring")
  set_path_times_ns "$rec" "$((now - 200))" 0 "$((now - 250))" 0
  printf '001.msg\t1\t%s\tattempted\n' "$((now - 120))" > "$state/t1.inbox/.ring-state"
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "read predating last attempted ring was not rejected"

  # 10. Reopening an unproven required-skill record resets unread so it cannot
  #     hide behind the pre-ack read.
  pair=$(setup_orca_busy_case read-reopen-unproven t1 ship claude "$((now - 100))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 $'Required skills: diagnosing-bugs\nfollow skill')
  set_path_unread_ns "$rec" "$((now - 200))"
  cat "$rec" >/dev/null
  mv "$rec" "$state/t1.inbox/handled/"
  inbox_lib "$state" fm_task_inbox_reopen_unproven "$state" t1
  [ -f "$rec" ] || fail "unproven record was not reopened"
  ! inbox_lib "$state" fm_task_inbox_record_was_read "$rec" \
    || fail "reopened unproven record stayed marked read"
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "reopened unproven record did not escalate when busy without re-read"

  # 11. Pre-read deferral clears once the record is read; a queued unread
  #     successor 002.msg is NOT hidden by reading 001.msg.
  pair=$(setup_orca_busy_case read-transition-successor t1 secondmate claude "$((now - 200))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "first record")
  set_path_unread_ns "$rec" "$((now - 150))"
  orca_steer_check "$dir" t1
  [ -f "$state/t1.inbox/.busy-state" ] || fail "pre-read busy did not record first deferral"
  cat "$rec" >/dev/null
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  [ ! -s "$state/.wake-queue" ] || fail "reading record did not pause stuck-busy"
  [ ! -e "$state/t1.inbox/.busy-state" ] || fail "reading record did not clear prior busy deferral"
  rec2=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "queued unread successor")
  set_path_unread_ns "$rec2" "$((now - 120))"
  mv "$rec" "$state/t1.inbox/handled/"
  orca_steer_check "$dir" t1
  [ ! -s "$state/.wake-queue" ] || fail "unread successor escalated on first poll"
  orca_steer_check "$dir" t1
  grep -q 'stuck-busy after 2 consecutive' "$state/.wake-queue" \
    || fail "unread successor 002.msg was hidden by reading 001.msg"

  # 12. Unwritable .busy-state reset while working a read record surfaces once.
  pair=$(setup_orca_busy_case read-unwritable-reset t1 ship claude "$((now - 200))")
  dir=${pair% *}; state="$dir/state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "unwritable reset")
  set_path_unread_ns "$rec" "$((now - 150))"
  orca_steer_check "$dir" t1
  block_busy_reset "$dir"
  cat "$rec" >/dev/null
  orca_steer_check "$dir" t1
  orca_steer_check "$dir" t1
  [ "$(grep -c 'steering-inbox busy bookkeeping unwritable' "$state/.wake-queue" 2>/dev/null)" = 1 ] \
    || fail "unwritable busy-state reset while working read record did not surface once"

  pass "watcher: read-record busy guardrails enforce subsecond order, no-atime scans, native/pane fail-closed, turn bound, ring/reopen resets, successor isolation, and bookkeeping errors"
}
test_watcher_busy_working_read_record_no_false_alarm
test_watcher_busy_read_record_guardrails
