#!/usr/bin/env bash
# Behaviour of bin/fm-exhaust-switch.sh: which seats it moves, when, and what
# it records. The control plane is stood in for (FM_TEST_EXHAUST_CONTROL), so
# this pins detection and decisions only; the real move is proven by the live
# lab recorded in the PR (a real omp seat on a stubbed exhausted login).
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/fm-exhaust-switch.XXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT
fail() { printf 'not ok - %s\n' "$1" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$1"; }

HOME_DIR="$TMP_ROOT/home"
STATE="$HOME_DIR/state"
mkdir -p "$STATE" "$HOME_DIR/config" "$HOME_DIR/data" "$TMP_ROOT/bin"
export FM_HOME="$HOME_DIR" FM_EXHAUSTED_LOGINS="$TMP_ROOT/exhausted"
# The stand-in control plane records each call; the omp one also rewrites the
# record's profile the way a real relaunch republishes it.
cat > "$TMP_ROOT/bin/control" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$FM_HOME/control.log"
[ "$2" != resume ] || printf 'omp_profile=spare\n' >> "$FM_HOME/state/$1.meta"
exit 0
SH
chmod +x "$TMP_ROOT/bin/control"
export FM_TEST_EXHAUST_CONTROL="$TMP_ROOT/bin/control"

# An omp root with one other profile that has an Anthropic login to move to.
command -v sqlite3 >/dev/null 2>&1 || { echo "skip: sqlite3 not found"; exit 0; }
export FM_OMP_ROOT="$TMP_ROOT/omp-root"
mkdir -p "$FM_OMP_ROOT/profiles/spare/agent"
sqlite3 "$FM_OMP_ROOT/profiles/spare/agent/agent.db" "create table auth_credentials (id integer primary key,
  provider text, credential_type text, data text, disabled_cause text, identity_key text);
  insert into auth_credentials (provider, credential_type, data)
  values ('anthropic', 'oauth', json_object('email', 'login-spare', 'orgId', 'org-spare'));" || fail "fixture db"

# omp_seat <id> <retry-after-ms> [busy|idle]: an omp seat whose session ends in a 429.
omp_seat() {
  local id=$1 ms=$2 st=${3:-idle} gen session="$TMP_ROOT/$1.jsonl"
  printf 'window=fake:%s\nharness=omp\nkind=secondmate\nomp_profile=busy\n' "$id" > "$STATE/$id.meta"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" "$id" --state "$st" --source omp-ext --event test)
  printf 'busy_gen=%s\n' "$gen" >> "$STATE/$id.meta"
  printf '%s\n' "$session" > "$STATE/$id.omp-session"
  {
    printf '{"type":"session","id":"s-%s"}\n' "$id"
    printf '{"type":"message","message":{"role":"assistant","stopReason":"stop","timestamp":1}}\n'
    printf '{"type":"message","message":{"role":"assistant","stopReason":"error","errorStatus":429,"timestamp":1794595559049,"completedAt":1794595559425,"errorMessage":"429 {\\"type\\":\\"error\\",\\"error\\":{\\"type\\":\\"rate_limit_error\\"}} retry-after-ms=%s"}}\n' "$ms"
    printf '{"type":"custom_message","customType":"session-stop-continuation"}\n'
  } > "$session"
}

run_check() { FM_BACKEND=tmux bash "$ROOT/bin/fm-exhaust-switch.sh" check 2>&1; }
wait_record() {  # <id> <status>
  for _ in $(seq 1 50); do
    grep -qx "status=$2" "$STATE/$1.exhaust-switch" 2>/dev/null && return 0
    sleep 0.1
  done
  return 1
}

# A long 429 on an idle seat moves it once, records the login, and reports.
omp_seat longwait 371640000
out=$(run_check)
case "$out" in *"longwait ran out of usage on omp:busy"*) ;; *) fail "a long 429 on an idle seat must start a move: $out" ;; esac
wait_record longwait "done" || fail "the detached move must finish: $(cat "$STATE/longwait.exhaust-switch.log" 2>/dev/null)"
grep -qx "longwait resume --note Firstmate moved this seat to another login because omp:busy ran out of usage; carry on with your task." "$HOME_DIR/control.log" \
  || fail "an omp seat must move through resume: $(cat "$HOME_DIR/control.log")"
awk '$1 == "omp:busy" && $2 == 1794967199 { found = 1 } END { exit !found }' "$FM_EXHAUSTED_LOGINS" \
  || fail "the login must be recorded until completedAt plus retry-after: $(cat "$FM_EXHAUSTED_LOGINS")"
out=$(run_check)
case "$out" in *"longwait moved from omp:busy to omp:spare"*) ;; *) fail "the outcome must be reported once: $out" ;; esac
[ "$(grep -c resume "$HOME_DIR/control.log")" = 1 ] || fail "the same error must never move the seat twice"
[ -z "$(run_check)" ] || fail "a reported outcome must not be reported again"
pass "exhaust switch: an idle omp seat on a long 429 moves once, records the login, and reports the outcome"

