#!/usr/bin/env bash
# Public CLI regressions for captain-board hold enforcement and ready-work scans.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TMP_ROOT=$(fm_test_tmproot fm-triage-checks)
command -v tasks-axi >/dev/null 2>&1 || { echo 'skip: tasks-axi not found'; exit 0; }

make_home() {
  HOME_DIR="$TMP_ROOT/$1"
  mkdir -p "$HOME_DIR"/{data,state,config}
  fm_test_tasks_toml "$HOME_DIR/.tasks.toml"
}
run_home() {
  FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_CONFIG_OVERRIDE="$HOME_DIR/config" bash "$ROOT/bin/$1" "${@:2}"
}

test_hold_requires_card() {
  local out
  make_home hold
  run_home fm-tasks-axi.sh add question 'Choose an option' >/dev/null || fail 'seed task'
  : > "$HOME_DIR/config/captain-board"
  if out=$(run_home fm-captain-hold.sh hold question --reason 'Waiting for an answer' 2>&1); then
    fail 'board home accepted a hold without a card'
  fi
  assert_contains "$out" 'Notion card link' 'refusal names missing link'
  out=$(run_home fm-tasks-axi.sh show question --full) || fail 'read refused hold'
  assert_contains "$out" 'held: no' 'refused task stays unheld'
  assert_not_contains "$out" 'Captain hold set:' 'refused task body untouched'
  pass 'board home refuses a hold without a card before mutation'
}

test_hold_card_forms_and_legacy() {
  local reason out n=0
  make_home forms
  for reason in 'Choose: https://www.notion.so/estate/Card-0123456789abcdef0123456789abcdef?x=y' \
    'Choose 0123456789ABCDEF0123456789ABCDEF' \
    'Choose (https://notion.so/01234567-89ab-cdef-0123-456789abcdef).'; do
    n=$((n + 1))
    : > "$HOME_DIR/config/captain-board"
    run_home fm-captain-hold.sh hold "question-$n" --title "Question $n" --reason "$reason" >/dev/null || fail 'valid card refused'
    out=$(run_home fm-tasks-axi.sh show "question-$n") || fail 'read accepted hold'
    assert_contains "$out" 'held: yes' 'card-backed hold recorded'
  done
  if run_home fm-captain-hold.sh hold bad --title Bad --reason 'https://example.com/0123456789abcdef0123456789abcdef' >/dev/null 2>&1; then
    fail 'unrelated URL accepted as a Notion card'
  fi
  for reason in 'https://notion.site/0123456789abcdef0123456789abcdef' \
    'https://notion.com/0123456789abcdef0123456789abcdef'; do
    if out=$(run_home fm-captain-hold.sh hold question-1 --reason "$reason" 2>&1); then
      fail 'extra Notion URL host accepted as a hold card'
    fi
    assert_contains "$out" 'Notion card link' 'extra host refusal names missing link'
    out=$(run_home fm-tasks-axi.sh show question-1 --full) || fail 'read refused host update'
    assert_contains "$out" 'https://www.notion.so/estate/Card-' 'refused host leaves prior reason untouched'
    assert_not_contains "$out" "$reason" 'refused host not stored'
  done
  rm "$HOME_DIR/config/captain-board" || fail 'remove board config'
  run_home fm-captain-hold.sh hold legacy --title Legacy --reason 'Waiting without a card' >/dev/null || fail 'legacy hold refused'
  pass 'Notion URL and bare page ids accepted; homes without a board unchanged'
}

test_ready_age_and_cadence() {
  local out
  make_home ready
  run_home fm-tasks-axi.sh add urgent 'Urgent, with comma' --priority 0 >/dev/null || fail 'seed urgent'
  run_home fm-tasks-axi.sh add checked 'Task named like scan metadata' --priority 1 >/dev/null || fail 'seed checked'
  out=$(run_home fm-undispatched.sh scan --now 10000) || fail 'initial scan'
  [ -z "$out" ] || fail 'fresh item reported'
  out=$(run_home fm-undispatched.sh scan --now 13600) || fail 'boundary scan'
  [ -z "$out" ] || fail 'item at exactly one hour reported'
  out=$(run_home fm-undispatched.sh scan --now 17200) || fail 'aged scan'
  assert_contains "$out" 'urgent' 'old top-priority task reported'
  assert_contains "$out" 'checked (7200s)' 'task age cannot collide with scan metadata'
  out=$(run_home fm-undispatched.sh scan --now 17201) || fail 'cadence scan'
  [ -z "$out" ] || fail 'hourly cadence not enforced'
  out=$(run_home fm-undispatched.sh scan --now 20800) || fail 'reminder scan'
  assert_contains "$out" 'urgent' 'still-undispatched task repeated hourly'
  pass 'ready item ages from observation, wakes after an hour, and repeats hourly'
}

