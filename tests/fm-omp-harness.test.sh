#!/usr/bin/env bash
# Portable OMP regression: identity, launch/posture/model validation, busy state,
# ownership and primary supervision with real processes and a fake OMP/Node API.
# Vendor identity, settings and events also need the real drift guard:
# FM_OMP_LIVE_E2E=1 tests/fm-omp-primary-live-e2e.test.sh
# Neither this logic suite nor that live guard replaces the other.
#
# The load-bearing contracts:
#   1. omp publishes no marker; the anchored process name `omp` is the ancestry
#      evidence, and ompd/comp never identify.
#   2. FM_OMP_HARNESS=omp is a precedence override that needs a real omp
#      ancestor: it beats an inherited CLAUDECODE under omp and is inert when it
#      leaks into a worker whose ancestry holds no omp.
#   3. Every omp launch clears foreign markers, carries the tracked posture
#      overlay, --auto-approve, --cwd, and (for a crewmate) one -e pointing at
#      state/<id>.omp-ext.ts; a secondmate launch names that same busy -e and
#      nothing else, leaving its primary extensions to auto-discovery.
#   4. A <provider>/<id> model is validated only when `omp models --json` lists
#      that provider; an unlisted provider passes through with a notice.
#   5. Busy state: agent_start is busy, agent_end with willContinue stays busy,
#      a plain agent_end is idle, turn_end is a notification only.
#   6. The turn-end guard extension compels one continuation on exit 2 and
#      stands down when the payload already carries stop_hook_active.
#   7. The watch extension arms through fm_watch_arm_omp and delivers an
#      actionable close as one follow-up.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

# shellcheck source=bin/fm-busy-lib.sh
. "$ROOT/bin/fm-busy-lib.sh"
# shellcheck source=bin/fm-composer-lib.sh
. "$ROOT/bin/fm-composer-lib.sh"
# shellcheck source=bin/fm-control-lib.sh
. "$ROOT/bin/fm-control-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$ROOT/bin/fm-session-lock-lib.sh"

HARNESS="$ROOT/bin/fm-harness.sh"
TMP_ROOT=$(fm_test_tmproot fm-omp-harness)
export NODE_NO_WARNINGS=1

# Bun-script attribution is opt-in at the tmux probe, not a change to every
# backend that consumes the generic process classifier.
# shellcheck source=bin/fm-agent-process-lib.sh
. "$ROOT/bin/fm-agent-process-lib.sh"
# shellcheck source=bin/fm-omp-profile-lib.sh
. "$ROOT/bin/fm-omp-profile-lib.sh"
mkdir -p "$TMP_ROOT/script-bin" "$TMP_ROOT/node_modules/@oh-my-pi/pi-coding-agent/dist" "$TMP_ROOT/unrelated"
printf '// package entry fixture\n' > "$TMP_ROOT/node_modules/@oh-my-pi/pi-coding-agent/dist/cli.js"
chmod +x "$TMP_ROOT/node_modules/@oh-my-pi/pi-coding-agent/dist/cli.js"
mkdir -p "$TMP_ROOT/unrelated/@oh-my-pi/pi-coding-agent/dist"
printf '// unrelated package-shaped script\n' > "$TMP_ROOT/unrelated/@oh-my-pi/pi-coding-agent/dist/cli.js"
printf '// unrelated script\n' > "$TMP_ROOT/unrelated/omp"
ln -s ../node_modules/@oh-my-pi/pi-coding-agent/dist/cli.js "$TMP_ROOT/script-bin/omp"
for args in "bun $TMP_ROOT/script-bin/omp --profile slowgp" \
  "bun $TMP_ROOT/node_modules/@oh-my-pi/pi-coding-agent/dist/cli.js"; do
  PATH="$TMP_ROOT/script-bin:$PATH" fm_agent_process_omp_args "$args" \
    || fail "tmux's Bun-script omp identity must accept the installed package entry"
  [ "$(fm_agent_process_classify bun bun "$args")" = other ] \
    || fail "the generic backend process classifier must remain unchanged"
done
for args in 'bun' 'bun /app/server.js --cwd /tmp/omp' 'bun -e omp' \
  'bun /app/ompd' 'bun /app/comp' 'node /app/omp' "bun $TMP_ROOT/unrelated/omp" \
  "bun $TMP_ROOT/unrelated/@oh-my-pi/pi-coding-agent/dist/cli.js"; do
  if PATH="$TMP_ROOT/script-bin:$PATH" fm_agent_process_omp_args "$args"; then
    fail "a stranger's Bun script must remain unattributed: $args"
  fi
  [ "$(fm_agent_process_classify bun bun "$args")" = other ] \
    || fail "a stranger's interpreter must remain unattributed: $args"
done
pass "omp script identity: tmux accepts the package entry; generic backend classification is unchanged"

# Since 23 Nov 2026 ~/.bun/bin/omp can be the Bun-compiled executable itself,
# which still runs as comm=bun with argv `bun <abs path to omp> ...`. The
# fixture is a regular executable file; it is never executed.
mkdir -p "$TMP_ROOT/compiled-bin" "$TMP_ROOT/stranger-bin" "$TMP_ROOT/home/.bun/bin"
for omp_file in "$TMP_ROOT/compiled-bin/omp" "$TMP_ROOT/stranger-bin/omp" "$TMP_ROOT/home/.bun/bin/omp"; do
  printf 'compiled omp fixture\n' > "$omp_file"
  chmod +x "$omp_file"
done
PATH="$TMP_ROOT/compiled-bin:$PATH" fm_agent_process_omp_args "bun $TMP_ROOT/compiled-bin/omp --profile sub2 --cwd /tmp/x" \
  || fail "tmux's omp identity must accept the installed compiled omp binary"
if PATH="$TMP_ROOT/compiled-bin:$PATH" fm_agent_process_omp_args "bun $TMP_ROOT/stranger-bin/omp --profile sub2"; then
  fail "an executable merely named omp that is not the installed omp must remain unattributed"
fi
# The primary seat's PATH may lack ~/.bun/bin: fall back to the default install.
HOME="$TMP_ROOT/home" PATH=/usr/bin:/bin fm_agent_process_omp_args "bun $TMP_ROOT/home/.bun/bin/omp --profile sub2" \
  || fail "with omp absent from PATH, the default ~/.bun/bin/omp must still be the installed omp"
if HOME="$TMP_ROOT/home" PATH=/usr/bin:/bin fm_agent_process_omp_args "bun $TMP_ROOT/stranger-bin/omp"; then
  fail "the ~/.bun/bin fallback must not attribute a stranger named omp"
fi
if HOME="$TMP_ROOT/no-such-home" PATH=/usr/bin:/bin fm_agent_process_omp_args "bun $TMP_ROOT/compiled-bin/omp"; then
  fail "with no omp installed anywhere, nothing is the installed omp"
fi
pass "omp compiled-binary identity: the installed binary is accepted, from PATH or ~/.bun/bin; a stranger named omp is not"

# A process whose kernel-recorded identity is the bare name `omp`: a SYMLINK to
# the system shell, never a copy (a copied platform binary fails macOS code
# signing). macOS reports the symlink name through `ps -o comm=`, which is the
# exact signal under test. Every `-c` body below ends in a no-op so bash does
# not exec-optimize the single command away and replace the named process.
make_named_shells() {  # <dir> -> echoes <bindir>
  local dir=$1 name
  mkdir -p "$dir"
  for name in omp ompd comp; do
    ln -sf /bin/bash "$dir/$name"
  done
  printf '%s' "$dir"
}

# --- 1. Detection --------------------------------------------------------------

test_detection_anchored_name_and_marker_precedence() {
  local bin out
  bin=$(make_named_shells "$TMP_ROOT/named")
  # shellcheck disable=SC2016 # the quoted body expands inside the named shell
  out=$(env -u CLAUDECODE -u FM_OMP_HARNESS -u PI_CODING_AGENT -u CURSOR_AGENT -u CURSOR_INVOKED_AS \
    "$bin/omp" -c '"$1"; :' _ "$HARNESS")
  [ "$out" = omp ] || fail "a process named omp must detect as omp, got '$out'"
  for decoy in ompd comp; do
    # shellcheck disable=SC2016 # the quoted body expands inside the named shell
    out=$(env -u CLAUDECODE -u FM_OMP_HARNESS -u PI_CODING_AGENT -u CURSOR_AGENT -u CURSOR_INVOKED_AS \
      "$bin/$decoy" -c '"$1"; :' _ "$HARNESS")
    [ "$out" != omp ] || fail "'$decoy' merely contains omp and must not detect as omp"
  done
  # The marker beats an inherited CLAUDECODE only under a real omp ancestor.
  # shellcheck disable=SC2016 # the quoted body expands inside the named shell
  out=$(env -u PI_CODING_AGENT -u CURSOR_AGENT -u CURSOR_INVOKED_AS CLAUDECODE=1 FM_OMP_HARNESS=omp \
    "$bin/omp" -c '"$1"; :' _ "$HARNESS")
  [ "$out" = omp ] || fail "FM_OMP_HARNESS under an omp ancestor must outrank an inherited CLAUDECODE, got '$out'"
  # ...and is inert when it leaks into a worker with no omp ancestor.
  # shellcheck disable=SC2016 # the quoted body expands inside the named shell
  out=$(env -u PI_CODING_AGENT -u CURSOR_AGENT -u CURSOR_INVOKED_AS CLAUDECODE=1 FM_OMP_HARNESS=omp \
    bash -c '"$1"; :' _ "$HARNESS")
  [ "$out" = claude ] || fail "a leaked FM_OMP_HARNESS without an omp ancestor must not relabel a claude worker, got '$out'"
  pass "fm-harness: omp detects by its anchored name; the marker is a precedence override that needs real omp ancestry"
}

test_lock_identity_and_liveness_classification() {
  fm_harness_process_matches omp '' || fail "session-lock identity must accept the exact omp name"
  fm_harness_process_matches /usr/local/bin/omp 'omp --cwd /x' || fail "session-lock identity must accept an omp path"
  ! fm_harness_process_matches ompd '' || fail "session-lock identity must not accept ompd"
  ! fm_harness_process_matches comp '' || fail "session-lock identity must not accept comp"
  # shellcheck source=bin/fm-backend.sh
  . "$ROOT/bin/fm-backend.sh"
  fm_backend_source tmux || fail "fm_backend_source tmux failed"
  [ "$(fm_agent_process_classify_name omp)" = agent ] || fail "tmux liveness must classify omp as an agent"
  [ "$(fm_agent_process_classify_name /opt/omp/bin/omp)" = agent ] || fail "tmux liveness must classify an omp path as an agent"
  [ "$(fm_agent_process_classify_name ompd)" != agent ] || fail "tmux liveness must not classify ompd as an agent"
  [ "$(fm_agent_process_classify_name comp)" != agent ] || fail "tmux liveness must not classify comp as an agent"
  pass "session lock and tmux liveness: omp is anchored, decoys stay out"
}

# --- 2. Launch ---------------------------------------------------------------

# A fake omp that answers `models --json` with a two-provider catalog and exits
# 0 for everything else (the launch itself is only recorded by the fake tmux).
make_fake_omp() {  # <fakebin>
  # A leading --profile <name> selects that profile's catalog, which also lists
  # one model of its own, so a catalog check read under the wrong profile shows.
  cat > "$1/omp" <<'SH'
#!/usr/bin/env bash
profile=
if [ "${1:-}" = --profile ]; then profile=$2; shift 2; fi
case "$1" in
  models)
    if [ -n "$profile" ]; then
      printf '%s\n' '{"models":[{"provider":"openai-codex","id":"gpt-6-astra","selector":"openai-codex/gpt-6-astra"},{"provider":"openai-codex","id":"gpt-6-'"$profile"'","selector":"openai-codex/gpt-6-'"$profile"'"}]}'
    else
      printf '%s\n' '{"models":[{"provider":"openai-codex","id":"gpt-6-astra","selector":"openai-codex/gpt-6-astra"},{"provider":"ollama","id":"qwen3:8b","selector":"ollama/qwen3:8b"}]}'
    fi
    ;;
esac
exit 0
SH
  chmod +x "$1/omp"
}

make_spawn_case() {  # <name> <harness> <id>
  local name=$1 harness=$2 id=$3 case_dir home proj wt fakebin
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt="$case_dir/wt"
  fakebin=$(make_spawn_fakebin "$case_dir/fake" claude)
  make_fake_omp "$fakebin"
  fm_test_spawn_home "$home" "$harness"
  fm_git_worktree "$proj" "$wt" "wt-$name"
  fm_test_spawn_brief "$home" "$id"
  tail -n +2 "$home/data/$id/brief.md" > "$case_dir/knowledge-brief"
  mv "$case_dir/knowledge-brief" "$home/data/$id/brief.md"
  : > "$case_dir/launch.log"
  printf '%s\n' "$case_dir|$home|$proj|$wt|$fakebin|$case_dir/launch.log"
}

read_case_record() {
  # shellcheck disable=SC2034 # CASE_DIR is part of the shared record shape
  IFS='|' read -r CASE_DIR HOME_DIR PROJ_DIR WT_DIR FAKEBIN_DIR LAUNCH_LOG <<EOF
$1
EOF
}

