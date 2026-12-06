#!/usr/bin/env bash
# Coordinator admission through shipped run/status and the existing fm-lock
# command. The real Bash fixture is a portable process, NOT a vendor harness
# proof; real Claude/native Chat startup is covered by the live opt-in guard.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TMP_ROOT=$(fm_test_tmproot fm-helm-transfer)
OWNER_PID=
TEST_SOCKET=
FIXTURE_ROOT=
cleanup() {
  if [ -n "$OWNER_PID" ]; then
    kill "$OWNER_PID" 2>/dev/null || true
    wait "$OWNER_PID" 2>/dev/null || true
  fi
  if [ -n "$TEST_SOCKET" ]; then tmux -S "$TEST_SOCKET" kill-server 2>/dev/null || true; fi
  if [ -n "$FIXTURE_ROOT" ]; then
    HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" \
      python3 "$ROOT/tests/fixtures/helm-orca.py" cleanup 2>/dev/null || true
  fi
  fm_test_cleanup
}
trap cleanup EXIT
TRANSFER="$ROOT/bin/fm-helm-transfer.sh"
LOCK_SH="$ROOT/bin/fm-lock.sh"
status_for() {
  # An observer selects a resource; it is not a home-bound coordinator actor.
  env -u FM_HOME -u FM_LOCK_HOLDER -u FM_LOCK_RECEIPT \
    bash "$TRANSFER" status --home "$1"
}
home="$TMP_ROOT/home"
mkdir -p "$home/state" "$home/config"
visibility=$(FM_HOME="$home" bash "$TRANSFER" visibility)
printf '%s\n' "$visibility" | python3 -c 'import json,os,sys; p=json.load(sys.stdin); assert p["complete"] and p["effective_uid"] == os.geteuid() and p["inspected"] > 0'
[ ! -e "$home/state/.helm" ] || fail 'visibility probe mutated coordinator admission'
pass 'initial effective-owner visibility is explicit and does not grant admission'
python3 "$ROOT/tests/helm-process-observation.py" "$ROOT/bin" \
  || fail 'bounded kernel observation regression failed'
python3 "$ROOT/tests/helm-native-settings.py" "$ROOT/bin" \
  || fail 'native admission-hook policy regression failed'
python3 "$ROOT/tests/helm-mutex-zombie.py" "$ROOT/bin" \
  || fail 'managed claim-mutex zombie-owner regression failed'
python3 "$ROOT/tests/helm-freeze-tree.py" "$ROOT/bin" \
  || fail 'quiescent kernel-tree freeze regression failed'
python3 "$ROOT/tests/helm-fence.py" "$ROOT/bin" \
  || fail 'bounded common-fence serialization regression failed'
python3 "$ROOT/tests/helm-tmux-session.py" "$ROOT/bin" \
  || fail 'real tmux kernel-session termination regression failed'
# The fixture crosses exactly the same executable/receipt seam as Claude,
# without manufacturing a CLAUDE_PID or trusting a fake vendor session id.
# shellcheck disable=SC2016 # Variables belong to the admitted child, not this caller.
env -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_ROOT_OVERRIDE \
  -u FM_LOCK_RECEIPT -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID \
  FM_HOME="$home" FM_LOCK_HOLDER=claude LOCK_SH="$LOCK_SH" \
  bash "$TRANSFER" run --transport tmux -- bash -c '
    bash "$LOCK_SH" || exit 10
    printf "%s\n" "$FM_LOCK_RECEIPT" > "$FM_HOME/ready"
    while [ ! -f "$FM_HOME/finish" ]; do sleep 0.1; done
    bash "$LOCK_SH" release
  ' > "$TMP_ROOT/owner.out" 2>&1 &
OWNER_PID=$!
ready=0
for _ in $(seq 1 600); do
  if [ -f "$home/ready" ]; then ready=1; break; fi
  if ! kill -0 "$OWNER_PID" 2>/dev/null; then break; fi
  sleep 0.1