test_empty_and_ineligible() {
  local out
  make_home eligibility
  out=$(run_home fm-undispatched.sh scan --now 10000) || fail 'empty home scan'
  [ -z "$out" ] || fail 'empty backlog reported work'
  run_home fm-tasks-axi.sh add blocker Blocker --priority 4 >/dev/null || fail 'seed blocker'
  run_home fm-tasks-axi.sh add blocked Blocked --priority 0 --blocked-by blocker >/dev/null || fail 'seed dependency'
  run_home fm-tasks-axi.sh add held Held --priority 1 >/dev/null || fail 'seed held'
  run_home fm-captain-hold.sh hold held --reason 'waiting' >/dev/null || fail 'hold task'
  run_home fm-tasks-axi.sh add inflight Inflight --priority 0 >/dev/null || fail 'seed in flight'
  run_home fm-tasks-axi.sh start inflight >/dev/null || fail 'start in flight'
  run_home fm-tasks-axi.sh add started Started --priority 0 >/dev/null || fail 'seed started'
  : > "$HOME_DIR/state/started.meta"
  run_home fm-tasks-axi.sh add high 'High priority' --priority 1 >/dev/null || fail 'seed high'
  run_home fm-undispatched.sh scan --now 13600 >/dev/null || fail 'observe eligibility'
  out=$(run_home fm-undispatched.sh scan --now 17201) || fail 'aged eligibility'
  assert_contains "$out" 'high (' 'P1 included'
  for name in blocker blocked held inflight started; do
    assert_not_contains "$out" "$name (" 'ineligible task excluded'
  done
  run_home fm-tasks-axi.sh 'done' blocker >/dev/null || fail 'clear dependency'
  out=$(run_home fm-undispatched.sh scan --now 20801) || fail 'cleared dependency scan'
  assert_not_contains "$out" 'blocked (' 'newly ready task starts a fresh clock'
  out=$(run_home fm-undispatched.sh scan --now 24402) || fail 'cleared dependency aged scan'
  assert_contains "$out" 'blocked (' 'dependency-cleared item eventually reported'
  printf 'mate\n' > "$HOME_DIR/.fm-secondmate-home"
  out=$(run_home fm-undispatched.sh scan --now 28003) || fail 'secondmate scan'
  [ -z "$out" ] || fail 'secondmate emitted main-only reminder'
  pass 'empty queues, readiness, priorities, started tasks and main-only ownership'
}

test_age_reset_and_read_failure() {
  local out real_tasks
  make_home reset
  run_home fm-tasks-axi.sh add reset 'May wait' --priority 1 >/dev/null || fail 'seed reset'
  run_home fm-undispatched.sh scan --now 10000 >/dev/null || fail 'observe reset'
  run_home fm-captain-hold.sh hold reset --reason waiting >/dev/null || fail 'hold reset'
  out=$(run_home fm-undispatched.sh scan --now 13601) || fail 'held scan'
  [ -z "$out" ] || fail 'held item reported'
  run_home fm-tasks-axi.sh unhold reset >/dev/null || fail 'release reset'
  out=$(run_home fm-undispatched.sh scan --now 17202) || fail 'released scan'
  [ -z "$out" ] || fail 'released item inherited old ready age'
  real_tasks=$(command -v tasks-axi)
  mkdir "$HOME_DIR/fakebin" || fail 'fakebin'
  printf '#!/usr/bin/env bash\nprintf "backend unavailable\\n" >&2\nexit 1\n' > "$HOME_DIR/fakebin/tasks-axi"
  chmod +x "$HOME_DIR/fakebin/tasks-axi" || fail 'fake executable'
  if out=$(PATH="$HOME_DIR/fakebin:$PATH" run_home fm-undispatched.sh scan --now 20803 2>&1); then
    fail 'backend read failure treated as an empty scan'
  fi
  assert_contains "$out" 'ready read failed' 'read failure surfaced'
  [ -x "$real_tasks" ] || fail 'real tasks missing'
  out=$(run_home fm-undispatched.sh scan --now 20803) || fail 'retry after failure'
  assert_contains "$out" 'reset (' 'failed read preserved age and did not consume cadence'
  pass 'observed holds reset age; backend failures preserve age and permit immediate retry'
}

test_malformed_rows_preserve_clock() {
  local out
  make_home malformed
  run_home fm-tasks-axi.sh add retained 'Ready work' --priority 1 >/dev/null || fail 'seed retained'
  run_home fm-undispatched.sh scan --now 10000 >/dev/null || fail 'observe retained'
  mkdir "$HOME_DIR/fakebin" || fail 'fakebin'
  # The fixture must evaluate its own positional parameter, not this test's.
  # shellcheck disable=SC2016
  printf '%s\n' '#!/usr/bin/env bash' \
    'case "${1:-}" in' \
    'ready) printf '\''ready[1]{id,state,kind,repo,title}:\n  retained,queued,task,"-",Ready work\n'\'' ;;' \
    'list) printf '\''tasks[1]{id,state,kind,repo,title,priority}:\n  retained,queued,task,"-",Ready work\n'\'' ;;' \
    '*) exit 2 ;;' 'esac' > "$HOME_DIR/fakebin/tasks-axi"
  chmod +x "$HOME_DIR/fakebin/tasks-axi" || fail 'fake executable'
  if out=$(PATH="$HOME_DIR/fakebin:$PATH" run_home fm-undispatched.sh scan --now 13601 2>&1); then
    fail 'missing priority cell treated as a valid empty scan'
  fi
  assert_contains "$out" 'backlog listing unreadable' 'malformed row surfaced'
  out=$(run_home fm-undispatched.sh scan --now 13602) || fail 'retry malformed listing'
  assert_contains "$out" 'retained (3602s)' 'malformed listing preserved age and did not consume cadence'
  pass 'malformed successful backend rows preserve the observed ready clock'
}

