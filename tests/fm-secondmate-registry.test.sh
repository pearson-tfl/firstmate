#!/usr/bin/env bash
# Behavior tests for bin/fm-secondmate-registry-lib.sh: optional bot and parent
# fields on a parser-compatible secondmates.md line.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$ROOT/bin/fm-secondmate-registry-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-secondmate-registry)

test_registry_parses_legacy_lines_without_bot_or_parent() {
  local line
  line='- ahr - Run AHR. (home: /homes/ahr; scope: AHR work; projects: Agent-Harness-Reconfig; added 2026-10-29)'
  secondmate_registry_parse_line "$line" \
    || fail "legacy local line did not parse"
  [ "$SECONDMATE_REGISTRY_ID" = ahr ] || fail "legacy local id was $SECONDMATE_REGISTRY_ID"
  [ -z "$SECONDMATE_REGISTRY_BOT" ] || fail "legacy local line invented bot=$SECONDMATE_REGISTRY_BOT"
  [ -z "$SECONDMATE_REGISTRY_PARENT" ] || fail "legacy local line invented parent=$SECONDMATE_REGISTRY_PARENT"

  line='- ahrdell - Dell overflow. (host: dell; root: /Users/johnp/Code/firstmate-remote; home: /Users/johnp/firstmate-homes/ahrdell; scope: Dell AHR lanes; projects: Agent-Harness-Reconfig; added 2026-11-03)'
  secondmate_registry_parse_line "$line" \
    || fail "legacy remote line did not parse"
  [ "$SECONDMATE_REGISTRY_REMOTE" = 1 ] || fail "legacy remote line was not remote"
  [ -z "$SECONDMATE_REGISTRY_BOT" ] || fail "legacy remote line invented bot=$SECONDMATE_REGISTRY_BOT"
  [ -z "$SECONDMATE_REGISTRY_PARENT" ] || fail "legacy remote line invented parent=$SECONDMATE_REGISTRY_PARENT"
  pass "registry: legacy lines still parse with empty bot and parent"
}

test_registry_reads_bot_and_parent_through_the_field_helper() {
  local reg bot parent host rc
  reg="$TMP_ROOT/secondmates.md"
  mkdir -p "$TMP_ROOT"
  cat > "$reg" <<'EOF'
- signal-pm - Run Signal. (home: /homes/signal; scope: Signal work; projects: BB-Signal-Prototype; added 2026-11-11; bot: vc-virtuoso)
- signalhetzner - Hetzner overflow. (host: hetzner-ax102; root: /Users/johnp/Code/firstmate-remote; home: /Users/johnp/firstmate-homes/signalhetzner; scope: Hetzner Signal lanes; projects: BB-Signal-Prototype; added 2026-11-30; bot: vc-virtuoso; parent: signal-pm)
EOF
  bot=$(secondmate_registry_field "$reg" signal-pm bot); rc=$?
  [ "$rc" -eq 0 ] || fail "Mac bot field lookup failed"
  assert_equals vc-virtuoso "$bot" "Mac row did not expose bot through secondmate_registry_field"
  parent=$(secondmate_registry_field "$reg" signal-pm parent); rc=$?
  [ "$rc" -eq 0 ] || fail "Mac parent field lookup failed"
  assert_equals '' "$parent" "Mac row invented a parent"
  bot=$(secondmate_registry_field "$reg" signalhetzner bot); rc=$?
  [ "$rc" -eq 0 ] || fail "overflow bot field lookup failed"
  assert_equals vc-virtuoso "$bot" "overflow row did not expose bot through secondmate_registry_field"
  parent=$(secondmate_registry_field "$reg" signalhetzner parent); rc=$?
  [ "$rc" -eq 0 ] || fail "overflow parent field lookup failed"
  assert_equals signal-pm "$parent" "overflow row did not expose parent through secondmate_registry_field"
  host=$(secondmate_registry_field "$reg" signalhetzner host); rc=$?
  [ "$rc" -eq 0 ] || fail "overflow host field lookup failed"
  assert_equals hetzner-ax102 "$host" "overflow row lost host when bot and parent were present"
  pass "registry: bot and parent fields are readable on Mac and overflow rows"
}

test_registry_parses_legacy_lines_without_bot_or_parent
test_registry_reads_bot_and_parent_through_the_field_helper