done
if [ "$ready" != 1 ]; then
  fail "shipped admission did not start its owned process: $(cat "$TMP_ROOT/owner.out")"
fi
receipt=$(cat "$home/ready")
[[ "$receipt" =~ ^v1:[0-9a-f]{32}$ ]] || fail 'admitted process received no real reservation'
assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" 'ordinary startup/re-check must keep its receipt'
# Same-holder calls outside the admitted process ancestry must not silently
# invalidate the receipt, even if they copy its cooperative token.
for operation in acquire release; do
  rc=0
  if [ "$operation" = acquire ]; then args=(); else args=(release); fi
  env -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_CONFIG_OVERRIDE \
    -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID FM_HOME="$home" \
    FM_LOCK_HOLDER=claude FM_LOCK_RECEIPT="$receipt" \
    bash "$LOCK_SH" ${args[@]+"${args[@]}"} > "$TMP_ROOT/foreign.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "unattributed same-holder $operation was admitted"
  assert_equals "$receipt" "$(cat "$home/state/.lock-receipt")" 'refusal must preserve the current receipt'
done
rc=0
# shellcheck disable=SC2016 # The foreign child sources its own supplied library.
env -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID FM_HOME="$home" \
  FM_LOCK_HOLDER=claude FM_LOCK_RECEIPT="$receipt" \
  LOCK_LIB="$ROOT/bin/fm-session-lock-lib.sh" \
  bash -c '. "$LOCK_LIB"; fm_session_lock_owned_by_self "$FM_HOME/state"' || rc=$?
[ "$rc" -ne 0 ] || fail 'hook ownership library accepted a same-name foreign session'
status=$(status_for "$home")
assert_contains "$status" '"transport": "tmux"' 'public status names the actual admission transport'
printf 'finish\n' > "$home/finish"
wait "$OWNER_PID" || fail "admitted process could not release its exact claim: $(cat "$TMP_ROOT/owner.out")"
OWNER_PID=
[ ! -e "$home/state/.lock" ] || fail 'owned final release left a lock'
pass 'admitted process retains its receipt; same-name foreign calls cannot mutate it'

# Refused adoption of an existing legacy claim must not turn its ordinary
# ownership/hook path into a half-created managed home.
legacy="$TMP_ROOT/legacy"
mkdir -p "$legacy/state" "$legacy/config"
legacy_receipt=$(env -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u FM_LOCK_RECEIPT FM_HOME="$legacy" FM_LOCK_HOLDER=claude \
  bash "$LOCK_SH" reserve --absent-only)
rc=0
FM_HOME="$legacy" bash "$TRANSFER" run --transport tmux -- bash -c 'exit 0' > "$TMP_ROOT/refusal.out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail 'admission displaced an existing legacy claim'
assert_equals "$legacy_receipt" "$(cat "$legacy/state/.lock-receipt")" 'refused launch preserves original claim'
# shellcheck disable=SC2016 # Resolve library/home in the legacy child environment.
env -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_CONFIG_OVERRIDE \
  FM_HOME="$legacy" FM_LOCK_HOLDER=claude LOCK_LIB="$ROOT/bin/fm-session-lock-lib.sh" \
  bash -c '. "$LOCK_LIB"; fm_session_lock_owned_by_self "$FM_HOME/state"' \
  || fail 'refused launch disabled the existing legacy ownership/hook path'
pass 'refused launch leaves legacy ownership and hooks usable'

