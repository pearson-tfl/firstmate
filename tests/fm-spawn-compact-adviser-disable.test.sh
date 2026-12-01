#!/usr/bin/env bash
# tests/fm-spawn-compact-adviser-disable.test.sh - every agent this fleet
# launches must start with COMPACT_ADVISER_DISABLE=1 in its environment.
#
# The assertions never read bin/fm-spawn.sh's source. They drive the real spawn
# against a fake pane and a real isolated git worktree, then EXECUTE the launch
# command the pane actually received, under a synthetic pane environment, with
# the harness binary replaced by a probe that prints the environment it was
# started with. What the probe prints is what a real agent would have received.
#
# The remote second-mate route never reaches this path; its coverage lives in
# tests/fm-spawn-compact-adviser-disable-remote.test.sh.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

CONTROL="$ROOT/bin/fm-control.sh"
TMP_ROOT=$(fm_test_tmproot fm-spawn-compact-adviser)

# A synthetic pane value the launch must override rather than inherit: the
# switch is a floor, so a pane that already carries the wrong value still has to
# start its agent with 1.
CONTRARY=0

# make_case <name> <harness> <id>...
# Echoes "<case-dir>|<home>|<project>|<worktree>|<fakebin>|<launch-log>|<pane-log>".
make_case() {
  local name=$1 harness=$2 case_dir home proj wt fakebin launchlog panelog id
  shift 2
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt="$case_dir/wt"
  launchlog="$case_dir/launch.log"
  panelog="$case_dir/pane.log"
  fakebin=$(fm_test_make_spawn_fakebin "$case_dir/fake")
  fm_test_spawn_home "$home" "$harness"
  fm_git_worktree "$proj" "$wt" "wt-$name"
  for id in "$@"; do
    fm_test_spawn_brief "$home" "$id"
  done
  printf '%s\n' "$case_dir|$home|$proj|$wt|$fakebin|$launchlog|$panelog"
}

read_case() {
  IFS='|' read -r CASE_DIR HOME_DIR PROJ_DIR WT_DIR FAKEBIN_DIR LAUNCH_LOG PANE_LOG <<EOF
$1
EOF
}

run_case_spawn() {
  : > "$LAUNCH_LOG"
  : > "$PANE_LOG"
  FM_FAKE_LAUNCH_LOG="$LAUNCH_LOG" FM_FAKE_PANE_LOG="$PANE_LOG" \
    fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$@"
}

# Replace the harness binary with a probe that reports the single environment
# fact under test, so executing the emitted launch answers "what would the agent
# have seen" rather than "what does the command text look like".
install_env_probe() {  # <fakebin> <harness> [variable]
  cat > "$1/$2" <<SH
#!/bin/sh
printf '%s\n' "\${${3:-COMPACT_ADVISER_DISABLE}-unset}"
SH
  chmod +x "$1/$2"
}

# Run the emitted launch command in a synthetic pane shell. The pane carries the
# CONTRARY value, so a launch that merely forwarded the ambient environment
# would be caught here rather than reported as a pass.
#   emitted_launch_env <fakebin> <launch-log> <pane-log>
emitted_launch_env() {
  local fakebin=$1 launchlog=$2 panelog=$3 launch preamble
  launch=$(cat "$launchlog")
  # The pane exports run before the launch command in the real pane shell, so
  # replay them here in the same order: the filtered launch environment retains
  # what the pane holds, and dropping them would test a pane that never existed.
  preamble=$(grep '^export ' "$panelog")
  env -i HOME="$TMP_ROOT/pane-home" PATH="$fakebin:$PATH" TERM=xterm \
    TMUX=synthetic-pane COMPACT_ADVISER_DISABLE="$CONTRARY" \
    /bin/sh -c "$preamble
$launch"
}

pane_export_lines() { grep -c '^export COMPACT_ADVISER_DISABLE=1$' "$1" || true; }

assert_pane_export_precedes_launch() {  # <pane-log> <label>
  local panelog=$1 label=$2
  [ "$(pane_export_lines "$panelog")" = 1 ] \
    || fail "$label: the pane shell should receive exactly one compact-adviser export, got $(pane_export_lines "$panelog")"
  # Ordering: the export must ride the same pre-launch site as GOTMPDIR, which
  # is what makes it set before the agent process starts.
  local gotmp switch
  gotmp=$(grep -n '^export GOTMPDIR=' "$panelog" | tail -1 | cut -d: -f1)
  switch=$(grep -n '^export COMPACT_ADVISER_DISABLE=1$' "$panelog" | tail -1 | cut -d: -f1)
  [ -n "$gotmp" ] && [ -n "$switch" ] \
    || fail "$label: the pane log is missing the pre-launch exports"
  [ "$switch" -gt "$gotmp" ] \
    || fail "$label: the compact-adviser export must ride the GOTMPDIR pre-launch site (gotmp=$gotmp switch=$switch)"
}