# With no named profile to move to, the seat is left in place and the move fails.
: > "$HOME_DIR/control.log"
omp_seat noprofile 371640000
FM_OMP_ROOT="$TMP_ROOT/no-omp-root" run_check >/dev/null
FM_OMP_ROOT="$TMP_ROOT/no-omp-root" wait_record noprofile failed || fail "a move with nowhere to go must fail: $(cat "$STATE/noprofile.exhaust-switch.log")"
[ ! -s "$HOME_DIR/control.log" ] || fail "a move with nowhere to go must not touch the seat: $(cat "$HOME_DIR/control.log")"
out=$(FM_OMP_ROOT="$TMP_ROOT/no-omp-root" run_check)
case "$out" in *noprofile*) ;; *) fail "the failed move must be reported: $out" ;; esac
# A fresh 429 on the same login before its wait ends is not another attempt.
sed -i.bak 's/"timestamp":1794595559049/"timestamp":1794595600000/' "$TMP_ROOT/noprofile.jsonl"
out=$(FM_TEST_EXHAUST_NOW=1794600000 FM_OMP_ROOT="$TMP_ROOT/no-omp-root" run_check)
[ -z "$out" ] || fail "a repeat 429 on the login a move failed to leave must not raise a wake: $out"
grep -qx key=1794595600000 "$STATE/noprofile.exhaust-switch" && fail "a repeat 429 before the wait ends must not start another move"
mv "$TMP_ROOT/noprofile.jsonl.bak" "$TMP_ROOT/noprofile.jsonl"
pass "exhaust switch: an omp seat with no other profile to move to is left in place and reported failed"

# A seat spawned before the session record existed is found in omp's own folder.
: > "$HOME_DIR/control.log"
omp_seat legacy 371640000
rm -f "$STATE/legacy.omp-session"
printf 'worktree=%s\n' "$TMP_ROOT/wt-legacy" >> "$STATE/legacy.meta"
legacy_dir="$FM_OMP_ROOT/profiles/busy/agent/sessions/$(printf '%s' "${TMP_ROOT#"${HOME%/}"}/wt-legacy" | tr '/' '-')"
mkdir -p "$legacy_dir"
mv "$TMP_ROOT/legacy.jsonl" "$legacy_dir/2026-11-13T00-00-00-000Z_legacy.jsonl"
out=$(run_check)
case "$out" in *"legacy ran out of usage on omp:busy"*) ;; *) fail "a pre-record seat must be found through omp's session folder: $out" ;; esac
wait_record legacy "done" || fail "the legacy move must finish: $(cat "$STATE/legacy.exhaust-switch.log")"
run_check >/dev/null
pass "exhaust switch: a seat spawned before the session record is found through omp's own session folder"

# A short wait is omp's own retry, and a busy seat is left for a later cycle.
: > "$HOME_DIR/control.log"
omp_seat shortwait 120000
omp_seat working 371640000 busy
[ -z "$(run_check)" ] || fail "a short retry or a busy seat must not be moved"
[ ! -s "$HOME_DIR/control.log" ] || fail "nothing may be moved: $(cat "$HOME_DIR/control.log")"
pass "exhaust switch: a short retry-after and a busy seat are left alone"

# A Claude seat on a usage stop moves through the account verb to the best
# other cswap account, skipping the one it is leaving.
claude_root="$TMP_ROOT/claude-home"
mkdir -p "$claude_root/.claude/projects/-wt"
printf 'window=fake:cl\nharness=claude\nkind=ship\naccount=cswap:1\nproject=/x/proj\nagent_session_id=sess-1\n' > "$STATE/cl.meta"
gen=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" cl --state idle --source claude-hook --event test)
printf 'busy_gen=%s\n' "$gen" >> "$STATE/cl.meta"
claude_stop() {  # <text>: the seat's last turn is a rate_limit stop with this text
  jq -nc --arg t "$1" '{type:"assistant",isApiErrorMessage:true,error:"rate_limit",apiErrorStatus:429,timestamp:"2026-11-03T11:22:53.741Z",message:{content:[{type:"text",text:$t}]}}' \
    > "$claude_root/.claude/projects/-wt/sess-1.jsonl"
}
cat > "$TMP_ROOT/bin/cswap" <<'SH'
#!/bin/sh
printf '%s\n' '{"schemaVersion":1,"accounts":[{"number":1,"usageStatus":"ok","usage":{"fiveHour":{"pct":5}}},{"number":2,"usageStatus":"ok","usage":{"fiveHour":{"pct":40}}}]}'
SH
chmod +x "$TMP_ROOT/bin/cswap"
# Claude's transient server throttle carries the same error tag but is not a usage stop.
claude_stop 'API Error: Server is temporarily limiting requests (not your usage limit) · Rate limited'
[ -z "$(HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" run_check)" ] || fail "a transient throttle must not move a Claude seat"
if [ -s "$HOME_DIR/control.log" ] || grep -q cswap:1 "$FM_EXHAUSTED_LOGINS" 2>/dev/null; then
  fail "a transient throttle must neither move the seat nor record the login exhausted"
