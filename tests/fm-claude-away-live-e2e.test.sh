#!/usr/bin/env bash
# Opt-in real Orca/Claude bot guard; never provisions or resets a bot/account.
# Required: FM_CLAUDE_AWAY_LIVE_E2E=1, FM_HOME naming a .fm-lab-home,
# FM_CLAUDE_AWAY_LIVE_BOT and FM_CLAUDE_AWAY_LIVE_CHAT naming its already
# authorized Claude Home Chat, with hooks installed for the code under test.
# The bot must be attended and idle. This guard enters away, submits one inbox
# note WITHOUT a chat doorbell, verifies automatic reply/ack and retained away
# posture, then asks for a clean return. It refuses any non-lab or foreign pin.
# FM_CLAUDE_AWAY_LIVE_ARTIFACTS selects an existing evidence directory; all
# inputs and outputs are retained there (otherwise in a fresh temporary dir).
set -u
# lib.sh clears runtime endpoint markers for portable fixtures; retain only
# this guard's actual sender identity for its two authorized mail requests.
SENDER=${FM_CLAUDE_AWAY_LIVE_FROM:-${ORCA_TERMINAL_HANDLE:-}}
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_live_gate opt-in FM_CLAUDE_AWAY_LIVE_E2E claude orca
# shellcheck source=tests/supervision-host-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/supervision-host-helpers.sh"

HOME_DIR=${FM_HOME:-}
BOT=${FM_CLAUDE_AWAY_LIVE_BOT:-}
CHAT=${FM_CLAUDE_AWAY_LIVE_CHAT:-}
[ -n "$HOME_DIR" ] && [ -f "$HOME_DIR/.fm-lab-home" ] || fail 'explicit .fm-lab-home required'
case "$BOT" in ''|*[!a-zA-Z0-9_-]*) fail 'explicit safe bot name required' ;; esac
[ -n "$CHAT" ] || fail 'explicit authorized chat id required'
[ -n "$SENDER" ] || fail 'own sender handle required (FM_CLAUDE_AWAY_LIVE_FROM)'
[ "$(cat "$HOME/.orca/bots/$BOT/firstmate-pin" 2>/dev/null)" = "$HOME_DIR" ] || fail 'bot pin does not match lab home'
[ "$(cat "$HOME_DIR/config/helm" 2>/dev/null)" = claude ] || fail 'lab helm is not Claude'
[ ! -e "$HOME_DIR/state/.afk" ] && [ ! -e "$HOME_DIR/state/.afk-contract" ] || fail 'lab is already away; refusing to replace its posture'
ARTIFACTS=${FM_CLAUDE_AWAY_LIVE_ARTIFACTS:-}
if [ -n "$ARTIFACTS" ]; then
  [ -d "$ARTIFACTS" ] || fail 'evidence directory does not exist'
else
  ARTIFACTS=$(mktemp -d "${TMPDIR:-/tmp}/fm-claude-away-live.XXXXXX") || exit 1
fi
orca agent show "$CHAT" --json > "$ARTIFACTS/chat-before.json" || fail 'cannot inspect authorized chat'
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); p=d.get("result",{}).get("places",[]); assert d.get("ok") and p and all(x.get("agent")=="claude" for x in p)' "$ARTIFACTS/chat-before.json" || fail 'chat is not a real Claude session'
VERSION=$(claude --version) || fail 'cannot identify Claude version'
REQUEST="claude-away-live-$(date +%s)-$$"
printf '%s\n' \
  "Authorized real Claude scratch guard. Use only FM_HOME=$HOME_DIR; no live homes, account changes, delegation or daemon tools." \
  "Enter /afk through $ROOT/bin/fm-afk-launch.sh enter --words 'live Claude away guard; scratch only'. Reply then end turn so the installed async Stop hook starts supervision." \
  "On automatic Stop feedback, open its operational record with $ROOT/bin/fm-operational-input.sh open, then reply to and acknowledge only the captain note with request_id $REQUEST using $ROOT/bin/fm-inbox.sh. Preserve away posture; leave all other notes alone. Feedback is not the captain returning." \
  > "$ARTIFACTS/enter.txt"