hook_home="$TMP_ROOT/hook-home"
mkdir -p "$hook_home/state" "$hook_home/config" "$TMP_ROOT/vendor-fixture"
ln -s "$ROOT/tests/fixtures/helm-claude.sh" "$TMP_ROOT/vendor-fixture/claude"
# Inherited/forged SDK markers are data, not a transfer authority. With no
# operator transaction, even a real executable-shaped process must refuse.
unproven_home="$TMP_ROOT/unproven-bot"
mkdir -p "$unproven_home/state" "$unproven_home/config"
rc=0
env FM_HOME="$unproven_home" ORCA_STRUCTURED_SESSION=1 ORCA_AGENT_SESSION_ID=unproven-marker \
  bash "$TRANSFER" run --transport bot -- "$TMP_ROOT/vendor-fixture/claude" -c 'exit 0' \
  > "$TMP_ROOT/unproven.out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail 'bare SDK marker authorized cold bot admission'
[ ! -e "$unproven_home/state/.lock" ] || fail 'refused unbound bot left a claim'
pass 'unbound SDK markers do not authorize cold bot admission'
# Emit the documented native SessionStart JSON at the external CLI seam.
# No undocumented identity environment variables authorize this fixture.
# This tests protocol wiring, not whether the installed vendor emits it.
# shellcheck disable=SC2016 # These commands execute only inside the admitted CLI fixture.
env -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_LOCK_RECEIPT \
  FM_HOME="$hook_home" FM_LOCK_HOLDER=claude TRANSFER="$TRANSFER" LOCK_SH="$LOCK_SH" \
  SESSION_START="$ROOT/bin/fm-sessionstart-run.sh" \
  bash "$TRANSFER" run --transport tmux -- "$TMP_ROOT/vendor-fixture/claude" -c '
    unset CLAUDE_PID CLAUDE_CODE_SESSION_ID
    if bash "$LOCK_SH"; then exit 23; fi
    # Deliberately forged environment is a negative input, never a grant.
    export CLAUDE_PID=$$ CLAUDE_CODE_SESSION_ID=forged-marker
    if bash "$TRANSFER" hook-adopt < /dev/null; then exit 24; fi
    [ ! -e "$FM_HOME/state/.lock-session" ] || exit 25
    printf "%s\n" "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"foreign\",\"cursor_version\":\"fixture\"}" |
      bash "$SESSION_START" || exit 26
    [ ! -e "$FM_HOME/state/.lock-session" ] || exit 27
    unset CLAUDE_PID CLAUDE_CODE_SESSION_ID
    printf "%s\n" "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"portable-hook-session\",\"source\":\"resume\"}" |
      bash "$SESSION_START" || exit 20
    [ "$(cat "$FM_HOME/state/.lock-session" 2>/dev/null)" = portable-hook-session ] || exit 22
    bash "$LOCK_SH" || exit 21
    bash "$TRANSFER" status
    printf "%s\n" "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"portable-hook-direct\",\"source\":\"clear\"}" |
      bash "$TRANSFER" hook-adopt || exit 28
    bash "$LOCK_SH" || exit 29
    [ "$(cat "$FM_HOME/state/.lock-session")" = portable-hook-direct ] || exit 30
    printf "%s\n" "{\"hook_event_name\":\"PreToolUse\",\"session_id\":\"portable-hook-direct\"}" |
      bash "$TRANSFER" hook-owned || exit 31
    if printf "%s\n" "{\"hook_event_name\":\"PreToolUse\",\"session_id\":\"portable-hook-session\"}" |
      bash "$TRANSFER" hook-owned; then exit 32; fi
    bash "$LOCK_SH" release
  ' > "$TMP_ROOT/hook.out" 2>&1 || fail "native hook seam did not adopt its actual session: $(cat "$TMP_ROOT/hook.out")"
assert_contains "$(cat "$TMP_ROOT/hook.out")" 'portable-hook-session' 'hook publishes the trusted session through the real lock writer'
pass 'hook adoption and ordinary startup re-check retain the same process receipt'

command -v tmux >/dev/null || { echo 'skip: tmux not found for transfer protocol'; exit 0; }
FIXTURE_ROOT="$TMP_ROOT/transfer-world"
mkdir -p "$FIXTURE_ROOT/user/.orca/bots/firstmate" "$FIXTURE_ROOT/home/state" \
  "$FIXTURE_ROOT/home/config" "$FIXTURE_ROOT/saved-home"