fi
claude_stop "You've hit your session limit · resets 3:20pm (Europe/London)"
out=$(HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" run_check)
case "$out" in *"cl ran out of usage on cswap:1"*) ;; *) fail "a Claude usage stop must start a move: $out" ;; esac
HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" wait_record cl "done" || fail "the Claude move must finish: $(cat "$STATE/cl.exhaust-switch.log")"
grep -qx "cl account 2" "$HOME_DIR/control.log" || fail "the Claude seat must move to account 2: $(cat "$HOME_DIR/control.log")"
pass "exhaust switch: a Claude usage stop moves to the best other cswap account through the account verb"

# claude_case <timestamp> <text> <now> <until>: a fresh stop moves the seat and
# holds cswap:1 until <until>, which the wake and the outcome both name.
claude_case() {
  local ts=$1 text=$2 now=$3 until=$4 iso
  iso=$(date -u -d "@$until" +%Y-%m-%dT%H:%MZ 2>/dev/null || date -u -r "$until" +%Y-%m-%dT%H:%MZ)
  jq -nc --arg t "$text" --arg ts "$ts" '{type:"assistant",isApiErrorMessage:true,error:"rate_limit",apiErrorStatus:429,timestamp:(if $ts == "null" then null else $ts end),message:{content:[{type:"text",text:$t}]}}' \
    > "$claude_root/.claude/projects/-wt/sess-1.jsonl"
  out=$(FM_TEST_EXHAUST_NOW=$now HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" run_check)
  case "$out" in *"cl ran out of usage on cswap:1 (wait until $iso)"*) ;; *) fail "'$text' at $ts must wait until $iso: $out" ;; esac
  awk -v u="$until" '$1 == "cswap:1" && $2 == u { found = 1 } END { exit !found }' "$FM_EXHAUSTED_LOGINS" \
    || fail "'$text' must record cswap:1 until $until: $(tail -n 1 "$FM_EXHAUSTED_LOGINS")"
  HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" wait_record cl "done" || fail "the move must finish: $(cat "$STATE/cl.exhaust-switch.log")"
  out=$(HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" run_check)
  case "$out" in *"cl moved from cswap:1 to cswap:2"*"cswap:1 resets $iso"*) ;; *) fail "the outcome must name the reset $iso: $out" ;; esac
}
# 13 Dec 2026: the stop at 19:42Z said 8:50pm London, so 20:50Z, not 00:43Z.
claude_case 2026-12-13T19:42:00.512Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)" 1797191000 1797195000
# A dated weekly reset in its own zone (Berlin is UTC+1 in December).
claude_case 2026-12-13T19:43:00.000Z "You've hit your weekly limit · resets Dec 15, 2pm (Europe/Berlin)" 1797191000 1797339600
# A time already past at the stop rolls to the next day in that zone.
claude_case 2026-12-13T23:30:00.000Z "You've hit your session limit · resets 9am (UTC)" 1797204700 1797238800
# No reset, an unknown zone, or a reset already past falls back to the fixed hold.
claude_case 2026-12-13T19:44:00.000Z "You've reached your Fable limit. Run /usage-credits to continue" 1797191000 1797209000
claude_case 2026-12-13T19:45:00.000Z "You've hit your 5-hour limit · resets 8:50pm (Mars/Olympus)" 1797191000 1797209000
claude_case 2026-12-13T19:46:00.000Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)" 1797196000 1797214000
claude_case 2026-12-13T19:48:00.000Z "You've hit your weekly limit · resets Dec 13, 7pm (UTC)" 1797191000 1797209000
claude_case 2026-12-13T19:49:00.000Z "You've hit your weekly limit · resets Feb 30, 12pm (UTC)" 1797191000 1797209000
# A late-December stop naming early January crosses into the next year.
claude_case 2026-12-31T23:00:00.000Z "You've hit your weekly limit · resets Jan 2, 9am (UTC)" 1798758000 1798880400
claude_case null "You've hit your 5-hour limit · resets 8:50pm (Europe/London)" 1797191000 1797209000
# A refused move names the reset too.
mkdir -p "$TMP_ROOT/solo"
sed 's/,{"number":2[^]]*}//' "$TMP_ROOT/bin/cswap" > "$TMP_ROOT/solo/cswap" && chmod +x "$TMP_ROOT/solo/cswap"
jq -nc --arg t "You've hit your 5-hour limit · resets 8:50pm (Europe/London)" '{type:"assistant",isApiErrorMessage:true,error:"rate_limit",timestamp:"2026-12-13T19:47:00.000Z",message:{content:[{type:"text",text:$t}]}}' \
  > "$claude_root/.claude/projects/-wt/sess-1.jsonl"
