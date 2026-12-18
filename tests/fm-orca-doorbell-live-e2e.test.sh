#!/usr/bin/env bash
# tests/fm-orca-doorbell-live-e2e.test.sh - token-free real-harness live guard
# for the unlisted Orca terminal doorbell check (live-harness-optin family).
#
# Runs by default wherever tmux, python3, and at least one primary harness
# (agy, claude, codex, pi) are installed; set FM_ORCA_DOORBELL_LIVE_E2E=0 or
# FM_LIVE=0 to skip cleanly. Touches only its own disposable temp root and
# isolated tmux server. Exercises every installed primary harness binary with
# no prompt submitted: proves real interactive harness processes pass
# fm_backend_orca_handle_agent_live, refuse when SIGSTOP'd, recover after
# SIGCONT, and refuse real non-interactive subcommands (`agy acp`, `codex
# app-server`). Every launched process records its own exact PID before exec
# and is verified exited before moving on.
set -u

# Pure-builtin early skip so explicit opt-out (=0) or default-on absence of
# required tools under an empty PATH skips cleanly before tests/lib.sh runs
# external utilities (mktemp). Forced-on (=1 / FM_LIVE=1) still reaches
# fm_live_gate so missing tools fail loudly.
if [ "${FM_ORCA_DOORBELL_LIVE_E2E:-}" = 0 ]; then
  printf 'skip: live: disabled by FM_ORCA_DOORBELL_LIVE_E2E=0\n'
  exit 0
fi
if [ "${FM_ORCA_DOORBELL_LIVE_E2E:-}" != 1 ] && [ "${FM_LIVE:-}" = 0 ]; then
  printf 'skip: live: disabled by FM_LIVE=0\n'
  exit 0
fi
if [ "${FM_ORCA_DOORBELL_LIVE_E2E:-}" != 1 ] && [ "${FM_LIVE:-}" != 1 ]; then
  for _req in tmux python3; do
    if ! command -v "$_req" >/dev/null 2>&1; then
      printf 'skip: live: %s not found\n' "$_req"
      exit 0
    fi
  done
  _any_h=0
  for _h in agy claude codex pi; do
    if command -v "$_h" >/dev/null 2>&1; then
      _any_h=1
      break
    fi
  done
  if [ "$_any_h" -eq 0 ]; then
    printf 'skip: live: no primary harness found\n'
    exit 0
  fi
fi

