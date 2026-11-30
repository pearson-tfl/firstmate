#!/usr/bin/env bash
# Synthetic CLI seam for portable admission tests ONLY. Neither its declared
# version nor its hook variables count as vendor evidence. Live guards use the
# installed native Claude binary and Orca SDK, not this fixture.
if [ "${1:-}" = --version ]; then
  printf '2.1.333 (Claude Code)\n'
  exit 0
fi
exec -a "$0" /bin/bash "$@"