FM_TEST_EXHAUST_NOW=1797191000 HOME=$claude_root PATH="$TMP_ROOT/solo:$TMP_ROOT/bin:$PATH" run_check >/dev/null
HOME=$claude_root wait_record cl failed || fail "a move with no other login must fail: $(cat "$STATE/cl.exhaust-switch.log")"
out=$(HOME=$claude_root PATH="$TMP_ROOT/solo:$TMP_ROOT/bin:$PATH" run_check)
case "$out" in *"cl could not be moved off cswap:1: error:"*"; cswap:1 resets 2026-12-13T20:50Z (log:"*) ;; *) fail "the refusal must name the reset: $out" ;; esac
pass "exhaust switch: a Claude stop holds its login until the reset it names, else the fixed hold, and every message says when"

# A later stop on the login a move just failed to leave is not a new attempt
# until that login's reset passes.
: > "$HOME_DIR/control.log"
cl_stop_at() {  # <timestamp>: a fresh 5-hour stop resetting 20:50Z
  jq -nc --arg ts "$1" --arg t "You've hit your 5-hour limit · resets 8:50pm (Europe/London)" '{type:"assistant",isApiErrorMessage:true,error:"rate_limit",timestamp:$ts,message:{content:[{type:"text",text:$t}]}}' \
    > "$claude_root/.claude/projects/-wt/sess-1.jsonl"
}
cl_stop_at 2026-12-13T19:57:40.000Z
out=$(FM_TEST_EXHAUST_NOW=1797191900 HOME=$claude_root PATH="$TMP_ROOT/solo:$TMP_ROOT/bin:$PATH" run_check)
[ -z "$out" ] || fail "a repeat stop on the login a move failed to leave must not raise a wake: $out"
grep -qx key=2026-12-13T19:57:40.000Z "$STATE/cl.exhaust-switch" && fail "a repeat stop before the reset must not start another move: $(cat "$STATE/cl.exhaust-switch")"
cl_stop_at 2026-12-13T20:51:00.000Z
out=$(FM_TEST_EXHAUST_NOW=1797195100 HOME=$claude_root PATH="$TMP_ROOT/solo:$TMP_ROOT/bin:$PATH" run_check)
case "$out" in *"cl ran out of usage on cswap:1"*) ;; *) fail "a stop after the reset must be handled again: $out" ;; esac
HOME=$claude_root wait_record cl failed || fail "the post-reset move must run: $(cat "$STATE/cl.exhaust-switch.log")"
pass "exhaust switch: after a failed move, a repeat stop on the same login waits for its reset"

# A failed outcome for a login the seat has since left is closed silently,
# and an exhaustion on the new login is handled as usual.
printf 'account=cswap:2\n' >> "$STATE/cl.meta"
out=$(HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" run_check)
[ -z "$out" ] || fail "a failure on a login the seat has left must not be reported: $out"
[ "$(sed -n 's/^reported=//p' "$STATE/cl.exhaust-switch" | tail -n 1)" = 1 ] || fail "the silenced outcome must be marked reported"
cl_stop_at 2026-12-13T20:52:00.000Z
out=$(FM_TEST_EXHAUST_NOW=1797195200 HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" run_check)
case "$out" in *"cl ran out of usage on cswap:2"*) ;; *) fail "an exhaustion on the new login must be handled: $out" ;; esac
# cswap:1 is still held, so the move is refused, and that refusal is reported.
HOME=$claude_root wait_record cl failed || fail "the move off the new login must run: $(cat "$STATE/cl.exhaust-switch.log")"
out=$(HOME=$claude_root PATH="$TMP_ROOT/bin:$PATH" run_check)
case "$out" in *"cl could not be moved off cswap:2"*) ;; *) fail "a failure on the seat's current login must be reported: $out" ;; esac
pass "exhaust switch: a failure on a login the seat has left is not reported, and its new login is still watched"

# arm registers the check on the watcher cycle; disarm retires it.
out=$(bash "$ROOT/bin/fm-exhaust-switch.sh" arm) || fail "arm failed: $out"
[ -x "$STATE/exhaust-switch.check.sh" ] && [ -f "$STATE/exhaust-switch.check-trust" ] || fail "arm must write and register the shim"
out=$(bash "$ROOT/bin/fm-exhaust-switch.sh" disarm) || fail "disarm failed: $out"
[ ! -e "$STATE/exhaust-switch.check.sh" ] && [ ! -e "$STATE/exhaust-switch.check-trust" ] || fail "disarm must remove the shim and its trust"
bash "$ROOT/bin/fm-exhaust-switch.sh" arm --default >/dev/null || fail "a default arm must succeed quietly"
[ ! -e "$STATE/exhaust-switch.check.sh" ] || fail "the startup default arm must respect a disarmed home"
bash "$ROOT/bin/fm-exhaust-switch.sh" arm >/dev/null || fail "an explicit arm must succeed"
bash "$ROOT/bin/fm-exhaust-switch.sh" arm --default >/dev/null || fail "a repeat default arm must succeed"
[ -x "$STATE/exhaust-switch.check.sh" ] && [ -f "$STATE/exhaust-switch.check-trust" ] || fail "an explicit arm must re-enable the check"
pass "exhaust switch: arm registers the watcher check, disarm retires it and keeps the startup default off"