orca orchestration send --from "$SENDER" --to "bot:$BOT" --chat "$CHAT" --type question --subject "$REQUEST-enter" \
  --body-file "$ARTIFACTS/enter.txt" --json > "$ARTIFACTS/enter-send.json" || fail 'entry request failed'
entered() {
  [ -f "$HOME_DIR/state/.afk" ] && [ -f "$HOME_DIR/state/.afk-contract" ] \
    && [ -e "$HOME_DIR/state/.claude-away-hook-loaded" ]
}
wait_until_deadline 60 entered || fail "lab hook did not enter away; evidence: $ARTIFACTS"
printf 'ok - real Claude bot entered away with its owned async hook\n'
FM_HOME="$HOME_DIR" bash "$ROOT/bin/fm-inbox.sh" note --request-id "$REQUEST" --json \
  "Live away guard $REQUEST: publish a receipt and acknowledge only this note, retaining away posture. No live homes or account changes." \
  > "$ARTIFACTS/note.json" || fail 'could not queue scratch note'
received() {
  FM_HOME="$HOME_DIR" bash "$ROOT/bin/fm-inbox.sh" receipts --all-handled --all-replies \
    > "$ARTIFACTS/receipts.json" || return 1
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert any(n.get("request_id")==sys.argv[2] and n.get("acknowledged") and n.get("reply") for n in d["handled"])' \
    "$ARTIFACTS/receipts.json" "$REQUEST" 2>/dev/null
}
# This transport wait includes the daemon's intentional default 90s batching;
# it is not a 60s hook-process hand-back wait.
wait_until_deadline 180 received || fail "automatic note reply/ack missing; evidence: $ARTIFACTS"
[ -f "$HOME_DIR/state/.afk" ] && [ -f "$HOME_DIR/state/.afk-contract" ] || fail 'automatic feedback exited away'
printf 'ok - real Claude bot automatically replied and acknowledged without a chat doorbell\n'
resumed() {
  local pid
  pid=$(cat "$HOME_DIR/state/.supervise-daemon.pid" 2>/dev/null) || return 1
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  [ -e "$HOME_DIR/state/.claude-away-hook-loaded" ] && kill -0 "$pid" 2>/dev/null
}
# A receipt is published during handling; wait for that turn's Stop to own
# the next daemon before measuring return health.
wait_until_deadline 60 resumed || fail "away supervision did not resume after handling; evidence: $ARTIFACTS"
printf 'ok - real Claude bot resumed its owned daemon after hand-back\n'
printf '%s\n' "Genuine scratch guard return: run $ROOT/bin/fm-afk-return.sh and only its printed acknowledgement. Use only $HOME_DIR; leave other notes untouched, do not re-enter or launch anything. Report any unexpected-stop feedback." > "$ARTIFACTS/return.txt"
orca orchestration send --from "$SENDER" --to "bot:$BOT" --chat "$CHAT" --type question --subject "$REQUEST-return" \
  --body-file "$ARTIFACTS/return.txt" --json > "$ARTIFACTS/return-send.json" || fail 'return request failed'
returned() {
  [ ! -e "$HOME_DIR/state/.afk" ] && [ ! -e "$HOME_DIR/state/.afk-contract" ] \
    && [ ! -e "$HOME_DIR/state/.claude-away-hook.lock" ] && [ ! -e "$HOME_DIR/state/.supervise-daemon.pid" ]
}
wait_until_deadline 60 returned || fail "scratch return did not clean up; evidence: $ARTIFACTS"
orca agent read "$CHAT" --json > "$ARTIFACTS/chat-after.json" || fail 'cannot capture completed chat'
printf 'ok - real Claude bot returned with no away record or owned daemon\n'
printf 'evidence: claude=%s artifacts=%s\n' "$VERSION" "$ARTIFACTS"
