#!/usr/bin/env bash
# tests/fm-orca-doorbell-live-e2e.test.sh - real-harness live guard for the
# unlisted Orca terminal doorbell check (live-harness-optin family).
#
# Default-on (token-free): exercises every INSTALLED primary harness
# (agy, claude, codex, pi) in an isolated tmux server under a synthetic
# ORCA_TERMINAL_HANDLE with no prompt submitted. Proves real interactive
# harness binaries pass fm_backend_orca_handle_agent_live, refuse when
# SIGSTOP'd, recover after SIGCONT, and (for agy) refuse real non-interactive
# `agy acp`.
#
# Opt-in (submits one short prompt to real agy on real Orca, no `orca serve`):
#   FM_ORCA_UNLISTED_DOORBELL_LIVE_E2E=1 [FM_ORCA_LIVE_WORKTREE_ID=<wt-id>] \
#     bash tests/fm-orca-doorbell-live-e2e.test.sh
# Creates one disposable scratch terminal inside the caller's worktree (never
# touching the caller's own terminal or any live seat), proves bare shell,
# real `agy acp`, and a SIGSTOP'd real `agy` all refuse (rc=3) while
# `orca agent list` reports `none`, then proves a live unlisted interactive
# `agy` receives the real steering-inbox doorbell, executes the stored inbox
# record, and moves it into handled/.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-backend.sh
. "$ROOT/bin/fm-backend.sh"
fm_backend_source orca || fail 'cannot load Orca adapter'

