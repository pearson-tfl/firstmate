#!/usr/bin/env bash
# tests/fm-control-claude-stop-live-e2e.test.sh - live guard that
# `fm-control.sh <id> exit` stops a real Claude whose interrupted turn puts its
# operational-input doorbell back into the composer (live-harness-optin family).
#
# An interrupt before Claude answers restores the cancelled prompt into its
# composer a fraction of a second later. That is vendor behavior, so this guard
# drives the REAL installed claude in a private tmux server and a disposable
# FM_HOME, with no live fleet endpoint addressed:
#   - restored: the guard interrupts the doorbell turn itself, waits for the
#     restore, and requires exit to clear the doorbell and stop the agent;
#   - race: exit runs while the doorbell turn is starting, so its own interrupt
#     causes the restore; the agent must stop, and the native transcript must
#     show the turn was cancelled before any reply (else it retries, and a run
#     that never reproduced the restore fails rather than passes).
# Both cases fail if the transcript shows `/exit` sent on the end of the
# doorbell as a chat message.
#   - tall picker: exit on a busy seat with 18 background shells must confirm
#     the background-task exit picker and stop, and the bottom 20 non-blank
#     rows of that real screen, which hold no heading, must still name it.
#
# Run with FM_CLAUDE_CONTROL_LIVE=1; it submits prompts, so it spends model
# tokens. FM_CLAUDE_CONTROL_LIVE_ROOT keeps evidence at a chosen directory,
# which must sit outside any project whose CLAUDE.md claude would load.
# Refresh docs/verification/runtime-backends.md ("Claude interrupted-prompt
# restore" and "Claude background-task exit picker") from its output after any
# Claude Code upgrade.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate opt-in FM_CLAUDE_CONTROL_LIVE tmux claude git jq

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REAL_TMUX=$(command -v tmux)
CLAUDE_BIN=$(command -v claude)
VERSION=$("$CLAUDE_BIN" --version 2>/dev/null | head -1)
SOCKET="fm-cstop-live-$$"
LAB=${FM_CLAUDE_CONTROL_LIVE_ROOT:-$(mktemp -d "${TMPDIR:-/tmp}/fm-cstop-live.XXXXXX")}
mkdir -p "$LAB/shim" "$LAB/home/state" "$LAB/home/config" "$LAB/home/data" "$LAB/wt"
LAB=$(cd "$LAB" && pwd -P)
WT="$LAB/wt"
ID=cstop

cleanup() { "$REAL_TMUX" -L "$SOCKET" kill-server >/dev/null 2>&1 || true; }
trap cleanup EXIT
fail() { printf 'not ok - claude %s: %s (evidence: %s)\n' "$VERSION" "$1" "$LAB" >&2; exit 1; }
pass() { printf 'ok - claude %s: %s\n' "$VERSION" "$1"; }

cat > "$LAB/shim/tmux" <<SH
#!/bin/sh
exec "$REAL_TMUX" -L "$SOCKET" "\$@"
SH
chmod +x "$LAB/shim/tmux"
export PATH="$LAB/shim:$PATH"
unset FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_ROOT_OVERRIDE
export FM_HOME="$LAB/home"
printf 'tmux\n' > "$FM_HOME/config/backend"
printf 'manual\n' > "$FM_HOME/config/backlog-backend"
git -C "$WT" init -q || fail 'cannot initialize the worktree'
cat > "$FM_HOME/state/$ID.meta" <<EOF
window=lab:fm-$ID
endpoint_task_id=$ID
worktree=$WT
project=$WT
harness=claude
kind=ship
mode=no-mistakes
yolo=off
EOF
# shellcheck source=bin/fm-backend.sh
. "$ROOT/bin/fm-backend.sh"
fm_backend_source tmux || fail 'cannot load the tmux adapter'
t() { "$REAL_TMUX" -L "$SOCKET" "$@"; }
t new-session -d -s lab -n control -x 160 -y 45 /bin/sh || fail 'cannot create the private server'

wait_for() {  # <pane-text> <tries>
  local i=0
  while [ "$i" -lt "$2" ]; do
    t capture-pane -p -t "lab:fm-$ID" 2>/dev/null | grep -qF "$1" && return 0
    sleep 1
    i=$((i + 1))
  done
  return 1
}

