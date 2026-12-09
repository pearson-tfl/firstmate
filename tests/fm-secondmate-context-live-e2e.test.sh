#!/usr/bin/env bash
# Credentialed native-Claude guard for the context observation's vendor fields.
# Runs isolated print sessions with no tools, hooks or MCP servers. Never drives
# a fleet endpoint. FM_SECONDMATE_CONTEXT_LIVE=1 opts in; optional
# FM_SECONDMATE_CONTEXT_EVIDENCE_DIR retains the native output and snapshot.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_live_gate opt-in FM_SECONDMATE_CONTEXT_LIVE claude python3 jq

LAB=${FM_SECONDMATE_CONTEXT_EVIDENCE_DIR:-$(fm_test_tmproot fm-secondmate-context-live)}
mkdir -p "$LAB/project" "$LAB/fleet/state" "$LAB/fleet/config" "$LAB/mate/state"
VERSION=$(claude --version) || fail "Claude version unavailable"
ACCOUNT_ROOT=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
SESSION=$(python3 -c 'import uuid; print(uuid.uuid4())') || fail "session id unavailable"

native_turn() {
  ( cd "$LAB/project" && claude -p --setting-sources '' \
    --settings '{"disableAllHooks":true}' --strict-mcp-config \
    --mcp-config '{"mcpServers":{}}' --disable-slash-commands --tools '' \
    --effort low --output-format json "$@" )
}

native_turn --session-id "$SESSION" 'Reply exactly CONTEXT_SOURCE_OK.' > "$LAB/first.json" \
  || fail "Claude $VERSION: native context-source turn failed"
jq -e --arg sid "$SESSION" '.session_id == $sid and .is_error == false' "$LAB/first.json" >/dev/null \
  || fail "Claude $VERSION: native session identity drifted"
printf '%s\n' "$SESSION" > "$LAB/mate/state/.lock-session"
fm_write_meta "$LAB/fleet/state/mate.meta" "kind=secondmate" "harness=claude" \
  "home=$LAB/mate" "account_root=$ACCOUNT_ROOT"

check_native_usage() {
  local result=$1 expected
  expected=$(jq '.usage.input_tokens + (.usage.cache_read_input_tokens // 0) + (.usage.cache_creation_input_tokens // 0)' "$result") \
    || fail "Claude $VERSION: no native usage"
  FM_HOME="$LAB/fleet" bash "$ROOT/bin/fm-fleet-snapshot.sh" --json > "$LAB/snapshot.json" \
    || fail "Claude $VERSION: snapshot failed"
  jq -e --argjson expected "$expected" --arg sid "$SESSION" '
    .tasks[0].context | .source == "claude-transcript" and .session_id == $sid
      and .tokens == $expected and .tokens > 0 and .status != "unknown"
  ' "$LAB/snapshot.json" >/dev/null \
    || fail "Claude $VERSION: transcript usage/session fields drifted; evidence $LAB"
}
check_native_usage "$LAB/first.json"

# Exercise the real vendor's compact boundary rather than constructing one.
native_turn --resume "$SESSION" /compact > "$LAB/compact.json" \
  || fail "Claude $VERSION: native compaction failed; evidence $LAB"
native_turn --resume "$SESSION" 'Reply exactly AFTER_COMPACT_OK.' > "$LAB/after.json" \
  || fail "Claude $VERSION: post-compact native turn failed"
check_native_usage "$LAB/after.json"
# Confirm the guard really exercised a reset, not merely an ordinary resume.
python3 - "$ACCOUNT_ROOT" "$SESSION" <<'PY' || fail "Claude $VERSION: no real compact boundary"
import json
from pathlib import Path
import sys
files = list((Path(sys.argv[1]) / 'projects').glob('*/' + sys.argv[2] + '.jsonl'))
assert len(files) == 1
assert any(json.loads(line).get('subtype') == 'compact_boundary' for line in files[0].read_text().splitlines())
PY
printf '1\n' > "$LAB/fleet/config/secondmate-context-limit"
FM_HOME="$LAB/fleet" bash "$ROOT/bin/fm-fleet-view.sh" > "$LAB/view.txt" \
  || fail "Claude $VERSION: native fleet view failed"
assert_contains "$(<"$LAB/view.txt")" 'CONTEXT OVER LIMIT:' "Claude $VERSION: native seat must render flagged"
pass "Claude $VERSION: native transcript usage and real compact boundary reach fleet review; evidence $LAB"
