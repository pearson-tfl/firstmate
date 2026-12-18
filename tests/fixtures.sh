#!/usr/bin/env bash
# tests/fixtures.sh - shared fake-toolchain and spawn-world builders.
#
# Source this from a test file:
#   # shellcheck source=tests/fixtures.sh
#   . "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
#
# Generic reporters, temp roots, git fixtures, and fail/pass/fm_test_cleanup
# come from tests/lib.sh, pulled in below. This file owns the shared fake
# no-mistakes, gh, gh-axi, tmux, ssh, and spawn-world helpers. Wake-queue mocks
# stay in wake-helpers.sh; secondmate-lifecycle mocks stay in
# secondmate-helpers.sh.
#
# FM_TEST_NO_MISTAKES_VERSION is the single default version for the shared fake
# no-mistakes banner. Override a single case with FM_FAKE_NO_MISTAKES_VERSION
# rather than editing a stub body.

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if [ -n "${FM_TEST_FIXTURES_SOURCED:-}" ]; then
  return 0
fi
FM_TEST_FIXTURES_SOURCED=1

# Production floor lives in bin/fm-bootstrap.sh (NO_MISTAKES_MIN). Keep this
# equal to that floor so a bump is one constant here plus that production pin.
export FM_TEST_NO_MISTAKES_VERSION=1.46.0
export FM_TEST_NO_MISTAKES_FAKE_VERSION="no-mistakes version v${FM_TEST_NO_MISTAKES_VERSION} (fake)"
export FM_TEST_NO_MISTAKES_FAKE_VERSION_TS="${FM_TEST_NO_MISTAKES_FAKE_VERSION} 2026-06-27T00:02:18Z"
export FM_TEST_GH_AXI_VERSION=0.1.29

# --- fake no-mistakes -------------------------------------------------------

# fm_test_fake_no_mistakes <fakebin>
# Drops a no-mistakes stub that answers --version with
# FM_TEST_NO_MISTAKES_FAKE_VERSION (or FM_FAKE_NO_MISTAKES_VERSION when set)
# and exits 0 for every other invocation.
fm_test_fake_no_mistakes() {
  local fakebin=$1
  cat > "$fakebin/no-mistakes" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then
  printf '%s\\n' "\${FM_FAKE_NO_MISTAKES_VERSION:-$FM_TEST_NO_MISTAKES_FAKE_VERSION}"
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/no-mistakes"
}

# fm_test_fake_no_mistakes_init_doctor <fakebin>
# Secondmate-lifecycle stub: init/doctor touch marker files; other verbs exit 2.
# Does not answer --version (those suites never probe the floor).
fm_test_fake_no_mistakes_init_doctor() {
  local fakebin=$1
  cat > "$fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
set -eu
case "${1:-}" in
  init) touch .no-mistakes-init ;;
  doctor) touch .no-mistakes-doctor ;;
  *) exit 2 ;;
esac
SH
  chmod +x "$fakebin/no-mistakes"
}

# --- fake gh / gh-axi -------------------------------------------------------

# fm_test_fake_gh <fakebin>
# Authenticates (`gh auth status` exits 0) and otherwise exits 0.
fm_test_fake_gh() {
  local fakebin=$1
  cat > "$fakebin/gh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = auth ] && [ "${2:-}" = status ]; then
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/gh"
}

# fm_test_fake_gh_axi <fakebin>
# Answers --version with FM_FAKE_GH_AXI_VERSION or FM_TEST_GH_AXI_VERSION.
fm_test_fake_gh_axi() {
  local fakebin=$1
  fm_fake_version_tool "$fakebin" gh-axi FM_FAKE_GH_AXI_VERSION "$FM_TEST_GH_AXI_VERSION"
}

# --- fake tmux / ssh / sleep ------------------------------------------------

