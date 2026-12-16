#!/usr/bin/env bash
# tests/fm-inbox.test.sh - captain inbox capture, receipts, replies, readiness.
#
# Covers the durable order contract: request-id idempotency, the crash window
# between save and announce, saved-but-unannounced repair, the unknown
# announced state of notes that predate the marker, bounded receipts JSON with
# omission disclosure, the reply cursor's strict order, and the readiness
# projection's model-aware verdict and unknown path. Human note/list/drain
# behaviour stays unchanged when the new flags are omitted.
set -euo pipefail

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-inbox)
INBOX_BIN="$ROOT/bin/fm-inbox.sh"
LOCK_BIN="$ROOT/bin/fm-lock.sh"

make_home() {
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state" "$home/data" "$home/config"
  printf '%s\n' "$home"
}

run_inbox() {
  local home=$1
  shift
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_CONFIG_OVERRIDE="$home/config" "$INBOX_BIN" "$@"
}

run_lock() {
  local home=$1
  shift
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$LOCK_BIN" "$@"
}

json_get() {
  python3 -c 'import json,sys
v=json.load(sys.stdin)
for k in sys.argv[1:]:
    if isinstance(v, list) and k.lstrip("-").isdigit():
        v=v[int(k)]
    else:
        v=v[k]
print(v)' "$@"
}

count_notes() {
  find "$1/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' '
}

count_wakes() {
  if [ -f "$1/state/.wake-queue" ]; then
    grep -c 'inbox:' "$1/state/.wake-queue" || true
  else
    printf '0\n'
  fi
}

# --- home selection must be explicit before any code-root writes ------------

code_root="$TMP_ROOT/no-home-code"
mkdir -p "$code_root/state"
cp -R "$ROOT/bin" "$code_root/bin"
for home_mode in unset empty; do
  home_env=(env -u FM_HOME -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE)
  [ "$home_mode" != empty ] || home_env+=(FM_HOME=)
  set +e
  out=$("${home_env[@]}" bash "$code_root/bin/fm-inbox.sh" note "must not disappear" 2>&1)
  code=$?
  set -e
  expect_code 1 "$code" "$home_mode FM_HOME must refuse note"
  assert_contains "$out" "FM_HOME is not set" "refusal must name the missing home"
  assert_equals "" "$(find "$code_root/state" -mindepth 1 -print)" \
    "refusing a note must write neither an inbox record nor a wake"
done
pass "unset and empty FM_HOME refuse note without writing to the code root"

for subcommand in announce reply receipts ready say status ask list drain; do
  set +e
  out=$(env -u FM_HOME -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
    bash "$code_root/bin/fm-inbox.sh" "$subcommand" 2>&1)
  code=$?
  set -e
  expect_code 1 "$code" "$subcommand must refuse the implicit code-root home"
  assert_contains "$out" "FM_HOME is not set" "$subcommand must require an explicit home"
done
assert_equals "" "$(find "$code_root/state" -mindepth 1 -print)" \
  "home-dependent subcommands must leave the code root untouched"
out=$(env -u FM_HOME bash "$code_root/bin/fm-inbox.sh" --help) \
  || fail "help must work without FM_HOME"
assert_contains "$out" "FM_HOME" "help must explain home selection"
pass "every home-dependent subcommand requires FM_HOME while help remains available"

# --- task steering records: an empty listing is success, not a glob error ---

home=$(make_home task-list)
task_inbox="$home/state/task's space.inbox"
mkdir -p "$task_inbox/handled"
out=$(run_inbox "$home" list --task-inbox "$task_inbox") \
  || fail "listing an empty steering inbox should succeed"
assert_equals "" "$out" "empty steering inbox should print no paths"
out=$(run_inbox "$home" list --task-inbox "$home/state/absent.inbox") \
  || fail "listing an absent steering inbox should succeed"
assert_equals "" "$out" "absent steering inbox should print no paths"
pass "task inbox listing succeeds silently with no pending records"

for name in 1000 002 999 010; do
  printf 'pending\n' > "$task_inbox/$name.msg"
done
printf 'handled\n' > "$task_inbox/handled/001.msg"
printf 'unrelated\n' > "$task_inbox/ignored.note"
mkdir "$task_inbox/003.msg"
out=$(env -u FM_HOME bash "$INBOX_BIN" list --task-inbox "$task_inbox") \
  || fail "explicitly addressed steering listings must work without FM_HOME"
expected=$(printf '%s\n' "$task_inbox/002.msg" "$task_inbox/010.msg" \
  "$task_inbox/999.msg" "$task_inbox/1000.msg")
assert_equals "$expected" "$out" "only pending message files should print, in numeric order"
[ ! -s "$home/state/.wake-queue" ] || fail "listing steering records must not queue a wake"
pass "task inbox listing is read-only and orders pending records across sequence widths"

# --- moved-home refusal happens before any inbox or wake write ---------------

home=$(make_home moved)
printf 'hetzner-ax102:/srv/firstmate-homes/moved\n' > "$home/config/inbox-moved-to"
set +e
out=$(run_inbox "$home" note --request-id moved-test --json "TEST moved home" 2>&1)
code=$?
set -e
expect_code 1 "$code" "a moved home's old inbox must refuse note"
assert_contains "$out" "hetzner-ax102:/srv/firstmate-homes/moved" \
  "refusal must name the current destination"
assert_equals "" "$(find "$home/state" -mindepth 1 -print)" \
  "refusal must create no inbox, reservation, staging file, or wake"
pass "a moved home refuses capture before creating anything"

home=$(make_home moved-existing)
note=$(run_inbox "$home" note --request-id existing --json "TEST before move")
id=$(printf '%s' "$note" | json_get id)
printf 'hetzner-ax102:/srv/firstmate-homes/moved\n' > "$home/config/inbox-moved-to"
for subcommand in note announce reply say drain; do
  case "$subcommand" in
    note) args=(--request-id existing --json "TEST replay after move") ;;
    announce) args=("$id") ;;
    reply) args=("$id" "TEST reply after move") ;;
    say) args=("$TMP_ROOT/absent.wav") ;;
    drain) args=(--ack "$id") ;;
  esac
  set +e
  out=$(run_inbox "$home" "$subcommand" "${args[@]}" 2>&1)
  code=$?
  set -e
  expect_code 1 "$code" "$subcommand must refuse a moved home"
  assert_contains "$out" "moved to hetzner-ax102:/srv/firstmate-homes/moved" \
    "$subcommand must refuse at the location guard, before other effects"
done
assert_equals "1" "$(count_notes "$home")" "refusal must leave the old note pending"
assert_equals "1" "$(count_wakes "$home")" "refusal must not announce again"
for subcommand in list drain status receipts; do
  run_inbox "$home" "$subcommand" >/dev/null || fail "$subcommand must remain readable"
done
pass "all inbox mutations refuse after a move, while old records stay readable"

other=$(make_home moved-overrides)
set +e
out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$other/state" FM_DATA_OVERRIDE="$other/data" \
  FM_CONFIG_OVERRIDE="$other/config" bash "$INBOX_BIN" note "TEST override bypass" 2>&1)
code=$?
set -e
expect_code 1 "$code" "state/data/config overrides must not hide the home's move marker"
assert_contains "$out" "hetzner-ax102:/srv/firstmate-homes/moved" "override refusal names destination"
assert_equals "" "$(find "$other/state" -mindepth 1 -print)" "overridden state must stay untouched"
pass "home location cannot be bypassed through operational directory overrides"

