#!/usr/bin/env bash
# Opt-in launch-policy prototype; NOT a replacement for fm-spawn.sh.
# Usage: fm-orca-chat-prototype.sh --home HOME --workspace PATH --kind
#   ship|scout|secondmate --id ID --agent AGENT --brief FILE --record NEW_DIR
#   [--project PATH] [--model ID [--effort LEVEL]]
# Opens a chat in an existing isolated copy/home. Never allocates a worktree,
# edits pins or Orca settings, sends external messages, or cleans up a seat.
# NEW_DIR is an exclusive private recovery record, retained after any launch
# attempt. Never retry an uncertain launch as a fresh launch.
# FM_ORCA_CHAT_CLI overrides CLI lookup for portable tests and isolated hosts.
# bin/fm_orca_chat_prototype.py owns preflight, receipts and metadata.
set -u
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=bin/backends/orca.sh
. "$SCRIPT_DIR/backends/orca.sh" || exit 1
ORCA_CLI=${FM_ORCA_CHAT_CLI:-}
if [ -z "$ORCA_CLI" ]; then
  ORCA_CLI=$(fm_backend_orca_bin) || exit 1
fi
exec python3 "$SCRIPT_DIR/fm_orca_chat_prototype.py" --orca-cli "$ORCA_CLI" "$@"
