#!/usr/bin/env bash
# tests/fm-classify-crew-state-memo.test.sh - with FM_CREW_STATE_MEMO=1, the
# absorb helpers share one fm-crew-state.sh exec per task id until reset.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-classify-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-classify-crew-state-memo)
FAKEBIN=$(fm_fakebin "$TMP_ROOT")
make_fake_crew_state "$FAKEBIN" >/dev/null
export FM_CREW_STATE_BIN="$FAKEBIN/fm-crew-state.sh"
export FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)'

count_reads() {
  if [ -f "$FM_FAKE_CREW_STATE_LOG" ]; then
    wc -l < "$FM_FAKE_CREW_STATE_LOG" | tr -d ' '
  else
    printf 0
  fi
}

test_memo_off_reads_every_call() {
  FM_CREW_STATE_MEMO=0
  crew_state_memo_reset
  export FM_FAKE_CREW_STATE_LOG="$TMP_ROOT/off.log"
  : > "$FM_FAKE_CREW_STATE_LOG"
  crew_is_provably_working a || fail "expected working"
  crew_is_provably_working a || fail "expected working again"
  crew_is_paused a && fail "working crew classed paused"
  [ "$(count_reads)" = 3 ] || fail "memo-off should exec once per call, got $(count_reads)"
  pass "without the memo, each absorb helper call execs the current-state reader"
}

test_memo_shares_one_read_per_id() {
  export FM_CREW_STATE_MEMO=1
  crew_state_memo_reset
  export FM_FAKE_CREW_STATE_LOG="$TMP_ROOT/on.log"
  : > "$FM_FAKE_CREW_STATE_LOG"
  crew_is_provably_working ship-a || fail "expected working"
  crew_is_provably_working ship-a || fail "expected working again"
  [ "$(crew_absorb_class ship-a)" = working ] || fail "absorb class drifted from the memo"
  crew_is_paused ship-a && fail "working crew classed paused"
  [ "$(count_reads)" = 1 ] || fail "memo should exec once per id, got $(count_reads)"
  crew_is_provably_working ship-b || fail "second id should still work"
  [ "$(count_reads)" = 2 ] || fail "a second id should exec once more, got $(count_reads)"
  pass "FM_CREW_STATE_MEMO=1 reuses one current-state read per task id"
}

test_memo_reset_reads_again() {
  export FM_CREW_STATE_MEMO=1
  crew_state_memo_reset
  export FM_FAKE_CREW_STATE_LOG="$TMP_ROOT/reset.log"
  : > "$FM_FAKE_CREW_STATE_LOG"
  crew_is_provably_working ship-a || fail "expected working"
  crew_state_memo_reset
  crew_is_provably_working ship-a || fail "expected working after reset"
  [ "$(count_reads)" = 2 ] || fail "reset should drop the memo, got $(count_reads)"
  pass "crew_state_memo_reset drops the in-process current-state memo"
}

fm_test_run test_memo_off_reads_every_call test_memo_shares_one_read_per_id \
  test_memo_reset_reads_again
