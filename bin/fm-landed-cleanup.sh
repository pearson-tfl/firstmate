#!/usr/bin/env bash
# After work has landed, run ordinary teardown so the isolated copy is released
# without an agent having to remember. bin/fm-teardown.sh owns the landed-work
# test, the copy return/remove, and every --force boundary; this script never
# passes --force.
# A named task is the merge/landing follow-up. Teardown's exit status is
# returned so a landing command can still treat the merge as done. Exit 0 and
# 4 are finished cleanup (4 means a returned pool slot was lost). Any other
# non-zero exit prints the retry warning; callers do not restate it.
# --sweep retries that same ordinary teardown only for records whose landing is
# already recorded: a merge-notification marker, a local-only done head that is
# already on that project's landing branch (bin/fm-tangle-lib.sh), or a scout
# whose last status line is done. It does not walk every live ship. A
# successful release prints one line naming the task. An unexpected teardown
# failure prints the warning and is retried by the next session start.
# Secondmates are skipped: their teardown is retirement, not landed-work
# cleanup.
# Usage: fm-landed-cleanup.sh <task-id>
#        fm-landed-cleanup.sh --sweep
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-tangle-lib.sh
. "$SCRIPT_DIR/fm-tangle-lib.sh"

cleanup_one() {  # <task-id>
  local id=$1 rc=0
  "$SCRIPT_DIR/fm-teardown.sh" "$id" || rc=$?
  case "$rc" in
    0|4) return "$rc" ;;
  esac
  echo "warning: landed cleanup for $id did not finish; the next session start will retry" >&2
  return "$rc"
}

local_done_head_on_landing_branch() {  # <project> <head>
  local proj=$1 head=$2 landing
  [ -n "$head" ] && [ -n "$proj" ] && [ -d "$proj" ] || return 1
  git -C "$proj" rev-parse --verify --quiet "$head^{commit}" >/dev/null || return 1
  landing=$(fm_local_only_landing_branch "$proj") || return 1
  git -C "$proj" show-ref --verify --quiet "refs/heads/$landing" || return 1
  git -C "$proj" merge-base --is-ancestor "$head" "refs/heads/$landing"
}

scout_status_done() {  # <status-file>
  local status=$1 last
  [ -f "$status" ] && [ ! -L "$status" ] || return 1
  last=$(tail -n 1 "$status" || true)
  case "$last" in
    done\ *) return 0 ;;
  esac
  return 1
}

sweep_landing_recorded() {  # <task-id> <meta>
  local id=$1 meta=$2 kind mode proj head
  kind=$(grep '^kind=' "$meta" | tail -1 | cut -d= -f2- || true)
  [ "$kind" != secondmate ] || return 1
  if fm_pr_metadata_identity_parse "$meta" \
    && fm_pr_poll_merge_already_notified "$STATE" "$id" \
      "$FM_PR_META_PROVIDER" "$FM_PR_META_HOST" "$FM_PR_META_PATH" "$FM_PR_META_NUMBER"; then
    return 0
  fi
  mode=$(grep '^mode=' "$meta" | tail -1 | cut -d= -f2- || true)
  if [ "$mode" = local-only ]; then
    head=$(grep '^local_done_head=' "$meta" | tail -1 | cut -d= -f2- || true)
    proj=$(grep '^project=' "$meta" | tail -1 | cut -d= -f2- || true)
    local_done_head_on_landing_branch "$proj" "$head"
    return $?
  fi
  if [ "$kind" = scout ]; then
    scout_status_done "$STATE/$id.status"
    return $?
  fi
  return 1
}

sweep_recorded_teardown() {  # <task-id>
  local id=$1 out rc=0
  out=$(cleanup_one "$id" 2>&1) || rc=$?
  case "$rc" in
    0|4)
      printf 'released landed copy for %s\n' "$id"
      [ -z "$out" ] || printf '%s\n' "$out"
      ;;
    *)
      [ -z "$out" ] || printf '%s\n' "$out" >&2
      ;;
  esac
  return 0
}

if [ "${1-}" = --sweep ]; then
  [ "$#" -eq 1 ] || {
    echo "error: invalid landed-cleanup request" >&2
    exit 2
  }
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || exit 0
  for meta in "$STATE"/*.meta; do
    [ -e "$meta" ] || continue
    id=$(basename "$meta" .meta)
    fm_pr_task_id_valid "$id" || continue
    sweep_landing_recorded "$id" "$meta" || continue
    sweep_recorded_teardown "$id"
  done
  exit 0
fi

if [ "$#" -ne 1 ] || ! fm_pr_task_id_valid "$1"; then
  echo "error: invalid landed-cleanup request" >&2
  exit 2
fi

cleanup_one "$1"