# fm_test_fake_tmux_spawn <fakebin>
# Spawn-world tmux: pane_current_path from FM_FAKE_PANE_PATH, session named
# firstmate, window ops succeed, send-keys succeed. When FM_FAKE_LAUNCH_LOG is
# set, each send-keys -l payload is appended one per line. When FM_FAKE_PANE_LOG
# is set, each send-keys TEXT-LINE payload (the pre-launch pane exports, which
# carry no -l) is appended there instead, one per line in send order. Optional
# FM_FAKE_DUPLICATE_WINDOW is printed from list-windows. A staged OpenCode 2
# launch simulates its busy-state plugin per FM_FAKE_OPENCODE_TURN (see below),
# and FM_FAKE_ENTER_LOG records each bare Enter key.
#
# The pane path defaults to empty when FM_FAKE_PANE_PATH is unset. Window
# cleanup and option operations are no-ops. Launch logging is env-gated, so
# suites that do not set FM_FAKE_LAUNCH_LOG keep a silent send-keys.
fm_test_fake_tmux_spawn() {
  local fakebin=$1
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
set -u
# Simulate the OpenCode 2 worker's busy-state plugin reporting its turn start,
# using the exact apply command fm-spawn generated into the worktree plugin.
fake_opencode_plugin() {
  printf '%s\n' "${FM_FAKE_PANE_PATH:-}/.opencode/plugins/fm-busy-state.js"
}
fake_opencode_turn_starts() {
  local plugin bin state id gen
  plugin=$(fake_opencode_plugin)
  [ -f "$plugin" ] || return 0
  bin=$(sed -n 's/.*execFile("\([^"]*fm-busy-event\.sh\)".*/\1/p' "$plugin" | head -1)
  state=$(sed -n 's/.*"apply", "\([^"]*\)", "\([^"]*\)", state,.*/\1/p' "$plugin" | head -1)
  id=$(sed -n 's/.*"apply", "\([^"]*\)", "\([^"]*\)", state,.*/\2/p' "$plugin" | head -1)
  gen=$(sed -n 's/.*"--gen", "\([^"]*\)".*/\1/p' "$plugin" | head -1)
  [ -n "$bin" ] && [ -n "$gen" ] || return 0
  "$bin" apply "$state" "$id" busy --gen "$gen" --source opencode-plugin \
    --event session-execution-started >/dev/null 2>&1 || true
}
# FM_FAKE_OPENCODE_TURN picks what a launched OpenCode 2 worker does with its
# brief: auto (default) starts the turn on launch, enter waits for one Enter,
# never leaves it unsent. The pending-Enter marker sits beside the plugin.
# Each composer cursor read is counted beside the plugin; the composer reads
# unknown (no numeric cursor row) unless FM_FAKE_OPENCODE_COMPOSER_UNKNOWN_READS
# is set, in which case the reads past that count render a drawn composer that
# holds the brief while the pending-Enter marker exists.
fake_opencode_launched() {
  case "${FM_FAKE_OPENCODE_TURN:-auto}" in
    auto) fake_opencode_turn_starts ;;
    enter)
      : > "$(fake_opencode_plugin).fake-pending"
      : > "$(fake_opencode_plugin).fake-launching"
      ;;
  esac
}
case "$*" in
  *"#{pane_current_path}"*) printf '%s\n' "${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
  *"#{pane_id}"*) printf '%%901\n'; exit 0 ;;
