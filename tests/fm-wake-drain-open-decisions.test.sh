#!/usr/bin/env bash
# tests/fm-wake-drain-open-decisions.test.sh - behavior tests for the OPEN
# DECISIONS section bin/fm-wake-drain.sh prints on every drain (including the
# empty-queue fast path). The section is pure wiring around
# fm-classify-lib.sh's status_open_decisions fold (the ONE authoritative
# open/resolved statement); these tests exercise the real drain script over
# crafted status logs and assert on its printed output, not on the fold's own
# source text.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

DRAIN="$ROOT/bin/fm-wake-drain.sh"

TMP_ROOT=$(fm_test_tmproot fm-wake-drain-open-decisions-tests)

# AHR #6759: the trailing empty-glob ls, not OPEN DECISIONS (nor
# decision-crib), made the historical compound tool call fail.
test_empty_inbox_listing_does_not_turn_open_decisions_into_a_tool_error() {
  local dir state inbox out rc
  dir=$(make_case inbox-wrapper)
  state="$dir/state"
  inbox="$state/task1.inbox"
  out="$dir/drain.out"
  mkdir -p "$inbox/handled"
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task1.status"

  rc=0
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || rc=$?
  expect_code 0 "$rc" "drain-only OPEN DECISIONS must remain successful"
  grep -F 'OPEN DECISIONS' "$out" >/dev/null || fail "drain-only output lost the open decision"

  rc=0
  {
    ( set +o pipefail
      FM_STATE_OVERRIDE="$state" "$DRAIN" 2>&1 | grep -v '●' | cut -c1-400 | tail -12
    )
    ls "$inbox"/*.msg 2>/dev/null
  } > "$out" || rc=$?
  [ "$rc" -ne 0 ] || fail "the empty-glob ls reproducer unexpectedly succeeded"
  grep -F 'OPEN DECISIONS' "$out" >/dev/null || fail "the failing wrapper did not print the successful drain"

  rc=0
  {
    FM_STATE_OVERRIDE="$state" "$DRAIN" &&
      FM_HOME="$ROOT" "$ROOT/bin/fm-inbox.sh" list --task-inbox "$inbox"
  } > "$out" || rc=$?
  expect_code 0 "$rc" "an empty-safe inbox listing must preserve successful OPEN DECISIONS"
  grep -F 'OPEN DECISIONS' "$out" >/dev/null || fail "the safe wrapper lost the open decision"
  pass "OPEN DECISIONS exits 0; only the trailing empty-glob ls fails, and the steering list fixes that wrapper"
}

test_card_cited_holds_are_counted_without_board_access() {
  local dir home out
  dir=$(make_case notion-held)
  home=$dir
  out="$dir/drain.out"
  mkdir -p "$home/data" "$home/config"
  printf 'manual\n' > "$home/config/backlog-backend"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ship] active - Active question (hold: https://www.notion.so/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa) (hold-kind: captain)
## Queued
- [ ] card - Card question (hold: https://app.notion.com/p/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb) (hold-kind: captain)
- [ ] bare - Bare ID question (hold: cccccccccccccccccccccccccccccccc) (hold-kind: captain)
- [ ] local - Local question (hold: choose) (hold-kind: captain)
- [ ] parent-decision-legacy - Legacy card question (hold: dddddddddddddddddddddddddddddddd) (hold-kind: captain)
EOF
  printf 'needs-decision [key=one]: card detail\nblocked [key=two]: another card detail\n' > "$home/state/card.status"
  printf 'needs-decision [key=captain-hold-bare-1]: forwarded bare detail\nneeds-decision [key=bare]: inventory bare detail\nneeds-decision [key=legacy]: legacy card detail\nblocked [key=unrelated]: unrelated blocker\n' > "$home/state/parent.status"
  printf 'needs-decision [key=captain-hold-remote-call-2]: captain hold remote-call: Remote card detail https://www.notion.so/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee\n' > "$home/state/mate.status"
  printf 'needs-decision [key=local]: local detail\n' > "$home/state/local.status"
  printf 'needs-decision [key=active]: active detail\n' > "$home/state/active.status"
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$DRAIN" > "$out" || fail "card hold drain failed"
  assert_grep '4 held on Notion cards (not listed)' "$out" "card holds were not counted once per held item"
  if grep -E 'card detail|forwarded bare detail|inventory bare detail' "$out"; then fail "card-linked decision leaked"; fi
  assert_grep 'local detail' "$out" "uncarded decision disappeared"
  assert_grep 'active detail' "$out" "in-flight decision disappeared"
  assert_grep 'unrelated blocker' "$out" "unrelated parent decision disappeared"
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$DRAIN" --render-open-decisions > "$out" || fail "read-only render failed"
  assert_grep '4 held on Notion cards (not listed)' "$out" "read-only projection differs"
  assert_grep 'card detail' "$home/state/card.status" "presentation changed durable decisions"
  pass "card-linked captain holds count without a board, preserving active and unrelated decisions"
}

test_card_cited_record_divergence_is_counted() {
  command -v tasks-axi >/dev/null 2>&1 || { skip 'divergence count needs tasks-axi'; return; }
  local dir home out id
  dir=$(make_case notion-divergence)
  home=$dir
  out="$dir/drain.out"
  mkdir -p "$home/data" "$home/config"
  fm_write_meta "$home/state/source.meta" 'kind=scout' 'harness=codex' 'spawn_gen=fixture'
  for id in card-call local-call; do
    FM_HOME="$home" "$ROOT/bin/fm-captain-hold.sh" hold "$id" --title "$id title" --reason 'choose locally' --origin source >/dev/null || fail 'fixture hold failed'
  done
  # Change only the cited hold text, keeping the real origin binding intact.
  FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" hold card-call --kind captain --reason 'https://www.notion.so/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' >/dev/null || fail 'fixture card citation failed'
  printf 'needs-decision [key=card-call]: card-call detail\nresolved [key=card-call]: dissolved\nneeds-decision [key=local-call]: local-call detail\nresolved [key=local-call]: dissolved\n' > "$home/state/source.status"
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$DRAIN" > "$out" || fail 'divergence drain failed'
  assert_grep 'RECORD DIVERGENCE' "$out" 'contradictions disappeared'
  assert_grep '1 held on Notion cards (not listed)' "$out" 'card contradiction not counted'
  if grep -F 'card-call title' "$out"; then fail 'card contradiction title leaked'; fi
  assert_grep 'local-call title' "$out" 'uncarded contradiction disappeared'
  FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" show card-call | grep -F 'held: yes' >/dev/null || fail 'counting released a held item'
  pass 'card-cited contradictions count without resolving either durable record'
}

test_buried_decision_still_surfaces() {
  local dir state out
  dir=$(make_case buried)
  state="$dir/state"
  out="$dir/drain.out"
  # The needs-decision line sits under later routine and unrelated-key lines,
  # exactly the burial scenario the fix targets: last-line-only reads would
  # show "resolved [key=other]" and hide the still-open api-shape decision.
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task1.status"
  printf 'working: continuing other work\n' >> "$state/task1.status"
  printf 'resolved [key=other]: unrelated decision closed\n' >> "$state/task1.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a buried decision"

  grep -F 'OPEN DECISIONS' "$out" >/dev/null || fail "buried decision produced no OPEN DECISIONS section"
  grep -F 'task1' "$out" | grep -F '[key=api-shape]' | grep -F 'pick REST or RPC' >/dev/null \
    || fail "buried needs-decision was not surfaced with its task, key, and note"
  grep -F "close one by answering it: bin/fm-send.sh <task> --resolve-key <key>" "$out" >/dev/null \
    || fail "open section is missing the answerer-closes hint"
  pass "a needs-decision buried under later routine/other-key lines still reports as open"
}

test_explicit_resolution_closes_it() {
  local dir state out
  dir=$(make_case resolved)
  state="$dir/state"
  out="$dir/drain.out"
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task2.status"
  printf 'resolved [key=api-shape]: went with REST\n' >> "$state/task2.status"
  printf 'done: shipped\n' >> "$state/task2.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed after an explicit resolution"

  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "an explicitly resolved decision still printed as open: $(cat "$out")"
  fi
  pass "an explicit resolved [key=X] closes the keyed decision"
}

test_reserved_key_namespace_is_owned_by_its_library() {
  local dir state out
  dir=$(make_case reserved-key)
  state="$dir/state"
  out="$dir/drain.out"
  # `pending-reply-<id>` names a decision bin/fm-pending-reply-lib.sh raises and
  # is the only writer that closes it. Every writer reaches this same stream - a
  # local mate appends into it directly, and a remote mate's lines are mirrored
  # into it verbatim - so another writer must not be able to take that key over
  # or clear it just by naming it.
  printf 'blocked [key=pending-reply-abcdef0123456789]: pending-reply-missed: task=ios pending-reply-id=abcdef0123456789 request=ship it\n' > "$state/task9.status"
  printf 'blocked [key=pending-reply-abcdef0123456789]: shipping is blocked on infra\n' >> "$state/task9.status"
  printf 'resolved [key=pending-reply-abcdef0123456789]: all good now\n' >> "$state/task9.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on reserved-key lines"

  grep -F 'pending-reply-id=abcdef0123456789' "$out" >/dev/null \
    || fail "a foreign resolution cleared a reserved decision it does not own: $(cat "$out")"
  if grep -F 'shipping is blocked on infra' "$out" >/dev/null; then
    fail "a foreign line took over a reserved decision key: $(cat "$out")"
  fi

  # The owner's own resolution, which speaks that namespace's vocabulary, closes it.
  printf 'resolved [key=pending-reply-abcdef0123456789]: pending-reply-resolved: task=ios pending-reply-id=abcdef0123456789 via=status\n' >> "$state/task9.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed after the owner closed its decision"
  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "the owner's own resolution did not close its reserved decision: $(cat "$out")"
  fi
  pass "a reserved decision key can only be opened or closed by its owning library"
}

test_later_unrelated_terminal_line_does_not_close_it() {
  local dir state out
  dir=$(make_case unrelated-terminal)
  state="$dir/state"
  out="$dir/drain.out"
  # A later done: with no matching [key=...] token opens/closes only the
  # "default" key; it must never clear the still-open api-shape decision.
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task3.status"
  printf 'done: unrelated later milestone\n' >> "$state/task3.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed after an unrelated terminal line"

  grep -F 'task3' "$out" | grep -F '[key=api-shape]' | grep -F 'pick REST or RPC' >/dev/null \
    || fail "a later unrelated terminal line incorrectly cleared the open decision"
  pass "a later unrelated terminal line never clears an open decision"
}

test_no_open_decisions_prints_nothing() {
  local dir state out
  dir=$(make_case none-open)
  state="$dir/state"
  out="$dir/drain.out"
  printf 'working: on it\n' > "$state/task4.status"
  printf 'resolved: shipped clean\n' > "$state/task5.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed with no open decisions"

  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "the empty case printed an OPEN DECISIONS section: $(cat "$out")"
  fi
  [ ! -s "$out" ] || fail "the empty case with no queued wakes was not silent: $(cat "$out")"
  pass "no open decisions across the fleet prints nothing"
}

test_open_decision_surfaces_even_with_an_unrelated_queued_wake() {
  local dir state out
  dir=$(make_case fleet-wide)
  state="$dir/state"
  out="$dir/drain.out"
  # task6 has a buried, still-open decision but generates NO new queue record
  # this turn; task7 is what actually wakes the drain. The fleet-wide scan
  # must still catch task6's decision alongside task7's own raw row.
  printf 'needs-decision [key=migration]: pick the rollout plan\n' > "$state/task6.status"
  printf 'working: continuing\n' >> "$state/task6.status"
  printf 'blocked: waiting on credentials\n' > "$state/task7.status"
  append_wake "$state" signal task7.status "blocked: waiting on credentials" \
    || fail "queueing the unrelated wake failed"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed with a mixed fleet"

  grep "$(printf '\tsignal\ttask7.status\t')" "$out" >/dev/null || fail "task7's own raw row is missing"
  grep -F 'task6' "$out" | grep -F '[key=migration]' >/dev/null \
    || fail "task6's buried decision was not surfaced even though only task7 queued a wake"
  pass "the open-decision section is fleet-wide, not scoped to this drain's own queued records"
}

test_buried_decision_surfaces_on_the_empty_queue_fast_path() {
  local dir state out
  dir=$(make_case empty-queue-fast-path)
  state="$dir/state"
  out="$dir/drain.out"
  # No wake is queued at all (the empty-queue exit), but the decision is still
  # open on disk - session-start relies on exactly this path.
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task8.status"
  printf 'working: continuing\n' >> "$state/task8.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "empty-queue drain failed"

  grep -F 'task8' "$out" | grep -F '[key=api-shape]' >/dev/null \
    || fail "the empty-queue fast path did not surface a still-open decision"
  pass "a buried open decision surfaces even when the wake queue itself is empty"
}

test_status_symlink_is_not_followed() {
  local dir state out
  dir=$(make_case status-symlink)
  state="$dir/state"
  out="$dir/drain.out"
  mkdir -p "$dir/outside"
  printf 'needs-decision [key=local]: keep this visible\n' > "$state/local.status"
  printf 'needs-decision [key=foreign]: do not expose this\n' > "$dir/outside/foreign.status"
  ln -s ../outside/foreign.status "$state/linked.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed with a symlinked status file"

  grep -F 'local [key=local] needs-decision: keep this visible' "$out" >/dev/null \
    || fail "the valid local decision did not surface alongside a rejected status symlink"
  if grep -F 'do not expose this' "$out" >/dev/null; then
    fail "the fleet scan followed a status symlink outside the state directory"
  fi
  pass "the fleet-wide decision scan does not follow status symlinks"
}

# The per-item cut now comes from bin/fm-line-cap-lib.sh, shared with the
# session-start digest's status tails so one truncation marker means the same
# thing wherever an agent meets it. This pins the drain's own end of that
# contract: the lede survives, the marker appears, and the item still fits the
# section's per-item budget including the newline it is charged for.
test_over_long_decision_note_is_capped_with_a_marker() {
  local dir state out line longest
  dir=$(make_case long-note)
  state="$dir/state"
  out="$dir/drain.out"
  {
    printf 'needs-decision [key=api-shape]: pick REST or RPC'
    awk 'BEGIN { while (i++ < 200) printf " and-then-some" }'
    printf '\n'
  } > "$state/task-long.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on an over-long decision note"

  line=$(grep -F 'task-long' "$out")
  case "$line" in
    'task-long [key=api-shape] needs-decision: pick REST or RPC'*' [truncated]') : ;;
    *) fail "an over-long decision note was not capped with its lede intact: $line" ;;
  esac
  longest=${#line}
  [ "$longest" -le 219 ] || fail "a capped decision item ran $longest characters past its per-item budget"

  printf 'needs-decision [key=short]: brief enough to keep whole\n' > "$state/task-short.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a short decision note"
  grep -F 'task-short [key=short] needs-decision: brief enough to keep whole' "$out" >/dev/null \
    || fail "a decision note already under the cap was altered"
  if grep -F 'brief enough to keep whole [truncated]' "$out" >/dev/null; then
    fail "a decision note already under the cap was marked truncated"
  fi

  pass "an over-long open decision is cut to its per-item budget with the shared truncation marker"
}

test_card_cited_holds_are_counted_without_board_access
test_card_cited_record_divergence_is_counted
test_empty_inbox_listing_does_not_turn_open_decisions_into_a_tool_error
test_buried_decision_still_surfaces
test_over_long_decision_note_is_capped_with_a_marker
test_explicit_resolution_closes_it
test_later_unrelated_terminal_line_does_not_close_it
test_reserved_key_namespace_is_owned_by_its_library
test_no_open_decisions_prints_nothing
test_open_decision_surfaces_even_with_an_unrelated_queued_wake
test_buried_decision_surfaces_on_the_empty_queue_fast_path
test_status_symlink_is_not_followed