run_scout_spawn() {  # <home> <wt> <fakebin> <launch-log> <spawn-args...>
  local home=$1 wt=$2 fakebin=$3 launchlog=$4
  shift 4
  FM_FAKE_LAUNCH_LOG="$launchlog" fm_test_run_spawn "$home" "$wt" "$fakebin" "$@" --scout
}

test_worker_posture_overlay_pins() {
  # The overlay is the public config artifact passed to omp, not shell source.
  # Read its two-level scalar settings independently of ordering and comments.
  local pins
  pins=$(awk '
    /^[a-zA-Z][a-zA-Z]*:/ { section=$1; sub(/:$/, "", section); next }
    /^  [a-zA-Z][a-zA-Z]*:/ {
      key=$1; sub(/:$/, "", key)
      print section "." key "=" $2
    }
  ' "$ROOT/.omp/fm-worker-overlay.yml") || fail "could not read the omp worker posture overlay"
  local pin
  for pin in composer.shape=borderless composer.predictions=false \
    plan.defaultOnStartup=false prewalk.enabled=false retry.usageReservePolicy=auto; do
    printf '%s\n' "$pins" | grep -Fxq "$pin" \
      || fail "omp worker posture must pin $pin, got: $pins"
  done
  pass "omp worker posture pins a readable, prediction-free composer and unattended execution"
}

test_spawn_launch_line_and_worker_wiring() {
  local rec id=omp-launch-q1 out status launch state
  rec=$(make_spawn_case launch omp "$id")
  read_case_record "$rec"
  out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp --model openai-codex/gpt-6-astra --effort medium)
  status=$?
  expect_code 0 "$status" "omp scout spawn should succeed: $out"
  assert_contains "$out" "spawned $id harness=omp" "spawn did not report the omp harness"
  state="$HOME_DIR/state"
  assert_grep "harness=omp" "$state/$id.meta" "meta missing harness=omp"
  assert_grep "model=openai-codex/gpt-6-astra" "$state/$id.meta" "meta missing the pinned model"
  assert_grep "effort=medium" "$state/$id.meta" "meta missing the pinned effort"
  assert_present "$state/$id.omp-ext.ts" "omp spawn did not write the per-task extension"
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "env -u CLAUDECODE -u PI_CODING_AGENT -u GROK_AGENT -u FM_PI_HARNESS -u GEMINI_CLI -u CURSOR_AGENT -u CURSOR_INVOKED_AS -u FM_LOCK_HOLDER -u FM_LOCK_RECEIPT FM_OMP_HARNESS=omp OMP_SKIP_SETUP=1 '$FAKEBIN_DIR/omp'" \
    "omp launch did not clear foreign markers and establish its own at the launch boundary"
  assert_contains "$launch" "--config '$ROOT/.omp/fm-worker-overlay.yml' --auto-approve --cwd '$WT_DIR'" \
    "omp launch did not carry the tracked posture overlay, --auto-approve, and the pinned working directory"
  assert_contains "$launch" "--model 'openai-codex/gpt-6-astra' --thinking 'medium' -e '$state/$id.omp-ext.ts'" \
    "omp launch did not pass the model, thinking level, and the state-resident worker extension"
  assert_contains "$launch" "'omp' encode '$HOME_DIR/data/$id/launch-brief.md'" "omp launch lost the canonical typed launch-brief envelope"
  case "$launch" in
    *"-e '$state/$id.omp-ext.ts' \"\$("*) ;;
    *) fail "omp launch must keep exactly one positional brief after the extension flag: $launch" ;;
  esac
  [ "$(fm_busy_classify tmux fake:w omp "$id" "$state")" = "busy fm-spawn" ] \
    || fail "omp spawn must seed the busy-state contract"
  pass "fm-spawn: the omp launch line clears markers, pins posture, and wires the state-resident extension"
}

test_spawn_model_validation_scoped_to_listed_providers() {
  local rec id out status
  rec=$(make_spawn_case model-refused omp omp-model-refused-q2)
  read_case_record "$rec"
  id=omp-model-refused-q2
  out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp --model openai-codex/gpt-nope)
  status=$?
  expect_code 1 "$status" "a model absent from a listed provider must refuse"
  assert_contains "$out" "is not listed by 'omp models --json' although provider 'openai-codex' is" "refusal did not name the listing evidence"
  assert_absent "$HOME_DIR/state/$id.meta" "a refused spawn must publish no record"

  rec=$(make_spawn_case model-bridge omp omp-model-bridge-q3)
  read_case_record "$rec"
  id=omp-model-bridge-q3
  out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp --model claude-bridge/claude-opus-4-8)
  status=$?
  expect_code 0 "$status" "an extension-registered provider must pass through: $out"
  assert_contains "$out" "notice: omp provider 'claude-bridge' is not in 'omp models --json'" "pass-through did not state its reason"
  assert_contains "$(cat "$LAUNCH_LOG")" "--model 'claude-bridge/claude-opus-4-8'" "pass-through model did not reach the launch line"

  rec=$(make_spawn_case model-fuzzy omp omp-model-fuzzy-q4)
  read_case_record "$rec"
  id=omp-model-fuzzy-q4
  out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp --model astra)
  status=$?
  expect_code 0 "$status" "a bare fuzzy pattern is omp's own matcher's job: $out"
  pass "fm-spawn: omp model validation is scoped to providers the listing can prove"
}