esac
fake_opencode_composer_drawn() {
  local reads
  reads=$(cat "$(fake_opencode_plugin).fake-composer-reads" 2>/dev/null) || reads=0
  [ -n "${FM_FAKE_OPENCODE_COMPOSER_UNKNOWN_READS:-}" ] \
    && [ "$reads" -gt "$FM_FAKE_OPENCODE_COMPOSER_UNKNOWN_READS" ]
}
window_file="$(dirname "$0")/.spawn-window"
case "${1:-}" in
  display-message)
    case "$*" in
      *"#{cursor_y}"*)
        if [ -f "$(fake_opencode_plugin)" ]; then
          reads=$(cat "$(fake_opencode_plugin).fake-composer-reads" 2>/dev/null) || reads=0
          printf '%s\n' "$((reads + 1))" > "$(fake_opencode_plugin).fake-composer-reads"
          if fake_opencode_composer_drawn; then printf '1\n'; exit 0; fi
        fi
        ;;
    esac
    printf 'firstmate\n'
    exit 0
    ;;
  capture-pane)
    if ! fake_opencode_composer_drawn; then
      :
    elif [ -f "$(fake_opencode_plugin).fake-pending" ]; then
      printf '╭──────────────╮\n│ prefilled    │\n╰──────────────╯\n'
    else
      printf '╭────╮\n│    │\n╰────╯\n'
    fi
    exit 0
    ;;
  list-windows)
    if [ -n "${FM_FAKE_DUPLICATE_WINDOW:-}" ]; then
      printf '%s\n' "$FM_FAKE_DUPLICATE_WINDOW"
    fi
    [ ! -s "$window_file" ] || cat "$window_file"
    exit 0
    ;;
  new-window)
    name=
    previous=
    for arg in "$@"; do
      [ "$previous" = -n ] && name=$arg
      previous=$arg
    done
    printf '%s\n' "$name" > "$window_file"
    exit 0
    ;;
  kill-window)
    : > "$window_file"
    exit 0
    ;;
  has-session|new-session|set-window-option) exit 0 ;;
  send-keys)
    prev=
    for a in "$@"; do
      if [ "$prev" = "-l" ]; then
        case "$a" in
          ". '"*"'")
            staged=${a#". '"}
            staged=${staged%"'"}
            if [ -f "$staged" ] && grep -q -- 'opencode.* --standalone --prompt' "$staged"; then
              fake_opencode_launched
            fi
            ;;
        esac
      fi
      prev=$a
    done
    if [ "$#" -eq 4 ] && [ "$4" = Enter ]; then
      [ -z "${FM_FAKE_ENTER_LOG:-}" ] || printf 'enter\n' >> "$FM_FAKE_ENTER_LOG"
      # The first Enter runs the staged launch line; only a later one reaches
      # the OpenCode composer.
      if [ -f "$(fake_opencode_plugin).fake-launching" ]; then
        rm -f "$(fake_opencode_plugin).fake-launching"
      elif [ -f "$(fake_opencode_plugin).fake-pending" ]; then
        rm -f "$(fake_opencode_plugin).fake-pending"
        fake_opencode_turn_starts
      fi
    fi
    if [ -n "${FM_FAKE_LAUNCH_LOG:-}" ]; then
      prev=
      for a in "$@"; do
        if [ "$prev" = "-l" ]; then
          # A spawn types a short line sourcing its staged launch file; log
          # the staged command itself so suites assert what the pane runs.
          # Direct literals past the terminal line buffer are truncated, so a
          # long launch only survives when it arrived through that short source.
          case "$a" in
            ". '"*"'")
              staged=${a#". '"}
              staged=${staged%"'"}
              if [ -f "$staged" ]; then
                a=$(cat "$staged")
              elif [ "${#a}" -gt 1024 ]; then
                a=${a:0:1024}
              fi
              ;;
            *)
              if [ "${#a}" -gt 1024 ]; then
                a=${a:0:1024}
              fi
              ;;
          esac
          printf '%s\n' "$a" >> "$FM_FAKE_LAUNCH_LOG"
        fi
        prev=$a
      done
    fi
    # The pre-launch pane exports ride the text-line form
    # (`send-keys -t <target> <text> Enter`), which carries no -l flag, so a
    # suite that asserts on what the pane shell received opts in with its own
    # log. Skip the flags, the target, and the trailing key so only the payload
    # is recorded, one per line, in send order.
    if [ -n "${FM_FAKE_PANE_LOG:-}" ]; then
      shift
      skip_next=
      literal=
      for a in "$@"; do
        if [ -n "$skip_next" ]; then skip_next=; continue; fi
        case "$a" in
          -t) skip_next=1; continue ;;
          -l) literal=1; continue ;;
          Enter|C-m) continue ;;
          *) [ -n "$literal" ] || printf '%s\n' "$a" >> "$FM_FAKE_PANE_LOG" ;;
        esac
      done
    fi
    exit 0
    ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
}