_test_dir=${BASH_SOURCE[0]%/*}
[ "$_test_dir" != "${BASH_SOURCE[0]}" ] || _test_dir=.
# shellcheck source=tests/lib.sh
. "$_test_dir/lib.sh"

# Check the live gate FIRST so explicit opt-out (=0) skips cleanly before any
# adapter load or tool resolution.
first_harness=
for h in agy claude codex pi; do
  if command -v "$h" >/dev/null 2>&1; then
    first_harness=$h
    break
  fi
done
fm_live_gate default-on FM_ORCA_DOORBELL_LIVE_E2E tmux python3 "${first_harness:-claude}"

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

T=$(fm_test_tmproot fm-orca-doorbell-live)
mkdir -p "$T"
socket="fm-orca-doorbell-$$-$RANDOM"
tracked_pid=''

launcher="$T/record-and-exec.sh"
cat > "$launcher" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$1"
shift
exec "$@"
SH
chmod +x "$launcher"

wait_pid_exit() {  # <pid> <label>
  local pid=$1 label=$2 i
  for i in $(seq 1 30); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  if ! kill -KILL "$pid" 2>/dev/null && kill -0 "$pid" 2>/dev/null; then
    printf 'not ok - %s: kill -KILL failed for spawned PID %s\n' "$label" "$pid" >&2
    return 1
  fi
  for i in $(seq 1 30); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  printf 'not ok - %s: spawned PID %s did not exit\n' "$label" "$pid" >&2
  return 1
}

stop_fixture() {  # <session> <pid> <label>
  local sess=$1 pid=$2 label=$3
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    if ! kill -CONT "$pid" 2>/dev/null && kill -0 "$pid" 2>/dev/null; then
      printf 'not ok - %s: kill -CONT failed for spawned PID %s\n' "$label" "$pid" >&2
    fi
    if ! kill -TERM "$pid" 2>/dev/null && kill -0 "$pid" 2>/dev/null; then
      printf 'not ok - %s: kill -TERM failed for spawned PID %s\n' "$label" "$pid" >&2
    fi
  fi
  tmux -L "$socket" kill-session -t "$sess" 2>/dev/null || true
  if [ -n "$pid" ]; then
    wait_pid_exit "$pid" "$label" || fail "$label: spawned PID $pid did not exit"
  fi
  tracked_pid=''
}

read_spawned_pid() {  # <pidfile> <label>
  local pidfile=$1 label=$2 pid='' i
  for i in $(seq 1 100); do
    if [ -s "$pidfile" ]; then
      IFS= read -r pid < "$pidfile" || pid=''
      case "$pid" in
        ''|*[!0-9]*) ;;
        *) printf '%s\n' "$pid"; return 0 ;;
      esac
    fi
    sleep 0.1
  done
  fail "$label: did not record spawned PID in $pidfile"
}

cleanup() {
  local rc=$? pid=$tracked_pid
  trap - EXIT
  tracked_pid=''
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    if ! kill -CONT "$pid" 2>/dev/null && kill -0 "$pid" 2>/dev/null; then
      printf 'not ok - cleanup: kill -CONT failed for spawned PID %s\n' "$pid" >&2
      rc=1
    fi
    if ! kill -TERM "$pid" 2>/dev/null && kill -0 "$pid" 2>/dev/null; then
      printf 'not ok - cleanup: kill -TERM failed for spawned PID %s\n' "$pid" >&2
      rc=1
    fi
  fi
  tmux -L "$socket" kill-server >/dev/null 2>&1 || true
  if [ -n "$pid" ]; then
    wait_pid_exit "$pid" "cleanup" || rc=1
  fi
  fm_test_cleanup
  exit "$rc"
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
  pidfile="$T/doorbell-$harness/spawned.pid"
  rm -f "$pidfile"
  # Run the launcher as a child of sh (not tmux's direct pane leader) so
  # SIGSTOP actually puts the real harness into stopped (T) state.
  if [ "$harness" = agy ]; then
    stage_agy_auth "$T/doorbell-$harness/home"
    printf -v inner '%q %q env -i HOME=%q PATH=%q TERM=xterm-256color ORCA_TERMINAL_HANDLE=%q %q --no-server; :' \
      "$launcher" "$pidfile" "$T/doorbell-$harness/home" "$PATH" "$handle" "$executable"
  else
    printf -v inner '%q %q env -i HOME=%q PATH=%q TERM=xterm-256color DISABLE_AUTOUPDATER=1 CLAUDE_CONFIG_DIR=%q CODEX_HOME=%q PI_CODING_AGENT_DIR=%q ORCA_TERMINAL_HANDLE=%q %q; :' \
      "$launcher" "$pidfile" "$T/doorbell-$harness/home" "$PATH" "$T/doorbell-$harness/profile" "$T/doorbell-$harness/profile" "$T/doorbell-$harness/profile" "$handle" "$executable"
  fi
  printf -v launch 'sh -c %q' "$inner"
  tmux -L "$socket" new-session -d -s "doorbell-$harness" -c "$T/doorbell-$harness" "$launch" \
    || fail "start $harness $version for unlisted doorbell guard"
  pid=$(read_spawned_pid "$pidfile" "$harness $version")
  tracked_pid=$pid
  live_ok=0
  for _ in $(seq 1 150); do
    if fm_backend_orca_handle_agent_live "$handle"; then
      live_ok=1
      break
    fi
    sleep 0.1
  done
  [ "$live_ok" -eq 1 ] || fail "$harness $version: fm_backend_orca_handle_agent_live did not accept real interactive process (pid=$pid)"
  kill -STOP "$pid" || fail "$harness $version: kill -STOP failed on spawned pid $pid"
  sleep 0.2
  if fm_backend_orca_handle_agent_live "$handle"; then
    fail "$harness $version: fm_backend_orca_handle_agent_live accepted SIGSTOP'd real process (pid=$pid)"
  fi
  kill -CONT "$pid" || fail "$harness $version: kill -CONT failed on spawned pid $pid"
  sleep 0.2
  fm_backend_orca_handle_agent_live "$handle" \
    || fail "$harness $version: fm_backend_orca_handle_agent_live did not recover after SIGCONT (pid=$pid)"
  stop_fixture "doorbell-$harness" "$pid" "$harness $version"

  extra=''
  if [ "$harness" = agy ] || [ "$harness" = codex ]; then
    subcmd=acp
    [ "$harness" != codex ] || subcmd=app-server
    ni_handle="term-doorbell-$harness-$subcmd-$$"
    ni_pidfile="$T/doorbell-$harness/ni.pid"
    rm -f "$ni_pidfile"
    printf -v ni_inner '%q %q env -i HOME=%q PATH=%q TERM=xterm-256color CODEX_HOME=%q ORCA_TERMINAL_HANDLE=%q %q %q; :' \
      "$launcher" "$ni_pidfile" "$T/doorbell-$harness/home" "$PATH" "$T/doorbell-$harness/profile" "$ni_handle" "$executable" "$subcmd"
    printf -v ni_launch 'sh -c %q' "$ni_inner"
    tmux -L "$socket" new-session -d -s "doorbell-$harness-ni" -c "$T/doorbell-$harness" "$ni_launch" \
      || fail "start real $harness $subcmd for unlisted doorbell guard"
    ni_pid=$(read_spawned_pid "$ni_pidfile" "$harness $version $subcmd")
    tracked_pid=$ni_pid
    seen_ni=0
    for _ in $(seq 1 100); do
      if python3 "$ROOT/bin/fm-orca-agent-check.py" handle-pids "$ni_handle" 2>/dev/null | grep -Fxq "$ni_pid"; then
        seen_ni=1
        break
      fi
      sleep 0.1
    done
    [ "$seen_ni" -eq 1 ] || fail "$harness $version: real $harness $subcmd (pid=$ni_pid) did not appear under handle $ni_handle"
    if fm_backend_orca_handle_agent_live "$ni_handle"; then
      fail "$harness $version: fm_backend_orca_handle_agent_live accepted non-interactive real $harness $subcmd (pid=$ni_pid)"
    fi
    stop_fixture "doorbell-$harness-ni" "$ni_pid" "$harness $version $subcmd"
    extra=", and refuses real $harness $subcmd"
  fi
  doorbell_checked=$((doorbell_checked + 1))
  printf 'ok - %s %s unlisted Orca doorbell handle guard accepts live, refuses SIGSTOP%s (no prompt submitted)\n' \
    "$harness" "$version" "$extra"
done
[ "$doorbell_checked" -gt 0 ] || fail 'no installed harness was verified for unlisted Orca doorbell liveness'