test_ship_allowlist_absent() {
  local rec out status seen
  rec=$(make_case ship-open codex ship-open-a1)
  read_case "$rec"
  out=$(run_case_spawn ship-open-a1 "$PROJ_DIR" --mode no-mistakes --yolo off)
  status=$?
  expect_code 0 "$status" "ship spawn without an allowlist should succeed: $out"
  assert_pane_export_precedes_launch "$PANE_LOG" "ship, allowlist absent"
  install_env_probe "$FAKEBIN_DIR" codex
  seen=$(emitted_launch_env "$FAKEBIN_DIR" "$LAUNCH_LOG" "$PANE_LOG") \
    || fail "ship, allowlist absent: the emitted launch failed to run"
  assert_equals 1 "$seen" \
    "a ship worker launched with the ambient environment must start with the compact adviser disabled"
  pass "ship launch with no allowlist starts its agent with the compact-adviser switch on"
}

test_ship_allowlist_enabled() {
  local rec out status seen launch
  rec=$(make_case ship-filtered codex ship-filtered-a1)
  read_case "$rec"
  # An empty file is the strictest opt-in: the launch keeps Firstmate's own
  # operational floor and nothing else, so it is where a floor either holds or
  # is lost.
  : > "$HOME_DIR/config/launch-env-allowlist"
  out=$(run_case_spawn ship-filtered-a1 "$PROJ_DIR" --mode no-mistakes --yolo off)
  status=$?
  expect_code 0 "$status" "ship spawn under an allowlist should succeed: $out"
  assert_pane_export_precedes_launch "$PANE_LOG" "ship, allowlist enabled"
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" '/usr/bin/env -i' \
    "an enabled allowlist should launch under a cleared environment"
  install_env_probe "$FAKEBIN_DIR" codex
  seen=$(emitted_launch_env "$FAKEBIN_DIR" "$LAUNCH_LOG" "$PANE_LOG") \
    || fail "ship, allowlist enabled: the emitted launch failed to run"
  assert_equals 1 "$seen" \
    "a ship worker launched under the cleared allowlisted environment must still start with the compact adviser disabled"
  pass "ship launch under an enabled allowlist keeps the compact-adviser switch through the cleared environment"
}

# The floor must not depend on the pane export having landed: a pane whose
# export was lost still has to launch its agent with the switch on. Replaying
# the launch alone, with a contrary ambient value, is that case.
test_launch_command_carries_the_switch_without_the_pane_export() {
  local setting rec out status seen launch
  for setting in absent enabled; do
    rec=$(make_case "ship-nopane-$setting" codex "ship-nopane-$setting-a1")
    read_case "$rec"
    [ "$setting" = absent ] || : > "$HOME_DIR/config/launch-env-allowlist"
    out=$(run_case_spawn "ship-nopane-$setting-a1" "$PROJ_DIR" --mode no-mistakes --yolo off)
    status=$?
    expect_code 0 "$status" "allowlist=$setting spawn should succeed: $out"
    install_env_probe "$FAKEBIN_DIR" codex
    launch=$(cat "$LAUNCH_LOG")
    seen=$(env -i HOME="$TMP_ROOT/pane-home" PATH="$FAKEBIN_DIR:$PATH" TERM=xterm \
      TMUX=synthetic-pane COMPACT_ADVISER_DISABLE="$CONTRARY" \
      /bin/sh -c "$launch") \
      || fail "allowlist=$setting: the emitted launch failed to run without the pane exports"
    assert_equals 1 "$seen" \
      "allowlist=$setting: the launch command alone must set the compact-adviser switch, overriding a contrary pane value"
  done
  pass "the launch command sets the switch on its own, whichever allowlist posture is in force"
}

