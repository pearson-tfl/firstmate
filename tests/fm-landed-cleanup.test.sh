#!/usr/bin/env bash
# Landing must release the isolated copy through ordinary teardown. The
# landed-work test in bin/fm-teardown.sh remains the gate: unlanded work stays.
set -u
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$ROOT/bin/fm-dod-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-landed-cleanup)
fm_git_identity fmtest fmtest@example.invalid

install_cleanup_fakes() {
  local fakebin=$1
  mkdir -p "$fakebin"
  cat > "$fakebin/treehouse" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = return ]; then
  wt=${3:-}
  printf 'return %s\n' "$wt" >> "${FM_TEST_TREEHOUSE_LOG:-/dev/null}"
  if [ -n "$wt" ] && [ -e "$wt" ]; then
    rm -rf -- "$wt"
  fi
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/treehouse"
  fm_fake_exit0 "$fakebin" tmux
  fm_test_fake_gh "$fakebin"
  fm_test_fake_gh_axi "$fakebin"
  fm_test_fake_no_mistakes "$fakebin"
}

make_landed_ship() {
  local name=$1
  local mode=${2:-local-only}
  CASE="$TMP_ROOT/$name"
  PROJ="$CASE/project"
  WT="$CASE/worker"
  HOME_DIR="$CASE/home"
  META="$HOME_DIR/state/local-task.meta"
  mkdir -p "$HOME_DIR/state" "$HOME_DIR/data/local-task" "$HOME_DIR/config" "$HOME_DIR/bin"
  printf '#!/bin/sh\nexit 0\n' > "$HOME_DIR/bin/fm-guard.sh"
  chmod +x "$HOME_DIR/bin/fm-guard.sh"
  install_cleanup_fakes "$CASE/fakebin"
  fm_git_worktree "$PROJ" "$WT" fm/local-task
  printf 'approved X\n' > "$WT/approved.txt"
  git -C "$WT" add approved.txt
  git -C "$WT" commit -q -m X
  X=$(git -C "$WT" rev-parse HEAD)
  fm_write_meta "$META" \
    "window=firstmate:fm-local-task" \
    "endpoint_task_id=local-task" \
    "worktree=$WT" \
    "project=$PROJ" \
    "kind=ship" \
    "mode=$mode" \
    "branch=fm/local-task" \
    "spawn_gen=fixture-1"
  printf 'brief\n' > "$HOME_DIR/data/local-task/brief.md"
  FM_TEST_TREEHOUSE_LOG="$CASE/treehouse.log"
  export FM_TEST_TREEHOUSE_LOG
}

record_done() {
  local mode=${1:-local-only}
  FM_HOME="$HOME_DIR" fm_dod_accept_ship_done ship "$mode" "$WT" "$PROJ" \
    'done [at=1790000000]: ready in branch fm/local-task' \
    "$HOME_DIR/state" local-task "$META"
}

land() {
  PATH="$CASE/fakebin:$PATH" \
  FM_ROOT_OVERRIDE="$HOME_DIR" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
  FM_DATA_OVERRIDE="$HOME_DIR/data" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
  FM_TEST_TREEHOUSE_LOG="$CASE/treehouse.log" \
    bash "$ROOT/bin/fm-merge-local.sh" local-task
}

sweep() {
  PATH="$CASE/fakebin:$PATH" \
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
  FM_DATA_OVERRIDE="$HOME_DIR/data" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
  FM_TEST_TREEHOUSE_LOG="$CASE/treehouse.log" \
    bash "$ROOT/bin/fm-landed-cleanup.sh" --sweep
}

test_local_merge_removes_the_worker_copy() {
  make_landed_ship local-merge-copy
  record_done || fail 'done head was not accepted'
  land >/dev/null || fail 'approved work did not land'
  [ "$(git -C "$PROJ" rev-parse HEAD)" = "$X" ] || fail 'landing did not use the approved head'
  [ ! -e "$WT" ] || fail "the worker copy was still on disk after landing: $WT"
  [ -f "$HOME_DIR/data/local-task/brief.md" ] || fail 'landing deleted the task brief'
  pass 'a local-only landing removes the worker copy and keeps the brief'
}

