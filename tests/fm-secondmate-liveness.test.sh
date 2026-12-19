#!/usr/bin/env bash
# tests/fm-secondmate-liveness.test.sh - the session-start secondmate liveness
# guarantee owned by bin/fm-backend.sh's detailed fm_backend_agent_state and
# bin/fm-bootstrap.sh's secondmate_liveness_sweep that acts on it.
#
# An exited secondmate can leave its backend endpoint alive as a bare
# shell. fm_backend_target_exists only checks pane PRESENCE, so it reports
# that shell "alive"; recovery only respawns endpoints reported dead, and the
# watcher deliberately exempts secondmates from stale-pane detection (an idle
# secondmate pane is healthy by design). A dead-shell secondmate was therefore
# invisible to every existing check and sat dead indefinitely.
#
# The guarantees under test:
#   - fm_backend_agent_state is the detailed owner that distinguishes alive,
#     dead, missing, ambiguous, unreadable, and unverified.
#   - The tmux classifier returns missing only after a readable session
#     inventory omits the exact window, regardless of display-message fallback.
#   - The Herdr classifier preserves the proven husk mapping while separating a
#     missing pane from an existing agent-less pane.
#   - fm_backend_agent_alive preserves the older three-state compatibility view.
#   - bin/fm-bootstrap.sh's secondmate_liveness_sweep recovers only dead or
#     missing endpoints, keeps successful recovery and already-live results
#     silent by default, and reports ambiguous and unreadable targets distinctly.
#   - The sweep converges: once a secondmate reads alive, a later run never
#     re-touches it (idempotent by construction, not by remembering what it
#     already did).
#   - The sweep is skipped entirely under FM_BOOTSTRAP_DETECT_ONLY=1 (the
#     read-only session path), matching the other mutating sweeps.
#   - With no kind=secondmate meta, the sweep performs no endpoint work.
#     An empty home with no pending bot mail is silent; retired mail is owned
#     independently by fm-bot-alert-lib.sh.
set -u
unset ORCA_CLI_COMMAND

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASE_PATH=${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}
fm_git_identity fmtest fmtest@example.com

TMP_ROOT=$(fm_test_tmproot fm-secondmate-liveness)

# --- unit level: fm_backend_tmux_agent_state --------------------------------

# make_probe_tmux <dir> <pane_current_command>: a fake tmux whose
# #{pane_current_command} display-message query answers with the fixed value;
# every other subcommand is a silent no-op success.
make_probe_tmux() {
  local dir=$1 comm=$2 fakebin
  fakebin=$(fm_fakebin "$dir")
  cat > "$fakebin/tmux" <<SH
#!/usr/bin/env bash
set -u
case "\${1:-}" in
  display-message)
    for a in "\$@"; do case "\$a" in *pane_current_command*) printf '%s\n' '$comm'; exit 0 ;; esac; done
    exit 0 ;;
  list-windows) printf '%s\n' win; exit 0 ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  printf '%s\n' "$fakebin"
}

# make_failed_probe_tmux <dir> <inventory>: missing and present fail the pane
# read, while unreadable returns a misleading fallback node process but fails
# the inventory that must be authoritative.
make_failed_probe_tmux() {
  local dir=$1 inventory=$2 fakebin
  fakebin=$(fm_fakebin "$dir")
  cat > "$fakebin/tmux" <<SH
#!/usr/bin/env bash
set -u
case "\${1:-}" in
  display-message)
    [ '$inventory' = unreadable ] && { printf '%s\n' node; exit 0; }
    exit 1
    ;;
  list-windows)
    case '$inventory' in
      missing) printf '%s\n' main ; exit 0 ;;
      missing-session) printf '%s\n' "can't find session: sess" >&2; exit 1 ;;
      missing-server) printf '%s\n' "no server running on /tmp/tmux-test/default" >&2; exit 1 ;;
      missing-socket) printf '%s\n' "error connecting to /tmp/tmux-test/default (No such file or directory)" >&2; exit 1 ;;
      present) printf '%s\n' fm-sm1 ; exit 0 ;;
      *) printf '%s\n' "permission denied" >&2; exit 1 ;;
    esac
    ;;
esac
exit 1
SH
  chmod +x "$fakebin/tmux"
  printf '%s\n' "$fakebin"
}

test_tmux_agent_state_classifies() {
  local fb out

  for harness in claude codex opencode grok kimi pi pi-signed pi-launcher Pi; do
    fb=$(make_probe_tmux "$TMP_ROOT/tmux-$harness" "$harness")
    out=$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state tmux sess:win' "$ROOT")
    [ "$out" = alive ] || fail "a live $harness foreground process should classify as alive, got '$out'"
  done

  for shell in zsh bash -zsh; do
    fb=$(make_probe_tmux "$TMP_ROOT/tmux-${shell#-}" "$shell")
    out=$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state tmux sess:win' "$ROOT")
    [ "$out" = dead ] || fail "a bare $shell foreground process should classify as dead, got '$out'"
  done

  fb=$(make_probe_tmux "$TMP_ROOT/tmux-node" node)
  out=$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state tmux sess:win' "$ROOT")
  [ "$out" = ambiguous ] || fail "an existing node process should classify as ambiguous, got '$out'"
  [ "$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_alive tmux sess:win' "$ROOT")" = unknown ] \
    || fail "the compatibility view must keep an existing node process unknown"

  fb=$(make_failed_probe_tmux "$TMP_ROOT/tmux-missing" missing)
  out=$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state tmux sess:fm-sm1' "$ROOT")
  [ "$out" = missing ] || fail "a readable inventory omitting the target should classify as missing, got '$out'"
  [ "$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_alive tmux sess:fm-sm1' "$ROOT")" = dead ] \
    || fail "the compatibility view should treat an authoritatively missing target as dead"

  for inventory in present unreadable; do
    fb=$(make_failed_probe_tmux "$TMP_ROOT/tmux-$inventory" "$inventory")
    out=$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state tmux sess:fm-sm1' "$ROOT")
    [ "$out" = unreadable ] || fail "a $inventory inventory case should stay unreadable, got '$out'"
  done

  for inventory in missing-session missing-server missing-socket; do
    fb=$(make_failed_probe_tmux "$TMP_ROOT/tmux-$inventory" "$inventory")
    out=$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state tmux sess:fm-sm1' "$ROOT")
    [ "$out" = missing ] || fail "a confirmed $inventory inventory failure should classify as missing, got '$out'"
  done

  pass "fm_backend_tmux_agent_state: separates live, dead, missing, ambiguous, and unreadable"
}

test_tmux_agent_state_rejects_malformed_targets_before_probe() {
  local fakebin marker target out
  fakebin=$(fm_fakebin "$TMP_ROOT/tmux-malformed")
  marker="$TMP_ROOT/tmux-malformed-called"
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
printf 'called\n' > "$FM_TEST_TMUX_MARKER"
printf 'bash\n'
SH
  chmod +x "$fakebin/tmux"

  for target in sess sess: :win sess:win:extra; do
    out=$(PATH="$fakebin:$BASE_PATH" FM_TEST_TMUX_MARKER="$marker" \
      bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state tmux "$1"' "$ROOT" "$target")
    [ "$out" = unreadable ] || fail "malformed tmux target '$target' should classify as unreadable, got '$out'"
    [ ! -e "$marker" ] || fail "malformed tmux target '$target' invoked tmux"
  done

  pass "fm_backend_tmux_agent_state: rejects malformed targets before probing tmux"
}

# --- unit level: fm_backend_herdr_agent_state -------------------------------

test_herdr_agent_state_preserves_husk_classifier() {
  local pane_state expected out

  # Pin the session server as running so an installed herdr on the host
  # cannot turn the unknown row into a stopped-server `missing`.
  for row in 'dead missing' 'no-agent dead' 'live alive' 'unknown unreadable'; do
    pane_state=${row%% *}
    expected=${row#* }
    out=$(FM_TEST_PANE_STATE="$pane_state" bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_pane_agent_state() { printf "%s" "$FM_TEST_PANE_STATE"; }; fm_backend_herdr_server_running_state() { printf running; }; fm_backend_herdr_agent_state "sess:p1"' "$ROOT")
    [ "$out" = "$expected" ] || fail "Herdr pane state $pane_state should map to $expected, got '$out'"
  done

  out=$(bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_agent_state "no-colon-target"' "$ROOT")
  [ "$out" = unreadable ] || fail "an unparseable Herdr target should classify as unreadable, got '$out'"

  out=$(bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_pane_agent_state() { printf "no-agent"; }; fm_backend_herdr_agent_alive "sess:p1"' "$ROOT")
  [ "$out" = dead ] || fail "the Herdr compatibility view should keep a no-agent husk dead, got '$out'"

  pass "fm_backend_herdr_agent_state: preserves missing/no-agent/live/unknown husk behavior"
}

# --- unit level: the generic dispatchers ------------------------------------

test_agent_state_dispatcher_and_compatibility() {
  local fb out

  fb=$(make_probe_tmux "$TMP_ROOT/dispatch-tmux" claude)
  out=$(PATH="$fb:$BASE_PATH" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state tmux sess:win' "$ROOT")
  [ "$out" = alive ] || fail "detailed dispatcher should route tmux, got '$out'"

  out=$(bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source herdr; fm_backend_herdr_pane_agent_state() { printf "live"; }; fm_backend_agent_state herdr sess:p1' "$ROOT")
  [ "$out" = alive ] || fail "detailed dispatcher should route Herdr, got '$out'"

  out=$(bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state zellij sess:7' "$ROOT")
  [ "$out" = unverified ] || fail "Zellij should remain unverified, got '$out'"
  out=$(bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_alive zellij sess:7' "$ROOT")
  [ "$out" = unknown ] || fail "the compatibility dispatcher should map unverified to unknown, got '$out'"

  pass "fm_backend_agent_state: routes tmux/Herdr and keeps Zellij unverified"
}

# --- sweep level: bin/fm-bootstrap.sh's secondmate_liveness_sweep -----------

# make_toolchain <dir>: the fixed set of stubs bin/fm-bootstrap.sh's read-only
# diagnostics need to stay quiet (mirrors tests/fm-secondmate-sync.test.sh's
# make_fake_toolchain), MINUS tmux - callers add their own controllable tmux.
make_toolchain() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  fm_fake_exit0 "$fakebin" node chrome-devtools-axi pi-signed orca orca-ide
  fm_fake_version_tool "$fakebin" lavish-axi FM_FAKE_LAVISH_AXI_VERSION 0.1.80
  cat > "$fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' '0.1.29'
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/gh-axi"
  cat > "$fakebin/gh" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$fakebin/gh"
  cat > "$fakebin/treehouse" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = get ] && [ "${2:-}" = --help ]; then
  printf '%s\n' 'Usage: treehouse get [--lease]'
fi
exit 0
SH
  chmod +x "$fakebin/treehouse"
  cat > "$fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' 'no-mistakes version v1.46.0 (fake)'
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/no-mistakes"
  cat > "$fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  "--version ") printf '%s\n' '0.2.6' ;;
  "update --help") printf '%s\n' 'usage: tasks-axi update <id> [flags]' '  --archive-body' ;;
  "mv --help") printf '%s\n' 'usage: tasks-axi mv <id> [<id>...] --to <path-or-dir>' ;;
esac
exit 0
SH
  chmod +x "$fakebin/tasks-axi"
  cat > "$fakebin/quota-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' '0.1.51'
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/quota-axi"
  printf '%s\n' "$fakebin"
}

# make_liveness_tmux <dir>: a controllable tmux stub. FM_TEST_PANE_CMD may be
# a foreground command, `missing` (readable inventory omits the window), or
# `unreadable` (both pane and inventory reads fail).
make_liveness_tmux() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
set -u
mode=${FM_TEST_PANE_CMD:-zsh}
windows="${FM_TMUX_CALL_LOG:?}.windows"
case "${1:-}" in
  send-keys)
    if [ -n "${FM_FAKE_LAUNCH_LOG:-}" ]; then
      for arg in "$@"; do
        case "$arg" in
          ". '"*"'") staged=${arg#". '"}; staged=${staged%"'"}; [ ! -f "$staged" ] || cat "$staged" >> "$FM_FAKE_LAUNCH_LOG" ;;
          *'fm-skill-opener.sh'*'encode'*|*'Firstmate operational input waiting: read'*) printf '%s\n' "$arg" >> "$FM_FAKE_LAUNCH_LOG" ;;
        esac
      done
    fi
    exit 0 ;;
  display-message)
    for a in "$@"; do
      case "$a" in
        *pane_id*) printf '%%901\n'; exit 0 ;;
        *pane_current_command*)
          case "$mode" in
            missing) printf '%s\n' node; exit 0 ;;
            unreadable) exit 1 ;;
            *) printf '%s\n' "$mode"; exit 0 ;;
          esac
          ;;
      esac
    done
    exit 0
    ;;
  list-windows)
    case "$mode" in
      missing)
        printf '%s\n' main
        [ ! -s "$windows" ] || cat "$windows"
        exit 0 ;;
      unreadable) exit 1 ;;
      *)
        [ -e "${FM_TMUX_CALL_LOG:?}.killed" ] || printf '%s\n' fm-sm1
        [ ! -s "$windows" ] || cat "$windows"
        exit 0 ;;
    esac
    ;;
  new-window|kill-window)
    printf '%s\n' "$*" >> "${FM_TMUX_CALL_LOG:?}"
    [ "${FM_TEST_FAIL_KILL:-0}" = 1 ] && [ "${1:-}" = kill-window ] && exit 1
    if [ "${1:-}" = new-window ] && [ -n "${FM_TEST_NEW_WINDOW_PAUSE:-}" ]; then
      sleep "$FM_TEST_NEW_WINDOW_PAUSE"
    fi
    if [ "${1:-}" = new-window ]; then
      name=
      previous=
      for arg in "$@"; do
        [ "$previous" = -n ] && name=$arg
        previous=$arg
      done
      grep -Fqx -- "$name" "$windows" 2>/dev/null || printf '%s\n' "$name" >> "$windows"
    fi
    [ "${1:-}" = kill-window ] && : > "${FM_TMUX_CALL_LOG}.killed"
    [ "${FM_TEST_FAIL_NEW_WINDOW:-0}" = 1 ] && [ "${1:-}" = new-window ] && exit 1
    [ "${1:-}" = new-window ] && rm -f "${FM_TMUX_CALL_LOG}.killed"
    exit 0
    ;;
  has-session) exit 0 ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  printf '%s\n' "$fakebin"
}