test_secondmate_launch() {
  local setting rec sm out status seen
  for setting in absent enabled; do
    rec=$(make_case "secondmate-$setting" codex "sm-$setting")
    read_case "$rec"
    [ "$setting" = absent ] || : > "$HOME_DIR/config/launch-env-allowlist"
    sm="$CASE_DIR/secondmate-home"
    mkdir -p "$sm/bin" "$sm/data"
    printf '# Firstmate\n' > "$sm/AGENTS.md"
    printf '%s\n' "sm-$setting" > "$sm/.fm-secondmate-home"
    printf 'charter for sm-%s\n' "$setting" > "$sm/data/charter.md"
    printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$sm/.gitignore"
    git -C "$sm" init -q -b main
    out=$(run_case_spawn "sm-$setting" "$sm" --secondmate)
    status=$?
    expect_code 0 "$status" "secondmate spawn with allowlist=$setting should succeed: $out"
    assert_pane_export_precedes_launch "$PANE_LOG" "secondmate, allowlist $setting"
    install_env_probe "$FAKEBIN_DIR" codex
    seen=$(emitted_launch_env "$FAKEBIN_DIR" "$LAUNCH_LOG" "$PANE_LOG") \
      || fail "secondmate, allowlist $setting: the emitted launch failed to run"
    assert_equals 1 "$seen" \
      "a secondmate launched with allowlist=$setting must start with the compact adviser disabled"
  done
  pass "a secondmate launch carries the compact-adviser switch in both allowlist postures"
}

# The steering doorbell names "$FM_TASK_INBOX" rather than a path, so every
# launch must hand its agent the absolute path of the task's own inbox. For a
# secondmate that inbox lives in the launching home's state, not its own. The
# cleared allowlist environment is where an ambient forward would be lost.
test_launch_exports_task_inbox() {
  local kind rec id sm out status seen want
  for kind in ship secondmate; do
    id="inbox-$kind-a1"
    rec=$(make_case "inbox-$kind" codex "$id")
    read_case "$rec"
    : > "$HOME_DIR/config/launch-env-allowlist"
    if [ "$kind" = ship ]; then
      out=$(run_case_spawn "$id" "$PROJ_DIR" --mode no-mistakes --yolo off)
    else
      sm="$CASE_DIR/secondmate-home"
      mkdir -p "$sm/bin" "$sm/data"
      printf '# Firstmate\n' > "$sm/AGENTS.md"
      printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
      printf 'charter for %s\n' "$id" > "$sm/data/charter.md"
      printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$sm/.gitignore"
      git -C "$sm" init -q -b main
      out=$(run_case_spawn "$id" "$sm" --secondmate)
    fi
    status=$?
    expect_code 0 "$status" "$kind spawn should succeed: $out"
    install_env_probe "$FAKEBIN_DIR" codex FM_TASK_INBOX
    seen=$(emitted_launch_env "$FAKEBIN_DIR" "$LAUNCH_LOG" "$PANE_LOG") \
      || fail "$kind: the emitted launch failed to run"
    want="$(cd "$HOME_DIR/state" && pwd -P)/$id.inbox"
    assert_equals "$want" "$seen" \
      "a $kind agent must start with FM_TASK_INBOX set to its absolute steering inbox"
  done
  pass "ship and secondmate launches export their absolute steering inbox as FM_TASK_INBOX"
}

# --- relaunch ---------------------------------------------------------------
#
# bin/fm-control.sh relaunch stops the agent and rebuilds the launch through
# bin/fm-spawn.sh --relaunch, so this drives the operator-facing verb rather
# than the rebuild alone. The stub below models just enough pane lifecycle for
# that transaction: the harness exit command leaves a bare shell behind, and the
# launch literal starts the harness again.
make_relaunch_stub() {  # <case-dir>
  local fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
D=$FM_FAKE_DIR
case "${1:-}" in
  send-keys)
    shift
    literal=0
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) shift 2 ;;
        -l) literal=1; shift ;;
        *) break ;;
      esac
    done
    payload=${1:-}
    if [ "$literal" = 1 ]; then
      case "$payload" in
        ". '"*"'")
          staged=${payload#". '"}
          staged=${staged%"'"}
          [ ! -f "$staged" ] || payload=$(cat "$staged")
          ;;
      esac
      printf '%s\n' "$payload" >> "$D/literal"
      case "$payload" in
        /exit|/quit) printf 'zsh' > "$D/command" ;;
        *'fm-skill-opener.sh'*'encode'*) printf 'codex' > "$D/command" ;;
      esac
    else
      printf '%s\n' "$payload" >> "$D/keys"
    fi
    exit 0 ;;
  display-message)
    for a in "$@"; do
      case "$a" in
        *pane_id*) printf '%%901\n'; exit 0 ;;
        *cursor_y*) printf '1\n'; exit 0 ;;
        *pane_current_command*) cat "$D/command"; printf '\n'; exit 0 ;;
        *pane_current_path*) cat "$D/cwd"; printf '\n'; exit 0 ;;
      esac
    done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane) printf '╭────╮\n│    │\n╰────╯\n'; exit 0 ;;
  list-windows) [ -f "$D/windows" ] && cat "$D/windows"; exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"
  cat > "$fb/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$fb/sleep"
}

