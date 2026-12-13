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