test_secondmate_launch_relies_on_discovery() {
  # A seeded secondmate home, launched for real through fm-spawn on omp: the
  # launch must carry the posture overlay and pin --cwd to the home. Its only
  # -e is the state-resident busy extension: omp auto-discovers the home's
  # tracked .omp/extensions, and a file named both ways loads twice.
  local world home fakebin launchlog out status launch
  world="$TMP_ROOT/secondmate"
  home="$world/sm"
  mkdir -p "$world/home/state" "$world/home/data" "$world/home/config" "$home/bin" "$home/data"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  printf 'sm\n' > "$home/.fm-secondmate-home"
  printf 'charter\n' > "$home/data/charter.md"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$home/.gitignore"
  git -C "$home" init -q -b main
  fakebin=$(make_spawn_fakebin "$world/fake" claude)
  make_fake_omp "$fakebin"
  launchlog="$world/launch.log"
  : > "$launchlog"
  # FM_BACKEND=tmux pins the fake tmux even where the developer shell carries a
  # live Herdr environment; without it auto-detection would spawn a real pane.
  out=$(PATH="$fakebin:$PATH" TMUX='fake,1,0' FM_BACKEND=tmux CLAUDECODE=1 \
    FM_ROOT_OVERRIDE='' FM_HOME="$world/home" \
    FM_STATE_OVERRIDE="$world/home/state" FM_DATA_OVERRIDE="$world/home/data" \
    FM_PROJECTS_OVERRIDE="$world/home/projects" FM_CONFIG_OVERRIDE="$world/home/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_LAUNCH_LOG="$launchlog" \
    "$ROOT/bin/fm-spawn.sh" sm "$home" omp --secondmate 2>&1)
  status=$?
  expect_code 0 "$status" "omp secondmate spawn should succeed: $out"
  assert_grep "harness=omp" "$world/home/state/sm.meta" "secondmate meta missing harness=omp"
  launch=$(cat "$launchlog")
  [ "$(printf '%s\n' "$launch" | grep -o ' -e ' | wc -l | tr -d ' ')" = 1 ] \
    || fail "an omp secondmate launch must name exactly one -e: omp auto-discovers .omp/extensions and a file named both ways loads twice: $launch"
  assert_contains "$launch" "-e '$world/home/state/sm.omp-ext.ts'" "an omp secondmate launch must load the parent-home busy extension: $launch"
  assert_contains "$launch" "--config '$ROOT/.omp/fm-worker-overlay.yml' --auto-approve --cwd '$home'" "secondmate launch lost the posture overlay or the pinned home directory: $launch"
  assert_contains "$launch" "FM_OMP_HARNESS=omp OMP_SKIP_SETUP=1 '$fakebin/omp'" "secondmate launch lost the omp marker or executable"
  assert_contains "$launch" "FM_SUPERVISION_MODEL=extension" "an omp secondmate must run the extension supervision model"
  assert_present "$world/home/state/sm.omp-ext.ts" "a secondmate must receive the per-task busy extension"
  pass "fm-spawn: a real omp secondmate launch loads only the busy -e and auto-discovers its primary extensions"
}

test_secondmate_config_pinned_model_is_validated() {
  # The same seeded secondmate home, but the harness and model come from the
  # primary's config/secondmate-harness rather than the command line: the
  # durable pin lands on MODEL after the harness case arm, so an unlisted id
  # under a listed provider must still be refused before endpoint creation.
  local world home fakebin launchlog out status
  world="$TMP_ROOT/secondmate-config-model"
  home="$world/sm"
  mkdir -p "$world/home/state" "$world/home/data" "$world/home/config" "$home/bin" "$home/data"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  printf 'sm\n' > "$home/.fm-secondmate-home"
  printf 'charter\n' > "$home/data/charter.md"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$home/.gitignore"
  git -C "$home" init -q -b main
  printf 'omp openai-codex/gpt-nope\n' > "$world/home/config/secondmate-harness"
  fakebin=$(make_spawn_fakebin "$world/fake" claude)
  make_fake_omp "$fakebin"
  launchlog="$world/launch.log"
  : > "$launchlog"
  out=$(PATH="$fakebin:$PATH" TMUX='fake,1,0' FM_BACKEND=tmux CLAUDECODE=1 \
    FM_ROOT_OVERRIDE='' FM_HOME="$world/home" \
    FM_STATE_OVERRIDE="$world/home/state" FM_DATA_OVERRIDE="$world/home/data" \
    FM_PROJECTS_OVERRIDE="$world/home/projects" FM_CONFIG_OVERRIDE="$world/home/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_LAUNCH_LOG="$launchlog" \
    "$ROOT/bin/fm-spawn.sh" sm "$home" --secondmate 2>&1)
  status=$?
  expect_code 1 "$status" "a config-pinned unlisted omp model must refuse the secondmate spawn: $out"
  assert_contains "$out" "omp model 'openai-codex/gpt-nope' is not listed by 'omp models --json' although provider 'openai-codex' is" \
    "the refusal did not name the config-pinned model under its listed provider: $out"
  assert_absent "$world/home/state/sm.meta" "a refused secondmate spawn must publish no sm.meta"
  [ ! -s "$launchlog" ] || fail "a refused secondmate spawn must record no launch: $(cat "$launchlog")"
  pass "fm-spawn: the config/secondmate-harness model pin is validated against the omp catalog before launch"
}

make_omp_secondmate_world() {  # <name> -> echoes <world>; seeded home at <world>/sm, fakebin at <world>/fake/fakebin
  local world=$TMP_ROOT/$1 home fakebin
  home="$world/sm"
  mkdir -p "$world/home/state" "$world/home/data" "$world/home/config" "$home/bin" "$home/data"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  printf 'sm\n' > "$home/.fm-secondmate-home"
  printf 'charter\n' > "$home/data/charter.md"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$home/.gitignore"
  git -C "$home" init -q -b main
  fakebin=$(make_spawn_fakebin "$world/fake" claude)
  make_fake_omp "$fakebin"
  : > "$world/launch.log"
  printf '%s\n' "$world"
}

run_omp_secondmate_spawn() {  # <world> <spawn-args...>
  local world=$1
  shift
  # FM_BACKEND=tmux pins the fake tmux, as in the discovery case above.
  PATH="$world/fake/fakebin:$PATH" TMUX='fake,1,0' FM_BACKEND=tmux CLAUDECODE=1 \
    FM_ROOT_OVERRIDE='' FM_HOME="$world/home" \
    FM_STATE_OVERRIDE="$world/home/state" FM_DATA_OVERRIDE="$world/home/data" \
    FM_PROJECTS_OVERRIDE="$world/home/projects" FM_CONFIG_OVERRIDE="$world/home/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_LAUNCH_LOG="$world/launch.log" \
    "$ROOT/bin/fm-spawn.sh" sm "$world/sm" "$@" 2>&1
}

test_secondmate_omp_launch_survives_a_minimal_terminal_path() {
  local world out status launch supervisor_path install=${1:-path}
  world=$(make_omp_secondmate_world "secondmate-omp-path-$install")
  mkdir -p "$world/user/.bun/bin"
  cat > "$world/user/.bun/bin/bun" <<'SH'
#!/bin/sh
exec /bin/bash "$@"
SH
  cat > "$world/fake/fakebin/omp" <<'SH'
#!/usr/bin/env bun
command -v omp
printf 'omp replacement started\n'
printf 'seat home=%s state=<%s> data=<%s> config=<%s> root=<%s> projects=<%s> supervision=%s primary=%s trace=%s\n' \
  "${FM_HOME-unset}" "${FM_STATE_OVERRIDE-unset}" "${FM_DATA_OVERRIDE-unset}" \
  "${FM_CONFIG_OVERRIDE-unset}" "${FM_ROOT_OVERRIDE-unset}" "${FM_PROJECTS_OVERRIDE-unset}" \
  "${FM_SUPERVISION_MODEL-unset}" "${FM_PUBLIC_FOLLOWUP_PRIMARY_HOME-unset}" "${FM_TRACE_CONTEXT-unset}"
SH
  chmod +x "$world/user/.bun/bin/bun" "$world/fake/fakebin/omp"
  supervisor_path="$world/user/.bun/bin:/usr/bin:/bin"
  if [ "$install" = default ]; then
    mv "$world/fake/fakebin/omp" "$world/user/.bun/bin/omp"
    supervisor_path=/usr/bin:/bin
  fi
  # The target shell sees neither executable. In the default-install case the
  # supervisor also lacks ~/.bun/bin, as a non-login restart process can.
  out=$(HOME="$world/user" PATH="$supervisor_path" FM_TRACE_CONTEXT=off \
    run_omp_secondmate_spawn "$world" omp --secondmate); status=$?
  expect_code 0 "$status" "omp supervisor preflight should succeed: $out"
  launch=$(cat "$world/launch.log")
  out=$(env -i HOME="$world/user" PATH=/usr/bin:/bin \
    FM_HOME=/inherited-primary FM_STATE_OVERRIDE=/inherited-state FM_DATA_OVERRIDE=/inherited-data \
    FM_CONFIG_OVERRIDE=/inherited-config FM_ROOT_OVERRIDE=/inherited-root FM_PROJECTS_OVERRIDE=/inherited-projects \
    FM_SUPERVISION_MODEL=persistent FM_TRACE_CONTEXT=on FM_PUBLIC_FOLLOWUP_PRIMARY_HOME=/inherited-primary \
    /bin/bash -c "$launch" 2>&1); status=$?
  expect_code 0 "$status" "omp must start in a terminal lacking the supervisor PATH: $out"
  if [ "$install" = default ]; then
    assert_contains "$out" "$world/user/.bun/bin/omp" "replacement tools must resolve the default install"
  else
    assert_contains "$out" "$world/fake/fakebin/omp" "replacement tools must resolve omp too"
  fi
  assert_contains "$out" 'omp replacement started' "the script-installed omp did not reach its entry point"
  assert_contains "$out" "seat home=$world/sm state=<> data=<> config=<> root=<> projects=<> supervision=extension primary=$world/home trace=off" \
    "the replacement must receive its own seat environment, not the terminal's primary home"
  pass "omp secondmate starts with its own seat environment and its tools on a minimal terminal PATH"
}

test_secondmate_omp_profile_pin() {
  # A pinned local omp secondmate launches under its own omp profile: the flag
  # follows the executable, the catalog check reads that profile (the model
  # below is listed only there), and the record and spawned line carry it.
  local world fakebin out status launch
  world=$(make_omp_secondmate_world secondmate-omp-profile)
  fakebin="$world/fake/fakebin"
  mkdir -p "$world/home/config/secondmate-accounts/sm"
  printf 'speak4\n' > "$world/home/config/secondmate-accounts/sm/omp-profile"
  out=$(run_omp_secondmate_spawn "$world" omp --secondmate --model openai-codex/gpt-6-speak4)
  status=$?
  expect_code 0 "$status" "a pinned omp secondmate spawn should succeed under its profile's catalog: $out"
  launch=$(cat "$world/launch.log")
  assert_contains "$launch" "OMP_SKIP_SETUP=1 '$fakebin/omp' --profile 'speak4' --config '$ROOT/.omp/fm-worker-overlay.yml' --auto-approve --cwd '$world/sm'" \
    "a pinned omp secondmate launch must carry --profile right after the executable: $launch"
  [ "$(printf '%s\n' "$launch" | grep -o -- '--profile' | wc -l | tr -d ' ')" = 1 ] \
    || fail "a pinned omp secondmate launch must name --profile exactly once: $launch"
  assert_grep 'omp_profile=speak4' "$world/home/state/sm.meta" "the task record must carry the omp profile pin"
  assert_contains "$out" " omp_profile=speak4" "the spawned line must report the omp profile pin: $out"
  pass "fm-spawn: a pinned local omp secondmate launches with --profile and validates its model under that profile"
}

test_secondmate_omp_profile_absent_or_foreign_adds_nothing() {
  # No pin for this mate - none at all, then only another mate's - adds no flag
  # and no record field, and the default catalog stays the one consulted.
  local world out status launch variant
  for variant in absent foreign; do
    world=$(make_omp_secondmate_world "secondmate-omp-profile-$variant")
    if [ "$variant" = foreign ]; then
      mkdir -p "$world/home/config/secondmate-accounts/other"
      printf 'speak4\n' > "$world/home/config/secondmate-accounts/other/omp-profile"
    fi
    out=$(run_omp_secondmate_spawn "$world" omp --secondmate)
    status=$?
    expect_code 0 "$status" "an unpinned ($variant) omp secondmate spawn should succeed: $out"
    launch=$(cat "$world/launch.log")
    [ -n "$launch" ] || fail "the $variant case recorded no launch, so its absence assertions would be vacuous"
    assert_not_contains "$launch" "--profile" "an unpinned ($variant) omp secondmate launch must carry no --profile: $launch"
    assert_contains "$launch" "OMP_SKIP_SETUP=1 '$world/fake/fakebin/omp' --config" "an unpinned ($variant) launch must keep the executable directly before --config: $launch"
    if grep -q '^omp_profile=' "$world/home/state/sm.meta"; then
      fail "an unpinned ($variant) omp secondmate must record no omp_profile: $(cat "$world/home/state/sm.meta")"
    fi
    assert_not_contains "$out" "omp_profile=" "an unpinned ($variant) spawned line must report no omp profile: $out"
  done
  pass "fm-spawn: an absent pin, or only another secondmate's pin, leaves the omp launch unchanged"
}

test_antigravity_route_refuses() {
  local world out status launch
  world=$(make_omp_secondmate_world secondmate-omp-antigravity)
  mkdir -p "$world/home/config/secondmate-accounts/sm"
  printf 'neon\n' > "$world/home/config/secondmate-accounts/sm/omp-profile"
  out=$(run_omp_secondmate_spawn "$world" omp --secondmate --model antigravity-cli/gemini-4-neon --effort xhigh)
  status=$?
  expect_code 1 "$status" "an antigravity-cli omp secondmate must refuse: $out"
  assert_contains "$out" 'Oh My Pi route to Antigravity is closed' 'refusal must explain the closure'
  assert_absent "$world/home/state/sm.meta" 'a refused secondmate must publish no record'
  [ ! -s "$world/launch.log" ] || fail 'a refused secondmate launched'

  world=$(make_omp_secondmate_world secondmate-omp-antigravity-config)
  printf 'omp antigravity-cli/gemini-4-neon xhigh\n' > "$world/home/config/secondmate-harness"
  out=$(run_omp_secondmate_spawn "$world" --secondmate)
  status=$?
  expect_code 1 "$status" "a config-pinned Antigravity secondmate must refuse: $out"
  assert_contains "$out" 'Oh My Pi route to Antigravity is closed' 'config pin must not bypass closure'
  assert_absent "$world/home/state/sm.meta" 'a refused config pin must publish no record'
  [ ! -s "$world/launch.log" ] || fail 'a refused config pin launched'

  world=$(make_omp_secondmate_world secondmate-omp-other-provider)
  out=$(run_omp_secondmate_spawn "$world" omp --secondmate --model openai-codex/gpt-6-astra)
  status=$?
  expect_code 0 "$status" "another provider's omp secondmate spawn should succeed: $out"
  launch=$(cat "$world/launch.log")
  [ -n "$launch" ] || fail "the other-provider case recorded no launch, so its absence assertion would be vacuous"
  assert_not_contains "$launch" "--system-prompt" "another omp provider's launch must keep omp's own system prompt: $launch"
  local kind rec id
  for kind in ship scout; do
    id=omp-agy-$kind
    rec=$(make_spawn_case "agy-$kind" omp "$id")
    read_case_record "$rec"
    if [ "$kind" = scout ]; then
      out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp --omp-profile reviewer --model antigravity-cli/gemini-4-neon --effort xhigh)
    else
      out=$(FM_FAKE_LAUNCH_LOG="$LAUNCH_LOG" fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR" --mode no-mistakes --yolo off --harness omp --model antigravity-cli/gemini-4-neon --effort xhigh)
    fi
    status=$?
    expect_code 1 "$status" "an antigravity-cli omp $kind must refuse: $out"
    assert_contains "$out" 'Oh My Pi route to Antigravity is closed' 'refusal must explain the closure'
    assert_absent "$HOME_DIR/state/$id.meta" 'a refused worker must publish no record'
    [ ! -s "$LAUNCH_LOG" ] || fail 'a refused worker launched'
  done

  for kind in ship scout; do
    id=omp-other-$kind
    rec=$(make_spawn_case "other-$kind" omp "$id")
    read_case_record "$rec"
    if [ "$kind" = scout ]; then
      out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp --model openai-codex/gpt-6-astra)
    else
      out=$(FM_FAKE_LAUNCH_LOG="$LAUNCH_LOG" fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR" --mode no-mistakes --yolo off --harness omp --model openai-codex/gpt-6-astra)
    fi
    status=$?
    expect_code 0 "$status" "another provider's omp $kind spawn should succeed: $out"
    launch=$(cat "$LAUNCH_LOG")
    [ -n "$launch" ] || fail "the other-provider $kind case recorded no launch, so its absence assertions would be vacuous"
    assert_not_contains "$launch" "--profile" "another omp provider's $kind launch must keep the ambient profile: $launch"
    assert_not_contains "$launch" "--system-prompt" "another omp provider's $kind launch must keep omp's own system prompt: $launch"
  done
  pass 'fm-spawn: omp refuses Antigravity for secondmate, ship and scout; other providers still launch'
}

test_worker_omp_profile_pin() {
  local kind rec id out status launch
  for kind in ship scout; do
    id=omp-pinned-$kind
    rec=$(make_spawn_case "pinned-$kind" omp "$id")
    read_case_record "$rec"
    # A worker never inherits even a malformed secondmate pin with its id.
    mkdir -p "$HOME_DIR/config/secondmate-accounts/$id"
    printf 'INVALID\n' > "$HOME_DIR/config/secondmate-accounts/$id/omp-profile"
    local -a args=("$id" "$PROJ_DIR" --harness omp --omp-profile reviewer --model openai-codex/gpt-6-reviewer --effort xhigh)
    if [ "$kind" = scout ]; then
      args+=(--scout)
    else
      args+=(--mode no-mistakes --yolo off)
    fi
    out=$(FM_FAKE_LAUNCH_LOG="$LAUNCH_LOG" fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "${args[@]}")
    status=$?
    expect_code 0 "$status" "a pinned omp $kind must validate its own catalog: $out"
    launch=$(cat "$LAUNCH_LOG")
    assert_contains "$launch" "'$FAKEBIN_DIR/omp' --profile 'reviewer' --config" "the $kind launch must use the pinned profile"
    assert_grep 'omp_profile=reviewer' "$HOME_DIR/state/$id.meta" "the $kind record must preserve the profile"
    assert_contains "$out" 'omp_profile=reviewer' "the spawned line must report the profile"
  done
  id=omp-pinned-batch
  rec=$(make_spawn_case pinned-batch omp "$id")
  read_case_record "$rec"
  out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id=$PROJ_DIR" --harness omp --omp-profile reviewer --model openai-codex/gpt-6-reviewer)
  status=$?
  expect_code 0 "$status" "a batch must forward its worker profile: $out"
  assert_contains "$(cat "$LAUNCH_LOG")" "--profile 'reviewer'" 'batch launch lost the profile'
  assert_grep 'omp_profile=reviewer' "$HOME_DIR/state/$id.meta" 'batch record lost the profile'
  pass "fm-spawn: ship, scout, and batch profile pins select the catalog, launch, and recorded profile independently of secondmate pins"
}

test_worker_omp_profile_refusals() {
  local rec id out status pin n=0
  for pin in '' INVALID 'bad/name' 'bad name' reviewer. nul.x com7 $'reviewer\n' "$(printf 'a%.0s' {1..65})"; do
    n=$((n + 1))
    id=omp-worker-bad-$n
    rec=$(make_spawn_case "worker-bad-$n" omp "$id")
    read_case_record "$rec"
    out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp "--omp-profile=$pin")
    status=$?
    expect_code 1 "$status" "a malformed worker profile must refuse: $out"
    assert_contains "$out" '--omp-profile' 'refusal must name the profile argument'
    assert_absent "$HOME_DIR/state/$id.meta" 'a malformed profile must publish no record'
    [ ! -s "$LAUNCH_LOG" ] || fail 'a malformed profile launched a worker'
  done
  for pin in claude 'omp --auto-approve'; do
    n=$((n + 1))
    id=omp-worker-wrong-$n
    rec=$(make_spawn_case "worker-wrong-$n" omp "$id")
    read_case_record "$rec"
    out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" "$pin" --omp-profile reviewer)
    status=$?
    expect_code 1 "$status" "a foreign harness or raw launch cannot apply a worker profile: $out"
    assert_absent "$HOME_DIR/state/$id.meta" 'an unsupported profile must publish no record'
    [ ! -s "$LAUNCH_LOG" ] || fail 'an unsupported profile launched a worker'
  done
  local world
  world=$(make_omp_secondmate_world worker-profile-on-mate)
  out=$(run_omp_secondmate_spawn "$world" --harness omp --omp-profile reviewer --secondmate)
  status=$?
  expect_code 1 "$status" "a worker profile flag cannot replace the secondmate file contract: $out"
  assert_absent "$world/home/state/sm.meta" 'worker profile flag must not launch a secondmate'
  pass 'worker profile pins reject malformed and unsupported launches'
}

test_secondmate_omp_profile_malformed_refuses() {
  # A malformed pin, including a name omp rejects as a Windows reserved device
  # name, refuses before any record or launch, naming the file.
  local world out status pin n=0
  for pin in 'Speak4; rm -rf /' aux nul.x com7; do
    n=$((n + 1))
    world=$(make_omp_secondmate_world "secondmate-omp-profile-bad-$n")
    mkdir -p "$world/home/config/secondmate-accounts/sm"
    printf '%s\n' "$pin" > "$world/home/config/secondmate-accounts/sm/omp-profile"
    out=$(run_omp_secondmate_spawn "$world" omp --secondmate)
    status=$?
    expect_code 1 "$status" "a malformed omp profile pin ($pin) must refuse the spawn: $out"
    assert_contains "$out" "$world/home/config/secondmate-accounts/sm/omp-profile must hold one omp profile name" \
      "the refusal must name the malformed pin file ($pin): $out"
    assert_absent "$world/home/state/sm.meta" "a refused spawn ($pin) must publish no sm.meta"
    [ ! -s "$world/launch.log" ] || fail "a refused spawn ($pin) must record no launch: $(cat "$world/launch.log")"
  done
  pass "fm-spawn: a malformed or reserved omp profile pin refuses before any record or launch"
}

# --- 3. Busy state -------------------------------------------------------------

drive_omp_ext() {  # <ext-path> <mode>
  EXT_PATH="$1" MODE="$2" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
const mod = await import(pathToFileURL(process.env.EXT_PATH).href);
const handlers = {};
mod.default({ on: (name, fn) => { handlers[name] = fn; } });
// ctx.isIdle() reads false at a natural TUI agent_end on omp; the extension
// must go idle on a plain agent_end regardless of it.
const ctx = { isIdle: () => false, cwd: process.cwd(), sessionManager: { getSessionFile: () => process.env.SESSION_FILE, getSessionId: () => "fake-session" } };
switch (process.env.MODE) {
  case "handlers": console.log(Object.keys(handlers).sort().join(" ")); break;
  case "agent-start": await handlers["agent_start"]({ type: "agent_start" }, ctx); break;
  case "end-continuing": await handlers["agent_end"]({ type: "agent_end", willContinue: true }, ctx); break;
  case "end-final": await handlers["agent_end"]({ type: "agent_end" }, ctx); break;
  case "turn-end": await handlers["turn_end"]({ type: "turn_end", turnIndex: 0 }, ctx); break;
  case "session-start": await handlers["session_start"]({ type: "session_start" }, ctx); break;
  default: throw new Error("unknown mode " + process.env.MODE);
}
if (process.env.MODE === "turn-end") {
  await new Promise((resolve) => setTimeout(resolve, 200));
}
EOF
}

test_busy_extension_lifecycle() {
  local rec id=omp-busy-q5 out state ext
  rec=$(make_spawn_case busy omp "$id")
  read_case_record "$rec"
  out=$(run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp)
  expect_code 0 $? "omp spawn should succeed: $out"
  state="$HOME_DIR/state"
  ext="$state/$id.omp-ext.ts"
  assert_present "$ext" "omp spawn did not write the per-task extension"
  out=$(drive_omp_ext "$ext" handlers) || fail "handler listing failed: $out"
  case " $out " in
    *" agent_settled "*) fail "the omp extension must not listen for agent_settled (omp has no such event)" ;;
  esac
  for handler in agent_start agent_end turn_end; do
    case " $out " in
      *" $handler "*) ;;
      *) fail "the omp extension must register $handler, got '$out'" ;;
    esac
  done

  rm -f "$state/$id.turn-ended"
  out=$(drive_omp_ext "$ext" turn-end) || fail "turn_end drive failed: $out"
  [ -f "$state/$id.turn-ended" ] || fail "turn_end no longer touches the notification marker"
  [ "$(fm_busy_classify tmux fake:w omp "$id" "$state")" = "busy fm-spawn" ] || fail "turn_end must stay a notification, not a state edge"

  out=$(drive_omp_ext "$ext" agent-start) || fail "agent_start drive failed: $out"
  [ "$(fm_busy_classify tmux fake:w omp "$id" "$state")" = "busy omp-ext" ] || fail "agent_start must classify 'busy omp-ext'"

  out=$(drive_omp_ext "$ext" end-continuing) || fail "continuing agent_end drive failed: $out"
  [ "$(fm_busy_classify tmux fake:w omp "$id" "$state")" = "busy omp-ext" ] || fail "agent_end with willContinue must stay busy (a session_stop continuation is coming)"

  out=$(drive_omp_ext "$ext" end-final) || fail "final agent_end drive failed: $out"
  [ "$(fm_busy_classify tmux fake:w omp "$id" "$state")" = "idle omp-ext" ] || fail "a plain agent_end must classify 'idle omp-ext'"

  # The live session file is recorded for resume and the exhaustion watcher,
  # and an agent_start refreshes it.
  printf '{}\n' > "$CASE_DIR/session-a.jsonl"
  printf '{}\n' > "$CASE_DIR/session-b.jsonl"
  SESSION_FILE="$CASE_DIR/session-a.jsonl" drive_omp_ext "$ext" session-start >/dev/null || fail "session_start drive failed"
  [ "$(fm_omp_session_file "$state" "$id")" = "$CASE_DIR/session-a.jsonl" ] || fail "session_start must record the live session file"
  SESSION_FILE="$CASE_DIR/session-b.jsonl" drive_omp_ext "$ext" agent-start >/dev/null || fail "agent_start drive failed"
  [ "$(fm_omp_session_file "$state" "$id")" = "$CASE_DIR/session-b.jsonl" ] || fail "agent_start must refresh the recorded session file"

  # A record from another harness's writer is never trusted for omp.
  fm_busy_source_trusted omp pi-ext && fail "omp must not trust the Pi extension's records"
  fm_busy_source_trusted omp omp-ext || fail "omp must trust its own extension's records"
  pass "omp extension: agent_start busy, willContinue stays busy, plain agent_end idle, turn_end a notification"
}

