#!/usr/bin/env bash
# Opt-in real-Orca Chat launch receipt guard. Submits one tiny model prompt.
# Never provisions/removes a worktree or closes a seat. The operator supplies
# an unused linked scratch worktree, its primary project, and a NEW permanent
# evidence directory. Evidence and the throwaway chat remain for inspection.
# Required when opted in:
#   FM_ORCA_CHAT_LIVE_WORKSPACE=/absolute/scratch-linked-worktree
#   FM_ORCA_CHAT_LIVE_PROJECT=/absolute/primary-project
#   FM_ORCA_CHAT_LIVE_EVIDENCE=/absolute/new-proof-directory
# Scratch marker: .fm-orca-chat-live-scratch contains disposable-chat-proof.
# Run: FM_ORCA_CHAT_LIVE=1 bin/fm-test-run.sh tests/fm-orca-chat-prototype-live.test.sh
# Use only a host whose Orca Codex account is subscription-backed, not a paid
# API. This checks native Chat identity, not visual rendering or continuity.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/backends/orca.sh
. "$ROOT/bin/backends/orca.sh"
ORCA=$(fm_backend_orca_bin 2>/dev/null || true)
fm_live_gate opt-in FM_ORCA_CHAT_LIVE python3 git "${ORCA:-orca-ide}"
VERSION=$("$ORCA" --version) || fail 'Orca: cannot read version'
WORKSPACE=${FM_ORCA_CHAT_LIVE_WORKSPACE:-}
PROJECT=${FM_ORCA_CHAT_LIVE_PROJECT:-}
EVIDENCE=${FM_ORCA_CHAT_LIVE_EVIDENCE:-}
for value in "$WORKSPACE" "$PROJECT" "$EVIDENCE"; do
  case "$value" in /*) ;; *) fail "Orca $VERSION: supply absolute scratch workspace, project and permanent evidence paths" ;; esac
done
[ "${FM_ORCA_CHAT_LIVE_SUBSCRIPTION_ONLY:-}" = 1 ] ||
  fail "Orca $VERSION: confirm subscription-backed Codex with FM_ORCA_CHAT_LIVE_SUBSCRIPTION_ONLY=1; paid API use is not authorised"
[ "$(cat "$WORKSPACE/.fm-orca-chat-live-scratch" 2>/dev/null)" = disposable-chat-proof ] ||
  fail "Orca $VERSION: refusing workspace without the disposable-chat-proof marker"
[ ! -e "$EVIDENCE" ] && [ ! -L "$EVIDENCE" ] || fail "Orca $VERSION: evidence path must be new"
case "${ORCA_ENVIRONMENT:-local}:${ORCA_PAIRING_CODE:-}" in local:) ;; *) fail "Orca $VERSION: remote environment not supported" ;; esac
# List only the supplied scratch workspace, never the fleet/host namespace.
listing=$("$ORCA" agent list --worktree "path:$WORKSPACE" --json) || fail "Orca $VERSION: cannot inspect scratch workspace"
if ! printf '%s' "$listing" | python3 -c '
import json, sys
v = json.load(sys.stdin)
assert v.get("ok") is True
agents = v.get("result", {}).get("agents")
assert isinstance(agents, list) and not agents
'; then
  fail "Orca $VERSION: scratch workspace is not provably free of agents; nothing launched"
fi
(umask 077; mkdir "$EVIDENCE" && mkdir "$EVIDENCE/home" "$EVIDENCE/home/config") || fail "Orca $VERSION: cannot reserve proof directory"
printf 'Reply exactly FIRSTMATE_CHAT_PROOF. Do not use tools or change files.\n' > "$EVIDENCE/brief.md" || exit 1
if ! FM_ORCA_CHAT_CLI="$ORCA" bash "$ROOT/bin/fm-orca-chat-prototype.sh" \
  --home "$EVIDENCE/home" --workspace "$WORKSPACE" --project "$PROJECT" \
  --kind scout --id chat-live-proof --agent codex --brief "$EVIDENCE/brief.md" \
  --record "$EVIDENCE/launch" > "$EVIDENCE/result.json"; then
  fail "Orca $VERSION: native Chat launch unproved; preserve $EVIDENCE and do not retry as a fresh launch"
fi
SESSION=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["orca_session_id"])' "$EVIDENCE/launch/metadata.json") || exit 1
"$ORCA" agent show "$SESSION" --json > "$EVIDENCE/show.json" || fail "Orca $VERSION: exact chat cannot be read"
if ! python3 - "$EVIDENCE/show.json" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    data = json.load(stream)
assert data.get('ok') is True and data.get('result', {}).get('kind') == 'chat'
PY
then
  fail "Orca $VERSION: agent show did not independently confirm Chat identity"
fi
"$ORCA" agent read "$SESSION" --json > "$EVIDENCE/read.json" || fail "Orca $VERSION: exact chat transcript cannot be read"
printf 'ok - Orca %s: native Chat identity confirmed; inspect %s; no vision or continuity verdict\n' "$VERSION" "$EVIDENCE"
