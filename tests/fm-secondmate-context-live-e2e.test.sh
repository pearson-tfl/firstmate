#!/usr/bin/env bash
# Token-free, read-only guard against an existing real Claude transcript.
# FM_SECONDMATE_CONTEXT_TRANSCRIPT names an operator-authorized current .jsonl.
# Compares the public reader against context-notify.sh's independent jq window
# calculation on that same file; never runs the hook, launches Claude, copies
# transcript content, or writes into its account root. Optional
# FM_SECONDMATE_CONTEXT_EVIDENCE_DIR retains counts and version evidence only.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_live_gate default-on FM_SECONDMATE_CONTEXT_LIVE claude python3 jq

TRANSCRIPT=${FM_SECONDMATE_CONTEXT_TRANSCRIPT:-}
if [ -z "$TRANSCRIPT" ]; then
  case "${FM_SECONDMATE_CONTEXT_LIVE:-${FM_LIVE:-}}" in
    1) fail "Claude transcript guard requested without FM_SECONDMATE_CONTEXT_TRANSCRIPT" ;;
    *) printf 'skip: live: no authorized current Claude transcript supplied (FM_SECONDMATE_CONTEXT_TRANSCRIPT)\n'; exit 0 ;;
  esac
fi
[ -f "$TRANSCRIPT" ] || fail "Claude transcript unavailable: $TRANSCRIPT"
LAB=${FM_SECONDMATE_CONTEXT_EVIDENCE_DIR:-$(fm_test_tmproot fm-secondmate-context-live)}
mkdir -p "$LAB"
VERSION=$(claude --version) || fail "Claude version unavailable"
SESSION=$(basename "$TRANSCRIPT" .jsonl)
ACCOUNT_ROOT=$(dirname "$(dirname "$(dirname "$TRANSCRIPT")")")

fingerprint() {
  python3 - "$TRANSCRIPT" <<'PY'
import os
import sys
s = os.stat(sys.argv[1])
print(s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns)
PY
}

# An active seat may append between the two reads. Retry only a changed sample,
# never a stable disagreement, and bound retries so a busy seat cannot hang CI.
tries=0
while [ "$tries" -lt 3 ]; do
  tries=$((tries + 1))
  before=$(fingerprint) || fail "Claude $VERSION: source disappeared"
  python3 "$ROOT/bin/fm-secondmate-context.py" --harness claude \
    --session-id "$SESSION" --account-root "$ACCOUNT_ROOT" \
    --limit-file "$LAB/absent-limit" > "$LAB/observation.json" \
    || fail "Claude $VERSION: reader failed"
  # Read-only calculation from AHR ops/hooks/context-notify.sh; invoking that
  # hook itself would write notice markers and could start a rotation.
  boundary=$(grep -n '"subtype":[[:space:]]*"compact_boundary"' "$TRANSCRIPT" | tail -1 | cut -d: -f1)
  if [ -n "$boundary" ]; then
    window=$(tail -n "+$((boundary + 1))" "$TRANSCRIPT" | tail -n 200)
  else
    window=$(tail -n 200 "$TRANSCRIPT")
  fi
  expected=$(printf '%s' "$window" | jq -rs '
    [ .[] | objects | .message?.usage? | select(. != null)
      | ((.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0)) ]
    | max // 0') || fail "Claude $VERSION: native transcript malformed"
  after=$(fingerprint) || fail "Claude $VERSION: source disappeared"
  [ "$before" = "$after" ] || continue
  jq -e --argjson expected "$expected" --arg sid "$SESSION" '
    .source == "claude-transcript" and .session_id == $sid and .tokens == $expected
      and .tokens > 0 and .status != "unknown"
  ' "$LAB/observation.json" >/dev/null \
    || fail "Claude $VERSION: source fields drifted from context-notify calculation; evidence $LAB"
  printf 'version=%s\nreference_tokens=%s\nsource=%s\nfingerprint=%s\n' \
    "$VERSION" "$expected" "$TRANSCRIPT" "$after" > "$LAB/source-proof.txt"
  pass "Claude $VERSION: read-only native source equals context-notify window ($expected tokens); evidence $LAB"
  exit 0
done
fail "Claude $VERSION: transcript changed throughout all three observation attempts"