resolve_live_harness_bin() {  # <harness>
  local h=$1 p=''
  if command -v mise >/dev/null 2>&1; then
    p=$(mise which "$h" 2>/dev/null || true)
    if [ -n "$p" ] && [ -x "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  fi
  command -v "$h" 2>/dev/null
}

stage_agy_auth() {  # <target-home>
  local target_home=$1 auth_file
  mkdir -p "$target_home/.gemini/antigravity-cli/cache" "$target_home/.gemini/config" "$target_home/.config/antigravity"
  for auth_file in antigravity-oauth-token installation_id jetski_state.pbtxt settings.json; do
    if [ -f "$HOME/.gemini/antigravity-cli/$auth_file" ]; then
      cp "$HOME/.gemini/antigravity-cli/$auth_file" "$target_home/.gemini/antigravity-cli/$auth_file"
    fi
  done
  if [ -f "$HOME/.gemini/antigravity-cli/cache/onboarding.json" ]; then
    cp "$HOME/.gemini/antigravity-cli/cache/onboarding.json" "$target_home/.gemini/antigravity-cli/cache/onboarding.json"
  fi
  for auth_file in .migrated config.json; do
    if [ -f "$HOME/.gemini/config/$auth_file" ]; then
      cp "$HOME/.gemini/config/$auth_file" "$target_home/.gemini/config/$auth_file"
    fi
  done
  if [ -f "$HOME/.config/antigravity/credential-user-scope" ]; then
    cp "$HOME/.config/antigravity/credential-user-scope" "$target_home/.config/antigravity/credential-user-scope"
  fi
}

if [ -n "${FM_ORCA_UNLISTED_DOORBELL_LIVE_E2E:-}" ]; then
  # shellcheck source=bin/fm-task-inbox-lib.sh
  . "$ROOT/bin/fm-task-inbox-lib.sh"
  orca_bin=$(fm_backend_orca_bin) || fail 'Orca CLI absent'
  fm_live_gate opt-in FM_ORCA_UNLISTED_DOORBELL_LIVE_E2E "$orca_bin" agy python3 jq
  orca_version=$("$orca_bin" --version 2>&1 | head -n 1) || fail 'cannot read Orca version'
  agy_bin=$(resolve_live_harness_bin agy) || fail 'agy absent'
  agy_version=$("$agy_bin" --version 2>&1 | head -n 1) || fail 'cannot read agy version'
  wt_id=${FM_ORCA_LIVE_WORKTREE_ID:-${ORCA_WORKTREE_ID:-}}
  [ -n "$wt_id" ] || fail 'set FM_ORCA_LIVE_WORKTREE_ID or run inside an Orca worktree (ORCA_WORKTREE_ID)'
  wt_path=$(fm_backend_orca_worktree_path "$wt_id") || fail "Orca $orca_version: cannot resolve worktree path for $wt_id"
  [ -d "$wt_path" ] || fail "Orca $orca_version: worktree path does not exist: $wt_path"
  LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-orca-doorbell-live.XXXXXX") || fail 'cannot create temp lab'
  SCRATCH_TERM=''
  STOPPED_PIDS=''
  cleanup_unlisted_live() {
    local p
    for p in $STOPPED_PIDS; do
      kill -KILL "$p" 2>/dev/null || true
    done
    if [ -n "$SCRATCH_TERM" ]; then
      fm_backend_orca_kill "$SCRATCH_TERM" >/dev/null 2>&1 || true
    fi
    rm -rf -- "$LAB"
  }
  trap cleanup_unlisted_live EXIT
  AGY_USER_HOME="$LAB/home"
  stage_agy_auth "$AGY_USER_HOME"
  mkdir -p "$LAB/state/seat.inbox/handled"
  if [ -x "$ROOT/bin/fm-agy-trust.sh" ]; then
    HOME="$AGY_USER_HOME" "$ROOT/bin/fm-agy-trust.sh" "$wt_path" "doorbell-live" >/dev/null 2>&1 || true
  fi
  NONCE="FM_ORCA_DOORBELL_$(python3 -c 'import uuid; print(uuid.uuid4().hex[:16])')"
  PROOF_FILE="$LAB/acked.txt"
  REC="$LAB/state/seat.inbox/001.msg"
  cat > "$REC" <<EOF
Run one shell command to write the exact string $NONCE (no extra text) to $PROOF_FILE and move $REC to $LAB/state/seat.inbox/handled/001.msg, then reply DONE.
EOF
  SCRATCH_TERM=$(fm_backend_orca_terminal_create "$wt_id" "fm-doorbell-live-$$") \
    || fail "Orca $orca_version: could not create scratch terminal in $wt_id"
  [ -n "$SCRATCH_TERM" ] && [ "$SCRATCH_TERM" != "${ORCA_TERMINAL_HANDLE:-}" ] \
    || fail "Orca $orca_version: scratch terminal handle invalid or collided with caller terminal"
  sleep 1
  # 1. Bare idle shell on unlisted terminal must refuse (rc=3).
  assert_equals none "$(fm_backend_orca_agent_probe "$SCRATCH_TERM")" \
    "Orca $orca_version: fresh scratch terminal must be unlisted in orca agent list"
  ring_rc=0
  fm_task_inbox_ring orca "$SCRATCH_TERM" "$REC" || ring_rc=$?
  assert_equals 3 "$ring_rc" "Orca $orca_version / agy $agy_version: bare idle shell must refuse unlisted doorbell"
  # 2. Real non-interactive `agy acp` on unlisted terminal must refuse (rc=3).
  fm_backend_orca_send_text_line "$SCRATCH_TERM" \
    "env HOME='$AGY_USER_HOME' '$agy_bin' acp" \
    || fail "Orca $orca_version / agy $agy_version: could not launch real agy acp"
  acp_pids=''
  for _ in $(seq 1 100); do
    acp_pids=''
    for p in $(python3 "$ROOT/bin/fm-orca-agent-check.py" handle-pids "$SCRATCH_TERM" 2>/dev/null || true); do
      case "$(ps -o comm= -p "$p" 2>/dev/null || true)" in
        *agy*) acp_pids="$acp_pids $p" ;;
      esac
    done
    [ -z "$acp_pids" ] || break
    sleep 0.1
  done
  [ -n "$acp_pids" ] || fail "Orca $orca_version / agy $agy_version: real agy acp did not appear under handle $SCRATCH_TERM"
  assert_equals none "$(fm_backend_orca_agent_probe "$SCRATCH_TERM")" \
    "Orca $orca_version / agy $agy_version: real agy acp must remain unlisted"
  ring_rc=0
  fm_task_inbox_ring orca "$SCRATCH_TERM" "$REC" || ring_rc=$?
  assert_equals 3 "$ring_rc" "Orca $orca_version / agy $agy_version: real non-interactive agy acp must refuse doorbell"
  for p in $acp_pids; do kill -KILL "$p" 2>/dev/null || true; done
  fm_backend_orca_send_key "$SCRATCH_TERM" C-c >/dev/null 2>&1 || true
  sleep 0.5
  # 3a. Stopped real interactive `agy` (SIGSTOP) must refuse (rc=3).
  model_arg=${FM_AGY_LIVE_MODEL:-gemini-3.8-flash-low}
  fm_backend_orca_send_text_line "$SCRATCH_TERM" \
    "env HOME='$AGY_USER_HOME' FM_HOME='$ROOT' FM_TASK_INBOX='$LAB/state/seat.inbox' '$agy_bin' --no-server --model '$model_arg' --effort low --dangerously-skip-permissions" \
    || fail "Orca $orca_version / agy $agy_version: could not launch real agy for SIGSTOP check"
  live_ready=0
  for _ in $(seq 1 150); do
    if fm_backend_orca_handle_agent_live "$SCRATCH_TERM"; then
      live_ready=1
      break
    fi
    sleep 0.2
  done
  assert_equals 1 "$live_ready" "Orca $orca_version / agy $agy_version: real interactive agy did not become live under handle"
  STOPPED_PIDS=''
  for p in $(python3 "$ROOT/bin/fm-orca-agent-check.py" handle-pids "$SCRATCH_TERM" 2>/dev/null || true); do
    if fm_backend_orca_pid_is_live_doorbell_agent "$p"; then
      STOPPED_PIDS="$STOPPED_PIDS $p"
    fi
  done
  [ -n "$STOPPED_PIDS" ] || fail "Orca $orca_version / agy $agy_version: could not find real agy PIDs for SIGSTOP"
  # Wrapper around the real Orca CLI that blinds ONLY `agent list` so the
  # production unlisted-terminal fallback runs against real `terminal show`,
  # real `terminal list`, real `terminal send --enter`, real kernel `/proc`,
  # and the real running `agy` process.
  BLIND_DIR="$LAB/blind-bin"
  mkdir -p "$BLIND_DIR"
  cat > "$BLIND_DIR/orca-ide" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = agent ] && [ "\${2:-}" = list ]; then
  printf '{"ok":true,"result":{"agents":[]}}\n'
  exit 0