# --- Usage-based omp profile choice ---------------------------------------------

# make_omp_profile <root> <profile> [<login> <org>]: a profile directory whose
# agent.db holds an enabled anthropic login, or none when login is omitted.
make_omp_profile() {
  mkdir -p "$1/profiles/$2/agent"
  sqlite3 "$1/profiles/$2/agent/agent.db" "create table auth_credentials (id integer primary key,
    provider text, credential_type text, data text, disabled_cause text, identity_key text);" || return 1
  [ -n "${3:-}" ] || return 0
  sqlite3 "$1/profiles/$2/agent/agent.db" "insert into auth_credentials (provider, credential_type, data)
    values ('anthropic', 'oauth', json_object('email', '$3', 'orgId', '$4'));"
}

# make_cswap_list <fakebin> <json>: a cswap whose list --json prints json.
make_cswap_list() {
  printf '%s\n' "$2" > "$1/cswap-list.json"
  # shellcheck disable=SC2016 # $1 belongs to the generated script
  printf '#!/bin/sh\n[ "$1" = list ] && exec cat %q\nexit 1\n' "$1/cswap-list.json" > "$1/cswap"
  chmod +x "$1/cswap"
}

test_profile_choice_by_usage_exhaustion_rules_and_pin() {
  local world root fakebin config out
  command -v sqlite3 >/dev/null 2>&1 || { pass "omp profile choice: skipped, sqlite3 absent"; return 0; }
  world="$TMP_ROOT/profile-choice"
  root="$world/omp-root"
  fakebin="$world/bin"
  config="$world/config"
  mkdir -p "$fakebin" "$config/secondmate-accounts/sm"
  make_omp_profile "$root" busy login-one org-1 || fail "fixture db"
  make_omp_profile "$root" spare login-two org-2 || fail "fixture db"
  make_omp_profile "$root" spare2 login-two org-2 || fail "fixture db"
  make_omp_profile "$root" stranger login-three org-3 || fail "fixture db"
  make_omp_profile "$root" nologin || fail "fixture db"
  make_cswap_list "$fakebin" '{"schemaVersion":1,"accounts":[
    {"number":1,"email":"login-one","organizationUuid":"org-1","usageStatus":"ok","usage":{"fiveHour":{"pct":80},"sevenDay":{"pct":20}}},
    {"number":2,"email":"login-two","organizationUuid":"org-2","usageStatus":"ok","usage":{"fiveHour":{"pct":10},"sevenDay":{"pct":30}}},
    {"number":3,"email":"login-gone","organizationUuid":"org-9","usageStatus":"ok","usage":{"fiveHour":{"pct":0},"sevenDay":{"pct":0}}}]}'
  select_profile() {  # <mate> [<project>]
    PATH="$fakebin:$PATH" FM_OMP_ROOT="$root" FM_EXHAUSTED_LOGINS="$world/exhausted" bash -c '
      . "$1/bin/fm-omp-profile-lib.sh"; fm_omp_profile_select omp "$2" "$3" "" "" "${4:-proj}"' _ "$ROOT" "$config" "$@" 2>&1
  }
  out=$(select_profile "")
  [ "$out" = "spare"$'\t'"usage" ] || fail "the least-used login (cswap 2, 30%) must win, first profile by name: $out"
  out=$(PATH="$fakebin:$PATH" FM_OMP_ROOT="$root" bash -c '. "$1/bin/fm-omp-profile-lib.sh"; fm_omp_profile_logins "$(cswap list --json)"' _ "$ROOT")
  case "$out" in *login-*) fail "a login must never be printed: $out" ;; esac
  printf '%s\n' "$out" | grep -qx "spare2"$'\t'"cswap:2" || fail "profiles sharing a login must map to one cswap account: $out"
  printf '%s\n' "$out" | grep -q "^stranger"$'\t'"login:[0-9a-f]\{12\}$" || fail "an unlisted login maps to a digest key: $out"
  printf '%s\n' "$out" | grep -q "^nologin" && fail "a profile without an anthropic login is never a candidate: $out"
  # Recording cswap 2 exhausted retires both of its profiles at once.
  printf 'cswap:2 %s 0 test\n' "$(( $(date +%s) + 3600 ))" > "$world/exhausted"
  out=$(select_profile "")
  [ "$out" = "busy"$'\t'"usage" ] || fail "an exhausted login's profiles must all be skipped: $out"
  # An expired record no longer counts.
  printf 'cswap:2 %s 0 test\n' "$(( $(date +%s) - 1 ))" > "$world/exhausted"
  [ "$(select_profile "")" = "spare"$'\t'"usage" ] || fail "an expired exhausted record must not count"
  # Rules: forbid applies by cswap number; a project line excludes unlisted logins.
  printf 'forbid 2\n' > "$config/account-rules"
  [ "$(select_profile "")" = "busy"$'\t'"usage" ] || fail "a forbidden account's profiles must be skipped"
  printf 'project proj 2\n' > "$config/account-rules"
  printf 'cswap:2 %s 0 test\n' "$(( $(date +%s) + 3600 ))" > "$world/exhausted"
  out=$(select_profile "")
  case "$out" in *"refusing to launch on an exhausted login"*) ;; *) fail "nothing allowed and unexhausted must refuse: $out" ;; esac
  rm -f "$config/account-rules"
  # Unknown-usage logins come after every listed one, so they are a last resort.
  printf 'cswap:1 %s 0 test\ncswap:2 %s 0 test\n' "$(( $(date +%s) + 3600 ))" "$(( $(date +%s) + 3600 ))" > "$world/exhausted"
  [ "$(select_profile "")" = "stranger"$'\t'"usage" ] || fail "an unlisted login is still usable when every listed one is exhausted"
  # The pin is the explicit override, except while its login is exhausted.
  : > "$world/exhausted"
  printf 'busy\n' > "$config/secondmate-accounts/sm/omp-profile"
  [ "$(select_profile sm)" = "busy"$'\t'"pin" ] || fail "a healthy pin must win over the usage pick"
  printf 'cswap:1 %s 0 test\n' "$(( $(date +%s) + 3600 ))" > "$world/exhausted"
  out=$(select_profile sm)
  case "$out" in *"recorded exhausted; launching on spare by usage instead"*spare$'\t'usage) ;; *) fail "an exhausted pin must yield to the usage pick and say so: $out" ;; esac
  # An exhausted pin cannot fall back to itself when no profile has a login.
  make_omp_profile "$world/no-logins" spent || fail "fixture db"
  printf 'spent\n' > "$config/secondmate-accounts/sm/omp-profile"
  printf 'omp:spent %s 0 test\n' "$(( $(date +%s) + 3600 ))" > "$world/exhausted"
  if out=$(PATH="$fakebin:$PATH" FM_OMP_ROOT="$world/no-logins" FM_EXHAUSTED_LOGINS="$world/exhausted" bash -c '
      . "$1/bin/fm-omp-profile-lib.sh"; fm_omp_profile_select omp "$2" sm "" "" proj' _ "$ROOT" "$config" 2>&1); then
    fail "an exhausted pin with no replacement must refuse, got: $out"
  fi
  case "$out" in *"refusing to launch on an exhausted login"*) ;; *) fail "the refusal must explain why the pin cannot be used: $out" ;; esac
  # No profile at all keeps the ambient launch.
  [ -z "$(PATH="$fakebin:$PATH" FM_OMP_ROOT="$world/none" bash -c '. "$1/bin/fm-omp-profile-lib.sh"; fm_omp_profile_select omp /nonexistent "" "" "" p' _ "$ROOT")" ] \
    || fail "a machine with no omp profile must keep the ambient launch"
  pass "omp profile choice: least-used login, shared logins one budget, exhausted and forbidden skipped, pin overrides unless exhausted"
}