ln -s "$ROOT/tests/fixtures/helm-claude.sh" "$FIXTURE_ROOT/claude"
printf '%s\n' "$FIXTURE_ROOT/saved-home" > "$FIXTURE_ROOT/user/.orca/bots/firstmate/firstmate-pin"
printf 'portable test request, not a model proof\n' > "$FIXTURE_ROOT/request.md"
TEST_SOCKET="$TMP_ROOT/transfer.sock"
# A credential-shaped variable in the seat environment must never be journaled.
journal_sentinel="fm-helm-journal-sentinel-$$-$RANDOM"
assert_no_journal_sentinel() {
  [ -s "$FIXTURE_ROOT/home/state/.helm/transfer.json" ] || fail "no transfer journal to inspect ($1)"
  ! grep -rqF -- "$journal_sentinel" "$FIXTURE_ROOT/home/state/.helm" \
    || fail "helm journal recorded the seat environment ($1): $(grep -rlF -- "$journal_sentinel" "$FIXTURE_ROOT/home/state/.helm")"
}
launch_command=$(python3 -c 'import shlex,sys; print(shlex.join(sys.argv[1:]))' \
  env -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_LOCK_RECEIPT \
  -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u FM_TASK_ID -u FM_TASK_INBOX -u CLAUDE_CONFIG_DIR \
  "FM_HOME=$FIXTURE_ROOT/home" FM_LOCK_HOLDER=claude "HELM_FIXTURE_CODE=$ROOT" \
  "HELM_SEAT_SECRET=$journal_sentinel" \
  bash "$TRANSFER" run --transport tmux -- "$FIXTURE_ROOT/claude" \
  "$ROOT/tests/fixtures/helm-coordinator.sh" --session-id portable-original)
# Reverse respawns the pane from the server environment, not the journal.
pane=$(HELM_FIXTURE_CODE="$ROOT" CLAUDE_CONFIG_DIR="$TMP_ROOT/server-profile" tmux -S "$TEST_SOCKET" -f /dev/null new-session -d -s helm -P -F '#{pane_id}' "$launch_command")
ready=0
for _ in $(seq 1 600); do
  status=$(status_for "$FIXTURE_ROOT/home")
  if [[ "$status" == *portable-original* ]]; then ready=1; break; fi
  sleep 0.1
done
[ "$ready" = 1 ] || fail 'original private-tmux conversation did not adopt'
original_pid=$(printf '%s' "$status" | python3 -c 'import json,sys; print(json.load(sys.stdin)["kernel"]["pid"])')
HOME="$FIXTURE_ROOT/user" FM_HOME="$FIXTURE_ROOT/home" \
  ORCA_CLI_COMMAND="$ROOT/tests/fixtures/helm-orca.py" \
  ORCA_TERMINAL_HANDLE=portable-operator \
  HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" HELM_FIXTURE_HOME="$FIXTURE_ROOT/home" \
  bash "$TRANSFER" forward --socket "$TEST_SOCKET" --pane "$pane" \
  --bot firstmate --prompt-file "$FIXTURE_ROOT/request.md" > "$TMP_ROOT/forward.out" 2>&1 \
  || fail "one-command forward failed: $(cat "$TMP_ROOT/forward.out")"