fi
exec '$orca_bin' "\$@"
SH
  chmod +x "$BLIND_DIR/orca-ide"
  for p in $STOPPED_PIDS; do kill -STOP "$p" 2>/dev/null || true; done
  sleep 0.3
  ring_rc=0
  PATH="$BLIND_DIR:$PATH" fm_task_inbox_ring orca "$SCRATCH_TERM" "$REC" || ring_rc=$?
  for p in $STOPPED_PIDS; do kill -KILL "$p" 2>/dev/null || true; done
  STOPPED_PIDS=''
  assert_equals 3 "$ring_rc" "Orca $orca_version / agy $agy_version: SIGSTOP'd real agy must refuse unlisted doorbell"
  sleep 0.5
  # 3b. Fresh live interactive `agy`: wait until real `agy` renders its TUI
  # prompt (not the echoed launch line), verify real handle liveness, then
  # blind ONLY `orca agent list` and prove real `agy` receives the real
  # doorbell, executes the stored inbox record, and moves it into handled/.
  model_flag=''
  [ -z "${FM_AGY_LIVE_MODEL:-}" ] || model_flag="--model '$FM_AGY_LIVE_MODEL'"
  fm_backend_orca_send_text_line "$SCRATCH_TERM" \
    "env HOME='$AGY_USER_HOME' FM_HOME='$ROOT' FM_TASK_INBOX='$LAB/state/seat.inbox' '$agy_bin' --no-server $model_flag --effort low --dangerously-skip-permissions" \
    || fail "Orca $orca_version / agy $agy_version: could not launch live interactive agy"
  prompt_ready=0
  for _ in $(seq 1 200); do
    if fm_backend_orca_handle_agent_live "$SCRATCH_TERM"; then
      screen=$(fm_backend_orca_capture "$SCRATCH_TERM" 40 2>/dev/null || true)
      case "$screen" in
        *"Do you trust the contents of this project?"*|*"Choose your color scheme:"*|*"enter Confirm"*)
          fm_backend_orca_send_key "$SCRATCH_TERM" Enter >/dev/null 2>&1 || true
          ;;
        *"Welcome to Antigravity CLI!"*|*"Terms of Service"*|*"enter Toggle"*)
          ;;
        *"Type your message"*|*"Ask anything"*|*"/? for"*|*"shift+tab"*|*"/help"*|*"auto · "*|*"plan · "*|*"accept-edits · "*)
          prompt_ready=1
          break
          ;;
      esac
    fi
    sleep 0.5
  done
  if [ "$prompt_ready" -ne 1 ]; then
    printf '# screen dump before prompt_ready failure:\n%s\n' "$(fm_backend_orca_capture "$SCRATCH_TERM" 40 2>/dev/null || true)" >&2
    fail "Orca $orca_version / agy $agy_version: real interactive agy did not reach idle prompt"
  fi
  sleep 1
  real_probe=$(fm_backend_orca_agent_probe "$SCRATCH_TERM" 2>/dev/null || true)
  printf '# real Orca agent probe before blinding: %s\n' "${real_probe:-empty}"
  fm_backend_orca_handle_agent_live "$SCRATCH_TERM" \
    || fail "Orca $orca_version / agy $agy_version: real handle liveness failed on idle interactive agy"
  assert_equals none "$(PATH="$BLIND_DIR:$PATH" fm_backend_orca_agent_probe "$SCRATCH_TERM")" \
    "Orca $orca_version / agy $agy_version: blinded probe must report none"
  ring_rc=0
  PATH="$BLIND_DIR:$PATH" fm_task_inbox_ring orca "$SCRATCH_TERM" "$REC" || ring_rc=$?
  if [ "$ring_rc" -ne 0 ]; then
    printf '# doorbell line test: %s\n' "$(fm_task_inbox_doorbell_line "$REC" 2>&1 || echo FAILED)" >&2
    printf '# direct send probe:\n%s\n' "$(PATH="$BLIND_DIR:$PATH" fm_backend_orca_send_text_line "$SCRATCH_TERM" "$(fm_task_inbox_doorbell_line "$REC")" 2>&1 || true)" >&2
    printf '# terminal show:\n%s\n' "$("$orca_bin" terminal show --terminal "$SCRATCH_TERM" --json 2>&1 || true)" >&2
    printf '# screen:\n%s\n' "$(fm_backend_orca_capture "$SCRATCH_TERM" 40 2>/dev/null || true)" >&2
  fi
  assert_equals 0 "$ring_rc" "Orca $orca_version / agy $agy_version: live unlisted interactive agy must accept doorbell"
  acked=0
  for _ in $(seq 1 360); do
    if [ -f "$PROOF_FILE" ] && grep -Fq "$NONCE" "$PROOF_FILE" 2>/dev/null \
      && [ -f "$LAB/state/seat.inbox/handled/001.msg" ] && [ ! -e "$REC" ]; then
      acked=1
      break
    fi
    sleep 0.5
  done
  assert_equals 1 "$acked" "Orca $orca_version / agy $agy_version: live unlisted agy did not act on and acknowledge the stored inbox record after doorbell"
  fm_backend_orca_kill "$SCRATCH_TERM" || fail "Orca $orca_version: scratch terminal close failed"
  closed_status=$(fm_backend_orca_cli terminal read --terminal "$SCRATCH_TERM" --limit 1 --json 2>/dev/null | jq -r '.result.terminal.status // empty' 2>/dev/null || true)
  assert_equals exited "$closed_status" "Orca $orca_version: closed scratch terminal must report exited"
  SCRATCH_TERM=''
  pass "Orca $orca_version / agy $agy_version: unlisted terminal refused bare shell, real agy acp, and stopped real agy, and live unlisted agy acted on and acknowledged the real doorbell"
  exit 0