test_relaunch_rebuilds_the_switch() {
  local setting dir home proj wt id out status seen launch preamble
  for setting in absent enabled; do
    id="relaunch-$setting-a1"
    dir="$TMP_ROOT/relaunch-$setting"
    home="$dir/home"
    proj="$dir/proj"
    wt="$dir/wt"
    mkdir -p "$home/state" "$home/data" "$home/config" "$home/projects" "$dir/fake"
    touch "$home/state/.last-watcher-beat"
    [ "$setting" = absent ] || : > "$home/config/launch-env-allowlist"
    make_relaunch_stub "$dir"
    fm_git_worktree "$proj" "$wt" "wt-relaunch-$setting"
    fm_test_spawn_brief "$home" "$id"
    : > "$dir/fake/literal"
    : > "$dir/fake/keys"
    printf 'codex' > "$dir/fake/command"
    printf '%s\n' "fm-$id" > "$dir/fake/windows"
    printf '%s' "$wt" > "$dir/fake/cwd"
    {
      echo "window=fmses:fm-$id"
      echo "endpoint_task_id=$id"
      echo "worktree=$wt"
      echo "project=$proj"
      echo "harness=codex"
      echo "kind=ship"
      echo "mode=no-mistakes"
      echo "yolo=off"
      echo "tasktmp=$dir/tasktmp"
      echo "model=default"
      echo "effort=default"
    } > "$home/state/$id.meta"

    mkdir -p "$dir/user-home"
    out=$(env PATH="$dir/fakebin:$PATH" FM_HOME="$home" FM_FAKE_DIR="$dir/fake" \
      HOME="$dir/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 \
      FM_CONTROL_POLL=0.01 FM_CONTROL_EXIT_WAIT=0.05 FM_CONTROL_LAUNCH_WAIT=0.05 \
      "$CONTROL" "$id" relaunch --note 'replacement continues the same task' 2>&1)
    status=$?
    expect_code 0 "$status" "relaunch with allowlist=$setting should succeed: $out"

    grep -qx 'export COMPACT_ADVISER_DISABLE=1' "$dir/fake/keys" \
      || fail "relaunch with allowlist=$setting did not re-export the compact-adviser switch into the pane"
    launch=$(grep 'fm-skill-opener.sh' "$dir/fake/literal" | tail -1)
    [ -n "$launch" ] || fail "relaunch with allowlist=$setting sent no replacement launch command"
    install_env_probe "$dir/fakebin" codex
    preamble=$(grep '^export ' "$dir/fake/keys")
    seen=$(env -i HOME="$dir/user-home" PATH="$dir/fakebin:$PATH" TERM=xterm \
      TMUX=synthetic-pane COMPACT_ADVISER_DISABLE="$CONTRARY" \
      /bin/sh -c "$preamble
$launch") \
      || fail "relaunch with allowlist=$setting: the replacement launch failed to run"
    assert_equals 1 "$seen" \
      "a relaunched agent with allowlist=$setting must start with the compact adviser disabled, exactly as a fresh spawn does"
  done
  pass "relaunch rebuilds the compact-adviser switch for the replacement agent in both allowlist postures"
}

# A command-prefix assignment only covers the first simple command. A raw
# compound launch such as `cd <dir> && <probe>` must still start the probe with
# the switch on, so this drives that escape hatch and executes the pane's
# launch under a contrary ambient value.
test_raw_compound_launch_command_carries_the_switch() {
  local rec out status seen launch probe_dir
  rec=$(make_case raw-compound claude raw-compound-a1)
  read_case "$rec"
  printf '%s\n' '{"rules":[{"when":"current events","use":{"harness":"grok","model":"grok-4","effort":"high"}}],"default":{"harness":"codex","model":"gpt-5","effort":"medium"}}' \
    > "$HOME_DIR/config/crew-dispatch.json"

  probe_dir="$CASE_DIR/agent-cwd"
  mkdir -p "$probe_dir"
  cat > "$probe_dir/probe" <<'SH'
#!/bin/sh
printf '%s\n' "${COMPACT_ADVISER_DISABLE-unset}"
SH
  chmod +x "$probe_dir/probe"

  out=$(run_case_spawn raw-compound-a1 "$PROJ_DIR" --mode no-mistakes --yolo off \
    "cd $probe_dir && ./probe")
  status=$?
  expect_code 0 "$status" "raw compound launch spawn should succeed: $out"
  launch=$(cat "$LAUNCH_LOG")
  [ -n "$launch" ] || fail "raw compound launch spawn sent no launch command"
  seen=$(env -i HOME="$TMP_ROOT/pane-home" PATH="$FAKEBIN_DIR:$PATH" TERM=xterm \
    TMUX=synthetic-pane COMPACT_ADVISER_DISABLE="$CONTRARY" \
    /bin/sh -c "$launch") \
    || fail "raw compound launch: the emitted launch failed to run"
  assert_equals 1 "$seen" \
    "a raw compound launch must start its agent with the compact adviser disabled, even after cd"
  pass "a compound raw launch-command still starts its agent with the compact-adviser switch on"
}

test_launch_preserves_literal_home_and_brief_paths() {
  local name rec id out status seen want brief
  for name in normal literal; do
    id="path-$name-a1"
    rec=$(make_case "path-$name" codex "$id")
    read_case "$rec"
    if [ "$name" = literal ]; then
      mv "$HOME_DIR" "$CASE_DIR/R&D \"double\" 'single' home"
      HOME_DIR="$CASE_DIR/R&D \"double\" 'single' home"
    fi
    out=$(run_case_spawn "$id" "$PROJ_DIR" --mode no-mistakes --yolo off)
    status=$?
    expect_code 0 "$status" "$name path spawn should succeed: $out"
    # Capture the environment and final prompt received by the fake agent.
    cat > "$FAKEBIN_DIR/codex" <<'SH'
#!/bin/sh
printf '%s\n' "$FM_TASK_INBOX"
for arg do :; done
printf '%s\n' "$arg"
SH
    chmod +x "$FAKEBIN_DIR/codex"
    seen=$(emitted_launch_env "$FAKEBIN_DIR" "$LAUNCH_LOG" "$PANE_LOG") \
      || fail "$name path: the emitted launch failed to run"
    brief=$("$ROOT/bin/fm-skill-opener.sh" codex encode "$HOME_DIR/data/$id/launch-brief.md")
    want="$(cd "$HOME_DIR/state" && pwd -P)/$id.inbox
$brief"
    assert_equals "$want" "$seen" "$name path: launch changed the home or brief bytes"
  done
  pass "launch preserves literal ampersands, quotes and spaces in home and brief paths"
}

# --- secondmate opt-in (config/compact-adviser) ---------------------------
#
# With the home-local opt-in, a secondmate launch drops the kill switch, turns on
# function hooks, clears TYPESAFE_BASE, and reads TYPESAFE_API_KEY from the file
# the config names inside the launched shell. Ship and scout launches ignore it.
# The key is random per run and never written to any tracked file; the probe
# reports only whether the variable equals the file's contents.
KEY_DIR="$TMP_ROOT/keystore"
KEY_FILE="$KEY_DIR/typesafe.key"
(umask 077 && mkdir -p "$KEY_DIR" && od -An -N24 -tx1 /dev/urandom | tr -d ' \n' > "$KEY_FILE") \
  || fail "could not create the synthetic key file"
chmod 600 "$KEY_FILE" || fail "could not set the synthetic key file mode"
KEY_VALUE=$(cat "$KEY_FILE")
[ -n "$KEY_VALUE" ] || fail "the synthetic key file is empty"

opt_in() { printf '%s\n' "$KEY_FILE" > "$1/config/compact-adviser"; }

install_adviser_probe() {  # <fakebin> <harness>
  cat > "$1/$2" <<SH
#!/bin/sh
key=unset
if [ -n "\${TYPESAFE_API_KEY+x}" ]; then
  if [ "\$TYPESAFE_API_KEY" = "\$(cat '$KEY_FILE')" ]; then key=file; else key=other; fi
fi
printf 'CAD=%s FH=%s TB=%s KEY=%s\n' "\${COMPACT_ADVISER_DISABLE-unset}" \
  "\${CLAUDE_CODE_ENABLE_FUNCTION_HOOKS-unset}" "\${TYPESAFE_BASE-unset}" "\$key"
SH
  chmod +x "$1/$2"
}

make_secondmate_home() {  # <dir> <id>
  mkdir -p "$1/bin" "$1/data"
  printf '# Firstmate\n' > "$1/AGENTS.md"
  printf '%s\n' "$2" > "$1/.fm-secondmate-home"
  printf 'charter for %s\n' "$2" > "$1/data/charter.md"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$1/.gitignore"
  git -C "$1" init -q -b main
}

# Replay a launch under a pane that already carries the kill switch and a
# TYPESAFE_BASE, the values an opted-in secondmate must clear.
#   adviser_launch_env <fakebin> <preamble> <launch>
adviser_launch_env() {
  env -i HOME="$TMP_ROOT/pane-home" PATH="$1:$PATH" TERM=xterm TMUX=synthetic-pane \
    COMPACT_ADVISER_DISABLE=1 TYPESAFE_BASE=https://contrary.invalid \
    /bin/sh -c "$2
$3"
}

# No file under the case directory - launch text, pane log, staged launch files,
# records - and no spawn output may hold the key value.
assert_no_key_leak() {  # <label> <dir> [text]
  if grep -rqF -- "$KEY_VALUE" "$2" 2>/dev/null; then
    fail "$1: the key value leaked into $(grep -rlF -- "$KEY_VALUE" "$2" | head -1)"
  fi
  case "${3:-}" in *"$KEY_VALUE"*) fail "$1: the key value leaked into spawn output" ;; esac
}

expect_adviser_env() {  # <label> <kind> <optin> <seen>
  local want
  if [ "$2" = secondmate ] && [ "$3" = present ]; then
    want='CAD=unset FH=1 TB=unset KEY=file'
  else
    want='CAD=1 FH=unset'
  fi
  case "$4" in
    "$want"*) ;;
    *) fail "$1: expected '$want', got '$4'" ;;
  esac
  case "$4" in *KEY=file*) [ "$2" = secondmate ] && [ "$3" = present ] || fail "$1: only an opted-in secondmate may receive the key" ;; esac
}

