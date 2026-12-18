#!/usr/bin/env bash
# tests/lib.sh - shared primitives for firstmate behavior tests.
#
# Source this from a test file:
#   # shellcheck source=tests/lib.sh
#   . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
#
# It provides the boilerplate every test file used to re-roll: ok/not-ok
# reporters, TAP plan and completion (fm_test_run), a self-cleaning temp root,
# fakebin/PATH-shim helpers, deterministic git identity and fixture builders,
# state/<id>.meta writers, and the common string/exit-code/file assertions. Shared fake-toolchain and spawn-world
# builders live in tests/fixtures.sh; wake-queue mocks in wake-helpers.sh;
# secondmate-lifecycle mocks in secondmate-helpers.sh; supervision-host
# fixtures in supervision-host-helpers.sh. Suite-specific fakes
# that encode a single test's terminal or lifecycle assumptions still belong
# with the tests that own them.
#
# ROOT is exported as the firstmate repo root (this file lives in tests/), so a
# sourcing test can use "$ROOT/bin/..." without recomputing it.

# Idempotent guard: behavior-area helper files (secondmate-helpers.sh,
# wake-helpers.sh, fixtures.sh) source this library for ROOT/fail/pass, and the
# test that includes them may also source it directly. Re-sourcing must not wipe
# the registered-cleanup array or reset state.
if [ -n "${FM_TEST_LIB_SOURCED:-}" ]; then
  return 0
fi
FM_TEST_LIB_SOURCED=1

# Pin the fixture umask. Firstmate's state-root and process-event contracts
# refuse group- or world-writable state directories, and a permissive ambient
# umask (e.g. 0002) makes every `mkdir state` fixture fail that contract before
# the behavior under test can even run. 022 is the conventional default this
# suite's fixtures were written against.
umask 022

# Fixture Git isolation for every suite that reaches this library; the helper's
# header owns the invariant and the layers it deliberately leaves in force.
# shellcheck source=tests/git-config-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/git-config-helpers.sh"

# Exempt firstmate's own test suite from the gate-lifecycle refusal
# (bin/fm-gate-refuse-lib.sh). The no-mistakes gate runs this suite FROM a gate
# worktree - the exact environment that guard refuses - so without this every
# test that drives the real fm-spawn/fm-send/fm-teardown would be refused during
# firstmate's own validation. A confused gate agent never sources this helper, so
# the boundary against the real hazard is unaffected. tests/fm-gate-refuse.test.sh
# strips this to verify real refusal.
export FM_GATE_REFUSE_BYPASS=1

# Arms the test-only seams bin/ scripts expose (e.g. fm-afk-launch.sh's
# FM_TEST_HARNESS harness pin). Normal primary launches do not arm it, so a
# leaked harness pin alone stays inert outside a suite.
export FM_TEST_SEAM=1
# Synthetic harnesses produce no native launch receipt unless a case supplies
# one. Still inspect immediately, but do not wait 30s for an absent real agent.
# Live launch-readback guards explicitly restore a bounded readiness wait.
export FM_LAUNCH_VERIFY_TIMEOUT=${FM_LAUNCH_VERIFY_TIMEOUT:-0}

# bin/backends/orca.sh falls back to the CLI a paired Orca server leaves in
# ~/.orca/cli/bin; on such a host a case that hides `orca` from PATH would
# otherwise drive the real runtime. A case that needs the fallback sets its own.
export FM_BACKEND_ORCA_BUNDLE_BIN=/nonexistent/fm-test-no-orca-bundle

# Clear the task-worker marker bin/fm-spawn.sh exports into ship and scout
# panes. This suite builds git-init fixture repositories whose primary checkout
# it runs a copied bin/fm-test-run.sh in, and that runner refuses the primary
# under the marker. A case that verifies the refusal sets FM_TASK_ID itself.
unset FM_TASK_ID

# Clear main's launch-claim receipt (bin/fm-lock.sh). A suite run from a
# recovered main inherits it, and every named-holder case in a temp home would
# then take the receipt path instead of ordinary acquisition.
unset FM_LOCK_RECEIPT

# Clear the tasks-axi env overrides. An operator shell exports TASKS_AXI_FILE
# (and may export TASKS_AXI_BACKEND) at its real home's backlog, and tasks-axi
# resolves that env AHEAD of the .tasks.toml a fixture copies, so a suite that
# seeds a temp home with bare `tasks-axi` would silently write the operator's
# live backlog instead - tests/fm-public-followup.test.sh did exactly that. Every
# fixture addresses its own data/backlog.md through its copied .tasks.toml, an
# explicit --file, or bin/fm-tasks-axi.sh; a case that verifies the wrapper
# against an ambient override sets TASKS_AXI_FILE itself.
unset TASKS_AXI_FILE TASKS_AXI_BACKEND

# Clear the Rex block identity an operator's terminal exports. Run directly
# inside a Rex block, the suite would otherwise auto-detect the rex backend
# (bin/fm-backend.sh's fm_backend_detect) and place fixture tasks into the
# operator's live Rex session. REX_BIN_DIR stays so the real-server smoke test
# can find the CLI; a case that verifies detection sets these itself.
unset REX_SESSION REX_BLOCK
# Likewise the Orca terminal handle an Orca terminal exports, which supervisor
# discovery (bin/fm-supervisor-target-lib.sh) reads as the seat's endpoint.
unset ORCA_TERMINAL_HANDLE

# Keep the suite off this machine's real omp profiles and exhausted-login
# record (bin/fm-omp-profile-lib.sh, bin/fm-worker-account-lib.sh): both paths
# name nothing, so an omp launch stays ambient and no login reads exhausted
# unless a case builds its own.
export FM_OMP_ROOT="${TMPDIR:-/tmp}/fm-test-no-omp-root.$$"
export FM_EXHAUSTED_LOGINS="${TMPDIR:-/tmp}/fm-test-no-exhausted-logins.$$"

# Write the tracked default backlog configuration into a fixture home. Never copy
# "$ROOT/.tasks.toml": an operator's primary checkout keeps a gitignored override
# there (for example a beads backend at its live backlog), so a copy points the
# fixture at the operator's queue and produces false failures. This mirrors the
# tracked .tasks.toml defaults.
fm_test_tasks_toml() {  # <destination-file>
  cat > "$1" <<'TOML'
backend = "markdown"

[markdown]
path = "data/backlog.md"
archive = "data/done-archive.md"
done_keep = 10
TOML
}

# Resolve the repo root from this library's own location. Consumed by sourcing
# test files, not by this library, so it reads as "unused" here.
# shellcheck disable=SC2034
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# --- reporters --------------------------------------------------------------

fail() {
  printf 'not ok - %s\n' "$1" >&2
  exit 1
}

pass() {
  printf 'ok - %s\n' "$1"
}

# Skips by ruling on #5065: a case that needs the process-ancestry ownership
# or the pid on lock line 1 that #5065 deleted reports one TAP ok line with a
# SKIP directive naming the ticket that owns its un-skip, so the plan count
# stays whole. Usage, first line of the case: skip_5138 <case> && return 0
skip_5137() {  # <case>
  printf 'ok - %s # SKIP needs a pid on lock line 1, which no session writes since #5065; Pi, omp and Cursor adapters, see #5137\n' "$1"
}
# A whole file skipped on the same ruling: a gate skip, so the runner counts it.
# Usage, at top level: skip_file_5138 && exit 0. The helper returns rather than
# exiting so ShellCheck still analyses the file's un-skipped body.
skip_file_5138() {
  printf 'skip: needs the session ownership #5065 deleted (process ancestry or a pid on lock line 1); supervision host inert, see #5138\n'
}
skip_5138() {  # <case>
  printf 'ok - %s # SKIP needs the session ownership #5065 deleted (process ancestry or a pid on lock line 1); supervision host and task leases inert, see #5138\n' "$1"
}

