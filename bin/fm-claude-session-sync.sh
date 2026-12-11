#!/usr/bin/env bash
# fm-claude-session-sync.sh <state-dir> <id> [--require-sync|--check-only]
# Refresh agent_session_id after record-claude publishes a native SessionStart.
# Control resume/account uses --check-only: validate incarnation and receipt
# without publishing its session. Rotation can have repointed the metadata
# since that receipt; only the live hook may publish a newly observed session.
# Never guess from cwd alone or argv's original --session-id. A held metadata
# lock is a harmless hook deferral: spawn may own it while waiting for this
# very hook. --require-sync and --check-only refuse that deferral; the former
# publishes the receipt, the latter leaves the authoritative pointer untouched.
# Exit 0=updated/unchanged/checked/hook-deferred; 75=required check/sync locked;
# 76=receipt from a retired generation; 1=invalid arguments/state/publication.
set -u
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
STATE=${1:-}
ID=${2:-}
case "$#:${3:-}" in 2:|3:--require-sync|3:--check-only) ;; *) exit 1 ;; esac
[ -d "$STATE" ] || exit 1
case "$ID" in ''|*[!A-Za-z0-9._-]*) exit 1 ;; esac
META=$STATE/$ID.meta
RECEIPT=$STATE/$ID.launch-readback.json
[ -f "$META" ] && [ ! -L "$META" ] && [ -f "$RECEIPT" ] && [ ! -L "$RECEIPT" ] || exit 1
LOCK=$(fm_meta_lock_path "$META") || exit 1
if ! fm_lock_try_acquire "$LOCK"; then
  [ -n "${3:-}" ] || exit 0
  echo 'error: Claude session synchronization deferred by a held metadata lock; retry before stopping the agent' >&2
  exit 75
fi
TMP=
cleanup() {
  [ -z "$TMP" ] || rm -f "$TMP"
  fm_lock_release "$LOCK" || true
}
trap cleanup EXIT
TMP=$(mktemp "$STATE/.$ID.meta.session.XXXXXX") || exit 1
python3 - "$META" "$RECEIPT" "$STATE/$ID.busy-gen" "$TMP" "$SCRIPT_DIR" <<'PY'
import json
from pathlib import Path
import sys
import uuid
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[5])
from fm_path_identity import same_folder
meta, receipt, sidecar, target = map(Path, sys.argv[1:5])
try:
    rows = meta.read_text().splitlines()
    values = {}
    for row in rows:
        key, sep, value = row.partition('=')
        if sep and key in {'busy_gen', 'harness', 'worktree'}:
            if key in values:
                raise ValueError('duplicate identity metadata key: ' + key)
            values[key] = value
    record = json.loads(receipt.read_text())
    generation = sidecar.read_text().strip()
    session = record.get('session')
    receipt_generation = record.get('generation')
    if (not generation or not isinstance(receipt_generation, str) or not receipt_generation
            or values.get('busy_gen') != generation
            or values.get('harness') != 'claude' or record.get('harness') != 'claude'
            or not same_folder(record.get('cwd'), values.get('worktree'))
            or str(uuid.UUID(session)) != session):
        raise ValueError('stale or invalid SessionStart identity')
    if receipt_generation != generation:
        print('error: Claude SessionStart receipt belongs to a retired generation', file=sys.stderr)
        sys.exit(76)
    output = [row for row in rows if not row.startswith('agent_session_id=')]
    # Keep the PR tail intact for fm_pr_metadata_identity_parse.
    position = next((i for i, row in enumerate(output) if row.startswith('pr=')), len(output))
    output.insert(position, 'agent_session_id=' + session)
    target.write_text('\n'.join(output) + '\n')
except (OSError, ValueError, TypeError, AttributeError) as error:
    print('error: cannot refresh Claude session: ' + str(error), file=sys.stderr)
    sys.exit(1)
PY
rc=$?
[ "$rc" -eq 0 ] || exit "$rc"
[ "${3:-}" != --check-only ] || exit 0
fm_backlog_atomic_transition publish "$TMP" "$META" 'task record' "$STATE" || exit 1
