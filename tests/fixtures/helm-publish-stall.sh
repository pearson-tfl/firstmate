#!/usr/bin/env bash
# OS utility acknowledgement boundary. Read the genuinely published receipt
# claim's final line, or complete the native SID rename, then hold the caller.
# The product's Python/state/receipt implementation is never replaced.
set -eu
tool=${0##*/}
case "$tool" in
  cat) /bin/cat "$@" ;;
  mv) /bin/mv "$@" ;;
  *) exit 40 ;;
esac
last=
for word in "$@"; do last=$word; done
hold=
if [ "$tool" = cat ] && [ "${HELM_FIXTURE_STALL_FILE:-}" = receipt ] &&
   [ -n "${FM_HELM_RUN_TOKEN:-}" ] && [ "$last" = "$FM_HOME/state/.lock" ]; then
  hold=receipt
elif [ "$tool" = mv ] && [ "${HELM_FIXTURE_STALL_FILE:-}" = session ] &&
     [ "$last" = "$FM_HOME/state/.lock-session" ]; then
  hold=session
fi
if [ -n "$hold" ]; then
  printf '%s\n' "$$" > "$HELM_FIXTURE_ROOT/published-$hold"
  while :; do sleep 0.1; done
fi