# fm_test_run <test-function>...
# Print a TAP plan 1..N derived from the function names (N is $#), run each
# function (each must emit exactly one `ok - ` line via pass), then print
# FM_TEST_COMPLETE. Adding a test is adding a name to this call; N is not a
# separately maintained numeral. The names given are the names run.
# bin/fm-test-tap-verify.sh is the completeness checker the stock macOS Bash
# job uses against that plan and marker.
fm_test_run() {
  local name kind
  [ "$#" -gt 0 ] || fail "fm_test_run: no tests registered"
  printf '1..%s\n' "$#"
  while [ "$#" -gt 0 ]; do
    name=$1
    shift
    kind=$(type -t "$name" 2>/dev/null || true)
    [ "$kind" = function ] || fail "fm_test_run: $name is not a function"
    "$name"
  done
  printf 'FM_TEST_COMPLETE\n'
}

# The tmux isolation every ship and scout launch starts with (bin/fm-spawn.sh
# header, "Worker tmux isolation"); the task temp root is /tmp/fm-<id>.
fm_test_worker_tmux_isolation() {  # <id>
  printf "unset TMUX TMUX_PANE SSH_CONNECTION SSH_CLIENT SSH_TTY; export TMUX_TMPDIR='/tmp/fm-%s/tmux'; " "$1"
}

# The home every launch names (bin/fm-spawn.sh, launch-home prefix): the
# spawning home's FM_HOME with this process's directory overrides cleared.
fm_test_launch_home_prefix() {  # <home>
  printf "export FM_ROOT_OVERRIDE= FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_PROJECTS_OVERRIDE= FM_CONFIG_OVERRIDE= FM_HOME='%s'; " "$1"
}