# A guard run from inside a Claude session must not hand its session markers to
# the child, which would then run as a nested session.
launch() {
  t kill-window -t "lab:fm-$ID" >/dev/null 2>&1 || true
  t new-window -d -t lab: -n "fm-$ID" -c "$WT" /bin/sh || fail 'cannot create the endpoint'
  printf -v cmd '%q ' env -u TMUX -u CLAUDECODE -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_SESSION_ID \
    -u CLAUDE_CODE_SESSION_ATTENDED -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN \
    -u CLAUDE_PID -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE_EXECPATH -u AI_AGENT \
    "$CLAUDE_BIN" --dangerously-skip-permissions
  t send-keys -t "lab:fm-$ID" -l "$cmd" || fail 'cannot launch claude'
  t send-keys -t "lab:fm-$ID" Enter || fail 'cannot launch claude'
  # A fresh directory raises the folder-trust dialog; its second option trusts.
  if wait_for 'trust this folder' 20; then
    t send-keys -t "lab:fm-$ID" Down
    sleep 0.3
    t send-keys -t "lab:fm-$ID" Enter
  fi
  local i=0
  until [ "$(fm_backend_composer_state tmux "lab:fm-$ID")" = empty ]; do
    i=$((i + 1))
    [ "$i" -lt 30 ] || fail "no empty composer appeared; see $(t capture-pane -p -t "lab:fm-$ID" > "$LAB/launch-screen.txt"; printf '%s' "$LAB/launch-screen.txt")"
    sleep 1
  done
  [ "$(fm_backend_agent_state tmux "lab:fm-$ID")" = alive ] || fail 'the launched claude is not attributed alive'
}

send_doorbell() {
  DOORBELL=$(printf 'Write a 600-word essay about lighthouses. Use no tools.\n' \
    | bash "$ROOT/bin/fm-operational-input.sh" record launch-brief) || fail 'cannot write the operational record'
  [ "$(fm_backend_send_text_submit tmux "lab:fm-$ID" "$DOORBELL" 2 0.4 0.3)" != send-failed ] \
    || fail 'cannot type the doorbell'
}

transcript() {  # newest native transcript for the worktree
  local dir
  dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$(printf '%s' "$WT" | sed 's/[^A-Za-z0-9]/-/g')"
  find "$dir" -maxdepth 1 -name '*.jsonl' -exec ls -t {} + 2>/dev/null | head -1
}

