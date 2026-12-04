#!/usr/bin/env bash
# Shared captain-merge-ask intake and legacy-outcome projection.
# fm_merge_ask_check <task-id> <text> [<project>] [<exception>]
# Returns 1 with FM_MERGE_ASK_ORDER when a merge ask must go to the owning
# seat instead of the captain, 0 otherwise, 2 for an invalid exception.
# Merge questions are recognized by a merge/merging word plus a canonical PR
# URL in the text or task metadata. A project is the task's project basename,
# the caller's project, or the URL's repository name, in that order. Registered
# posture comes only from fm-project-mode, never a prose yolo claim.
# --merge-exception accepts only one-way-door:<reason> or unasked-delete:<reason>.
# The explicit field, not prose, preserves an irreversible/destructive call.
# Readiness uses fm-pr-merge --check-only; unreadable/red/pending checks retain
# the ask, and no forge mutation is performed here. Scope remains the seat's
# responsibility, as it is for fm-pr-merge: this does not authorize a merge.
# fm_merge_ask_project_outcomes projects legacy captain JSONL delivery reads
# into owner merge orders without rewriting the append-only evidence store.

FM_MERGE_ASK_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pr-lib.sh
. "$FM_MERGE_ASK_LIB_DIR/fm-pr-lib.sh"

fm_merge_ask_exception_valid() {
  local exception=${1:-} reason
  [ -n "$exception" ] || return 0
  case "$exception" in
    one-way-door:*|unasked-delete:*) reason=${exception#*:} ;;
    *) return 1 ;;
  esac
  # Whitespace alone is not a stated reason.
  [ -n "${reason//[[:space:]]/}" ]
}

fm_merge_ask_check() {
  local task=$1 text=$2 project=${3:-} exception=${4:-}
  local state=${FM_STATE_OVERRIDE:-${STATE:-$FM_HOME/state}} meta urls url posture recorded_project
  FM_MERGE_ASK_ORDER=
  if ! fm_merge_ask_exception_valid "$exception"; then
    printf 'error: --merge-exception requires one-way-door:<reason> or unasked-delete:<reason>\n' >&2
    return 2
  fi
  [ -z "$exception" ] || return 0
  printf '%s\n' "$text" | grep -Eiq '(^|[^[:alnum:]_])merg(e|ing)([^[:alnum:]_]|$)' || return 0
  fm_pr_task_id_valid "$task" || return 0
  meta="$state/$task.meta"
  if [ -f "$meta" ] && [ ! -L "$meta" ]; then
    recorded_project=$(awk -F= '/^project=/ {sub(/^[^=]*=/, ""); value=$0} END {print value}' "$meta")
    [ -z "$recorded_project" ] || project=$recorded_project
    text="$text
$(awk '/^pr=/ {sub(/^pr=/, ""); print}' "$meta")"
  fi
  project=${project%/}
  project=${project##*/}
  # Include URLs at end of line, and strip only prose delimiters rejected by
  # the canonical parser. sort -u avoids repeated forge reads for one PR.
  urls=$(printf '%s\n' "$text" | grep -Eo 'https://[^[:space:]<>"`]+' | sed 's/[),.;?]*$//' | LC_ALL=C sort -u) || urls=
  while IFS= read -r url; do
    [ -n "$url" ] || continue
    fm_pr_url_parse "$url" || continue
    posture=$(bash "$FM_MERGE_ASK_LIB_DIR/fm-project-mode.sh" "${project:-$FM_PR_REPO}" 2>/dev/null) || continue
    case "$posture" in *' on') ;; *) continue ;; esac
    if bash "$FM_MERGE_ASK_LIB_DIR/fm-pr-merge.sh" --check-only "$task" "$FM_PR_URL" >/dev/null 2>&1; then
      FM_MERGE_ASK_ORDER="Merge order for the owning seat, not a captain decision: $FM_PR_URL is green on a +yolo project. Merge in-scope work through bin/fm-pr-merge.sh $task $FM_PR_URL; do not ask for merge approval."
      return 1
    fi
  done <<URLS
$urls
URLS
  return 0
}

fm_merge_ask_project_outcomes() {
  local row task summary exception rc order
  while IFS= read -r row; do
    if [ "$(printf '%s\n' "$row" | jq -r '.verdict')" = captain ]; then
      task=$(printf '%s\n' "$row" | jq -r '.task') || return 1
      summary=$(printf '%s\n' "$row" | jq -r '.summary') || return 1
      exception=$(printf '%s\n' "$row" | jq -r '.mergeException // ""') || return 1
      rc=0
      fm_merge_ask_check "$task" "$summary" '' "$exception" || rc=$?
      case "$rc" in
        1)
          order=$FM_MERGE_ASK_ORDER
          row=$(printf '%s\n' "$row" | jq -c --arg summary "$order" '.recordedSummary = .summary | .summary = $summary') || return 1
          ;;
        2) return 1 ;;
      esac
    fi
    printf '%s\n' "$row" || return 1
  done
}