# Harness argument assertions reuse the emitted prefix rather than duplicating
# its per-spawn env-file path. The dispatch suite executes it separately to prove
# credential preservation, hooks-path selection and invalid-count refusal.
fm_test_launch_git_prefix() {  # <launch>
  local launch=$1 helper tail end=' || return 1 2>/dev/null || exit 1; '
  case "$launch" in
    *' env-file '*"$end"*) ;;
    *) fail "launch has no complete Git configuration prefix" ;;
  esac
  helper=${launch%%' env-file '*}
  helper=${helper##*; }
  tail=${launch#*' env-file '}
  tail=${tail%%"$end"*}
  printf '%s env-file %s%s' "$helper" "$tail" "$end"
}

# The command a pane runs after the launch's Git configuration prefix and its
# leading export and unset statements, for suites that split it into arguments.
fm_test_launch_command() {  # <launch>
  local command=$1 end=' || return 1 2>/dev/null || exit 1; '
  case "$command" in *"$end"*) command=${command#*"$end"} ;; esac
  while [[ "$command" == export\ *\;* || "$command" == unset\ *\;* ]]; do
    command=${command#*; }
  done
  printf '%s' "$command"
}

# --- self-cleaning temp root ------------------------------------------------
#
# fm_test_tmproot <prefix> echoes a fresh temp dir and registers it for removal
# on EXIT/INT/TERM. A test file that needs extra teardown (e.g. killing a
# daemon) should define its own EXIT trap and call fm_test_cleanup from inside
# it so registered dirs are still removed.
#
# The call site is almost always `TMP_ROOT=$(fm_test_tmproot prefix)`, which
# forks a subshell to capture stdout. Anything that function does to the
# current shell's state - an array append, a trap - dies with that subshell
# and never reaches the real caller, so registration cannot go through
# in-process state. `$$` is the one thing bash keeps stable across that
# boundary (it always resolves to the invoking shell's PID, not the
# subshell's - see `man bash` on `$$`), so fm_test_tmproot records the
# directory in a `$$`-keyed registry file instead, and the trap that reaps
# that file is armed once, here, at source time - which always runs in the
# real caller, never a subshell.

# fm_test_tmpdir: directory used for registries and fixture roots.
# Resolves absolute or relative TMPDIR to an existing physical directory,
# falling back to /tmp if resolution fails or the directory contains .git.
# Keep registries out of git worktree roots so concurrent git add -A cannot
# accidentally stage live test state.
fm_test_tmpdir() {
  local base=${TMPDIR:-/tmp} physical
  base=${base%/}
  [ -n "$base" ] || base=/tmp
  case "$base" in
    /*) ;;
    *)
      if physical=$(CDPATH='' cd -- "$base" 2>/dev/null && pwd -P); then
        base=$physical
      else
        base=/tmp
      fi
      ;;
  esac
  if physical=$(CDPATH='' cd -- "$base" 2>/dev/null && pwd -P); then
    base=$physical
  else
    base=/tmp
  fi
  if [ -e "$base/.git" ]; then
    printf '%s\n' /tmp
    return 0
  fi
  printf '%s\n' "$base"
}

FM_TEST_TMPDIR=$(fm_test_tmpdir) || return 1

FM_TEST_CLEANUP_DIRS=()
FM_TEST_CLEANUP_REGISTRY=$(mktemp "$FM_TEST_TMPDIR/.fm-test-cleanup.$$.XXXXXX") || return 1

fm_test_pid_identity() {
  local pid=$1
  FM_STATE_OVERRIDE="$FM_TEST_TMPDIR" bash -c \
    '. "$1"; fm_pid_identity "$2"' _ "$ROOT/bin/fm-wake-lib.sh" "$pid"
}

FM_TEST_OWNER_IDENTITY=$(fm_test_pid_identity "$$") || {
  rm -f "$FM_TEST_CLEANUP_REGISTRY"
  return 1
}

# --- process-event runner reaping -------------------------------------------
#
# A process-event runner is detached into its own process group and reparents to
# init, so removing a fixture directory does not stop one: only sweeping the home
# that owns it does. Registration goes through a `$$`-keyed registry file for the
# same reason the temp roots do - a fixture home is almost always built inside a
# command substitution (`home=$(make_home x)`), and an array append there never
# reaches the caller, so a suite that tracked its homes in a shell array was
# silently tracking nothing and left every runner it started behind.
#
# The sweep is scoped to the exact home (and its claim root when the suite uses a
# private one). It never matches on a script or process name, which would reach
# into another home's live runners.

FM_TEST_PROCEVENT_REGISTRY=$(mktemp "$FM_TEST_TMPDIR/.fm-test-procevent.$$.XXXXXX") || return 1

fm_test_track_procevent_home() {  # <home> [claim-root]
  [ -n "${1:-}" ] || return 1
  printf '%s\t%s\n' "$1" "${2-}" >> "$FM_TEST_PROCEVENT_REGISTRY"
}

fm_test_reap_procevent_homes() {
  local home claim_root seen=$'\n'
  [ -f "$FM_TEST_PROCEVENT_REGISTRY" ] || return 0
  while IFS=$'\t' read -r home claim_root; do
    [ -n "$home" ] || continue
    case "$seen" in *$'\n'"$home"$'\n'*) continue ;; esac
    seen+="$home"$'\n'
    [ -d "$home/state/procevent" ] || continue
    if [ -n "$claim_root" ]; then
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_PROCEVENT_CLAIM_ROOT="$claim_root" \
        "$ROOT/bin/fm-procevent.sh" sweep-home >/dev/null 2>&1 || true
    else
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
        "$ROOT/bin/fm-procevent.sh" sweep-home >/dev/null 2>&1 || true
    fi
  done < "$FM_TEST_PROCEVENT_REGISTRY"
  rm -f "$FM_TEST_PROCEVENT_REGISTRY"
}

# --- armed watcher reaping ----------------------------------------------------
#
# A real bin/fm-watch.sh a suite arms for a temporary home is a long-lived
# process that outlives the test on its own; only stopping the exact watcher the
# home's lock names ends it. Registration goes through a `$$`-keyed registry
# file for the same reason the runners above do. The reap is scoped to each
# tracked state directory: it reads the home that watcher recorded in its own
# lock and drives the arm's home-scoped --stop against it, which identity-checks
# the pid before signalling, so it never matches on a script or process name and
# never reaches another home's watcher. A tracked state directory a test already
# deleted has no lock and is skipped; that watcher exits on its own home-gone
# check within one poll.

FM_TEST_WATCHER_REGISTRY=$(mktemp "$FM_TEST_TMPDIR/.fm-test-watcher.$$.XXXXXX") || return 1

fm_test_track_watcher_state() {  # <state-dir>
  [ -n "${1:-}" ] || return 1
  printf '%s\n' "$1" >> "$FM_TEST_WATCHER_REGISTRY"
}

fm_test_reap_watchers() {
  local state lock_home seen=$'\n'
  [ -f "$FM_TEST_WATCHER_REGISTRY" ] || return 0
  while IFS= read -r state; do
    [ -n "$state" ] || continue
    case "$seen" in *$'\n'"$state"$'\n'*) continue ;; esac
    seen+="$state"$'\n'
    [ -f "$state/.watch.lock/pid" ] || continue
    # A fixture that fabricates a lock naming this test process (the
    # drain-liveness assertion writes $$ with the runner's own identity) is not
    # an armed watcher. Stopping it would signal the runner, and the suite's
    # TERM trap re-enters this reap, looping forever. Never reap our own pid.
    [ "$(cat "$state/.watch.lock/pid" 2>/dev/null || true)" != "$$" ] || continue
    lock_home=$(cat "$state/.watch.lock/fm-home" 2>/dev/null || true)
    [ -n "$lock_home" ] || continue
    FM_HOME="$lock_home" FM_STATE_OVERRIDE="$state" \
      "$ROOT/bin/fm-watch-arm.sh" --stop >/dev/null 2>&1 || true
  done < "$FM_TEST_WATCHER_REGISTRY"
  rm -f "$FM_TEST_WATCHER_REGISTRY"
}

# Ceiling on how long a fixture's blocking stub may keep polling. A stub that
# waits for a trigger file by re-running `sleep` is a high-frequency source of
# process spawns, and one that outlives its test - because the test was killed
# before any cleanup ran - is what turned leftover fixtures into a host-wide
# process storm. Every blocking stub this suite writes stops itself at this
# bound, so an escaped one is bounded in duration and cost on its own, before
# its owner's guard reaps it.
FM_TEST_STUB_MAX_BLOCK_SECONDS=${FM_TEST_STUB_MAX_BLOCK_SECONDS:-120}
export FM_TEST_STUB_MAX_BLOCK_SECONDS
# The suite's own pid, for a polling fixture to stop once its suite is gone
# (`kill -0 "$FM_TEST_SUITE_PID"` in its loop condition), which bounds it to one
# poll past a runner killed too hard for any cleanup to run.
FM_TEST_SUITE_PID=$$
export FM_TEST_SUITE_PID

# Remove a fixture tree even when it holds a read-only directory, such as the
# spawn-owned state/<id>.git-hooks strip directory.
fm_test_remove_tree() {
  local dir=$1
  if [ -d "$dir" ] && [ ! -L "$dir" ]; then
    find "$dir" -type d -exec chmod u+rwx {} + 2>/dev/null || true
  fi
  rm -rf "$dir"
}

# --- fixture-root process reaping -------------------------------------------
#
# A fixture process whose command line names a fixture root - a stub, a script
# run from a fixture checkout whose bin links back here, or a fake harness
# session - can reparent to init and keep polling after its test ends, and
# removing the root only turns its wait into one that can never finish. Before a
# root is removed, every process naming that exact mktemp root is signalled,
# TERM and then KILL, each followed by a bounded 2s wait. The match is the
# unique per-run root path, never a script or process name, so it cannot reach
# another home's processes; this shell and its ancestors are never signalled.
fm_test_reap_root_processes() {  # <root>
  local root=${1%/} chain pid pids signal i
  [ -n "$root" ] && [ "$root" != / ] || return 0
  chain=" "
  pid=$$
  while [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null; do
    chain="$chain$pid "
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d '[:space:]')
  done
  for signal in TERM KILL; do
    i=0
    while [ "$i" -lt 20 ]; do
      pids=$(ps -ww -eo pid=,args= 2>/dev/null \
        | FM_TEST_REAP_ROOT="$root/" awk -v chain="$chain" \
          'index($0, ENVIRON["FM_TEST_REAP_ROOT"]) && index(chain, " " $1 " ") == 0 { print $1 }')
      [ -n "$pids" ] || return 0
      # shellcheck disable=SC2086 # one argument per pid
      [ "$i" -gt 0 ] || kill -s "$signal" $pids 2>/dev/null
      sleep 0.1
      i=$((i + 1))
    done
  done
}

fm_test_cleanup() {
  local d
  fm_test_reap_watchers
  fm_test_reap_procevent_homes
  for d in "${FM_TEST_CLEANUP_DIRS[@]:-}"; do
    [ -n "$d" ] && fm_test_remove_tree "$d"
  done
  if [ -f "$FM_TEST_CLEANUP_REGISTRY" ]; then
    while IFS= read -r d; do
      [ -n "$d" ] || continue
      fm_test_reap_root_processes "$d"
      fm_test_remove_tree "$d"
    done < "$FM_TEST_CLEANUP_REGISTRY"
    rm -f "$FM_TEST_CLEANUP_REGISTRY"
  fi
}

fm_test_tmproot() {
  local prefix=${1:-fm-test} root tmp_base
  tmp_base=$(fm_test_tmpdir)
  tmp_base=${tmp_base%/}
  root=$(mktemp -d "$tmp_base/${prefix}.XXXXXX") || return 1
  root=$(cd -P -- "$root" && pwd -P) || return 1
  if ! printf '%s\n%s\n' "$$" "$FM_TEST_OWNER_IDENTITY" > "$root/.fm-test-fixture" ||
    ! printf '%s\n' "$root" >> "$FM_TEST_CLEANUP_REGISTRY"; then
    rm -rf "$root"
    return 1
  fi
  printf '%s\n' "$root"
}

trap fm_test_cleanup EXIT
trap 'fm_test_cleanup; exit 130' INT
trap 'fm_test_cleanup; exit 143' TERM
trap 'fm_test_cleanup; exit 129' HUP
trap 'fm_test_cleanup; exit 131' QUIT

# fm_test_reap_orphans: best-effort sweep for fixture roots left behind by a
# prior run that was killed hard enough to skip the traps above (e.g. a
# SIGKILL timeout). Only removes directories carrying the .fm-test-fixture
# marker fm_test_tmproot writes, so it never touches unrelated fm-* tmp dirs
# from real (non-test) firstmate commands. The marker identifies the owning
# shell across PID reuse, so the same live owner always wins over the age
# fallback for dead or unowned roots.
FM_TEST_ORPHAN_MAX_AGE_SECONDS=${FM_TEST_ORPHAN_MAX_AGE_SECONDS:-3600}

fm_test_reap_orphans() {
  local marker dir mtime now owner_pid owner_identity current_identity
  now=$(date +%s)
  for marker in "$FM_TEST_TMPDIR"/fm-*/.fm-test-fixture; do
    [ -e "$marker" ] || continue
    owner_pid=$(sed -n '1p' "$marker" 2>/dev/null) || owner_pid=
    owner_identity=$(sed -n '2,$p' "$marker" 2>/dev/null) || owner_identity=
    case "$owner_pid" in
      '' | *[!0-9]*) ;;
      *)
        current_identity=$(fm_test_pid_identity "$owner_pid" 2>/dev/null) || current_identity=
        if [ -n "$owner_identity" ] && [ "$current_identity" = "$owner_identity" ]; then
          continue
        fi
        ;;
    esac
    mtime=$(stat -c %Y "$marker" 2>/dev/null || stat -f %m "$marker" 2>/dev/null) || continue
    [ $((now - mtime)) -ge "$FM_TEST_ORPHAN_MAX_AGE_SECONDS" ] || continue
    dir=$(dirname "$marker")
    fm_test_reap_root_processes "$dir"
    fm_test_remove_tree "$dir"
  done
}