test_profile_choice_follows_account_rules_and_login_identity() {
  local world root fakebin config out
  command -v sqlite3 >/dev/null 2>&1 || { pass "omp profile rules: skipped, sqlite3 absent"; return 0; }
  world="$TMP_ROOT/profile-rules"
  root="$world/omp-root"
  fakebin="$world/bin"
  config="$world/config"
  mkdir -p "$fakebin" "$config"
  make_omp_profile "$root" busy login-one org-1 || fail "fixture db"
  make_omp_profile "$root" spare login-two org-2 || fail "fixture db"
  make_omp_profile "$root" stranger login-three org-3 || fail "fixture db"
  make_cswap_list "$fakebin" '{"schemaVersion":1,"accounts":[
    {"number":1,"email":"login-one","organizationUuid":"org-1","usageStatus":"ok","usage":{"fiveHour":{"pct":80},"sevenDay":{"pct":20}}},
    {"number":2,"email":"login-two","organizationUuid":"org-2","usageStatus":"ok","usage":{"fiveHour":{"pct":10},"sevenDay":{"pct":30}}}]}'
  select_profile() {  # <mate>
    PATH="$fakebin:$PATH" FM_OMP_ROOT="$root" FM_EXHAUSTED_LOGINS="$world/exhausted" bash -c '
      . "$1/bin/fm-omp-profile-lib.sh"; fm_omp_profile_select omp "$2" "$3" "" "" proj' _ "$ROOT" "$config" "$1" 2>&1
  }
  # A secondmate follows the `project secondmates` line like a Claude seat.
  printf 'project secondmates 1\n' > "$config/account-rules"
  [ "$(select_profile sm)" = "busy"$'\t'"usage" ] || fail "an omp secondmate must follow the secondmates line: $(select_profile sm)"
  # Rules name cswap accounts, so a login cswap does not list cannot slip past a pool.
  printf 'pool 2\n' > "$config/account-rules"
  printf 'cswap:2 %s 0 test\n' "$(( $(date +%s) + 3600 ))" > "$world/exhausted"
  out=$(select_profile "") && fail "an unlisted login must not be picked outside the pool: $out"
  case "$out" in *"refusing to launch on an exhausted login"*) ;; *) fail "the refusal must say why: $out" ;; esac
  rm -f "$config/account-rules"
  # An installed cswap that cannot list refuses rather than mapping logins by digest.
  printf '#!/bin/sh\nexit 1\n' > "$fakebin/cswap"
  out=$(select_profile "") && fail "a failing cswap must refuse the usage pick: $out"
  case "$out" in *"cswap list --json failed"*) ;; *) fail "the refusal must name cswap: $out" ;; esac
  # omp's unnamed default profile keys to its own login, so a named profile
  # sharing that login is the same budget.
  make_cswap_list "$fakebin" '{"schemaVersion":1,"accounts":[{"number":2,"email":"login-two","organizationUuid":"org-2"}]}'
  mkdir -p "$root/agent"
  cp "$root/profiles/spare/agent/agent.db" "$root/agent/agent.db" || fail "fixture db"
  out=$(PATH="$fakebin:$PATH" FM_OMP_ROOT="$root" bash -c '. "$1/bin/fm-omp-profile-lib.sh"; fm_omp_profile_login "" "$(cswap list --json)"' _ "$ROOT")
  [ "$out" = cswap:2 ] || fail "the default profile must key to its login: $out"
  pass "omp profile choice: secondmates line, pool against unlisted logins, failing cswap refuses, default profile keyed by login"
}

test_spawn_records_and_reports_a_usage_choice() {
  local rec id=omp-usage-q9 out root
  command -v sqlite3 >/dev/null 2>&1 || { pass "omp usage spawn: skipped, sqlite3 absent"; return 0; }
  rec=$(make_spawn_case usage-spawn omp "$id")
  read_case_record "$rec"
  root="$CASE_DIR/omp-root"
  make_omp_profile "$root" spare login-two org-2 || fail "fixture db"
  make_cswap_list "$FAKEBIN_DIR" '{"schemaVersion":1,"accounts":[{"number":2,"email":"login-two","organizationUuid":"org-2","usageStatus":"ok","usage":{"fiveHour":{"pct":10}}}]}'
  out=$(FM_OMP_ROOT="$root" run_scout_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --harness omp)
  expect_code 0 $? "an omp spawn with profiles should succeed: $out"
  assert_contains "$(cat "$LAUNCH_LOG")" "/omp' --profile 'spare' --config" "the usage pick must ride --profile right after the executable"
  assert_grep 'omp_profile=spare' "$HOME_DIR/state/$id.meta" "the record must carry the chosen profile"
  assert_grep "task=$id from=none to=omp:spare" "$HOME_DIR/data/account-switches.log" "the choice must be reported like a rules-chosen account"
  pass "fm-spawn: an omp ship or scout launches on the usage-chosen profile, recorded and reported"
}

# --- 4. Control, composer, supervision model -----------------------------------

test_control_composer_and_model_tables() {
  [ "$(fm_control_exit_command omp)" = /quit ] || fail "omp exit command must be /quit"
  [ "$(fm_control_interrupt_key omp)" = Escape ] || fail "omp interrupt key must be Escape"
  [ "$(fm_control_interrupt_repeat omp)" = 1 ] || fail "omp interrupts on a single press"
  [ -z "$(fm_control_interrupt_clear_key omp)" ] || fail "omp leaves its composer empty and needs no clear key"
  [ "$(fm_control_harness_wiring_paths omp /wt /st id1)" = "/st/id1.omp-ext.ts" ] || fail "omp wiring path must be the state-resident extension"
  printf 'Working…\n' | fm_busy_lines_match omp || fail "omp busy regex must match the TUI ellipsis form"
  printf 'Working...\n' | fm_busy_lines_match omp && fail "omp busy regex must not match the three-dot form no supervised pane renders"
  printf ' ⠧ 11s  · gpt-6-astra\n' | fm_busy_lines_match omp || fail "omp busy regex must match the braille spinner plus elapsed cell"
  printf ' ⣾ 3s  · gpt-6-astra\n' | fm_busy_lines_match omp || fail "omp busy regex must match the status-set spinner frames, not only the activity set"
  printf ' 󰵗  · gpt-6-astra · 36.7%%/41K\n' | fm_busy_lines_match omp && fail "an idle omp status row must not read busy"
  printf 'esc to interrupt\n' | fm_busy_lines_match omp && fail "omp must not borrow Claude's footer"
  local bin out
  bin=$(make_named_shells "$TMP_ROOT/named-model")
  # shellcheck disable=SC2016 # the quoted body expands inside the named shell
  out=$(env -u CLAUDECODE -u FM_OMP_HARNESS -u PI_CODING_AGENT -u CURSOR_AGENT -u CURSOR_INVOKED_AS -u FM_SUPERVISION_MODEL \
    "$bin/omp" -c '. "$1"; fm_supervision_model' _ "$ROOT/bin/fm-wake-lib.sh")
  [ "$out" = extension ] || fail "an omp primary must run the extension supervision model, got '$out'"
  pass "control, composer, and supervision-model tables carry omp's verified values"
}

# --- 5. Ownership proof --------------------------------------------------------

