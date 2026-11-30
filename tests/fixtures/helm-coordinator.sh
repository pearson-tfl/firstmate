#!/usr/bin/env bash
# Portable kernel/session protocol fixture behind helm-claude.sh. It emits
# documented command-hook JSON, not a vendor behavior proof or permission seed.
set -eu
session=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --session-id|--resume) session=$2; shift 2 ;;
    --settings) shift 2 ;;
    *) exit 30 ;;
  esac
done
[ -n "$session" ] || exit 31
unset CLAUDE_PID CLAUDE_CODE_SESSION_ID
emit_start() {
  printf '{"hook_event_name":"SessionStart","session_id":"%s","source":"resume"}\n' "$session" |
    bash "$HELM_FIXTURE_CODE/bin/fm-sessionstart-run.sh"
}
emit_start
while :; do
  if [ -f "$FM_HOME/new-context" ]; then
    wanted=$(cat "$FM_HOME/new-context")
    if [ "$wanted" != "$session" ]; then
      session=$wanted
      emit_start
    fi
  fi
  sleep 0.1
done