# A parent coordinator can reap once before it starts isolated child sections.
# Those children use their own EXIT cleanup and must not spend their bounded
# execution window repeating the same global stale-fixture scan.
if [ "${FM_TEST_SKIP_ORPHAN_REAP:-0}" != 1 ]; then
  fm_test_reap_orphans
fi

# --- installed Pi SDK package -----------------------------------------------
#
# fm_pi_package_dir prints the @earendil-works/pi-coding-agent package behind
# the `pi` on PATH, so a real-Pi test exercises the Pi that actually runs:
# FM_PI_PACKAGE_DIR when set (as an absolute path; 1 if it names no
# directory), else the current release of a Pi managed install
# (<agent>/bin/pi beside <agent>/install/current-version), else the package
# enclosing the resolved `pi` entrypoint, else the npm global package. It
# returns 1 when none carries a package.json (a standalone Pi binary has no SDK).
fm_pi_package_dir() {
  local name=@earendil-works/pi-coding-agent bin link dir agent version candidate root
  if [ -n "${FM_PI_PACKAGE_DIR:-}" ]; then
    (cd "$FM_PI_PACKAGE_DIR" 2>/dev/null && pwd -P)
    return
  fi
  if bin=$(command -v pi 2>/dev/null) && [ -n "$bin" ]; then
    while [ -L "$bin" ]; do
      link=$(readlink "$bin") || break
      case "$link" in
        /*) bin=$link ;;
        *) bin=${bin%/*}/$link ;;
      esac
    done
    dir=$(cd "${bin%/*}" 2>/dev/null && pwd -P) || dir=''
    if [ -n "$dir" ] && [ "${dir##*/}" = bin ]; then
      agent=${dir%/*}
      if [ -f "$agent/install/current-version" ] && IFS= read -r version < "$agent/install/current-version"; then
        candidate="$agent/install/releases/$version/node_modules/$name"
        if [ -n "$version" ] && [ -f "$candidate/package.json" ]; then
          printf '%s\n' "$candidate"
          return 0
        fi
      fi
    fi
    while [ -n "$dir" ] && [ "$dir" != / ]; do
      if [ -f "$dir/package.json" ] && grep -q "\"name\": *\"$name\"" "$dir/package.json"; then
        printf '%s\n' "$dir"
        return 0
      fi
      dir=${dir%/*}
    done
  fi
  root=$(npm root -g 2>/dev/null) || root=''
  if [ -n "$root" ] && [ -f "$root/$name/package.json" ]; then
    printf '%s\n' "$root/$name"
    return 0
  fi
  return 1
}

# fm_pi_package_dep <package-dir> <dependency> prints where Node resolves
# <dependency> from the Pi package, in Node's own lookup order: the
# node_modules of the package and then of each ancestor that is not itself a
# node_modules, so a nested copy (npm global install) wins over one hoisted
# beside the package (managed install) or further out (plain npm project).
# It returns 1 when no such directory exists or the package dir does not.
fm_pi_package_dep() {
  local dir dep=$2
  [ -n "$1" ] && dir=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  while :; do
    if [ "${dir##*/}" != node_modules ] && [ -d "$dir/node_modules/$dep" ]; then
      printf '%s\n' "$dir/node_modules/$dep"
      return 0
    fi
    [ -z "$dir" ] && return 1
    dir=${dir%/*}
  done
}

# --- live-capability gate ---------------------------------------------------
#
# fm_live_gate <policy> <vars> [tool ...]
#
# The single gate every live-harness guard opens with, so "can this host run
# this guard for real, and should it?" is decided in one place instead of in
# two dozen hand-rolled env checks. It returns 0 when the guard should run, and
# otherwise ends the script with one runner-readable line:
#
#   skip: live: <tool> absent                 this host cannot run the guard
#   skip: live: disabled by <VAR>=0           an explicit local opt-out
#   skip: live: opt-in; set <VAR>=1 to run    a guard that spends model tokens
#
# <policy> is default-on for a guard that spends no model tokens, so it runs
# wherever its tools are installed - notably on the machine the product and its
# validation actually run on - and opt-in for a guard that submits prompts,
# which stays deliberate. <vars> is the guard's own control variable, or a
# comma-separated list when a guard has more than one entry point.
#
# Setting any of those variables to 1 (or FM_LIVE=1, for every guard at once)
# both turns the guard on and makes an absent tool a hard failure rather than a
# skip, which is how "run it after a harness upgrade" keeps proving the guard
# actually ran. Setting one to 0 (or FM_LIVE=0) turns it off; a guard's own
# variable wins over FM_LIVE.
#
# Sourcing this library also exports FM_GATE_REFUSE_BYPASS=1, which is what
# lets a live guard drive the real fm-spawn/fm-send/fm-teardown from inside a
# no-mistakes gate worktree instead of being refused by
# bin/fm-gate-refuse-lib.sh.
#
# Every path that lets a live run proceed also exports DISABLE_AUTOUPDATER=1,
# so a live harness invocation never lets Claude Code's auto-updater rewrite
# the installed binary out from under the host.

fm_live_gate() {
  local policy=$1 vars=$2
  shift 2
  local var value rest primary requested=0 disabled_by='' tool
  local -a var_list=()

  case "$policy" in
    default-on | opt-in) ;;
    *) fail "fm_live_gate: unknown policy '$policy' (expected default-on or opt-in)" ;;
  esac

  rest=$vars
  while [ -n "$rest" ]; do
    var=${rest%%,*}
    if [ "$var" = "$rest" ]; then
      rest=''
    else
      rest=${rest#*,}
    fi
    [ -n "$var" ] && var_list+=("$var")
  done
  [ "${#var_list[@]}" -gt 0 ] || fail "fm_live_gate: at least one control variable is required"
  primary=${var_list[0]}

  for var in "${var_list[@]}"; do
    value=${!var:-}
    case "$value" in
      1) requested=1 ;;
      0) [ -n "$disabled_by" ] || disabled_by=$var ;;
    esac
  done

  if [ "$requested" -eq 0 ]; then
    if [ -n "$disabled_by" ]; then
      printf 'skip: live: disabled by %s=0\n' "$disabled_by"
      exit 0
    fi
    case "${FM_LIVE:-}" in
      0)
        printf 'skip: live: disabled by FM_LIVE=0\n'
        exit 0
        ;;
      1) requested=1 ;;
      *)
        if [ "$policy" = opt-in ]; then
          printf 'skip: live: opt-in; set %s=1 to run\n' "$primary"
          exit 0
        fi
        ;;
    esac
  fi

  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 && continue
    if [ "$requested" -eq 1 ]; then
      printf 'not ok - %s was requested but %s is not installed\n' "$primary" "$tool" >&2
      exit 1
    fi
    printf 'skip: live: %s absent\n' "$tool"
    exit 0
  done

  export DISABLE_AUTOUPDATER=1
  return 0
}

# --- fakebin / PATH shims ---------------------------------------------------
#
# fm_fakebin <dir> creates <dir>/fakebin and echoes it; prepend it to PATH to
# shadow real tools with stubs. fm_fake_exit0 drops trivial exit-0 stubs for the
# named tools into a fakebin dir. fm_fake_crash_injector drops the shim a fake
# uses to crash the process under test deterministically. fm_fake_version_tool
# drops a stub for a tool whose installed version bootstrap gates, so a fixture
# cannot be reported as an unparseable build simply for answering `--version`
# with nothing.

fm_fakebin() {
  local dir=$1 fakebin="$1/fakebin"
  mkdir -p "$fakebin"
  printf '%s\n' "$fakebin"
}

fm_fake_exit0() {
  local fakebin=$1 tool
  shift
  for tool in "$@"; do
    cat > "$fakebin/$tool" <<'SH'
#!/usr/bin/env bash
exit 0
SH
    chmod +x "$fakebin/$tool"
  done
}

# fm_fake_crash_injector <fakebin>
# Drops an `fm-crash-inject <pid>` shim that a PATH fake calls to simulate a
# hard crash of the process under test. It SIGKILLs <pid> and then returns only
# once that process is observably gone, so the fake never resumes work while its
# victim could still be running. Sleeping a fixed interval instead makes the
# injection a wall-clock bet that a loaded host loses: the fake wakes up and
# completes the very operation the case needs left unfinished. Exits non-zero
# with a diagnostic if the target outlives the signal, so a broken injection
# fails loudly rather than silently changing what the case measures.
fm_fake_crash_injector() {
  local fakebin=$1
  cat > "$fakebin/fm-crash-inject" <<'SH'
#!/usr/bin/env bash
set -u
target=${1:?fm-crash-inject: <pid> required}
case "$target" in
  ''|*[!0-9]*)
    echo "fm-crash-inject: '$target' is not a pid" >&2
    exit 1
    ;;
esac
kill -KILL "$target" 2>/dev/null || true
waited=0
while [ "$waited" -lt 600 ]; do
  case "$(ps -o state= -p "$target" 2>/dev/null | tr -d '[:space:]')" in
    ''|Z*) exit 0 ;;
  esac
  waited=$((waited + 1))
  sleep 0.05
done
echo "fm-crash-inject: pid $target still running 30s after SIGKILL" >&2
exit 1
SH
  chmod +x "$fakebin/fm-crash-inject"
}

# fm_fake_blind_ancestry <fakebin>
# Blind the parent-chain walks: a query of the FIELD-FIRST per-pid form those walks
# use - `ps -o comm=|args=|ppid= -p <pid>`, the shape in bin/fm-harness.sh,
# bin/fm-session-lock-lib.sh, bin/fm-sessionstart-nudge.sh and bin/fm-backend.sh's
# cmux ancestor detection - reports a bash ancestor terminating at pid 1, so ancestry
# proves nothing and the marker a case sets is the only evidence left. A case that pins
# its harness with a marker (CLAUDECODE=1 and friends) needs this, because a structural
# ancestor of a DIFFERENT harness outranks a marker - without it, the harness the SUITE
# was launched from decides the verdict.
# Every other ps query reaches the real ps untouched, and the pid-first form is
# deliberately among them: bin/fm-tmux-lib.sh and bin/backends/tmux.sh read pane and
# cursor identity with `ps -p <pid> -o args=`, so intercepting that shape too would make
# a pane assertion under a PATH-wide blind read `bash` and reject every cursor pane.
fm_fake_blind_ancestry() {
  local fakebin=$1 real_ps
  real_ps=$(command -v ps) || return 1
  cat > "$fakebin/ps" <<SH
#!/usr/bin/env bash
case "\$*" in
  '-o comm= -p '*) printf '%s\n' bash ;;
  '-o args= -p '*) printf '%s\n' bash ;;
  '-o ppid= -p '*) printf '%s\n' 1 ;;
  *) exec "$real_ps" "\$@" ;;
esac
SH
  chmod +x "$fakebin/ps"
}

# fm_fake_version_tool <fakebin> <tool> <override-env-var> <default-version>
# The stub answers `--version` with <override-env-var> when that variable is set
# and non-empty, and with <default-version> otherwise; every other invocation
# exits 0. A case that needs to drive a version floor exports the variable.
fm_fake_version_tool() {
  local fakebin=$1 tool=$2 override=$3 default=$4
  cat > "$fakebin/$tool" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then
  printf '%s\n' "\${$override:-$default}"
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/$tool"
}

# fm_fake_claude_outside_read_gate <fakebin>
# Drops a claude stub that models the 2.1.257 outside-read gate instead of
# answering like a generic exit-0 tool: it resolves its own cwd and every
# --add-dir argument to real paths, then fails with "would prompt" unless each
# required Firstmate channel path lies within one of them - the launch record
# its own doorbell argument names, plus every path listed one per line in the
# file FM_FAKE_CLAUDE_REQUIREMENTS names (absent file or unset var: doorbell
# record only). Paths need not exist; a nonexistent leaf resolves through its
# parent so a lazily created channel dir is still checked. Evaluating the
# captured launch command under this binary exercises the real spawn output
# the way Claude Code's working-directory check would consume it.
fm_fake_claude_outside_read_gate() {
  local fakebin=$1
  cat > "$fakebin/claude" <<'SH'
#!/usr/bin/env bash
set -u
cwd=$(pwd -P) || exit 3
allowed=$cwd
argv=("$@")
last=${argv[$((${#argv[@]} - 1))]:-}
for ((i = 0; i < ${#argv[@]}; i++)); do
  if [ "${argv[$i]}" = --add-dir ]; then
    d=${argv[$((i + 1))]:-}
    [ -n "$d" ] || { echo "fake-claude: --add-dir with no value" >&2; exit 3; }
    r=$(cd "$d" 2>/dev/null && pwd -P) || r=$d
    allowed="$allowed
$r"
    i=$((i + 1))
  fi
done
resolve_target() {  # <path> -> real path even when the leaf does not exist yet
  local p=$1
  if [ -d "$p" ]; then
    (cd "$p" && pwd -P)
  elif pdir=$(cd "$(dirname "$p")" 2>/dev/null && pwd -P); then
    printf '%s/%s\n' "$pdir" "$(basename "$p")"
  else
    return 1
  fi
}
covered() {  # <path>
  local want dir
  want=$(resolve_target "$1") || return 1
  while IFS= read -r dir; do
    case "$want/" in "$dir/"*) return 0 ;; esac
  done <<EOF2
$allowed
EOF2
  return 1
}
failures=
record=$(printf '%s' "$last" | sed -n "s/.*: Firstmate operational input waiting: read '\([^']*\)'.*/\1/p")
while IFS= read -r need; do
  [ -n "$need" ] || continue
  covered "$need" || failures="$failures$need
"
done <<EOF3
$record
$(cat "${FM_FAKE_CLAUDE_REQUIREMENTS:-/dev/null}" 2>/dev/null)
EOF3
if [ -n "$failures" ]; then
  printf 'fake-claude: would prompt outside working directories on:\n%s' "$failures" >&2
  exit 42
fi
exit 0
SH
  chmod +x "$fakebin/claude"
}