test_sweep_removes_a_landed_leftover_copy() {
  make_landed_ship sweep-landed
  record_done || fail 'done head was not accepted'
  git -C "$PROJ" update-ref refs/heads/main "$X"
  [ -d "$WT" ] || fail 'fixture lost the worker copy before the sweep'
  sweep >/dev/null || fail 'landed-cleanup sweep failed'
  [ ! -e "$WT" ] || fail "the landed leftover copy was still on disk after the sweep: $WT"
  pass 'a session-start sweep removes a landed leftover copy'
}

test_sweep_keeps_unlanded_work() {
  make_landed_ship sweep-unlanded
  record_done || fail 'done head was not accepted'
  [ -d "$WT" ] || fail 'fixture lost the unlanded copy'
  sweep >/dev/null || fail 'unlanded sweep should not fail the caller'
  [ -d "$WT" ] || fail 'the sweep removed unlanded work'
  [ "$(git -C "$WT" rev-parse HEAD)" = "$X" ] || fail 'the sweep moved unlanded HEAD'
  pass 'a session-start sweep leaves unlanded work in place'
}

test_sweep_keeps_a_pushed_unmerged_copy() {
  make_landed_ship sweep-pushed-open no-mistakes
  record_done no-mistakes || fail 'done head was not accepted'
  git -C "$WT" push -q origin HEAD || fail 'fixture could not push the ship branch'
  [ -z "$(git -C "$WT" log --format=%H HEAD --not --remotes --)" ] \
    || fail 'fixture still had commits that were not on a remote'
  [ -d "$WT" ] || fail 'fixture lost the pushed copy'
  sweep >/dev/null || fail 'pushed-unmerged sweep should not fail the caller'
  [ -d "$WT" ] || fail 'the sweep removed a pushed copy whose PR had not merged'
  [ "$(git -C "$WT" rev-parse HEAD)" = "$X" ] || fail 'the sweep moved the open PR copy'
  pass 'a session-start sweep leaves a pushed unmerged copy in place'
}

test_unlanded_teardown_keeps_review_clones() {
  make_landed_ship unlanded-copy
  mkdir -p "$HOME_DIR/data/local-task/copy-deadbeef/.git"
  printf 'clone\n' > "$HOME_DIR/data/local-task/copy-deadbeef/README"
  PATH="$CASE/fakebin:$PATH" \
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
  FM_DATA_OVERRIDE="$HOME_DIR/data" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
  FM_TEST_TREEHOUSE_LOG="$CASE/treehouse.log" \
    bash "$ROOT/bin/fm-teardown.sh" local-task >/dev/null 2>&1
  [ -d "$HOME_DIR/data/local-task/copy-deadbeef" ] \
    || fail 'teardown removed a review clone while the work was still unlanded'
  [ -d "$WT" ] || fail 'teardown removed the unlanded worker copy'
  pass 'teardown leaves review clones in place when the landed-work test refuses'
}

test_teardown_removes_review_clones() {
  make_landed_ship review-copy
  git -C "$PROJ" update-ref refs/heads/main "$X"
  mkdir -p "$HOME_DIR/data/local-task/copy-deadbeef/.git"
  printf 'clone\n' > "$HOME_DIR/data/local-task/copy-deadbeef/README"
  printf 'log\n' > "$HOME_DIR/data/local-task/copy-notes.log"
  PATH="$CASE/fakebin:$PATH" \
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
  FM_DATA_OVERRIDE="$HOME_DIR/data" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
  FM_TEST_TREEHOUSE_LOG="$CASE/treehouse.log" \
    bash "$ROOT/bin/fm-teardown.sh" local-task >/dev/null \
    || fail 'teardown of landed work with a review clone failed'
  [ ! -e "$HOME_DIR/data/local-task/copy-deadbeef" ] \
    || fail 'teardown left the review clone on disk'
  [ -f "$HOME_DIR/data/local-task/brief.md" ] || fail 'teardown deleted the task brief'
  [ -f "$HOME_DIR/data/local-task/copy-notes.log" ] || fail 'teardown deleted a non-clone copy-* file'
  pass 'teardown removes review clones under data/<id>/copy-* and keeps the brief'
}

fm_test_run test_local_merge_removes_the_worker_copy \
  test_sweep_removes_a_landed_leftover_copy \
  test_sweep_keeps_unlanded_work \
  test_sweep_keeps_a_pushed_unmerged_copy \
  test_unlanded_teardown_keeps_review_clones \
  test_teardown_removes_review_clones