test_missing_backlog_applicability() {
  local out
  make_home no-backlog
  rm "$HOME_DIR/.tasks.toml" || fail 'remove fixture configuration'
  mkdir "$HOME_DIR/fakebin" "$HOME_DIR/user" || fail 'fixture directories'
  # These parameters belong to the generated fixture, not this test.
  # shellcheck disable=SC2016
  printf '%s\n' '#!/usr/bin/env bash' \
    'printf "%s\n" "$1" >> "$FM_TEST_BACKLOG_READ_LOG"' \
    'case "$1" in' \
    'ready) printf "ready: 0 unblocked queued tasks\n" ;;' \
    'list) printf "tasks: 0 queued tasks in this backlog\n" ;;' \
    '*) exit 2 ;;' 'esac' > "$HOME_DIR/fakebin/tasks-axi"
  chmod +x "$HOME_DIR/fakebin/tasks-axi" || fail 'fake executable'
  out=$(HOME="$HOME_DIR/user" FM_TEST_BACKLOG_READ_LOG="$HOME_DIR/reads" PATH="$HOME_DIR/fakebin:$PATH" \
    run_home fm-undispatched.sh scan --now 10000) || fail 'missing backlog scan'
  [ -z "$out" ] || fail 'missing backlog emitted output'
  [ ! -e "$HOME_DIR/reads" ] || fail 'missing markdown backlog called tasks-axi'
  [ ! -e "$HOME_DIR/state/.undispatched" ] || fail 'missing backlog advanced scan ledger'
  out=$(HOME="$HOME_DIR/user" FM_TEST_BACKLOG_READ_LOG="$HOME_DIR/reads" PATH="$HOME_DIR/fakebin:$PATH" \
    TASKS_AXI_BACKEND=beads run_home fm-undispatched.sh scan --now 10000) || fail 'non-markdown scan'
  [ -z "$out" ] || fail 'empty non-markdown backlog emitted work'
  [ -s "$HOME_DIR/reads" ] || fail 'non-markdown backend skipped for absent markdown file'
  [ -f "$HOME_DIR/state/.undispatched" ] || fail 'non-markdown scan did not complete'
  printf 'this is invalid TOML\n' > "$HOME_DIR/.tasks.toml"
  if out=$(HOME="$HOME_DIR/user" run_home fm-undispatched.sh scan --now 13601 2>&1); then
    fail 'missing backlog hid malformed configuration'
  fi
  assert_contains "$out" 'VALIDATION_ERROR' 'configured homes still validate configuration'
  pass 'unconfigured homes are inert; configured backends and malformed configuration still read'
}

test_watcher_wakes_main() {
  local now out
  make_home watcher
  run_home fm-tasks-axi.sh add waiting 'Ready work' --priority 1 >/dev/null || fail 'seed watcher item'
  now=$(date +%s)
  run_home fm-undispatched.sh scan --now "$((now - 3602))" >/dev/null || fail 'seed observed age'
  # Run the actual watcher with no endpoints or external checks in the fixture.
  # shellcheck source=bin/fm-timeout-lib.sh
  . "$ROOT/bin/fm-timeout-lib.sh"
  (FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_CONFIG_OVERRIDE="$HOME_DIR/config" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=300 FM_HEARTBEAT=999999 \
    fm_exec_timed 30 1 bash "$ROOT/bin/fm-watch.sh") > "$HOME_DIR/watch.out" 2>&1 || fail 'watcher did not wake'
  out=$(FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" bash "$ROOT/bin/fm-wake-drain.sh") || fail 'drain wake'
  assert_contains "$out" 'check: undispatched:' 'ordinary check wake queued'
  assert_contains "$out" 'waiting (' 'wake names ready item'
  [ ! -e "$HOME_DIR/state/parent-replies.status" ] || fail 'notified parent'
  pass 'actual watcher queues a main-only undispatched-item check wake'
}

fm_test_run test_hold_requires_card test_hold_card_forms_and_legacy test_ready_age_and_cadence test_empty_and_ineligible test_age_reset_and_read_failure test_malformed_rows_preserve_clock test_missing_backlog_applicability test_watcher_wakes_main