# fm_eval_launch <launch-command> <pane-path> <fakebin> [VAR=val ...]
# Runs a captured launch command the way the destination pane would: from the
# pane's cwd with the fakebin on PATH and any extra environment assignments.
# The command is text the suite already received from the spawn, so bash -c
# reproduces the pane's shell read of it.
fm_eval_launch() {
  local launch=$1 pane=$2 fakebin=$3
  shift 3
  (cd "$pane" && env "$@" PATH="$fakebin:${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}" bash -c "$launch")
}

# --- agent-named process stand-ins ------------------------------------------
#
# fm_agent_standin <dir> echoes the path of a long-running native executable
# that a liveness case symlinks under a harness name (`ln -s "$standin"
# "$bin/pi"`), so the kernel records the harness name as the process identity
# while a real process runs. Symlink it, never copy it: a copied platform binary
# fails code-signing validation and is killed on macOS arm64.
#
# The target must not dispatch on its own invoked name. A multicall coreutils
# (uutils, the Ubuntu 26.04 default, or busybox) resolves the applet from that
# name: a host `sleep` invoked through a symlink named `pi` refuses or runs the
# wrong applet and exits at once, so the agent-named process never exists. The
# helper compiles a dedicated spinner when a C compiler exists, falls back to the
# host `sleep` only when it demonstrably survives a foreign name, and otherwise
# returns nonzero so the caller can skip with a reason rather than fail.
# fm_agent_standin_alive <path> is that survival check: it starts <path> and
# succeeds only if it is still running a moment later.
fm_agent_standin_alive() {  # <path>
  local pid
  "$1" 60 >/dev/null 2>&1 &
  pid=$!
  sleep 0.2
  kill -0 "$pid" 2>/dev/null || { wait "$pid" 2>/dev/null; return 1; }
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

fm_agent_standin() {  # <dir> -> echoes the stand-in path; nonzero when none survives a foreign name
  local dir=$1 cc_bin sleep_bin
  mkdir -p "$dir" || return 1
  cc_bin=$(command -v cc 2>/dev/null || command -v gcc 2>/dev/null || true)
  if [ -n "$cc_bin" ] &&
    printf '%s\n' '#include <unistd.h>' 'int main(void){int i;for(i=0;i<600;i++)sleep(1);return 0;}' > "$dir/standin.c" &&
    "$cc_bin" -o "$dir/standin" "$dir/standin.c" 2>/dev/null &&
    fm_agent_standin_alive "$dir/standin"; then
    printf '%s\n' "$dir/standin"
    return 0
  fi
  rm -f "$dir/standin"
  sleep_bin=$(command -v sleep) || return 1
  ln -s "$sleep_bin" "$dir/standin" 2>/dev/null || return 1
  if ! fm_agent_standin_alive "$dir/standin"; then
    rm -f "$dir/standin"
    return 1
  fi
  printf '%s\n' "$dir/standin"
}

# --- portable file timestamps -----------------------------------------------

# fm_touch_epoch <epoch> <path> [path...]: set each path's modification time to
# an absolute epoch second on every supported host.
#
# There is no portable touch(1) flag that takes an epoch: `touch -d @<epoch>` is
# a GNU extension and BSD touch rejects it outright ("out of range or illegal
# time specification"), leaving the file at its current mtime. A test that wants
# a beacon aged 700 seconds then silently measures a brand-new one.
# `touch -t [[CC]YY]MMDDhhmm[.SS]` is POSIX and both accept it, so the only
# host-specific step left is turning the epoch into that stamp, and date(1)
# spells that two incompatible ways. Probe them in this order: GNU date rejects
# `-r <seconds>` (its -r takes a file), while BSD date rejects `-d` as an
# illegal option, so whichever runs is the one that understood the request.
# TZ is pinned to UTC for date and touch so repeated DST hours stay unambiguous.
fm_touch_epoch() {
  local epoch=$1 stamp
  shift
  stamp=$(TZ=UTC0 date -d "@$epoch" +%Y%m%d%H%M.%S 2>/dev/null) \
    || stamp=$(TZ=UTC0 date -r "$epoch" +%Y%m%d%H%M.%S 2>/dev/null) \
    || fail "fm_touch_epoch: date(1) accepted neither -d @<epoch> nor -r <epoch>"
  TZ=UTC0 touch -t "$stamp" "$@" \
    || fail "fm_touch_epoch: touch -t $stamp failed for $*"
}

# --- deterministic git identity and fixtures --------------------------------

# fm_git_identity [name] [email]: export a fixed author/committer identity so
# fixture commits never depend on the host git config.
fm_git_identity() {
  export GIT_AUTHOR_NAME=${1:-fmtest} GIT_AUTHOR_EMAIL=${2:-fmtest@example.invalid}
  export GIT_COMMITTER_NAME=$GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL
}

# fm_git_init_commit <dir>: create a git repo at <dir> with a README and one
# commit. Uses an inline identity so it works whether or not fm_git_identity was
# called. The initial branch is pinned rather than inherited from
# init.defaultBranch, so a fixture that names main resolves the same on a
# developer machine and on a runner that still defaults to master.
fm_git_init_commit() {
  local dir=$1
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  printf '# %s\n' "$(basename "$dir")" > "$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm initial
}

# fm_git_add_origin <repo> <bare>: clone <repo> bare into <bare> and register it
# as <repo>'s origin via a file:// URL (so later clones resolve an absolute path).
fm_git_add_origin() {
  local repo=$1 remote=$2 remote_abs
  git clone --quiet --bare "$repo" "$remote"
  remote_abs=$(cd "$remote" && pwd)
  git -C "$repo" remote add origin "file://$remote_abs"
}

# fm_git_worktree <repo> <worktree> <branch>: initialize <repo> with one commit
# and a local bare origin, then add a worktree on a fresh branch.
fm_git_worktree() {
  local repo=$1 worktree=$2 branch=$3
  fm_git_init_commit "$repo"
  fm_git_add_origin "$repo" "$repo.origin.git"
  git -C "$repo" worktree add --quiet -b "$branch" "$worktree"
}

# --- state/<id>.meta writers ------------------------------------------------

# fm_write_meta <file> <key=val> ...: write the given key=val lines to a meta
# file (truncating any prior content).
fm_write_meta() {
  local file=$1 kv
  shift
  : > "$file"
  for kv in "$@"; do
    printf '%s\n' "$kv" >> "$file"
  done
}

# fm_write_secondmate_meta <file> <home> [window] [projects] [harness]: write the
# standard kind=secondmate meta block used across the secondmate suites. Window
# defaults to firstmate:fm-<id>, projects defaults to alpha, and harness defaults
# to echo to match the common case.
fm_write_secondmate_meta() {
  local file=$1 home=$2 id window projects=${4:-alpha} harness=${5:-echo}
  id=$(basename "$file" .meta)
  window=${3:-firstmate:fm-$id}
  fm_write_meta "$file" \
    "window=$window" \
    "endpoint_task_id=$id" \
    "worktree=$home" \
    "project=$home" \
    "harness=$harness" \
    "kind=secondmate" \
    "mode=secondmate" \
    "yolo=off" \
    "home=$home" \
    "projects=$projects"
}

# fm_session_start_with_digest <command...>: run a session start and print its
# stdout summary followed by the full digest file its "Full digest:" line names,
# keeping the command's exit status, so a test can assert on both.
fm_session_start_with_digest() {
  local out rc path
  out=$("$@")
  rc=$?
  printf '%s\n' "$out"
  path=$(printf '%s\n' "$out" | sed -En 's/^Full digest: (.*) \((each line below names|section pointers:).*/\1/p' | head -n 1)
  [ -z "$path" ] || [ ! -f "$path" ] || cat "$path"
  return "$rc"
}

# --- common assertions ------------------------------------------------------

# assert_equals <expected> <actual> <msg>
assert_equals() {
  [ "$1" = "$2" ] || fail "$3 (expected '$1', got '$2')"
}

# assert_not_equals <unexpected> <actual> <msg>
assert_not_equals() {
  [ "$1" != "$2" ] || fail "$3 (unexpectedly got '$1')"
}

# assert_contains <haystack> <needle> <msg>
assert_contains() {
  case "$1" in
    *"$2"*) : ;;
    *) fail "$3 (missing: '$2')"$'\n'"--- output ---"$'\n'"$1" ;;
  esac
}

