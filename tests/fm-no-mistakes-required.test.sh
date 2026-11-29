#!/usr/bin/env bash
# Regression test: this fork runs no "PR must be raised via no-mistakes" gate.
# A direct-PR task's pull request could never pass that check, so it sat red
# until the captain typed a waiver; the captain agreed on 2026-11-24 to drop it.
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

hits=$(grep -rl 'require-no-mistakes' "$ROOT/.github" 2>/dev/null)
[ -z "$hits" ] || fail "a workflow still runs the no-mistakes gate: $hits"
[ ! -e "$ROOT/.github/workflows/no-mistakes-required.yml" ] || fail "no-mistakes-required.yml is back"
pass "no workflow runs the no-mistakes gate"