# A pinned Claude secondmate on spent login 2 with free login 8 gets no control
# call and exactly one report (until its reset), while an unpinned secondmate
# keeps moving to login 8.
mkdir -p "$TMP_ROOT/pin-bin" "$TMP_ROOT/login2" "$HOME_DIR/config/secondmate-accounts/andrew-pm"
cat > "$TMP_ROOT/pin-bin/cswap" <<'SH'
#!/bin/sh
printf '%s\n' '{"schemaVersion":1,"accounts":[{"number":1,"active":true,"usageStatus":"ok","usage":{"fiveHour":{"pct":50},"sevenDay":{"pct":50}}},{"number":2,"usageStatus":"ok","usage":{"fiveHour":{"pct":100},"sevenDay":{"pct":100}}},{"number":8,"usageStatus":"ok","usage":{"fiveHour":{"pct":0},"sevenDay":{"pct":0}}}]}'
SH
chmod +x "$TMP_ROOT/pin-bin/cswap"
printf '%s\n' "$TMP_ROOT/login2" > "$HOME_DIR/config/secondmate-accounts/andrew-pm/claude-account"
printf 'window=fake:andrew-pm\nharness=claude\nkind=secondmate\naccount=cswap:2\nproject=/x/andrew-pm\nagent_session_id=sess-andrew-pm\n' > "$STATE/andrew-pm.meta"
gen=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" andrew-pm --state idle --source claude-hook --event test)
printf 'busy_gen=%s\n' "$gen" >> "$STATE/andrew-pm.meta"
write_claude_stop() {  # <sid> <timestamp> <text>
  jq -nc --arg ts "$2" --arg t "$3" '{type:"assistant",isApiErrorMessage:true,error:"rate_limit",apiErrorStatus:429,timestamp:$ts,message:{content:[{type:"text",text:$t}]}}' \
    > "$claude_root/.claude/projects/-wt/$1.jsonl"
}
: > "$HOME_DIR/control.log"
: > "$FM_EXHAUSTED_LOGINS"
write_claude_stop sess-andrew-pm 2026-12-13T19:42:00.512Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)"
out=$(FM_TEST_EXHAUST_NOW=1797191000 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
[ "$(printf '%s\n' "$out" | grep -c .)" = 1 ] || fail "a pinned seat must emit exactly one report line: $out"
case "$out" in
  *"andrew-pm ran out of usage on cswap:2 (wait until 2026-12-13T20:50Z)"*"$HOME_DIR/config/secondmate-accounts/andrew-pm/claude-account"*"not moving"*) ;;
  *) fail "a pinned seat must report quota exhaustion and pin without moving: $out" ;;
esac
case "$out" in *"moving it to another login"*) fail "a pinned seat report must not claim a move: $out" ;; esac
[ ! -e "$STATE/andrew-pm.exhaust-switch.log" ] || fail "a pinned seat must never queue action_move: $(cat "$STATE/andrew-pm.exhaust-switch.log")"
[ ! -s "$HOME_DIR/control.log" ] || fail "a pinned seat must never invoke control: $(cat "$HOME_DIR/control.log")"
awk '$1 == "cswap:2" && $2 == 1797195000 { found = 1 } END { exit !found }' "$FM_EXHAUSTED_LOGINS" \
  || fail "a pinned seat on cswap:2 should still record cswap:2 exhausted for other launches: $(cat "$FM_EXHAUSTED_LOGINS")"
