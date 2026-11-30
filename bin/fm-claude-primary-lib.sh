#!/usr/bin/env bash
# Pane-free Claude primary identity and the Stop hook's daemon target.
# A named lock alone is insufficient: the pinned helm pid must be an ancestor
# of this hook in the structured Orca session. A second chat cannot inherit it.
# Source-safe; callers provide fm_session_lock_owned_by_self and fm_pid_identity.
fm_claude_pane_free_primary() {  # <home> <state>
  local pid current=$$ count=0
  [ "${ORCA_STRUCTURED_SESSION:-}" = 1 ] && [ -n "${ORCA_AGENT_SESSION_ID:-}" ] || return 1
  [ "$(head -n 1 "$1/config/helm" 2>/dev/null)" = claude ] || return 1
  fm_session_lock_owned_by_self "$2" || return 1
  pid=$(head -n 1 "$2/helm-pid" 2>/dev/null) || return 1
  case "$pid" in ''|*[!0-9]*|0|1) return 1 ;; esac
  while [ "$count" -lt 64 ]; do
    [ "$current" = "$pid" ] && return 0
    current=$(ps -p "$current" -o ppid= 2>/dev/null | tr -d '[:space:]') || return 1
    case "$current" in ''|*[!0-9]*|0|1) return 1 ;; esac
    count=$((count + 1))
  done
  return 1
}

# The daemon is a child of the long-running async hook, not of a terminal.
# Verify both pid and kernel identity before accepting a delivery target.
fm_claude_away_hook_alive() {  # <state> <target-pid>
  local pid identity
  pid=$(head -n 1 "$1/.claude-away-hook-loaded" 2>/dev/null) || return 1
  [ "$pid" = "$2" ] || return 1
  identity=$(sed -n 2p "$1/.claude-away-hook-loaded" 2>/dev/null) || return 1
  [ -n "$identity" ] && [ "$(fm_pid_identity "$pid")" = "$identity" ]
}