# new_world <name>: a scratch firstmate HOME (state/, watcher beacon, pinned
# harness) with no kind=secondmate meta yet. FM_ROOT is left to resolve
# naturally to the real checkout under test ($ROOT), exactly as production
# always has it - this sweep's own fm-spawn.sh invocation resolves the
# secondmate harness through $FM_ROOT/bin/fm-harness.sh, which only exists in
# the real tree. The harness is pinned because ambient own-harness detection is
# environment-dependent: interactive harness sessions expose markers or parent
# process names, while a plain pipeline shell can fall through to "unknown",
# which has no fm-spawn.sh launch template.
new_world() {
  local name=$1 w
  w="$TMP_ROOT/$name"
  mkdir -p "$w/home/state" "$w/home/config"
  touch "$w/home/state/.last-watcher-beat"
  printf 'codex\n' > "$w/home/config/crew-harness"
  printf '%s\n' "$w"
}

# add_sm_home <w> <id> <window>: a plain (non-git) secondmate home - the
# probe/respawn machinery under test never requires the home to be a real
# worktree; a non-git home just makes the unrelated fast-forward sweep log a
# harmless "not a git repo" skip.
add_sm_home() {
  local w=$1 id=$2 window=$3 harness=${4:-claude}
  local home="$w/$id"
  mkdir -p "$home/bin" "$home/data" "$home/state" "$home/config" "$home/projects"
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  printf 'charter\n' > "$home/data/charter.md"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$home/.gitignore"
  git -C "$home" init -q -b main
  {
    printf 'window=%s\n' "$window"
    printf 'kind=secondmate\n'
    printf 'harness=%s\n' "$harness"
    printf 'home=%s\n' "$home"
  } > "$w/home/state/$id.meta"
}

run_bootstrap() {  # <fakebin> <home> <pane-cmd> <call-log> [extra env...] -> stdout
  local fb=$1 home=$2 cmd=$3 log=$4; shift 4
  PATH="$fb:$BASE_PATH" TMUX='' FM_BACKEND=tmux FM_HOME="$home" \
    FM_TEST_PANE_CMD="$cmd" FM_TMUX_CALL_LOG="$log" \
    env -u ORCA_CLI_COMMAND "$@" "$ROOT/bin/fm-bootstrap.sh" 2>&1
}

test_sweep_respawns_confirmed_dead_secondmate() {
  local w fb tmuxfb log out
  w=$(new_world sweep-dead)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")

  assert_not_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: respawned" \
    "a successfully respawned secondmate should be handled silently"
  assert_contains "$(cat "$log")" "kill-window -t =firstmate:=fm-sm1" \
    "the stale endpoint must be killed before respawn (tmux refuses a same-named window over a live one)"
  assert_contains "$(cat "$log")" "new-window" \
    "a confirmed-dead secondmate should actually be relaunched"
  assert_grep 'relaunched' "$w/home/state/.secondmate-relaunch-sm1" \
    "the shared library did not leave the durable per-mate relaunch record"
  pass "sweep: a confirmed-dead secondmate endpoint is killed and respawned"
}

test_sweep_recovers_the_durable_secondmate_account() {
  local w fb tmuxfb log out
  w=$(new_world sweep-account)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  mkdir -p "$w/home/config/secondmate-accounts/sm1" "$w/mate-account" "$w/primary-account" "$w/user-home"
  printf 'claude\n' > "$w/home/config/secondmate-harness"
  printf '%s\n' "$w/primary-account" > "$w/home/config/claude-account"
  printf '%s\n' "$w/mate-account" > "$w/home/config/secondmate-accounts/sm1/claude-account"
  : > "$w/mate-account/.credentials.json"
  cat > "$fb/claude" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = auth ] && [ "${2:-}" = status ] || exit 0
[ -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json" ]
SH
  chmod +x "$fb/claude"
  log="$w/calls.log"; : > "$log"
  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" \
    HOME="$w/user-home" CLAUDE_CONFIG_DIR="$w/ambient-account" FM_FAKE_LAUNCH_LOG="$w/launch.log")
  assert_not_contains "$out" 'SECONDMATE_LIVENESS: secondmate sm1:' "account recovery should succeed: $out"
  assert_grep 'relaunched' "$w/home/state/.secondmate-relaunch-sm1" "recovery must finish"
  assert_grep "account=$w/mate-account" "$w/home/state/sm1.meta" "recovery must record the configured mate account"
  assert_grep "CLAUDE_CONFIG_DIR='$w/mate-account'" "$w/launch.log" "recovery must launch on the durable mate pin, not the ambient account"
  pass "sweep: secondmate recovery resolves its durable account despite a different ambient login"
}

test_sweep_serializes_distinct_secondmate_relaunches() {
  local w fb tmuxfb log out id
  w=$(new_world sweep-concurrent-relaunch)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  add_sm_home "$w" sm2 firstmate:fm-sm2
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  # Keep the first fresh spawn inside new-window with its task-set lock held.
  # A parallel sweep races the second spawn into that lock and loses it.
  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" missing "$log" FM_TEST_NEW_WINDOW_PAUSE=2)

  assert_not_contains "$out" 'SECONDMATE_LIVENESS: secondmate sm' \
    "both distinct mates should relaunch without task-set contention"
  for id in sm1 sm2; do
    assert_grep 'relaunched' "$w/home/state/.secondmate-relaunch-$id" \
      "$id did not complete its relaunch"
  done
  [ "$(grep -c '^new-window ' "$log")" -eq 2 ] \
    || fail "both mates should reach a fresh spawn: $(cat "$log")"
  pass "sweep: distinct secondmate relaunches serialize across the task-set lock"
}

# The T3-only close refusal (fm_secondmate_liveness_relaunch) must leave every
# other backend on its existing best-effort kill: a tmux close that fails is
# still followed by the guarded spawn, exactly as before.
test_sweep_keeps_tmux_best_effort_kill_when_close_fails() {
  local w fb tmuxfb log out
  w=$(new_world sweep-dead-close-fails)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" FM_TEST_FAIL_KILL=1)

  assert_contains "$(cat "$log")" "kill-window -t =firstmate:=fm-sm1" "the close is attempted"
  assert_not_contains "$out" "could not prove the old" "a non-T3 close failure must not take the T3-only refusal path"
  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: respawn failed after confirmed agent absence on existing endpoint" \
    "the guarded spawn still runs after a failed tmux close, as before"
  pass "sweep: a tmux secondmate whose close fails keeps the existing best-effort kill and guarded spawn"
}

test_sweep_skips_mate_whose_liveness_lock_is_held() {
  local w fb tmuxfb log out holder i=0
  w=$(new_world sweep-lock-held)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  # A concurrent liveness episode (the watcher's tick) owns the per-mate lock;
  # the sweep must skip rather than probe or relaunch a moving target.
  ( STATE="$w/home/state" bash -c \
      '. "$1" && fm_lock_acquire_wait "$2" && sleep 30' \
      _ "$ROOT/bin/fm-wake-lib.sh" "$w/home/state/.secondmate-liveness-sm1.lock" ) &
  holder=$!
  while [ ! -d "$w/home/state/.secondmate-liveness-sm1.lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -d "$w/home/state/.secondmate-liveness-sm1.lock" ] || fail "the fixture never acquired the liveness lock"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")

  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: skipped: another liveness check is already in progress" \
    "a mate under an active liveness lock should be skipped, not probed"
  [ ! -s "$log" ] || fail "a locked mate must never be killed or respawned: $(cat "$log")"
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  pass "sweep: a mate mid-episode under the shared liveness lock is skipped entirely"
}

# #7212: a real liveness episode (the watcher's tick) holds the control lock
# before its own liveness lock. A sweep that lands inside that episode must
# name it as a liveness check, not a lifecycle action, and must not alert main:
# the in-flight episode owns this mate's outcome and alerts on its own failure.
test_sweep_defers_silently_to_this_homes_own_liveness_episode() {
  local w fb tmuxfb log out holder i=0
  w=$(new_world sweep-own-episode)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  ( STATE="$w/home/state" bash -c \
      '. "$1" && fm_secondmate_liveness_lock sm1 && sleep 30' \
      _ "$ROOT/bin/fm-secondmate-liveness-lib.sh" ) &
  holder=$!
  # Start as soon as the control lock exists: the episode must read as one
  # from that instant, before its own liveness lock is taken.
  while [ ! -d "$w/home/state/.control-sm1.lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -d "$w/home/state/.control-sm1.lock" ] || fail "the fixture never opened a liveness episode"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" FM_BOOTSTRAP_VERBOSE_FACTS=1)
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true

  assert_contains "$out" "BOOTSTRAP_INFO: secondmate sm1 skipped: another liveness check is already in progress" \
    "a sweep inside this home's own liveness episode must name that episode"
  assert_not_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: skipped" \
    "this home's own liveness episode is not an actionable diagnostic"
  [ ! -s "$w/home/state/.wake-queue" ] \
    || fail "this home's own liveness episode raised a recovery alert: $(cat "$w/home/state/.wake-queue")"
  [ ! -s "$log" ] || fail "a mate mid-episode must never be killed or respawned: $(cat "$log")"
  pass "sweep: this home's own in-flight liveness episode defers the sweep without a false alert"
}

# A liveness episode that outlives the 600-second bound is no longer deferred
# to: a stuck episode must not silence recovery for good.
test_sweep_alerts_when_own_liveness_episode_is_stuck() {
  local w fb tmuxfb log out holder i=0
  w=$(new_world sweep-stuck-episode)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  ( STATE="$w/home/state" bash -c \
      '. "$1" && fm_secondmate_liveness_lock sm1 && sleep 30' \
      _ "$ROOT/bin/fm-secondmate-liveness-lib.sh" ) &
  holder=$!
  while [ ! -d "$w/home/state/.secondmate-liveness-sm1.lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -d "$w/home/state/.secondmate-liveness-sm1.lock" ] || fail "the fixture never opened a liveness episode"
  touch -t "$(date -r $(( $(date +%s) - 900 )) +%Y%m%d%H%M.%S 2>/dev/null || date -d @$(( $(date +%s) - 900 )) +%Y%m%d%H%M.%S)" \
    "$w/home/state/.control-sm1.lock/role" || fail "could not age the episode"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true

  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: skipped: a liveness check has held its control lock for" \
    "a stuck episode must surface as a diagnostic"
  assert_grep 'recovery unavailable: a liveness check has held its control lock for' "$w/home/state/.wake-queue" \
    "a stuck episode must alert main"
  [ ! -s "$log" ] || fail "a mate mid-episode must never be killed or respawned: $(cat "$log")"
  pass "sweep: a liveness episode past its bound alerts instead of deferring forever"
}

# An update-restart is fm-control relaunching the mate under its control lock,
# and between the exit and the launch its endpoint reads dead. Liveness must not
# judge that mid-transaction endpoint, let alone kill and respawn it.
test_sweep_skips_mate_whose_control_lock_is_held() {  # <fresh|stale|unreadable>
  local age=$1 w fb tmuxfb log out holder i=0 stamp
  w=$(new_world "sweep-control-lock-$age")
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"
  cat > "$fb/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_BOT_LOG"
SH
  chmod +x "$fb/orca-ide"

  ( STATE="$w/home/state" FM_LOCK_CLAIM_ROLE=fm-control bash -c \
      '. "$1" && fm_lock_acquire_wait "$2" && sleep 30' \
      _ "$ROOT/bin/fm-wake-lib.sh" "$w/home/state/.control-sm1.lock" ) &
  holder=$!
  while [ ! -f "$w/home/state/.control-sm1.lock/role" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -f "$w/home/state/.control-sm1.lock/role" ] || fail "the fixture never tagged the control lock"
  case "$age" in
    stale)
      stamp=$(( $(date +%s) - 600 ))
      touch -t "$(date -r "$stamp" +%Y%m%d%H%M.%S 2>/dev/null || date -d @"$stamp" +%Y%m%d%H%M.%S)" \
        "$w/home/state/.control-sm1.lock/role" || fail 'could not age the lifecycle hold'
      ;;
    unreadable) rm "$w/home/state/.control-sm1.lock/role" || fail 'could not remove the claim time' ;;
  esac

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" FM_TEST_BOT_LOG="$w/bot.log")
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true

  if [ "$age" = fresh ]; then
    assert_not_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1" \
      "a fresh lifecycle hold must not be an actionable diagnostic"
    [ ! -s "$w/home/state/.wake-queue" ] || fail 'a fresh lifecycle hold alerted main'
    [ ! -s "$w/bot.log" ] || fail 'a fresh lifecycle hold alerted bot:firstmate'
  else
    if [ "$age" = stale ]; then
      assert_contains "$out" 'a lifecycle action has held its control lock for' 'a stale hold must name its age'
    else
      assert_contains "$out" 'a lifecycle action holds its control lock for an unreadable time' 'an unreadable age must be named'
    fi
    assert_grep 'recovery unavailable: a lifecycle action' "$w/home/state/.wake-queue" 'an unsafe hold must alert main'
    [ ! -s "$w/bot.log" ] || fail 'recovery unavailable must alert main only, never bot:firstmate'
  fi
  [ ! -s "$log" ] || fail "a mate mid-lifecycle-action must never be killed or respawned: $(cat "$log")"
  [ ! -e "$w/home/state/.secondmate-liveness-sm1.lock" ] \
    || fail "a skipped mate must not leave its liveness lock behind"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")
  assert_contains "$(cat "$log")" "new-window" "once the control lock is released the dead mate is recovered as before"
  [ ! -e "$w/home/state/.control-sm1.lock" ] || fail "liveness must release the control lock it took"
  pass "sweep: $age lifecycle hold preserves the endpoint with bounded alert deferral"
}

test_sweep_preserves_an_interrupted_account_move() {
  local w fb tmuxfb log out
  w=$(new_world sweep-account-journal)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"
  printf 'v1\nphase=exited\naccount_number=5\n' > "$w/home/state/sm1.control-relaunch"
  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")
  assert_contains "$out" 'unfinished account move to cswap:5' 'liveness must name the interrupted move'
  [ ! -s "$log" ] || fail 'liveness replaced the interrupted account move instead of retaining its session/draft'
  printf 'v1\nphase=complete\naccount_number=5\n' > "$w/home/state/sm1.control-relaunch"
  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")
  assert_contains "$(cat "$log")" new-window 'a completed account move does not inhibit later liveness recovery'
  pass 'sweep: an interrupted account move survives loss of its caller and control lock'
}
test_sweep_preserves_an_interrupted_account_move