# fm_test_fake_tmux_send <fakebin>
# Send-world tmux: logs send-keys -l payloads to FM_SEND_LOG, reports a numeric
# cursor_y, and renders an empty bordered composer so the submit path reads
# empty. Env knobs:
#   FM_FAKE_TMUX_SEND_FAIL=1  send-keys exits 1
#   FM_FAKE_TMUX_COMPOSER=pending  capture-pane shows leftover composer text
fm_test_fake_tmux_send() {
  local fakebin=$1
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-}" in
  send-keys)
    [ "${FM_FAKE_TMUX_SEND_FAIL:-0}" = 1 ] && exit 1
    shift
    literal=0
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) shift 2 ;;
        -l) literal=1; shift ;;
        *) break ;;
      esac
    done
    if [ "$literal" = 1 ]; then
      printf '%s' "${1:-}" >> "${FM_SEND_LOG:-/dev/null}"
    fi
    exit 0
    ;;
  display-message)
    for a in "$@"; do
      case "$a" in *cursor_y*) printf '1\n'; exit 0 ;; esac
    done
    printf 'fakepane\n'
    exit 0
    ;;
  capture-pane)
    if [ "${FM_FAKE_TMUX_COMPOSER:-}" = pending ]; then
      printf '╭──────────────╮\n│ leftover txt │\n╰──────────────╯\n'
    else
      printf '╭────╮\n│    │\n╰────╯\n'
    fi
    exit 0
    ;;
  list-windows) exit 0 ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
}

# fm_test_fake_ssh <fakebin> [name]
# Records argv to FM_SSH_LOG, consumes stdin, exits FM_FAKE_SSH_RC (default 0).
# Default name is fake-ssh so tests can point FM_SSH_BIN at it without
# shadowing a real ssh on PATH.
fm_test_fake_ssh() {
  local fakebin=$1 name=${2:-fake-ssh}
  cat > "$fakebin/$name" <<'SH'
#!/usr/bin/env bash
cat > /dev/null
printf '%s\n' "$*" >> "${FM_SSH_LOG:-/dev/null}"
exit "${FM_FAKE_SSH_RC:-0}"
SH
  chmod +x "$fakebin/$name"
}

# fm_test_fake_sleep_noop <fakebin>
fm_test_fake_sleep_noop() {
  local fakebin=$1
  cat > "$fakebin/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$fakebin/sleep"
}

# fm_test_fake_sleep_log <fakebin>
# Records each requested duration to FM_SLEEP_LOG instead of sleeping.
fm_test_fake_sleep_log() {
  local fakebin=$1
  cat > "$fakebin/sleep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${1:-}" >> "${FM_SLEEP_LOG:-/dev/null}"
exit 0
SH
  chmod +x "$fakebin/sleep"
}

# --- spawn-world ------------------------------------------------------------

# fm_test_spawn_home <home> [harness]
# Minimal firstmate home layout plus watcher-liveness beat. Optional harness
# pin is written to config/crew-harness.
fm_test_spawn_home() {
  local home=$1 harness=${2-}
  mkdir -p "$home/data" "$home/projects" "$home/state" "$home/config"
  touch "$home/state/.last-watcher-beat"
  if [ -n "$harness" ]; then
    printf '%s\n' "$harness" > "$home/config/crew-harness"
  fi
}

# fm_test_spawn_brief <home> <id> [captain-intent]
fm_test_spawn_brief() {
  local home=$1 id=$2 intent=${3:-brief for $2}
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<EOF
/implement

# Task
## Captain's intent
$intent

## Firstmate spec
Exercise the spawn behavior under test.
EOF
}

# fm_test_make_spawn_fakebin <dir> [extra-exit0-tool...]
# Creates <dir>/fakebin with the spawn tmux stub, a no-op treehouse, and any
# extra exit-0 tools. Echoes the fakebin path.
fm_test_make_spawn_fakebin() {
  local dir=$1 fakebin
  shift
  fakebin=$(fm_fakebin "$dir")
  fm_test_fake_tmux_spawn "$fakebin"
  fm_fake_exit0 "$fakebin" treehouse "$@"
  printf '%s\n' "$fakebin"
}

# Drop-in name used by the spawn suites. Extra args are additional exit-0 tools
# (gh, gh-axi, pi, ...).
make_spawn_fakebin() {
  fm_test_make_spawn_fakebin "$@"
}

