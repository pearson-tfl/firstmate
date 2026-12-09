#!/usr/bin/env bash
# fm-claude-session-sync.sh <state-dir> <id>
# Refresh agent_session_id from this incarnation's Claude SessionStart receipt.
# Called after record-claude and before control resume/account preflight, so
# /clear follows the new conversation even for already-running older wiring.
# Never guess from cwd alone or argv's original --session-id. A held metadata
# lock is a harmless deferral: spawn may still own it while waiting for this
# very hook. The next hook/control preflight retries from the durable receipt.
# Exit 0=updated/unchanged/deferred; 1=missing or stale receipt/refused publication.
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
[ "$#" -eq 2 ] && [ -d "$STATE" ] || exit 1
case "$ID" in ''|*[!A-Za-z0-9._-]*) exit 1 ;; esac
META=$STATE/$ID.meta
RECEIPT=$STATE/$ID.launch-readback.json
[ -f "$META" ] && [ ! -L "$META" ] && [ -f "$RECEIPT" ] && [ ! -L "$RECEIPT" ] || exit 1
LOCK=$(fm_meta_lock_path "$META") || exit 1
fm_lock_try_acquire "$LOCK" || exit 0
TMP=
cleanup() {
  [ -z "$TMP" ] || rm -f "$TMP"
  fm_lock_release "$LOCK" || true
}
trap cleanup EXIT
TMP=$(mktemp "$STATE/.$ID.meta.session.XXXXXX") || exit 1
python3 - "$META" "$RECEIPT" "$STATE/$ID.busy-gen" "$TMP" "$SCRIPT_DIR" <<'PY' || exit 1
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
        if sep:
            if key in values:
                raise ValueError('duplicate metadata key')
            values[key] = value
    record = json.loads(receipt.read_text())
    generation = sidecar.read_text().strip()
    session = record.get('session')
    if (not generation or record.get('generation') != generation
            or values.get('busy_gen') != generation
            or values.get('harness') != 'claude' or record.get('harness') != 'claude'
            or not same_folder(record.get('cwd'), values.get('worktree'))
            or str(uuid.UUID(session)) != session):
        raise ValueError('stale or invalid SessionStart identity')
    output = [row for row in rows if not row.startswith('agent_session_id=')]
    output.append('agent_session_id=' + session)
    target.write_text('\n'.join(output) + '\n')
except (OSError, ValueError, TypeError, AttributeError) as error:
    print('error: cannot refresh Claude session: ' + str(error), file=sys.stderr)
    sys.exit(1)
PY
fm_backlog_atomic_transition publish "$TMP" "$META" 'task record' "$STATE" || exit 1
