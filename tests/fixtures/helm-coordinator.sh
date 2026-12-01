#!/usr/bin/env bash
# Portable kernel/session protocol fixture behind helm-claude.sh. It emits
# documented command-hook JSON, not a vendor behavior proof or permission seed.
set -eu
session=
settings=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --session-id|--resume) session=$2; shift 2 ;;
    --settings) settings=$2; shift 2 ;;
    *) exit 30 ;;
  esac
done
[ -n "$session" ] || exit 31
unset CLAUDE_PID CLAUDE_CODE_SESSION_ID
emit_start() {
  printf '{"hook_event_name":"SessionStart","session_id":"%s","source":"resume"}\n' "$session" |
    bash "$HELM_FIXTURE_CODE/bin/fm-sessionstart-run.sh"
  if [ -n "$settings" ]; then
    # The serializer supplies an epoch, not a grant. Run its guard inside the
    # actual admitted fixture ancestry after the public SessionStart seam.
    generation=$(python3 - "$settings" <<'PY'
import json, shlex, sys
hooks = json.load(open(sys.argv[1]))['hooks']['PreToolUse']
command = hooks[-1]['hooks'][0]['command']
words = shlex.split(command)
print(words[words.index('--generation') + 1])
PY
)
    payload=$(printf '{"hook_event_name":"PreToolUse","session_id":"%s"}' "$session")
    printf '%s\n' "$payload" | bash "$HELM_FIXTURE_CODE/bin/fm-helm-transfer.sh" \
      hook-owned --generation "$generation"
    if printf '%s\n' "$payload" | bash "$HELM_FIXTURE_CODE/bin/fm-helm-transfer.sh" \
      hook-owned --generation retired-fixture-epoch > "$FM_HOME/retired-guard.out" 2>&1; then
      exit 32
    fi
    grep -q 'retired admission generation' "$FM_HOME/retired-guard.out" || exit 33
    printf '%s|%s|%s\n' "$session" "$generation" "$$" > "$FM_HOME/fixture-hooks-ready"
  fi
}
emit_start
if [ "${HELM_FIXTURE_PRESTOPPED_CHILD:-}" = 1 ]; then
  sleep 90 &
  actor=$!
  kill -STOP "$actor"
  printf '%s\n' "$actor" > "$FM_HOME/fixture-prestopped-pid"
fi
if [ "${HELM_FIXTURE_DUPLICATE_PROCESS:-}" = 1 ] && [ ! -f "$FM_HOME/fixture-duplicate-pid" ]; then
  # A real shell descendant naturally inherits argv[0]; it is not a new seat.
  (while :; do sleep 1; done) &
  printf '%s\n' "$!" > "$FM_HOME/fixture-duplicate-pid"
fi
if [ "${HELM_FIXTURE_START_ESCAPE:-}" = 1 ] && [ ! -f "$FM_HOME/fixture-escape.json" ]; then
  python3 - "$FM_HOME/fixture-escape.json" "$HELM_FIXTURE_CODE/bin" <<'PY'
import json, subprocess, sys
sys.path.insert(0, sys.argv[2])
import fm_helm_process as processes
child = subprocess.Popen(['sleep', '90'], start_new_session=True)
with open(sys.argv[1], 'w') as handle:
    json.dump(processes.kernel(child.pid), handle)
PY
fi
if [ -n "${HELM_FIXTURE_FOREIGN_HOME:-}" ] && [ ! -f "$FM_HOME/fixture-foreign.json" ]; then
  python3 - "$FM_HOME/fixture-foreign.json" "$HELM_FIXTURE_CODE/bin" <<'PY'
import json, os, subprocess, sys
sys.path.insert(0, sys.argv[2])
import fm_helm_process as processes
child = subprocess.Popen(['sleep', '90'], env=dict(os.environ, FM_HOME=os.environ['HELM_FIXTURE_FOREIGN_HOME']))
with open(sys.argv[1], 'w') as handle:
    json.dump(processes.kernel(child.pid), handle)
PY
fi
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
