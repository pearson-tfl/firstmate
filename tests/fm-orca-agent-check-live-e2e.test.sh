#!/usr/bin/env bash
# Token-free native process-identity guard. Starts no conversation and never
# uses an Orca endpoint: each installed restore harness waits in its own
# disposable onboarding TTY/profile. This checks kernel identity, not recovery
# of a production conversation (the task owner proves that through resume).
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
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
  tmux -L "$socket" kill-session -t "$harness" || fail "stop $harness fixture"
done
[ "$checked" -gt 0 ] || fail 'no installed restore harness was checked'