for marker_case in empty multiline relative invalid-host directory dangling-symlink; do
  home=$(make_home "moved-invalid-$marker_case")
  marker="$home/config/inbox-moved-to"
  case "$marker_case" in
    empty) : > "$marker" ;;
    multiline) printf 'hetzner-ax102:/srv/moved\nsecond-line\n' > "$marker" ;;
    relative) printf 'hetzner-ax102:relative/home\n' > "$marker" ;;
    invalid-host) printf -- '-option:/srv/moved\n' > "$marker" ;;
    directory) mkdir "$marker" ;;
    dangling-symlink) ln -s "$home/absent" "$marker" ;;
  esac
  set +e
  out=$(run_inbox "$home" note "TEST invalid marker" 2>&1)
  code=$?
  set -e
  expect_code 1 "$code" "$marker_case move marker must fail closed"
  assert_contains "$out" "invalid move marker: $marker" "failure must identify the marker to repair"
  assert_equals "" "$(find "$home/state" -mindepth 1 -print)" "invalid marker must not permit capture"
done
pass "malformed and unsafe move markers fail closed with an actionable error"

# --- human note path is unchanged without the new flags ---------------------

home=$(make_home human)
out=$(env -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE FM_HOME="$home" \
  bash "$INBOX_BIN" note "hello from the terminal") \
  || fail "plain note with only FM_HOME should succeed"
assert_contains "$out" "queued " "plain note should print queued <id>"
assert_contains "$out" "firstmate will pick this up at its next check." \
  "plain note should keep its human announcement line"
assert_equals "1" "$(count_notes "$home")" "plain note should write one record"
assert_equals "1" "$(count_wakes "$home")" "plain note should append one wake"
list_out=$(run_inbox "$home" list) || fail "list should succeed"
assert_contains "$list_out" "hello from the terminal" "list should show the body"
pass "plain note, list, and wake stay on the historical human path"

# Large external batches must finish well inside the poller's 30-second limit,
# including on stock macOS /bin/bash 3.2. Use stdin, as the real caller does.
home=$(make_home large-body)
python3 - "$INBOX_BIN" "$home" <<'PY' || fail "large-body delivery or empty-body refusal failed"
import json
import os
import signal
import subprocess
import sys
import time

inbox, home = sys.argv[1:]
env = dict(os.environ, FM_HOME=home, FM_STATE_OVERRIDE=home + "/state",
           FM_DATA_OVERRIDE=home + "/data", FM_CONFIG_OVERRIDE=home + "/config")
body = (b" \tbatch line\n" * 24000)[:259999] + b"X"


def call(*args, body=None):
    started = time.monotonic()
    proc = subprocess.Popen(["/bin/bash", inbox, *args], env=env,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, start_new_session=True)
    try:
        out, err = proc.communicate(body, timeout=5)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        proc.communicate()
        raise SystemExit(f"{args[0]} did not finish within 5 seconds")
    return proc.returncode, out, err, time.monotonic() - started


rc, out, err, elapsed = call("note", "--request-id", "large-batch", "--json", "-", body=body)
assert rc == 0, err.decode()
result = json.loads(out)
assert result["saved"] and result["announced"], result
note_id = result["id"]
print(f"260000-byte note queued in {elapsed:.3f}s via /bin/bash", flush=True)

# Rejections must not reserve request ids, queue wakes, or consume the reply slot.
for blank in (b"", b"   ", b"\t\r\n\v\f", b" \t\r\n" * 65000):
    for args, message in (
        (("note", "--request-id", "blank-batch", "--json", "-"),
         b"refusing to queue an empty note"),
        (("reply", "--json", note_id, "-"), b"refusing to record an empty reply"),
    ):
        rc, out, err, _ = call(*args, body=blank)
        assert rc == 1 and message in err, (args[0], rc, err.decode())

rc, out, err, elapsed = call("reply", "--json", note_id, "-", body=body)
assert rc == 0, err.decode()
assert json.loads(out)["outcome"] == "created"
print(f"260000-byte reply recorded in {elapsed:.3f}s via /bin/bash", flush=True)
rc, out, err, _ = call("receipts", "--all-pending", "--all-replies")
assert rc == 0, err.decode()
receipts = json.loads(out)
assert len(receipts["pending"]) == 1, "blank notes must not be queued"
assert receipts["pending"][0]["body"] == body.decode(), "note body changed"
assert receipts["replies"][0]["body"] == body.decode(), "reply body changed"
rc, out, err, _ = call("note", "--request-id", "blank-batch", "--json", "now valid")
assert rc == 0 and json.loads(out)["outcome"] == "created", "blank note reserved its request id"
PY
assert_equals "2" "$(count_wakes "$home")" "refused blank notes must not queue wakes"
pass "260 KB notes and replies finish promptly, preserve text, and refuse blank bodies"

# A saved note whose wake fails still exits 1 for callers that omit the new flags.
isolated="$TMP_ROOT/isolated"
mkdir -p "$isolated/bin"
cp "$INBOX_BIN" "$isolated/bin/fm-inbox.sh"
chmod +x "$isolated/bin/fm-inbox.sh"
home=$(make_home human-wake-fail)
set +e
fail_out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
  "$isolated/bin/fm-inbox.sh" note "saved but not announced" 2>&1)
fail_code=$?
set -e
expect_code 1 "$fail_code" "plain note still exits 1 when announcement fails"
assert_equals "1" "$(count_notes "$home")" \
  "plain note is saved even when announcement fails"
assert_contains "$fail_out" "queued " "plain note still prints queued before the failure"
assert_contains "$fail_out" "NOT woken" "plain note still reports the wake failure"
pass "plain note keeps exit 1 for a saved-but-unannounced failure"

# --- first note on a home with no wake queue yet ----------------------------
# Some awk builds still run END, then exit non-zero, when a named input file
# is missing; the sequence scan must not append its fallback to that output.

