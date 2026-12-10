#!/usr/bin/env bash
# Token-free native process-identity guard. Starts no conversation and never
# uses an Orca endpoint: each installed restore harness waits in its own
# disposable onboarding TTY/profile. This checks kernel identity, not recovery
# of a production conversation (the task owner proves that through resume).
#
# Optional Claude editor guard on a caller-owned disposable idle worker:
# FM_ORCA_CLAUDE_DRAFT_LIVE_E2E=1 FM_ORCA_CLAUDE_DRAFT_META=<meta-file> \
#   FM_ORCA_CLAUDE_DRAFT_EXPECTED=<exact-draft-file> bash <this-script>
# The worker must already hold that draft and have Firstmate's editor bridge.
# This branch verifies its exact native handle/session, reads the draft through
# Ctrl-G without Enter, and leaves it unchanged. It starts/stops no agents and
# never changes a login; other harnesses have no Claude editor bridge to check.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
if [ -n "${FM_ORCA_CLAUDE_DRAFT_LIVE_E2E:-}${FM_ORCA_CLAUDE_DRAFT_META:-}" ]; then
  # shellcheck source=bin/fm-backend.sh
  . "$ROOT/bin/fm-backend.sh"
  fm_backend_source orca || fail 'cannot load Orca adapter'
  orca_bin=$(fm_backend_orca_bin) || fail 'Orca CLI absent'
  fm_live_gate opt-in FM_ORCA_CLAUDE_DRAFT_LIVE_E2E "$orca_bin" claude python3 node
  version=$("$orca_bin" --version) || fail 'cannot read Orca version'
  claude_version=$(claude --version) || fail 'cannot read Claude version'
  meta=${FM_ORCA_CLAUDE_DRAFT_META:-}
  expected=${FM_ORCA_CLAUDE_DRAFT_EXPECTED:-}
  [ -f "$meta" ] && [ -s "$expected" ] || fail 'supply a disposable worker metadata file and nonempty exact draft file'
  [ "$(fm_meta_get "$meta" backend)" = orca ] && [ "$(fm_meta_get "$meta" harness)" = claude ] \
    || fail 'draft fixture must be a Claude worker on Orca'
  terminal=$(fm_meta_get "$meta" terminal)
  session=$(fm_meta_get "$meta" agent_session_id)
  account_root=$(fm_meta_get "$meta" account_root)
  worktree=$(fm_meta_get "$meta" worktree)
  bridge=$(fm_meta_get "$meta" claude_draft_dir)
  [ -n "$terminal" ] && [ -n "$session" ] && [ -n "$account_root" ] && [ -d "$bridge" ] \
    || fail 'draft fixture lacks native identity or editor bridge'
  identity=$(python3 "$ROOT/bin/fm-orca-agent-check.py" "$terminal" claude "$session") \
    || fail "Orca $version / $claude_version: exact-handle identity failed"
  [ "$identity" = alive ] || fail "Orca $version / $claude_version: exact-handle identity is $identity"
  python3 "$ROOT/bin/fm-claude-session.py" "$account_root" "$session" "$worktree" idle >/dev/null \
    || fail "Orca $version / $claude_version: native session not idle"
  verdict=$(FM_COMPOSER_HARNESS=claude fm_backend_orca_composer_state "$terminal")
  [ "$verdict" = pending ] || fail "Orca $version / $claude_version: held draft classified $verdict"
  nonce=$(python3 "$ROOT/bin/fm-claude-draft.py" prepare "$bridge" read "$expected") \
    || fail 'cannot prepare byte-exact editor read'
  fm_backend_orca_send_key "$terminal" C-g || fail "Orca $version / $claude_version: Ctrl-G delivery failed"
  python3 "$ROOT/bin/fm-claude-draft.py" wait "$bridge" "$nonce" \
    || fail "Orca $version / $claude_version: byte-exact editor read failed"
  pass "Orca $version / $claude_version: native held draft is pending; raw Ctrl-G reads every byte unchanged, without Enter"
  exit 0
