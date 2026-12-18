#!/usr/bin/env bash
# tests/fm-lock-holder.test.sh - the named session-lock holder
# (FM_LOCK_HOLDER in bin/fm-lock.sh and bin/fm-session-lock-lib.sh).
#
# Every case drives the real bin/fm-lock.sh, the sourced session-lock library,
# or bin/fm-inbox.sh ready against an isolated synthetic home. A live harness
# owner is a real long-lived process whose executable is named claude, and a
# trusted Claude session id is proven by running the claim inside such a
# process with CLAUDE_PID set to it.
# shellcheck disable=SC2016 # single quotes are deliberate: $$ and $FM_HOME expand inside the fixture child
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-lock-holder)
LOCK_SH="$ROOT/bin/fm-lock.sh"
LIB="$ROOT/bin/fm-session-lock-lib.sh"

FAKEBIN=$(fm_fakebin "$TMP_ROOT/harness-bin")
ln -s /bin/bash "$FAKEBIN/claude"
NAMED_CLAUDE="$FAKEBIN/claude"
PY_CLAUDE="$TMP_ROOT/py-claude/claude"
fm_make_py_claude_standin "$PY_CLAUDE"

OWNER_PIDS=()
cleanup_owners() {
  local pid
  for pid in ${OWNER_PIDS[@]+"${OWNER_PIDS[@]}"}; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
}
trap 'cleanup_owners; fm_test_cleanup' EXIT

new_home() {  # <name> -> home path
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state"
  printf '%s\n' "$home"
}

# Run <command> in a clean shell for <home>: the suite's own session identity
# and any inherited holder name are scrubbed, so only what a case sets reaches
# the scripts under test.
in_home() {  # <home> <command> [env assignments...]
  local home=$1 command=$2
  shift 2
  env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID -u FM_LOCK_HOLDER -u FM_LOCK_RECEIPT \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" LOCK_SH="$LOCK_SH" LIB="$LIB" \
    "$@" bash -c "$command"
}

# The same, inside a harness-named process that is the trusted Claude session.
# The trailing status line keeps that process from exec-replacing itself with
# the last command, so CLAUDE_PID stays a live claude-named ancestor.
in_claude_session() {  # <home> <session-id> <command> [env assignments...]
  local home=$1 id=$2 command=$3
  shift 3
  env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID -u FM_LOCK_HOLDER -u FM_LOCK_RECEIPT \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" LOCK_SH="$LOCK_SH" LIB="$LIB" \
    CLAUDE_CODE_SESSION_ID="$id" "$@" \
    "$NAMED_CLAUDE" -c "export CLAUDE_PID=\$\$; $command; printf 'rc=%s\n' \"\$?\""
}

