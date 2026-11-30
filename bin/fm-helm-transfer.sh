#!/usr/bin/env bash
# Receipt-bound coordinator admission and helm transfer.
# Usage and journal contract: python3 bin/fm_helm.py --help.
# FM_HOME is mandatory; this command never falls back to the code root.
set -eu
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$SCRIPT_DIR/fm_helm.py" "$@"