# fm_test_run_spawn <home> <pane-path> <fakebin> [fm-spawn args...]
# Common spawn env. Extra variables in the caller (GROK_HOME, FM_FAKE_LAUNCH_LOG,
# CLAUDE_CONFIG_DIR, ...) are inherited. Does not add --mode/--yolo; ship tests
# that need a delivery contract pass those flags themselves.
fm_test_run_spawn() {
  local home=$1 pane=$2 fakebin=$3
  shift 3
  # A claude spawn pre-registers workspace trust in the launching user's own
  # store (bin/fm-claude-trust.sh), so every spawn here runs against a throwaway
  # HOME; without it the suite would write the developer's real ~/.claude.json.
  # CLAUDE_CONFIG_DIR must be pinned too, and pinned EMPTY: the script resolves
  # the store as ${CLAUDE_CONFIG_DIR:-${HOME:-}}, so a value inherited from the
  # developer's shell would beat the throwaway HOME and the sandbox would not
  # hold, while an empty value falls through to it. Empty rather than a path
  # because bin/fm-spawn.sh prefixes the launch only when the value is non-empty,
  # so every launch-shape assertion in the suite keeps reading the same command.
  # A test that needs the set case opts in through FM_TEST_CLAUDE_CONFIG_DIR.
  local spawn_home=$home/user-home
  mkdir -p "$spawn_home"
  FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$spawn_home" \
    CLAUDE_CONFIG_DIR="${FM_TEST_CLAUDE_CONFIG_DIR:-}" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$pane" TMUX="${TMUX:-fake,1,0}" \
    PATH="$fakebin:$PATH" \
    "$ROOT/bin/fm-spawn.sh" "$@" 2>&1
}

# --- cswap account-rules world ----------------------------------------------

# fm_test_cswap_fakes <fakebin> <case-dir>
# A fake cswap and claude for config/account-rules selection. `cswap list
# --json` answers from <case-dir>/cswap-list.json; `cswap run <num>`, like the
# real one, execs the `claude` on PATH with the environment unchanged when
# <num> is the active default login and CLAUDE_CONFIG_DIR is unset, otherwise
# under <case-dir>/sessions/<num> seeded with a stored login (none when
# <case-dir>/signed-out-<num> exists). The fake claude answers `auth status`
# from the root's stored login and records a launched worker's root in
# <case-dir>/claude-worker. `cswap switch` is recorded, never performed.
# Log and data paths are written into the fakes because the sign-in check and
# the account probe run them with a cleared environment.
fm_test_cswap_fakes() {
  local fakebin=$1 dir=$2
  cat > "$fakebin/claude" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = auth ] && [ "\${2:-}" = status ]; then
  [ -f "\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}/.credentials.json" ]
  exit
fi
printf 'CLAUDE_CONFIG_DIR=%s\nEDITOR=%s\nVISUAL=%s\nFM_CLAUDE_DRAFT_DIR=%s\nFM_CLAUDE_REAL_EDITOR=%s\n' \
  "\${CLAUDE_CONFIG_DIR-unset}" "\${EDITOR-unset}" "\${VISUAL-unset}" "\${FM_CLAUDE_DRAFT_DIR-unset}" "\${FM_CLAUDE_REAL_EDITOR-unset}" > '$dir/claude-worker'
SH
  cat > "$fakebin/cswap" <<SH
#!/usr/bin/env bash
case "\${1:-}" in
  list)
    [ "\${2:-}" = --json ] || exit 2
    cat '$dir/cswap-list.json'
    ;;
  whoami)
    [ "\${2:-}" = --json ] || exit 2
    python3 - '$dir' "\${CLAUDE_CONFIG_DIR-}" "\${HOME-}" <<'PY'