test_named_claim_on_a_free_lock_writes_the_holder_and_publishes_the_session() {
  local home out
  home=$(new_home free-claim)
  out=$(in_claude_session "$home" synthetic-pocock '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=0" "a named claim on a free lock must succeed"
  assert_equals "holder:pocock" "$(cat "$home/state/.lock")" "line 1 must name the holder"
  assert_equals "synthetic-pocock" "$(cat "$home/state/.lock-session")" "the trusted session id must be published beside the lock"
  pass "named claim on a free lock writes holder:pocock and publishes the session file"
}

# A live harness owner: a long-lived claude-named process, recorded in .lock.
start_live_claude() {  # -> pid
  "$NAMED_CLAUDE" -c 'while :; do sleep 1; done' >/dev/null 2>&1 &
  OWNER_PIDS+=("$!")
  printf '%s\n' "$!"
}

claim() {  # <home> <name> -> "rc=N" plus output
  in_home "$1" '"$LOCK_SH"; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER="$2" 2>&1
}

release() {  # <home> <name or empty>
  if [ -n "$2" ]; then
    in_home "$1" '"$LOCK_SH" release; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER="$2" 2>&1
  else
    in_home "$1" '"$LOCK_SH" release; printf "rc=%s\n" "$?"' 2>&1
  fi
}

status_of() {  # <home>
  in_home "$1" '"$LOCK_SH" status'
}

snapshot() {  # <home> -> lock line and sidecar, for "nothing changed" checks
  printf 'lock=%s session=%s' "$(cat "$1/state/.lock" 2>/dev/null || printf '<absent>')" \
    "$(cat "$1/state/.lock-session" 2>/dev/null || printf '<absent>')"
  if [ -e "$1/state/.lock-receipt" ] || [ -L "$1/state/.lock-receipt" ]; then
    printf ' receipt=%s' "$(cat "$1/state/.lock-receipt" 2>/dev/null || printf '<unreadable>')"
  fi
  printf '\n'
}

test_named_claim_is_refused_while_a_live_claude_pid_holds_the_lock() {
  local home pid out before
  home=$(new_home live-pid)
  pid=$(start_live_claude)
  printf '%s\n' "$pid" > "$home/state/.lock"
  printf '%s\n' synthetic-owner > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=1" "a named claim must not take a lock a live Claude pid holds"
  assert_contains "$out" "another live firstmate session holds the lock (pid $pid" "the refusal must name the live owner"
  assert_equals "$before" "$(snapshot "$home")" "a refused claim must change nothing"
  pass "named claim refused while a live Claude pid holds the lock"
}

test_release_clears_only_for_the_matching_name() {
  local home out before
  home=$(new_home release)
  out=$(in_claude_session "$home" synthetic-pocock '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=0" "setup claim must succeed"
  before=$(snapshot "$home")
  out=$(release "$home" ahr)
  assert_contains "$out" "rc=1" "a release under another name must fail"
  assert_equals "$before" "$(snapshot "$home")" "a wrong-name release must change nothing"
  out=$(release "$home" "")
  assert_contains "$out" "rc=1" "an unnamed release must fail"
  assert_equals "$before" "$(snapshot "$home")" "an unnamed release must change nothing"
  out=$(release "$home" pocock)
  assert_contains "$out" "rc=0" "the holder's own release must succeed"
  assert_equals "lock=<absent> session=<absent>" "$(snapshot "$home")" "release must clear line 1 and the session file"
  assert_equals "lock: free" "$(status_of "$home")" "a released lock must read free"
  pass "release clears line 1 and the session file only for the matching name"
}

test_recheck_reclaims_a_hand_cleared_lock_and_refuses_otherwise() {
  local home out pid before
  home=$(new_home recheck)
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "setup claim must succeed"
  rm -f "$home/state/.lock"
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "a re-check on a removed lock must reclaim"
  assert_equals "holder:pocock" "$(cat "$home/state/.lock")" "the reclaim must rewrite the holder"
  : > "$home/state/.lock"
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "a re-check on an emptied lock must reclaim"
  assert_equals "holder:pocock" "$(cat "$home/state/.lock")" "the reclaim must rewrite the holder"
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "a re-check on its own name must pass"
  assert_contains "$out" "lock acquired: holder pocock" "the re-check must report the holder"

  printf '%s\n' holder:ahr > "$home/state/.lock"
  before=$(snapshot "$home")
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=1" "a re-check must refuse another name"
  assert_contains "$out" "main is held by ahr; read-only" "the two-mains guard must name the holder"
  assert_equals "$before" "$(snapshot "$home")" "a refused re-check must change nothing"

  pid=$(start_live_claude)
  printf '%s\n' "$pid" > "$home/state/.lock"
  before=$(snapshot "$home")
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=1" "a re-check must refuse a live Claude pid"
  assert_equals "$before" "$(snapshot "$home")" "a refused re-check must change nothing"
  pass "a re-check reclaims a hand-cleared lock and refuses another name or a live pid unchanged"
}

test_status_and_inbox_ready_show_the_named_holder() {
  local home out
  home=$(new_home status)
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "setup claim must succeed"
  assert_equals "lock: held by pocock" "$(status_of "$home")" "fm-lock status must name the holder"
  out=$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID -u FM_LOCK_HOLDER FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" bash "$ROOT/bin/fm-inbox.sh" ready 2>&1)
  assert_equals "held pocock None" "$(printf '%s' "$out" | python3 -c 'import json,sys; l=json.load(sys.stdin)["lock"]; print(l["state"], l["holder"], l["pid"])')" \
    "fm-inbox ready must report the lock held by pocock"
  pass "fm-lock status and fm-inbox ready show held by pocock"
}

test_inherited_name_in_a_hand_run_session_claims_as_that_holder() {
  local home out
  home=$(new_home inherited)
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "setup claim must succeed"
  # A Claude session started by hand from a shell prefixed with the holder's
  # name inherits it and claims as that holder. This is the accepted leak risk:
  # the name is a cooperation guard, not security.
  out=$(in_claude_session "$home" synthetic-hand '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=0" "a hand-run session with the inherited name claims"
  assert_equals "holder:pocock" "$(cat "$home/state/.lock")" "it claims as pocock"
  assert_equals "synthetic-hand" "$(cat "$home/state/.lock-session")" "its session id is published"
  pass "inherited-name leak: a hand-run session prefixed FM_LOCK_HOLDER=pocock claims as pocock (accepted risk)"
}

test_secondmate_named_holder_claims_and_refuses_other_sessions() {
  local home out before
  home=$(new_home ahr)
  out=$(in_claude_session "$home" synthetic-ahr '"$LOCK_SH"' FM_LOCK_HOLDER=ahr 2>&1)
  assert_contains "$out" "rc=0" "ahr's named claim must succeed"
  assert_equals "holder:ahr" "$(cat "$home/state/.lock")" "line 1 must name ahr"
  assert_equals "synthetic-ahr" "$(cat "$home/state/.lock-session")" "ahr's session id must be published"
  before=$(snapshot "$home")
  out=$(in_claude_session "$home" synthetic-other '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=1" "a session under another name must be refused"
  assert_contains "$out" "main is held by ahr; read-only" "the refusal must be the two-mains guard"
  out=$(in_claude_session "$home" synthetic-unnamed '"$LOCK_SH"' 2>&1)
  assert_contains "$out" "rc=1" "an unnamed Claude session must be refused"
  assert_contains "$out" "main is held by ahr; read-only" "the unnamed refusal must be the two-mains guard"
  assert_equals "$before" "$(snapshot "$home")" "refused sessions must change nothing"
  pass "FM_LOCK_HOLDER=ahr claims holder:ahr with the session published; another session is refused read-only"
}

test_secondmate_release_then_reclaim() {
  local home out before
  home=$(new_home ahr-release)
  out=$(in_claude_session "$home" synthetic-ahr '"$LOCK_SH"' FM_LOCK_HOLDER=ahr 2>&1)
  assert_contains "$out" "rc=0" "setup claim must succeed"
  before=$(snapshot "$home")
  out=$(release "$home" pocock)
  assert_contains "$out" "rc=1" "a wrong-name release must fail"
  assert_equals "$before" "$(snapshot "$home")" "a wrong-name release must change nothing"
  out=$(release "$home" ahr)
  assert_contains "$out" "rc=0" "ahr's release must succeed"
  assert_equals "lock=<absent> session=<absent>" "$(snapshot "$home")" "release must clear the lock"
  out=$(in_claude_session "$home" synthetic-ahr-2 '"$LOCK_SH"' FM_LOCK_HOLDER=ahr 2>&1)
  assert_contains "$out" "rc=0" "a fresh ahr claim must reclaim"
  assert_equals "holder:ahr" "$(cat "$home/state/.lock")" "the reclaim must name ahr"
  pass "FM_LOCK_HOLDER=ahr release clears line 1, a wrong name changes nothing, a fresh claim reclaims"
}

test_two_runs_under_one_name_both_pass() {
  local home a b
  home=$(new_home same-name)
  claim "$home" pocock > "$TMP_ROOT/same-a.out" &
  a=$!
  claim "$home" pocock > "$TMP_ROOT/same-b.out" &
  b=$!
  wait "$a"; wait "$b"
  assert_contains "$(cat "$TMP_ROOT/same-a.out")" "rc=0" "the first run must pass"
  assert_contains "$(cat "$TMP_ROOT/same-b.out")" "rc=0" "the second run must pass"
  assert_equals "lock: held by pocock" "$(status_of "$home")" "status must show the one name"
  pass "two runs under one name both pass and status shows the one name"
}

test_startup_sweep_refusal_reads_as_wait_and_retry() {
  local home out before holder i=0
  home=$(new_home sweep)
  printf '%s\n' holder:pocock > "$home/state/.lock"
  bash -c '
    set -u
    FM_HOME=$3 STATE=$2
    . "$1"
    fm_lock_try_acquire "$2/.lock.acquire" || exit 1
    printf "pid=%s\n" "$$" > "$2/.startup-network.status"
    : > "$2/sweep-ready"
    while [ ! -e "$2/release-sweep" ] && [ "$SECONDS" -lt 60 ]; do sleep 0.05; done
    fm_lock_release "$2/.lock.acquire"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$home/state" "$home" &
  holder=$!
  while [ "$i" -lt 400 ] && [ ! -e "$home/state/sweep-ready" ]; do sleep 0.05; i=$((i + 1)); done
  [ -e "$home/state/sweep-ready" ] || fail "the synthetic sweep never took the claim lock"
  before=$(snapshot "$home")
  out=$(claim "$home" pocock)
  : > "$home/state/release-sweep"
  wait "$holder"
  assert_contains "$out" "rc=75" "the sweep refusal must exit with the retry status"
  assert_contains "$out" "wait and retry" "the sweep refusal must say wait and retry"
  assert_equals "$before" "$(snapshot "$home")" "the sweep refusal must change nothing"
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "the retry after the sweep releases must pass"
  pass "a refusal from the startup sweep finishing is distinguishable as wait-and-retry"
}

lib_eval() {  # <home> <expression> [env assignments...]
  local home=$1 expr=$2
  shift 2
  env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID -u FM_LOCK_HOLDER "$@" \
    bash -c ". \"\$0\"; $expr" "$LIB"
}

test_library_reads_the_named_holder_from_line_one() {
  local home state
  home=$(new_home lib)
  state="$home/state"
  printf 'holder:pocock\nholder:other\n' > "$state/.lock"
  assert_equals "pocock" "$(lib_eval "$home" "fm_session_lock_recorded_holder '$state'")" "the helper must read line 1 only"
  assert_equals "yes" "$(lib_eval "$home" "fm_session_lock_owned_by_self '$state' && echo yes || echo no" FM_LOCK_HOLDER=pocock)" \
    "owned_by_self must be true for the matching holder"
  assert_equals "no" "$(lib_eval "$home" "fm_session_lock_owned_by_self '$state' && echo yes || echo no" FM_LOCK_HOLDER=ahr)" \
    "owned_by_self must be false for another holder"
  assert_equals "no" "$(lib_eval "$home" "fm_session_lock_owned_by_self '$state' && echo yes || echo no")" \
    "owned_by_self must be false for an unnamed caller"
  assert_equals "yes pocock pocock" \
    "$(lib_eval "$home" "fm_session_lock_foreign_owner_live '$state' && echo yes \"\$FM_SESSION_LOCK_FOREIGN_OWNER_HOLDER\" \"\$FM_SESSION_LOCK_FOREIGN_OWNER_PID\" || echo no" FM_LOCK_HOLDER=ahr)" \
    "foreign_owner_live must be true for another name and expose it"
  assert_equals "no" "$(lib_eval "$home" "fm_session_lock_foreign_owner_live '$state' && echo yes || echo no" FM_LOCK_HOLDER=pocock)" \
    "foreign_owner_live must be false for the holder itself"
  printf '123\nholder:pocock\n' > "$state/.lock"
  assert_equals "none" "$(lib_eval "$home" "fm_session_lock_recorded_holder '$state' || echo none")" \
    "a holder below line 1 is not a named holder"
  pass "the library reads the named holder from line 1 and decides ownership by name"
}

# The re-check main's named holder runs before each drain, spawn or merge
# also checks the hung-forwarder detector's beat: one row per stale beat to
# the notify command in config/detector-notify, and the claim's outcome is
# unchanged. It claims as claude, the Claude first mate the detector notifies
# after the switch from pocock (#5266), with the installed route's target and
# tag.
test_recheck_sends_one_row_on_a_stale_detector_beat() {
  local home out t
  home=$(new_home detector-beat)
  mkdir -p "$home/config"
  printf '#!/usr/bin/env bash\nprintf "%%s|%%s|%%s\\n" "$1" "$2" "$3" >> "%s/inbox"\n' "$home" > "$home/notify"
  chmod +x "$home/notify"
  printf '%s\n%s\n%s\n' "$home/notify" firstmate fm-lock-recheck > "$home/config/detector-notify"
  : > "$home/inbox"
  : > "$home/state/.detector-beat"
  out=$(claim "$home" claude)
  assert_contains "$out" "rc=0" "claim with a fresh detector beat"
  [ ! -s "$home/inbox" ] || fail "a fresh detector beat sent a row: $(cat "$home/inbox")"
  t=$(( $(date +%s) - 1000 ))
  perl -e 'utime $ARGV[0], $ARGV[0], $ARGV[1] or die' "$t" "$home/state/.detector-beat"
  out=$(claim "$home" claude)
  assert_contains "$out" "rc=0" "claim with a stale detector beat still succeeds"
  assert_contains "$out" "lock acquired: holder claude" "claim output unchanged"
  [ "$(grep -c . "$home/inbox")" -eq 1 ] || fail "stale detector beat gave $(grep -c . "$home/inbox") rows: $(cat "$home/inbox")"
  grep -q "^firstmate|fm-lock-recheck|firstmate forwarder detector in $home: detector beat is" "$home/inbox" \
    || fail "row does not carry the configured arguments and the home: $(cat "$home/inbox")"
  out=$(claim "$home" claude)
  [ "$(grep -c . "$home/inbox")" -eq 1 ] || fail "a second re-check on the same stale beat sent another row"
  rm -f "$home/config/detector-notify"
  t=$(( $(date +%s) - 2000 ))
  perl -e 'utime $ARGV[0], $ARGV[0], $ARGV[1] or die' "$t" "$home/state/.detector-beat"
  out=$(claim "$home" claude)
  assert_contains "$out" "rc=0" "claim with no detector-notify config"
  [ "$(grep -c . "$home/inbox")" -eq 1 ] || fail "a row was sent with no detector-notify config"
  pass "the named re-check sends one row on a detector beat over 900s and still claims"
}

receipt_env_op() {  # <home> <'' or release> <receipt> [holder] -> "rc=N" plus output
  in_home "$1" 'if [ -n "$OP" ]; then "$LOCK_SH" "$OP"; else "$LOCK_SH"; fi; printf "rc=%s\n" "$?"' \
    FM_LOCK_HOLDER="${4:-pocock}" FM_LOCK_RECEIPT="$3" OP="$2" 2>&1
}

reserve() {  # <home> -> receipt only; fail test on unexpected refusal
  local receipt
  receipt=$(in_home "$1" '"$LOCK_SH" reserve --absent-only' FM_LOCK_HOLDER=pocock) || fail "reservation failed"
  [[ "$receipt" =~ ^v1:[0-9a-f]{32}$ ]] || fail "invalid receipt: $receipt"
  printf '%s\n' "$receipt"
}

# Hold the claim mutex in the background until <home>/state/release-mutex
# appears; with <replace>=1, replace the claim inside the mutex before release.
hold_claim_mutex() {  # <home> <replace: 0|1> -> sets MUTEX_HOLDER
  local i=0
  rm -f "$1/state/mutex-ready" "$1/state/release-mutex"
  bash -c '
    FM_HOME=$3 STATE=$2
    . "$1"
    fm_lock_try_acquire "$2/.lock.acquire" || exit 1
    : > "$2/mutex-ready"
    while [ ! -e "$2/release-mutex" ] && [ "$SECONDS" -lt 60 ]; do sleep 0.05; done
    if [ "$4" = 1 ]; then
      : > "$2/.lock"
      rm -f "$2/.lock-receipt"
      printf "replacement-session\n" > "$2/.lock-session"
    fi
    fm_lock_release "$2/.lock.acquire"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$1/state" "$1" "$2" &
  MUTEX_HOLDER=$!
  OWNER_PIDS+=("$MUTEX_HOLDER")
  while [ "$i" -lt 400 ] && [ ! -e "$1/state/mutex-ready" ]; do sleep 0.05; i=$((i + 1)); done
  [ -e "$1/state/mutex-ready" ] || fail "claim mutex fixture never became ready"
}

test_ordinary_claim_invalidates_receipt() {
  local home receipt op out before live_pid
  home=$(new_home receipt-invalidated)
  receipt=$(reserve "$home")
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "ordinary same-name claim with no live holder still succeeds"
  [ ! -e "$home/state/.lock-receipt" ] || fail "ordinary claim retained the receipt"
  # Release with an invalidated receipt must always refuse, even with no live main.
  before=$(snapshot "$home")
  out=$(receipt_env_op "$home" release "$receipt")
  assert_contains "$out" "rc=74" "a receipt invalidated by an ordinary claim must refuse release"
  assert_equals "$before" "$(snapshot "$home")" "invalidated receipt release changes nothing"
  # While another live main holds the ordinary claim, both adoption and release refuse.
  live_pid=$(start_live_main "$home" "$home/ordinary.ready" -- FM_LOCK_HOLDER=pocock)
  before=$(snapshot "$home")
  for op in '' release; do
    out=$(receipt_env_op "$home" "$op" "$receipt")
    assert_contains "$out" "rc=74" "a receipt invalidated by a live ordinary main must refuse ${op:-adoption}"
    assert_equals "$before" "$(snapshot "$home")" "invalidated receipt changes nothing while another live main runs"
  done
  fm_stop_fixture_pid "$live_pid"
  pass "ordinary acquisition invalidates the receipt; release always refuses and adoption refuses while another live main runs"
}

test_reserve_refuses_every_existing_path() {
  local home kind form out before receipt
  for kind in empty stale named foreign live directory symlink dangling; do
    home=$(new_home "reserve-existing-$kind")
    printf '%s\n' protected-session > "$home/state/.lock-session"
    case "$kind" in
      empty) : > "$home/state/.lock" ;;
      stale) printf '99999999\n' > "$home/state/.lock" ;;
      named) printf 'holder:pocock\n' > "$home/state/.lock" ;;
      foreign) printf 'holder:foreign\n' > "$home/state/.lock" ;;
      live) start_live_claude > "$home/state/.lock" ;;
      directory) mkdir "$home/state/.lock" ;;
      symlink) ln -s "$home/state/.lock-session" "$home/state/.lock" ;;
      dangling) ln -s "$home/missing" "$home/state/.lock" ;;
    esac
    before=$(snapshot "$home")
    out=$(in_home "$home" '"$LOCK_SH" reserve --absent-only; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock 2>&1)
    assert_contains "$out" "rc=73" "reserve must refuse $kind"
    assert_equals "$before" "$(snapshot "$home")" "reserve $kind refusal changes nothing"
    case "$kind" in
      directory) [ -d "$home/state/.lock" ] || fail "directory removed" ;;
      symlink|dangling) [ -L "$home/state/.lock" ] || fail "symlink removed" ;;
    esac
  done
  home=$(new_home reserve-bad-argument)
  for form in --replace '' '--absent-only --absent-only'; do
    out=$(in_home "$home" '"$LOCK_SH" reserve $FORM; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FORM="$form" 2>&1)
    assert_contains "$out" "rc=64" "reserve${form:+ $form} must refuse with a usage error"
    [ ! -e "$home/state/.lock" ] || fail "refused reserve${form:+ $form} created a lock"
  done
  home=$(new_home reserve-absent-only)
  receipt=$(reserve "$home")
  assert_equals "lock: held by pocock" "$(status_of "$home")" "reservation keeps line-one ownership"
  pass "reserve --absent-only claims only an absent pathname and refuses every existing one; any other spelling is a usage error"
}