# Repeat check on the same stop and a later stop before reset stay silent.
out=$(FM_TEST_EXHAUST_NOW=1797191100 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
[ -z "$out" ] || fail "a pinned seat must be reported only once for the same stop: $out"
write_claude_stop sess-andrew-pm 2026-12-13T19:57:40.000Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)"
out=$(FM_TEST_EXHAUST_NOW=1797191900 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
[ -z "$out" ] || fail "a repeat stop on a pinned seat before reset must stay silent: $out"
[ ! -s "$HOME_DIR/control.log" ] || fail "repeat stops on a pinned seat must never invoke control: $(cat "$HOME_DIR/control.log")"
# After reset passes, a new stop reports once again and still does not move.
write_claude_stop sess-andrew-pm 2026-12-13T20:51:00.000Z "You've hit your 5-hour limit · resets 10:50pm (Europe/London)"
out=$(FM_TEST_EXHAUST_NOW=1797195100 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
[ "$(printf '%s\n' "$out" | grep -c .)" = 1 ] || fail "a post-reset stop on a pinned seat must report once: $out"
case "$out" in *"andrew-pm ran out of usage on cswap:2 (wait until 2026-12-13T22:50Z)"*"not moving"*) ;; *) fail "post-reset pinned report mismatch: $out" ;; esac
out=$(FM_TEST_EXHAUST_NOW=1797195200 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
[ -z "$out" ] || fail "post-reset pinned report must not repeat: $out"
[ ! -s "$HOME_DIR/control.log" ] || fail "post-reset stop on a pinned seat must never invoke control: $(cat "$HOME_DIR/control.log")"

# A pinned seat whose task record stores the pin directory path (as fm-spawn writes)
# reports that path once without blaming cswap's unrelated active account.
mkdir -p "$HOME_DIR/config/secondmate-accounts/andrew-assistant" "$TMP_ROOT/login2/projects/-wt"
printf '%s\n' "$TMP_ROOT/login2" > "$HOME_DIR/config/secondmate-accounts/andrew-assistant/claude-account"
printf 'window=fake:andrew-assistant\nharness=claude\nkind=secondmate\naccount=%s\naccount_root=%s\nproject=/x/andrew-assistant\nagent_session_id=sess-andrew-assistant\n' \
  "$TMP_ROOT/login2" "$TMP_ROOT/login2" > "$STATE/andrew-assistant.meta"
gen=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" andrew-assistant --state idle --source claude-hook --event test)
printf 'busy_gen=%s\n' "$gen" >> "$STATE/andrew-assistant.meta"
: > "$FM_EXHAUSTED_LOGINS"
jq -nc --arg ts 2026-12-13T19:42:00.512Z --arg t "You've hit your 5-hour limit · resets 8:50pm (Europe/London)" \
  '{type:"assistant",isApiErrorMessage:true,error:"rate_limit",apiErrorStatus:429,timestamp:$ts,message:{content:[{type:"text",text:$t}]}}' \
  > "$TMP_ROOT/login2/projects/-wt/sess-andrew-assistant.jsonl"
out=$(FM_TEST_EXHAUST_NOW=1797191000 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
[ "$(printf '%s\n' "$out" | grep -c .)" = 1 ] || fail "a path-pinned seat must emit exactly one report: $out"
case "$out" in *"andrew-assistant ran out of usage on $TMP_ROOT/login2 (wait until 2026-12-13T20:50Z)"*"$HOME_DIR/config/secondmate-accounts/andrew-assistant/claude-account"*"not moving"*) ;; *) fail "path-pinned report mismatch: $out" ;; esac
grep -q 'cswap:1' "$FM_EXHAUSTED_LOGINS" && fail "a path-pinned seat must not record cswap's unrelated active login as exhausted: $(cat "$FM_EXHAUSTED_LOGINS")"
[ ! -s "$HOME_DIR/control.log" ] || fail "a path-pinned seat must never invoke control: $(cat "$HOME_DIR/control.log")"
[ -z "$(FM_TEST_EXHAUST_NOW=1797191100 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)" ] \
  || fail "a path-pinned seat must not report twice"

# An unpinned secondmate on spent login 2 with free login 8 still moves to login 8.
printf 'window=fake:free-mate\nharness=claude\nkind=secondmate\naccount=cswap:2\nproject=/x/free-mate\nagent_session_id=sess-free-mate\n' > "$STATE/free-mate.meta"
gen=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" free-mate --state idle --source claude-hook --event test)
printf 'busy_gen=%s\n' "$gen" >> "$STATE/free-mate.meta"
write_claude_stop sess-free-mate 2026-12-13T19:42:00.512Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)"
out=$(FM_TEST_EXHAUST_NOW=1797191000 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
case "$out" in *"free-mate ran out of usage on cswap:2"*"moving it to another login"*) ;; *) fail "an unpinned secondmate must still start a move: $out" ;; esac
HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" wait_record free-mate "done" \
  || fail "an unpinned secondmate move must finish: $(cat "$STATE/free-mate.exhaust-switch.log" 2>/dev/null)"
grep -qx "free-mate account 8" "$HOME_DIR/control.log" || fail "an unpinned secondmate must move to login 8: $(cat "$HOME_DIR/control.log")"
HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check >/dev/null

# A home-wide config/claude-account pin protects a ship; removing the pin restores moving.
: > "$HOME_DIR/control.log"
printf '%s\n' "$TMP_ROOT/login2" > "$HOME_DIR/config/claude-account"
printf 'window=fake:home-pinned\nharness=claude\nkind=ship\naccount=cswap:2\nproject=/x/proj\nagent_session_id=sess-home-pinned\n' > "$STATE/home-pinned.meta"
gen=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" home-pinned --state idle --source claude-hook --event test)
printf 'busy_gen=%s\n' "$gen" >> "$STATE/home-pinned.meta"
write_claude_stop sess-home-pinned 2026-12-13T19:42:00.512Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)"
out=$(FM_TEST_EXHAUST_NOW=1797191000 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
case "$out" in *"home-pinned ran out of usage on cswap:2"*"$HOME_DIR/config/claude-account"*"not moving"*) ;; *) fail "a home-wide pin must block moves and report once: $out" ;; esac
[ ! -s "$HOME_DIR/control.log" ] || fail "a home-wide pin must prevent control calls: $(cat "$HOME_DIR/control.log")"
rm -f "$HOME_DIR/config/claude-account"
write_claude_stop sess-home-pinned 2026-12-13T19:45:00.000Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)"
out=$(FM_TEST_EXHAUST_NOW=1797191200 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
case "$out" in *"home-pinned ran out of usage on cswap:2"*"moving it to another login"*) ;; *) fail "removing the pin must restore moving: $out" ;; esac
HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" wait_record home-pinned "done" \
  || fail "the unpinned move must finish: $(cat "$STATE/home-pinned.exhaust-switch.log" 2>/dev/null)"