import json, os, pathlib, sys
case = pathlib.Path(sys.argv[1])
preset, home = sys.argv[2], sys.argv[3]
root = pathlib.Path(preset) if preset else pathlib.Path(home) / '.claude'
cred_present = (root / '.credentials.json').is_file()
verdict = 'logged_out'
slot = None
if cred_present:
    verdict = 'unverified'
    active_file = case / 'cswap-active'
    active = active_file.read_text().strip() if active_file.is_file() else ''
    if not preset and active:
        slot = active
        verdict = 'agree'
    else:
        sessions = case / 'sessions'
        if sessions.is_dir():
            for entry in sorted(sessions.iterdir()):
                if entry.is_dir() and entry.name.isdigit():
                    try:
                        if os.path.samefile(root, entry):
                            slot = entry.name
                            verdict = 'agree'
                            break
                    except OSError:
                        pass
print(json.dumps({
    'schemaVersion': 1,
    'configDir': str(root),
    'credentialPresent': cred_present,
    'credentialSlot': slot,
    'verdict': verdict,
}))
PY
    exit 0
    ;;
  run)
    if [ "\${2:-}" = --help ]; then echo 'usage: cswap run account --share-history'; exit 0; fi
    num=\$2
    shift 2
    [ "\${1:-}" = --share-history ] || { echo 'missing --share-history' >&2; exit 2; }
    shift
    [ "\${1:-}" != -- ] || shift
    printf '%s\n' "\$num" >> '$dir/cswap-runs'
    echo "Launching Account-\$num [session mode]"
    if [ "\$num" = "\$(cat '$dir/cswap-active')" ] && [ -z "\${CLAUDE_CONFIG_DIR:-}" ]; then
      exec claude "\$@"
    fi
    mkdir -p '$dir/sessions/'"\$num"
    [ ! -f '$dir/signed-out-'"\$num" ] || rm -f '$dir/sessions/'"\$num"/.credentials.json
    [ -f '$dir/signed-out-'"\$num" ] || printf '{}\n' > '$dir/sessions/'"\$num"/.credentials.json
    CLAUDE_CONFIG_DIR='$dir/sessions/'"\$num" exec claude "\$@"
    ;;
  switch) printf 'switch\n' >> '$dir/cswap-global-switches'; exit 0 ;;
  *) exit 2 ;;
esac
SH
  chmod +x "$fakebin/claude" "$fakebin/cswap"
}

# fm_test_claude_launch_readback <fakebin>
# Preserve the account fixture's auth interface; a launch instead runs the
# generated native SessionStart hook with an independently served config root.
# Callers supply FM_READBACK_CASE, FM_READBACK_WT and FM_READBACK_SERVED_ROOT.
fm_test_claude_launch_readback() {
  local fakebin=$1
  mv "$fakebin/claude" "$fakebin/claude-account-fixture"
  cat > "$fakebin/claude" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = auth ]; then exec "$(dirname "$0")/claude-account-fixture" "$@"; fi
python3 - "$@" <<'PY'
import json, os, pathlib, subprocess, sys
case = pathlib.Path(os.environ['FM_READBACK_CASE'])
wt = os.environ['FM_READBACK_WT']
args = sys.argv[1:]
session = args[args.index('--session-id') + 1]
os.environ['CLAUDE_CONFIG_DIR'] = os.environ['FM_READBACK_SERVED_ROOT']
hooks = json.loads((pathlib.Path(wt) / '.claude/settings.local.json').read_text())['hooks']['SessionStart']
event = json.dumps(dict(session_id=session, cwd=wt, transcript_path=str(case / 'native.jsonl')))
for group in hooks:
    for hook in group['hooks']:
        subprocess.run(hook['command'], shell=True, input=event, text=True, check=True)
(case / 'agent-alive').touch()
PY
SH
  chmod +x "$fakebin/claude"
}