# spawn_adviser_cell <kind> <optin> <route>; route is fresh, allowlist, or raw.
spawn_adviser_cell() {
  local kind=$1 optin=$2 route=$3 name id rec out status seen preamble launch sm harness=codex
  name="adv-$kind-$optin-$route"
  id="$name-a1"
  rec=$(make_case "$name" "$harness" "$id")
  read_case "$rec"
  [ "$optin" = absent ] || opt_in "$HOME_DIR"
  [ "$route" != allowlist ] || : > "$HOME_DIR/config/launch-env-allowlist"
  install_adviser_probe "$FAKEBIN_DIR" "$harness"
  case "$kind" in
    secondmate)
      sm="$CASE_DIR/secondmate-home"
      make_secondmate_home "$sm" "$id"
      if [ "$route" = raw ]; then
        out=$(run_case_spawn "$id" "$sm" "cd $FAKEBIN_DIR && ./$harness" --secondmate)
      else
        out=$(run_case_spawn "$id" "$sm" --secondmate)
      fi
      ;;
    *)
      set -- "$id" "$PROJ_DIR" --mode no-mistakes --yolo off
      [ "$kind" != scout ] || set -- "$id" "$PROJ_DIR" --scout
      [ "$route" != raw ] || set -- "$@" "cd $FAKEBIN_DIR && ./$harness"
      out=$(run_case_spawn "$@")
      ;;
  esac
  status=$?
  expect_code 0 "$status" "$name: spawn should succeed: $out"
  launch=$(cat "$LAUNCH_LOG")
  [ -n "$launch" ] || fail "$name: no launch command was sent"
  preamble=$(grep '^export \|^unset ' "$PANE_LOG")
  seen=$(adviser_launch_env "$FAKEBIN_DIR" "$preamble" "$launch") || fail "$name: the emitted launch failed to run"
  expect_adviser_env "$name, pane exports then launch" "$kind" "$optin" "$seen"
  seen=$(adviser_launch_env "$FAKEBIN_DIR" '' "$launch") || fail "$name: the launch alone failed to run"
  expect_adviser_env "$name, launch alone" "$kind" "$optin" "$seen"
  # The pane shell itself: after the pre-launch lines, later commands in that
  # shell see the same switch posture.
  seen=$(adviser_launch_env "$FAKEBIN_DIR" "$preamble" "$harness") || fail "$name: the pane shell replay failed to run"
  case "$kind/$optin" in
    secondmate/present) case "$seen" in 'CAD=unset FH=1 TB=unset'*) ;; *) fail "$name: the pane shell should drop the switch and TYPESAFE_BASE and set function hooks, got '$seen'" ;; esac ;;
    *) case "$seen" in 'CAD=1 '*) ;; *) fail "$name: the pane shell should keep the switch on, got '$seen'" ;; esac ;;
  esac
  assert_no_key_leak "$name" "$CASE_DIR" "$out"
}