test_receipt_mutex_contention_waits_then_checks_current_claim() {
  local home receipt out before waiter adopt_waiter release_waiter
  home=$(new_home receipt-contention)
  receipt=$(reserve "$home")
  hold_claim_mutex "$home" 0
  before=$(snapshot "$home")
  out=$(in_home "$home" '"$LOCK_SH" reserve --absent-only; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=75" "busy reservation must return retry"
  assert_equals "$before" "$(snapshot "$home")" "busy reservation changes nothing"
  in_claude_session "$home" waited-session '"$LOCK_SH"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" > "$home/adopt.out" 2>&1 &
  waiter=$!
  sleep 0.5
  assert_not_contains "$(cat "$home/adopt.out")" "rc=" "receipt adoption must wait for the busy claim mutex"
  assert_equals "$before" "$(snapshot "$home")" "waiting adoption changes nothing before it holds the mutex"
  : > "$home/state/release-mutex"
  wait "$MUTEX_HOLDER" || fail "mutex fixture failed"
  wait "$waiter"
  out=$(cat "$home/adopt.out")
  assert_contains "$out" "rc=0" "receipt adoption must succeed once the mutex frees"
  assert_contains "$out" "lock acquired: holder pocock" "waited adoption reports an ordinary acquisition"
  assert_equals waited-session "$(cat "$home/state/.lock-session")" "waited adoption publishes its session"
  assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" "waited adoption keeps the receipt"

  hold_claim_mutex "$home" 1
  receipt_env_op "$home" '' "$receipt" > "$home/stale-adopt.out" &
  adopt_waiter=$!
  receipt_env_op "$home" release "$receipt" > "$home/stale-release.out" &
  release_waiter=$!
  sleep 0.5
  : > "$home/state/release-mutex"
  wait "$MUTEX_HOLDER" || fail "mutex fixture failed"
  wait "$adopt_waiter"
  wait "$release_waiter"
  assert_contains "$(cat "$home/stale-adopt.out")" "rc=74" "adoption must check the claim replaced while it waited"
  assert_contains "$(cat "$home/stale-release.out")" "rc=74" "release must check the claim replaced while it waited"
  assert_equals "lock= session=replacement-session" "$(snapshot "$home")" "waiters cannot mutate the replacement"
  out=$(in_home "$home" '"$LOCK_SH" reserve --absent-only; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=73" "reserve must refuse the empty lock published inside the mutex"
  assert_equals "lock= session=replacement-session" "$(snapshot "$home")" "refused reserve cannot mutate replacement"
  pass "receipt operations wait for the claim mutex, then check the current claim; reserve returns retry"
}

test_receipt_sidecar_precedes_lock_publication() {
  local home receipt out bin
  home=$(new_home receipt-order)
  receipt=$(reserve "$home")
  printf '%s\n' old-session > "$home/state/.lock-session"
  bin=$(fm_fakebin "$home/bin")
  # Observe the public filesystem at the lock backup I/O seam. The old claim
  # must still exist while the new sidecar has already been published.
  cat > "$bin/cp" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "$FM_HOME/state/.lock" ]; then
  if [ "$(cat "$FM_HOME/state/.lock-session")" != ordered-session ] ||
     [ "$(cat "$1")" != holder:pocock ] ||
     [ "$(cat "$FM_HOME/state/.lock-receipt")" != "$FM_LOCK_RECEIPT" ]; then
    exit 1
  fi
  : > "$FM_HOME/ordered"
fi
exec /bin/cp "$@"
EOF
  chmod +x "$bin/cp"
  out=$(in_claude_session "$home" ordered-session '"$LOCK_SH"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" PATH="$bin:$PATH" 2>&1)
  assert_contains "$out" "rc=0" "adoption with ordering observation must succeed"
  [ -e "$home/ordered" ] || fail "sidecar/claim ordering seam was not exercised"
  assert_equals ordered-session "$(cat "$home/state/.lock-session")" "new sidecar survives verified publication"
  out=$(receipt_env_op "$home" '' "$receipt")
  assert_contains "$out" "rc=0" "repeat adoption without trusted identity is allowed"
  [ ! -e "$home/state/.lock-session" ] || fail "untrusted adopter retained trusted session"
  pass "adoption publishes the sidecar before the lock and clears it for untrusted callers"
}

test_receipt_environment_preserves_claim_across_startup_and_release() {
  local home receipt out expected before
  home=$(new_home receipt-env)
  printf '%s\n' obsolete-session > "$home/state/.lock-session"
  receipt=$(reserve "$home")
  [ ! -e "$home/state/.lock-session" ] || fail "reservation retained the launcher's old session"
  expected=$(cat "$home/state/.lock")
  out=$(in_claude_session "$home" env-session '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=0" "receipt-aware ordinary startup must succeed"
  assert_contains "$out" "lock acquired: holder pocock" "ordinary acquisition output stays compatible"
  assert_equals "$expected" "$(cat "$home/state/.lock")" "ordinary startup must retain holder"
  assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" "ordinary startup must retain receipt"
  assert_equals env-session "$(cat "$home/state/.lock-session")" "ordinary startup publishes trusted sidecar"
  before=$(snapshot "$home")
  out=$(in_claude_session "$home" env-session '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=0" "receipt-aware recheck must succeed"
  assert_equals "$before" "$(snapshot "$home")" "same-session recheck preserves pair"
  out=$(receipt_env_op "$home" release "$receipt")
  assert_contains "$out" "rc=0" "receipt-aware ordinary release must succeed"
  assert_equals "lock=<absent> session=<absent>" "$(snapshot "$home")" "receipt-aware release clears pair"
  out=$(receipt_env_op "$home" '' "$receipt")
  assert_contains "$out" "rc=74" "receipt-aware ordinary acquire must not reclaim absent lock"
  assert_equals "lock=<absent> session=<absent>" "$(snapshot "$home")" "missing receipt cannot recreate pair"
  pass "receipt environment preserves claim and trusted session across ordinary startup/rechecks/release"
}

test_receipt_environment_refuses_replacement_foreign_and_invalid() {
  local home old fresh before op out receipt holder
  home=$(new_home receipt-env-refusals)
  old=$(reserve "$home")
  out=$(release "$home" pocock)
  assert_contains "$out" "rc=0" "setup release"
  fresh=$(reserve "$home")
  [ "$old" != "$fresh" ] || fail "new claim reused the receipt"
  printf '%s\n' preserved-session > "$home/state/.lock-session"
  before=$(snapshot "$home")
  for op in '' release; do
    for receipt in "$old" invalid "$fresh"; do
      holder=pocock
      [ "$receipt" != "$fresh" ] || holder=foreign
      out=$(receipt_env_op "$home" "$op" "$receipt" "$holder")
      if [ "$receipt" = invalid ]; then
        assert_contains "$out" "rc=64" "invalid environment receipt must refuse"
      else
        assert_contains "$out" "rc=74" "stale or foreign environment receipt must refuse"
      fi
      assert_equals "$before" "$(snapshot "$home")" "environment receipt refusal changes nothing"
    done
  done
  out=$(in_home "$home" '"$LOCK_SH" adopt "$FM_LOCK_RECEIPT"; printf "rc=%s\n" "$?"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$fresh" 2>&1)
  assert_contains "$out" "rc=64" "receipt-aware operations take no argument but release"
  assert_equals "$before" "$(snapshot "$home")" "refused argument changes nothing"
  pass "receipt-aware ordinary acquire/release protect replacement and foreign claims"
}

test_receipt_publication_failure_restores_both_sidecars() {
  local home bin before out
  home=$(new_home receipt-rollback)
  printf '%s\n' previous-session > "$home/state/.lock-session"
  printf '%s\n' previous-receipt > "$home/state/.lock-receipt"
  before=$(snapshot "$home")
  bin=$(fm_fakebin "$home/bin")
  cat > "$bin/mktemp" <<EOF
#!/usr/bin/env bash
case "\$*" in *.lock-receipt.*) exit 1 ;; esac
exec $(command -v mktemp) "\$@"
EOF
  chmod +x "$bin/mktemp"
  out=$(in_home "$home" '"$LOCK_SH" reserve --absent-only; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock PATH="$bin:$PATH" 2>&1)
  assert_contains "$out" "rc=1" "receipt publication I/O failure has distinct exit"
  assert_equals "$before" "$(snapshot "$home")" "failed reservation restores trusted and receipt sidecars"
  [ ! -e "$home/state/.lock-session.prev" ] && [ ! -e "$home/state/.lock-receipt.prev" ] || fail "rollback retained backup files"
  out=$(in_claude_session "$home" launcher-session '"$LOCK_SH" reserve --absent-only' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=0" "retry reservation under trusted launcher succeeds"
  [ ! -e "$home/state/.lock-session" ] || fail "reservation published launcher identity instead of clearing it"
  pass "failed reservation restores both sidecars; trusted launcher is never credited as adopted session"
}

# Observe a legacy claim before invoking the conditional CLI. Keep the public
# file identity, not a holder-only observation that a new claim can reuse.
legacy_identity() {  # <home> -> dev:ino:ctime_ns:mtime_ns:size
  python3 - "$1/state/.lock" <<'PY'
import os
import sys
s = os.lstat(sys.argv[1])
print(f"{s.st_dev}:{s.st_ino}:{s.st_ctime_ns}:{s.st_mtime_ns}:{s.st_size}")
PY
}

legacy_handoff() {  # <home> <observed identity> [holder] -> output plus rc=N
  in_home "$1" '"$LOCK_SH" handoff-legacy --expect-file "$IDENTITY"; printf "rc=%s\n" "$?"' \
    FM_LOCK_HOLDER="${3:-pocock}" IDENTITY="$2" 2>&1
}

test_legacy_handoff_reserves_the_unchanged_claim_for_receipt_adoption() {
  local home identity out receipt
  home=$(new_home legacy-handoff)
  out=$(in_claude_session "$home" old-session '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=0" "legacy setup must succeed"
  identity=$(legacy_identity "$home")
  out=$(legacy_handoff "$home" "$identity")
  assert_contains "$out" "rc=0" "unchanged legacy claim must hand off"
  receipt=${out%$'\nrc=0'}
  [[ "$receipt" =~ ^v1:[0-9a-f]{32}$ ]] || fail "handoff stdout must be exactly one receipt: $out"
  [ ! -e "$home/state/.lock-session" ] || fail "handoff retained old session identity"
  assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" "handoff stores its receipt"
  assert_equals "lock: held by pocock" "$(status_of "$home")" "handoff never frees the holder"
  out=$(in_claude_session "$home" replacement-session '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=0" "replacement can adopt the returned receipt"
  assert_equals replacement-session "$(cat "$home/state/.lock-session")" "replacement owns the trusted sidecar"
  out=$(receipt_env_op "$home" release "$receipt")
  assert_contains "$out" "rc=0" "replacement can release with the returned receipt"
  pass "unchanged legacy claim hands off without a release/reserve gap and supports receipt adoption"
}

test_legacy_handoff_refuses_intervening_release_and_reserve() {
  local home identity fresh before out
  home=$(new_home legacy-release-race)
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "legacy setup must succeed"
  identity=$(legacy_identity "$home")
  out=$(release "$home" pocock)
  assert_contains "$out" "rc=0" "cooperative intervening release must succeed"
  fresh=$(reserve "$home")
  printf 'new-session\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(legacy_handoff "$home" "$identity")
  assert_contains "$out" "rc=74" "stale observation must not hand off the fresh reservation"
  assert_equals "$before" "$(snapshot "$home")" "the intervening claim and sidecars must survive unchanged"
  out=$(receipt_env_op "$home" '' "$fresh")
  assert_contains "$out" "rc=0" "fresh claim remains adoptable by its original receipt"
  pass "release plus reserve between observation and legacy handoff is refused without deleting the new claim"
}

test_legacy_handoff_refuses_changed_identity_content_and_unsafe_paths() {
  local home kind identity before out
  for kind in receipt dangling-receipt receipt-directory missing foreign content newline rewrite inode symlink dangling directory fifo hardlink session-symlink session-directory; do
    home=$(new_home "legacy-refuse-$kind")
    out=$(claim "$home" pocock)
    assert_contains "$out" "rc=0" "legacy setup must succeed"
    identity=$(legacy_identity "$home")
    case "$kind" in
      receipt) printf 'v1:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > "$home/state/.lock-receipt" ;;
      dangling-receipt) ln -s "$home/missing" "$home/state/.lock-receipt" ;;
      receipt-directory) mkdir "$home/state/.lock-receipt" ;;
      missing) rm "$home/state/.lock" ;;
      foreign) printf 'holder:foreign\n' > "$home/state/.lock" ;;
      content) printf 'holder:pocock\nextra\n' > "$home/state/.lock" ;;
      newline) printf 'holder:pocock\n\n' > "$home/state/.lock" ;;
      rewrite) out=$(claim "$home" pocock); assert_contains "$out" "rc=0" "same-name rewrite must succeed" ;;
      inode)
        # Keep the observed inode allocated so the replacement cannot reuse it.
        mv "$home/state/.lock" "$home/observed"
        printf 'holder:pocock\n' > "$home/state/.lock"
        ;;
      symlink|dangling|directory|fifo)
        rm "$home/state/.lock"
        case "$kind" in
          symlink) printf 'holder:pocock\n' > "$home/target"; ln -s "$home/target" "$home/state/.lock" ;;
          dangling) ln -s "$home/missing" "$home/state/.lock" ;;
          directory) mkdir "$home/state/.lock" ;;
          fifo) mkfifo "$home/state/.lock" ;;
        esac
        ;;
      hardlink) ln "$home/state/.lock" "$home/alias" ;;
      session-symlink) printf 'protected\n' > "$home/target"; ln -s "$home/target" "$home/state/.lock-session" ;;
      session-directory) mkdir "$home/state/.lock-session" ;;
    esac
    # For content/path cases supply the current stat: the refusal must not be
    # attributable only to stale metadata. Rewrite/inode retain the old stat.
    case "$kind" in
      missing|rewrite|inode) ;;
      *) identity=$(legacy_identity "$home") ;;
    esac
    if [ "$kind" = fifo ]; then
      before=fifo
    else
      before=$(snapshot "$home")
    fi
    out=$(legacy_handoff "$home" "$identity")
    assert_contains "$out" "rc=74" "legacy handoff must refuse $kind"
    if [ "$kind" = fifo ]; then
      [ -p "$home/state/.lock" ] || fail "refusal removed fifo"
    else
      assert_equals "$before" "$(snapshot "$home")" "$kind refusal changes nothing"
    fi
    case "$kind" in
      symlink|dangling) [ -L "$home/state/.lock" ] || fail "refusal removed symlink" ;;
      directory) [ -d "$home/state/.lock" ] || fail "refusal removed directory" ;;
      hardlink) [ "$home/state/.lock" -ef "$home/alias" ] || fail "refusal replaced hardlink" ;;
    esac
  done
  pass "legacy handoff refuses receipts, changed identity/content and unsafe claim pathnames"
}