fi

# Default-on token-free guard: requires at least one installed primary harness.
first_harness=
for h in agy claude codex pi; do
  if command -v "$h" >/dev/null 2>&1; then
    first_harness=$h
    break
  fi
done
fm_live_gate default-on FM_ORCA_DOORBELL_LIVE_E2E tmux python3 "${first_harness:-claude}"

T=$(fm_test_tmproot fm-orca-doorbell-live)
mkdir -p "$T"
socket="fm-orca-doorbell-$$-$RANDOM"
doorbell_stopped_pids=''
cleanup() {
  local p
  for p in $doorbell_stopped_pids; do kill -KILL "$p" 2>/dev/null || true; done
  tmux -L "$socket" kill-server >/dev/null 2>&1 || true
  fm_test_cleanup
}
trap cleanup EXIT

doorbell_checked=0
for harness in agy claude codex pi; do
  executable=$(resolve_live_harness_bin "$harness") || {
    printf 'skip: unlisted Orca doorbell liveness: %s absent\n' "$harness"
    continue
  }
  version=$("$executable" --version 2>&1 | head -n 1) || fail "cannot read $harness version"
  mkdir -p "$T/doorbell-$harness/home" "$T/doorbell-$harness/profile"
  handle="term-doorbell-$harness-$$"
  if [ "$harness" = agy ]; then
    stage_agy_auth "$T/doorbell-$harness/home"
    printf -v inner 'env -i HOME=%q PATH=%q TERM=xterm-256color ORCA_TERMINAL_HANDLE=%q %q --no-server; :' \
      "$T/doorbell-$harness/home" "$PATH" "$handle" "$executable"
  else
    printf -v inner 'env -i HOME=%q PATH=%q TERM=xterm-256color DISABLE_AUTOUPDATER=1 CLAUDE_CONFIG_DIR=%q CODEX_HOME=%q PI_CODING_AGENT_DIR=%q ORCA_TERMINAL_HANDLE=%q %q; :' \
      "$T/doorbell-$harness/home" "$PATH" "$T/doorbell-$harness/profile" "$T/doorbell-$harness/profile" "$T/doorbell-$harness/profile" "$handle" "$executable"
  fi
  printf -v launch 'sh -c %q' "$inner"
  tmux -L "$socket" new-session -d -s "doorbell-$harness" -c "$T/doorbell-$harness" "$launch" \
    || fail "start $harness $version for unlisted doorbell guard"
  live_ok=0
  for _ in $(seq 1 150); do
    if fm_backend_orca_handle_agent_live "$handle"; then
      live_ok=1
      break
    fi
    sleep 0.1
  done
  [ "$live_ok" -eq 1 ] || fail "$harness $version: fm_backend_orca_handle_agent_live did not accept real interactive process"
  pids=$(python3 "$ROOT/bin/fm-orca-agent-check.py" handle-pids "$handle" 2>/dev/null || true)
  [ -n "$pids" ] || fail "$harness $version: handle-pids returned empty for live process"
  doorbell_stopped_pids=$pids
  for p in $pids; do kill -STOP "$p" 2>/dev/null || true; done
  sleep 0.2
  if fm_backend_orca_handle_agent_live "$handle"; then
    for p in $pids; do kill -CONT "$p" 2>/dev/null || true; done
    doorbell_stopped_pids=''
    fail "$harness $version: fm_backend_orca_handle_agent_live accepted SIGSTOP'd real process"
  fi
  for p in $pids; do kill -CONT "$p" 2>/dev/null || true; done
  doorbell_stopped_pids=''
  sleep 0.2
  fm_backend_orca_handle_agent_live "$handle" \
    || fail "$harness $version: fm_backend_orca_handle_agent_live did not recover after SIGCONT"
  tmux -L "$socket" kill-session -t "doorbell-$harness" || fail "stop doorbell-$harness fixture"
  if [ "$harness" = agy ]; then
    acp_handle="term-doorbell-agy-acp-$$"
    printf -v acp_launch 'exec env -i HOME=%q PATH=%q TERM=xterm-256color ORCA_TERMINAL_HANDLE=%q %q acp' \
      "$T/doorbell-$harness/home" "$PATH" "$acp_handle" "$executable"
    tmux -L "$socket" new-session -d -s "doorbell-agy-acp" -c "$T/doorbell-$harness" "$acp_launch" \
      || fail "start real agy acp for unlisted doorbell guard"
    acp_pids=''
    for _ in $(seq 1 100); do
      acp_pids=$(python3 "$ROOT/bin/fm-orca-agent-check.py" handle-pids "$acp_handle" 2>/dev/null || true)
      [ -z "$acp_pids" ] || break
      sleep 0.1
    done
    [ -n "$acp_pids" ] || fail "$harness $version: real agy acp process did not appear under handle"
    if fm_backend_orca_handle_agent_live "$acp_handle"; then
      tmux -L "$socket" kill-session -t "doorbell-agy-acp" 2>/dev/null || true
      fail "$harness $version: fm_backend_orca_handle_agent_live accepted non-interactive real agy acp"
    fi
    tmux -L "$socket" kill-session -t "doorbell-agy-acp" || fail "stop doorbell-agy-acp fixture"
  fi
  doorbell_checked=$((doorbell_checked + 1))
  printf 'ok - %s %s unlisted Orca doorbell handle guard accepts live, refuses SIGSTOP%s (no prompt submitted)\n' \
    "$harness" "$version" "$([ "$harness" = agy ] && printf ', and refuses real agy acp')"
done
[ "$doorbell_checked" -gt 0 ] || fail 'no installed harness was verified for unlisted Orca doorbell liveness'