# assert_not_contains <haystack> <needle> <msg>
assert_not_contains() {
  case "$1" in
    *"$2"*) fail "$3 (unexpected: '$2')"$'\n'"--- output ---"$'\n'"$1" ;;
    *) : ;;
  esac
}

# expect_code <expected> <actual> <label>
expect_code() {
  local expected=$1 actual=$2 label=$3
  [ "$actual" = "$expected" ] || fail "$label: expected exit $expected, got $actual"
}

# assert_grep <pattern> <file> <msg>: fixed-string grep must match in <file>.
# `--` guards patterns that begin with '-' (e.g. backlog/registry lines).
assert_grep() {
  grep -F -- "$1" "$2" >/dev/null || fail "$3"
}

# assert_no_grep <pattern> <file> <msg>: fixed-string grep must NOT match.
assert_no_grep() {
  ! grep -F -- "$1" "$2" >/dev/null || fail "$3"
}

# assert_absent <path> <msg>: path must not exist.
assert_absent() {
  [ ! -e "$1" ] || fail "$2"
}

# assert_present <path> <msg>: path must exist.
assert_present() {
  [ -e "$1" ] || fail "$2"
}

# fm_test_base_path_sans <base_path> <tool...>: returns the path to a single
# curated directory that resolves every tool <base_path> would have resolved,
# except the named ones. Some hosts have real system binaries (node, orca,
# ...) sitting in BASE_PATH; a fixture that simulates a tool as missing by
# omitting it from fakebin still falls through to that host binary via
# BASE_PATH, silently defeating the simulation. Dropping whole directories
# out of BASE_PATH is not a safe fix: on a usr-merged host /bin, /sbin, and
# /usr/sbin are symlinks that collapse to the same directory as /usr/bin, so
# dropping any one of them because it resolves the excluded tool drops every
# other tool a test still needs (git, awk, sed, ...) too. Building a curated
# directory instead hides only the named tool(s). Use only at the specific
# assertions that simulate a tool as absent - every other case keeps using
# bare BASE_PATH.
fm_test_base_path_sans() {
  local base_path=$1 dir src entry name tool skip
  shift
  local tools=("$@")
  dir=$(fm_test_tmproot fm-base-path-sans) || return 1
  local dirs
  IFS=: read -ra dirs <<< "$base_path"
  for src in "${dirs[@]}"; do
    [ -d "$src" ] || continue
    for entry in "$src"/*; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      name=${entry##*/}
      [ -e "$dir/$name" ] && continue
      skip=0
      for tool in "${tools[@]}"; do
        if [ "$name" = "$tool" ]; then
          skip=1
          break
        fi
      done
      [ "$skip" -eq 1 ] && continue
      ln -s "$entry" "$dir/$name" 2>/dev/null || true
    done
  done
  printf '%s\n' "$dir"
}