# fm_test_cswap_accounts <case-dir> <active> <num:fiveHour:sevenDay>...
# Writes the fake account list; a usage field of - is omitted, and a whole
# spec of <num>:error marks that account's usage unavailable.
fm_test_cswap_accounts() {
  local dir=$1 active=$2 spec num five seven sep='' body=''
  shift 2
  printf '%s\n' "$active" > "$dir/cswap-active"
  for spec in "$@"; do
    IFS=: read -r num five seven <<<"$spec"
    if [ "$five" = error ]; then
      body="$body$sep{\"number\":$num,\"email\":\"a$num@example.test\",\"active\":false,\"usageStatus\":\"error\"}"
    else
      local usage='' usep=''
      [ "$five" = - ] || { usage="\"fiveHour\":{\"pct\":$five}"; usep=,; }
      [ "$seven" = - ] || usage="$usage$usep\"sevenDay\":{\"pct\":$seven}"
      body="$body$sep{\"number\":$num,\"email\":\"a$num@example.test\",\"active\":$([ "$num" = "$active" ] && echo true || echo false),\"usageStatus\":\"ok\",\"usage\":{$usage}}"
    fi
    sep=,
  done
  printf '{"schemaVersion":1,"activeAccountNumber":%s,"accounts":[%s]}\n' "$active" "$body" > "$dir/cswap-list.json"
}

# fm_test_cswap_session_fakes <fakebin> <case-dir> <sess2-dir> <sess8-dir>
# Configurable real-slug cswap + claude stand-in shared by account-rules and
# secondmate-restart tests. Uses synthetic RFC-2606 emails (seat2.owner@example.test,
# seat8.owner@example.test) and models active-slot fast-path, rotated-token
# `whoami` `unverified`, modern `--prepare-only --json`, legacy PATH interception,
# org/duplicate-email accounts, sentinel-echoing faults, and exec failure codes
# via optional control files in <case-dir>:
#   rot-active (default 2), rot-modern, rot-org, rot-dup-email,
#   rot-whoami-verdict (default unverified), rot-whoami-slot (default null),
#   rot-whoami-org (default null), rot-echo-sentinel, rot-exec-fail-rc.
fm_test_cswap_session_fakes() {
  local fakebin=$1 dir=$2 sess2=$3 sess8=$4
  cat > "$fakebin/claude" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = auth ] && [ "\${2:-}" = status ]; then
  [ -f "\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}/.credentials.json" ]
  exit
fi
printf 'CLAUDE_CONFIG_DIR=%s\n' "\${CLAUDE_CONFIG_DIR-unset}" > '$dir/claude-worker'
SH
  cat > "$fakebin/cswap" <<SH
