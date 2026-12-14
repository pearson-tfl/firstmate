#!/usr/bin/env bash
# Orca's cold-resume Claude invocation for a seat with a Firstmate pin record.
# Usage: fm-orca-claude-restore.sh <pin-record> [claude args...]
# The record writer owns the literal fields. Re-evaluate allowed accounts at
# launch, pre-register only this seat's workspace through the existing trust
# boundary, then install the shared private editor bridge and exec Claude.
# Retain the bridge under /tmp for this launch's lifetime, like fm-spawn's task
# editor. Never switches the global login or bypasses hooks.
set -u
BIN=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/fm-worker-account-lib.sh
. "$BIN/fm-worker-account-lib.sh"
[ "$#" -gt 0 ] || exit 2
record=$1
shift
[ -f "$record" ] && [ ! -L "$record" ] && [ -O "$record" ] || exit 1
{
  IFS= read -r prior && IFS= read -r helper && IFS= read -r workspace \
    && IFS= read -r config && IFS= read -r project && IFS= read -r mate
} < "$record" || exit 1
[ -n "${ORCA_TERMINAL_HANDLE:-}" ] || exit 1
case "${ORCA_WORKTREE_ID:-}" in *::"$workspace") ;; *) echo 'error: Claude restore record does not name this Orca workspace' >&2; exit 1 ;; esac
[ "$(pwd -P)" = "$(cd "$workspace" && pwd -P)" ] || exit 1
executable=$(command -v claude) || exit 1
selection=$(fm_worker_account_select claude "$config" '' "$executable" '' "$mate" "${project##*/}") || exit 1
if [ -n "$selection" ]; then
  root=${selection#*$'\t'}; root=${root%%$'\t'*}
else
  root=$prior
  [ "$root" != default ] || root=
  fm_worker_account_check claude "$prior" "$root" "$executable" || exit 1
fi
for var in $FM_WORKER_ACCOUNT_CLAUDE_SHED; do unset "$var"; done
unset ORCA_CLAUDE_PROFILE_POINTER ORCA_CLAUDE_INJECTED_CONFIG_DIR
if [ -n "$root" ]; then export CLAUDE_CONFIG_DIR=$root; else unset CLAUDE_CONFIG_DIR; fi
if [ -n "$mate" ]; then
  "$BIN/fm-claude-trust.sh" --secondmate-home "$workspace" "$mate" >/dev/null || exit 1
else
  "$BIN/fm-claude-trust.sh" "$workspace" "$project" >/dev/null || exit 1
fi
bridge=$(mktemp -d /tmp/fm-claude-restore.XXXXXXXX) || exit 1
mkdir -m 700 "$bridge/draft" || exit 1
draft_editor=$(python3 "$BIN/fm-claude-draft.py" install-editor "$bridge") || exit 1
export FM_CLAUDE_DRAFT_DIR="$bridge/draft"
export FM_CLAUDE_REAL_EDITOR="${FM_CLAUDE_REAL_EDITOR:-${VISUAL:-${EDITOR:-vi}}}"
export EDITOR="$draft_editor" VISUAL="$draft_editor"
fm_worker_account_orca_pin_write "$workspace" "${root:-default}" \
  "$config" "$project" "$mate" "$FM_CLAUDE_DRAFT_DIR" || exit 1
exec "$executable" "$@"