grep -qx "home-pinned account 8" "$HOME_DIR/control.log" || fail "the unpinned seat must move to login 8: $(cat "$HOME_DIR/control.log")"
HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check >/dev/null
pass "exhaust switch: pinned Claude seats report once without moving while unpinned seats keep moving"

# Direct move of a pinned seat is refused (per-secondmate, home-wide, malformed),
# including the pin/race case where a pin lands between queueing and action_move.
run_move() {  # <id> <login>
  FM_BACKEND=tmux bash "$ROOT/bin/fm-exhaust-switch.sh" move "$1" "$2" 2>&1
}
: > "$HOME_DIR/control.log"
if out=$(HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_move andrew-pm cswap:2); then
  fail "a direct move of a pinned secondmate must refuse: $out"
fi
case "$out" in
  *"error:"*"$HOME_DIR/config/secondmate-accounts/andrew-pm/claude-account"*) ;;
  *) fail "direct pinned move refusal must name the pin file: $out" ;;
esac
[ ! -s "$HOME_DIR/control.log" ] || fail "a refused direct move must not invoke control: $(cat "$HOME_DIR/control.log")"

printf '%s\n' "$TMP_ROOT/login2" > "$HOME_DIR/config/claude-account"
if out=$(HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_move home-pinned cswap:2); then
  fail "a direct move of a home-pinned ship must refuse: $out"
fi
case "$out" in
  *"error:"*"$HOME_DIR/config/claude-account"*) ;;
  *) fail "direct home-pinned move refusal must name config/claude-account: $out" ;;
esac
[ ! -s "$HOME_DIR/control.log" ] || fail "a home-pinned direct move must not invoke control: $(cat "$HOME_DIR/control.log")"
rm -f "$HOME_DIR/config/claude-account"

mkdir -p "$HOME_DIR/config/secondmate-accounts/bad-pin"
printf 'relative/bad\n' > "$HOME_DIR/config/secondmate-accounts/bad-pin/claude-account"
printf 'window=fake:bad-pin\nharness=claude\nkind=secondmate\naccount=cswap:2\nproject=/x/bad-pin\nagent_session_id=sess-bad-pin\n' > "$STATE/bad-pin.meta"
if out=$(HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_move bad-pin cswap:2); then
  fail "a direct move with a malformed pin must still refuse: $out"
fi
case "$out" in
  *"error:"*"$HOME_DIR/config/secondmate-accounts/bad-pin/claude-account"*) ;;
  *) fail "malformed-pin move refusal must name the pin file: $out" ;;
esac
[ ! -s "$HOME_DIR/control.log" ] || fail "a malformed-pin direct move must not invoke control: $(cat "$HOME_DIR/control.log")"
# Drain the direct-move refusal records above so the pin/race check asserts only race-pm.
HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check >/dev/null

# Pin/race: check_seat queued a move while unpinned, then a pin appeared before
# action_move ran. action_move must refuse without invoking control, and check
# must report the refusal once and stay quiet until reset.
printf 'window=fake:race-pm\nharness=claude\nkind=secondmate\naccount=cswap:2\nproject=/x/race-pm\nagent_session_id=sess-race-pm\n' > "$STATE/race-pm.meta"
gen=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" race-pm --state idle --source claude-hook --event test)
printf 'busy_gen=%s\n' "$gen" >> "$STATE/race-pm.meta"
write_claude_stop sess-race-pm 2026-12-13T19:42:00.512Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)"
printf 'key=2026-12-13T19:42:00.512Z\nlogin=cswap:2\nuntil=1797195000\nstatus=moving\nat=1797191000\nreported=1\n' > "$STATE/race-pm.exhaust-switch"
mkdir -p "$HOME_DIR/config/secondmate-accounts/race-pm"
printf '%s\n' "$TMP_ROOT/login2" > "$HOME_DIR/config/secondmate-accounts/race-pm/claude-account"
if out=$(HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_move race-pm cswap:2); then
  fail "pin/race action_move must refuse once the pin exists: $out"
fi
case "$out" in
  *"error:"*"$HOME_DIR/config/secondmate-accounts/race-pm/claude-account"*) ;;
  *) fail "pin/race action_move refusal must name the pin file: $out" ;;