fi
# At least one restore harness is a prerequisite, not a successful empty run.
# fm_live_gate capability-skips by default and fails when explicitly requested.
restore_harness=claude
command -v claude >/dev/null 2>&1 || restore_harness=codex
fm_live_gate default-on FM_ORCA_AGENT_CHECK_LIVE_E2E tmux python3 "$restore_harness"
T=$(fm_test_tmproot fm-orca-agent-check-live)
mkdir -p "$T"
socket="fm-orca-check-$$-$RANDOM"
cleanup() { tmux -L "$socket" kill-server >/dev/null 2>&1 || true; fm_test_cleanup; }
trap cleanup EXIT
checked=0
for harness in claude codex; do
  executable=$(command -v "$harness") || { printf 'skip: %s absent\n' "$harness"; continue; }
  version=$("$executable" --version 2>&1) || fail "cannot read $harness version"
  mkdir -p "$T/$harness/home" "$T/$harness/profile"
  printf -v launch 'exec env -i HOME=%q PATH=%q TERM=xterm-256color DISABLE_AUTOUPDATER=1 CLAUDE_CONFIG_DIR=%q CODEX_HOME=%q ORCA_TERMINAL_HANDLE=%q %q' \
    "$T/$harness/home" "$PATH" "$T/$harness/profile" "$T/$harness/profile" "term-$harness-$$" "$executable"
  tmux -L "$socket" new-session -d -s "$harness" -c "$T/$harness" "$launch" || fail "start $harness $version"
  out=
  for _ in $(seq 1 100); do
    out=$(python3 "$ROOT/bin/fm-orca-agent-check.py" "term-$harness-$$" "$harness") || true
    [ "$out" != alive ] || break
    sleep 0.1
  done
  [ "$out" = alive ] || fail "$harness $version kernel check returned $out"
  checked=$((checked + 1))
  printf 'ok - %s %s exact-handle process identity is live (no prompt submitted)\n' "$harness" "$version"
  # The backend-move census: this launch names no session, so it blocks a
  # census for its own working folder and is ignored for another one.
  sid=$(python3 -c 'import uuid; print(uuid.uuid4())')
  python3 "$ROOT/bin/fm-orca-agent-check.py" session-census "$harness" "$sid" "$T/$harness" >/dev/null 2>&1
  expect_code 2 $? "$harness $version census must refuse an unnamed session in its seat home"
  out=$(python3 "$ROOT/bin/fm-orca-agent-check.py" session-census "$harness" "$sid" "$T") \
    || fail "$harness $version census outside the seat home failed: $out"
  [ -z "$out" ] || fail "$harness $version census outside the seat home found '$out'"
  tmux -L "$socket" kill-session -t "$harness" || fail "stop $harness fixture"
  if [ "$harness" = claude ]; then
    # A launch naming the session is found on any endpoint.
    tmux -L "$socket" new-session -d -s "$harness-named" -c "$T/$harness" "$launch --session-id $sid" \
      || fail "start named $harness $version"
    for _ in $(seq 1 100); do
      out=$(python3 "$ROOT/bin/fm-orca-agent-check.py" session-census "$harness" "$sid" "$T" 2>&1) || true
      [ -z "$out" ] || break
      sleep 0.1
    done
    case "$out" in
      ''|*[!0-9]*) fail "$harness $version census did not find its named session: '$out'" ;;
    esac
    printf 'ok - %s %s session census finds a named session and refuses an unnamed one in its seat home\n' "$harness" "$version"
    # #7081: its pane provably runs another session, so a restore of a
    # different seat's session reads it elsewhere rather than unverified.
    # Startup children name no session and refuse, so poll as the alive check does.
    other=$(python3 -c 'import uuid; print(uuid.uuid4())')
    for _ in $(seq 1 100); do
      out=$(python3 "$ROOT/bin/fm-orca-agent-check.py" "term-$harness-$$" "$harness" "$other") || true
      [ "$out" != elsewhere ] || break
      sleep 0.1
    done
    [ "$out" = elsewhere ] || fail "$harness $version pane naming another session read '$out', not elsewhere"
    printf 'ok - %s %s pane naming another session id reads elsewhere\n' "$harness" "$version"
    tmux -L "$socket" kill-session -t "$harness-named" || fail "stop named $harness fixture"
  fi
done
[ "$checked" -gt 0 ] || fail 'no installed restore harness was checked'