# Stand up the durable evidence a live omp session leaves behind: both tracked
# extensions under the case root and one marker per extension recording that
# build plus the session pid in state/.lock.
record_omp_session() {  # <root> <home> <session-pid> [omit] [drift]
  local root=$1 home=$2 session_pid=$3 omit=${4:-} drift=${5:-} pair source marker version
  mkdir -p "$root/.omp/extensions" "$home/state"
  for pair in \
    "fm-primary-omp-watch.ts:.omp-watch-extension-loaded:watch" \
    "fm-primary-turnend-guard.ts:.omp-turnend-extension-loaded:turnend"; do
    source=${pair%%:*}
    marker=${pair#*:}; marker=${marker%%:*}
    printf '// %s\n' "${pair##*:}" > "$root/.omp/extensions/$source"
    [ "$omit" = "${pair##*:}" ] && continue
    if [ "$drift" = "${pair##*:}" ]; then
      version="sha256:0000000000000000000000000000000000000000000000000000000000000000"
    else
      version=$(bash -c '. "$1"; fm_pi_extension_version "$2"' _ "$ROOT/bin/fm-wake-lib.sh" "$root/.omp/extensions/$source") || return 1
    fi
    printf '%s\n%s\n' "$version" "$session_pid" > "$home/state/$marker"
  done
  printf '%s\n' "$session_pid" > "$home/state/.lock"
}

owns() {  # <root> <home>
  bash -c '. "$1"; fm_omp_extension_owns_supervision "$2" "$3"' _ "$ROOT/bin/fm-wake-lib.sh" "$2/state" "$1"
}

test_ownership_proof_is_omp_keyed() {
  local root home pid
  sleep 60 &
  pid=$!
  root="$TMP_ROOT/own/root"; home="$TMP_ROOT/own/home"
  record_omp_session "$root" "$home" "$pid" || fail "could not record the omp session"
  owns "$root" "$home" || fail "a live session that loaded both omp extensions must own supervision"
  bash -c '. "$1"; fm_pi_extension_owns_supervision "$2" "$3"' _ "$ROOT/bin/fm-wake-lib.sh" "$home/state" "$root" \
    && fail "omp markers must never satisfy the Pi proof"
  bash -c '. "$1"; fm_extension_owns_supervision "$2" "$3"' _ "$ROOT/bin/fm-wake-lib.sh" "$home/state" "$root" \
    || fail "the shared extension proof must accept the omp pair"

  root="$TMP_ROOT/own-drift/root"; home="$TMP_ROOT/own-drift/home"
  record_omp_session "$root" "$home" "$pid" "" watch || fail "could not record the drifted session"
  owns "$root" "$home" && fail "a session that loaded an older watch build must not own supervision"
  root="$TMP_ROOT/own-omit/root"; home="$TMP_ROOT/own-omit/home"
  record_omp_session "$root" "$home" "$pid" turnend || fail "could not record the partial session"
  owns "$root" "$home" && fail "a session missing the turn-end guard extension must not own supervision"
  root="$TMP_ROOT/own-dead/root"; home="$TMP_ROOT/own-dead/home"
  record_omp_session "$root" "$home" "$pid" || fail "could not record the dead session"
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  owns "$root" "$home" && fail "a dead session must not own supervision"

  # The pull-guard verdict tolerates the extension's own hand-off only with the proof.
  sleep 60 &
  pid=$!
  root="$TMP_ROOT/own-verdict/root"; home="$TMP_ROOT/own-verdict/home"
  record_omp_session "$root" "$home" "$pid" || fail "could not record the verdict session"
  touch "$home/state/.last-watcher-beat"
  local verdict
  verdict=$(FM_SUPERVISION_MODEL=extension FM_HOME="$home" bash -c '
    . "$1"; fm_watcher_supervision_verdict "$2" "$3" 999 "$4" "$5"; printf "%s %s" "$FM_WATCHER_VERDICT_OK" "$FM_WATCHER_VERDICT_REASON"' \
    _ "$ROOT/bin/fm-wake-lib.sh" "$home/state" "$root/bin/fm-watch.sh" "$home" "$root")
  [ "${verdict%% *}" = true ] || fail "an unheld lock with a fresh beacon and the omp proof must be healthy, got '$verdict'"
  rm -f "$home/state/.omp-turnend-extension-loaded"
  verdict=$(FM_SUPERVISION_MODEL=extension FM_HOME="$home" bash -c '
    . "$1"; fm_watcher_supervision_verdict "$2" "$3" 999 "$4" "$5"; printf "%s %s" "$FM_WATCHER_VERDICT_OK" "$FM_WATCHER_VERDICT_REASON"' \
    _ "$ROOT/bin/fm-wake-lib.sh" "$home/state" "$root/bin/fm-watch.sh" "$home" "$root")
  [ "$verdict" = "false no-watcher" ] || fail "without the proof the same hand-off must alarm as no-watcher, got '$verdict'"
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  pass "fm-wake-lib: the omp ownership proof is keyed on its own extensions and gates the hand-off tolerance"
}

# --- 6. The tracked primary extensions over a fake omp API ----------------------

install_omp_extension_fixture() {  # <repo>
  local repo=$1
  mkdir -p "$repo/.omp/extensions" "$repo/.pi/extensions/lib" "$repo/bin" "$repo/node_modules/typebox"
  cp "$ROOT/.omp/extensions/fm-primary-turnend-guard.ts" "$ROOT/.omp/extensions/fm-primary-omp-watch.ts" "$repo/.omp/extensions/"
  cp "$ROOT/.pi/extensions/lib/fm-operational-input.ts" "$ROOT/.pi/extensions/lib/fm-sessionstart-supervisor.mjs" "$repo/.pi/extensions/lib/"
  cp "$ROOT/bin/fm-operational-input.sh" "$ROOT/bin/fm-path-lib.sh" "$ROOT/bin/fm-skill-opener.sh" "$ROOT/bin/fm-supervision-engine-lib.sh" "$repo/bin/"
  chmod +x "$repo/bin/fm-operational-input.sh"
  printf '{"name":"typebox","type":"module","exports":"./index.js"}\n' > "$repo/node_modules/typebox/package.json"
  printf 'export const Type = { Object(p) { return { type: "object", properties: p }; } };\n' > "$repo/node_modules/typebox/index.js"
}

test_turnend_guard_extension_compels_one_continuation() {
  local repo home out status
  repo="$TMP_ROOT/guard/repo"; home="$TMP_ROOT/guard/home"
  install_omp_extension_fixture "$repo"
  mkdir -p "$home/state"
  cat > "$repo/bin/fm-turnend-guard.sh" <<'SH'
#!/usr/bin/env bash
payload=$(cat); printf '%s\n' "$payload" >> "${FM_GUARD_LOG:?}"
case "$payload" in *'"stop_hook_active":true'*) exit 0 ;; esac
printf 'guard says: repair with fm_watch_arm_omp\n' >&2; exit 2
SH
  cat > "$repo/bin/fm-arm-pretool-check.sh" <<'SH'
#!/usr/bin/env bash
case "$*" in *fm-watch-arm.sh*'&'*) printf 'fm watcher-arm seatbelt: blocked\n' >&2; exit 2 ;; esac; exit 0
SH
  printf '#!/usr/bin/env bash\nexit 0\n' > "$repo/bin/fm-cd-pretool-check.sh"
  # shellcheck disable=SC2016 # $2 expands in the generated script
  printf '#!/usr/bin/env bash\nprintf "OMP DIGEST source=%%s\\n" "$2"\n' > "$repo/bin/fm-sessionstart-run.sh"
  chmod +x "$repo/bin/"*.sh
  out=$(FM_GUARD_LOG="$TMP_ROOT/guard/guard.log" FM_HOME="$home" EXT="$repo/.omp/extensions/fm-primary-turnend-guard.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { readFileSync, existsSync } from "node:fs";
const handlers = new Map();
const pi = { on(e, h) { handlers.set(e, h); }, sendMessage() {} };
const mod = await import(pathToFileURL(process.env.EXT).href);
mod.default(pi);
for (const name of ["session_start", "before_agent_start", "session_compact", "session_shutdown", "tool_call", "session_stop"]) {
  if (!handlers.has(name)) throw new Error(`${name} handler was not registered`);
}
if (handlers.has("agent_settled")) throw new Error("omp guard must not listen for agent_settled");
const ctx = { sessionManager: { getSessionId: () => "s1" } };
handlers.get("session_start")({ type: "session_start" }, ctx);
const first = await handlers.get("before_agent_start")({ type: "before_agent_start", prompt: "hi" }, ctx);
if (!first?.message?.content?.includes("FIRSTMATE_OP: v1 session-start: OMP DIGEST source=startup")) throw new Error(`first start did not deliver a startup digest: ${JSON.stringify(first)}`);
if (first.message.display !== false || first.message.customType !== "firstmate-sessionstart-nudge") throw new Error("digest message lost its persistent shape");
// A later in-process session_start is a replacement and maps to clear.
handlers.get("session_start")({ type: "session_start" }, ctx);
const second = await handlers.get("before_agent_start")({ type: "before_agent_start", prompt: "hi" }, ctx);
if (!second?.message?.content?.includes("source=clear")) throw new Error(`in-process replacement did not map to clear: ${JSON.stringify(second)}`);
const allowed = await handlers.get("tool_call")({ type: "tool_call", toolName: "bash", input: { command: "ls" } }, {});
if (allowed.block) throw new Error("an ordinary command was blocked");
const blocked = await handlers.get("tool_call")({ type: "tool_call", toolName: "bash", input: { command: "bin/fm-watch-arm.sh &" } }, {});
if (blocked.block !== true || !blocked.reason.includes("seatbelt")) throw new Error(`backgrounded arm was not blocked: ${JSON.stringify(blocked)}`);
const r1 = await handlers.get("session_stop")({ type: "session_stop", stop_hook_active: false }, {});
if (r1?.continue !== true) throw new Error(`guard exit 2 did not compel a continuation: ${JSON.stringify(r1)}`);
if (!r1.additionalContext.startsWith("⁣FIRSTMATE_OP: v1 turn-end-guard: ")) throw new Error(`continuation context is not typed operational input: ${r1.additionalContext}`);
if (!r1.additionalContext.includes("TURN WOULD END BLIND") || !r1.additionalContext.includes("repair with fm_watch_arm_omp")) throw new Error("continuation dropped the guard text");
const r2 = await handlers.get("session_stop")({ type: "session_stop", stop_hook_active: true }, {});
if (r2 !== undefined) throw new Error(`the flagged second stop must stand down, got ${JSON.stringify(r2)}`);
const payloads = readFileSync(process.env.FM_GUARD_LOG, "utf8").trim().split("\n");
if (payloads.join("|") !== '{"stop_hook_active":false}|{"stop_hook_active":true}') throw new Error(`guard payloads were ${payloads.join("|")}`);
if (!existsSync(`${process.env.FM_HOME}/state/.omp-turnend-extension-loaded`)) throw new Error("loaded marker was not written");
await handlers.get("session_shutdown")({}, {});
EOF
)
  status=$?
  expect_code 0 "$status" "omp turn-end guard extension contract: $out"
  [ -z "$out" ] || fail "omp guard extension test printed output: $out"
  pass ".omp turn-end guard: digest delivery, seatbelt block, one compelled continuation, flagged stop stands down"
}

test_watch_extension_creates_safe_state_under_group_umask() {
  local repo home out status=0
  repo="$TMP_ROOT/watch-mode/repo"; home="$TMP_ROOT/watch-mode/home"
  local FM_PROCEVENT_CLAIM_ROOT="$TMP_ROOT/watch-mode/claims"
  export FM_PROCEVENT_CLAIM_ROOT
  install_omp_extension_fixture "$repo"
  mkdir -p "$home"
  out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" \
    EXT="$repo/.omp/extensions/fm-primary-omp-watch.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { statSync } from "node:fs";
process.umask(0o002);
const handlers = new Map();
const api = { on(e, h) { handlers.set(e, h); }, registerCommand() {}, registerTool() {}, sendUserMessage() {} };
(await import(pathToFileURL(process.env.EXT).href)).default(api);
const mode = statSync(`${process.env.FM_HOME}/state`).mode & 0o777;
if (mode !== 0o755) throw new Error(`OMP initialized state mode ${mode.toString(8)}, not 755`);
await handlers.get("session_shutdown")?.({}, {});
EOF
) || status=$?
  expect_code 0 "$status" "OMP initialization under umask 002: $out"
  FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" bash "$ROOT/bin/fm-procevent-quota.sh" arm >/dev/null \
    || fail "quota arm refused OMP-initialized state"
  pass "OMP extension initialization under umask 002 creates state that permits real quota arming"
}

test_named_holder_extensions() {
  local repo home out status extension holder
  repo="$TMP_ROOT/named-holder/repo"; home="$TMP_ROOT/named-holder/home"
  install_omp_extension_fixture "$repo"
  mkdir -p "$home/state"
  printf '#!/usr/bin/env bash\nprintf "watcher: started pid=%%s (beacon 0s) recovery-generation=gen-1\\n" "$$"\nsleep 30\n' > "$repo/bin/fm-watch-arm.sh"
  chmod +x "$repo/bin/fm-watch-arm.sh"
  for extension in fm-primary-omp-watch fm-primary-turnend-guard; do
    for holder in omp other unset 'omp bad'; do
      out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" HOLDER="$holder" \
        EXT="$repo/.omp/extensions/$extension.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { writeFileSync, existsSync, unlinkSync } from "node:fs";
const watch = process.env.EXT.includes("omp-watch");
const marker = `${process.env.FM_HOME}/state/.omp-${watch ? "watch" : "turnend"}-extension-loaded`;
if (existsSync(marker)) unlinkSync(marker);
writeFileSync(`${process.env.FM_HOME}/state/.lock`, `holder:${process.env.HOLDER === "omp bad" ? "omp bad" : "omp"}\n`);
if (process.env.HOLDER === "unset") delete process.env.FM_LOCK_HOLDER;
else process.env.FM_LOCK_HOLDER = process.env.HOLDER;
const owned = process.env.HOLDER === "omp";
const handlers = new Map(); let tool;
const api = { on(e, h) { handlers.set(e, h); }, registerCommand() {}, registerTool(t) { tool = t; }, sendUserMessage() {} };
(await import(pathToFileURL(process.env.EXT).href)).default(api);
try {
  await handlers.get("session_start")?.({}, { sessionManager: { getSessionId: () => "named-test" } });
  if (existsSync(marker) !== owned) throw new Error(`marker ownership mismatch for ${process.env.HOLDER}`);
  if (watch) {
    const result = await tool.execute();
    if (result.details?.ok !== owned) throw new Error(`arm ownership mismatch: ${JSON.stringify(result)}`);
  }
} finally {
  await handlers.get("session_shutdown")?.({}, {});
}
EOF
)
      status=$?
      expect_code 0 "$status" "$extension named holder $holder: $out"
      pass "$extension named holder $holder"
    done
  done
}

test_watch_extension_arms_and_delivers() {
  local repo home out status
  repo="$TMP_ROOT/watch/repo"; home="$TMP_ROOT/watch/home"
  install_omp_extension_fixture "$repo"
  mkdir -p "$home/state"
  # The first arm child closes with one actionable reason; every successor
  # stays up, so exactly one wake exists to consume.
  cat > "$repo/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
printf 'watcher: started pid=%s (beacon 0s) recovery-generation=gen-1\n' "$$"
if [ ! -e "${FM_HOME:?}/state/.e2e-fired" ]; then
  : > "$FM_HOME/state/.e2e-fired"
  sleep 1
  printf 'signal: omp-e2e done\n'
  exit 0
fi
sleep 30
SH
  chmod +x "$repo/bin/fm-watch-arm.sh"
  out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" FM_OMP_ARM_READY_TIMEOUT_MS=3000 FM_WATCH_REARM_RETRY_LIMIT=1 FM_WATCH_REARM_RETRY_BASE_MS=5 FM_WATCH_REARM_RETRY_MAX_MS=10 \
    EXT="$repo/.omp/extensions/fm-primary-omp-watch.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { writeFileSync, existsSync, readFileSync } from "node:fs";
writeFileSync(`${process.env.FM_HOME}/state/.lock`, `${process.pid}\n`);
const handlers = new Map(); let tool = null; let command = null; const sent = [];
const pi = {
  on(e, h) { handlers.set(e, h); },
  registerCommand(n, o) { if (n === "fm-watch-arm-omp") command = o.handler; },
  registerTool(t) { tool = t; },
  // omp sendUserMessage returns synchronously, not a promise.
  sendUserMessage(m, o) { sent.push({ m, o }); return undefined; },
};
const mod = await import(pathToFileURL(process.env.EXT).href);
mod.default(pi);
if (!tool || tool.name !== "fm_watch_arm_omp") throw new Error("fm_watch_arm_omp was not registered");
if (!command) throw new Error("/fm-watch-arm-omp was not registered");
if (tool.parameters?.type !== "object") throw new Error("tool parameters must be an empty object schema");
const result = await tool.execute();
if (!/^watcher: started omp extension arm child 1;/.test(result.content[0].text)) throw new Error(`unexpected arm result: ${result.content[0].text}`);
const marker = readFileSync(`${process.env.FM_HOME}/state/.omp-watch-extension-loaded`, "utf8").split("\n");
if (marker[1] !== String(process.pid)) throw new Error("loaded marker must record the session pid");
const again = await tool.execute();
if (!/^watcher: unchanged - omp extension already owns an arm child/.test(again.content[0].text)) throw new Error(`redundant arm was not an ownership no-op: ${again.content[0].text}`);
await new Promise((r) => setTimeout(r, 2500));
if (sent.length !== 1) throw new Error(`expected one follow-up wake, saw ${sent.length}: ${JSON.stringify(sent)}`);
if (!sent[0].m.startsWith("⁣FIRSTMATE_OP: v1 watcher: FIRSTMATE WATCHER WAKE: signal: omp-e2e done")) throw new Error(`unexpected wake text: ${sent[0].m}`);
if (sent[0].o?.deliverAs !== "followUp") throw new Error("wake must be delivered as a follow-up");
// The wake is consumed when omp starts the next run with that exact prompt.
await handlers.get("before_agent_start")({ type: "before_agent_start", prompt: sent[0].m }, {});
await handlers.get("session_shutdown")({}, {});
if (existsSync(`${process.env.FM_HOME}/state/extensions/omp-primary-watch/session-replacement-actionable.json`)) throw new Error("a consumed wake must not ride the replacement handoff");
process.exit(0);
EOF
)
  status=$?
  expect_code 0 "$status" "omp watch extension contract: $out"
  [ -z "$out" ] || fail "omp watch extension test printed output: $out"
  pass ".omp watch extension: fm_watch_arm_omp arms once, repeats as a no-op, and delivers an actionable close as one follow-up"
}