test_relaunch_waits_for_other_mates_relaunch_lock() {
  local w fb tmuxfb log out holder i=0 lock
  w=$(new_world sweep-relaunch-lock-held)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"
  lock="$w/home/state/.secondmate-relaunch.lock"

  ( STATE="$w/home/state" bash -c \
      '. "$1" && fm_lock_try_acquire "$2" && trap '\''fm_lock_release "$2"'\'' EXIT && sleep 5' \
      _ "$ROOT/bin/fm-wake-lib.sh" "$lock" ) &
  holder=$!
  while [ ! -e "$lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -e "$lock" ] || fail "the fixture never acquired the per-home relaunch lock"

  out=$(PATH="$tmuxfb:$fb:$BASE_PATH" FM_HOME="$w/home" FM_BACKEND=tmux \
    FM_ROOT="$ROOT" FM_TEST_PANE_CMD=zsh FM_TMUX_CALL_LOG="$log" \
    STATE="$w/home/state" bash -c '
      . "$1/bin/fm-secondmate-liveness-lib.sh"
      fm_secondmate_liveness_probe "$2" sm1 poll
      rc=0
      fm_secondmate_liveness_relaunch "$2" sm1 1 || rc=$?
      printf "rc=%s status=%s reason=%s\n" "$rc" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_REASON"
    ' _ "$ROOT" "$w/home/state/sm1.meta")
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true

  assert_contains "$out" "rc=1 status=skipped" \
    "a relaunch blocked on another mate must return a skipped failure"
  assert_contains "$out" "another secondmate relaunch still owns the per-home relaunch lock after 1s" \
    "a liveness relaunch must bound its lock wait by the spawn timeout"
  [ ! -e "$w/home/state/.secondmate-relaunch-sm1" ] \
    || fail "a relaunch blocked on another mate was counted as an attempt"
  [ ! -s "$log" ] || fail "a blocked relaunch touched the endpoint: $(cat "$log")"
  pass "relaunch: the spawn timeout bounds the lock wait before touching the endpoint"
}

test_sweep_refuses_relaunch_on_ledger_errors() {
  local w fb tmuxfb log out mode ledger word
  if [ "$(id -u)" -eq 0 ]; then
    pass "sweep: ledger permission errors skipped (root ignores file modes)"
    return 0
  fi
  for mode in 200 444; do
    case "$mode" in 200) word=unreadable ;; *) word=unwritable ;; esac
    w=$(new_world "sweep-ledger-$mode")
    add_sm_home "$w" sm1 firstmate:fm-sm1
    fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
    log="$w/calls.log"; : > "$log"
    ledger="$w/home/state/.secondmate-relaunch-sm1"
    : > "$ledger"
    chmod "$mode" "$ledger"

    out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")
    chmod 644 "$ledger"

    assert_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: skipped: relaunch ledger $ledger is $word" \
      "a mode-$mode relaunch ledger should skip the relaunch with its reason"
    [ ! -s "$log" ] || fail "a mode-$mode relaunch ledger still killed or spawned: $(cat "$log")"
    [ ! -s "$ledger" ] || fail "a mode-$mode ledger gained rows: $(cat "$ledger")"
  done
  pass "sweep: an unreadable or unwritable relaunch ledger refuses to kill or spawn"
}

test_sweep_leaves_alive_secondmate_untouched() {
  local w fb tmuxfb log out
  w=$(new_world sweep-alive)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" claude "$log")

  assert_not_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: already-live" \
    "an already-live secondmate should be handled silently"
  [ ! -s "$log" ] || fail "an already-live secondmate must never be killed or respawned: $(cat "$log")"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" claude "$log" FM_BOOTSTRAP_VERBOSE_FACTS=1)
  assert_contains "$out" "BOOTSTRAP_INFO: secondmate sm1 already live (backend=tmux)" \
    "verbose diagnostics should identify the already-live outcome"
  [ ! -s "$log" ] || fail "verbose reporting must not touch an already-live secondmate: $(cat "$log")"
  pass "sweep: an already-live secondmate is untouched and distinguishable in verbose diagnostics"
}

test_alert_refuses_unreadable_or_invalid_episode_marker() {
  local w mode out
  w=$(new_world alert-marker-refusal)
  for mode in unreadable invalid symlink; do
    printf 'escalated\n' > "$w/home/state/.secondmate-down-noted-sm1"
    case "$mode" in
      unreadable)
        [ "$(id -u)" -ne 0 ] || continue
        chmod 200 "$w/home/state/.secondmate-down-noted-sm1" ;;
      invalid) printf 'not-an-episode-state\n' > "$w/home/state/.secondmate-down-noted-sm1" ;;
      symlink)
        mv "$w/home/state/.secondmate-down-noted-sm1" "$w/marker-target"
        ln -s "$w/marker-target" "$w/home/state/.secondmate-down-noted-sm1" ;;
    esac
    out=$(STATE="$w/home/state" bash -c '
      . "$1/bin/fm-secondmate-liveness-lib.sh"
      rc=0; fm_secondmate_liveness_alert sm1 unavailable || rc=$?
      printf "rc=%s new=%s\n" "$rc" "$FM_SM_LIVE_ALERT_NEW"
    ' _ "$ROOT" 2>&1)
    chmod 600 "$w/home/state/.secondmate-down-noted-sm1"
    assert_contains "$out" 'rc=1 new=0' "$mode episode state must refuse an alert"
    assert_contains "$out" 'recovery alert marker' "$mode refusal must explain the guard"
    [ ! -s "$w/home/state/.wake-queue" ] || fail "$mode episode state duplicated an alert"
    rm -f "$w/home/state/.secondmate-down-noted-sm1"
  done
  pass 'episode alert: unreadable, invalid and symlink markers refuse without queueing'
}
test_alert_refuses_unreadable_or_invalid_episode_marker

