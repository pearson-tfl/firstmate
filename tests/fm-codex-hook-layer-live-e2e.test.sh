#!/usr/bin/env bash
# Live guard for the codex crewmate launch's hook posture.
#
# The verdict here comes from the installed codex, not from a stub: a stub can
# only confirm the assumption already written into it, and what this guard
# protects is exactly a vendor-owned surface. Codex blocks a fresh crewmate
# launch on an unanswerable "Hooks need review" modal whenever the machine's
# ~/.codex/hooks.json or a project's .codex/hooks.json carries a hook it has no
# persisted trust for, so the crewmate launch requests hook disablement
# (bin/fm-spawn.sh's launch template owns the flag and policy limitation).
#
# The guard replays the REAL launch flags fm-spawn builds - captured from a
# spawn driven through a fake pane - against the installed codex and verifies
# that fresh and native-style resume forms parse. A scratch config starts with
# hooks enabled; the same captured global flags must override it to false.
# This controlled-config proof is not a guarantee against managed policies
# that re-enable hooks. No model prompt or actual session resume is submitted.
#
# It spends no model tokens (`codex features list` resolves configuration only),
# so it runs by default wherever codex is installed.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

fm_live_gate default-on FM_CODEX_HOOK_LAYER_LIVE codex

CODEX_BIN=$(command -v codex)
CODEX_VERSION=$("$CODEX_BIN" --version 2>&1)
TMP_ROOT=$(fm_test_tmproot fm-codex-hook-layer-live)
mkdir -p "$TMP_ROOT/user-home" "$TMP_ROOT/codex-home"
printf '[features]\nhooks = true\n' > "$TMP_ROOT/codex-home/config.toml"

scratch_codex() {
  env -i HOME="$TMP_ROOT/user-home" CODEX_HOME="$TMP_ROOT/codex-home" \
    PATH="$PATH" TERM=dumb "$CODEX_BIN" "$@"
}

# capture_codex_launch <name> <extra fm-spawn args...>: spawns a codex crewmate
# against a fake pane and echoes the literal launch command firstmate sent.
capture_codex_launch() {
  local name=$1
  shift
  local case_dir home proj wt fakebin launchlog id
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt="$case_dir/wt"
  launchlog="$case_dir/launch.log"
  id="codex-hook-layer-$name"
  fakebin=$(fm_test_make_spawn_fakebin "$case_dir/fake")
  fm_test_spawn_home "$home" codex
  printf 'approve-for-me\n' > "$home/config/codex-approval-mode"
  fm_test_spawn_brief "$home" "$id"
  fm_git_worktree "$proj" "$wt" "wt-$name"
  : > "$launchlog"
  FM_FAKE_LAUNCH_LOG="$launchlog" \
    fm_test_run_spawn "$home" "$wt" "$fakebin" "$id" "$proj" "$@" >/dev/null 2>&1 ||
    fail "codex $CODEX_VERSION: fm-spawn could not build a crewmate launch"
  cat "$launchlog"
}

# codex_global_flags <launch command>: the flags between the codex executable
# and the positional brief, which is everything codex itself is configured by.
codex_global_flags() {
  local launch=$1 flags
  flags=${launch#*codex }
  flags=${flags%%\"\$(*}
  printf '%s' "$flags"
}

test_installed_codex_accepts_requested_hook_disablement_for_the_captured_crewmate_launch() {
  local launch flags listing help shape
  launch=$(capture_codex_launch ship --mode no-mistakes --yolo off)
  flags=$(codex_global_flags "$launch")
  case " $flags " in
    *' --approve-for-me '*) ;;
    *) fail "codex $CODEX_VERSION captured launch omitted --approve-for-me" ;;
  esac
  case " $flags " in
    *' --dangerously-bypass-approvals-and-sandbox '*)
      fail "codex $CODEX_VERSION captured launch retained the complete-bypass posture"
      ;;
  esac

  for shape in fresh resume; do
    # Native restore appends resume arguments to the saved global flag vector.
    # --help parses both forms without starting or resuming any agent session.
    if [ "$shape" = fresh ]; then
      help=$(eval "scratch_codex $flags --help" 2>&1) ||
        fail "codex $CODEX_VERSION rejected fresh launch flags: $help"
      assert_contains "$help" 'Usage: codex' "codex $CODEX_VERSION did not print launch help"
    else
      help=$(eval "scratch_codex $flags resume 00000000-0000-4000-8000-000000000001 --help" 2>&1) ||
        fail "codex $CODEX_VERSION rejected resume flags: $help"
      assert_contains "$help" 'Usage: codex resume' "codex $CODEX_VERSION did not print resume help"
    fi
    # Resume has no features-list subcommand. Inspect its unchanged global
    # config vector through the token-free features API, not a model turn.
    listing=$(eval "scratch_codex $flags features list" 2>&1) ||
      fail "codex $CODEX_VERSION rejected $shape configuration: $listing"
    printf '%s\n' "$listing" | awk '$1 == "hooks" && $NF == "false" { found=1 } END { exit !found }' ||
      fail "codex $CODEX_VERSION did not override hooks=true for $shape: $listing"
    printf 'ok - codex %s: %s parser accepted captured flags; hooks=false against hooks=true scratch config\n' "$CODEX_VERSION" "$shape"
  done
}

test_installed_codex_still_reports_the_hook_feature() {
  local listing
  listing=$(scratch_codex features list 2>&1) ||
    fail "codex $CODEX_VERSION could not list its feature flags: $listing"
  printf '%s\n' "$listing" | awk '$1 == "hooks" && $NF == "true" { found=1 } END { exit !found }' ||
    fail "codex $CODEX_VERSION did not honor the hooks=true scratch baseline: $listing"

  printf 'ok - codex %s: scratch baseline reports hooks=true\n' "$CODEX_VERSION"
}

test_installed_codex_still_reports_the_hook_feature
test_installed_codex_accepts_requested_hook_disablement_for_the_captured_crewmate_launch

echo "# all fm-codex-hook-layer-live-e2e tests passed"