test_legacy_handoff_uses_existing_mutex_and_rejects_bad_arguments() {
  local home identity before out form
  home=$(new_home legacy-mutex)
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "legacy setup must succeed"
  identity=$(legacy_identity "$home")
  before=$(snapshot "$home")
  hold_claim_mutex "$home" 0
  out=$(legacy_handoff "$home" "$identity")
  : > "$home/state/release-mutex"
  wait "$MUTEX_HOLDER" || fail "mutex fixture failed"
  assert_contains "$out" "rc=75" "legacy handoff must refuse the ordinary claim mutex without waiting"
  assert_equals "$before" "$(snapshot "$home")" "busy handoff changes nothing"
  out=$(legacy_handoff "$home" "$identity" foreign)
  assert_contains "$out" "rc=74" "foreign holder must refuse"
  for form in '' '--expect-file' '--expect-file bad' "--wrong $identity" "--expect-file $identity extra"; do
    out=$(in_home "$home" '"$LOCK_SH" handoff-legacy $FORM; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FORM="$form" 2>&1)
    assert_contains "$out" "rc=64" "bad handoff arguments must refuse"
  done
  out=$(legacy_handoff "$home" "$identity" 'bad/name')
  assert_contains "$out" "rc=64" "invalid holder must refuse"
  out=$(in_home "$home" '"$LOCK_SH" handoff-legacy --expect-file "$IDENTITY"; printf "rc=%s\n" "$?"' IDENTITY="$identity" 2>&1)
  assert_contains "$out" "rc=64" "missing holder must refuse"
  out=$(in_home "$home" '"$LOCK_SH" handoff-legacy --expect-file "$IDENTITY"; printf "rc=%s\n" "$?"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT=v1:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa IDENTITY="$identity" 2>&1)
  assert_contains "$out" "rc=64" "legacy operation must not accept receipt environment"
  assert_equals "$before" "$(snapshot "$home")" "argument and holder refusals change nothing"
  out=$(legacy_handoff "$home" "$identity")
  assert_contains "$out" "rc=0" "unchanged observation still hands off after mutex release"
  pass "legacy handoff shares the ordinary mutex and distinguishes busy, mismatch and usage errors"
}

test_receipt_handoff_rotates_claim_and_refuses_mismatch_unsafe_and_helm() {
  local home r1 r2 before out kind
  home=$(new_home receipt-handoff)
  r1=$(reserve "$home")
  out=$(in_claude_session "$home" sess-1 '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$r1" 2>&1)
  assert_contains "$out" "rc=0" "initial receipt adoption must succeed"
  assert_equals sess-1 "$(cat "$home/state/.lock-session")" "session sidecar recorded before rotation"

  # Valid rotation: prints fresh receipt, clears .lock-session, invalidates r1.
  out=$(in_home "$home" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$r1" 2>&1)
  assert_contains "$out" "rc=0" "matching handoff-receipt must succeed: $out"
  r2=${out%$'\nrc=0'}
  [[ "$r2" =~ ^v1:[0-9a-f]{32}$ ]] || fail "handoff-receipt stdout must be one v1 receipt: $out"
  [ "$r2" != "$r1" ] || fail "handoff-receipt must mint a fresh receipt"
  [ ! -e "$home/state/.lock-session" ] || fail "handoff-receipt must clear old trusted session"
  assert_equals "$r2" "$(cat "$home/state/.lock-receipt")" "handoff-receipt stores rotated receipt"
  assert_equals "lock: held by pocock" "$(status_of "$home")" "holder stays claimed without gap"

  # Old receipt is now refused; new receipt adopts cleanly.
  out=$(in_claude_session "$home" sess-old '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$r1" 2>&1)
  assert_contains "$out" "rc=74" "superseded receipt must be refused"
  out=$(in_claude_session "$home" sess-2 '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$r2" 2>&1)
  assert_contains "$out" "rc=0" "new receipt must adopt cleanly"

  # Bad args / missing or malformed receipt -> 64.
  before=$(snapshot "$home")
  out=$(in_home "$home" '"$LOCK_SH" handoff-receipt extra; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$r2" 2>&1)
  assert_contains "$out" "rc=64" "extra arg must refuse with 64"
  out=$(in_home "$home" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=64" "missing FM_LOCK_RECEIPT must refuse with 64"
  out=$(in_home "$home" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT=bad 2>&1)
  assert_contains "$out" "rc=64" "malformed FM_LOCK_RECEIPT must refuse with 64"
  assert_equals "$before" "$(snapshot "$home")" "usage refusals change nothing"

  # Busy claim mutex -> 75 without waiting.
  hold_claim_mutex "$home" 0
  out=$(in_home "$home" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$r2" 2>&1)
  : > "$home/state/release-mutex"
  wait "$MUTEX_HOLDER" || fail "mutex fixture failed"
  assert_contains "$out" "rc=75" "busy mutex must refuse with 75"
  assert_equals "$before" "$(snapshot "$home")" "busy refusal changes nothing"

  # Mismatch, foreign holder, missing receipt, unsafe symlinks, and .helm -> 74.
  for kind in wrong-receipt foreign missing-receipt receipt-symlink lock-symlink hardlink helm; do
    local khome kr kbefore kout
    khome=$(new_home "rh-$kind")
    kr=$(reserve "$khome")
    case "$kind" in
      wrong-receipt)
        kbefore=$(snapshot "$khome")
        kout=$(in_home "$khome" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT=v1:00000000000000000000000000000000 2>&1)
        ;;
      foreign)
        kbefore=$(snapshot "$khome")
        kout=$(in_home "$khome" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=other FM_LOCK_RECEIPT="$kr" 2>&1)
        ;;
      missing-receipt)
        rm -f "$khome/state/.lock-receipt"
        kbefore=$(snapshot "$khome")
        kout=$(in_home "$khome" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$kr" 2>&1)
        ;;
      receipt-symlink)
        mv "$khome/state/.lock-receipt" "$khome/rtarget"
        ln -s "$khome/rtarget" "$khome/state/.lock-receipt"
        kbefore=$(snapshot "$khome")
        kout=$(in_home "$khome" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$kr" 2>&1)
        ;;
      lock-symlink)
        mv "$khome/state/.lock" "$khome/ltarget"
        ln -s "$khome/ltarget" "$khome/state/.lock"
        kbefore=$(snapshot "$khome")
        kout=$(in_home "$khome" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$kr" 2>&1)
        ;;
      hardlink)
        ln "$khome/state/.lock-receipt" "$khome/ralias"
        kbefore=$(snapshot "$khome")
        kout=$(in_home "$khome" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$kr" 2>&1)
        ;;
      helm)
        : > "$khome/state/.helm"
        kbefore=$(snapshot "$khome")
        kout=$(in_home "$khome" '"$LOCK_SH" handoff-receipt; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$kr" 2>&1)
        ;;
    esac
    assert_contains "$kout" "rc=74" "handoff-receipt must refuse $kind with 74: $kout"
    assert_equals "$kbefore" "$(snapshot "$khome")" "refused $kind handoff-receipt changes nothing"
  done
  pass "receipt handoff rotates claim cleanly and refuses mismatch, busy, usage, unsafe paths, and helm homes"
}

start_live_main() {  # <home> <ready-file> [extra args before --] [env assignments...]
  local pid
  pid=$(fm_start_live_py_claude "$PY_CLAUDE" "$@")
  OWNER_PIDS+=("$pid")
  printf '%s\n' "$pid"
}

in_py_claude_session() {  # <home> <session-id> <command> [env assignments...]
  local home=$1 id=$2 command=$3
  shift 3
  fm_in_py_claude_session "$PY_CLAUDE" "$home" "$id" "$command" LOCK_SH="$LOCK_SH" LIB="$LIB" PY_CLAUDE="$PY_CLAUDE" "$@"
}

test_receipt_readopts_absent_receipt_for_sole_main_and_refuses_second_main() {
  local home other_home receipt out before main1_pid helper_pid worker_pid sm_pid print_pid orphan_mcp_pid orphan_claude_dir_mcp_pid spaced_bin spaced_pid dot_bin dot_pid prefix_bin prefix_pid legacy_home
  home=$(new_home receipt-readopt)
  other_home=$(new_home receipt-readopt-other)
  receipt=$(reserve "$home")

  # Initial receipt-carrying acquisition succeeds.
  out=$(in_py_claude_session "$home" sess-1 '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=0" "initial receipt-carrying acquire must succeed"
  assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" "initial receipt must be recorded"

  # A receipt-less ordinary acquire removes state/.lock-receipt while no live
  # main is running.
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "receipt-less ordinary acquire with no live main must succeed"
  [ ! -e "$home/state/.lock-receipt" ] || fail "setup ordinary acquire must remove .lock-receipt"

  # Release with an invalidated receipt must STILL refuse even with no other main.
  before=$(snapshot "$home")
  out=$(receipt_env_op "$home" release "$receipt")
  assert_contains "$out" "rc=74" "release with absent .lock-receipt must still refuse"
  assert_equals "$before" "$(snapshot "$home")" "refused release must change nothing"

  # Non-competing live processes for the home must NOT block re-adoption:
  # background bash helper, crewmate worker (FM_TASK_ID set), secondmate
  # (different FM_HOME), ad-hoc claude -p helper, AND leftover/orphaned
  # Python MCP servers under .claude/plugins/mcp/ (including a nested folder
  # literally named claude/) running OUTSIDE the sole main's ancestry.
  mkdir -p "$home/.claude/plugins/mcp/claude"
  printf 'import time\nwhile True:\n    time.sleep(1)\n' > "$home/.claude/plugins/mcp/server.py"
  printf 'import time\nwhile True:\n    time.sleep(1)\n' > "$home/.claude/plugins/mcp/claude/server.py"
  env -u FM_LOCK_RECEIPT -u FM_TASK_ID FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_LOCK_HOLDER=pocock bash -c 'while :; do sleep 1; done' >/dev/null 2>&1 &
  helper_pid=$!
  OWNER_PIDS+=("$helper_pid")
  env -u FM_LOCK_RECEIPT -u FM_TASK_ID FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_LOCK_HOLDER=pocock python3 "$home/.claude/plugins/mcp/server.py" >/dev/null 2>&1 &
  orphan_mcp_pid=$!
  OWNER_PIDS+=("$orphan_mcp_pid")
  env -u FM_LOCK_RECEIPT -u FM_TASK_ID FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_LOCK_HOLDER=pocock python3 "$home/.claude/plugins/mcp/claude/server.py" >/dev/null 2>&1 &
  orphan_claude_dir_mcp_pid=$!
  OWNER_PIDS+=("$orphan_claude_dir_mcp_pid")
  worker_pid=$(start_live_main "$home" "$home/worker.ready" -- FM_TASK_ID=worker-1)
  sm_pid=$(start_live_main "$other_home" "$other_home/sm.ready" -- FM_LOCK_HOLDER=pocock)
  print_pid=$(start_live_main "$home" "$home/print.ready" -p -- FM_LOCK_HOLDER=pocock)

  # Verify the shared harness classifier directly rejects dot-config MCP helpers
  # (including .claude/plugins/mcp/claude/server.py and .claude/plugins/mcp/claude.py)
  # and inline code while still accepting real harness script paths, including
  # paths with spaces and harnesses installed under ~/.claude/local/.
  bash -c '
    . "$1"
    ! fm_harness_process_matches python3 "python3 $2/.claude/plugins/mcp/server.py" python3 "$2/.claude/plugins/mcp/server.py" || exit 11
    ! fm_harness_process_matches python3 "python3 $2/.claude/plugins/mcp/claude/server.py" python3 "$2/.claude/plugins/mcp/claude/server.py" || exit 20
    ! fm_harness_process_matches python3 "python3 $2/.claude/plugins/mcp/claude.py" python3 "$2/.claude/plugins/mcp/claude.py" || exit 21
    ! fm_harness_process_matches node "node /Users/x/.claude/plugins/cache/server.js" node "/Users/x/.claude/plugins/cache/server.js" || exit 12
    ! fm_harness_process_matches python3 "python3 -c import_claude" python3 "" || exit 13
    fm_harness_process_matches python3 "python3 $3" python3 "$3" || exit 14
    fm_harness_process_matches node "node /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js" node "/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js" || exit 15
    [ "$FM_HARNESS_IS_CLAUDE" -eq 1 ] || exit 16
    fm_harness_process_matches python3 "python3 $2/space dir/claude.py" python3 "$2/space dir/claude.py" || exit 17
    fm_harness_process_matches python3 "python3 $2/space dir/claude.py" || exit 18
    fm_harness_process_matches python3 "python3 $2/.claude/local/claude" python3 "$2/.claude/local/claude" || exit 19
  ' _ "$LIB" "$home" "$PY_CLAUDE" || fail "fm_harness_process_matches bare-interpreter boundary failed"

  # Sole live main with both orphaned outside-ancestry MCP servers (including
  # .claude/plugins/mcp/claude/server.py) AND an active child MCP server must
  # STILL re-adopt its receipt.
  out=$(in_py_claude_session "$home" sess-2 \
    'python3 "$FM_HOME/.claude/plugins/mcp/server.py" >/dev/null 2>&1 & mcp=$!; trap "kill $mcp 2>/dev/null || true; wait $mcp 2>/dev/null || true" EXIT; "$LOCK_SH"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=0" "sole live main (with child and orphaned MCP helpers) must re-adopt its absent receipt"
  assert_equals "holder:pocock" "$(cat "$home/state/.lock")" "re-adoption keeps holder line"
  assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" "re-adoption restores receipt sidecar"
  assert_equals "sess-2" "$(cat "$home/state/.lock-session")" "re-adoption publishes live session"

  fm_stop_fixture_pid "$helper_pid"
  fm_stop_fixture_pid "$orphan_mcp_pid"
  fm_stop_fixture_pid "$orphan_claude_dir_mcp_pid"
  fm_stop_fixture_pid "$worker_pid"
  fm_stop_fixture_pid "$sm_pid"
  fm_stop_fixture_pid "$print_pid"

  # Now remove .lock-receipt again and start ANOTHER live main holding the home:
  # BOTH a receipt-carrying second live main (rc=74) AND a receipt-less second
  # live main or external caller (rc=1) must be REFUSED.
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "setup receipt-less claim before live main 1"
  main1_pid=$(start_live_main "$home" "$home/main1.ready" -- FM_LOCK_HOLDER=pocock)
  printf 'main1-session\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(in_py_claude_session "$home" main2-session '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=74" "second live main with receipt must be refused when another live main holds the home"
  assert_equals "$before" "$(snapshot "$home")" "refused receipt second live main must change nothing"

  out=$(in_py_claude_session "$home" main2-receiptless '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=1" "second live main without receipt must be refused even when .lock-receipt is absent"
  assert_equals "$before" "$(snapshot "$home")" "refused receipt-less second live main must change nothing"

  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=1" "external receipt-less caller must be refused while live main holds the home"
  assert_equals "$before" "$(snapshot "$home")" "refused external receipt-less caller must change nothing"
  fm_stop_fixture_pid "$main1_pid"

  # Live main running from a script path containing spaces must still be detected
  # and refuse competing acquires.
  spaced_bin="$home/space dir/claude.py"
  fm_make_py_claude_standin "$spaced_bin"
  spaced_pid=$(fm_start_live_py_claude "$spaced_bin" "$home" "$home/spaced.ready" -- FM_LOCK_HOLDER=pocock)
  OWNER_PIDS+=("$spaced_pid")
  printf 'spaced-main-session\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(in_py_claude_session "$home" main2-vs-spaced '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=74" "live main at spaced path must refuse competing receipt acquire"
  assert_equals "$before" "$(snapshot "$home")" "refused acquire against spaced-path main changes nothing"
  out=$(in_py_claude_session "$home" main2-vs-spaced-plain '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=1" "live main at spaced path must refuse competing receipt-less acquire"
  assert_equals "$before" "$(snapshot "$home")" "refused plain acquire against spaced-path main changes nothing"
  fm_stop_fixture_pid "$spaced_pid"

  # Live main running from a spaced path whose leading prefix ALSO exists as a
  # directory (prefix/ + prefix dir/claude.py) must stay alive under the flat
  # fm_harness_pid_alive fallback and refuse legacy numeric-PID takeover.
  mkdir -p "$home/prefix"
  prefix_bin="$home/prefix dir/claude.py"
  fm_make_py_claude_standin "$prefix_bin"
  legacy_home=$(new_home receipt-legacy-prefix)
  prefix_pid=$(fm_start_live_py_claude "$prefix_bin" "$legacy_home" "$legacy_home/prefix.ready" -- FM_LOCK_HOLDER=pocock)
  OWNER_PIDS+=("$prefix_pid")
  bash -c '. "$1"; fm_harness_pid_alive "$2"' _ "$LIB" "$prefix_pid" \
    || fail "fm_harness_pid_alive must recognize spaced script path even when an earlier directory prefix exists"
  printf '%s\n' "$prefix_pid" > "$legacy_home/state/.lock"
  before=$(snapshot "$legacy_home")
  out=$(claim "$legacy_home" pocock)
  fm_stop_fixture_pid "$prefix_pid"
  assert_contains "$out" "rc=1" "legacy numeric PID lock must refuse takeover while spaced-path owner with directory prefix lives"
  assert_equals "$before" "$(snapshot "$legacy_home")" "refused legacy takeover must change nothing"

  # Live main installed under .claude/local/claude (Claude Code's local install
  # layout) must still be detected and refuse competing acquires.
  dot_bin="$home/.claude/local/claude"
  fm_make_py_claude_standin "$dot_bin"
  dot_pid=$(fm_start_live_py_claude "$dot_bin" "$home" "$home/dotlocal.ready" -- FM_LOCK_HOLDER=pocock)
  OWNER_PIDS+=("$dot_pid")
  printf 'dotlocal-main-session\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(in_py_claude_session "$home" main2-vs-dotlocal '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=74" "live main under .claude/local/claude must refuse competing receipt acquire"
  assert_equals "$before" "$(snapshot "$home")" "refused acquire against .claude/local/claude main changes nothing"
  out=$(in_py_claude_session "$home" main2-vs-dotlocal-plain '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=1" "live main under .claude/local/claude must refuse competing receipt-less acquire"
  assert_equals "$before" "$(snapshot "$home")" "refused plain acquire against .claude/local/claude main changes nothing"
  fm_stop_fixture_pid "$dot_pid"

  # Nested second live main launched BENEATH still-live main1 (with distinct
  # session id and absent .lock-receipt) must ALSO be refused — ancestry must
  # exempt only the innermost live main, never an outer live main.
  printf 'main1-nested-session\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(in_py_claude_session "$home" main1-nested-session \
    'CLAUDE_CODE_SESSION_ID=main2-nested "$PY_CLAUDE" -c "\"\$LOCK_SH\""' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=74" "nested main2 beneath live main1 must be refused receipt re-adoption"
  assert_equals "$before" "$(snapshot "$home")" "refused nested main2 with receipt must change nothing"

  out=$(in_py_claude_session "$home" main1-nested-session \
    'CLAUDE_CODE_SESSION_ID=main2-nested "$PY_CLAUDE" -c "\"\$LOCK_SH\""' \
    FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=1" "nested main2 beneath live main1 must be refused receipt-less acquire"
  assert_equals "$before" "$(snapshot "$home")" "refused nested main2 without receipt must change nothing"

  # Unsafe .lock-receipt pathnames (symlink/directory) must still refuse even with no other main.
  ln -s "$home/missing" "$home/state/.lock-receipt"
  before=$(snapshot "$home")
  out=$(in_py_claude_session "$home" sess-3 '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=74" "dangling symlink .lock-receipt must refuse"
  assert_equals "$before" "$(snapshot "$home")" "dangling symlink refusal must change nothing"
  rm -f "$home/state/.lock-receipt"

  pass "sole live main re-adopts absent receipt while sibling/nested second mains, receipt-less competitors, release, and unsafe paths stay refused"
}

test_receiptless_acquire_refuses_while_live_receipt_holder_runs() {
  local home receipt out before main1_pid
  home=$(new_home receiptless-vs-live)
  receipt=$(reserve "$home")
  main1_pid=$(start_live_main "$home" "$home/main1.ready" -- FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt")
  printf 'live-main-1\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")

  # External receipt-less ordinary acquire must be refused while live main 1 holds the receipt.
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=1" "external receipt-less acquire must be refused while a live receipt holder runs"
  assert_contains "$out" "main is held by pocock" "refusal must identify the holder"
  assert_equals "$before" "$(snapshot "$home")" "refused external receipt-less acquire must keep receipt and session"

  # A second live main without FM_LOCK_RECEIPT must also be refused.
  out=$(in_py_claude_session "$home" second-main '"$LOCK_SH"' FM_LOCK_HOLDER=pocock 2>&1)
  assert_contains "$out" "rc=1" "second live main without receipt must be refused"
  assert_equals "$before" "$(snapshot "$home")" "refused second live main must change nothing"

  # Once main 1 exits, an ordinary receipt-less acquire may take over and clear the receipt.
  fm_stop_fixture_pid "$main1_pid"
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "receipt-less acquire must succeed once the prior receipt holder has exited"
  [ ! -e "$home/state/.lock-receipt" ] || fail "receipt-less acquire after holder exit must clear stale receipt"

  # Inside a sole live main's own ancestry, env -u FM_LOCK_RECEIPT still succeeds
  # and the next receipt-carrying check re-adopts its receipt.
  out=$(in_py_claude_session "$home" sole-session \
    '"$LOCK_SH" && env -u FM_LOCK_RECEIPT "$LOCK_SH" && [ ! -e "$FM_HOME/state/.lock-receipt" ] && "$LOCK_SH"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=0" "sole live main can run env -u FM_LOCK_RECEIPT and re-adopt on next check"
  assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" "sole live main re-adopted its receipt"
  assert_equals "sole-session" "$(cat "$home/state/.lock-session")" "sole live main kept its trusted session"
  pass "external receipt-less acquire refuses while a live receipt holder runs and succeeds after exit"
}

test_receipt_readopt_fails_closed_on_inspection_error_and_rolls_back_on_io_error() {
  local home receipt bin before out main1_pid
  home=$(new_home receipt-failclosed)
  receipt=$(reserve "$home")
  bin=$(fm_fakebin "$home/bin")

  # 0. A broken ps on PATH must NOT allow a competing acquire to bypass
  #    live-main detection (kernel inspection does not depend on per-PID ps).
  cat > "$bin/ps" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "$bin/ps"
  main1_pid=$(start_live_main "$home" "$home/main1.ready" -- FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt")
  printf 'protected-session\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(in_home "$home" '"$LOCK_SH"; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock PATH="$bin:$PATH" 2>&1)
  assert_contains "$out" "rc=1" "broken ps must not bypass live-main refusal on receipt-less acquire"
  assert_equals "$before" "$(snapshot "$home")" "refused acquire with broken ps changes nothing"
  fm_stop_fixture_pid "$main1_pid"
  rm -f "$bin/ps"

  # 1. With .lock-receipt present, failing kernel inspector (python3 exit 1)
  #    must fail closed on receipt-less acquire.
  cat > "$bin/python3" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "$bin/python3"
  before=$(snapshot "$home")
  out=$(in_home "$home" '"$LOCK_SH"; printf "rc=%s\n" "$?"' FM_LOCK_HOLDER=pocock PATH="$bin:$PATH" 2>&1)
  assert_contains "$out" "rc=1" "receipt-less acquire must fail closed when kernel inspection fails"
  assert_equals "$before" "$(snapshot "$home")" "fail-closed receipt-less acquire changes nothing"

  # 2. With .lock-receipt absent, failing kernel inspector must fail closed on
  #    receipt-carrying re-adoption.
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "setup receipt-less claim"
  printf 'previous-session\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(in_py_claude_session "$home" new-session '"$LOCK_SH"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" PATH="$bin:$PATH" 2>&1)
  assert_contains "$out" "rc=74" "receipt re-adoption must fail closed when kernel inspection fails"
  assert_equals "$before" "$(snapshot "$home")" "fail-closed re-adoption changes nothing"

  # 2b. Empty inspector output (exit 0, missing END sentinel) must also fail closed.
  cat > "$bin/python3" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$bin/python3"
  out=$(in_py_claude_session "$home" new-session '"$LOCK_SH"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" PATH="$bin:$PATH" 2>&1)
  assert_contains "$out" "rc=74" "receipt re-adoption must fail closed when inspector returns empty output"
  assert_equals "$before" "$(snapshot "$home")" "fail-closed empty-output re-adoption changes nothing"

  # 3. I/O failure publishing .lock-receipt during re-adoption rolls back .lock-session.
  rm -f "$bin/python3"
  cat > "$bin/mktemp" <<EOF
#!/usr/bin/env bash
case "\$*" in *.lock-receipt.*) exit 1 ;; esac
exec $(command -v mktemp) "\$@"
EOF
  chmod +x "$bin/mktemp"
  before=$(snapshot "$home")
  out=$(in_py_claude_session "$home" new-session '"$LOCK_SH"' \
    FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" PATH="$bin:$PATH" 2>&1)
  assert_contains "$out" "rc=1" "re-adoption receipt I/O failure must exit 1"
  assert_equals "$before" "$(snapshot "$home")" "failed re-adoption restores prior session and leaves receipt absent"
  [ ! -e "$home/state/.lock-session.prev" ] && [ ! -e "$home/state/.lock-receipt.prev" ] \
    || fail "re-adoption rollback retained backup files"
  pass "re-adoption and live-main guard fail closed on inspection errors, resist broken ps, and roll back on receipt I/O error"
}

test_process_group_cleanup_kills_term_ignoring_descendant_and_reports_survivors() {
  local work ready pgid child_pid child_stat err_out rc
  work=$(new_home pg-cleanup)
  ready="$work/pg.ready"

  # 1. Launcher exits immediately on SIGTERM while a child in the same process
  #    group ignores SIGTERM: fm_stop_process_group must still escalate to
  #    SIGKILL and terminate the surviving child.
  python3 - "$ready" <<'PY' >/dev/null 2>&1 &
import os, signal, subprocess, sys, time
os.setsid()
child = subprocess.Popen([
    sys.executable, '-c',
    'import os, signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); '
    'open(r"""' + sys.argv[1] + '.child""", "w").write(str(os.getpid()) + "\\n"); '
    'time.sleep(60)',
])
for _ in range(100):
    if os.path.exists(sys.argv[1] + '.child'):
        break
    time.sleep(0.05)
if not os.path.exists(sys.argv[1] + '.child') or child.poll() is not None:
    sys.exit(2)
with open(sys.argv[1], 'w') as fh:
    fh.write(f'{os.getpid()} {child.pid}\n')
signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
time.sleep(60)
PY
  pgid=$!
  OWNER_PIDS+=("$pgid")
  local i=0
  while [ "$i" -lt 100 ] && [ ! -f "$ready" ]; do sleep 0.05; i=$((i + 1)); done
  [ -f "$ready" ] || fail "process-group cleanup fixture never became ready"
  [ -f "$ready.child" ] || fail "term-ignoring child never wrote ready file"
  child_pid=$(awk '{print $2}' "$ready")
  assert_equals "$child_pid" "$(tr -d ' \n' < "$ready.child")" "ready.child must record the live descendant pid"
  child_stat=$(LC_ALL=C ps -o stat= -p "$child_pid" 2>/dev/null | tr -d ' \t') || child_stat=''
  case "$child_stat" in
    ''|Z*) fail "term-ignoring child is not alive and non-zombie before cleanup (pid=$child_pid stat=$child_stat)" ;;
  esac
  fm_stop_process_group "$pgid" || fail "fm_stop_process_group failed to terminate process group with TERM-ignoring child"
  if kill -0 "$child_pid" 2>/dev/null; then
    kill -KILL "$child_pid" 2>/dev/null || true
    fail "TERM-ignoring descendant survived fm_stop_process_group after launcher exited on SIGTERM"
  fi

  # 2. When a member still survives after escalation, fm_stop_process_group must
  #    fail non-zero and report the cleanup failure on stderr.
  python3 - "$ready.2" <<'PY' >/dev/null 2>&1 &
import os, sys, time
os.setsid()
with open(sys.argv[1], 'w') as fh:
    fh.write(str(os.getpid()) + '\n')
time.sleep(60)
PY
  pgid=$!
  OWNER_PIDS+=("$pgid")
  i=0
  while [ "$i" -lt 100 ] && [ ! -f "$ready.2" ]; do sleep 0.05; i=$((i + 1)); done
  [ -f "$ready.2" ] || fail "survivor-reporting fixture never became ready"
  rc=0
  err_out=$(bash -c '
    . "$1"
    kill() {
      case "$1" in
        -0) builtin kill "$@" ;;
        *) return 0 ;;
      esac
    }
    fm_stop_process_group "$2"
  ' _ "$ROOT/tests/lib.sh" "$pgid" 2>&1) || rc=$?
  fm_stop_process_group "$pgid" || fail "cleanup of survivor-reporting fixture failed"
  [ "$rc" -ne 0 ] || fail "fm_stop_process_group must fail non-zero when a process-group member survives"
  assert_contains "$err_out" "cleanup failed to terminate process group" "fm_stop_process_group must report survivor failure"
  pass "fm_stop_process_group kills TERM-ignoring descendants after launcher exit and fails loudly on survivors"
}

test_uninspectable_unrelated_processes_do_not_block_lock_while_live_mains_still_refuse() {
  local home receipt out before pid main_pid tmp_cwd
  home=$(new_home uninspectable-proc)
  receipt=$(reserve "$home")
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "setup receipt-less claim must succeed"
  [ ! -e "$home/state/.lock-receipt" ] || fail "setup claim must leave .lock-receipt absent"

  # Helper: wait for a fixture ready file with a bounded iteration poll.
  wait_ready() {
    local ready=$1 n=0
    while [ "$n" -lt 100 ] && [ ! -f "$ready" ]; do
      sleep 0.05
      n=$((n + 1))
    done
    [ -f "$ready" ] || fail "fixture never became ready ($ready)"
  }

  # 1. Portable guard: a real second live main still refuses both receipt-less
  #    and receipt-carrying acquires without changing lock state.
  main_pid=$(start_live_main "$home" "$home/live-main.ready" -- FM_LOCK_HOLDER=pocock)
  printf 'live-main-session\n' > "$home/state/.lock-session"
  before=$(snapshot "$home")
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=1" "real second live main must refuse receipt-less acquire"
  assert_contains "$out" "live main pid" "refusal must identify the live main pid"
  assert_equals "$before" "$(snapshot "$home")" "refused receipt-less acquire must change nothing"
  out=$(in_py_claude_session "$home" second-receipt '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=74" "real second live main must refuse receipt-carrying acquire"
  assert_equals "$before" "$(snapshot "$home")" "refused receipt-carrying acquire must change nothing"
  fm_stop_fixture_pid "$main_pid"

  if [ "$(uname -s)" = Linux ]; then
    # 2. Exact Dell incident shape: an unrelated same-UID process whose
    #    /proc/<pid>/environ is overwritten with non-KEY=VAL bytes (as
    #    Chromium/Electron SetProcessTitle does in 1Password/Chromium helpers)
    #    must NOT block lock acquisition or receipt re-adoption.
    python3 - "$home/mangled.ready" <<'PY' >/dev/null 2>&1 &
import ctypes, os, sys, time
os.setsid()
libc = ctypes.CDLL(None)
libc.prctl(15, b"helpernet\0", 0, 0, 0)
raw = open("/proc/self/stat", "rb").read()
fields = raw[raw.rfind(b")") + 1:].split()
env_start, env_end = int(fields[47]), int(fields[48])
with open("/proc/self/mem", "r+b", buffering=0) as mem:
    mem.seek(env_start)
    pad = min(32, max(0, env_end - env_start - 10))
    mem.write(b"122997041\x00" + b"\x00" * pad)
with open(sys.argv[1], "w") as fh:
    fh.write(str(os.getpid()) + "\n")
time.sleep(60)
PY
    pid=$!
    OWNER_PIDS+=("$pid")
    wait_ready "$home/mangled.ready"
    python3 - "$ROOT/bin" "$pid" <<'PY' || fail "mangled-environ fixture must run in its own session and fail strict env parsing"
import os, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import fm_helm_process as processes
pid = int(sys.argv[2])
assert os.getsid(pid) != os.getsid(0), "fixture must be in its own session"
raw = (Path('/proc') / str(pid) / 'environ').read_bytes()
try:
    processes.pairs(raw.split(b'\0'))
except OSError:
    sys.exit(0)
raise SystemExit("fixture environ unexpectedly parsed cleanly")
PY
    out=$(claim "$home" pocock)
    assert_contains "$out" "rc=0" "unrelated mangled-environ process must not block receipt-less acquire: $out"
    assert_contains "$out" "lock acquired: holder pocock" "acquire must report holder"
    out=$(in_py_claude_session "$home" sess-mangled '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
    assert_contains "$out" "rc=0" "unrelated mangled-environ process must not block receipt re-adoption: $out"
    assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" "re-adoption must restore receipt despite unrelated mangled-environ process"
    fm_stop_fixture_pid "$pid"
    out=$(claim "$home" pocock)
    assert_contains "$out" "rc=0" "reset to absent receipt"

    # 3. Unrelated same-UID PR_SET_DUMPABLE=0 process (unreadable /proc/<pid>/environ)
    #    with readable cmdline AND with wiped/empty cmdline + concrete non-harness
    #    comm must NOT block lock acquisition.
    python3 - "$home/dump0.ready" <<'PY' >/dev/null 2>&1 &
import ctypes, os, sys, time
os.setsid()
libc = ctypes.CDLL(None)
assert libc.prctl(15, b"helperd\0", 0, 0, 0) == 0
raw = open("/proc/self/stat", "rb").read()
fields = raw[raw.rfind(b")") + 1:].split()
arg_start, arg_end = int(fields[45]), int(fields[46])
with open("/proc/self/mem", "r+b", buffering=0) as mem:
    mem.seek(arg_start)
    mem.write(b"\x00" * (arg_end - arg_start))
assert libc.prctl(4, 0, 0, 0, 0) == 0
with open(sys.argv[1], "w") as fh:
    fh.write(str(os.getpid()) + "\n")
time.sleep(60)
PY
    pid=$!
    OWNER_PIDS+=("$pid")
    wait_ready "$home/dump0.ready"
    python3 - "$pid" <<'PY' || fail "nondumpable empty-argv fixture must run in its own session, hide environ, and wipe cmdline"
import os, sys
from pathlib import Path
pid = int(sys.argv[1])
assert os.getsid(pid) != os.getsid(0), "fixture must be in its own session"
root = Path('/proc') / str(pid)
assert (root / 'comm').read_text().strip() == 'helperd'
assert (root / 'cmdline').read_bytes().rstrip(b'\0') == b''
try:
    (root / 'environ').read_bytes()
except PermissionError:
    sys.exit(0)
raise SystemExit("fixture environ remained readable")
PY
    out=$(claim "$home" pocock)
    assert_contains "$out" "rc=0" "unrelated PR_SET_DUMPABLE=0 empty-argv process with non-harness comm must not block acquire: $out"
    fm_stop_fixture_pid "$pid"

    # 4. Unrelated non-harness carrying FM_LOCK_HOLDER without FM_HOME whose cwd
    #    was removed (unreadable cwd) must NOT block; a real harness with the
    #    same unreadable cwd MUST fail closed.
    tmp_cwd="$home/deleted-cwd-nonharness"
    mkdir -p "$tmp_cwd"
    env -u FM_HOME -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_TASK_ID FM_LOCK_HOLDER=pocock \
      python3 - "$tmp_cwd" "$home/delcwd1.ready" <<'PY' >/dev/null 2>&1 &
import os, sys, time
os.chdir(sys.argv[1])
os.rmdir(sys.argv[1])
with open(sys.argv[2], "w") as fh:
    fh.write(str(os.getpid()) + "\n")
time.sleep(60)
PY
    pid=$!
    OWNER_PIDS+=("$pid")
    wait_ready "$home/delcwd1.ready"
    python3 - "$ROOT/bin" "$pid" <<'PY' || fail "deleted-cwd fixture must fail processes.cwd"
import sys
sys.path.insert(0, sys.argv[1])
import fm_helm_process as processes
try:
    processes.cwd(int(sys.argv[2]))
except OSError:
    sys.exit(0)
raise SystemExit("fixture cwd remained resolvable")
PY
    out=$(claim "$home" pocock)
    assert_contains "$out" "rc=0" "non-harness with unreadable cwd must not block acquire: $out"
    fm_stop_fixture_pid "$pid"

    tmp_cwd="$home/deleted-cwd-harness"
    mkdir -p "$tmp_cwd"
    env -u FM_HOME -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_TASK_ID FM_LOCK_HOLDER=pocock \
      python3 - "$tmp_cwd" "$home/delcwd2.ready" "$PY_CLAUDE" <<'PY' >/dev/null 2>&1 &
import os, subprocess, sys
os.chdir(sys.argv[1])
os.rmdir(sys.argv[1])
os.execv(sys.argv[3], [sys.argv[3], "--sleep", sys.argv[2]])
PY
    pid=$!
    OWNER_PIDS+=("$pid")
    wait_ready "$home/delcwd2.ready"
    before=$(snapshot "$home")
    out=$(claim "$home" pocock)
    fm_stop_fixture_pid "$pid"
    assert_contains "$out" "rc=1" "harness carrying FM_LOCK_HOLDER with unreadable cwd must fail closed"
    assert_contains "$out" "cannot verify no other live main exists" "harness unreadable cwd refusal must report fail-closed verification"
    assert_equals "$before" "$(snapshot "$home")" "refused acquire changes nothing"

    # 5. Guard on uninspectable real harnesses: a live harness whose environ is
    #    mangled OR PR_SET_DUMPABLE=0 MUST still refuse competing acquires, both
    #    with same-session ancestor FM_* (reported as live main pid) and without
    #    ancestor FM_* (reported fail-closed).
    local harness_mangled="$home/bin-mangled/claude"
    mkdir -p "$(dirname "$harness_mangled")"
    {
      printf '#!%s\n' "$(command -v python3)"
      cat <<'PY'
import ctypes, os, sys, time
mode, ready = sys.argv[1], sys.argv[2]
if mode == 'mangle':
    raw = open("/proc/self/stat", "rb").read()
    fields = raw[raw.rfind(b")") + 1:].split()
    env_start, env_end = int(fields[47]), int(fields[48])
    with open("/proc/self/mem", "r+b", buffering=0) as mem:
        mem.seek(env_start)
        pad = min(32, max(0, env_end - env_start - 10))
        mem.write(b"122997041\x00" + b"\x00" * pad)
elif mode == 'dump0':
    assert ctypes.CDLL(None).prctl(4, 0, 0, 0, 0) == 0
with open(ready, "w") as fh:
    fh.write(str(os.getpid()) + "\n")
time.sleep(60)
PY
    } > "$harness_mangled"
    chmod +x "$harness_mangled"

    run_uninspectable_harness_case() {  # <label> <mode> <ready> <expected-msg> <child-override> [parent-env...]
      local label=$1 c_mode=$2 ready=$3 expected_msg=$4 child_override=$5 hpid
      shift 5
      env -u FM_LOCK_RECEIPT "$@" \
        python3 - "$harness_mangled" "$c_mode" "$ready" "$child_override" "$home" <<'PY' >/dev/null 2>&1 &
import os, subprocess, sys
os.setsid()
child_env = dict(os.environ)
override = sys.argv[4]
if override == 'clear-task':
    child_env.pop("FM_TASK_ID", None)
elif override == 'target-home':
    child_env.update(
        FM_HOME=sys.argv[5],
        FM_STATE_OVERRIDE=os.path.join(sys.argv[5], "state"),
        FM_LOCK_HOLDER="pocock",
    )
subprocess.Popen([sys.argv[1], sys.argv[2], sys.argv[3]], env=child_env).wait()
PY
      hpid=$!
      OWNER_PIDS+=("$hpid")
      wait_ready "$ready"
      before=$(snapshot "$home")
      out=$(claim "$home" pocock)
      assert_contains "$out" "rc=1" "$label must refuse receipt-less acquire"
      assert_contains "$out" "$expected_msg" "$label refusal must report $expected_msg"
      assert_equals "$before" "$(snapshot "$home")" "refused acquire against $label changes nothing"
      out=$(in_py_claude_session "$home" "rcpt-$label" '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
      assert_contains "$out" "rc=74" "$label must refuse receipt re-adoption"
      if [ "$expected_msg" = "live main pid" ]; then
        assert_contains "$out" "another live main pid" "$label must report live main pid on re-adoption"
      fi
      assert_equals "$before" "$(snapshot "$home")" "refused re-adoption against $label changes nothing"
      fm_stop_process_group "$hpid" || fail "cleanup failed for $label"
    }

    local mode other_home
    for mode in mangle dump0; do
      # 5a. Detached (no ancestor FM_*): must fail closed.
      run_uninspectable_harness_case "${mode}-detached" "$mode" "$home/h-${mode}-det.ready" \
        "cannot verify no other live main exists" none \
        -u FM_HOME -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_LOCK_HOLDER -u FM_TASK_ID

      # 5b. With same-session parent carrying FM_HOME + FM_LOCK_HOLDER: must be
      #     attributed and refused as live main pid.
      run_uninspectable_harness_case "${mode}-attributed" "$mode" "$home/h-${mode}-anc.ready" \
        "live main pid" none \
        -u FM_TASK_ID FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER=pocock

      # 5c. Same-session parent carries FM_TASK_ID while child harness clears it
      #     and targets this home: ancestor FM_TASK_ID must NOT exonerate it.
      run_uninspectable_harness_case "${mode}-task-parent" "$mode" "$home/h-${mode}-taskparent.ready" \
        "cannot verify no other live main exists" clear-task \
        FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER=pocock FM_TASK_ID=worker-parent

      # 5d. Same-session parent names another home while child harness overrides
      #     FM_HOME to target home: ancestor other-home must NOT exonerate it.
      other_home=$(new_home "uninspectable-other-${mode}")
      run_uninspectable_harness_case "${mode}-other-home-parent" "$mode" "$home/h-${mode}-otherparent.ready" \
        "cannot verify no other live main exists" target-home \
        -u FM_TASK_ID FM_HOME="$other_home" FM_STATE_OVERRIDE="$other_home/state" FM_LOCK_HOLDER=other
    done

    # 6. Ambiguous empty-argv PR_SET_DUMPABLE=0 process (e.g., version-named
    #    comm 2.1.220 with unreadable environ/exe and wiped cmdline) must fail
    #    closed because it cannot be distinguished from a native Claude binary.
    python3 - "$home/ambig.ready" <<'PY' >/dev/null 2>&1 &
import ctypes, os, sys, time
os.setsid()
libc = ctypes.CDLL(None)
assert libc.prctl(15, b"2.1.220\0", 0, 0, 0) == 0
raw = open("/proc/self/stat", "rb").read()
fields = raw[raw.rfind(b")") + 1:].split()
arg_start, arg_end = int(fields[45]), int(fields[46])
with open("/proc/self/mem", "r+b", buffering=0) as mem:
    mem.seek(arg_start)
    mem.write(b"\x00" * (arg_end - arg_start))
assert libc.prctl(4, 0, 0, 0, 0) == 0
with open(sys.argv[1], "w") as fh:
    fh.write(str(os.getpid()) + "\n")
time.sleep(60)
PY
    pid=$!
    OWNER_PIDS+=("$pid")
    wait_ready "$home/ambig.ready"
    before=$(snapshot "$home")
    out=$(claim "$home" pocock)
    fm_stop_fixture_pid "$pid"
    assert_contains "$out" "rc=1" "ambiguous version-named empty-argv nondumpable process must fail closed"
    assert_contains "$out" "cannot verify no other live main exists" "ambiguous refusal must report fail-closed verification"
    assert_equals "$before" "$(snapshot "$home")" "ambiguous refusal must change nothing"

    # 7. An OSError during kernel identity recheck of a live main must fail
    #    closed rather than treating the unreadable recheck as process exit.
    local pysite="$home/fault-pysite"
    mkdir -p "$pysite"
    cat > "$pysite/sitecustomize.py" <<'PY'
import os, sys
bin_dir = os.environ.get('FM_FAULT_BIN_DIR')
target_pid = int(os.environ.get('FM_FAULT_TARGET_PID', '0'))
hit_file = os.environ.get('FM_FAULT_HIT_FILE')
if bin_dir and target_pid:
    sys.path.insert(0, bin_dir)
    import fm_helm_process as _p
    _orig = _p.kernel
    _seen = [0]
    def _wrapped(pid):
        if int(pid) == target_pid:
            _seen[0] += 1
            if _seen[0] >= 2:
                if hit_file:
                    with open(hit_file, 'a') as fh:
                        fh.write('hit\n')
                raise OSError('injected unreadable kernel recheck')
        return _orig(pid)
    _p.kernel = _wrapped
PY
    main_pid=$(start_live_main "$home" "$home/recheck-fault.ready" -- FM_LOCK_HOLDER=pocock)
    printf 'recheck-fault-session\n' > "$home/state/.lock-session"
    before=$(snapshot "$home")
    rm -f "$home/fault.hit"
    out=$(in_home "$home" '"$LOCK_SH"; printf "rc=%s\n" "$?"' \
      FM_LOCK_HOLDER=pocock PYTHONPATH="$pysite" FM_FAULT_BIN_DIR="$ROOT/bin" \
      FM_FAULT_TARGET_PID="$main_pid" FM_FAULT_HIT_FILE="$home/fault.hit" 2>&1)
    assert_present "$home/fault.hit" "kernel recheck fault hook must actually fire"
    assert_contains "$out" "rc=1" "unreadable kernel recheck on live main must fail closed on receipt-less acquire"
    assert_contains "$out" "cannot verify no other live main exists" "recheck fault must report fail-closed verification"
    assert_equals "$before" "$(snapshot "$home")" "recheck fault refusal must leave lock and session unchanged"
    rm -f "$home/fault.hit"
    out=$(in_py_claude_session "$home" rcpt-fault '"$LOCK_SH"' \
      FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" PYTHONPATH="$pysite" \
      FM_FAULT_BIN_DIR="$ROOT/bin" FM_FAULT_TARGET_PID="$main_pid" FM_FAULT_HIT_FILE="$home/fault.hit" 2>&1)
    fm_stop_fixture_pid "$main_pid"
    assert_present "$home/fault.hit" "kernel recheck fault hook must fire on receipt re-adoption"
    assert_contains "$out" "rc=74" "unreadable kernel recheck on live main must fail closed on receipt re-adoption"
    assert_equals "$before" "$(snapshot "$home")" "recheck fault receipt refusal must leave lock and session unchanged"

    # Once all conflicting processes exit, acquire succeeds cleanly.
    out=$(claim "$home" pocock)
    assert_contains "$out" "rc=0" "acquire must succeed once conflicting processes exit"
  fi

  pass "uninspectable unrelated processes do not block the lock while live mains and ambiguous uninspectable processes still refuse"
}

start_orphaned_standin() {  # <home> <cwd> <ready> <holder> <bin> [args...]
  local pid
  pid=$(fm_start_orphaned_process "$@") || fail "orphaned stand-in failed to start"
  OWNER_PIDS+=("$pid")
  printf '%s\n' "$pid"
}

test_orphaned_reviewer_and_helper_subprocesses_do_not_lock_seat_while_interactive_second_seat_refuses() {
  local home receipt out before pid rev_wd standin_dir codex_bin sandbox_bin pi_bin omp_bin opencode_bin grok_bin agy_bin cursor_bash cursor_pad cursor_a0 cursor_idx
  local -a helper_pids=()
  home=$(new_home reviewer-sandbox-leak)
  rev_wd="$TMP_ROOT/rev-1169"
  standin_dir="$TMP_ROOT/reviewer-standins"
  mkdir -p "$rev_wd" "$standin_dir"

  codex_bin="$standin_dir/codex"
  sandbox_bin="$standin_dir/codex-linux-sandbox"
  pi_bin="$standin_dir/pi"
  omp_bin="$standin_dir/omp"
  opencode_bin="$standin_dir/opencode"
  grok_bin="$standin_dir/grok"
  agy_bin="$standin_dir/agy"
  cursor_bash="$standin_dir/cursor-agent"
  fm_make_standin_harness "$codex_bin"
  fm_make_standin_harness "$sandbox_bin"
  fm_make_standin_harness "$pi_bin"
  fm_make_standin_harness "$omp_bin"
  fm_make_standin_harness "$opencode_bin"
  fm_make_standin_harness "$grok_bin"
  fm_make_standin_harness "$agy_bin"
  ln -s /bin/bash "$cursor_bash"

  receipt=$(reserve "$home")
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "setup receipt-less claim must succeed"
  [ ! -e "$home/state/.lock-receipt" ] || fail "setup claim must leave .lock-receipt absent"

  # 1. Launch ALL orphaned reviewer/sandbox/non-interactive helpers simultaneously
  #    from rev-1169 carrying FM_HOME and FM_LOCK_HOLDER (no FM_TASK_ID). None
  #    may block plain acquire or sole-main absent-receipt re-adoption.
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-exec-axis" pocock "$codex_bin" \
    exec -m gpt-6.1-sol -c 'model_reasoning_effort="high"' -s workspace-write --ephemeral -)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-global-exec" pocock "$codex_bin" \
    -m gpt-6.1-sol -s workspace-write -C "$rev_wd" exec -)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-image-eq-exec" pocock "$codex_bin" \
    --image=a.png exec -)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-image-then-flag-exec" pocock "$codex_bin" \
    --image a.png -m gpt-6.1-sol exec -)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-e" pocock "$codex_bin" e "review diff")")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-review" pocock "$codex_bin" review --uncommitted)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-sandbox" pocock "$codex_bin" sandbox -- sleep 60)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-linux-sandbox" pocock "$sandbox_bin" \
    --sandbox-policy-cwd "$rev_wd" --command-cwd "$rev_wd" --apply-seccomp-then-exec -- sleep 60)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-codex-internal-sandbox" pocock "$codex_bin" \
    --sandbox-policy-cwd "$rev_wd" --apply-seccomp-then-exec -- sleep 60)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-pi-print" pocock "$pi_bin" -p --mode json --no-extensions)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-omp-print" pocock "$omp_bin" -p "review")")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-opencode-run" pocock "$opencode_bin" run "review")")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-opencode-serve-stdio" pocock "$opencode_bin" serve --stdio --port 0)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-opencode-serve-service" pocock "$opencode_bin" serve --service)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-grok-print" pocock "$grok_bin" -p "review")")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-grok-single-eq" pocock "$grok_bin" --single=review)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-grok-agent" pocock "$grok_bin" agent "review")")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-grok-resume-flag-agent" pocock "$grok_bin" --resume --always-approve agent "review")")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-agy-prompt" pocock "$agy_bin" --prompt "review")")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-agy-print-eq" pocock "$agy_bin" --print=review)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-agy-login-status" pocock "$agy_bin" login --status)")
  helper_pids+=("$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-cursor-print" pocock "$cursor_bash" \
    -p -c 'printf "%s\n" "$$" > "$FM_STANDIN_READY"; while :; do sleep 1; done')")

  if [ "$(uname -s)" = Linux ]; then
    # Exact Linux native codex-linux-sandbox shapes (comm=codex, argv[0]=codex-linux-sandbox,
    # both readable environ and PR_SET_DUMPABLE=0) and real Linux cursor-agent -p shape
    # (comm=MainThread, PR_SET_DUMPABLE=0, .../cursor-agent/versions/<ver>/index.js -p ...).
    cursor_pad=$(printf '%0260d' 0)
    cursor_a0="$TMP_ROOT/cursor-agent"
    cursor_idx="$TMP_ROOT/cursor-agent/versions/2026.12.15/index.js"
    helper_pids+=("$(FM_STANDIN_COMM=codex \
      FM_STANDIN_ARGV_REWRITE="codex-linux-sandbox|--sandbox-policy-cwd|$rev_wd|--apply-seccomp-then-exec|--|sleep|60" \
      start_orphaned_standin "$home" "$rev_wd" "$home/ready-native-codex-sandbox" pocock "$codex_bin" "$cursor_pad")")
    helper_pids+=("$(FM_STANDIN_COMM=codex FM_STANDIN_DUMP0=1 \
      FM_STANDIN_ARGV_REWRITE="codex-linux-sandbox|--sandbox-policy-cwd|$rev_wd|--apply-seccomp-then-exec|--|sleep|60" \
      start_orphaned_standin "$home" "$rev_wd" "$home/ready-native-codex-sandbox-dump0" pocock "$codex_bin" "$cursor_pad")")
    helper_pids+=("$(FM_STANDIN_COMM=MainThread FM_STANDIN_DUMP0=1 \
      FM_STANDIN_ARGV_REWRITE="$cursor_a0|--disable-sigusr1|--use-system-ca|$cursor_idx|-p|--model|cursor-grok-4.6-high|--trust|--sandbox|enabled" \
      start_orphaned_standin "$home" "$rev_wd" "$home/ready-cursor-mainthread-print" pocock "$codex_bin" "$cursor_pad")")
  fi

  # Verify every orphaned helper is genuinely alive before asserting lock acquisition.
  for pid in "${helper_pids[@]}"; do
    kill -0 "$pid" 2>/dev/null || fail "orphaned helper pid $pid exited before lock check"
  done

  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "orphaned reviewer/sandbox helpers must not block plain acquire: $out"
  assert_contains "$out" "lock acquired: holder pocock" "plain acquire with orphaned helpers must report holder"
  out=$(in_py_claude_session "$home" sess-with-helpers '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
  assert_contains "$out" "rc=0" "orphaned reviewer/sandbox helpers must not block receipt re-adoption: $out"
  assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" "re-adoption with orphaned helpers must restore receipt"
  out=$(claim "$home" pocock)
  assert_contains "$out" "rc=0" "reset claim with orphaned helpers alive must succeed: $out"
  [ ! -e "$home/state/.lock-receipt" ] || fail "reset claim must clear .lock-receipt"

  for pid in "${helper_pids[@]}"; do
    fm_stop_process_group "$pid" || fail "cleanup failed for helper pid $pid"
  done

  # 2. Genuine interactive second seats MUST STILL BE REFUSED (plain rc=1 and receipt rc=74),
  #    including tricky flag-value, multi-value, optional-value, and post-`--` cases.
  assert_interactive_refuses_acquire() {  # <label> <expected-msg> <bin> [args...]
    local label=$1 expected_msg=$2 bin=$3 mpid
    shift 3
    mpid=$(start_orphaned_standin "$home" "$rev_wd" "$home/ready-$label" pocock "$bin" "$@")
    printf 'interactive-%s\n' "$label" > "$home/state/.lock-session"
    before=$(snapshot "$home")
    out=$(claim "$home" pocock)
    assert_contains "$out" "rc=1" "genuine interactive seat ($label) must refuse plain acquire: $out"
    assert_contains "$out" "$expected_msg" "plain refusal for $label must report $expected_msg"
    assert_equals "$before" "$(snapshot "$home")" "refused plain acquire for $label must change nothing"
    out=$(in_py_claude_session "$home" "rcpt-$label" '"$LOCK_SH"' FM_LOCK_HOLDER=pocock FM_LOCK_RECEIPT="$receipt" 2>&1)
    assert_contains "$out" "rc=74" "genuine interactive seat ($label) must refuse receipt re-adoption: $out"
    assert_equals "$before" "$(snapshot "$home")" "refused receipt acquire for $label must change nothing"
    fm_stop_process_group "$mpid" || fail "cleanup failed for interactive $label"
  }

  assert_interactive_refuses_acquire codex-bare "live main pid" "$codex_bin"
  assert_interactive_refuses_acquire codex-profile-review "live main pid" "$codex_bin" -p review
  assert_interactive_refuses_acquire codex-cd-sandbox "live main pid" "$codex_bin" -C sandbox
  assert_interactive_refuses_acquire codex-model-exec "live main pid" "$codex_bin" --model exec
  assert_interactive_refuses_acquire codex-image-multi-exec "live main pid" "$codex_bin" --no-daemon --image a.png exec
  assert_interactive_refuses_acquire codex-prompt-mentions-words "live main pid" "$codex_bin" \
    -m gpt-6.1-sol -s workspace-write "review the exec sandbox"
  assert_interactive_refuses_acquire codex-after-dd-exec "live main pid" "$codex_bin" -- exec
  assert_interactive_refuses_acquire codex-resume "live main pid" "$codex_bin" resume --last
  assert_interactive_refuses_acquire pi-interactive "live main pid" "$pi_bin" --model openai-codex/gpt-6.1-sol
  assert_interactive_refuses_acquire omp-interactive "live main pid" "$omp_bin" --auto-approve
  assert_interactive_refuses_acquire opencode-model-run "live main pid" "$opencode_bin" --model run
  assert_interactive_refuses_acquire opencode-serve-port "live main pid" "$opencode_bin" serve --port 4096
  assert_interactive_refuses_acquire grok-interactive "live main pid" "$grok_bin" --always-approve
  assert_interactive_refuses_acquire grok-resume-short-agent "live main pid" "$grok_bin" -r agent
  assert_interactive_refuses_acquire grok-resume-long-agent "live main pid" "$grok_bin" --resume agent
  assert_interactive_refuses_acquire grok-worktree-agent "live main pid" "$grok_bin" -w agent
  assert_interactive_refuses_acquire agy-interactive "live main pid" "$agy_bin" --prompt-interactive "hello"
  assert_interactive_refuses_acquire agy-project-login "live main pid" "$agy_bin" --project login
  assert_interactive_refuses_acquire cursor-interactive-portable "live main pid" "$cursor_bash" \
    -c 'printf "%s\n" "$$" > "$FM_STANDIN_READY"; while :; do sleep 1; done'

  if [ "$(uname -s)" = Linux ]; then
    # Non-vacuous counterpart to cursor-mainthread-print above: the EXACT same
    # MainThread + index.js + PR_SET_DUMPABLE=0 shape WITHOUT -p must refuse!
    FM_STANDIN_COMM=MainThread FM_STANDIN_DUMP0=1 \
      FM_STANDIN_ARGV_REWRITE="$cursor_a0|--disable-sigusr1|--use-system-ca|$cursor_idx|--trust" \
      assert_interactive_refuses_acquire cursor-mainthread-interactive "cannot verify no other live main exists" "$codex_bin" "$cursor_pad"
  fi

  pass "orphaned reviewer/sandbox helper subprocesses do not lock out the seat while genuine interactive second seats still refuse"
}

fm_test_run \
  test_receipt_handoff_rotates_claim_and_refuses_mismatch_unsafe_and_helm \
  test_orphaned_reviewer_and_helper_subprocesses_do_not_lock_seat_while_interactive_second_seat_refuses \
  test_uninspectable_unrelated_processes_do_not_block_lock_while_live_mains_still_refuse \
  test_process_group_cleanup_kills_term_ignoring_descendant_and_reports_survivors \
  test_receipt_readopt_fails_closed_on_inspection_error_and_rolls_back_on_io_error \
  test_receiptless_acquire_refuses_while_live_receipt_holder_runs \
  test_receipt_readopts_absent_receipt_for_sole_main_and_refuses_second_main \
  test_legacy_handoff_uses_existing_mutex_and_rejects_bad_arguments \
  test_legacy_handoff_refuses_changed_identity_content_and_unsafe_paths \
  test_legacy_handoff_refuses_intervening_release_and_reserve \
  test_legacy_handoff_reserves_the_unchanged_claim_for_receipt_adoption \
  test_receipt_publication_failure_restores_both_sidecars \
  test_reserve_refuses_every_existing_path \
  test_receipt_environment_preserves_claim_across_startup_and_release \
  test_receipt_environment_refuses_replacement_foreign_and_invalid \
  test_ordinary_claim_invalidates_receipt \
  test_receipt_mutex_contention_waits_then_checks_current_claim \
  test_receipt_sidecar_precedes_lock_publication \
  test_named_claim_on_a_free_lock_writes_the_holder_and_publishes_the_session \
  test_named_claim_is_refused_while_a_live_claude_pid_holds_the_lock \
  test_release_clears_only_for_the_matching_name \
  test_recheck_reclaims_a_hand_cleared_lock_and_refuses_otherwise \
  test_status_and_inbox_ready_show_the_named_holder \
  test_inherited_name_in_a_hand_run_session_claims_as_that_holder \
  test_secondmate_named_holder_claims_and_refuses_other_sessions \
  test_secondmate_release_then_reclaim \
  test_two_runs_under_one_name_both_pass \
  test_startup_sweep_refusal_reads_as_wait_and_retry \
  test_library_reads_the_named_holder_from_line_one \
  test_recheck_sends_one_row_on_a_stale_detector_beat