# Relaunch through the operator verb rebuilds the opted-in posture: a fresh
# spawn writes the genuine record, then bin/fm-control.sh relaunch replaces the
# agent through the relaunch stub, and the replacement launch is replayed.
relaunch_adviser_cell() {  # <kind> <optin> <allowlist>
  local kind=$1 optin=$2 allowlist=$3 name id rec out status target launch preamble seen
  name="advre-$kind-$optin-$allowlist"
  id="$name-a1"
  rec=$(make_case "$name" codex "$id")
  read_case "$rec"
  [ "$optin" = absent ] || opt_in "$HOME_DIR"
  [ "$allowlist" = absent ] || : > "$HOME_DIR/config/launch-env-allowlist"
  if [ "$kind" = secondmate ]; then
    target="$CASE_DIR/secondmate-home"
    make_secondmate_home "$target" "$id"
    out=$(run_case_spawn "$id" "$target" --secondmate)
  else
    target=$WT_DIR
    out=$(run_case_spawn "$id" "$PROJ_DIR" --mode no-mistakes --yolo off)
  fi
  status=$?
  expect_code 0 "$status" "$name: fresh spawn should succeed: $out"
  make_relaunch_stub "$CASE_DIR"
  # The real no-mistakes would start a background update check under the
  # throwaway HOME that can outlive the case and race fixture cleanup.
  printf '#!/bin/sh\nexit 0\n' > "$CASE_DIR/fakebin/no-mistakes"
  chmod +x "$CASE_DIR/fakebin/no-mistakes"
  mkdir -p "$CASE_DIR/fake"
  : > "$CASE_DIR/fake/literal"
  : > "$CASE_DIR/fake/keys"
  printf 'codex' > "$CASE_DIR/fake/command"
  printf '%s\n' "fm-$id" > "$CASE_DIR/fake/windows"
  printf '%s' "$(cd "$target" && pwd -P)" > "$CASE_DIR/fake/cwd"
  out=$(env PATH="$CASE_DIR/fakebin:$PATH" FM_HOME="$HOME_DIR" FM_FAKE_DIR="$CASE_DIR/fake" \
    HOME="$HOME_DIR/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_CONTROL_POLL=0.01 FM_CONTROL_EXIT_WAIT=0.05 FM_CONTROL_LAUNCH_WAIT=0.05 \
    "$CONTROL" "$id" relaunch --note 'replacement continues the same task' 2>&1)
  status=$?
  expect_code 0 "$status" "$name: relaunch should succeed: $out"
  launch=$(grep 'fm-skill-opener.sh' "$CASE_DIR/fake/literal" | tail -1)
  [ -n "$launch" ] || fail "$name: relaunch sent no replacement launch command"
  install_adviser_probe "$CASE_DIR/fakebin" codex
  preamble=$(grep '^export \|^unset ' "$CASE_DIR/fake/keys")
  seen=$(adviser_launch_env "$CASE_DIR/fakebin" "$preamble" "$launch") || fail "$name: the replacement launch failed to run"
  expect_adviser_env "$name, relaunch" "$kind" "$optin" "$seen"
  seen=$(adviser_launch_env "$CASE_DIR/fakebin" '' "$launch") || fail "$name: the replacement launch alone failed to run"
  expect_adviser_env "$name, relaunch launch alone" "$kind" "$optin" "$seen"
  assert_no_key_leak "$name" "$CASE_DIR" "$out"
}

# A present opt-in that names an unsafe key file refuses a secondmate launch
# before anything reaches the pane; a ship ignores the file. A key file that
# vanishes after the spawn makes the launched shell refuse the agent.
test_compact_adviser_optin_refusals() {
  local bad rec id out status sm keyrepo seen
  keyrepo="$TMP_ROOT/key-in-repo"
  git init -q "$keyrepo"
  (umask 077 && printf 'placeholder\n' > "$keyrepo/k") && chmod 600 "$keyrepo/k"
  (umask 077 && printf 'placeholder\n' > "$KEY_DIR/loose") && chmod 644 "$KEY_DIR/loose"
  ln -sf "$KEY_FILE" "$KEY_DIR/link"
  for bad in relative missing loose link repo; do
    id="advbad-$bad-a1"
    rec=$(make_case "advbad-$bad" codex "$id")
    read_case "$rec"
    case "$bad" in
      relative) printf 'keystore/typesafe.key\n' ;;
      missing) printf '%s\n' "$KEY_DIR/absent" ;;
      loose) printf '%s\n' "$KEY_DIR/loose" ;;
      link) printf '%s\n' "$KEY_DIR/link" ;;
      repo) printf '%s\n' "$keyrepo/k" ;;
    esac > "$HOME_DIR/config/compact-adviser"
    sm="$CASE_DIR/secondmate-home"
    make_secondmate_home "$sm" "$id"
    out=$(run_case_spawn "$id" "$sm" --secondmate)
    status=$?
    [ "$status" -ne 0 ] || fail "advbad-$bad: a secondmate spawn must refuse an unsafe opt-in: $out"
    assert_contains "$out" "config/compact-adviser" "advbad-$bad: the refusal must name config/compact-adviser"
    [ ! -s "$LAUNCH_LOG" ] || fail "advbad-$bad: nothing may reach the pane before the refusal"
  done
  rec=$(make_case advship-bad codex advship-bad-a1)
  read_case "$rec"
  printf 'not-absolute\n' > "$HOME_DIR/config/compact-adviser"
  out=$(run_case_spawn advship-bad-a1 "$PROJ_DIR" --mode no-mistakes --yolo off)
  expect_code 0 $? "a ship spawn ignores config/compact-adviser: $out"

  # The key file disappears between spawn and launch.
  id=advgone-a1
  rec=$(make_case advgone codex "$id")
  read_case "$rec"
  (umask 077 && printf 'placeholder\n' > "$KEY_DIR/gone") && chmod 600 "$KEY_DIR/gone"
  printf '%s\n' "$KEY_DIR/gone" > "$HOME_DIR/config/compact-adviser"
  sm="$CASE_DIR/secondmate-home"
  make_secondmate_home "$sm" "$id"
  out=$(run_case_spawn "$id" "$sm" --secondmate)
  expect_code 0 $? "advgone: spawn should succeed while the key file exists: $out"
  rm -f "$KEY_DIR/gone"
  install_adviser_probe "$FAKEBIN_DIR" codex
  seen=$(adviser_launch_env "$FAKEBIN_DIR" '' "$(cat "$LAUNCH_LOG")" 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "advgone: a launch whose key file is gone must not start the agent, got '$seen'"
  case "$seen" in *CAD=*) fail "advgone: the agent started without its key: $seen" ;; esac
  assert_contains "$seen" "cannot read the compact-adviser key file" "advgone: the refusal must say why"
  pass "an unsafe or vanished compact-adviser key file refuses the secondmate launch; a ship ignores the opt-in"
}

test_compact_adviser_optin_matrix() {
  local kind optin route
  for kind in secondmate ship scout; do
    for optin in present absent; do
      for route in fresh allowlist raw; do
        spawn_adviser_cell "$kind" "$optin" "$route"
      done
      relaunch_adviser_cell "$kind" "$optin" absent
      relaunch_adviser_cell "$kind" "$optin" enabled
    done
  done
  pass "the compact-adviser opt-in reaches only secondmates, on fresh, relaunch, allowlist-filtered and raw launches"
}

test_launch_preserves_literal_home_and_brief_paths
test_ship_allowlist_absent
test_ship_allowlist_enabled
test_launch_command_carries_the_switch_without_the_pane_export
test_secondmate_launch
test_launch_exports_task_inbox
test_relaunch_rebuilds_the_switch
test_raw_compound_launch_command_carries_the_switch
test_compact_adviser_optin_matrix
test_compact_adviser_optin_refusals
