#!/usr/bin/env bash
# Remove one proven-empty Orca terminal tab, including its persisted resume state.
# Usage: fm-orca-close-empty.sh --terminal HANDLE --worktree-id ID --path ABSOLUTE_DIR
#                             [--process-record FILE]
# This command runs on the terminal's execution host: nonlocal ORCA_ENVIRONMENT
# and nonempty ORCA_PAIRING_CODE are refused because kernel proof is local.
# Accepted local routing is normalized to this host's default CLI connection.
# Durable verification reads the active local profile's SQLite close receipt;
# unknown storage, missing receipts and persisted tab/resume references refuse.
# The optional process record is saved by Firstmate terminal creation. Without
# it, exact-handle kernel attribution is required. No input is ever sent.
# Mixed/split tabs, agents, children, drafts and unknown pre-close facts refuse
# without closing. A failed post-close verification is reported as unproven.
# Exit 0: durable removal verified. Exit 3: removal unproven/refused. Exit 64: usage.
# FM_HOME optionally routes a deduplicated refusal alert to the supervising home.
set -u
usage() { printf '%s\n' 'Usage: fm-orca-close-empty.sh --terminal HANDLE --worktree-id ID --path ABSOLUTE_DIR [--process-record FILE]' 'Run on the terminal host; unset ORCA_ENVIRONMENT and ORCA_PAIRING_CODE for default local routing.' 'The local environment alias is accepted and normalized; other routing is refused.' 'Durable verification requires a readable active local Orca profile close receipt.'; }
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
if ! fm_backend_orca_close_empty "$terminal" "$worktree" "$path" "$record"; then
  message="Orca workspace $worktree retained or could not verify removal of terminal $terminal: its sole empty tab was not proven; no input or replacement was sent."
  fm_backend_orca_seat_alert empty "$terminal" "$message" >&2 || true
  printf 'error: %s\n' "$message" >&2
  exit 3
fi
fm_backend_orca_alert_clear empty "$terminal" || true
printf 'removed terminal=%s worktree=%s\n' "$terminal" "$worktree"