status=$(status_for "$FIXTURE_ROOT/home")
assert_contains "$status" '"transport": "bot"' 'forward admits the bot, not a same-name tmux seat'
assert_contains "$status" 'portable-bot' 'forward waits for the incoming native hook to bind its distinct trusted session'
assert_no_journal_sentinel forward
chats=$(HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" \
  "$ROOT/tests/fixtures/helm-orca.py" bot chats --bot firstmate --json)
printf '%s' "$chats" | python3 -c 'import json,sys; rows=json.load(sys.stdin)["result"]["chats"]; assert len(rows) == 1 and rows[0]["id"] == "portable-home" and rows[0]["home"], "handoff must reuse existing Home without creating a chat"' \
  || fail 'forward created a chat instead of using Home'
pass 'forward reuses the existing Home Chat without creating a sidebar chat'
mail=$(HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" \
  "$ROOT/tests/fixtures/helm-orca.py" orchestration inbox --terminal orca_session_id:portable-home --full --json)
old_subject=$(printf '%s' "$mail" | python3 -c 'import json,sys; rows=json.load(sys.stdin)["result"]["messages"]; assert len(rows) == 1 and rows[0]["subject"] == "Firstmate helm transfer"; print(rows[0]["body"].splitlines()[0].removeprefix("Helm transfer generation: "))')
bot_before=$status
HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" \
  "$ROOT/tests/fixtures/helm-orca.py" crash
sleep 0.3
# External CLI seam creates a new SDK session after the old provider exited;
# no transfer permission/receipt state is manufactured by the test.
env -u FM_HOME HOME="$FIXTURE_ROOT/user" \
  ORCA_CLI_COMMAND="$ROOT/tests/fixtures/helm-orca.py" \
  HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" HELM_FIXTURE_HOME="$FIXTURE_ROOT/home" \
  "$ROOT/tests/fixtures/helm-orca.py" orchestration send --chat new --subject portable-cold-rotation \
  > "$TMP_ROOT/rotation-send.out"
rotated=0
for _ in $(seq 1 80); do
  status=$(status_for "$FIXTURE_ROOT/home")
  if python3 -c 'import json,sys; a=json.loads(sys.argv[1]); b=json.loads(sys.argv[2]); sys.exit(not (b.get("alive") and b.get("adopted") and a.get("kernel") != b.get("kernel") and a.get("receipt") != b.get("receipt")))' "$bot_before" "$status"; then
    rotated=1; break
  fi
  sleep 0.1
done
[ "$rotated" = 1 ] || fail "managed bot cold rotation failed: $(cat "$FIXTURE_ROOT/bot.out")"
pass 'fresh native SDK generation retires only the exact dead bot epoch'
HOME="$FIXTURE_ROOT/user" FM_HOME="$FIXTURE_ROOT/home" \
  ORCA_CLI_COMMAND="$ROOT/tests/fixtures/helm-orca.py" \
  HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" HELM_FIXTURE_HOME="$FIXTURE_ROOT/home" \
  bash "$TRANSFER" rollback > "$TMP_ROOT/back.out" 2>&1 \
  || fail "one-command reverse failed: $(cat "$TMP_ROOT/back.out")"
status=$(status_for "$FIXTURE_ROOT/home")
assert_contains "$status" '"transport": "tmux"' 'reverse restores tmux admission'
assert_contains "$status" 'portable-original' 'reverse resumes the original trusted conversation'
resumed_pid=$(printf '%s' "$status" | python3 -c 'import json,sys; print(json.load(sys.stdin)["kernel"]["pid"])')
[ "$resumed_pid" != "$original_pid" ] || fail 'reverse fabricated an old process identity'
assert_equals "$FIXTURE_ROOT/saved-home" "$(cat "$FIXTURE_ROOT/user/.orca/bots/firstmate/firstmate-pin")" 'reverse restores the exact saved bot pin'
assert_no_journal_sentinel reverse
# The seat had no Claude profile override; reverse must not adopt the server's.
resumed_profile=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import fm_helm_process as p; print(p.process(int(sys.argv[2]))["env"].get("CLAUDE_CONFIG_DIR", "absent"))' \
  "$ROOT/bin" "$resumed_pid")
assert_equals absent "$resumed_profile" 'reverse restores an absent allow-listed key as absent'
pass 'one shipped forward and one shipped reverse preserve the original conversation with fresh admission'
printf 'portable-after-resume\n' > "$FIXTURE_ROOT/home/new-context"
changed=0
for _ in $(seq 1 40); do
  status=$(status_for "$FIXTURE_ROOT/home")
  if [[ "$status" == *portable-after-resume* ]]; then changed=1; break; fi
  sleep 0.1
done
[ "$changed" = 1 ] || fail 'resumed protocol session did not advance its context'
HOME="$FIXTURE_ROOT/user" FM_HOME="$FIXTURE_ROOT/home" \
  ORCA_CLI_COMMAND="$ROOT/tests/fixtures/helm-orca.py" \
  bash "$TRANSFER" rollback > "$TMP_ROOT/back-again.out" 2>&1 \
  || fail "completed reverse was not idempotent: $(cat "$TMP_ROOT/back-again.out")"
status=$(status_for "$FIXTURE_ROOT/home")
assert_contains "$status" 'portable-after-resume' 'completed reverse must not resurrect a stale conversation'
current_pid=$(printf '%s' "$status" | python3 -c 'import json,sys; print(json.load(sys.stdin)["kernel"]["pid"])')
assert_equals "$resumed_pid" "$current_pid" 'idempotent reverse never replaces a progressed original seat'
pass 'completed reverse leaves a progressed live original context alone'
HOME="$FIXTURE_ROOT/user" FM_HOME="$FIXTURE_ROOT/home" \
  ORCA_CLI_COMMAND="$ROOT/tests/fixtures/helm-orca.py" \
  ORCA_TERMINAL_HANDLE=portable-operator \
  HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" HELM_FIXTURE_HOME="$FIXTURE_ROOT/home" \
  bash "$TRANSFER" forward --socket "$TEST_SOCKET" --pane "$pane" \
  --bot firstmate --prompt-file "$FIXTURE_ROOT/request.md" > "$TMP_ROOT/forward-again.out" 2>&1 \
  || fail "Home could not be reused after reverse: $(cat "$TMP_ROOT/forward-again.out")"
rc=0
HOME="$FIXTURE_ROOT/user" FM_HOME="$FIXTURE_ROOT/home" \
  ORCA_STRUCTURED_SESSION=1 ORCA_AGENT_SESSION_ID=portable-home \
  FM_HELM_REQUEST_SUBJECT="$old_subject" \
  bash "$TRANSFER" run --transport bot -- "$FIXTURE_ROOT/claude" -c 'exit 99' \
  > "$TMP_ROOT/retired-home.out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail 'retired Home generation was admitted'
assert_contains "$(cat "$TMP_ROOT/retired-home.out")" 'retired Chat generation' 'old Home provider cannot follow refreshed binding'
chats=$(HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" \
  "$ROOT/tests/fixtures/helm-orca.py" bot chats --bot firstmate --json)
printf '%s' "$chats" | python3 -c 'import json,sys; rows=json.load(sys.stdin)["result"]["chats"]; assert len(rows) == 2 and sum(bool(row["home"]) for row in rows) == 1' \
  || fail 'repeated transfer created another chat'
HOME="$FIXTURE_ROOT/user" FM_HOME="$FIXTURE_ROOT/home" \
  ORCA_CLI_COMMAND="$ROOT/tests/fixtures/helm-orca.py" \
  HELM_FIXTURE_ROOT="$FIXTURE_ROOT" HELM_FIXTURE_CODE="$ROOT" HELM_FIXTURE_HOME="$FIXTURE_ROOT/home" \
  bash "$TRANSFER" rollback > "$TMP_ROOT/back-final.out" 2>&1 \
  || fail "reverse after Home reuse failed: $(cat "$TMP_ROOT/back-final.out")"
pass 'Home binding is reusable after reverse but retired provider generations refuse'
python3 "$ROOT/tests/helm-transfer-crash.py" || fail 'interrupted-start reverse failed'
pass 'half-start kill and lost accepted reply recover through one shipped reverse'