# fm_test_bind_alias_python <real> <alias> <script> [args...]: run a Python
# script with <alias> standing for <real> as a bind mount would
# (tests/bind-alias-fixture.py owns the shape).
fm_test_bind_alias_python() {
  python3 "$(dirname "${BASH_SOURCE[0]}")/bind-alias-fixture.py" "$@"
}

# fm_make_py_claude_standin <path>: create an executable Python-backed `claude`
# stand-in whose kernel argv and environment stay readable on both Linux and
# macOS 27 (where Apple platform binaries such as /bin/bash hide KERN_PROCARGS2
# env). Supports optional flags (such as -p) before either `--sleep <ready>` or
# `-c <bash-cmd>`.
fm_make_py_claude_standin() {
  local target=$1 pybin
  pybin=$(command -v python3) || fail "python3 is required for fm_make_py_claude_standin"
  mkdir -p "$(dirname "$target")"
  {
    printf '#!%s\n' "$pybin"
    cat <<'PY'
import os, subprocess, sys, time
args = sys.argv[1:]
while args and args[0] not in ('-c', '--sleep'):
    args.pop(0)
if len(args) >= 2 and args[0] == '--sleep':
    with open(args[1], 'w') as fh:
        fh.write(str(os.getpid()) + '\n')
    while True:
        time.sleep(1)
if len(args) >= 2 and args[0] == '-c':
    env = dict(os.environ, CLAUDE_PID=str(os.getpid()))
    sys.exit(subprocess.call(['/bin/bash', '-c', args[1]], env=env))
sys.exit(2)
PY
  } > "$target"
  chmod +x "$target"
}

# fm_in_py_claude_session <py_claude> <home> <session-id> <cmd> [-u VAR ... | VAR=VAL ...]
fm_in_py_claude_session() {
  local py_claude=$1 home=$2 sid=$3 cmd=$4
  shift 4
  local -a unsets=() assigns=()
  while [ "$#" -gt 0 ]; do
    if [ "$1" = -u ] && [ "$#" -ge 2 ]; then
      unsets+=(-u "$2")
      shift 2
    else
      assigns+=("$1")
      shift
    fi
  done
  env -u FM_LOCK_HOLDER -u FM_LOCK_RECEIPT -u FM_TASK_ID \
    -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID -u FM_STATE_OVERRIDE \
    "${unsets[@]+"${unsets[@]}"}" \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    CLAUDE_CODE_SESSION_ID="$sid" \
    "${assigns[@]+"${assigns[@]}"}" \
    "$py_claude" -c "$cmd"
  printf 'rc=%s\n' "$?"
}

# fm_start_live_py_claude <py_claude> <home> <ready-file> [claude-args...] -- [env VAR=VAL ...]
fm_start_live_py_claude() {
  local py_claude=$1 home=$2 ready=$3 pid i=0
  shift 3
  local -a cargs=() eargs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
    cargs+=("$1")
    shift
  done
  [ "${1:-}" = -- ] && shift
  eargs=("$@")
  rm -f "$ready"
  env -u FM_LOCK_HOLDER -u FM_LOCK_RECEIPT -u FM_TASK_ID \
    -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID -u FM_STATE_OVERRIDE \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    "${eargs[@]+"${eargs[@]}"}" \
    "$py_claude" "${cargs[@]+"${cargs[@]}"}" --sleep "$ready" >/dev/null 2>&1 &
  pid=$!
  while [ ! -f "$ready" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -f "$ready" ] || fail "live stand-in claude failed to start ($ready)"
  printf '%s\n' "$pid"
}

# fm_stop_fixture_pid <pid>: terminate and reap a background fixture process.
fm_stop_fixture_pid() {
  kill "$1" 2>/dev/null || true
  wait "$1" 2>/dev/null || true
}