# An opted-in home spawns the supervision host in the arm's place; its streamed
# status line drives readiness and the handling handoff, and a handed-back
# wake is delivered with every host line and the away note.
test_watch_extension_runs_the_supervision_host() {  # [away|quiet]
  local kind=${1:-away} repo home log out status f
  repo="$TMP_ROOT/watch-host-$kind/repo"; home="$TMP_ROOT/watch-host-$kind/home"; log="$TMP_ROOT/watch-host-$kind/arm.log"
  install_omp_extension_fixture "$repo"
  mkdir -p "$home/state" "$home/config"
  : > "$home/config/supervision-host"
  if [ "$kind" = quiet ]; then
    # Quiet mode's record is a present captain (bin/fm-afk-contract.sh AWAY OR
    # QUIET): the extension asks the record owner, so the same handback carries
    # no away note.
    for f in fm-afk-contract.sh fm-classify-lib.sh fm-timeout-lib.sh; do cp "$ROOT/bin/$f" "$repo/bin/$f"; done
    FM_HOME="$home" FM_AFK_MODE=quiet "$ROOT/bin/fm-afk-contract.sh" enter --words 'keep routine wakes off my main' >/dev/null 2>&1 \
      || fail "fixture: could not record quiet mode"
  else
    : > "$home/state/.afk-contract"
  fi
  cat > "$repo/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --handling-delivered ]; then
  printf 'confirmed generation=%s watcher=%s\n' "$2" "$4" >> "${FM_ARM_LOG:?}"
  exit 0
fi
printf 'plain-arm=%s\n' "$$" >> "${FM_ARM_LOG:?}"
exit 1
SH
  cat > "$repo/bin/fm-supervision-host.sh" <<'SH'
#!/usr/bin/env bash
printf 'host=%s args=%s primary=%s predecessor=%s\n' "$$" "$*" "${FM_SUPERVISION_HOST_PRIMARY:-}" \
  "${FM_WATCH_PREDECESSOR_ARM_PID:-none}" >> "${FM_ARM_LOG:?}"
if [ "$(grep -c '^host=' "$FM_ARM_LOG")" -eq 1 ]; then
  printf 'watcher: started pid=%s (beacon fresh)\n' "$$"
  sleep 1
  printf 'signal: omp-host done\nsupervision-host: the away session could not take this wake: fixture; this wake is yours\nsupervision-host: outcome 1 for demo [captain]: fixture\n'
  exit 0
fi
printf 'watcher: started pid=%s (beacon fresh) recovery-generation=gen-2\n' "$$"
sleep 30
SH
  chmod +x "$repo/bin/fm-watch-arm.sh" "$repo/bin/fm-supervision-host.sh"
  out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" FM_ARM_LOG="$log" FM_WATCH_REARM_RETRY_LIMIT=1 FM_WATCH_REARM_RETRY_BASE_MS=5 FM_WATCH_REARM_RETRY_MAX_MS=10 \
    RECORD_KIND="$kind" EXT="$repo/.omp/extensions/fm-primary-omp-watch.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { writeFileSync, readFileSync } from "node:fs";
writeFileSync(`${process.env.FM_HOME}/state/.lock`, `${process.pid}\n`);
const handlers = new Map(); let tool = null; const sent = [];
const pi = {
  on(e, h) { handlers.set(e, h); },
  registerCommand() {},
  registerTool(t) { tool = t; },
  sendUserMessage(m, o) { sent.push({ m, o }); return undefined; },
};
const mod = await import(pathToFileURL(process.env.EXT).href);
mod.default(pi);
await tool.execute();
for (let i = 0; i < 60 && sent.length < 1; i += 1) await new Promise((r) => setTimeout(r, 100));
const rows = readFileSync(process.env.FM_ARM_LOG, "utf8").trim().split("\n");
if (rows.some((row) => row.startsWith("plain-arm="))) throw new Error(`an opted-in home ran the plain arm: ${rows.join(" | ")}`);
const hosts = rows.filter((row) => row.startsWith("host="));
if (hosts.length !== 2) throw new Error(`expected the host and one successor host, got: ${rows.join(" | ")}`);
if (!hosts.every((row) => / args=park --restart primary=omp /.test(row))) throw new Error(`the host must run as 'park --restart' with the omp pin: ${hosts.join(" | ")}`);
if (!/predecessor=[0-9]+$/.test(hosts[1])) throw new Error(`the successor host did not receive the closed host as its predecessor: ${hosts[1]}`);
if (!rows.includes(`confirmed generation=gen-2 watcher=${hosts[1].replace(/^host=([0-9]+).*/, "$1")}`)) {
  throw new Error(`the handling handoff was not confirmed against the successor host's cycle: ${rows.join(" | ")}`);
}
if (sent.length !== 1) throw new Error(`expected one follow-up wake, saw ${sent.length}: ${JSON.stringify(sent)}`);
for (const needle of [
  "signal: omp-host done",
  "supervision-host: the away session could not take this wake: fixture; this wake is yours",
  "supervision-host: outcome 1 for demo [captain]: fixture",
]) {
  if (!sent[0].m.includes(needle)) throw new Error(`the follow-up lacks '${needle}': ${sent[0].m}`);
}
const awayNote = sent[0].m.includes("not from the captain: it is not a return");
if (process.env.RECORD_KIND === "quiet" ? awayNote : !awayNote) {
  throw new Error(`the away note must appear exactly under an away record (${process.env.RECORD_KIND}): ${sent[0].m}`);
}
await handlers.get("before_agent_start")({ type: "before_agent_start", prompt: sent[0].m }, {});
await handlers.get("session_shutdown")({}, {});
process.exit(0);
EOF
)
  status=$?
  expect_code 0 "$status" "omp watch extension host mode ($kind record): $out"
  [ -z "$out" ] || fail "omp watch extension host test printed output: $out"
  pass ".omp watch extension: an opted-in home runs the supervision host and relays every host line ($kind record)"
}

# The omp owner stays file-gated: a home without config/supervision-host, or
# one opted out by config/supervision-host-off, spawns the plain arm and never the host.
test_watch_extension_keeps_the_arm_without_the_file_or_with_off() {
  local line label repo home log out status
  for line in - off; do
    label=${line#-}; label=${label:-absent}
    repo="$TMP_ROOT/watch-host-gate-$label/repo"; home="$TMP_ROOT/watch-host-gate-$label/home"; log="$TMP_ROOT/watch-host-gate-$label/arm.log"
    install_omp_extension_fixture "$repo"
    mkdir -p "$home/state" "$home/config"
    [ "$line" = - ] || : > "$home/config/supervision-host-off"
    cat > "$repo/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = --handling-delivered ] && exit 0
printf 'plain-arm=%s\n' "$$" >> "${FM_ARM_LOG:?}"
printf 'watcher: started pid=%s (beacon fresh)\n' "$$"
sleep 30
SH
    cat > "$repo/bin/fm-supervision-host.sh" <<'SH'
#!/usr/bin/env bash
printf 'host=%s\n' "$$" >> "${FM_ARM_LOG:?}"
printf 'watcher: started pid=%s (beacon fresh)\n' "$$"
sleep 30
SH
    chmod +x "$repo/bin/fm-watch-arm.sh" "$repo/bin/fm-supervision-host.sh"
    out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" FM_ARM_LOG="$log" \
      EXT="$repo/.omp/extensions/fm-primary-omp-watch.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { existsSync, writeFileSync, readFileSync } from "node:fs";
writeFileSync(`${process.env.FM_HOME}/state/.lock`, `${process.pid}\n`);
const handlers = new Map(); let tool = null;
const pi = {
  on(e, h) { handlers.set(e, h); },
  registerCommand() {},
  registerTool(t) { tool = t; },
  sendUserMessage() { return undefined; },
};
const mod = await import(pathToFileURL(process.env.EXT).href);
mod.default(pi);
await tool.execute();
for (let i = 0; i < 60 && !existsSync(process.env.FM_ARM_LOG); i += 1) await new Promise((r) => setTimeout(r, 100));
const rows = existsSync(process.env.FM_ARM_LOG) ? readFileSync(process.env.FM_ARM_LOG, "utf8").trim().split("\n") : [];
if (rows.length === 0 || !rows.every((row) => row.startsWith("plain-arm="))) {
  throw new Error(`a home that does not run the host must spawn only the plain arm: ${rows.join(" | ")}`);
}
await handlers.get("session_shutdown")({}, {});
process.exit(0);
EOF
)
    status=$?
    expect_code 0 "$status" "omp watch extension gate ($label): $out"
    [ -z "$out" ] || fail "omp watch extension gate test printed output ($label): $out"
  done
  pass ".omp watch extension: a home without config/supervision-host or with an off file keeps the plain arm"
}

# A host cycle boundary can close with only a "supervision-host:" line; left
# unconsumed across a session replacement it rides the persisted handoff and
# the successor session loads and replays it.
test_watch_extension_replays_a_host_only_boundary_across_replacement() {
  local repo home log out status
  repo="$TMP_ROOT/watch-host-handoff/repo"; home="$TMP_ROOT/watch-host-handoff/home"; log="$TMP_ROOT/watch-host-handoff/arm.log"
  install_omp_extension_fixture "$repo"
  mkdir -p "$home/state" "$home/config"
  : > "$home/config/supervision-host"
  cat > "$repo/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = --handling-delivered ] && exit 0
exit 1
SH
  cat > "$repo/bin/fm-supervision-host.sh" <<'SH'
#!/usr/bin/env bash
printf 'host=%s\n' "$$" >> "${FM_ARM_LOG:?}"
printf 'watcher: started pid=%s (beacon fresh) recovery-generation=gen-%s\n' "$$" "$$"
if [ "$(grep -c '^host=' "$FM_ARM_LOG")" -eq 1 ]; then
  sleep 1
  printf 'supervision-host: outcome 1 for demo [captain]: fixture boundary\n'
  exit 0
fi
sleep 30
SH
  chmod +x "$repo/bin/fm-watch-arm.sh" "$repo/bin/fm-supervision-host.sh"
  out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" FM_ARM_LOG="$log" FM_WATCH_REARM_RETRY_LIMIT=1 FM_WATCH_REARM_RETRY_BASE_MS=5 FM_WATCH_REARM_RETRY_MAX_MS=10 \
    EXT="$repo/.omp/extensions/fm-primary-omp-watch.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { writeFileSync, readFileSync, existsSync } from "node:fs";
writeFileSync(`${process.env.FM_HOME}/state/.lock`, `${process.pid}\n`);
const handoff = `${process.env.FM_HOME}/state/extensions/omp-primary-watch/session-replacement-actionable.json`;
const handlers = new Map(); let tool = null; const sent = [];
const pi = {
  on(e, h) { handlers.set(e, h); },
  registerCommand() {},
  registerTool(t) { tool = t; },
  sendUserMessage(m, o) { sent.push({ m, o }); return undefined; },
};
const mod = await import(pathToFileURL(process.env.EXT).href);
mod.default(pi);
await tool.execute();
for (let i = 0; i < 60 && sent.length < 1; i += 1) await new Promise((r) => setTimeout(r, 100));
if (sent.length !== 1) throw new Error(`expected one boundary follow-up, saw ${sent.length}: ${JSON.stringify(sent)}`);
const boundary = "supervision-host: outcome 1 for demo [captain]: fixture boundary";
if (!sent[0].m.includes(boundary)) throw new Error(`the follow-up lacks the boundary line: ${sent[0].m}`);
// The session is replaced before omp consumes the boundary follow-up.
await handlers.get("session_shutdown")({}, {});
const stored = JSON.parse(readFileSync(handoff, "utf8"));
if (stored.pending.length !== 1 || !stored.pending[0].message.includes(boundary)) {
  throw new Error(`the unconsumed boundary did not ride the handoff: ${JSON.stringify(stored)}`);
}
await handlers.get("session_start")({ type: "session_start" }, {});
for (let i = 0; i < 60 && sent.length < 2; i += 1) await new Promise((r) => setTimeout(r, 100));
const replays = sent.slice(1);
if (replays.some((item) => item.m.includes("watcher: FAILED"))) throw new Error(`the successor failed to load the handoff: ${JSON.stringify(replays)}`);
if (replays.length !== 1 || !replays[0].m.includes(boundary)) throw new Error(`the successor did not replay the boundary: ${JSON.stringify(replays)}`);
await handlers.get("before_agent_start")({ type: "before_agent_start", prompt: replays[0].m }, {});
await handlers.get("session_shutdown")({}, {});
if (existsSync(handoff)) throw new Error("a consumed replay must not ride the replacement handoff again");
process.exit(0);
EOF
)
  status=$?
  expect_code 0 "$status" "omp watch extension host-only handoff: $out"
  [ -z "$out" ] || fail "omp watch extension host-only handoff test printed output: $out"
  pass ".omp watch extension: a host-only boundary rides the replacement handoff and replays in the successor session"
}

# A host whose exit reaches the extension in separate stream chunks is
# delivered once at its close: a successor host whose status and signal lines
# land while the previous wake is still being delivered, with its outcome lines
# after a pause, reaches main as one follow-up carrying both.
test_watch_extension_delivers_a_split_host_close_whole() {
  local repo home log out status
  repo="$TMP_ROOT/watch-host-split/repo"; home="$TMP_ROOT/watch-host-split/home"; log="$TMP_ROOT/watch-host-split/arm.log"
  install_omp_extension_fixture "$repo"
  mkdir -p "$home/state" "$home/config"
  : > "$home/config/supervision-host"
  cat > "$repo/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = --handling-delivered ] && exit 0
exit 1
SH
  cat > "$repo/bin/fm-supervision-host.sh" <<'SH'
#!/usr/bin/env bash
printf 'host=%s\n' "$$" >> "${FM_ARM_LOG:?}"
started="watcher: started pid=$$ (beacon fresh) recovery-generation=gen-$$"
case "$(grep -c '^host=' "$FM_ARM_LOG")" in
  1)
    printf '%s\n' "$started"
    sleep 1
    printf 'signal: omp-host first\n'
    exit 0
    ;;
  2)
    printf '%s\nsignal: omp-host second\n' "$started"
    sleep 1
    printf 'supervision-host: outcome 2 for demo [captain]: fixture split\n'
    exit 0
    ;;
