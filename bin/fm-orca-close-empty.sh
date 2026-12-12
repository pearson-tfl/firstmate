#!/usr/bin/env bash
# Compatibility entry point for a proven-empty Orca tab cleanup request.
# Usage: fm-orca-close-empty.sh --terminal HANDLE --worktree-id ID --path ABSOLUTE_DIR
#                             [--process-record FILE]
# Supported read-only evidence currently lacks positive primary/input-state
# proof. Requests therefore retain the tab and return 3, never input or close.
# A shell PID/birth and a bare frame are not sufficient; PS2 can look like PS1.
# Run on the terminal host: nonlocal ORCA_ENVIRONMENT and any ORCA_PAIRING_CODE
# refuse; the local alias is normalized to the default connection.
# The optional create record remains accepted for caller compatibility, not as
# proof that the shell has no unfinished input. No force-close flag exists.
# Exit 0: help. Exit 3: cleanup unavailable/refused. Exit 64: usage.
# FM_HOME optionally routes a named, deduplicated refusal alert to its supervisor.
set -u
usage() { printf '%s\n' 'Usage: fm-orca-close-empty.sh --terminal HANDLE --worktree-id ID --path ABSOLUTE_DIR [--process-record FILE]' 'Run on the terminal host; unset ORCA_ENVIRONMENT and ORCA_PAIRING_CODE for default local routing.' 'The local environment alias is accepted and normalized; other routing is refused.' 'Cleanup currently retains and alerts (exit 3): positive primary/empty-input evidence is unavailable.'; }
refuse_usage() { usage >&2; exit 64; }
terminal='' worktree='' path='' record=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --terminal|--worktree-id|--path|--process-record)
      [ "$#" -ge 2 ] || refuse_usage
      case "$1" in
        --terminal) terminal=$2 ;;
        --worktree-id) worktree=$2 ;;
        --path) path=$2 ;;
        --process-record) record=$2 ;;
      esac
      shift 2 ;;
    *) refuse_usage ;;
  esac
done
if [ "${ORCA_ENVIRONMENT:-local}" != local ] || [ -n "${ORCA_PAIRING_CODE:-}" ]; then
  echo 'error: local kernel proof cannot close a paired terminal; run on its host with ORCA_ENVIRONMENT and ORCA_PAIRING_CODE unset' >&2
  exit 3
fi
# The CLI interprets the environment variable's literal "local" as a saved
# environment name. Only normalize after ruling out all nonlocal routing.
unset ORCA_ENVIRONMENT ORCA_PAIRING_CODE
[[ "$terminal" =~ ^term[_-][A-Za-z0-9_-]+$ ]] || refuse_usage
[ -n "$worktree" ] && [[ "$path" = /* ]] && [ -d "$path" ] || refuse_usage
SCRIPT_DIR=$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 3
# shellcheck source=bin/backends/orca.sh
. "$SCRIPT_DIR/backends/orca.sh" || exit 3
fm_backend_orca_close_empty "$terminal" "$worktree" "$path" "$record" || true
printf 'error: Orca workspace %s retained terminal %s: primary-prompt and empty input state are unproven; no input, replacement or close was sent.\n' "$worktree" "$terminal" >&2
exit 3