#!/usr/bin/env bash
active=2
[ ! -f '$dir/rot-active' ] || active=\$(cat '$dir/rot-active')
case "\${1:-}" in
  list)
    [ "\${2:-}" = --json ] || exit 2
    a1=false; a2=false
    [ "\$active" != 1 ] || a1=true
    [ "\$active" != 2 ] || a2=true
    if [ -f '$dir/rot-org' ]; then
      printf '{"schemaVersion":1,"activeAccountNumber":%s,"accounts":[{"number":1,"email":"a1@example.test","active":%s,"usageStatus":"ok"},{"number":2,"email":"seat2.owner@example.test","organizationUuid":"org-2","isOrganization":true,"active":%s,"usageStatus":"ok"},{"number":8,"email":"seat8.owner@example.test","organizationUuid":"","isOrganization":false,"active":false,"usageStatus":"ok"}]}\n' "\$active" "\$a1" "\$a2"
    elif [ -f '$dir/rot-dup-email' ]; then
      printf '{"schemaVersion":1,"activeAccountNumber":%s,"accounts":[{"number":1,"email":"seat2.owner@example.test","active":%s,"usageStatus":"ok"},{"number":2,"email":"seat2.owner@example.test","active":%s,"usageStatus":"ok"}]}\n' "\$active" "\$a1" "\$a2"
    else
      printf '{"schemaVersion":1,"activeAccountNumber":%s,"accounts":[{"number":1,"email":"a1@example.test","organizationUuid":"","isOrganization":false,"active":%s,"usageStatus":"ok","usage":{"fiveHour":{"pct":10},"sevenDay":{"pct":10}}},{"number":2,"email":"seat2.owner@example.test","organizationUuid":"","isOrganization":false,"active":%s,"usageStatus":"ok","usage":{"fiveHour":{"pct":5},"sevenDay":{"pct":5}}},{"number":8,"email":"seat8.owner@example.test","organizationUuid":"","isOrganization":false,"active":false,"usageStatus":"ok","usage":{"fiveHour":{"pct":0},"sevenDay":{"pct":0}}}]}\n' "\$active" "\$a1" "\$a2"
    fi
    exit 0
    ;;
  whoami)
    [ "\${2:-}" = --json ] || exit 2
    dir="\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}"
    if python3 -c 'import os,sys; sys.exit(0 if os.path.samefile(sys.argv[1], sys.argv[2]) else 1)' "\$dir" '$sess8' 2>/dev/null; then
      printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":"8","configEmail":"seat8.owner@example.test","configOrgUuid":null,"verdict":"agree"}\n' "\$dir"
      exit 0
    fi
    verdict='unverified'
    slot='null'
    org='null'
    [ ! -f '$dir/rot-whoami-verdict' ] || verdict=\$(cat '$dir/rot-whoami-verdict')
    [ ! -f '$dir/rot-whoami-slot' ] || slot=\$(cat '$dir/rot-whoami-slot')
    [ ! -f '$dir/rot-whoami-org' ] || org=\$(cat '$dir/rot-whoami-org')
    printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":%s,"configEmail":"seat2.owner@example.test","configOrgUuid":%s,"verdict":"%s"}\n' \
      "\$dir" "\$slot" "\$org" "\$verdict"
    [ "\$verdict" = disagree ] && exit 1
    exit 0
    ;;
  run)
    if [ "\${2:-}" = --help ]; then
      if [ -f '$dir/rot-modern' ]; then
        printf 'usage: cswap run account\n  --prepare-only --json\n'
      else
        echo 'usage: cswap run account --share-history'
      fi
      exit 0
    fi
    num=\$2
    printf '%s\n' "\$num" >> '$dir/cswap-runs'
    if [ -f '$dir/rot-echo-sentinel' ]; then
      if [ "\${4:-}" = --prepare-only ] && [ "\${5:-}" = --json ]; then
        jq -cn --arg root "\${CLAUDE_CONFIG_DIR:-}" --argjson num "\$num" '{schemaVersion:1,accountNumber:\$num,configDir:\$root}'
        exit 0
      fi
      shift 2; [ "\${1:-}" = --share-history ] && shift; [ "\${1:-}" = -- ] && shift
      exec claude "\$@"
    fi
    if [ "\${4:-}" = --prepare-only ] && [ "\${5:-}" = --json ]; then
      if [ "\$num" = "\$active" ] && [ -z "\${CLAUDE_CONFIG_DIR:-}" ]; then
        root=''
      elif [ "\$num" = 2 ]; then
        root='$sess2'
      elif [ "\$num" = 8 ]; then
        root='$sess8'
      else
        exit 1
      fi
      jq -cn --arg root "\$root" --argjson num "\$num" '{schemaVersion:1,accountNumber:\$num,configDir:\$root}'
      exit 0
    fi
    shift 2
    [ "\${1:-}" = --share-history ] && shift
    [ "\${1:-}" = -- ] && shift
    if [ "\$#" -gt 0 ] && [ -f '$dir/rot-exec-fail-rc' ]; then
      exit "\$(cat '$dir/rot-exec-fail-rc')"
    fi
    if [ "\$num" = "\$active" ] && [ -z "\${CLAUDE_CONFIG_DIR:-}" ]; then
      exec claude "\$@"
    elif [ "\$num" = 2 ]; then
      CLAUDE_CONFIG_DIR='$sess2' exec claude "\$@"
    elif [ "\$num" = 8 ]; then
      CLAUDE_CONFIG_DIR='$sess8' exec claude "\$@"
    fi
    exit 1
    ;;
esac
exit 2
SH
  chmod +x "$fakebin/claude" "$fakebin/cswap"
}

# --- send-world stubs -------------------------------------------------------

# make_stubs <dir>
# Send-world fakebin: send tmux + no-op sleep. Echoes the fakebin path.
# Suites that need recording sleep, herdr, or ssh add those on top of this
# fakebin (or replace sleep via fm_test_fake_sleep_log).
make_stubs() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  fm_test_fake_tmux_send "$fakebin"
  fm_test_fake_sleep_noop "$fakebin"
  printf '%s\n' "$fakebin"
}