system_awk=$(command -v awk)
fail_awk_dir="$TMP_ROOT/print-then-fail-awk"
mkdir -p "$fail_awk_dir"
cat > "$fail_awk_dir/awk" <<EOF
#!/usr/bin/env bash
missing=0
args=()
for arg in "\$@"; do
  case "\$arg" in
    /*) if [ ! -e "\$arg" ]; then missing=1; arg=/dev/null; fi ;;
  esac
  args+=("\$arg")
done
"$system_awk" "\${args[@]}" || exit
[ "\$missing" = 0 ] || exit 2
EOF
chmod +x "$fail_awk_dir/awk"
for awk_mode in system print-then-fail; do
  home=$(make_home "first-note-$awk_mode")
  awk_path=$PATH
  [ "$awk_mode" = system ] || awk_path="$fail_awk_dir:$PATH"
  set +e
  out=$(PATH="$awk_path" run_inbox "$home" note "first note on a fresh home" 2>&1)
  code=$?
  set -e
  expect_code 0 "$code" "$awk_mode awk: first note on a home with no wake queue should succeed: $out"
  assert_equals "1" "$(count_notes "$home")" "$awk_mode awk: first note should be saved"
  assert_equals "1	check" "$(awk -F '\t' '$4 ~ /^inbox:/ { print $2 "\t" $3 }' "$home/state/.wake-queue")" \
    "$awk_mode awk: first note should append its check wake as sequence 1"
  assert_equals "" "$(find "$home/state" -maxdepth 1 -name '.wake-queue.lock*' -print)" \
    "$awk_mode awk: first note should release the wake-queue lock"
done
pass "the first note on a home with no wake queue appends sequence 1 and releases the lock"

# --- duplicate request id returns the original identity ---------------------

home=$(make_home idempotent)
body=$'line one\nline two\n'
first=$(printf '%s' "$body" | run_inbox "$home" note --request-id req-1 --json -) \
  || fail "first request-id note should succeed"
first_id=$(printf '%s' "$first" | json_get id)
assert_equals "created" "$(printf '%s' "$first" | json_get outcome)" \
  "first submission is created"
assert_equals "True" "$(printf '%s' "$first" | json_get saved)" \
  "first submission is saved"
assert_equals "True" "$(printf '%s' "$first" | json_get announced)" \
  "first submission is announced"
assert_equals "req-1" "$(printf '%s' "$first" | json_get request_id)" \
  "receipt carries the request id"

second=$(printf '%s' "$body" | run_inbox "$home" note --request-id req-1 --json -) \
  || fail "replay of the same request id should succeed"
assert_equals "replay" "$(printf '%s' "$second" | json_get outcome)" \
  "repeat request id is a replay, not a second create"
assert_equals "$first_id" "$(printf '%s' "$second" | json_get id)" \
  "replay returns the original note id"
assert_equals "1" "$(count_notes "$home")" \
  "the same request id must not create a second note"
assert_equals "1" "$(count_wakes "$home")" \
  "replay of an already-announced note must not append a second wake"
replay_human=$(run_inbox "$home" note --request-id req-1 "line one") \
  || fail "human replay should succeed"
assert_contains "$replay_human" "replay $first_id" \
  "human replay is distinguishable from queued"
assert_equals "1" "$(count_notes "$home")" "human replay still does not duplicate"
pass "the same request id returns the original note as a distinguishable replay"

# --- crash window: reservation exists, note not yet published ---------------

home=$(make_home crash-reserve)
mkdir -p "$home/state/inbox/.requests"
crash_id="1700000000-crashwin"
printf '%s\n' "$crash_id" > "$home/state/inbox/.requests/crash-rid"
assert_absent "$home/state/inbox/$crash_id.note" \
  "fixture starts with a reservation and no published note"
crash_out=$(run_inbox "$home" note --request-id crash-rid --json "recover me") \
  || fail "retry after a reservation-only crash should complete the original note"
assert_equals "replay" "$(printf '%s' "$crash_out" | json_get outcome)" \
  "completing a reserved request id is a replay of that request"
assert_equals "$crash_id" "$(printf '%s' "$crash_out" | json_get id)" \
  "the reserved note id is reused"
assert_present "$home/state/inbox/$crash_id.note" \
  "the retry publishes the reserved note rather than minting a new id"
assert_equals "1" "$(count_notes "$home")" \
  "crash-window retry leaves exactly one note"
assert_grep "recover me" "$home/state/inbox/$crash_id.note" \
  "the completed note carries the caller's body"
pass "a crash between recording the request id and publishing the note reuses the original id"

# --- saved-but-unannounced, then repair without a second note ---------------

home=$(make_home announce-fail)
set +e
saved_out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
  "$isolated/bin/fm-inbox.sh" note --request-id repair-1 --json "please announce" 2>/dev/null)
saved_code=$?
set -e
expect_code 3 "$saved_code" "request-id note exits 3 when saved but not announced"
assert_equals "created" "$(printf '%s' "$saved_out" | json_get outcome)" \
  "first isolated submit is created"
assert_equals "True" "$(printf '%s' "$saved_out" | json_get saved)" \
  "isolated submit saved the note"
assert_equals "False" "$(printf '%s' "$saved_out" | json_get announced)" \
  "isolated submit could not announce"
saved_id=$(printf '%s' "$saved_out" | json_get id)
assert_equals "1" "$(count_notes "$home")" "isolated submit wrote one note"
assert_equals "0" "$(count_wakes "$home")" "isolated submit wrote no wake"

set +e
replay_fail=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
  "$isolated/bin/fm-inbox.sh" note --request-id repair-1 --json "please announce" 2>/dev/null)
replay_fail_code=$?
set -e
expect_code 3 "$replay_fail_code" "replay while still unannounced also exits 3"
assert_equals "replay" "$(printf '%s' "$replay_fail" | json_get outcome)" \
  "retry with the same request id is a replay"
assert_equals "$saved_id" "$(printf '%s' "$replay_fail" | json_get id)" \
  "unannounced retry keeps the original id"
assert_equals "1" "$(count_notes "$home")" \
  "unannounced retry must not create a second note"

repair=$(run_inbox "$home" note --request-id repair-1 --json "please announce") \
  || fail "replay with a working announcer should repair the wake"
assert_equals "replay" "$(printf '%s' "$repair" | json_get outcome)" \
  "repair is still a replay"
assert_equals "True" "$(printf '%s' "$repair" | json_get announced)" \
  "repair announces the existing note"
assert_equals "$saved_id" "$(printf '%s' "$repair" | json_get id)" \
  "repair keeps the original id"
assert_equals "1" "$(count_notes "$home")" "repair does not create a second note"
assert_equals "1" "$(count_wakes "$home")" "repair appends exactly one wake"

already=$(run_inbox "$home" announce --json "$saved_id") \
  || fail "announce of an already-announced note should succeed"
assert_equals "replay" "$(printf '%s' "$already" | json_get outcome)" \
  "second announce is already-announced"
assert_equals "1" "$(count_wakes "$home")" \
  "already-announced must not append another wake"
home=$(make_home announce-repair)
set +e
unannounced=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
  "$isolated/bin/fm-inbox.sh" note --request-id repair-2 --json "announce me" 2>/dev/null)
set -e
unannounced_id=$(printf '%s' "$unannounced" | json_get id)
assert_equals "0" "$(count_wakes "$home")" "the isolated submit wrote no wake"
repaired=$(run_inbox "$home" announce "$unannounced_id") \
  || fail "announce should repair a note this version saved but could not announce"
assert_contains "$repaired" "announced $unannounced_id" "the repair reports the announcement"
assert_equals "1" "$(count_wakes "$home")" "repairing appends exactly one wake"
pass "saved-but-unannounced notes are repairable without creating a second note"

# A note firstmate already acknowledged needs no wake, so neither the repair
# path nor a request-id replay appends one.
home=$(make_home announce-acked)
set +e
acked=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
  "$isolated/bin/fm-inbox.sh" note --request-id acked-1 --json "drained before repair" 2>/dev/null)
set -e
acked_id=$(printf '%s' "$acked" | json_get id)
run_inbox "$home" drain --ack "$acked_id" >/dev/null || fail "drain --ack failed"
acked_repair=$(run_inbox "$home" announce --json "$acked_id") \
  || fail "announce of an acknowledged note should succeed without waking"
assert_equals "True" "$(printf '%s' "$acked_repair" | json_get acknowledged)" \
  "announce reports the note as already acknowledged"
assert_equals "False" "$(printf '%s' "$acked_repair" | json_get announced)" \
  "announce does not claim a wake it never appended"
acked_human=$(run_inbox "$home" announce "$acked_id") \
  || fail "human announce of an acknowledged note should succeed"
assert_contains "$acked_human" "already-acknowledged $acked_id" \
  "human announce names the acknowledgement"
acked_replay=$(run_inbox "$home" note --request-id acked-1 --json "drained before repair") \
  || fail "replay of an acknowledged note should exit 0"
assert_equals "replay" "$(printf '%s' "$acked_replay" | json_get outcome)" \
  "retry of an acknowledged note is a replay"
assert_equals "True" "$(printf '%s' "$acked_replay" | json_get acknowledged)" \
  "replay reports the note as already acknowledged"
assert_equals "0" "$(count_wakes "$home")" \
  "an acknowledged note never gets a repair wake"
pass "repair and replay do not wake firstmate for an already-acknowledged note"

# --- bounded receipts JSON, omission disclosure, reply cursor ---------------

json_len() {  # <key>
  python3 -c 'import json,sys; print(len(json.load(sys.stdin)[sys.argv[1]]))' "$1"
}

home=$(make_home receipts)
ids=""
i=0
while [ "$i" -lt 21 ]; do
  ids="$ids $(run_inbox "$home" note --request-id "bulk-$i" "bulk body $i" \
    | sed -n 's/^queued //p')"
  i=$((i + 1))
done

receipts=$(run_inbox "$home" receipts) || fail "receipts should succeed"
assert_equals "fm-inbox-receipts.v1" "$(printf '%s' "$receipts" | json_get schema)" \
  "receipts use the receipts schema"
assert_equals "20" "$(printf '%s' "$receipts" | json_len pending)" \
  "pending list is bounded without a reveal flag"
assert_contains "$receipts" "pending notes omitted by bound: 1" \
  "receipts disclose how many pending notes they omitted"
assert_contains "$receipts" "pass --all-pending" \
  "omission names the flag that reveals pending notes"
assert_contains "$receipts" '"acknowledged":false' "pending notes are not acknowledged"

all_receipts=$(run_inbox "$home" receipts --all-pending) \
  || fail "unbounded receipts should succeed"
assert_equals "21" "$(printf '%s' "$all_receipts" | json_len pending)" \
  "--all-pending reveals every pending note"
assert_equals "[]" "$(printf '%s' "$all_receipts" | python3 -c 'import json,sys; print(json.load(sys.stdin)["omitted"])')" \
  "revealing every row leaves omitted empty"

# shellcheck disable=SC2086 # deliberate word splitting: one id per --ack arg.
run_inbox "$home" drain --ack $ids >/dev/null || fail "drain --ack of the bulk notes failed"
handled_receipts=$(run_inbox "$home" receipts) || fail "receipts after drain should succeed"
assert_equals "20" "$(printf '%s' "$handled_receipts" | json_len handled)" \
  "handled list is bounded without a reveal flag"
assert_contains "$handled_receipts" "handled notes omitted by bound: 1" \
  "receipts disclose how many handled notes they omitted"
assert_contains "$handled_receipts" "pass --all-handled" \
  "omission names the flag that reveals handled notes"
assert_equals "21" "$(run_inbox "$home" receipts --all-handled | json_len handled)" \
  "--all-handled reveals every handled note"
assert_contains "$handled_receipts" '"acknowledged":true' "handled notes are acknowledged"
pass "receipts JSON is bounded by fixed bounds and discloses what it omitted"

# A note written before this home tracked announcement markers already appended
# its own wake, and nothing proves that, so receipts say unknown rather than
# false and the repair path refuses it instead of appending a second wake.
home=$(make_home preexisting)
run_inbox "$home" note "establish the inbox" >/dev/null || fail "seed note failed"
legacy="1700000000-legacy"
printf 'id=%s\nat=2026-01-01T00:00:00Z\nsource=text\n--\nfrom before the marker\n' \
  "$legacy" > "$home/state/inbox/$legacy.note"
legacy_announced=$(run_inbox "$home" receipts --all-pending | python3 -c 'import json,sys
rows={r["id"]: r["announced"] for r in json.load(sys.stdin)["pending"]}
print(json.dumps(rows[sys.argv[1]]))' "$legacy")
assert_equals "null" "$legacy_announced" \
  "a note that predates the marker reports announced as unknown, not false"
fresh_announced=$(run_inbox "$home" receipts --all-pending | python3 -c 'import json,sys
print(json.dumps([r["announced"] for r in json.load(sys.stdin)["pending"] if r["id"] != sys.argv[1]]))' "$legacy")
assert_equals "[true]" "$fresh_announced" \
  "a note this version wrote still reports a definite announced state"
before_wakes=$(count_wakes "$home")
set +e
legacy_out=$(run_inbox "$home" announce "$legacy" 2>&1)
legacy_code=$?
set -e
expect_code 1 "$legacy_code" "announcing a note with an unknown announced state is refused"
assert_contains "$legacy_out" "UNKNOWN" "the refusal says the announced state is unknown"
assert_equals "$before_wakes" "$(count_wakes "$home")" \
  "the refused repair must not append a second wake"
pass "notes that predate the announcement marker are unknown, not re-announced"

# Reply cursor: replies recorded within the same second are both readable, in
# recording order, even when the later note id sorts below the earlier one.
home=$(make_home cursor)
mkdir -p "$home/state/inbox"
later="1700000000-aaaaaa"
earlier="1700000000-zzzzzz"
for nid in "$earlier" "$later"; do
  printf 'id=%s\nat=2026-01-01T00:00:00Z\nsource=text\nannounce_marker=1\n--\norder %s\n' \
    "$nid" "$nid" > "$home/state/inbox/$nid.note"
done
run_inbox "$home" reply "$earlier" "answer one" >/dev/null || fail "first reply failed"
run_inbox "$home" reply "$later" "answer two" >/dev/null || fail "second reply failed"
replies=$(run_inbox "$home" receipts --all-replies) || fail "receipts with replies should succeed"
assert_equals "2" "$(printf '%s' "$replies" | json_len replies)" \
  "both replies appear without a cursor"
order=$(printf '%s' "$replies" | python3 -c 'import json,sys
print(" ".join(r["id"] for r in json.load(sys.stdin)["replies"]))')
assert_equals "$earlier $later" "$order" "replies are ordered by when they were recorded"
first_cursor=$(printf '%s' "$replies" | python3 -c 'import json,sys
print(json.load(sys.stdin)["replies"][0]["cursor"])')
after=$(run_inbox "$home" receipts --all-replies --after "$first_cursor") \
  || fail "receipts --after should succeed"
assert_equals "1" "$(printf '%s' "$after" | json_len replies)" \
  "--after returns only replies recorded later"
after_id=$(printf '%s' "$after" | python3 -c 'import json,sys; print(json.load(sys.stdin)["replies"][0]["id"])')
assert_equals "$later" "$after_id" \
  "a same-second reply recorded after the cursor is still delivered"

set +e
conflict=$(run_inbox "$home" reply "$earlier" "answer one" 2>&1)
conflict_code=$?
set -e
expect_code 1 "$conflict_code" "a second reply for the same note is refused"
assert_contains "$conflict" "already recorded" "the refusal names the existing record"
pass "the reply channel is durable and its cursor is a strict order"

# A lost sequence counter must not move the cursor backwards: the next reply
# still sorts after every reply a client has already read.
lost_cursor=$(printf '%s' "$replies" | python3 -c 'import json,sys
print(json.load(sys.stdin)["reply_cursor"])')
rm -f "$home/state/inbox/.replies/.seq"
third="1700000000-mmmmmm"
printf 'id=%s\nat=2026-01-01T00:00:00Z\nsource=text\nannounce_marker=1\n--\norder three\n' \
  "$third" > "$home/state/inbox/$third.note"
run_inbox "$home" reply "$third" "answer three" >/dev/null || fail "third reply failed"
after_lost=$(run_inbox "$home" receipts --after "$lost_cursor") \
  || fail "receipts after a lost counter should succeed"
assert_equals "$third" "$(printf '%s' "$after_lost" | json_get replies 0 id)" \
  "a reply recorded after the counter was lost is still after the client cursor"
pass "the reply cursor never goes backwards when the sequence counter is lost"

# A reply without a valid sequence is malformed: it gets no invented position
# and receipts say so instead of silently ordering it.
home=$(make_home malformed-reply)
mkdir -p "$home/state/inbox/.replies"
bad="1700000000-badseq"
printf 'id=%s\nat=2026-01-01T00:00:00Z\nsource=text\nannounce_marker=1\n--\norder\n' \
  "$bad" > "$home/state/inbox/$bad.note"
printf 'id=%s\nat=2026-01-01T00:00:00Z\n--\nno sequence here\n' \
  "$bad" >"$home/state/inbox/.replies/$bad"
malformed=$(run_inbox "$home" receipts) || fail "receipts with a malformed reply should succeed"
assert_equals "0" "$(printf '%s' "$malformed" | json_len replies)" \
  "a reply without a sequence is not placed in the reply stream"
assert_contains "$malformed" "malformed replies without a valid sequence: 1 ($bad)" \
  "receipts name the malformed reply"
pass "a reply without a valid sequence is reported as malformed"

# One undecodable note must not fail the whole receipts view.
home=$(make_home non-utf8)
run_inbox "$home" note "readable note" >/dev/null || fail "seed note failed"
printf 'id=1700000000-binary\nat=2026-01-01T00:00:00Z\nsource=text\n--\n\377\376 bytes\n' \
  > "$home/state/inbox/1700000000-binary.note"
binary=$(run_inbox "$home" receipts) || fail "receipts must survive a non-UTF-8 note"
assert_equals "2" "$(printf '%s' "$binary" | json_len pending)" \
  "the undecodable note and the readable note are both listed"
pass "a non-UTF-8 note does not break the receipts view"

# --- readiness projection, including unknown -------------------------------

home=$(make_home ready-free)
ready=$(run_inbox "$home" ready) || fail "ready should succeed with no lock"
assert_equals "fm-primary-ready.v1" "$(printf '%s' "$ready" | json_get schema)" \
  "ready uses the readiness schema"
assert_equals "free" "$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["lock"]["state"])')" \
  "no lock file is free, not live"
assert_equals "False" "$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["can_receive"])')" \
  "a free lock cannot receive work"
assert_equals "present" "$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["posture"]["state"])')" \
  "no away flag is present posture"

# A live non-harness pid in the lock file must not be treated as a live primary.
home=$(make_home ready-unknown)
printf '%s\n' "$$" > "$home/state/.lock"
ready=$(run_inbox "$home" ready) || fail "ready should succeed for an unclassified pid"
lock_state=$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["lock"]["state"])')
assert_equals "unknown" "$lock_state" \
  "a live process that is not a verified harness is unknown, not held"
live=$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["lock"]["live_harness"])')
assert_equals "False" "$live" "a bash test pid is not a live harness"
can=$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["can_receive"])')
[ "$can" = "False" ] || [ "$can" = "unknown" ] \
  || fail "unknown lock must not claim can_receive true (got $can)"

human_lock=$(run_lock "$home" status) || fail "lock status should succeed"
assert_contains "$human_lock" "stale (pid $$ dead or not a harness)" \
  "human lock status keeps its historical stale wording"

# Dead pid is stale, not held.
home=$(make_home ready-stale)
printf '%s\n' "999999" > "$home/state/.lock"
ready=$(run_inbox "$home" ready) || fail "ready should succeed for a dead pid"
assert_equals "stale" "$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["lock"]["state"])')" \
  "a dead recorded pid is stale"
assert_equals "False" "$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["can_receive"])')" \
  "a stale lock cannot receive work"

# Existence of a pane-like leftover must not become liveness: unreadable lock.
home=$(make_home ready-unreadable)
mkdir -p "$home/state/.lock"
ready=$(run_inbox "$home" ready) || fail "ready should succeed for a directory lock"
assert_equals "unreadable" "$(printf '%s' "$ready" | python3 -c 'import json,sys; print(json.load(sys.stdin)["lock"]["state"])')" \
  "a non-file lock is unreadable rather than held"
# A Claude primary mid-turn runs no watcher process - its watcher is armed at
# turn end - so the model-aware supervision verdict, not the pid-strict watcher
# check, owns whether the wake will be drained.
home=$(make_home ready-midturn)
touch "$home/state/.last-watcher-beat"
midturn=$(FM_SUPERVISION_MODEL=autoarm run_inbox "$home" ready) \
  || fail "ready should succeed for a mid-turn autoarm primary"
assert_equals "healthy" "$(printf '%s' "$midturn" | json_get wake_consumer state)" \
  "a mid-turn autoarm primary with a fresh beacon has a healthy wake consumer"

# A home that never ran a watcher has no observation, so it reports no age
# rather than the missing-path sentinel. With no lock holder the model is
# unknown for this home, which is the honest caller path.
home=$(make_home ready-no-beacon)
nobeat=$(run_inbox "$home" ready) || fail "ready should succeed with no beacon"
assert_equals "supervision-model-unknown-for-home" \
  "$(printf '%s' "$nobeat" | json_get wake_consumer reason)" \
  "no lock holder means the home's supervision model is unknown"
assert_equals "None" "$(printf '%s' "$nobeat" | json_get wake_consumer beacon_age_seconds)" \
  "a beacon that does not exist has no age"

# The intended caller (HTTP backend, ssh host fm-inbox.sh ready) does not set
# FM_SUPERVISION_MODEL. A live non-harness lock pid must not invent a model
# from the caller's own process tree.
home=$(make_home ready-no-override)
printf '%s\n' "$$" > "$home/state/.lock"
touch "$home/state/.last-watcher-beat"
no_override=$(run_inbox "$home" ready) || fail "ready should succeed with no model override"
assert_equals "unknown" "$(printf '%s' "$no_override" | json_get wake_consumer state)" \
  "without a lock-holder harness, wake-consumer is unknown"
assert_equals "supervision-model-unknown-for-home" \
  "$(printf '%s' "$no_override" | json_get wake_consumer reason)" \
  "the unknown reason names that the model could not be determined for this home"
can=$(printf '%s' "$no_override" | json_get can_receive)
assert_equals "unknown" "$can" "unknown lock plus unknown consumer is not can_receive true"

# A live lock holder whose ancestry names a known harness, plus a fresh
# beacon, is the yes path: the inspected home can receive work.
home=$(make_home ready-holder)
# A process whose ps comm is the harness name, so lock inspect and
# fm-harness.sh ancestry both classify it without PATH tricks.
perl -e '$0="claude"; sleep 60' &
holder_pid=$!
# Give ps a moment to report the renamed comm.
sleep 0.2
kill_holder() {
  kill "$holder_pid" 2>/dev/null || true
  wait "$holder_pid" 2>/dev/null || true
}
trap 'kill_holder; fm_test_cleanup' EXIT
printf '%s\n' "$holder_pid" > "$home/state/.lock"
touch "$home/state/.last-watcher-beat"
held=$(run_inbox "$home" ready) || fail "ready should succeed for a lock-holder harness"
assert_equals "held" "$(printf '%s' "$held" | python3 -c 'import json,sys; print(json.load(sys.stdin)["lock"]["state"])')" \
  "a live claude-named holder is a held lock"
assert_equals "healthy" "$(printf '%s' "$held" | json_get wake_consumer state)" \
  "lock-holder ancestry plus a fresh beacon is a healthy wake consumer"
assert_equals "True" "$(printf '%s' "$held" | json_get can_receive)" \
  "a held lock with a healthy wake consumer can receive work"
kill_holder
trap fm_test_cleanup EXIT
pass "readiness says unknown (or not-receivable) instead of inferring liveness from a lock"

# --- invalid input ----------------------------------------------------------

home=$(make_home invalid)
set +e
empty_out=$(run_inbox "$home" note --request-id x --json "   " 2>&1)
empty_code=$?
bad_out=$(run_inbox "$home" note --request-id '../etc/passwd' --json "nope" 2>&1)
bad_code=$?
# An empty request id must be refused, never treated as "no request id given":
# falling through to the non-idempotent path would make a retry a second note.
blank_out=$(run_inbox "$home" note --request-id '' --json "silently duplicated" 2>&1)
blank_code=$?
set -e
expect_code 1 "$empty_code" "empty body is still refused"
expect_code 1 "$bad_code" "path-like request ids are refused"
expect_code 1 "$blank_code" "an empty request id is refused, not ignored"
assert_contains "$empty_out" "empty" "empty-body refusal says the note was empty"
assert_contains "$bad_out" "invalid request id" "unsafe request ids are rejected by name"
assert_contains "$blank_out" "invalid request id" "an empty request id is rejected by name"
assert_equals "0" "$(count_notes "$home")" "refusals must not write a note"
pass "empty bodies and unsafe request ids are refused"

# The voice handover passes a raw transcript as the first argument, so a body
# that opens with a double dash is text, not an option.
home=$(make_home dash-body)
transcript="--- handover: ship the console backend --now"
dash_out=$(run_inbox "$home" note "$transcript") \
  || fail "a note body opening with dashes should be queued"
assert_contains "$dash_out" "queued " "a dash-leading body is queued like any other"
assert_equals "1" "$(count_notes "$home")" "a dash-leading body writes one note"
dash_body=$(run_inbox "$home" receipts --all-pending | python3 -c 'import json,sys
print(json.load(sys.stdin)["pending"][0]["body"])')
assert_equals "$transcript" "$dash_body" "the transcript is stored verbatim"
escaped=$(run_inbox "$home" note -- "--request-id is body text here") \
  || fail "-- should end option parsing"
assert_contains "$escaped" "queued " "-- escapes a body that looks like a flag"
pass "a note body that opens with a double dash is queued as text"

# --- drain still acks by moving the note ------------------------------------

home=$(make_home drain)
queued=$(run_inbox "$home" note "ack me") || fail "note for drain failed"
did=${queued#queued }
did=${did%%$'\n'*}
run_inbox "$home" drain --ack "$did" >/dev/null || fail "drain --ack failed"
assert_absent "$home/state/inbox/$did.note" "acked note leaves pending"
assert_present "$home/state/inbox/handled/$did.note" "acked note is in handled"
pass "drain --ack still moves the note to handled"

# --- live watcher wake nudge (SIGUSR1, rolling-upgrade safe) ----------------

home=$(make_home wake-sleeping-watcher)
watch_out="$home/watch.out"
FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$home/state" \
  FM_CONFIG_OVERRIDE="$home/config" FM_DATA_OVERRIDE="$home/data" \
  FM_POLL=15 FM_POLL_IDLE_MAX=60 FM_HEARTBEAT=999999 FM_CHECK_INTERVAL=999999 \
  bash "$ROOT/bin/fm-watch.sh" >"$watch_out" 2>&1 &
watch_pid=$!
cleanup_watch_pid() {
  kill "$watch_pid" 2>/dev/null || true
  wait "$watch_pid" 2>/dev/null || true
}
trap 'cleanup_watch_pid; fm_test_cleanup' EXIT
for _ in $(seq 1 50); do
  [ -f "$home/state/.last-watcher-beat" ] && [ -f "$home/state/.watch.lock/pid" ] && break
  sleep 0.1
done
assert_present "$home/state/.watch.lock/pid" "watcher claimed its lock before note"
sleep 0.4

t0=$(date +%s)
run_inbox "$home" note "wake sleeping watcher now" >/dev/null || fail "note failed while watcher slept"
woke=0
for _ in $(seq 1 40); do
  if ! kill -0 "$watch_pid" 2>/dev/null; then
    woke=1
    break
  fi
  sleep 0.1
done
t1=$(date +%s)
cleanup_watch_pid
trap fm_test_cleanup EXIT
[ "$woke" -eq 1 ] || fail "sleeping watcher did not wake within 4s after note (elapsed=$((t1 - t0))s, out=$(cat "$watch_out"))"
assert_contains "$(cat "$watch_out")" "check: rearm-resurface" \
  "woken watcher must surface the announced note via rearm-resurface"
pass "note wakes a sleeping watcher immediately instead of waiting out the poll sleep"

# A note arriving while fm-watch.sh is inside its SIGNAL_GRACE status-coalescing
# sleep (default 30s) must also wake immediately without losing the worker status.
home=$(make_home wake-during-signal-grace)
mkdir -p "$home/w1"
printf 'paused: awaiting external\n' > "$home/state/w1.status"
watch_out="$home/watch.out"
FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$home/state" \
  FM_CONFIG_OVERRIDE="$home/config" FM_DATA_OVERRIDE="$home/data" \
  FM_POLL=15 FM_POLL_IDLE_MAX=60 FM_SIGNAL_GRACE=30 \
  FM_HEARTBEAT=999999 FM_CHECK_INTERVAL=999999 \
  bash "$ROOT/bin/fm-watch.sh" >"$watch_out" 2>&1 &
watch_pid=$!
trap 'cleanup_watch_pid; fm_test_cleanup' EXIT
for _ in $(seq 1 50); do
  [ -f "$home/state/.watch.lock/wake-signal" ] && [ -f "$home/state/.last-watcher-beat" ] && break
  sleep 0.1
done
sleep 0.5
t0=$(date +%s)
run_inbox "$home" note "wake during signal grace" >/dev/null \
  || fail "note failed while watcher was inside SIGNAL_GRACE"
woke=0
for _ in $(seq 1 40); do
  if ! kill -0 "$watch_pid" 2>/dev/null; then
    woke=1
    break
  fi
  sleep 0.1
done
t1=$(date +%s)
cleanup_watch_pid
trap fm_test_cleanup EXIT
[ "$woke" -eq 1 ] || fail "watcher stayed stuck in SIGNAL_GRACE after note (elapsed=$((t1 - t0))s, out=$(cat "$watch_out"))"
assert_contains "$(cat "$watch_out")" "check: rearm-resurface" \
  "watcher woken during SIGNAL_GRACE must surface the announced note"
pass "note wakes a watcher out of SIGNAL_GRACE immediately"

# Pre-upgrade watcher safety: a live lock holder without wake-signal=USR1 must
# never be sent SIGUSR1 (whose default disposition terminates the process).
home=$(make_home wake-preupgrade-watcher)
mkdir -p "$home/state/.watch.lock"
sleep 30 &
pre_pid=$!
cleanup_pre_pid() {
  kill "$pre_pid" 2>/dev/null || true
  wait "$pre_pid" 2>/dev/null || true
}
trap 'cleanup_pre_pid; fm_test_cleanup' EXIT
printf '%s\n' "$pre_pid" > "$home/state/.watch.lock/pid"
printf '%s\n' "$home" > "$home/state/.watch.lock/fm-home"
printf '%s\n' "$ROOT/bin/fm-watch.sh" > "$home/state/.watch.lock/watcher-path"
# Record the exact identity that fm_pid_identity produces for pre_pid.
pre_ident=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" bash -c '. "$1/bin/fm-wake-lib.sh" && fm_pid_identity "$2"' _ "$ROOT" "$pre_pid")
printf '%s\n' "$pre_ident" > "$home/state/.watch.lock/pid-identity"
touch "$home/state/.last-watcher-beat"
run_inbox "$home" note "do not kill pre-upgrade watcher" >/dev/null \
  || fail "note failed against pre-upgrade watcher lock"
sleep 0.2
kill -0 "$pre_pid" 2>/dev/null || fail "pre-upgrade watcher without wake-signal=USR1 was killed by SIGUSR1"
cleanup_pre_pid
trap fm_test_cleanup EXIT
pass "pre-upgrade watcher without wake-signal=USR1 is never signaled"

# --- unwatched remote secondmate doorbell (Orca and Herdr) ------------------

make_fake_orca_for_inbox() {  # <dir> <home> <agent-state> <draft> [send-fail:0|1]
  local dir=$1 home=$2 astate=$3 draft=$4 sfail=${5:-0}
  mkdir -p "$dir/bin"
  cat > "$dir/bin/orca" <<SH
#!/usr/bin/env bash
set -u
DIR='$dir'
HOME_DIR='$home'
ASTATE='$astate'
DRAFT='$draft'
SFAIL='$sfail'
SH
  cat >> "$dir/bin/orca" <<'SH'
printf 'orca' >> "$DIR/orca.log"
for a in "$@"; do printf ' %s' "$a" >> "$DIR/orca.log"; done
printf '\n' >> "$DIR/orca.log"
case "${1:-}:${2:-}" in
  status:*)
    printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n' ;;
  terminal:list)
    printf '{"ok":true,"result":{"terminals":[{"handle":"term_rseat","title":"fm-rseat","connected":true,"writable":true,"tabId":"tab1","leafId":"leaf1","worktreeId":"repo1::%s","worktreePath":"%s","preview":"prompt"}],"truncated":false}}\n' "$HOME_DIR" "$HOME_DIR" ;;
  terminal:show)
    printf '{"ok":true,"result":{"terminal":{"handle":"term_rseat","title":"fm-rseat","connected":true,"writable":true,"status":"running","tabId":"tab1","leafId":"leaf1","worktreeId":"repo1::%s","worktreePath":"%s","preview":"prompt"}}}\n' "$HOME_DIR" "$HOME_DIR" ;;
  terminal:read)
    printf '{"ok":true,"result":{"terminal":{"handle":"term_rseat","status":"running","connected":true,"writable":true,"draft":"%s"},"screen":"❯","content":"❯","lines":["❯"]}}\n' "$DRAFT" ;;
  terminal:send)
    [ "$SFAIL" -eq 0 ] || exit 1
    printf '{"ok":true,"result":{"sent":true}}\n' ;;
  agent:list)
    printf '{"ok":true,"result":{"agents":[{"kind":"terminal","agent":"claude","state":"%s","paneKey":"tab1:leaf1","title":"fm-rseat","worktreeId":"repo1::%s","worktreePath":"%s"}]}}\n' "$ASTATE" "$HOME_DIR" "$HOME_DIR" ;;
  *)
    printf '{"ok":true,"result":{}}\n' ;;
esac
SH
  chmod +x "$dir/bin/orca"
  ln -sf orca "$dir/bin/orca-ide"
  : > "$dir/orca.log"
}

seed_remote_orca_seat() {  # <home> <id> [busy-state:idle|busy|none]
  local home=$1 id=$2 bstate=${3:-none}
  mkdir -p "$home/state/parent-route" "$home/config" "$home/data"
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  cat > "$home/state/parent-route/$id.meta" <<EOF
window=fm-$id
endpoint_task_id=$id
worktree=$home
project=$home
harness=claude
kind=secondmate
mode=secondmate
backend=orca
orca_worktree_id=repo1::$home
terminal=term_rseat
home=$home
EOF
  if [ "$bstate" != none ]; then
    printf 'busy_gen=g1\n' >> "$home/state/parent-route/$id.meta"
    printf 'g1\n' > "$home/state/parent-route/$id.busy-gen"
    printf 'v1 gen=g1 seq=1 state=%s source=claude-hook event=stop ts=%s\n' "$bstate" "$(date +%s)" \
      > "$home/state/parent-route/$id.busy-state"
  fi
}

# 1. Idle unwatched remote Orca seat receives a fire-and-forget drain steer and
# doorbell even when `orca agent list` still reports working while claude-hook
# busy-state proves idle (exact Hetzner vcpr state).
home=$(make_home remote-orca-idle)
orca_dir="$TMP_ROOT/orca-idle"
seed_remote_orca_seat "$home" rseat idle
make_fake_orca_for_inbox "$orca_dir" "$home" working "" 0
out_json=$(PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" note --json "wake idle remote orca seat") \
  || fail "note --json failed on unwatched remote orca seat"
assert_equals "True" "$(printf '%s' "$out_json" | json_get announced)" \
  "note on unwatched remote orca seat must still report announced=true"
assert_equals "1" "$(grep -c 'terminal send' "$orca_dir/orca.log" || true)" \
  "unwatched idle remote orca seat must receive one terminal send doorbell"
assert_equals "1" "$(find "$home/state/parent-route/rseat.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')" \
  "unwatched idle remote orca seat must get one drain steer record"
assert_contains "$(cat "$home/state/parent-route/rseat.inbox/001.msg")" "delivery=fire-and-forget" \
  "drain steer must be fire-and-forget"
assert_contains "$(cat "$home/state/parent-route/rseat.inbox/001.msg")" "Drain pending rows in this home's wake queue" \
  "drain steer must instruct the seat to drain its wake queue"

# 2. A second note while 001.msg is still unhandled reuses 001.msg instead of
# piling up duplicate drain records; once handled, a third note creates 002.msg.
PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" note "second note while first steer pending" >/dev/null \
  || fail "second note failed"
assert_equals "1" "$(find "$home/state/parent-route/rseat.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')" \
  "second note must reuse the existing unhandled drain steer"
mv "$home/state/parent-route/rseat.inbox/001.msg" "$home/state/parent-route/rseat.inbox/handled/001.msg"
PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" note "third note after steer handled" >/dev/null \
  || fail "third note failed"
assert_present "$home/state/parent-route/rseat.inbox/002.msg" \
  "after 001.msg is handled, a new note must enqueue 002.msg"
pass "unwatched idle remote Orca seat receives deduplicated drain doorbell even when orca agent list reports working"

# 3. A busy remote Orca seat is not interrupted mid-turn by a doorbell.
home=$(make_home remote-orca-busy)
orca_dir="$TMP_ROOT/orca-busy"
seed_remote_orca_seat "$home" rseat busy
make_fake_orca_for_inbox "$orca_dir" "$home" working "" 0
PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" note "mid-turn note for busy seat" >/dev/null \
  || fail "note failed on busy remote orca seat"
assert_equals "0" "$(grep -c 'terminal send' "$orca_dir/orca.log" || true)" \
  "busy remote orca seat must not be rung mid-turn"
assert_equals "0" "$(find "$home/state/parent-route/rseat.inbox" -maxdepth 1 -name '*.msg' 2>/dev/null | wc -l | tr -d ' ')" \
  "busy remote orca seat must not get a drain steer written mid-turn"
pass "busy remote Orca seat is not interrupted mid-turn"

# 4. A watched remote Orca seat wakes its watcher via SIGUSR1 and is NOT
# double-rung via terminal send.
home=$(make_home remote-orca-watched)
orca_dir="$TMP_ROOT/orca-watched"
seed_remote_orca_seat "$home" rseat idle
make_fake_orca_for_inbox "$orca_dir" "$home" idle "" 0
watch_out="$home/watch.out"
PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$home/state" \
  FM_CONFIG_OVERRIDE="$home/config" FM_DATA_OVERRIDE="$home/data" \
  FM_POLL=15 FM_POLL_IDLE_MAX=60 FM_HEARTBEAT=999999 FM_CHECK_INTERVAL=999999 \
  bash "$ROOT/bin/fm-watch.sh" >"$watch_out" 2>&1 &
watch_pid=$!
trap 'cleanup_watch_pid; fm_test_cleanup' EXIT
for _ in $(seq 1 50); do
  [ -f "$home/state/.last-watcher-beat" ] && [ -f "$home/state/.watch.lock/wake-signal" ] && break
  sleep 0.1
done
sleep 0.3
PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" note "note for watched remote orca seat" >/dev/null \
  || fail "note failed on watched remote orca seat"
woke=0
for _ in $(seq 1 40); do
  if ! kill -0 "$watch_pid" 2>/dev/null; then woke=1; break; fi
  sleep 0.1
done
cleanup_watch_pid
trap fm_test_cleanup EXIT
[ "$woke" -eq 1 ] || fail "watched remote orca seat watcher did not wake"
assert_equals "0" "$(grep -c 'terminal send' "$orca_dir/orca.log" || true)" \
  "watched remote orca seat must not double-ring via terminal send"
pass "watched remote Orca seat wakes its watcher without double-ringing the terminal"

# 5. An AFK-daemon-owned remote Orca seat is not rung via terminal send.
home=$(make_home remote-orca-afk)
orca_dir="$TMP_ROOT/orca-afk"
seed_remote_orca_seat "$home" rseat idle
make_fake_orca_for_inbox "$orca_dir" "$home" idle "" 0
: > "$home/state/.afk"
mkdir -p "$home/state/.supervise-daemon.lock"
sleep 30 &
daemon_pid=$!
cleanup_daemon_pid() {
  kill "$daemon_pid" 2>/dev/null || true
  wait "$daemon_pid" 2>/dev/null || true
}
trap 'cleanup_daemon_pid; fm_test_cleanup' EXIT
printf '%s\n' "$daemon_pid" > "$home/state/.supervise-daemon.lock/pid"
daemon_ident=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" bash -c '. "$1/bin/fm-wake-lib.sh" && fm_pid_identity "$2"' _ "$ROOT" "$daemon_pid")
printf '%s\n' "$daemon_ident" > "$home/state/.supervise-daemon.lock/pid-identity"
PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" note "note while afk daemon active" >/dev/null \
  || fail "note failed while afk daemon active"
cleanup_daemon_pid
trap fm_test_cleanup EXIT
assert_equals "0" "$(grep -c 'terminal send' "$orca_dir/orca.log" || true)" \
  "afk-daemon-owned remote seat must not be rung via terminal send"
pass "AFK-daemon-owned remote Orca seat skips terminal doorbell"

# 6. Backend ring failure or pending composer stays best-effort: note --json
# still exits 0 with clean stderr and valid JSON. Calling `announce` again once
# Orca recovers re-rings the existing drain steer without duplicating wake rows.
home=$(make_home remote-orca-ring-fail)
orca_dir="$TMP_ROOT/orca-ring-fail"
seed_remote_orca_seat "$home" rseat idle
make_fake_orca_for_inbox "$orca_dir" "$home" idle "" 1
err_file="$TMP_ROOT/orca-ring-fail.err"
out_json=$(PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" note --json "note despite orca send failure" 2>"$err_file") \
  || fail "best-effort doorbell failure must not fail fm-inbox note"
fail_id=$(printf '%s' "$out_json" | json_get id)
assert_equals "True" "$(printf '%s' "$out_json" | json_get announced)" \
  "announced must remain true even when doorbell send fails"
assert_equals "" "$(cat "$err_file")" "best-effort doorbell failure must not pollute stderr"
assert_equals "1" "$(count_wakes "$home")" "first note must append one wake row"
# Restore Orca send and retry via `announce <id>` on the still-pending note.
make_fake_orca_for_inbox "$orca_dir" "$home" idle "" 0
retry_out=$(PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" announce "$fail_id") \
  || fail "announce retry after transient doorbell failure must succeed"
assert_contains "$retry_out" "already-announced $fail_id" \
  "announce retry on an announced note must keep the already-announced contract"
assert_equals "1" "$(grep -c 'terminal send' "$orca_dir/orca.log" || true)" \
  "announce retry on an already-announced pending note must re-ring the doorbell"
assert_equals "1" "$(count_wakes "$home")" \
  "announce retry must not duplicate the wake-queue row"
assert_equals "1" "$(find "$home/state/parent-route/rseat.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')" \
  "announce retry must reuse the existing unhandled drain steer"
# Once acknowledged, announce must not re-ring.
run_inbox "$home" drain --ack "$fail_id" >/dev/null || fail "ack failed"
PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" announce "$fail_id" >/dev/null || fail "announce on handled note failed"
assert_equals "1" "$(grep -c 'terminal send' "$orca_dir/orca.log" || true)" \
  "announce on an already-acknowledged note must not ring again"
pass "doorbell failure stays best-effort, preserves JSON output, and announce retries pending delivery"

# 7. Saved-but-unannounced note repaired via `announce` also rings unwatched
# remote Orca seat.
home=$(make_home remote-orca-announce)
orca_dir="$TMP_ROOT/orca-announce"
seed_remote_orca_seat "$home" rseat idle
make_fake_orca_for_inbox "$orca_dir" "$home" idle "" 0
mkdir -p "$home/state/inbox"
cat > "$home/state/inbox/1700000001-AbCdEf.note" <<'EOF'
id=1700000001-AbCdEf
at=2026-12-16T00:00:00Z
source=text
announce_marker=1
--
repaired note body
EOF
PATH="$orca_dir/bin:$PATH" FM_ORCA_BIN="$orca_dir/bin/orca" \
  run_inbox "$home" announce 1700000001-AbCdEf >/dev/null \
  || fail "announce failed on unwatched remote orca seat"
assert_equals "1" "$(grep -c 'terminal send' "$orca_dir/orca.log" || true)" \
  "announce on unwatched remote orca seat must ring the doorbell"
pass "announce rings unwatched remote Orca seat"

# 8. Unwatched idle remote Herdr seat also receives a drain doorbell.
# shellcheck source=tests/remote-herdr-fixture.sh
. "$ROOT/tests/remote-herdr-fixture.sh"
home=$(make_home remote-herdr-idle)
herdr_dir="$TMP_ROOT/herdr-idle"
mkdir -p "$herdr_dir" "$home/state/parent-route"
install_remote_herdr_fixture "$herdr_dir" "$herdr_dir/state.json" "$herdr_dir/herdr.log" "$herdr_dir/send.fail" "$herdr_dir/herdr.sock"
cat > "$herdr_dir/state.json" <<EOF
{"next":3,"workspaces":[{"workspace_id":"w1","label":"fm-rherdr","cwd":"$home"}],"tabs":[{"tab_id":"w1:t2","label":"1","workspace_id":"w1","pane_id":"w1:p2","cwd":"$home"}],"typed":{"w1:p2":true},"working":{}}
EOF
printf 'rherdr\n' > "$home/.fm-secondmate-home"
cat > "$home/state/parent-route/rherdr.meta" <<EOF
window=fm-remote:w1:p2
endpoint_task_id=rherdr
worktree=$home
project=$home
harness=claude
kind=secondmate
mode=secondmate
backend=herdr
herdr_session=fm-remote
herdr_workspace_id=w1
herdr_tab_id=w1:t2
herdr_pane_id=w1:p2
home=$home
busy_gen=g1
EOF
printf 'g1\n' > "$home/state/parent-route/rherdr.busy-gen"
printf 'v1 gen=g1 seq=1 state=idle source=claude-hook event=stop ts=%s\n' "$(date +%s)" \
  > "$home/state/parent-route/rherdr.busy-state"
PATH="$herdr_dir/bin:$PATH" FM_HERDR_BIN="$herdr_dir/bin/herdr" \
  run_inbox "$home" note "wake idle remote herdr seat" >/dev/null \
  || fail "note failed on unwatched remote herdr seat"
assert_contains "$(cat "$herdr_dir/herdr.log")" "pane send-text" \
  "unwatched idle remote herdr seat must receive a pane send-text doorbell"
assert_present "$home/state/parent-route/rherdr.inbox/001.msg" \
  "unwatched idle remote herdr seat must receive a drain steer record"
pass "unwatched idle remote Herdr seat receives drain doorbell"