esac
printf '%s\n' "$started"
sleep 30
SH
  chmod +x "$repo/bin/fm-watch-arm.sh" "$repo/bin/fm-supervision-host.sh"
  out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" FM_ARM_LOG="$log" FM_WATCH_REARM_RETRY_LIMIT=1 FM_WATCH_REARM_RETRY_BASE_MS=5 FM_WATCH_REARM_RETRY_MAX_MS=10 \
    EXT="$repo/.omp/extensions/fm-primary-omp-watch.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { writeFileSync } from "node:fs";
writeFileSync(`${process.env.FM_HOME}/state/.lock`, `${process.pid}\n`);
const handlers = new Map(); let tool = null; const sent = [];
const pi = {
  on(e, h) { handlers.set(e, h); },
  registerCommand() {},
  registerTool(t) { tool = t; },
  sendUserMessage(m, o) { sent.push({ m, o }); return undefined; },
};
const mod = await import(pathToFileURL(process.env.EXT).href);
mod.default(pi);
await tool.execute();
for (let i = 0; i < 80 && sent.length < 2; i += 1) await new Promise((r) => setTimeout(r, 100));
const second = sent.filter((item) => item.m.includes("signal: omp-host second"));
if (second.length !== 1) throw new Error(`expected one follow-up for the split close, saw ${second.length}: ${JSON.stringify(sent)}`);
if (!second[0].m.includes("supervision-host: outcome 2 for demo [captain]: fixture split")) {
  throw new Error(`the split close was delivered without its outcome line: ${second[0].m}`);
}
await handlers.get("session_shutdown")({}, {});
process.exit(0);
EOF
)
  status=$?
  expect_code 0 "$status" "omp watch extension split host close: $out"
  [ -z "$out" ] || fail "omp watch extension split host close test printed output: $out"
  pass ".omp watch extension: a host close split across stream chunks reaches main as one whole follow-up"
}

# Away mode on an omp primary: an away record keeps the arm down, the
# extension starts the pane-free daemon pinned to this session, relays the
# daemon's queued escalations as follow-ups, and re-arms once the record goes.
test_watch_extension_hands_away_mode_to_the_daemon() {
  local repo home log out status
  repo="$TMP_ROOT/watch-away/repo"; home="$TMP_ROOT/watch-away/home"; log="$TMP_ROOT/watch-away/arm.log"
  install_omp_extension_fixture "$repo"
  mkdir -p "$home/state"
  : > "$home/state/.afk"
  cat > "$repo/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
printf 'plain-arm=%s\n' "$$" >> "${FM_ARM_LOG:?}"
printf 'watcher: started pid=%s (beacon 0s)\n' "$$"
sleep 30
SH
  cat > "$repo/bin/fm-afk-start.sh" <<'SH'
#!/usr/bin/env bash
printf 'daemon backend=%s target=%s prepared=%s\n' "${FM_SUPERVISOR_BACKEND:-}" "${FM_SUPERVISOR_TARGET:-}" \
  "${FM_AFK_STATE_PREPARED:-}" >> "${FM_ARM_LOG:?}"
trap 'printf "daemon stopped\n" >> "$FM_ARM_LOG"; exit 0' TERM
sleep 30 & wait
SH
  chmod +x "$repo/bin/fm-watch-arm.sh" "$repo/bin/fm-afk-start.sh"
  out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" FM_ARM_LOG="$log" FM_OMP_AWAY_POLL_MS=50 \
    EXT="$repo/.omp/extensions/fm-primary-omp-watch.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { writeFileSync, readFileSync, existsSync, mkdirSync, rmSync } from "node:fs";
const state = `${process.env.FM_HOME}/state`;
writeFileSync(`${state}/.lock`, `${process.pid}\n`);
const handlers = new Map(); let tool = null; const sent = [];
const pi = {
  on(e, h) { handlers.set(e, h); },
  registerCommand() {},
  registerTool(t) { tool = t; },
  sendUserMessage(m, o) { sent.push({ m, o }); return undefined; },
};
const rows = () => (existsSync(process.env.FM_ARM_LOG) ? readFileSync(process.env.FM_ARM_LOG, "utf8") : "");
const until = async (ok, what) => {
  for (let i = 0; i < 100 && !ok(); i += 1) await new Promise((r) => setTimeout(r, 50));
  if (!ok()) throw new Error(`${what}: ${rows()}`);
};
const mod = await import(pathToFileURL(process.env.EXT).href);
mod.default(pi);
const result = await tool.execute();
if (!/the away-mode daemon owns supervision/.test(result.content[0].text)) throw new Error(`no stand-down: ${result.content[0].text}`);
await until(() => rows().includes(`daemon backend=omp target=${process.pid} prepared=1`), "the daemon was not started for this session");
if (rows().includes("plain-arm=")) throw new Error(`an away record still armed: ${rows()}`);
const spool = `${state}/extensions/omp-primary-watch/deliveries`;
mkdirSync(spool, { recursive: true });
writeFileSync(`${spool}/1-1-1.msg`, "away escalation");
await until(() => sent.length === 1, "the queued escalation was not delivered");
if (sent[0].m !== "away escalation" || sent[0].o?.deliverAs !== "followUp") throw new Error(`bad delivery: ${JSON.stringify(sent)}`);
if (existsSync(`${spool}/1-1-1.msg`)) throw new Error("a delivered escalation stayed queued");
rmSync(`${state}/.afk`);
await until(() => rows().includes("daemon stopped") && rows().includes("plain-arm="), "the return did not stop the daemon and re-arm");
await handlers.get("session_shutdown")({}, {});
process.exit(0);
EOF
)
  status=$?
  expect_code 0 "$status" "omp watch extension away mode: $out"
  [ -z "$out" ] || fail "omp watch extension away mode test printed output: $out"
  pass ".omp watch extension: an away record hands supervision to a pane-free daemon whose escalations arrive as follow-ups"
}

# The acknowledged hand-back owner on an omp primary retries through the
# extension's delivery queue, never a pane.
test_handoff_retry_queues_an_omp_delivery() {
  local home owner msg i
  home="$TMP_ROOT/handoff-omp"
  mkdir -p "$home/state" "$home/config"
  printf 'holder:omp\n' > "$home/state/.lock"
  printf 'tok-1\n' > "$home/state/.supervision-handoff-pending"
  : > "$home/config/supervision-handoff-ack"
  fm_test_track_watcher_state "$home/state"
  FM_HOME="$home" FM_LOCK_HOLDER=omp FM_SUPERVISION_HOST_PRIMARY=omp FM_SUPERVISION_HANDOFF_RETRY_SECONDS=1 \
    FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
    "$ROOT/bin/fm-supervision-handoff.sh" tok-1 999999 >/dev/null 2>&1 &
  owner=$!
  for i in $(seq 1 200); do
    msg=$(find "$home/state/extensions/omp-primary-watch/deliveries" -name '*.msg' 2>/dev/null | head -1)
    [ -z "$msg" ] || break
    sleep 0.1
  done
  rm -f "$home/state/.supervision-handoff-pending"
  wait "$owner" 2>/dev/null || true
  kill -TERM "$(cut -f1 "$home/state/.supervision-host-left" 2>/dev/null)" 2>/dev/null || true
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-watch-arm.sh" --stop >/dev/null 2>&1 || true
  [ -n "$msg" ] || fail "omp hand-back: no retry was queued: $(cat "$home/state/.supervision-handoff.log" 2>/dev/null)"
  assert_grep 'FIRSTMATE_OP: v1 watcher: check: supervision-handoff' "$msg" "the retry must be operational watcher input"
  assert_grep $'\tretry\ttok-1\tqueued' "$home/state/.supervision-handoff.log" "the retry must log its queued verdict"
  pass "omp hand-back: an unacknowledged hand-back retries through the extension's delivery queue"
}

# omp loads in-process task agents from the same cached extension module.
# A nested session must not replace the primary's generation or own its arm.
test_watch_extension_isolates_in_process_task_agents() {
  local repo home out status
  repo="$TMP_ROOT/watch-task-agent/repo"; home="$TMP_ROOT/watch-task-agent/home"
  install_omp_extension_fixture "$repo"
  mkdir -p "$home/state" "$home/config"
  cat > "$repo/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" >> "$FM_ARM_LOG"
printf 'watcher: started pid=%s (beacon fresh) recovery-generation=fixture\n' "$$"
exec sleep 30
SH
  chmod +x "$repo/bin/fm-watch-arm.sh"
  out=$(FM_HOME="$home" FM_ROOT_OVERRIDE="$repo" FM_ARM_LOG="$home/arms" \
    EXT="$repo/.omp/extensions/fm-primary-omp-watch.ts" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
import { writeFileSync, readFileSync, existsSync, watch } from "node:fs";
writeFileSync(`${process.env.FM_HOME}/state/.lock`, `${process.pid}\n`);
const { default: bind } = await import(pathToFileURL(process.env.EXT).href);
function seat() {
  const handlers = new Map(); let tool;
  bind({ on(e, h) { handlers.set(e, h); }, registerCommand() {}, registerTool(t) { tool = t; }, sendUserMessage() {} });
  return { handlers, arm: () => tool.execute() };
}
const parent = seat();
await parent.handlers.get("session_start")({}, {});
const child = seat();
if (!(await parent.arm()).details.ok) throw new Error("a task-agent factory invalidated the primary's repair tool");
await child.handlers.get("session_start")({}, {});
if (!(await parent.arm()).details.ok) throw new Error("a pathless task-agent start invalidated the primary's repair tool");
await child.handlers.get("session_start")({}, { sessionManager: {
  getSessionFile: () => "/sessions/main/Task.jsonl",
  getHeader: () => ({ parentSession: "/sessions/main.jsonl" }),
} });
if ((await child.arm()).details.ok) throw new Error("a nested task agent must not arm primary supervision");
await child.handlers.get("session_shutdown")({}, {});
if (!(await parent.arm()).details.ok) throw new Error("task-agent shutdown invalidated the primary's repair tool");
await new Promise((resolve, reject) => {
  const finish = error => { clearTimeout(timer); observer.close(); error ? reject(error) : resolve(); };
  const ready = () => {
    if (existsSync(process.env.FM_ARM_LOG) && readFileSync(process.env.FM_ARM_LOG, "utf8").endsWith("\n")) finish();
  };
  const observer = watch(process.env.FM_HOME, ready).on("error", finish);
  const timer = setTimeout(() => finish(new Error("primary arm never published")), 5000);
  ready();
});
if (readFileSync(process.env.FM_ARM_LOG, "utf8").trim().split("\n").length !== 1) throw new Error("a task agent replaced the primary watcher");
await parent.handlers.get("session_shutdown")({}, {});
if ((await parent.arm()).details.ok) throw new Error("a shutting-down primary must still refuse repair");
await parent.handlers.get("session_start")({}, {});
if (!(await parent.arm()).details.ok) throw new Error("a replacement primary must automatically regain repair");
await parent.handlers.get("session_shutdown")({}, {});
EOF
)
  status=$?
  expect_code 0 "$status" "omp in-process task-agent isolation: $out"
  pass ".omp watch extension: task-agent bind/shutdown cannot steal primary watcher ownership"
}

test_worker_posture_overlay_pins
test_watch_extension_isolates_in_process_task_agents
test_secondmate_omp_launch_survives_a_minimal_terminal_path
test_secondmate_omp_launch_survives_a_minimal_terminal_path default
test_watch_extension_creates_safe_state_under_group_umask
test_detection_anchored_name_and_marker_precedence
test_lock_identity_and_liveness_classification
test_spawn_launch_line_and_worker_wiring
test_spawn_model_validation_scoped_to_listed_providers
test_secondmate_launch_relies_on_discovery
test_secondmate_config_pinned_model_is_validated
test_worker_omp_profile_pin
test_worker_omp_profile_refusals
test_secondmate_omp_profile_pin
test_secondmate_omp_profile_absent_or_foreign_adds_nothing
test_antigravity_route_refuses
test_secondmate_omp_profile_malformed_refuses
test_busy_extension_lifecycle
test_profile_choice_by_usage_exhaustion_rules_and_pin
test_profile_choice_follows_account_rules_and_login_identity
test_spawn_records_and_reports_a_usage_choice
test_control_composer_and_model_tables
test_ownership_proof_is_omp_keyed
test_named_holder_extensions
test_turnend_guard_extension_compels_one_continuation
test_watch_extension_arms_and_delivers
test_watch_extension_runs_the_supervision_host
test_watch_extension_runs_the_supervision_host quiet
test_watch_extension_keeps_the_arm_without_the_file_or_with_off
test_watch_extension_replays_a_host_only_boundary_across_replacement
test_watch_extension_delivers_a_split_host_close_whole
test_watch_extension_hands_away_mode_to_the_daemon
test_handoff_retry_queues_an_omp_delivery