# Public alert boundary: observe the bot transport and the owning main's queue.
test_recovery_failure_alerts_main_only() {
  local w fb out
  w=$(new_world bot-recovery)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(fm_fakebin "$w")
  cat > "$fb/orca" <<'SH'
#!/usr/bin/env bash
printf '%s' "$*" >> "$FM_TEST_BOT_LOG"
while [ "$#" -gt 0 ]; do
  if [ "$1" = --body-file ]; then cat "$2" >> "$FM_TEST_BOT_LOG"; break; fi
  shift
done
printf '\n' >> "$FM_TEST_BOT_LOG"
SH
  chmod +x "$fb/orca"
  out=$(PATH="$fb:$BASE_PATH" ORCA_CLI_COMMAND="$fb/orca" FM_TEST_BOT_LOG="$w/bot.log" STATE="$w/home/state" bash -c '
    . "$1/bin/fm-secondmate-liveness-lib.sh"
    fm_secondmate_liveness_alert sm1 "seat sm1 recovery failed: forced test failure" || exit
    fm_secondmate_liveness_alert sm1 "seat sm1 still down" || exit
  ' _ "$ROOT" 2>&1) || fail "alert failed: $out"
  [ ! -e "$w/bot.log" ] || fail "recovery unavailable must not mail bot:firstmate: $(cat "$w/bot.log")"
  [ "$(wc -l < "$w/home/state/.wake-queue" | tr -d ' ')" = 1 ] || fail 'main must hear once'
  assert_grep 'sm1 recovery failed: forced test failure' "$w/home/state/.wake-queue" 'main alert must name seat and reason'
  pass 'recovery failure reaches main once per episode and never bot:firstmate'
}
test_recovery_failure_alerts_main_only

# Send failures cannot mark delivery complete or disappear behind main's dedup.
test_bot_alert_retries_and_tells_main() {
  local w out notes
  w=$(new_world bot-retry)
  : > "$w/bot.log"
  # A regular file at state/inbox makes fm-inbox.sh note fail to save.
  printf 'blocked\n' > "$w/home/state/inbox"
  out=$(FM_TEST_BOT_LOG="$w/bot.log" STATE="$w/home/state" bash -c '
    . "$1/bin/fm-secondmate-liveness-lib.sh"
    fm_bot_alert secondmate-sm1 "TEST subject" "sm1 recovery failed" sm1 && exit 7
    fm_bot_alert secondmate-sm1 "TEST subject" "sm1 still down" sm1 && exit 8
    rm -f "$STATE/inbox"
    fm_bot_alert secondmate-sm1 "TEST subject" "sm1 still down" sm1 || exit
    fm_bot_alert secondmate-sm1 "TEST subject" "sm1 still down" sm1 || exit
  ' _ "$ROOT" 2>&1) || fail "retry failed: $out"
  [ ! -s "$w/bot.log" ] || fail "outage notes must not send to bot:firstmate: $(cat "$w/bot.log")"
  assert_contains "$(cat "$w/home/state/.wake-queue")" 'supervising-home inbox note failed' 'main must hear delivery failure'
  notes=$(find "$w/home/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
  [ "$notes" = 1 ] || fail "retry must save exactly one inbox note, got $notes: $out"
  pass 'failed inbox delivery retries now and on later checks, with one failure notice to main'
}
test_bot_alert_retries_and_tells_main

# A saved note is replayed by request id, not posted twice.
test_bot_alert_replays_a_saved_note() {
  local w out notes
  w=$(new_world bot-replay)
  : > "$w/bot.log"
  out=$(FM_TEST_BOT_LOG="$w/bot.log" STATE="$w/home/state" bash -c '
    . "$1/bin/fm-bot-alert-lib.sh"
    fm_bot_alert lost-pin-test "TEST lost pin" "TEST shared sender" || exit
    fm_bot_alert lost-pin-test "TEST lost pin" "TEST shared sender" || exit
  ' _ "$ROOT" 2>&1) || fail "note replay failed: $out"
  [ ! -s "$w/bot.log" ] || fail "outage notes must not send to bot:firstmate: $(cat "$w/bot.log")"
  notes=$(find "$w/home/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
  [ "$notes" = 1 ] || fail "request-id replay duplicated the inbox note: $notes"
  pass 'shared sender posts one supervising-home note per episode'
}
test_bot_alert_replays_a_saved_note

test_bot_alert_refuses_a_remote_parent_as_main() {
  local w out notes
  w=$(new_world bot-remote)
  : > "$w/bot.log"
  printf 'schema=fm-secondmate-parent.v1\nroute=remote\n' > "$w/home/.fm-secondmate-parent"
  out=$(FM_TEST_BOT_LOG="$w/bot.log" STATE="$w/home/state" bash -c '
    . "$1/bin/fm-bot-alert-lib.sh"
    fm_bot_alert remote-parent "TEST remote" "must not count as main" && exit 7
    exit 0
  ' _ "$ROOT" 2>&1) || fail "remote parent alert failed closed incorrectly: $out"
  notes=$(find "$w/home/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
  [ "$notes" = 0 ] || fail "remote parent must not save a local note as delivery: $notes"
  [ ! -e "$w/home/state/.bot-alert-remote-parent/sent" ] \
    || fail "remote parent must not mark delivery complete"
  assert_contains "$(cat "$w/home/state/.wake-queue")" 'supervising-home inbox note failed' \
    'remote parent must leave a durable retry notice'
  [ ! -s "$w/bot.log" ] || fail "remote parent must not send to bot:firstmate: $(cat "$w/bot.log")"
  pass 'a remote parent is not treated as a local supervising-home delivery'
}
test_bot_alert_refuses_a_remote_parent_as_main

test_bot_alert_refuses_an_unusable_local_parent() {
  local w out notes
  w=$(new_world bot-missing-parent)
  : > "$w/bot.log"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$w/gone-parent" \
    > "$w/home/.fm-secondmate-parent"
  out=$(FM_TEST_BOT_LOG="$w/bot.log" STATE="$w/home/state" bash -c '
    . "$1/bin/fm-bot-alert-lib.sh"
    fm_bot_alert missing-parent "TEST missing" "must not count as main" && exit 7
    exit 0
  ' _ "$ROOT" 2>&1) || fail "unusable local parent alert failed closed incorrectly: $out"
  notes=$(find "$w/home/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
  [ "$notes" = 0 ] || fail "unusable local parent must not save a child note as delivery: $notes"
  [ ! -e "$w/home/state/.bot-alert-missing-parent/sent" ] \
    || fail "unusable local parent must not mark delivery complete"
  assert_contains "$(cat "$w/home/state/.wake-queue")" 'supervising-home inbox note failed' \
    'unusable local parent must leave a durable retry notice'
  [ ! -s "$w/bot.log" ] || fail "unusable local parent must not send to bot:firstmate: $(cat "$w/bot.log")"
  pass 'an unusable local parent is not treated as a local supervising-home delivery'
}
test_bot_alert_refuses_an_unusable_local_parent

test_bot_alert_refuses_a_dangling_parent_symlink() {
  local w out notes
  w=$(new_world bot-dangling-parent)
  : > "$w/bot.log"
  ln -s "$w/gone-parent-record" "$w/home/.fm-secondmate-parent"
  out=$(FM_TEST_BOT_LOG="$w/bot.log" STATE="$w/home/state" bash -c '
    . "$1/bin/fm-bot-alert-lib.sh"
    fm_bot_alert dangling-parent "TEST dangling" "must not count as main" && exit 7
    exit 0
  ' _ "$ROOT" 2>&1) || fail "dangling parent symlink alert failed closed incorrectly: $out"
  notes=$(find "$w/home/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
  [ "$notes" = 0 ] || fail "dangling parent symlink must not save a child note as delivery: $notes"
  [ ! -e "$w/home/state/.bot-alert-dangling-parent/sent" ] \
    || fail "dangling parent symlink must not mark delivery complete"
  assert_contains "$(cat "$w/home/state/.wake-queue")" 'supervising-home inbox note failed' \
    'dangling parent symlink must leave a durable retry notice'
  [ ! -s "$w/bot.log" ] || fail "dangling parent symlink must not send to bot:firstmate: $(cat "$w/bot.log")"
  pass 'a dangling parent symlink is not treated as a local supervising-home delivery'
}
test_bot_alert_refuses_a_dangling_parent_symlink

# Recovery retires delivery state, not the undelivered message. Test both a
# healthy-only retry and a new outage arriving while the old note is pending.
# shellcheck disable=SC2030 # Exported locals deliberately stay in this test's subshell.
test_pending_bot_alert_survives_recovery() (
  local w mode STATE FM_TEST_BOT_LOG notes bodies
  for mode in healthy-only next-outage; do
    w=$(new_world "pending-$mode")
    export STATE="$w/home/state" FM_TEST_BOT_LOG="$w/bot.log"
    : > "$FM_TEST_BOT_LOG"
    printf 'blocked\n' > "$STATE/inbox" || exit
    . "$ROOT/bin/fm-secondmate-liveness-lib.sh"
    fm_bot_alert secondmate-sm1 'TEST subject' 'original outage reason' sm1 && fail 'unavailable inbox must fail'
    fm_secondmate_liveness_healthy sm1 || fail 'positive recovery must rearm'
    rm -f "$STATE/inbox" || exit
    if [ "$mode" = healthy-only ]; then
      touch "$STATE/.secondmate-stopped-sm1" || exit
      fm_bot_alert_retry_pending || exit
      notes=$(find "$STATE/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
      [ "$notes" = 0 ] || fail 'retired note ignored captain stop'
      rm "$STATE/.secondmate-stopped-sm1" || exit
      fm_bot_alert_retry_pending || exit
      fm_bot_alert_retry_pending || exit
      notes=$(find "$STATE/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
      [ "$notes" = 1 ] || fail "healthy-only retry lost or duplicated the note: $notes"
    else
      fm_bot_alert secondmate-sm1 'TEST subject' 'new outage reason' sm1 || exit
      fm_bot_alert secondmate-sm1 'TEST subject' 'new outage still down' sm1 || exit
      notes=$(find "$STATE/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
      [ "$notes" = 2 ] || fail "pending recovery conflated old and new outages: $notes"
      bodies=$(cat "$STATE"/inbox/*.note)
      assert_contains "$bodies" 'new outage reason' 'new episode must deliver independently'
    fi
    bodies=$(cat "$STATE"/inbox/*.note)
    assert_contains "$bodies" 'original outage reason' 'healthy cleanup must not drop pending notes'
    [ ! -s "$FM_TEST_BOT_LOG" ] || fail "pending notes must not send to bot:firstmate: $(cat "$FM_TEST_BOT_LOG")"
  done
  pass 'pending alerts survive recovery, defer while stopped, and deliver independently of a new outage'
)
test_pending_bot_alert_survives_recovery

test_bot_alert_clear_does_not_recreate_a_retired_home() {
  local w out
  w=$(new_world bot-clear-retired)
  out=$(STATE="$w/retired-home/state" bash -c '
    . "$1/bin/fm-bot-alert-lib.sh"
    fm_bot_alert_clear secondmate-retired || exit
    [ ! -e "$STATE" ] || exit 41
  ' _ "$ROOT" 2>&1) || fail "episode cleanup recreated a retired home: $out"
  pass 'clearing an absent bot episode does not recreate a retired home'
}
test_bot_alert_clear_does_not_recreate_a_retired_home

test_stopped_seat_stays_silent_and_healthy_probe_rearms_main() {
  local w fb out
  w=$(new_world bot-stop-rearm)
  fb=$(fm_fakebin "$w")
  cat > "$fb/orca" <<'SH'
#!/usr/bin/env bash
printf 'delivered\n' >> "$FM_TEST_BOT_LOG"
SH
  chmod +x "$fb/orca"
  out=$(PATH="$fb:$BASE_PATH" ORCA_CLI_COMMAND="$fb/orca" FM_TEST_BOT_LOG="$w/bot.log" STATE="$w/home/state" bash -c '
    . "$1/bin/fm-secondmate-liveness-lib.sh"
    touch "$STATE/.secondmate-stopped-sm1"
    fm_secondmate_liveness_alert sm1 "deliberately stopped" || exit
    [ ! -e "$FM_TEST_BOT_LOG" ] || exit 41
    [ ! -e "$STATE/.wake-queue" ] || exit 42
    rm "$STATE/.secondmate-stopped-sm1"
    fm_secondmate_liveness_alert sm1 "recovery failed" || exit
    fm_secondmate_liveness_healthy sm1 || exit
    fm_secondmate_liveness_alert sm1 "new recovery failure" || exit
  ' _ "$ROOT" 2>&1) || fail "stop/rearm failed: $out"
  [ ! -e "$w/bot.log" ] || fail 'recovery unavailable must not mail bot:firstmate'
  [ "$(wc -l < "$w/home/state/.wake-queue" | tr -d ' ')" = 2 ] || fail 'positive recovery did not rearm the main episode'
  pass 'deliberately stopped seats send nothing; positive recovery rearms the main alert'
}
test_stopped_seat_stays_silent_and_healthy_probe_rearms_main

# A clock shim reports an actual contended-lock helper sleeping, rather than
# assuming an arbitrary delay was long enough to reach the old guard.
# shellcheck disable=SC2030,SC2031 # Each case intentionally isolates its exported locals.
test_stop_during_alert_lock_waits() (
  local w scope STATE FM_TEST_BOT_LOG FM_TEST_LOCK FM_TEST_WAITING FM_TEST_LOCK_SCOPE lock child ready notes _
  for scope in main bot wake notice-rejected notice-retry; do
    (
      w=$(new_world "stop-wait-$scope")
      export STATE="$w/home/state" FM_TEST_BOT_LOG="$w/mail"
      : > "$FM_TEST_BOT_LOG"
      mkdir -p "$w/bin" || exit
      # shellcheck disable=SC2016 # Probe the sleeping helper's own parent and lock.
      printf '%s\n' '#!/usr/bin/env bash' \
        'case "$FM_TEST_LOCK_SCOPE" in wake|notice-*) touch "$FM_TEST_WAITING" ;; *) case "$(ps -o args= -p "$PPID")" in *"$FM_TEST_LOCK"*) touch "$FM_TEST_WAITING" ;; esac ;; esac' \
        'exec /bin/sleep "$@"' > "$w/bin/sleep" || exit
      chmod +x "$w/bin/sleep" || exit
      . "$ROOT/bin/fm-secondmate-liveness-lib.sh"
      fm_sm_live_require_locks || exit
      case "$scope" in
        notice-*) printf 'blocked\n' > "$STATE/inbox" || exit ;;
      esac
      case "$scope" in
        bot) lock="$STATE/.bot-alert-secondmate-sm1.lock" ;;
        wake|notice-*) lock="$FM_WAKE_QUEUE_LOCK" ;;
        *) lock="$STATE/.secondmate-alert-sm1.lock" ;;
      esac
      fm_lock_acquire_wait_bounded "$lock" 5 || exit
      export FM_TEST_LOCK="$lock" FM_TEST_WAITING="$w/waiting" FM_TEST_LOCK_SCOPE="$scope"
      case "$scope" in
        bot|notice-*) PATH="$w/bin:$PATH" fm_bot_alert secondmate-sm1 'forced failure' 'forced failure' sm1 > "$w/child.log" 2>&1 & child=$! ;;
        *) PATH="$w/bin:$PATH" fm_secondmate_liveness_alert sm1 'forced failure' > "$w/child.log" 2>&1 & child=$! ;;
      esac
      ready=0
      for _ in $(seq 1 300); do
        if [ -e "$w/waiting" ]; then ready=1; break; fi
        /bin/sleep 0.01 || exit
      done
      if [ "$ready" != 1 ]; then
        fm_lock_release "$lock" || true
        wait "$child" || true
        fail "did not observe contended $scope alert lock"
      fi
      touch "$STATE/.secondmate-stopped-sm1" || exit
      fm_lock_release "$lock" || exit
      wait "$child" || fail "stopped $scope alert failed"
      if [ "$scope" != bot ]; then
        [ ! -s "$STATE/.wake-queue" ] || fail 'main alerted after a stop during contention'
      fi
      if [ "$scope" = notice-retry ]; then
        rm -f "$STATE/inbox" "$STATE/.secondmate-stopped-sm1" || exit
        fm_bot_alert secondmate-sm1 'forced failure' 'forced failure' sm1 || exit
        notes=$(find "$STATE/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
        [ "$notes" = 1 ] || fail "stop during notice discarded the pending inbox note: $notes"
      else
        notes=$(find "$STATE/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
        [ "$notes" = 0 ] || fail "inbox noted after a stop during $scope contention"
      fi
      [ ! -s "$FM_TEST_BOT_LOG" ] || fail "bot:firstmate mailed after a stop during $scope contention"
    ) || exit
  done
  pass 'all alert and failed-delivery notice locks recheck stop; a withheld notice still delivers later'
)
test_stop_during_alert_lock_waits

test_bootstrap_failed_recovery_alerts_main_only() {
  local w fb tmuxfb out log ORCA_CLI_COMMAND=false
  export ORCA_CLI_COMMAND
  w=$(new_world bot-bootstrap-failure)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"
  cat > "$fb/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_BOT_LOG"
SH
  chmod +x "$fb/orca-ide"
  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" \
    FM_TEST_FAIL_NEW_WINDOW=1 FM_TEST_BOT_LOG="$w/bot.log")
  assert_contains "$out" 'respawn failed' 'the scratch recovery attempt must really fail'
  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" \
    FM_TEST_FAIL_NEW_WINDOW=1 FM_TEST_BOT_LOG="$w/bot.log")
  [ ! -e "$w/bot.log" ] || fail "bootstrap recovery failure must not mail bot:firstmate: $(cat "$w/bot.log")"
  [ "$(grep -c 'recovery unavailable' "$w/home/state/.wake-queue")" = 1 ] || fail 'bootstrap must alert main once across repeated sweeps'
  pass 'bootstrap failed recovery alerts main once across repeated sweeps and never bot:firstmate'
}
test_bootstrap_failed_recovery_alerts_main_only

test_sweep_leaves_captain_stopped_secondmate_down() {
  local w fb tmuxfb log out marker held stop reason
  for stop in modern legacy auto; do
    marker=.secondmate-relaunch-bound-sm1
    held='stopped by captain'; reason=captain
    [ "$stop" != modern ] || marker=.secondmate-stopped-sm1
    [ "$stop" != auto ] || { held='auto-relaunch parked'; reason=dead; }
    w=$(new_world "sweep-stopped-$stop")
    add_sm_home "$w" sm1 firstmate:fm-sm1
    # Any mate id is held, not a fixed list: a second, mixed-case id whose
    # endpoint reads missing would otherwise be relaunched.
    add_sm_home "$w" slowGP-pm firstmate:fm-slowGP-pm
    fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
    log="$w/calls.log"; : > "$log"
    printf '%s\t%s\n' "$(date +%s)" "$reason" > "$w/home/state/$marker"
    printf '%s\t%s\n' "$(date +%s)" "$reason" > "$w/home/state/${marker%sm1}slowGP-pm"

    out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")
    [ ! -s "$log" ] || fail "a mate held by $marker was killed or relaunched: $(cat "$log")"
    assert_not_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1" "a mate held by $marker should stay silent by default"
    assert_not_contains "$out" "$held" "a mate held by $marker should stay silent by default"
    [ ! -e "$w/home/state/.secondmate-relaunch-sm1" ] || fail "a mate held by $marker gained a relaunch attempt"
    if [ "$stop" != auto ]; then
      [ ! -e "$w/home/state/.secondmate-down-noted-sm1" ] || fail "a captain-stopped mate gained a down note"
    else
      [ "$(grep -c 'secondmate-recovery-sm1-' "$w/home/state/.wake-queue")" -eq 1 ] \
        || fail "a legacy auto-relaunch park must alert main once"
    fi

    out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" FM_BOOTSTRAP_VERBOSE_FACTS=1)
    [ "$(printf '%s\n' "$out" | grep -cF "BOOTSTRAP_INFO: secondmate sm1 $held; not relaunched")" -eq 1 ] \
      || fail "verbose diagnostics should give one '$held' line for a mate held by $marker: $out"
    assert_not_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1" \
      "verbose diagnostics should add no liveness diagnostic for a mate held by $marker"
    assert_contains "$out" "BOOTSTRAP_INFO: secondmate slowGP-pm $held; not relaunched" \
      "a second mate held by its own $marker was not held"
    [ ! -s "$log" ] || fail "verbose reporting touched a mate held by $marker: $(cat "$log")"
  done
  pass "sweep: a captain-stopped mate, or one behind a legacy bound marker, is never relaunched"
}

test_ordinary_spawn_wakes_a_captain_stopped_secondmate() {
  local w fb tmuxfb log out
  w=$(new_world wake-stopped)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"
  printf '%s\tcaptain\n' "$(date +%s)" > "$w/home/state/.secondmate-stopped-sm1"
  printf '%s\tdead\n' "$(date +%s)" > "$w/home/state/.secondmate-relaunch-bound-sm1"

  out=$(PATH="$tmuxfb:$fb:$BASE_PATH" TMUX='' FM_BACKEND=tmux FM_HOME="$w/home" \
    FM_TEST_PANE_CMD=missing FM_TMUX_CALL_LOG="$log" \
    "$ROOT/bin/fm-spawn.sh" sm1 --secondmate 2>&1) || fail "the ordinary spawn did not wake the stopped mate: $out"
  [ ! -e "$w/home/state/.secondmate-stopped-sm1" ] || fail "waking the mate left its captain-stop record"
  [ ! -e "$w/home/state/.secondmate-relaunch-bound-sm1" ] || fail "waking the mate left a legacy park marker holding it down"
  assert_contains "$(cat "$log")" "new-window" "the ordinary spawn did not relaunch the stopped mate"

  # Back to the fixture's single recorded window, now holding a dead agent.
  : > "$log"; rm -f "$log.windows" "$log.killed"
  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")
  assert_contains "$(cat "$log")" "new-window" "a woken mate did not rejoin the liveness guarantee"
  pass "wake: the ordinary spawn clears the captain stop and the mate rejoins liveness"
}

test_sweep_respawns_authoritatively_missing_pi_secondmate() {
  local w fb tmuxfb log out
  w=$(new_world sweep-missing-pi)
  add_sm_home "$w" sm1 firstmate:fm-sm1 pi
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" missing "$log")

  assert_not_contains "$out" "SECONDMATE_LIVENESS:" "a successful missing-window recovery should stay silent by default"
  assert_contains "$(cat "$log")" "new-window" "an authoritatively missing Pi secondmate should be relaunched"
  assert_not_contains "$(cat "$log")" "kill-window" "an absent window should not need a destructive pre-kill"
  pass "sweep: an authoritatively missing Pi secondmate window is relaunched"
}

test_sweep_respawns_authoritatively_missing_pi_signed_secondmate() {
  local w fb tmuxfb log out
  w=$(new_world sweep-missing-pi-signed)
  printf '%s\n' pi-signed > "$w/home/config/secondmate-harness"
  add_sm_home "$w" sm1 firstmate:fm-sm1 pi-signed
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" missing "$log")

  assert_not_contains "$out" "unverified for recovery" \
    "a recorded pi-signed secondmate should be verified for recovery"
  assert_contains "$(cat "$log")" "new-window" \
    "an authoritatively missing pi-signed secondmate should be relaunched"
  assert_not_contains "$(cat "$log")" "kill-window" \
    "an absent pi-signed window should not need a destructive pre-kill"
  pass "sweep: an authoritatively missing pi-signed secondmate window is relaunched"
}

test_sweep_never_acts_on_ambiguous_existing_process() {
  local w fb tmuxfb log out
  w=$(new_world sweep-ambiguous)
  add_sm_home "$w" sm1 firstmate:fm-sm1 pi
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" node "$log")

  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: skipped: existing endpoint has ambiguous agent process" \
    "an existing Pi-shaped node process should be reported as ambiguous"
  [ ! -s "$log" ] || fail "an ambiguous existing process must never trigger kill or relaunch: $(cat "$log")"
  pass "sweep: an existing ambiguous Pi process prevents duplicate recovery"
}

test_sweep_never_acts_on_transient_unreadability() {
  local w fb tmuxfb log out
  w=$(new_world sweep-unreadable)
  add_sm_home "$w" sm1 firstmate:fm-sm1 pi
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" unreadable "$log")

  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: skipped: endpoint probe unreadable" \
    "a transiently unreadable target should be distinguished from an absent one"
  [ ! -s "$log" ] || fail "an unreadable target must never trigger kill or relaunch: $(cat "$log")"
  pass "sweep: transient target unreadability never licenses recovery"
}

test_sweep_reports_missing_endpoint_relaunch_failure() {
  local w fb tmuxfb log out
  w=$(new_world sweep-missing-failure)
  add_sm_home "$w" sm1 firstmate:fm-sm1 pi
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" missing "$log" FM_TEST_FAIL_NEW_WINDOW=1)

  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: respawn failed after recorded endpoint confidently missing" \
    "a failed missing-endpoint relaunch should retain its authorizing cause"
  pass "sweep: failed relaunch diagnostics distinguish a confidently missing endpoint"
}

test_sweep_never_acts_on_unverified_harness_dead_reading() {
  local w fb tmuxfb log out
  w=$(new_world sweep-unverified-harness)
  add_sm_home "$w" sm1 firstmate:fm-sm1 custom-agent
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")

  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate sm1: skipped: recorded harness 'custom-agent' is unverified for recovery" \
    "an unverified harness should not let a dead endpoint become actionable"
  [ ! -s "$log" ] || fail "an unverified harness must never trigger kill or relaunch: $(cat "$log")"
  [ "$(grep -c 'secondmate-recovery-sm1-' "$w/home/state/.wake-queue")" -eq 1 ] \
    || fail "an unverified harness must alert main once"
  run_bootstrap "$tmuxfb:$fb" "$w/home" node "$log" >/dev/null
  [ "$(grep -c 'secondmate-recovery-sm1-' "$w/home/state/.wake-queue")" -eq 1 ] \
    || fail "a changed skip reason must not create another alert"
  run_bootstrap "$tmuxfb:$fb" "$w/home" claude "$log" >/dev/null
  run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" >/dev/null
  [ "$(grep -c 'secondmate-recovery-sm1-' "$w/home/state/.wake-queue")" -eq 2 ] \
    || fail "a positive live probe must rearm the next recovery alert"
  [ ! -s "$log" ] || fail "refusal alerts must not touch endpoints"
  pass "sweep: an unverified harness blocks recovery and alerts once until health returns"
}

test_sweep_converges_no_retouch_once_alive() {
  local w fb tmuxfb log out1 out2
  w=$(new_world sweep-idempotent)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  # Round 1: dead -> respawned silently (kill + new-window logged).
  out1=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")
  assert_not_contains "$out1" "SECONDMATE_LIVENESS: secondmate sm1: respawned" "round 1 should handle the successful respawn silently"
  [ -s "$log" ] || fail "round 1 should have logged the kill+respawn window operations"

  # Round 2: the (now-respawned) secondmate is genuinely alive - a second
  # sweep must converge to a pure no-op, not respawn again.
  : > "$log"
  out2=$(run_bootstrap "$tmuxfb:$fb" "$w/home" claude "$log")
  assert_not_contains "$out2" "SECONDMATE_LIVENESS: secondmate sm1: already-live" "round 2 should handle the already-live secondmate silently"
  [ ! -s "$log" ] || fail "round 2 must not re-kill or re-respawn an already-live secondmate: $(cat "$log")"
  pass "sweep: idempotent by construction - a live secondmate is never re-touched on a later run"
}

test_sweep_skipped_under_detect_only() {
  local w fb tmuxfb log out
  w=$(new_world sweep-detect-only)
  add_sm_home "$w" sm1 firstmate:fm-sm1
  mkdir -p "$w/home/config"
  printf 'codex\n' > "$w/home/config/crew-harness"
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log" FM_BOOTSTRAP_DETECT_ONLY=1)

  assert_not_contains "$out" "CREW_HARNESS_OVERRIDE:" \
    "detect-only should keep routine harness facts silent"
  assert_not_contains "$out" "SECONDMATE_LIVENESS:" \
    "the read-only detect-only path must never run the mutating liveness sweep"
  [ ! -s "$log" ] || fail "detect-only must never touch any endpoint: $(cat "$log")"
  pass "sweep: skipped entirely under FM_BOOTSTRAP_DETECT_ONLY=1, exactly like the other mutating sweeps"
}

test_sweep_noop_with_no_secondmate_meta() {
  local w fb tmuxfb log out
  w=$(new_world sweep-no-secondmates)
  # No add_sm_home call and no pending mail: this empty home has neither
  # endpoint work nor a delivery backlog.
  fb=$(make_toolchain "$w"); tmuxfb=$(make_liveness_tmux "$w")
  log="$w/calls.log"; : > "$log"

  out=$(run_bootstrap "$tmuxfb:$fb" "$w/home" zsh "$log")

  assert_not_contains "$out" "SECONDMATE_LIVENESS:" \
    "with no secondmate metadata or pending mail, the sweep must print nothing"
  [ ! -s "$log" ] || fail "with no secondmate meta, no endpoint should ever be touched: $(cat "$log")"
  pass "sweep: an empty home without secondmate metadata or pending mail is silent"
}

# --- library level: the watcher's poll-mode remote probe ---------------------
# bin/fm-secondmate-liveness-lib.sh's `poll` mode is the read-only probe the
# watcher tick runs per cadence: one remote `state` call (with one 1s-delayed
# confirmation retry on ssh exit 255), `dead` and `missing` alone authorize
# relaunch, and transport failure (ssh exit 255) is never evidence of death. Full-mode remote readiness repair and route
# revalidation remain the startup sweep's own behavior, covered by the sweep
# tests above and tests/fm-remote-secondmate-lifecycle-e2e.test.sh.

# make_remote_probe_world <name>: a parent home carrying one remote-route
# secondmate meta plus a fake ssh that logs every call and answers with
# FM_FAKE_REMOTE_REPLY on FM_FAKE_REMOTE_RC.
make_remote_probe_world() {
  local name=$1 w fakebin
  w="$TMP_ROOT/$name"
  fakebin=$(fm_fakebin "$w")
  mkdir -p "$w/home/state" "$w/home/data" "$w/home/config"
  cat > "$w/home/state/rsm1.meta" <<EOF
window=remote:rsm1
kind=secondmate
harness=claude
remote_host=lab-host
remote_backend=herdr
remote_herdr_session=fm-remote
remote_target=fm-remote:w1:p1
home=/remote/rsm1-home
EOF
  cat > "$w/home/data/secondmates.md" <<EOF
- rsm1 - Remote mate (host: lab-host; root: /remote/root; home: /remote/rsm1-home; scope: remote work; projects: alpha; added 2026-01-01)
EOF
  cat > "$fakebin/ssh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FM_FAKE_SSH_LOG:?}"
[ -z "${FM_FAKE_REMOTE_REPLY:-}" ] || printf '%s\n' "$FM_FAKE_REMOTE_REPLY"
exit "${FM_FAKE_REMOTE_RC:-0}"
SH
  chmod +x "$fakebin/ssh"
  printf '%s\n' "$w"
}

# probe_remote <w> <mode> [env...] -> "<status>|<state>|<kill>|<cause>|<where>|<reason>"
probe_remote() {
  local w=$1 mode=$2; shift 2
  # shellcheck disable=SC2016 # positional params expand in the child shell.
  env STATE="$w/home/state" FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" \
    FM_SSH_BIN="$w/fakebin/ssh" FM_FAKE_SSH_LOG="$w/ssh.log" "$@" \
    bash -c '
      . "$0/bin/fm-secondmate-liveness-lib.sh"
      fm_secondmate_liveness_probe "$1" rsm1 "$2"
      printf "%s|%s|%s|%s|%s|%s\n" \
        "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_STATE" "$FM_SM_LIVE_KILL" \
        "$FM_SM_LIVE_CAUSE" "$FM_SM_LIVE_WHERE" "$FM_SM_LIVE_REASON"
    ' "$ROOT" "$w/home/state/rsm1.meta" "$mode"
}

test_remote_poll_probe_maps_states() {
  local w out
  w=$(make_remote_probe_world probe-states)

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_REPLY=dead)
  [ "$out" = 'relaunchable|dead|0|remote endpoint dead on its configured host|host=lab-host|' ] \
    || fail "a dead remote reply should authorize relaunch on its own host, got: $out"

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_REPLY=missing)
  [ "$out" = 'relaunchable|missing|0|remote endpoint missing on its configured host|host=lab-host|' ] \
    || fail "a missing remote reply should authorize relaunch on its own host, got: $out"

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_REPLY=alive)
  [ "$out" = 'alive|alive|0|||' ] || fail "an alive remote reply should be a quiet no-op, got: $out"

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_REPLY=ambiguous)
  [ "$out" = 'skipped|ambiguous|0|||remote endpoint state is ambiguous on lab-host' ] \
    || fail "an ambiguous remote reply must preserve the endpoint, got: $out"

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_REPLY=unverified)
  [ "$out" = 'skipped|unverified|0|||remote endpoint state is unverified on lab-host' ] \
    || fail "an unverified remote reply must preserve the endpoint, got: $out"

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_REPLY=bogus)
  [ "$out" = 'skipped|bogus|0|||remote endpoint returned an invalid state' ] \
    || fail "an invalid remote reply must preserve the endpoint, got: $out"

  [ "$(wc -l < "$w/ssh.log" | tr -d ' ')" -eq 6 ] \
    || fail "each healthy poll-mode probe should spend one remote state call: $(cat "$w/ssh.log")"
  pass "poll probe: remote states map to the same contract as local, one call each"
}

test_remote_orca_poll_never_relaunches_onto_herdr() {
  local w out
  w=$(make_remote_probe_world probe-orca)
  cat > "$w/home/state/rsm1.meta" <<EOF
window=remote:rsm1
kind=secondmate
harness=claude
remote_host=lab-host
remote_backend=orca
remote_orca_environment=lab-host
remote_orca_agent=orca_session_id:deadbeef-0000-0000-0000-000000000001
remote_target=orca_session_id:deadbeef-0000-0000-0000-000000000001
home=/remote/rsm1-home
EOF

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_REPLY=dead)
  case "$out" in
    relaunchable\|*) fail "a dead Orca remote endpoint must not authorize a Herdr relaunch, got: $out" ;;
  esac
  printf '%s' "$out" | grep -F 'not relaunched onto Herdr' >/dev/null \
    || fail "a dead Orca remote probe must name the Herdr skip, got: $out"

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_REPLY=ambiguous)
  [ "$out" = 'skipped|ambiguous|0|||remote endpoint state is ambiguous on lab-host' ] \
    || fail "an ambiguous Orca remote must remain unhealthy so it cannot rearm alerts, got: $out"
  pass "poll probe: an Orca remote secondmate is never relaunched onto Herdr"
}

test_remote_orca_full_probe_accepts_orca_route() {
  local w out
  w=$(make_remote_probe_world probe-orca-full)
  cat > "$w/home/state/rsm1.meta" <<EOF
window=remote:rsm1
kind=secondmate
harness=claude
remote_host=lab-host
remote_backend=orca
remote_orca_environment=lab-host
remote_orca_agent=orca_session_id:deadbeef-0000-0000-0000-000000000001
remote_target=orca_session_id:deadbeef-0000-0000-0000-000000000001
home=/remote/rsm1-home
EOF
  cat > "$w/fakebin/ssh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FM_FAKE_SSH_LOG:?}"
case "$*" in
  *fm-remote-doctor.sh*) printf 'ok: remote second-mate readiness confirmed on this host\n'; exit 0 ;;
esac
# fm-on encodes the host-local argv, so this stub cannot match `route` on
# the wire. A route block plus a trailing state word serves both calls:
# probe takes tail -1 as agent state, and the full-mode route parser reads
# backend= from the same output.
printf 'schema=fm-remote-secondmate-control.v1\nbackend=orca\ntarget=orca_session_id:deadbeef-0000-0000-0000-000000000001\norca_agent=orca_session_id:deadbeef-0000-0000-0000-000000000001\nharness=claude\nmodel=\neffort=\n'
[ -z "${FM_FAKE_REMOTE_REPLY:-}" ] || printf '%s\n' "$FM_FAKE_REMOTE_REPLY"
exit "${FM_FAKE_REMOTE_RC:-0}"
SH
  chmod +x "$w/fakebin/ssh"

  out=$(probe_remote "$w" full FM_FAKE_REMOTE_REPLY=alive)
  [ "$out" = 'alive|alive|0|||' ] \
    || fail "full probe must accept an alive Orca remote route, got: $out"
  printf '%s' "$out" | grep -F "migrate or retire" >/dev/null \
    && fail "an Orca remote route must not be classified as a Herdr migration, got: $out"
  pass "full probe: an Orca remote route is accepted, not migrated onto Herdr"
}

test_remote_poll_probe_unreachable_preserves_route() {
  local w out
  w=$(make_remote_probe_world probe-unreachable)

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_RC=255)
  [ "$out" = 'skipped|unknown|0|||remote host unavailable or endpoint state unknown; route preserved on lab-host' ] \
    || fail "ssh exit 255 must never read as a dead endpoint, got: $out"

  out=$(probe_remote "$w" poll FM_FAKE_REMOTE_RC=1)
  [ "$out" = 'skipped|unknown|0|||remote endpoint probe unreadable on lab-host' ] \
    || fail "a non-transport remote probe failure must stay inconclusive, got: $out"
  pass "poll probe: unreachable or inconclusive remote reads preserve the route"
}

# Nine homes on one down host used to cost nine connect timeouts in a row and
# held the watcher past its beat grace. Within one pass, one confirmed
# transport failure (initial attempt + 1 retry) answers for every other mate on
# that host; another host is still asked.
test_remote_probe_asks_a_down_host_once_per_pass() {
  local w out
  w=$(make_remote_probe_world probe-down-host-once)
  sed 's/rsm1/rsm2/g' "$w/home/state/rsm1.meta" > "$w/home/state/rsm2.meta"
  sed 's/rsm1/rsm3/g; s/lab-host/other-host/g' "$w/home/state/rsm1.meta" > "$w/home/state/rsm3.meta"
  cat >> "$w/home/data/secondmates.md" <<EOF
- rsm2 - Remote mate (host: lab-host; root: /remote/root; home: /remote/rsm2-home; scope: remote work; projects: alpha; added 2026-01-01)
- rsm3 - Remote mate (host: other-host; root: /remote/root; home: /remote/rsm3-home; scope: remote work; projects: alpha; added 2026-01-01)
EOF
  # shellcheck disable=SC2016 # positional params expand in the child shell.
  out=$(env STATE="$w/home/state" FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" \
    FM_SSH_BIN="$w/fakebin/ssh" FM_FAKE_SSH_LOG="$w/ssh.log" FM_FAKE_REMOTE_RC=255 \
    bash -c '
      . "$0/bin/fm-secondmate-liveness-lib.sh"
      for id in rsm1 rsm2 rsm3; do
        fm_secondmate_liveness_probe "$1/$id.meta" "$id" poll
        printf "%s|%s|%s\n" "$id" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_REASON"
      done
    ' "$ROOT" "$w/home/state")
  [ "$(grep -c 'lab-host' "$w/ssh.log")" -eq 2 ] \
    || fail "a down host must be asked at most twice (initial + 1 retry) per pass, not per mate, got: $(cat "$w/ssh.log")"
  [ "$(grep -c 'other-host' "$w/ssh.log")" -eq 2 ] \
    || fail "a different down host must still be asked (initial + 1 retry), got: $(cat "$w/ssh.log")"
  printf '%s\n' "$out" | grep -Fx 'rsm2|skipped|remote host unavailable earlier in this pass; route preserved on lab-host' >/dev/null \
    || fail "the second mate on a down host must be skipped with its route preserved, got: $out"
  pass "probe: a down host is bounded to initial + 1 retry per pass, not once per mate"
}

# install_decoded_remote_ssh <fakebin-ssh-path> <<'SH': shared stub that
# increments FM_FAKE_COUNT, decodes fm-on.sh's base64 NUL-delimited argv into
# $decoded, appends "$count $decoded" to FM_FAKE_SSH_LOG, and runs the scenario
# body read from stdin without duplicating the wire decoder across cases.
install_decoded_remote_ssh() {
  local target=$1
  cat > "$target" <<'SH'
#!/usr/bin/env bash
set -u
count=$(cat "${FM_FAKE_COUNT:?}" 2>/dev/null || echo 0)
count=$((count + 1))
printf '%s\n' "$count" > "$FM_FAKE_COUNT"
argv_b64="${@: -1}"
decoded=$(printf '%s' "$argv_b64" | { base64 --decode 2>/dev/null || base64 -D 2>/dev/null; } | tr '\0' ' ')
printf '%d %s\n' "$count" "$decoded" >> "${FM_FAKE_SSH_LOG:?}"
SH
  cat >> "$target"
  chmod +x "$target"
}

test_remote_probe_retries_once_on_transient_255_and_alerts_on_persistent_255() {
  local w spec tp out wakes calls fail_mode fix_outcome

  # 1. Poll mode: a single transient rc 255 (with noisy attempt-1 output)
  # recovers on its one retry without raising a wake or short-circuiting rsm2.
  w=$(make_remote_probe_world probe-transient-poll)
  sed 's/rsm1/rsm2/g' "$w/home/state/rsm1.meta" > "$w/home/state/rsm2.meta"
  cat >> "$w/home/data/secondmates.md" <<EOF
- rsm2 - Remote mate 2 (host: lab-host; root: /remote/root; home: /remote/rsm2-home; scope: remote work; projects: alpha; added 2026-01-01)
EOF
  install_decoded_remote_ssh "$w/fakebin/ssh" <<'SH'
if [ "$count" -eq "${FM_FAKE_FAIL_CALL:-0}" ]; then
  printf 'partial-garbage-from-dropped-attempt\n'
  printf 'Shared connection to lab-host closed.\n' >&2
  exit 255
fi
printf '%s\n' "${FM_FAKE_REMOTE_REPLY:-alive}"
exit 0
SH

  # shellcheck disable=SC2016 # positional params expand in the child shell.
  out=$(env STATE="$w/home/state" FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" \
    FM_SSH_BIN="$w/fakebin/ssh" FM_FAKE_SSH_LOG="$w/ssh.log" FM_FAKE_COUNT="$w/count" \
    FM_FAKE_FAIL_CALL=1 FM_FAKE_REMOTE_REPLY=alive \
    bash -c '
      . "$0/bin/fm-secondmate-liveness-lib.sh"
      FM_SM_LIVE_DOWN_HOSTS=
      for id in rsm1 rsm2; do
        fm_secondmate_liveness_probe "$1/$id.meta" "$id" poll
        printf "%s|%s|%s|%s|%s\n" "$id" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_STATE" \
          "$FM_SM_LIVE_UNREACHABLE_HOST" "$FM_SM_LIVE_REACHABLE_HOST"
        [ -z "$FM_SM_LIVE_REACHABLE_HOST" ] || fm_secondmate_liveness_observe_host || exit 1
        [ "$FM_SM_LIVE_STATUS" != skipped ] || fm_secondmate_liveness_alert "$id" "$FM_SM_LIVE_REASON" || exit 1
      done
    ' "$ROOT" "$w/home/state") || fail "poll transient 255 probe exited nonzero: $out"
  assert_contains "$out" 'rsm1|alive|alive||lab-host' \
    "single transient rc 255 on poll state must recover to alive, got: $out"
  assert_contains "$out" 'rsm2|alive|alive||lab-host' \
    "rsm2 must still be probed normally after rsm1 recovers, got: $out"
  [ ! -s "$w/home/state/.wake-queue" ] \
    || fail "single transient rc 255 must not queue a machine-unreachable wake: $(cat "$w/home/state/.wake-queue")"
  calls=$(cat "$w/count")
  [ "$calls" -eq 3 ] || fail "expected 2 calls for rsm1 + 1 for rsm2 = 3, got $calls"

  # Transient rc 255 followed by dead must still surface dead for recovery.
  rm -f "$w/count" "$w/ssh.log"
  # shellcheck disable=SC2016 # positional params expand in the child shell.
  out=$(env STATE="$w/home/state" FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" \
    FM_SSH_BIN="$w/fakebin/ssh" FM_FAKE_SSH_LOG="$w/ssh.log" FM_FAKE_COUNT="$w/count" \
    FM_FAKE_FAIL_CALL=1 FM_FAKE_REMOTE_REPLY=dead \
    bash -c '
      . "$0/bin/fm-secondmate-liveness-lib.sh"
      fm_secondmate_liveness_probe "$1/rsm1.meta" rsm1 poll
      printf "%s|%s|%s\n" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_STATE" "$FM_SM_LIVE_UNREACHABLE_HOST"
    ' "$ROOT" "$w/home/state")
  [ "$out" = 'relaunchable|dead|' ] \
    || fail "transient rc 255 followed by dead must still authorize relaunch, got: $out"

  # 2. Full mode: single transient rc 255 on pre-fix doctor, post-fix doctor,
  # state, and route (Herdr and Orca) each recover cleanly with 0 wakes.
  for fail_mode in doctor-initial doctor-postfix state route-herdr route-orca; do
    w=$(make_remote_probe_world "probe-transient-$fail_mode")
    if [ "$fail_mode" = route-orca ]; then
      cat > "$w/home/state/rsm1.meta" <<EOF
window=remote:rsm1
kind=secondmate
harness=claude
remote_host=lab-host
remote_backend=orca
remote_orca_environment=lab-host
remote_orca_agent=orca_session_id:deadbeef-0000-0000-0000-000000000001
remote_target=orca_session_id:deadbeef-0000-0000-0000-000000000001
home=/remote/rsm1-home
EOF
    fi
    install_decoded_remote_ssh "$w/fakebin/ssh" <<'SH'
case "${FM_FAKE_MODE:?}" in
  doctor-initial)
    if [ "$count" -eq 1 ]; then printf 'error: stale attempt\n' >&2; exit 255; fi ;;
  doctor-postfix)
    case "$decoded" in
      *"fm-remote-doctor.sh --fix"*) printf 'fix applied\n'; exit 0 ;;
      *"fm-remote-doctor.sh"*)
        if [ "$count" -eq 1 ]; then printf 'check herdr-server=fixable: down\n'; exit 1; fi
        if [ "$count" -eq 3 ]; then printf 'error: dropped after fix\n' >&2; exit 255; fi ;;
    esac ;;
  state)
    if [ "$count" -eq 2 ]; then printf 'partial\n'; printf 'Shared connection closed.\n' >&2; exit 255; fi ;;
  route-herdr|route-orca)
    if [ "$count" -eq 3 ]; then printf 'backend=wrong\n'; printf 'Shared connection closed.\n' >&2; exit 255; fi ;;
esac
case "$decoded" in
  *"fm-remote-doctor.sh"*) printf 'ok: ready\n'; exit 0 ;;
  *"fm-remote-secondmate-control.sh state "*) printf 'alive\n'; exit 0 ;;
  *"fm-remote-secondmate-control.sh route "*)
    printf 'schema=fm-remote-secondmate-control.v1\nbackend=%s\ntarget=t1\nharness=claude\n' \
      "${FM_FAKE_ROUTE_BACKEND:-herdr}"
    exit 0 ;;
esac
exit 0
SH
    # shellcheck disable=SC2016 # positional params expand in the child shell.
    out=$(env STATE="$w/home/state" FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" \
      FM_SSH_BIN="$w/fakebin/ssh" FM_FAKE_SSH_LOG="$w/ssh.log" FM_FAKE_COUNT="$w/count" \
      FM_FAKE_MODE="$fail_mode" FM_FAKE_ROUTE_BACKEND="$( [ "$fail_mode" = route-orca ] && printf orca || printf herdr )" \
      bash -c '
        . "$0/bin/fm-secondmate-liveness-lib.sh"
        fm_secondmate_liveness_probe "$1/rsm1.meta" rsm1 full
        printf "%s|%s|%s|%s\n" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_STATE" \
          "$FM_SM_LIVE_UNREACHABLE_HOST" "$FM_SM_LIVE_REACHABLE_HOST"
        [ "$FM_SM_LIVE_STATUS" != skipped ] || fm_secondmate_liveness_alert rsm1 "$FM_SM_LIVE_REASON" || exit 1
      ' "$ROOT" "$w/home/state")
    [ "$out" = 'alive|alive||lab-host' ] \
      || fail "full-mode transient rc 255 ($fail_mode) must recover to alive, got: $out (log: $(cat "$w/ssh.log"))"
    [ ! -s "$w/home/state/.wake-queue" ] \
      || fail "full-mode transient rc 255 ($fail_mode) must not queue a wake"
  done

  # Mutating doctor --fix returning 255 is NEVER retried, and full-mode
  # liveness reconciles once with read-only doctor before declaring the host
  # unreachable: ready -> alive (0 wakes); gap -> readiness failure (not
  # machine unreachable); persistent 255 -> machine unreachable on same pass.
  for fix_outcome in ready gap down; do
    w=$(make_remote_probe_world "probe-doctor-fix-$fix_outcome")
    install_decoded_remote_ssh "$w/fakebin/ssh" <<'SH'
case "$decoded" in
  *"fm-remote-doctor.sh --fix"*) exit 255 ;;
  *"fm-remote-doctor.sh"*)
    if [ "$count" -eq 1 ]; then printf 'check herdr-server=fixable: down\n'; exit 1; fi
    case "${FM_FAKE_FIX_OUTCOME:?}" in
      ready) printf 'ok: ready\n'; exit 0 ;;
      gap) printf 'check herdr-server=fixable: still down\n'; exit 1 ;;
      down) exit 255 ;;
    esac ;;
  *"fm-remote-secondmate-control.sh state "*) printf 'alive\n'; exit 0 ;;
  *"fm-remote-secondmate-control.sh route "*)
    printf 'schema=fm-remote-secondmate-control.v1\nbackend=herdr\ntarget=t1\nharness=claude\n'; exit 0 ;;
esac
exit 0
SH
    # shellcheck disable=SC2016 # positional params expand in the child shell.
    out=$(env STATE="$w/home/state" FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" \
      FM_SSH_BIN="$w/fakebin/ssh" FM_FAKE_SSH_LOG="$w/ssh.log" FM_FAKE_COUNT="$w/count" \
      FM_FAKE_FIX_OUTCOME="$fix_outcome" \
      bash -c '
        . "$0/bin/fm-secondmate-liveness-lib.sh"
        FM_SM_LIVE_DOWN_HOSTS=
        fm_secondmate_liveness_probe "$1/rsm1.meta" rsm1 full
        printf "%s|%s|%s|%s\n" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_UNREACHABLE_HOST" \
          "$FM_SM_LIVE_DOWN_HOSTS" "$FM_SM_LIVE_REASON"
        [ "$FM_SM_LIVE_STATUS" != skipped ] || fm_secondmate_liveness_alert rsm1 "$FM_SM_LIVE_REASON" || exit 1
      ' "$ROOT" "$w/home/state") || fail "doctor --fix ($fix_outcome) subshell exited nonzero: $out"
    [ "$(grep -c 'fm-remote-doctor.sh --fix' "$w/ssh.log")" -eq 1 ] \
      || fail "mutating doctor --fix must never be retried ($fix_outcome): $(cat "$w/ssh.log")"
    case "$fix_outcome" in
      ready)
        [ "$out" = 'alive|||' ] \
          || fail "doctor --fix rc 255 reconciled as ready must continue to alive, got: $out"
        [ ! -s "$w/home/state/.wake-queue" ] \
          || fail "doctor --fix rc 255 reconciled as ready must not queue a wake"
        ;;
      gap)
        assert_contains "$out" 'skipped|||remote readiness failed on lab-host: check herdr-server=fixable: still down' \
          "doctor --fix rc 255 reconciled with a gap must report readiness failure, not unreachable host, got: $out"
        [ "$(grep -cF 'secondmate machine lab-host unreachable' "$w/home/state/.wake-queue" 2>/dev/null || true)" -eq 0 ] \
          || fail "reachable readiness gap must not raise a machine-unreachable wake"
        ;;
      down)
        assert_contains "$out" 'skipped|lab-host| lab-host|remote host unavailable' \
          "doctor --fix rc 255 followed by unreachable reconciliation must mark host down, got: $out"
        wakes=$(grep -cF 'secondmate machine lab-host unreachable' "$w/home/state/.wake-queue" || true)
        [ "$wakes" -eq 1 ] || fail "persistent unreachable reconciliation must raise one wake on the same pass, got $wakes"
        ;;
    esac
  done

  # Direct fm_remote_readiness_ensure callers (seeding/spawn) still see exit 255
  # immediately on doctor --fix with no third doctor call.
  w=$(make_remote_probe_world probe-readiness-direct-fix-255)
  install_decoded_remote_ssh "$w/fakebin/ssh" <<'SH'
case "$decoded" in
  *"fm-remote-doctor.sh --fix"*) exit 255 ;;
  *"fm-remote-doctor.sh"*) printf 'check herdr-server=fixable: down\n'; exit 1 ;;
esac
exit 0
SH
  # shellcheck disable=SC2016 # positional params expand in the child shell.
  out=$(env STATE="$w/home/state" FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" \
    FM_SSH_BIN="$w/fakebin/ssh" FM_FAKE_SSH_LOG="$w/ssh.log" FM_FAKE_COUNT="$w/count" \
    bash -c '
      . "$0/bin/fm-remote-readiness-lib.sh"
      rc=0; fm_remote_readiness_ensure "$0/bin" rsm1 || rc=$?
      printf "rc=%s repair_unknown=%s\n" "$rc" "$FM_REMOTE_READINESS_REPAIR_UNKNOWN"
    ' "$ROOT")
  [ "$out" = 'rc=255 repair_unknown=1' ] \
    || fail "direct fm_remote_readiness_ensure must return 255 with repair_unknown=1 on --fix 255, got: $out"
  [ "$(cat "$w/count")" -eq 2 ] \
    || fail "direct fm_remote_readiness_ensure must not issue a third doctor call after --fix 255: $(cat "$w/ssh.log")"

  # Persistent rc 255 on route in full mode must mark FM_SM_LIVE_DOWN_HOSTS
  # (skipping rsm2 with 0 calls) and raise the grouped wake on the same pass.
  w=$(make_remote_probe_world probe-route-persistent-255)
  sed 's/rsm1/rsm2/g' "$w/home/state/rsm1.meta" > "$w/home/state/rsm2.meta"
  cat >> "$w/home/data/secondmates.md" <<EOF
- rsm2 - Remote mate 2 (host: lab-host; root: /remote/root; home: /remote/rsm2-home; scope: remote work; projects: alpha; added 2026-01-01)
EOF
  install_decoded_remote_ssh "$w/fakebin/ssh" <<'SH'
case "$decoded" in
  *"fm-remote-doctor.sh"*) printf 'ok: ready\n'; exit 0 ;;
  *"fm-remote-secondmate-control.sh state "*) printf 'alive\n'; exit 0 ;;
  *"fm-remote-secondmate-control.sh route "*) exit 255 ;;
esac
exit 0
SH
  # shellcheck disable=SC2016 # positional params expand in the child shell.
  out=$(env STATE="$w/home/state" FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" \
    FM_SSH_BIN="$w/fakebin/ssh" FM_FAKE_SSH_LOG="$w/ssh.log" FM_FAKE_COUNT="$w/count" \
    bash -c '
      . "$0/bin/fm-secondmate-liveness-lib.sh"
      FM_SM_LIVE_DOWN_HOSTS=
      for id in rsm1 rsm2; do
        fm_secondmate_liveness_probe "$1/$id.meta" "$id" full
        printf "%s|%s|%s|%s\n" "$id" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_UNREACHABLE_HOST" "$FM_SM_LIVE_REASON"
        [ "$FM_SM_LIVE_STATUS" != skipped ] || fm_secondmate_liveness_alert "$id" "$FM_SM_LIVE_REASON" || exit 1
      done
    ' "$ROOT" "$w/home/state")
  assert_contains "$out" 'rsm2|skipped|lab-host|remote host unavailable earlier in this pass; route preserved on lab-host' \
    "persistent route rc 255 must short-circuit remaining seats on the same host, got: $out"
  [ "$(grep -c 'fm-remote-secondmate-control.sh route ' "$w/ssh.log")" -eq 2 ] \
    || fail "persistent route rc 255 should attempt route exactly twice (initial + 1 retry), got: $(cat "$w/ssh.log")"
  [ "$(grep -c 'rsm2' "$w/ssh.log" || true)" -eq 0 ] \
    || fail "rsm2 must not be probed after persistent route rc 255 marked lab-host down: $(cat "$w/ssh.log")"
  wakes=$(grep -cF 'secondmate machine lab-host unreachable; seats: rsm1, rsm2' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "persistent route rc 255 must queue one grouped wake on the same pass, got $wakes"

  # 3. End-to-end bootstrap sweep: single transient rc 255 stays quiet;
  # persistent rc 255 still alerts on the same pass.
  spec=$(make_remote_sweep_world remote-bootstrap-transient-255)
  w=${spec%%|*}; tp=${spec#*|}
  install_decoded_remote_ssh "$w/fakebin/ssh" <<'SH'
if [ "$count" -eq 1 ]; then
  printf 'Shared connection to lab-host closed.\n' >&2
  exit 255
fi
case "$decoded" in
  *"fm-remote-doctor.sh"*) printf 'ok: remote second-mate readiness confirmed on this host\n'; exit 0 ;;
  *"fm-remote-secondmate-control.sh route "*)
    printf 'schema=fm-remote-secondmate-control.v1\nbackend=herdr\ntarget=fm-remote:w1:p1\nherdr_session=fm-remote\nharness=claude\n'
    exit 0 ;;
  *"fm-remote-secondmate-control.sh state "*) printf 'alive\n'; exit 0 ;;
esac
exit 0
SH
  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_COUNT="$w/count")
  assert_not_contains "$out" 'secondmate machine lab-host unreachable' \
    "single transient rc 255 during bootstrap sweep must not report the machine unreachable: $out"
  [ ! -s "$w/home/state/.wake-queue" ] \
    || fail "single transient rc 255 during bootstrap sweep must not queue a wake: $(cat "$w/home/state/.wake-queue")"

  pass "probe and sweep: single transient rc 255 recovers (including doctor --fix read-only reconciliation); persistent rc 255 alerts same pass"
}

test_unreachable_machine_groups_all_seats_until_contact_recovers() {
  local w out
  w=$(make_remote_probe_world grouped-outage)
  sed 's/rsm1/rsm2/g' "$w/home/state/rsm1.meta" > "$w/home/state/rsm2.meta"
  sed 's/rsm1/stopped/g' "$w/home/state/rsm1.meta" > "$w/home/state/stopped.meta"
  touch "$w/home/state/.secondmate-stopped-stopped"
  cat > "$w/fakebin/orca" <<'SH'
#!/usr/bin/env bash
printf '%s' "$*" >> "$FM_TEST_BOT_LOG"
while [ "$#" -gt 0 ]; do
  if [ "$1" = --body-file ]; then cat "$2" >> "$FM_TEST_BOT_LOG"; break; fi
  shift
done
printf '\n' >> "$FM_TEST_BOT_LOG"
SH
  chmod +x "$w/fakebin/orca"
  # shellcheck disable=SC2016 # state and loop variables expand in the child bash.
  out=$(env PATH="$w/fakebin:$BASE_PATH" ORCA_CLI_COMMAND="$w/fakebin/orca" STATE="$w/home/state" FM_HOME="$w/home" \
    FM_DATA_OVERRIDE="$w/home/data" FM_SSH_BIN="$w/fakebin/ssh" \
    FM_FAKE_SSH_LOG="$w/ssh.log" FM_FAKE_REMOTE_RC=255 FM_TEST_BOT_LOG="$w/bot.log" \
    bash -c '
      . "$1/bin/fm-secondmate-liveness-lib.sh"
      for id in rsm1 rsm2; do
        fm_secondmate_liveness_probe "$STATE/$id.meta" "$id" poll || exit
        printf "seat=%s status=%s host=%s reason=%s\n" "$id" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_UNREACHABLE_HOST" "$FM_SM_LIVE_REASON"
        fm_secondmate_liveness_alert "$id" "$FM_SM_LIVE_REASON" || exit
      done
      [ ! -e "$FM_TEST_BOT_LOG" ] || exit 11
      [ "$(wc -l < "$STATE/.wake-queue")" -eq 1 ] || exit 12
      cp "$STATE/rsm1.meta" "$STATE/late.meta"
      fm_secondmate_liveness_probe "$STATE/late.meta" late poll || exit
      fm_secondmate_liveness_alert late "$FM_SM_LIVE_REASON" || exit
      [ "$(wc -l < "$STATE/.wake-queue")" -eq 1 ] || exit 13
      # A new process/pass must retain the outage, not just the in-pass memo.
      FM_SM_LIVE_DOWN_HOSTS=
      fm_secondmate_liveness_probe "$STATE/rsm1.meta" rsm1 poll || exit
      fm_secondmate_liveness_alert rsm1 "$FM_SM_LIVE_REASON" || exit
      [ "$(wc -l < "$STATE/.wake-queue")" -eq 1 ] || exit 14
      FM_SM_LIVE_DOWN_HOSTS= FM_FAKE_REMOTE_RC=0 FM_FAKE_REMOTE_REPLY=dead
      export FM_FAKE_REMOTE_RC FM_FAKE_REMOTE_REPLY
      fm_secondmate_liveness_probe "$STATE/rsm1.meta" rsm1 poll || exit
      fm_secondmate_liveness_observe_host || exit
      FM_FAKE_REMOTE_RC=255
      fm_secondmate_liveness_probe "$STATE/rsm1.meta" rsm1 poll || exit
      fm_secondmate_liveness_alert rsm1 "$FM_SM_LIVE_REASON" || exit
      [ ! -e "$FM_TEST_BOT_LOG" ] || exit 15
      [ "$(wc -l < "$STATE/.wake-queue")" -eq 2 ] || exit 16
    ' _ "$ROOT" 2>&1) || fail "grouped outage failed (rc=$?): $out"
  assert_contains "$(cat "$w/home/state/.wake-queue")" 'machine lab-host unreachable' 'alert names machine'
  assert_contains "$(cat "$w/home/state/.wake-queue")" 'seats: rsm1, rsm2' 'first alert names every affected seat'
  assert_not_contains "$(cat "$w/home/state/.wake-queue")" 'stopped' 'captain-stopped seats are excluded'
  pass 'one unreachable machine groups seats in one main alert, late seats stay silent, positive contact rearms'
}
test_unreachable_machine_groups_all_seats_until_contact_recovers

test_long_machine_route_can_still_alert() {
  local w fb host id out
  w=$(new_world long-machine-route)
  fb=$(fm_fakebin "$w")
  host=$(printf 'node.%060d.%060d.example' 0 0)
  for id in sm1 sm2; do
    printf 'kind=secondmate\nremote_host=%s\n' "$host" > "$w/home/state/$id.meta"
  done
  cat > "$fb/orca" <<'SH'
#!/usr/bin/env bash
printf 'delivered\n' >> "$FM_TEST_BOT_LOG"
SH
  chmod +x "$fb/orca"
  printf '#!/usr/bin/env bash\nexit 127\n' > "$fb/python3"
  chmod +x "$fb/python3"
  out=$(PATH="$fb:$BASE_PATH" STATE="$w/home/state" ORCA_CLI_COMMAND="$fb/orca" FM_TEST_BOT_LOG="$w/bot.log" \
    FM_SM_LIVE_UNREACHABLE_HOST="$host" bash -c '
      . "$1/bin/fm-secondmate-liveness-lib.sh"
      fm_secondmate_liveness_alert sm1 "forced unreachable long route" || exit
      fm_secondmate_liveness_alert sm2 "same machine outage" || exit
    ' _ "$ROOT" 2>&1) || fail "long machine route failed: $out"
  [ "$(wc -l < "$w/home/state/.wake-queue" | tr -d ' ')" = 1 ] || fail 'long machine route did not deduplicate delivery'
  assert_contains "$(cat "$w/home/state/.wake-queue")" "$host unreachable; seats: sm1, sm2" 'the full machine route and seats must remain visible'
  pass 'a long machine route delivers once without exceeding state filename limits'
}
test_long_machine_route_can_still_alert

# A stale Orca handle reads missing, but after an Orca desktop restart the seat
# can live on under a new handle; only Orca listing no live terminal in the
# home's entry lets the sweep relaunch it.
test_orca_missing_seat_relaunches_only_when_proven_gone() {
  local w meta fb mode out harness
  w=$(new_world orca-missing-seat)
  meta="$w/sm1.meta"
  fb="$w/orca-fakebin"
  mkdir -p "$fb"
  printf 'window=fm-sm1\nendpoint_task_id=sm1\nharness=claude\nkind=secondmate\nbackend=orca\nterminal=term-old\norca_worktree_id=repo-home::/homes/sm1\n' > "$meta"
  # A stand-in Orca: the seat's terminal reads exited or its handle stale, and
  # the home's entry lists FM_FAKE_ORCA_LIVE live terminals.
  cat > "$fb/orca-ide" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "terminal read")
    if [ "$FM_FAKE_ORCA_MODE" = exited ]; then
      printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n'
    else
      printf '{"ok":false,"error":{"code":"terminal_handle_stale"}}\n'
    fi ;;
  "worktree show") printf '{"ok":true,"result":{"worktree":{"id":"repo-home::/homes/sm1","path":"/homes/sm1"}}}\n' ;;
  "terminal list")
    if [ "$FM_FAKE_ORCA_LIVE" = 0 ]; then printf '{"ok":true,"result":{"terminals":[]}}\n'
    else printf '{"ok":true,"result":{"terminals":[{"handle":"term-new"}]}}\n'; fi ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$fb/orca-ide"
  for harness in claude agy; do
    printf 'window=fm-sm1\nendpoint_task_id=sm1\nharness=%s\nkind=secondmate\nbackend=orca\nterminal=term-old\norca_worktree_id=repo-home::/homes/sm1\n' "$harness" > "$meta"
  for mode in exited:0 stale:0 stale:1; do
    out=$(PATH="$fb:$PATH" FM_FAKE_ORCA_MODE=${mode%%:*} FM_FAKE_ORCA_LIVE=${mode#*:} bash -c '
      . "$1/bin/fm-secondmate-liveness-lib.sh"
      fm_secondmate_liveness_probe "$2" sm1 poll
      printf "%s|%s" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_STATE"
    ' _ "$ROOT" "$meta")
    case "$mode" in
      stale:1) [ "$out" = 'skipped|ambiguous' ] || fail "a stale seat whose home still has a live terminal must be left untouched, got: $out" ;;
      *) [ "$out" = 'relaunchable|missing' ] || fail "a seat Orca proves gone ($mode) should be relaunchable, got: $out" ;;
    esac
  done
  done
  pass "poll probe: missing Claude and agy Orca seats are relaunched only when Orca proves their terminal gone"
}

# --- remote unreadable consecutive-failure gate ------------------------------
# A single transient remote unreadable read (e.g. Herdr's startup placeholder
# agent_status=unknown during a host-local rotation) must not immediately wake
# main. Two consecutive unreadable reads alert main once per episode until a
# healthy probe rearms it; proven unreachable hosts (ssh 255)
# and dead/missing seats still act or alert on the first check.
make_remote_sweep_world() {  # <name>
  local name=$1 w fb tmuxfb
  w=$(make_remote_probe_world "$name")
  touch "$w/home/state/.last-watcher-beat"
  printf 'codex\n' > "$w/home/config/crew-harness"
  fb=$(make_toolchain "$w/tools")
  tmuxfb=$(make_liveness_tmux "$w/tmux")
  cat > "$fb/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FM_TEST_BOT_LOG:?}"
SH
  chmod +x "$fb/orca-ide"
  # Decode fm-on.sh's base64 NUL-delimited argv portably (Linux --decode / macOS -D)
  # so doctor, route, and state calls each get their exact scripted response.
  cat > "$w/fakebin/ssh" <<'SH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "${FM_FAKE_SSH_LOG:?}"
argv_b64="${@: -1}"
decoded=$(printf '%s' "$argv_b64" | { base64 --decode 2>/dev/null || base64 -D 2>/dev/null; } | tr '\0' ' ')
case "$decoded" in
  *"fm-remote-doctor.sh"*)
    [ "${FM_FAKE_DOCTOR_RC:-0}" -eq 0 ] || exit "$FM_FAKE_DOCTOR_RC"
    printf 'ok: remote second-mate readiness confirmed on this host\n'
    exit 0 ;;
  *"fm-remote-secondmate-control.sh route "*)
    printf 'schema=fm-remote-secondmate-control.v1\nbackend=%s\ntarget=fm-remote:w1:p1\nherdr_session=fm-remote\nharness=claude\nmodel=\neffort=\n' \
      "${FM_FAKE_ROUTE_BACKEND:-herdr}"
    exit 0 ;;
  *"fm-remote-secondmate-control.sh state "*)
    [ -z "${FM_FAKE_REMOTE_REPLY:-}" ] || printf '%s\n' "$FM_FAKE_REMOTE_REPLY"
    exit "${FM_FAKE_REMOTE_RC:-0}" ;;
  *"fm-remote-secondmate-control.sh launch "*)
    printf 'schema=fm-remote-secondmate-control.v1\nbackend=herdr\ntarget=fm-remote:w1:p2\nherdr_session=fm-remote\nharness=claude\nmodel=\neffort=\n'
    exit "${FM_FAKE_LAUNCH_RC:-0}" ;;
esac
exit 0
SH
  chmod +x "$w/fakebin/ssh"
  printf '%s|%s:%s\n' "$w" "$tmuxfb" "$fb"
}

run_remote_bootstrap() {  # <w> <toolpath> [extra env...]
  local w=$1 toolpath=$2; shift 2
  PATH="$toolpath:$BASE_PATH" TMUX='' FM_BACKEND=tmux FM_HOME="$w/home" \
    FM_DATA_OVERRIDE="$w/home/data" FM_SSH_BIN="$w/fakebin/ssh" \
    FM_FAKE_SSH_LOG="$w/ssh.log" FM_TMUX_CALL_LOG="$w/tmux.log" \
    FM_TEST_BOT_LOG="$w/bot.log" \
    env -u ORCA_CLI_COMMAND "$@" "$ROOT/bin/fm-bootstrap.sh" 2>&1
}

test_remote_unreadable_defers_first_and_alerts_on_second_consecutive_sweep() {
  local spec w tp out wakes

  # Case 1: single transient unreadable -> alive -> unreadable stays quiet on both
  # non-consecutive flakes, and verbose mode still explains the first deferral.
  spec=$(make_remote_sweep_world remote-unreadable-transient)
  w=${spec%%|*}; tp=${spec#*|}
  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable FM_BOOTSTRAP_VERBOSE_FACTS=1)
  assert_not_contains "$out" "SECONDMATE_LIVENESS: secondmate rsm1: skipped: remote endpoint state is unreadable on lab-host" \
    "first unreadable remote read must not raise a liveness alert"
  assert_contains "$out" "BOOTSTRAP_INFO: secondmate rsm1 skipped: remote endpoint state is unreadable on lab-host" \
    "verbose bootstrap should note the deferred first unreadable read"
  [ ! -s "$w/home/state/.wake-queue" ] \
    || fail "first unreadable remote read must not queue a wake: $(cat "$w/home/state/.wake-queue")"
  [ ! -e "$w/bot.log" ] || fail "first unreadable remote read must not notify bot:firstmate"

  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=alive)
  [ ! -e "$w/home/state/.secondmate-unreadable-rsm1" ] \
    || fail "an alive probe must clear the prior unreadable strike marker"
  [ ! -s "$w/home/state/.wake-queue" ] || fail "recovery to alive must not queue a wake"

  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable)
  assert_not_contains "$out" "SECONDMATE_LIVENESS: secondmate rsm1: skipped: remote endpoint state is unreadable on lab-host" \
    "a fresh unreadable read after an alive check must defer again"
  [ ! -s "$w/home/state/.wake-queue" ] || fail "non-consecutive unreadable reads must not alert"
  [ ! -e "$w/bot.log" ] || fail "non-consecutive unreadable reads must not notify bot:firstmate"

  # Case 2: two consecutive unreadable reads alert once, a third deduplicates,
  # alive rearms both markers, and a later single unreadable defers again.
  spec=$(make_remote_sweep_world remote-unreadable-persistent)
  w=${spec%%|*}; tp=${spec#*|}
  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable)
  [ ! -s "$w/home/state/.wake-queue" ] || fail "first persistent unreadable must defer"
  [ ! -e "$w/bot.log" ] || fail "first persistent unreadable must not alert bot"

  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable)
  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate rsm1: skipped: remote endpoint state is unreadable on lab-host" \
    "second consecutive unreadable remote read must emit the liveness skip diagnostic"
  wakes=$(grep -cF 'check: secondmate rsm1 recovery unavailable: remote endpoint state is unreadable on lab-host' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "second consecutive unreadable read must queue one wake, got $wakes: $(cat "$w/home/state/.wake-queue" 2>/dev/null)"
  [ ! -e "$w/bot.log" ] || fail "recovery unavailable must not notify bot:firstmate"

  run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable >/dev/null
  wakes=$(grep -cF 'check: secondmate rsm1 recovery unavailable: remote endpoint state is unreadable on lab-host' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "third consecutive unreadable read must stay deduplicated, got $wakes"

  run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=alive >/dev/null
  [ ! -e "$w/home/state/.secondmate-unreadable-rsm1" ] || fail "alive must clear the unreadable marker after an escalated episode"
  run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable >/dev/null
  wakes=$(grep -cF 'check: secondmate rsm1 recovery unavailable: remote endpoint state is unreadable on lab-host' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "first unreadable after recovery must defer again, got $wakes"

  # Case 3: non-255 remote probe error ("remote endpoint probe unreadable") also
  # defers on first occurrence and alerts on second consecutive failure.
  spec=$(make_remote_sweep_world remote-probe-unreadable)
  w=${spec%%|*}; tp=${spec#*|}
  run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_RC=1 >/dev/null
  [ ! -s "$w/home/state/.wake-queue" ] || fail "first non-255 remote probe failure must defer"
  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_RC=1)
  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate rsm1: skipped: remote endpoint probe unreadable on lab-host" \
    "second consecutive non-255 probe failure must alert"
  wakes=$(grep -cF 'remote endpoint probe unreadable on lab-host' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "second consecutive probe failure must queue one wake, got $wakes"

  # Case 4: proven unreachable host (ssh 255) and unsafe symlink strike marker
  # alert on the FIRST check; dead/missing clears a prior strike and acts immediately.
  spec=$(make_remote_sweep_world remote-unreachable-immediate)
  w=${spec%%|*}; tp=${spec#*|}
  run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_RC=255 >/dev/null
  wakes=$(grep -cF 'secondmate machine lab-host unreachable' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "ssh exit 255 must alert on the first check, got $wakes"

  spec=$(make_remote_sweep_world remote-unsafe-strike-marker)
  w=${spec%%|*}; tp=${spec#*|}
  ln -s "$w/dangling" "$w/home/state/.secondmate-unreadable-rsm1"
  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable)
  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate rsm1: skipped: remote endpoint state is unreadable on lab-host" \
    "a symlink strike marker must fail closed and alert on the first check"
  wakes=$(grep -cF 'remote endpoint state is unreadable on lab-host' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "unsafe strike marker must fail closed into a wake, got $wakes"

  spec=$(make_remote_sweep_world remote-unreadable-then-dead)
  w=${spec%%|*}; tp=${spec#*|}
  run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable >/dev/null
  [ -f "$w/home/state/.secondmate-unreadable-rsm1" ] || fail "first unreadable read must leave its strike marker"
  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=dead FM_FAKE_LAUNCH_RC=1)
  [ ! -e "$w/home/state/.secondmate-unreadable-rsm1" ] \
    || fail "a readable dead verdict must clear the prior unreadable strike marker"
  assert_contains "$out" "respawn failed after remote endpoint dead on its configured host" \
    "a dead remote seat must act immediately on its first dead check"

  # Case 5: captain stop clears a regular unreadable strike marker, and an
  # unremovable directory at that marker path never aborts the remote stop.
  spec=$(make_remote_sweep_world remote-stop-clears-strike)
  w=${spec%%|*}; tp=${spec#*|}
  printf '%s\n' "$(date +%s)" > "$w/home/state/.secondmate-unreadable-rsm1"
  : > "$w/ssh.log"
  out=$(FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" FM_SSH_BIN="$w/fakebin/ssh" \
    FM_FAKE_SSH_LOG="$w/ssh.log" "$ROOT/bin/fm-secondmate-stop.sh" rsm1 2>&1) \
    || fail "stopping a remote mate with a regular unreadable strike marker failed: $out"
  [ ! -e "$w/home/state/.secondmate-unreadable-rsm1" ] \
    || fail "fm-secondmate-stop.sh did not clear the unreadable strike marker"
  [ "$(wc -l < "$w/ssh.log" | tr -d ' ')" -eq 1 ] \
    || fail "fm-secondmate-stop.sh did not issue the remote stop call"

  spec=$(make_remote_sweep_world remote-stop-dir-strike)
  w=${spec%%|*}; tp=${spec#*|}
  mkdir "$w/home/state/.secondmate-unreadable-rsm1"
  : > "$w/ssh.log"
  if out=$(FM_HOME="$w/home" FM_DATA_OVERRIDE="$w/home/data" FM_SSH_BIN="$w/fakebin/ssh" \
    FM_FAKE_SSH_LOG="$w/ssh.log" "$ROOT/bin/fm-secondmate-stop.sh" rsm1 2>&1); then
    fail "fm-secondmate-stop.sh must report failure when the strike marker cannot be cleared: $out"
  fi
  [ "$(wc -l < "$w/ssh.log" | tr -d ' ')" -eq 1 ] \
    || fail "an unremovable strike marker directory aborted the remote stop before calling ssh"
  assert_contains "$out" "could not be cleared" \
    "an unremovable strike marker must report the cleanup failure after stopping"

  # Case 6: Orca remote secondmate follows the same consecutive-unreadable rule
  # (first unreadable defers, alive resets, second consecutive alerts; dead alerts immediately).
  spec=$(make_remote_sweep_world remote-orca-unreadable)
  w=${spec%%|*}; tp=${spec#*|}
  cat > "$w/home/state/rsm1.meta" <<EOF
window=remote:rsm1
kind=secondmate
harness=claude
remote_host=lab-host
remote_backend=orca
remote_orca_environment=lab-host
remote_orca_agent=orca_session_id:deadbeef-0000-0000-0000-000000000001
remote_target=orca_session_id:deadbeef-0000-0000-0000-000000000001
home=/remote/rsm1-home
EOF
  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable FM_FAKE_ROUTE_BACKEND=orca)
  assert_not_contains "$out" "Orca remote endpoint is unreadable on lab-host" \
    "first unreadable Orca remote read must defer"
  [ ! -s "$w/home/state/.wake-queue" ] || fail "first unreadable Orca remote read must not queue a wake"
  [ ! -e "$w/bot.log" ] || fail "first unreadable Orca remote read must not notify bot:firstmate"

  run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=alive FM_FAKE_ROUTE_BACKEND=orca >/dev/null
  [ ! -e "$w/home/state/.secondmate-unreadable-rsm1" ] \
    || fail "alive Orca remote probe must clear the unreadable strike marker"

  run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable FM_FAKE_ROUTE_BACKEND=orca >/dev/null
  [ ! -s "$w/home/state/.wake-queue" ] || fail "first unreadable Orca remote read after alive reset must defer"

  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=unreadable FM_FAKE_ROUTE_BACKEND=orca)
  assert_contains "$out" "SECONDMATE_LIVENESS: secondmate rsm1: skipped: Orca remote endpoint is unreadable on lab-host; it is not relaunched onto Herdr" \
    "second consecutive unreadable Orca remote read must alert"
  wakes=$(grep -cF 'Orca remote endpoint is unreadable on lab-host; it is not relaunched onto Herdr' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "second consecutive unreadable Orca remote read must queue one wake, got $wakes"
  [ ! -e "$w/bot.log" ] || fail "recovery unavailable must not notify bot:firstmate"

  spec=$(make_remote_sweep_world remote-orca-dead-immediate)
  w=${spec%%|*}; tp=${spec#*|}
  cat > "$w/home/state/rsm1.meta" <<EOF
window=remote:rsm1
kind=secondmate
harness=claude
remote_host=lab-host
remote_backend=orca
remote_orca_environment=lab-host
remote_orca_agent=orca_session_id:deadbeef-0000-0000-0000-000000000001
remote_target=orca_session_id:deadbeef-0000-0000-0000-000000000001
home=/remote/rsm1-home
EOF
  out=$(run_remote_bootstrap "$w" "$tp" FM_FAKE_REMOTE_REPLY=dead FM_FAKE_ROUTE_BACKEND=orca)
  assert_contains "$out" "Orca remote endpoint is dead on lab-host; it is not relaunched onto Herdr" \
    "a dead Orca remote seat must alert on its first check"
  wakes=$(grep -cF 'Orca remote endpoint is dead on lab-host; it is not relaunched onto Herdr' "$w/home/state/.wake-queue" || true)
  [ "$wakes" -eq 1 ] || fail "dead Orca remote seat must queue one wake on first check, got $wakes"

  pass "sweep: single transient remote unreadable defers; second consecutive, unreachable, dead, and unsafe markers alert"
}

test_tmux_agent_state_classifies
test_tmux_agent_state_rejects_malformed_targets_before_probe
test_herdr_agent_state_preserves_husk_classifier
test_agent_state_dispatcher_and_compatibility
test_sweep_respawns_confirmed_dead_secondmate
test_sweep_recovers_the_durable_secondmate_account
test_sweep_serializes_distinct_secondmate_relaunches
test_sweep_keeps_tmux_best_effort_kill_when_close_fails
test_sweep_leaves_alive_secondmate_untouched
test_sweep_leaves_captain_stopped_secondmate_down
test_ordinary_spawn_wakes_a_captain_stopped_secondmate
test_sweep_respawns_authoritatively_missing_pi_secondmate
test_sweep_respawns_authoritatively_missing_pi_signed_secondmate
test_sweep_never_acts_on_ambiguous_existing_process
test_sweep_never_acts_on_transient_unreadability
test_sweep_reports_missing_endpoint_relaunch_failure
test_sweep_never_acts_on_unverified_harness_dead_reading
test_sweep_converges_no_retouch_once_alive
test_sweep_skipped_under_detect_only
test_sweep_noop_with_no_secondmate_meta
test_sweep_skips_mate_whose_liveness_lock_is_held
test_sweep_defers_silently_to_this_homes_own_liveness_episode
test_sweep_alerts_when_own_liveness_episode_is_stuck
test_sweep_skips_mate_whose_control_lock_is_held fresh
test_sweep_skips_mate_whose_control_lock_is_held stale
test_sweep_skips_mate_whose_control_lock_is_held unreadable
test_relaunch_waits_for_other_mates_relaunch_lock
test_sweep_refuses_relaunch_on_ledger_errors
test_remote_poll_probe_maps_states
test_remote_orca_poll_never_relaunches_onto_herdr
test_remote_orca_full_probe_accepts_orca_route
test_remote_poll_probe_unreachable_preserves_route
test_remote_probe_asks_a_down_host_once_per_pass
test_remote_probe_retries_once_on_transient_255_and_alerts_on_persistent_255
test_orca_missing_seat_relaunches_only_when_proven_gone
test_remote_unreadable_defers_first_and_alerts_on_second_consecutive_sweep

echo "# all fm-secondmate-liveness tests passed"