# Prints `restored` when the last doorbell turn got no reply at all, `answered`
# otherwise; fails when any user message carries /exit on the doorbell's end.
turn_shape() {
  local file
  file=$(transcript)
  [ -n "$file" ] || fail 'no native transcript was found for the worktree'
  cp "$file" "$LAB/transcript-$1.jsonl"
  jq -rs '
    [ .[] | select(.type == "user" or .type == "assistant")
      | { t: .type, s: (.message.content | if type == "string" then . else (map(.text // "") | join("")) end) } ] as $m
    | if any($m[]; .t == "user" and (.s | test("operational input\\.\\s*/exit"))) then "concatenated"
      else ([ range(0; $m | length) | select($m[.].t == "user" and ($m[.].s | startswith(": Firstmate operational input waiting"))) ] | last) as $i
        | if $i == null then "none"
          elif any($m[$i + 1:][]; .t == "assistant") then "answered" else "restored" end
      end' "$file"
}

run_exit() {  # <case>
  local rc
  bash "$ROOT/bin/fm-control.sh" "$ID" exit > "$LAB/exit-$1.log" 2>&1
  rc=$?
  [ "$rc" -eq 0 ] || fail "$1: exit returned $rc: $(cat "$LAB/exit-$1.log")"
  grep -q stopped "$LAB/exit-$1.log" || fail "$1: exit did not report stopped: $(cat "$LAB/exit-$1.log")"
  [ "$(fm_backend_agent_state tmux "lab:fm-$ID")" = dead ] || fail "$1: the agent is still running after exit"
}

# Restored: interrupt before the reply, then prove the composer holds the doorbell.
launch
send_doorbell
sleep 1
t send-keys -t "lab:fm-$ID" Escape
sleep 1.5
[ "$(fm_backend_composer_state tmux "lab:fm-$ID")" = pending ] \
  || fail "restored: the interrupted doorbell did not come back into the composer; see $(t capture-pane -p -t "lab:fm-$ID" > "$LAB/restored-screen.txt"; printf '%s' "$LAB/restored-screen.txt")"
run_exit restored
shape=$(turn_shape restored)
[ "$shape" = restored ] || fail "restored: transcript shape is $shape"
pass 'exit clears a restored operational-input doorbell and stops the agent'

# Race: exit's own interrupt causes the restore. fm-spawn arms the busy record
# as it types a launch or resume doorbell, so exit sees a running turn and
# interrupts it, as it did on the incident's mismatched replacement.
attempt=0
while :; do
  attempt=$((attempt + 1))
  launch
  bash "$ROOT/bin/fm-busy-event.sh" arm "$FM_HOME/state" "$ID" >/dev/null || fail 'cannot arm the busy record'
  send_doorbell
  run_exit "race-$attempt"
  shape=$(turn_shape "race-$attempt")
  case "$shape" in
    restored) break ;;
    answered) [ "$attempt" -lt 3 ] || fail "race: the turn answered before exit's interrupt on all $attempt attempts, so the restore was never exercised" ;;
    *) fail "race: transcript shape is $shape" ;;
  esac
done
pass "exit's own interrupt restores the doorbell, and exit still stops the agent (attempt $attempt)"

# Tall picker: a busy seat with 18 background shells. exit's /exit opens the
# background-task picker with one row per shell; on a tall pane Claude lists
# them all, so a bounded composer read (Orca and the other cursorless backends
# keep the bottom FM_COMPOSER_CAPTURE_LINES non-blank rows) starts below its
# heading. exit must confirm the picker and stop, and that bounded window of
# the real screen must still name it.
launch
t resize-window -t "lab:fm-$ID" -y 60 >/dev/null 2>&1 || fail 'tall picker: cannot heighten the endpoint'
bash "$ROOT/bin/fm-busy-event.sh" arm "$FM_HOME/state" "$ID" >/dev/null || fail 'cannot arm the busy record'
[ "$(fm_backend_send_text_submit tmux "lab:fm-$ID" 'In a single message, make 18 parallel Bash tool calls, each with run_in_background set to true, running: timeout 900 tail -f /dev/null  (description for call k: "Watch lane k"). After they are all started, use the Bash tool in the foreground (timeout 300000) to run exactly: timeout 200 tail -f /dev/null. Then reply OK.' 2 0.4 0.3)" != send-failed ] \
  || fail 'tall picker: cannot type the prompt'
wait_for '$ timeout 200 tail' 180 || fail "tall picker: the foreground call never started; see $(t capture-pane -p -t "lab:fm-$ID" > "$LAB/tall-start.txt"; printf '%s' "$LAB/tall-start.txt")"
[ "$(fm_backend_send_text_submit tmux "lab:fm-$ID" /exit 2 0.4 0.3)" != send-failed ] \
  || fail 'tall picker: cannot type /exit'
wait_for 'Exit and stop tasks' 20 || fail "tall picker: /exit did not open the picker; see $(t capture-pane -p -t "lab:fm-$ID" > "$LAB/tall-open.txt"; printf '%s' "$LAB/tall-open.txt")"
t capture-pane -p -t "lab:fm-$ID" > "$LAB/tall-picker.txt"
window=$(grep -v '^[[:space:]]*$' "$LAB/tall-picker.txt" | tail -n 20)
printf '%s\n' "$window" > "$LAB/tall-window.txt"
case "$window" in
  *'Background work is running'*) fail "tall picker: the bounded window still holds the heading, so the case is vacuous; see $LAB/tall-picker.txt" ;;
esac
[ "$(fm_composer_blocking_dialog "$window")" = 'Claude background-task exit picker' ] \
  || fail "tall picker: the bounded window of the real picker is not named; see $LAB/tall-window.txt"
bash "$ROOT/bin/fm-control.sh" "$ID" exit > "$LAB/exit-tall.log" 2>&1
rc=$?
[ "$rc" -eq 0 ] || fail "tall picker: exit returned $rc: $(cat "$LAB/exit-tall.log")"
grep -q stopped "$LAB/exit-tall.log" || fail "tall picker: exit did not report stopped: $(cat "$LAB/exit-tall.log")"
grep -q 'background-work=shell · Watch lane' "$LAB/exit-tall.log" \
  || fail "tall picker: exit did not record listed leftover work: $(cat "$LAB/exit-tall.log")"
[ "$(fm_backend_agent_state tmux "lab:fm-$ID")" = dead ] || fail "tall picker: the agent is still running after exit"
pass 'exit confirms the tall background-task picker, and its bounded window without the heading is still named'