# fm_stop_process_group <pgid>: terminate and verify an owned process group
# independently of whether its leader already exited. Reaps the leader if it is
# a zombie child of this shell, escalates to SIGKILL whenever any member of
# -<pgid> or <pgid> survives SIGTERM, and returns 1 with an error on stderr if
# any member still remains alive afterward.
fm_stop_process_group() {
  local pgid=$1 i=0 st
  [ -n "$pgid" ] || return 0
  _fm_spg_reap_if_zombie() {
    if ! kill -0 "$1" 2>/dev/null; then
      wait "$1" 2>/dev/null || true
      return 0
    fi
    st=$(LC_ALL=C ps -o stat= -p "$1" 2>/dev/null | tr -d ' \t') || return 1
    case "$st" in
      ''|Z*) wait "$1" 2>/dev/null || true; return 0 ;;
    esac
    return 1
  }
  _fm_spg_alive() {
    kill -0 -- "-$1" 2>/dev/null || kill -0 "$1" 2>/dev/null
  }
  kill -TERM -- "-$pgid" 2>/dev/null || true
  kill -TERM "$pgid" 2>/dev/null || true
  while [ "$i" -lt 10 ]; do
    _fm_spg_reap_if_zombie "$pgid" || true
    _fm_spg_alive "$pgid" || break
    sleep 0.1
    i=$((i + 1))
  done
  if _fm_spg_alive "$pgid"; then
    kill -KILL -- "-$pgid" 2>/dev/null || true
    kill -KILL "$pgid" 2>/dev/null || true
    i=0
    while [ "$i" -lt 20 ]; do
      _fm_spg_reap_if_zombie "$pgid" || true
      _fm_spg_alive "$pgid" || break
      sleep 0.1
      i=$((i + 1))
    done
  fi
  _fm_spg_reap_if_zombie "$pgid" || true
  if _fm_spg_alive "$pgid"; then
    printf 'error: cleanup failed to terminate process group %s\n' "$pgid" >&2
    return 1
  fi
  return 0
}

# Print the shell body for a TERM-ignoring stalling fake-ssh branch that records
# its own PID and sleeping child PID so callers can assert process-group cleanup.
fm_test_stalling_ssh_body() {  # <pid-file> <child-pid-file> <stall-secs> [partial-stdout]
  local pid_file=$1 child_pid_file=$2 stall_secs=$3 partial=${4:-}
  cat <<SH
trap '' TERM
printf '%s\n' "\$\$" > "$pid_file"
${partial:+printf '%s\n' "$partial"}
sleep "$stall_secs" &
printf '%s\n' "\$!" > "$child_pid_file"
wait
SH
}

# Assert that a recorded PID has exited (allowing a short kernel-reap window)
# and force-kill it before failing if it survived.
fm_test_assert_pid_gone() {  # <pid> <label>
  local pid=$1 label=$2 i=0
  [ -n "$pid" ] || fail "$label: expected recorded pid"
  while [ "$i" -lt 10 ] && kill -0 "$pid" 2>/dev/null; do
    sleep 0.05
    i=$((i + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null || true
    fail "$label: stray process pid=$pid still alive after timeout"
  fi
}

# Create a direct-shebang Python stand-in harness at <target-path>.
# Writes its PID to FM_STANDIN_READY and sleeps until signalled. On Linux,
# optional FM_STANDIN_COMM, FM_STANDIN_ARGV_REWRITE (pipe-delimited NUL argv),
# and FM_STANDIN_DUMP0=1 reproduce vendor comm/argv/PR_SET_DUMPABLE=0 shapes.
fm_make_standin_harness() {  # <target-path>
  local target=$1 pybin
  pybin=$(command -v python3) || fail "python3 is required for fm_make_standin_harness"
  mkdir -p "$(dirname "$target")"
  {
    printf '#!%s\n' "$pybin"
    cat <<'PY'
import ctypes, os, sys, time
if sys.platform == 'linux':
    rewrite = os.environ.get('FM_STANDIN_ARGV_REWRITE', '')
    if rewrite:
        payload = rewrite.replace('|', '\0').encode('utf-8') + b'\0'
        raw = open('/proc/self/stat', 'rb').read()
        fields = raw[raw.rfind(b')') + 1:].split()
        arg_start, arg_end = int(fields[45]), int(fields[46])
        span = arg_end - arg_start
        assert len(payload) <= span, f'argv rewrite {len(payload)} > {span}'
        with open('/proc/self/mem', 'r+b', buffering=0) as mem:
            mem.seek(arg_start)
            mem.write(payload + b'\0' * (span - len(payload)))
    comm = os.environ.get('FM_STANDIN_COMM', '')
    if comm:
        assert ctypes.CDLL(None).prctl(15, comm.encode('utf-8')[:15] + b'\0', 0, 0, 0) == 0
    if os.environ.get('FM_STANDIN_DUMP0') == '1':
        assert ctypes.CDLL(None).prctl(4, 0, 0, 0, 0) == 0
ready = os.environ['FM_STANDIN_READY']
with open(ready, 'w') as fh:
    fh.write(str(os.getpid()) + '\n')
while True:
    time.sleep(1)
PY
  } > "$target"
  chmod +x "$target"
}

# Launch <bin> [args...] as a genuinely orphaned (double-forked, reparented
# outside caller ancestry) session leader carrying FM_HOME and FM_LOCK_HOLDER
# (with no FM_TASK_ID), from <cwd>. Prints the orphan's PID.
# Options before <home>:
#   --pid-file     launcher writes spawned PID directly (for real vendor binaries
#                  that do not read FM_STANDIN_READY; default waits for the child
#                  to write FM_STANDIN_READY)
#   --hold-stdin   keep a self-held open pipe on child stdin so non-interactive
#                  CLI modes block waiting for input without hitting EOF or APIs
fm_start_orphaned_process() {  # [--pid-file] [--hold-stdin] <home> <cwd> <ready> <holder> <bin> [args...]
  local write_pid=0 hold_stdin=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --pid-file) write_pid=1; shift ;;
      --hold-stdin) hold_stdin=1; shift ;;
      *) break ;;
    esac
  done
  local home=$1 cwd=$2 ready=$3 holder=$4 bin=$5 pid i=0
  shift 5
  rm -f "$ready"
  mkdir -p "$cwd"
  env -u FM_LOCK_RECEIPT -u FM_TASK_ID -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID \
    -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_LOCK_HOLDER="$holder" \
    FM_STANDIN_READY="$ready" \
    python3 - "$cwd" "$ready" "$write_pid" "$hold_stdin" "$bin" "$@" <<'PY'
import os, subprocess, sys
cwd, ready, write_pid, hold_stdin, exe = sys.argv[1], sys.argv[2], sys.argv[3] == '1', sys.argv[4] == '1', sys.argv[5]
extra = sys.argv[6:]
pid = os.fork()
if pid == 0:
    os.setsid()
    stdin_arg = subprocess.DEVNULL
    pass_fds = ()
    r_fd = w_fd = None
    if hold_stdin:
        r_fd, w_fd = os.pipe()
        os.set_inheritable(w_fd, True)
        stdin_arg = r_fd
        pass_fds = (w_fd,)
    proc = subprocess.Popen(
        [exe, *extra],
        cwd=cwd,
        stdin=stdin_arg,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        pass_fds=pass_fds,
        start_new_session=True,
    )
    if r_fd is not None:
        os.close(r_fd)
    if w_fd is not None:
        os.close(w_fd)
    if write_pid:
        with open(ready, 'w') as fh:
            fh.write(str(proc.pid) + '\n')
    os._exit(0)
os.waitpid(pid, 0)
PY
  while [ "$i" -lt 100 ] && [ ! -s "$ready" ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -s "$ready" ] || fail "orphaned process failed to start ($bin)"
  pid=$(tr -d ' \n' < "$ready")
  printf '%s\n' "$pid"
}