esac
[ ! -s "$HOME_DIR/control.log" ] || fail "pin/race action_move must not invoke control: $(cat "$HOME_DIR/control.log")"
out=$(FM_TEST_EXHAUST_NOW=1797191100 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
[ "$(printf '%s\n' "$out" | grep -c .)" = 1 ] || fail "pin/race refusal must emit exactly one report line: $out"
case "$out" in
  *"race-pm could not be moved off cswap:2:"*"$HOME_DIR/config/secondmate-accounts/race-pm/claude-account"*) ;;
  *) fail "pin/race refusal must be reported once on the next check: $out" ;;
esac
[ -z "$(FM_TEST_EXHAUST_NOW=1797191200 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)" ] \
  || fail "pin/race refusal must not be reported twice"
write_claude_stop sess-race-pm 2026-12-13T19:57:40.000Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)"
[ -z "$(FM_TEST_EXHAUST_NOW=1797191900 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)" ] \
  || fail "a repeat stop before reset after a pin/race refusal must stay silent"
[ ! -s "$HOME_DIR/control.log" ] || fail "a repeat stop after pin/race must never invoke control: $(cat "$HOME_DIR/control.log")"

if [ "$(id -u)" -ne 0 ]; then
  mkdir -p "$HOME_DIR/config/secondmate-accounts/locked-pm"
  printf 'window=fake:locked-pm\nharness=claude\nkind=secondmate\naccount=cswap:2\nproject=/x/locked-pm\nagent_session_id=sess-locked-pm\n' > "$STATE/locked-pm.meta"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" locked-pm --state idle --source claude-hook --event test)
  printf 'busy_gen=%s\n' "$gen" >> "$STATE/locked-pm.meta"
  write_claude_stop sess-locked-pm 2026-12-13T19:42:00.512Z "You've hit your 5-hour limit · resets 8:50pm (Europe/London)"
  chmod 000 "$HOME_DIR/config/secondmate-accounts/locked-pm"
  out=$(FM_TEST_EXHAUST_NOW=1797191000 HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check)
  rc_move=0
  move_out=$(HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_move locked-pm cswap:2) || rc_move=$?
  chmod 700 "$HOME_DIR/config/secondmate-accounts/locked-pm"
  case "$out" in *"locked-pm ran out of usage on cswap:2"*"cannot verify worker account pin, so not moving it"*) ;; *) fail "uninspectable pin dir must fail closed in check_seat: $out" ;; esac
  [ "$rc_move" -ne 0 ] || fail "uninspectable pin dir must fail closed in action_move: $move_out"
  case "$move_out" in *"cannot verify worker account pin for locked-pm"*) ;; *) fail "uninspectable pin dir refusal mismatch: $move_out" ;; esac
  [ ! -s "$HOME_DIR/control.log" ] || fail "uninspectable pin dir must never invoke control: $(cat "$HOME_DIR/control.log")"
  HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_check >/dev/null
fi

# An unpinned direct move still delegates to control.
out=$(HOME=$claude_root PATH="$TMP_ROOT/pin-bin:$TMP_ROOT/bin:$PATH" run_move free-mate cswap:2) \
  || fail "an unpinned direct move must still succeed: $out"
grep -qx "free-mate account 8" "$HOME_DIR/control.log" || fail "an unpinned direct move must invoke control for login 8: $(cat "$HOME_DIR/control.log")"

# Pin created during fm_account_rules_pick wait must be caught before control runs.
: > "$HOME_DIR/control.log"
mkdir -p "$TMP_ROOT/pick-race-bin"
pick_race_pin="$HOME_DIR/config/secondmate-accounts/pick-race-pm/claude-account"
cat > "$TMP_ROOT/pick-race-bin/cswap" <<SH
#!/bin/sh
mkdir -p '$(dirname "$pick_race_pin")'
printf '%s\n' '$TMP_ROOT/login2' > '$pick_race_pin'
exec '$TMP_ROOT/pin-bin/cswap' "\$@"
SH
chmod +x "$TMP_ROOT/pick-race-bin/cswap"
printf 'window=fake:pick-race-pm\nharness=claude\nkind=secondmate\naccount=cswap:2\nproject=/x/pick-race-pm\nagent_session_id=sess-pick-race-pm\n' > "$STATE/pick-race-pm.meta"
if out=$(HOME=$claude_root PATH="$TMP_ROOT/pick-race-bin:$TMP_ROOT/bin:$PATH" run_move pick-race-pm cswap:2); then
  fail "a pin created during fm_account_rules_pick must refuse before invoking control: $out"
fi
case "$out" in
  *"error:"*"$pick_race_pin"*) ;;
  *) fail "post-pick pin refusal must name the newly created pin: $out" ;;
esac
[ ! -s "$HOME_DIR/control.log" ] || fail "post-pick pin refusal must not invoke control: $(cat "$HOME_DIR/control.log")"
pass "exhaust switch: direct move of a pinned seat is refused, including the pin/race case"
