#!/usr/bin/env bash
# Synthetic CLI seam for portable admission tests ONLY. Neither its declared
# version nor its hook variables count as vendor evidence. Live guards use the
# installed native Claude binary and Orca SDK, not this fixture.
if [ "${1:-}" = --version ]; then
  printf '2.1.333 (Claude Code)\n'
  exit 0
fi
if [ "${1:-}" = -c ]; then
  exec -a "$0" /bin/bash "$@"
fi
here=$(cd "$(dirname "$0")" && pwd)
interp="$here/.helm-interp"
if [ ! -x "$interp" ]; then
  src=$(python3 -c 'import sys; print(sys.executable)')
  cp "$src" "$interp"
  chmod 755 "$interp"
fi
src=$0
if [ -L "$src" ]; then
  link=$(readlink "$src")
  case "$link" in
    /*) src=$link ;;
    *) src=$(dirname "$0")/$link ;;
  esac
fi
site=$(cd "$(dirname "$src")" && pwd)/helm-pysite
export PYTHONPATH="$site${PYTHONPATH:+:$PYTHONPATH}"
# Keep kernel argv as the original Claude invocation so reverse can resume it.
exec -a "$0" "$interp" "$@"
