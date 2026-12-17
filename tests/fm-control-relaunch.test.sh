#!/usr/bin/env bash
# fm-control.sh relaunch: the transactional replace-the-agent verb.
#
# Relaunch is the only control verb that changes durable records, so these
# tests pin the transaction itself, hermetically (stubbed session provider, no
# real agent):
#   1. A same-harness relaunch keeps every identity axis and reuses the SAME
#      endpoint and worktree - it replaces an agent, it never forks a task.
#   2. A harness switch is one ordinary relaunch: the record follows, the
#      previous harness's per-task wiring is cleared, and profile axes chosen
#      for the old harness do not silently carry to the new one.
#   3. The progress note is required where the replacement needs it, lands in
#      the instructions the replacement reads, and never rewrites a charter.
#   4. A refusal before the agent is stopped changes nothing.
#   5. A launch failure after the agent is stopped keeps the prior record,
#      reports the concrete state, and preserves the work.
#   6. fm-spawn --relaunch refuses on its own: a live agent, a contradicting
#      flag, an extra positional, or a backend that cannot prove the previous
#      agent exited.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-control-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-pr-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-trace-context-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-tasks-axi-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-task-inbox-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-required-skill-lib.sh"

CONTROL="$ROOT/bin/fm-control.sh"
SPAWN="$ROOT/bin/fm-spawn.sh"
PROMOTE="$ROOT/bin/fm-promote.sh"
BRIEF="$ROOT/bin/fm-brief.sh"
X_LINK="$ROOT/bin/fm-x-link.sh"
# fm_test_tmproot's own cleanup trap fires when its command substitution exits,
# so recreate the root before resolving it and clean it up from this file's trap.
TMP_ROOT=$(fm_test_tmproot fm-control-relaunch)
mkdir -p "$TMP_ROOT"
TMP_ROOT=$(cd "$TMP_ROOT" && pwd)
TASK_TMPS=()

relaunch_cleanup() {
  local d
  for d in "${TASK_TMPS[@]:-}"; do
    [ -n "$d" ] && fm_test_remove_tree "$d"
  done
  fm_test_cleanup
}
trap relaunch_cleanup EXIT

# The same lifecycle-modelling tmux stub as tests/fm-control.test.sh: the
# harness's exit command stops the agent, and a launch-brief literal starts the
# harness named in `becomes`.
make_tmux_stub() {  # <dir>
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
        ". '"*"'") staged=${payload#". '"}; staged=${staged%"'"}; [ ! -f "$staged" ] || payload=$(cat "$staged") ;;
      esac
      printf '%s\n' "$payload" >> "$D/literal"
      case "$payload" in
        /exit|/quit)
          # A background-task picker (after-enter) stays alive until the
          # confirming Enter, matching Claude Code 2.1.345.
          if [ -f "$D/after-enter" ]; then
            exit 0
          fi
          # FM_FAKE_RESTORE_PROMPT=1: an exit typed onto a restored prompt
          # joins it and is sent as one chat message, so the agent runs on.
          if [ -n "${FM_FAKE_RESTORE_PROMPT:-}" ] && [ -s "$D/composer" ]; then
            printf '%s' "$payload" >> "$D/composer"
            exit 0
          fi
          # FM_FAKE_EXIT_IGNORED_AFTER_LAUNCH=1: a replacement that has just
          # launched does not act on its exit command, as a freshly resumed
          # Claude was seen not to within the exit wait.
          if [ -n "${FM_FAKE_EXIT_IGNORED_AFTER_LAUNCH:-}" ] && [ -f "$D/launched" ]; then
            exit 0
          fi
          if [ -n "${FM_FAKE_ACCOUNT_STOP_NATIVE:-}" ] && [ -f "$FM_FAKE_ACCOUNT_STOP_NATIVE" ]; then
            mv "$FM_FAKE_ACCOUNT_STOP_NATIVE" "$FM_FAKE_ACCOUNT_STOP_NATIVE.pending" || exit 1
          fi
          # FM_FAKE_EXIT_KILLS_PANE=<title>: the agent was the pane's own
          # process under remain-on-exit, so the exit leaves a dead pane whose
          # title is <title>, the first word of its start command.
          if [ -n "${FM_FAKE_EXIT_KILLS_PANE:-}" ]; then
            : > "$D/pane-dead"; printf '%s' "$FM_FAKE_EXIT_KILLS_PANE" > "$D/command"
          else
            printf 'zsh' > "$D/command"
          fi
          [ -z "${FM_FAKE_EXIT_TRANSPORT_FAIL_AFTER_STOP:-}" ] || exit 1
          ;;
        *'fm-skill-opener.sh'*'encode'* | *'Firstmate operational input waiting: read'* | *'--resume '*)
          if [ -n "${FM_FAKE_LAUNCH_TRANSPORT_FAIL_BEFORE_START:-}" ]; then
            : > "$D/launch-failed-before-start"
            exit 1
          fi
          if [ "${FM_FAKE_EXEC_LAUNCH:-0}" = 1 ]; then
            bash -c "$payload" > "$D/native-output" 2>&1 || exit 1
          fi
          cat "$D/becomes" > "$D/command"
          if [ -n "${FM_FAKE_ACCOUNT_RETRY_NATIVE:-}" ] && [ -f "$FM_FAKE_ACCOUNT_RETRY_NATIVE.pending" ]; then
            mv "$FM_FAKE_ACCOUNT_RETRY_NATIVE.pending" "$FM_FAKE_ACCOUNT_RETRY_NATIVE" || exit 1
          fi
          : > "$D/launched"
          if [ -n "${FM_FAKE_RESTORE_PROMPT:-}" ]; then
            printf '%s' "$payload" | sed "s/'\\\\''/'/g" | grep -o ": Firstmate operational input waiting: read '[^']*' and handle its contents as Firstmate operational input\." \
              | tail -1 | tr -d '\n' > "$D/restorable"
          fi
          [ -z "${FM_FAKE_LAUNCH_TRANSPORT_FAIL_AFTER_START:-}" ] || exit 1
          ;;
        *)
          if [ -n "${FM_FAKE_EDITOR_HELPER:-}" ]; then
            printf '%s' "$payload" >> "$D/composer"
          fi
          ;;
      esac
    else
      printf '%s\n' "$payload" >> "$D/keys"
      if [ "$payload" = Enter ] && [ -f "$D/after-enter" ]; then
        enters=$(grep -c '^Enter$' "$D/keys" || true)
        if [ "$enters" -ge 2 ]; then
          printf 'zsh' > "$D/command"
          rm -f "$D/after-enter"
        fi
      fi
      case "$payload" in
        C-u)
          # FM_FAKE_CU_ROW=<n>: one press clears only the last <n> characters,
          # as Claude's clears one row of a wrapped line; FM_FAKE_CU_TYPED is
          # then typed once, as a person might between presses.
          if [ -n "${FM_FAKE_CU_ROW:-}" ]; then
            c=$(cat "$D/composer")
            n=$((${#c} - FM_FAKE_CU_ROW)); [ "$n" -gt 0 ] || n=0
            printf '%s' "${c:0:n}" > "$D/composer"
            if [ -n "${FM_FAKE_CU_TYPED:-}" ] && [ ! -e "$D/typed" ]; then
              printf '%s' "$FM_FAKE_CU_TYPED" >> "$D/composer"; : > "$D/typed"
            fi
          else
            : > "$D/composer"
          fi
          ;;
        # The interrupted prompt comes back into the composer only after a
        # few more screen reads, as Claude restores it a moment after Escape.
        Escape) [ ! -s "$D/restorable" ] || printf '3' > "$D/restore-countdown" ;;
        C-g)
          if [ -n "${FM_FAKE_EDITOR_HELPER:-}" ]; then
            directory=$(awk -F= '$1 == "claude_draft_dir" {print $2}' "$FM_HOME/state/$FM_FAKE_ACCOUNT_ID.meta")
            FM_CLAUDE_DRAFT_DIR="$directory" python3 "$FM_FAKE_EDITOR_HELPER" edit "$D/composer" || exit 1
          fi
          ;;
        'export GOTMPDIR='*)
          if [ -n "${FM_FAKE_TRACE_PREPARE:-}" ]; then
            : > "$FM_FAKE_TRACE_PREPARE"
            while [ ! -e "$FM_FAKE_TRACE_RELEASE" ]; do /bin/sleep 0.01; done
          fi
          ;;
        'export TRACEPARENT='*)
          [ -z "${FM_FAKE_TRACE_EXPORTED:-}" ] || : > "$FM_FAKE_TRACE_EXPORTED"
          ;;
      esac
    fi
    exit 0 ;;
  display-message)
    for a in "$@"; do
      case "$a" in
        *socket_path*) [ ! -f "$D/socket" ] || cat "$D/socket"; exit 0 ;;
        *window_id*) printf '@9\n'; exit 0 ;;
        *pane_id*) printf '%%901\n'; exit 0 ;;
        *pane_dead*) if [ -f "$D/pane-dead" ]; then echo 1; else echo 0; fi; exit 0 ;;
        *cursor_y*) printf '1\n'; exit 0 ;;
        *pane_current_command*) cat "$D/command"; printf '\n'; exit 0 ;;
        *pane_current_path*)
          [ ! -f "$D/pane-dead" ] || { printf '\n'; exit 0; }
          if [ -n "${FM_FAKE_CWD_RACE_READY:-}" ]; then
            : > "$FM_FAKE_CWD_RACE_READY"
            /bin/sleep 1
          fi
          cat "$D/cwd"; printf '\n'; exit 0 ;;
      esac
    done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane)
    if [ -f "$D/after-enter" ] && [ -f "$D/keys" ] && grep -qx Enter "$D/keys"; then
      cat "$D/after-enter"
      exit 0
    fi
    [ -z "${FM_FAKE_COMPOSER_READ_FAIL:-}" ] || exit 1
    # FM_FAKE_COMPOSER_FLICKER=1: after an interrupt the composer changes on
    # every read, so it never settles.
    if [ -n "${FM_FAKE_COMPOSER_FLICKER:-}" ] && grep -qx Escape "$D/keys"; then
      if [ -s "$D/composer" ]; then : > "$D/composer"; else printf 'x' > "$D/composer"; fi
    fi
    if [ -s "$D/restore-countdown" ]; then
      n=$(($(cat "$D/restore-countdown") - 1))
      if [ "$n" -gt 0 ]; then printf '%s' "$n" > "$D/restore-countdown"; else rm -f "$D/restore-countdown"; mv "$D/restorable" "$D/composer"; fi
    fi
    if [ -n "${FM_FAKE_EDITOR_HELPER:-}" ]; then
      printf '────────────────────────\n❯ %s\n────────────────────────\n' "$(cat "$D/composer")"
      exit 0
    fi
    if [ -s "$D/composer" ]; then
      printf '╭────╮\n│ %s  │\n╰────╯\n' "$(cat "$D/composer")"
    else
      printf '╭────╮\n│    │\n╰────╯\n'
    fi
    exit 0 ;;
  list-windows)
    # The three shapes real tmux answers a per-session inventory with. The
    # first two are DEFINITIVE and classify `missing`; the third is not and
    # classifies `unreadable`.
    if [ -f "$D/server-dead" ]; then
      echo 'no server running on /tmp/tmux-1000/default' >&2
      exit 1
    fi
    if [ -f "$D/session-missing" ]; then
      echo "can't find session: $(cat "$D/session-name")" >&2
      exit 1
    fi
    if [ -f "$D/inventory-broken" ]; then
      echo 'lost server' >&2
      exit 1
    fi
    if [[ "$*" == *'#{window_id}'* ]]; then
      if [ -f "$D/window-ids" ]; then cat "$D/window-ids"; elif [ -s "$D/windows" ]; then printf '@9\n'; fi
    else
      [ ! -f "$D/windows" ] || cat "$D/windows"
    fi
    exit 0 ;;
  show-options) printf '/bin/zsh\n'; exit 0 ;;
  set-option) printf '%s\n' "$*" >> "$D/set-options"; exit 0 ;;
  respawn-pane)
    [ -f "$D/pane-dead" ] || exit 1
    # FM_FAKE_RESPAWN_REFUSES: the agent came back between the dead read and
    # the revive, so tmux refuses respawn-pane without -k.
    [ -z "${FM_FAKE_RESPAWN_REFUSES:-}" ] || { echo "respawn pane failed: pane still active" >&2; exit 1; }
    printf '%s\n' "$*" >> "$D/respawned"
    rm -f "$D/pane-dead"
    printf 'zsh' > "$D/command"
    exit 0 ;;
  new-session)
    # Nothing in the relaunch path may ever create a session; recording the
    # call is how a refusal test proves that.
    shift
    ses=
    while [ $# -gt 0 ]; do
      case "$1" in
        -s) ses=${2:-}; shift 2 ;;
        *) shift ;;
      esac
    done
    printf '%s\n' "$ses" >> "$D/created-sessions"
    exit 0 ;;
  new-window)
    # Model the one thing an endpoint re-creation depends on: the window now
    # appears in the session inventory, so the very next agent-state read stops
    # answering `missing`. Echo a stable window id the way the real -P -F does.
    shift
    name=
    while [ $# -gt 0 ]; do
      case "$1" in
        -n) name=${2:-}; shift 2 ;;
        -c|-t) shift 2 ;;
        *) shift ;;
      esac
    done
    printf '%s\n' "$name" >> "$D/windows"
    printf '%s\n' "$name" >> "$D/created-windows"
    printf '@9\n'
    exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"
  cat > "$fb/sleep" <<'SH'
#!/usr/bin/env bash
[ -z "${FM_FAKE_LOCK_WAITING:-}" ] || : > "$FM_FAKE_LOCK_WAITING"
exit 0
SH
  chmod +x "$fb/sleep"
}

# new_case <name> [id] -> echoes a case dir with a live claude ship task.
new_case() {
  local id=${2:-t1} dir="$TMP_ROOT/$1-$RANDOM"
  mkdir -p "$dir/home/state" "$dir/home/data" "$dir/fake"
  : > "$dir/fake/literal"
  : > "$dir/fake/keys"
  printf 'claude' > "$dir/fake/command"
  printf 'claude' > "$dir/fake/becomes"
  printf '%s\n' "fm-$id" > "$dir/fake/windows"
  printf '%s' fmses > "$dir/fake/session-name"
  printf '/private/fake-tmux-socket\n' > "$dir/fake/socket"
  make_tmux_stub "$dir"
  printf '%s\n' "$dir"
}

# add_ship_task <case-dir> <id> [harness] [session]
add_ship_task() {
  local dir=$1 id=$2 harness=${3:-claude} ses=${4:-fmses}
  local home="$dir/home" proj="$dir/proj" wt="$dir/wt"
  fm_git_worktree "$proj" "$wt" "task-$id"
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<EOF
# Task
## Captain's intent
Exercise relaunch behavior for $id.

## Firstmate spec
Preserve the task while replacing its agent process.
EOF
  {
    echo "window=$ses:fm-$id"
    echo "endpoint_task_id=$id"
    echo "worktree=$wt"
    echo "project=$proj"
    echo "harness=$harness"
    echo "kind=ship"
    echo "mode=no-mistakes"
    echo "yolo=off"
    echo "tasktmp=/tmp/fm-$id"
    echo "model=default"
    echo "effort=default"
  } > "$home/state/$id.meta"
  printf '%s\n' "fm-$id" > "$dir/fake/windows"
  printf '%s' "$ses" > "$dir/fake/session-name"
  printf '%s' "$wt" > "$dir/fake/cwd"
  TASK_TMPS+=("/tmp/fm-$id")
}

run_control() {  # <case-dir> <args...>
  local dir=$1; shift
  # A claude spawn pre-registers workspace trust in the launching user's own
  # store (bin/fm-claude-trust.sh), and a relaunch reaches it through fm-control.sh, so this runs against a throwaway HOME;
  # without it this suite would write the developer's real ~/.claude.json.
  mkdir -p "$dir/user-home"
  env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_SESSION -u HERDR_SOCKET_PATH \
    -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID \
    PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    HOME="$dir/user-home" CLAUDE_CONFIG_DIR='' \
    FM_SPAWN_NO_GUARD=1 GROK_HOME="$dir/grokhome" \
    FM_CONTROL_POLL=0.01 FM_CONTROL_EXIT_WAIT=0.05 FM_CONTROL_LAUNCH_WAIT=0.05 \
    FM_CONTROL_COMPOSER_SETTLE=0.05 \
    FM_REAL_GIT="${FM_REAL_GIT:-}" FM_FAKE_GIT_FAILURE="${FM_FAKE_GIT_FAILURE:-}" \
    FM_REAL_MV="${FM_REAL_MV:-}" FM_FAKE_COMPLETE_JOURNAL_MV_FAIL="${FM_FAKE_COMPLETE_JOURNAL_MV_FAIL:-}" \
    FM_FAKE_META_PUBLISH_MV_FAIL="${FM_FAKE_META_PUBLISH_MV_FAIL:-}" \
    FM_FAKE_TRACE_PREPARE="${FM_FAKE_TRACE_PREPARE:-}" \
    FM_FAKE_TRACE_RELEASE="${FM_FAKE_TRACE_RELEASE:-}" \
    FM_FAKE_META_WRITER_READY="${FM_FAKE_META_WRITER_READY:-}" \
    FM_FAKE_TRACE_EXPORTED="${FM_FAKE_TRACE_EXPORTED:-}" \
    "$CONTROL" "$@" 2>&1
}

run_spawn() {  # <case-dir> <args...>
  local dir=$1; shift
  # A claude spawn pre-registers workspace trust in the launching user's own
  # store (bin/fm-claude-trust.sh), so it runs against a throwaway HOME;
  # without it this suite would write the developer's real ~/.claude.json.
  mkdir -p "$dir/user-home"
  env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_SESSION -u HERDR_SOCKET_PATH \
    -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID \
    PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    HOME="$dir/user-home" CLAUDE_CONFIG_DIR='' \
    FM_SPAWN_NO_GUARD=1 GROK_HOME="$dir/grokhome" \
    "$SPAWN" "$@" 2>&1
}

meta_field() {  # <case-dir> <id> <key>
  grep "^$3=" "$1/home/state/$2.meta" | tail -1 | cut -d= -f2-
}

journal_field() {  # <case-dir> <id> <key>
  grep "^$3=" "$1/home/state/$2.control-relaunch" | tail -1 | cut -d= -f2-
}

make_git_failure_stub() {  # <case-dir>
  cat > "$1/fakebin/git" <<'SH'
#!/usr/bin/env bash
case "${FM_FAKE_GIT_FAILURE:-}:$*" in
  head:*' rev-parse --verify HEAD'|head:*' symbolic-ref -q HEAD') exit 128 ;;
  status:*' status --porcelain') exit 128 ;;
esac
exec "$FM_REAL_GIT" "$@"
SH
  chmod +x "$1/fakebin/git"
}

make_mv_failure_stub() {  # <case-dir>
  cat > "$1/fakebin/mv" <<'SH'
#!/usr/bin/env bash
if [ -n "${FM_FAKE_COMPLETE_JOURNAL_MV_FAIL:-}" ]; then
  for path in "$@"; do
    if [ -f "$path" ] && grep -Fqx 'phase=complete' "$path"; then
      exit 1
    fi
  done
fi
if [ -n "${FM_FAKE_META_PUBLISH_MV_FAIL:-}" ]; then
  for path in "$@"; do
    [ "$path" != "$FM_FAKE_META_PUBLISH_MV_FAIL" ] || exit 1
  done
fi
source_path=
target_path=
for path in "$@"; do
  source_path=$target_path
  target_path=$path
done
if [ -n "${FM_FAKE_META_WRITER_TARGET:-}" ] \
   && [ "$target_path" = "$FM_FAKE_META_WRITER_TARGET" ] \
   && grep -q '^x_request=' "$source_path" 2>/dev/null; then
  : > "$FM_FAKE_META_WRITER_READY"
  while [ ! -e "$FM_FAKE_META_WRITER_RELEASE" ]; do /bin/sleep 0.01; done
fi
exec "$FM_REAL_MV" "$@"
SH
  chmod +x "$1/fakebin/mv"
}

make_rm_failure_stub() {  # <case-dir>
  cat > "$1/fakebin/rm" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ -n "${FM_FAKE_RM_FAIL_PATH:-}" ] && [ "$arg" = "$FM_FAKE_RM_FAIL_PATH" ]; then
    exit 1
  fi
done
exec "$FM_REAL_RM" "$@"
SH
  chmod +x "$1/fakebin/rm"
}

# Give a case home a real backlog carrying <id>, so the relaunch path's paired
# backlog transition (bin/fm-backlog-transition-lib.sh) is live rather than
# skipped for want of a backlog file.
seed_backlog() {  # <case-dir> <id> <queued|in_flight>
  local dir=$1 id=$2 want=$3 file="$1/home/data/backlog.md"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$file"
  tasks-axi add "$id" "relaunch fixture task" --kind ship --file "$file" >/dev/null
  [ "$want" != in_flight ] || tasks-axi start "$id" --file "$file" >/dev/null
}

backlog_state() {  # <case-dir> <id>
  tasks-axi show "$2" --file "$1/home/data/backlog.md" 2>/dev/null |
    sed -n 's/^  state: *//p' | head -1
}

# Shadow tasks-axi so every `start` fails and every other verb is real. A
# relaunch that re-reads the row before acting never calls it; one that assumes
# it must re-run the transition trips over it.
break_tasks_axi_start() {  # <case-dir>
  local dir=$1 real
  real=$(command -v tasks-axi)
  cat > "$dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = start ]; then
  echo 'error: "start refused"' >&2
  exit 1
fi
exec "$real" "\$@"
SH
  chmod +x "$dir/fakebin/tasks-axi"
}

# --- account rules: a relaunch that switches account reports it ---------------

test_relaunch_under_account_rules_reports_the_switch() {
  local dir out rc log
  dir=$(new_case acct-rules rla)
  add_ship_task "$dir" rla claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  mkdir -p "$dir/home/config"
  printf 'forbid 3\n' > "$dir/home/config/account-rules"
  printf 'account=cswap:1\n' >> "$dir/home/state/rla.meta"
  # Account 1 is near its limit and account 3 is forbidden, so 2 is chosen.
  fm_test_cswap_accounts "$dir" 1 1:99:60 2:50:50 3:0:0
  out=$(run_control "$dir" rla relaunch --note "account 1 is near its limit"); rc=$?
  expect_code 0 "$rc" "a relaunch under account rules should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" rla account)" = cswap:2 ] || fail "the record should carry the new account: $out"
  log="$dir/home/data/account-switches.log"
  [ "$(wc -l < "$log" | tr -d ' ')" = 1 ] || fail "one switch should write one report line: $(cat "$log")"
  assert_grep "task=rla from=cswap:1 to=cswap:2" "$log" "the line should name the account the task left"
  assert_absent "$dir/cswap-global-switches" "a relaunch must never switch the global login"
  pass "a relaunch under account rules switches to an allowed account with headroom and reports it once"
}

test_secondmate_relaunch_pre_check_and_launch_match_the_same_project_rule() {
  local dir out rc sm id=signal
  dir=$(new_case acct-mate "$id")
  add_ship_task "$dir" "$id" claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 1:1:5 2:2:6 3:0:0 4:30:40 5:10:20
  sm="$dir/homes/signal"
  mkdir -p "$sm/state" "$sm/data" "$sm/bin" "$dir/home/config"
  git init -q -b main "$sm"
  printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
  printf '# agents\n' > "$sm/AGENTS.md"
  printf '# charter\n' > "$sm/data/charter.md"
  printf 'claude\n' > "$dir/home/config/secondmate-harness"
  { printf 'window=fmses:fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
    printf 'worktree=%s\nproject=%s\nhome=%s\n' "$sm" "$sm" "$sm"
    printf 'harness=claude\nkind=secondmate\nmode=secondmate\nyolo=off\nmodel=default\neffort=default\naccount=cswap:5\n'
  } > "$dir/home/state/$id.meta"
  printf '%s' "$sm" > "$dir/fake/cwd"
  mkdir -p "$dir/user-home/.claude"
  printf '{}\n' > "$dir/user-home/.claude/.credentials.json"
  printf '%s\n' 'forbid 3' 'project signal 5 4' > "$dir/home/config/account-rules"
  out=$(run_control "$dir" "$id" relaunch --note "account rules"); rc=$?
  expect_code 0 "$rc" "a secondmate relaunch under a project rule should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" "$id" account)" = cswap:5 ] || fail "the relaunch should land on the project's account: $out"
  # Control's account check, spawn's full preflight and launch agree.
  [ "$(tr '\n' ' ' < "$dir/cswap-runs")" = "5 5 5 " ] || fail "pre-check and launch should prepare the same account: $(cat "$dir/cswap-runs")"
  pass "a secondmate relaunch's pre-check and launch match the same project rule"
}

test_secondmate_relaunch_refuses_a_stale_stored_login_before_stop() {
  local dir out rc sm id=vcpr
  dir=$(new_case acct-stale-stop "$id")
  add_ship_task "$dir" "$id" claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 10:2:47 9:9:83
  python3 - "$dir/cswap-list.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
for a in data["accounts"]:
    if a["number"] == 10:
        a["usageStatus"] = "stored_credential_stale"
        a["lastGoodUsage"] = a.pop("usage")
json.dump(data, open(path, "w"))
PY
  mkdir -p "$dir/user-home/.claude-swap-backup/sessions/10-a10_example.test"
  : > "$dir/user-home/.claude-swap-backup/sessions/.10-a10_example.test.cswap-stale-credentials"
  sm="$dir/homes/vcpr"
  mkdir -p "$sm/state" "$sm/data" "$sm/bin" "$dir/home/config"
  git init -q -b main "$sm"
  printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
  printf '# agents\n' > "$sm/AGENTS.md"
  printf '# charter\n' > "$sm/data/charter.md"
  printf 'claude\n' > "$dir/home/config/secondmate-harness"
  { printf 'window=fmses:fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
    printf 'worktree=%s\nproject=%s\nhome=%s\n' "$sm" "$sm" "$sm"
    printf 'harness=claude\nkind=secondmate\nmode=secondmate\nyolo=off\nmodel=default\neffort=default\naccount=cswap:10\n'
  } > "$dir/home/state/$id.meta"
  printf '%s' "$sm" > "$dir/fake/cwd"
  mkdir -p "$dir/user-home/.claude"
  printf '{}\n' > "$dir/user-home/.claude/.credentials.json"
  printf '%s\n' 'project vcpr 10' 'pool 10' > "$dir/home/config/account-rules"
  before=$(cat "$dir/home/state/$id.meta")
  out=$(run_control "$dir" "$id" relaunch --note "stale stored login"); rc=$?
  expect_code 1 "$rc" "a stale stored login must refuse relaunch"$'\n'"$out"
  assert_contains "$out" "stored login" "the refusal should name the stored login that cswap would refuse after stop"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  [ "$(cat "$dir/home/state/$id.meta")" = "$before" ] || fail "a refused relaunch must leave the durable record untouched"
  pass "a secondmate relaunch refuses a stale stored login before the agent is stopped"
}

# An omp secondmate's profile selects a different model catalog from the
# unprofiled CLI. Drive the real control -> spawn chain, not a launch stub.
make_omp_relaunch_secondmate() {
  local dir id=sm-omp
  dir=$(new_case sm-omp-profile "$id")
  add_ship_task "$dir" "$id" omp
  mkdir -p "$dir/wt/state" "$dir/wt/data" "$dir/wt/bin" \
    "$dir/home/config/secondmate-accounts/$id"
  printf '%s\n' "$id" > "$dir/wt/.fm-secondmate-home"
  printf '# agents\n' > "$dir/wt/AGENTS.md"
  printf '# charter\n' > "$dir/wt/data/charter.md"
  printf 'omp\n' > "$dir/home/config/secondmate-harness"
  printf 'speak4\n' > "$dir/home/config/secondmate-accounts/$id/omp-profile"
  {
    printf 'window=fmses:fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
    printf 'worktree=%s\nproject=%s\nhome=%s\n' "$dir/wt" "$dir/wt" "$dir/wt"
    printf 'harness=omp\nkind=secondmate\nmode=secondmate\nyolo=off\nmodel=default\neffort=default\nomp_profile=speak4\n'
  } > "$dir/home/state/$id.meta"
  printf omp > "$dir/fake/command"
  printf omp > "$dir/fake/becomes"
  cat > "$dir/fakebin/omp" <<'SH'
#!/usr/bin/env bash
profile=
if [ "${1:-}" = --profile ]; then profile=$2; shift 2; fi
case "${1:-}" in
  models)
    if [ "$profile" = speak4 ]; then
      printf '%s\n' '{"models":[{"provider":"openai-codex","id":"gpt-6-speak4","selector":"openai-codex/gpt-6-speak4"}]}'
    else
      printf '%s\n' '{"models":[{"provider":"openai-codex","id":"gpt-6-astra","selector":"openai-codex/gpt-6-astra"}]}'
    fi ;;
esac
SH
  chmod +x "$dir/fakebin/omp"
  printf '%s\n' "$dir"
}

test_secondmate_omp_relaunch_preconditions_preserve_the_running_agent() {
  local dir out rc id=sm-omp
  dir=$(make_omp_relaunch_secondmate)
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(run_control "$dir" "$id" relaunch --model openai-codex/gpt-6-astra); rc=$?
  printf 'omp precondition repro: exit=%s agent=%s\n%s\n' "$rc" "$(cat "$dir/fake/command")" "$out"
  expect_code 1 "$rc" "the model absent from the pinned profile must refuse"
  [ "$(cat "$dir/fake/command")" = omp ] || fail "a rejected omp model stopped the secondmate"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch must send no lifecycle input"
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "a refused relaunch changed the record"
  pass "secondmate omp relaunch rejects an invalid profile model before stopping the agent"
}

test_secondmate_omp_relaunch_uses_its_profile_and_keeps_its_endpoint() {
  local dir out rc id=sm-omp
  dir=$(make_omp_relaunch_secondmate)
  out=$(run_control "$dir" "$id" relaunch --model openai-codex/gpt-6-speak4); rc=$?
  expect_code 0 "$rc" "a model listed only under the mate's profile must launch: $out"
  [ "$(cat "$dir/fake/command")" = omp ] || fail "the replacement mate is not running"
  [ "$(meta_field "$dir" "$id" model)" = openai-codex/gpt-6-speak4 ] || fail "lost the explicit model"
  [ "$(meta_field "$dir" "$id" omp_profile)" = speak4 ] || fail "lost the mate's profile"
  [ "$(meta_field "$dir" "$id" window)" = "fmses:fm-$id" ] || fail "ordinary relaunch changed endpoints"
  assert_absent "$dir/fake/created-windows" "ordinary relaunch must reuse its endpoint"
  assert_contains "$(cat "$dir/fake/literal")" "--profile 'speak4'" "replacement must run under the selected profile"
  pass "secondmate omp relaunch validates and launches under the same profile"
}

test_secondmate_omp_relaunch_recovers_a_proven_gone_endpoint() {
  local dir out rc id=sm-omp
  dir=$(make_omp_relaunch_secondmate)
  printf 'host_boot_id=boot-a\n' >> "$dir/home/state/$id.meta"
  : > "$dir/fake/windows"
  printf zsh > "$dir/fake/command"
  out=$(FM_TEST_SEAM=1 FM_TEST_HOST_BOOT_ID=boot-b run_control "$dir" "$id" relaunch --model openai-codex/gpt-6-speak4); rc=$?
  expect_code 0 "$rc" "a proven-gone secondmate must recover: $out"
  [ "$(cat "$dir/fake/command")" = omp ] || fail "the recovered mate is not running"
  [ "$(cat "$dir/fake/created-windows")" = "fm-$id" ] || fail "recovery must create exactly one endpoint"
  [ "$(meta_field "$dir" "$id" home)" = "$dir/wt" ] || fail "recovery changed the mate's home"
  [ "$(meta_field "$dir" "$id" omp_profile)" = speak4 ] || fail "recovery lost the mate's profile"
  [ "$(meta_field "$dir" "$id" host_boot_id)" = boot-b ] || fail "recovery did not publish this boot"
  [ "$(journal_field "$dir" "$id" phase)" = complete ] || fail "recovery did not finish its transaction"
  pass "secondmate omp relaunch restores a proven-gone endpoint through ordinary secondmate creation"
}

test_secondmate_relaunch_spawn_preflight_preserves_live_agent() {
  local dir out rc invalid id=sm-omp
  for invalid in profile model route home adviser; do
    dir=$(make_omp_relaunch_secondmate)
    case "$invalid" in
      profile) printf 'INVALID\n' > "$dir/home/config/secondmate-accounts/$id/omp-profile" ;;
      model) printf 'omp openai-codex/gpt-nope\n' > "$dir/home/config/secondmate-harness" ;;
      route) printf 'omp antigravity-cli/gemini-4-neon\n' > "$dir/home/config/secondmate-harness" ;;
      home) rm "$dir/wt/AGENTS.md" ;;
      adviser) printf 'relative-key-file\n' > "$dir/home/config/compact-adviser" ;;
    esac
    cp "$dir/home/state/$id.meta" "$dir/meta-before"
    out=$(run_control "$dir" "$id" relaunch); rc=$?
    expect_code 1 "$rc" "invalid $invalid must refuse before stop: $out"
    [ "$(cat "$dir/fake/command")" = omp ] || fail "invalid $invalid stopped the secondmate"
    [ ! -s "$dir/fake/literal" ] || fail "invalid $invalid sent lifecycle input"
    cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "invalid $invalid changed the record"
    assert_absent "$dir/fake/created-windows" "invalid $invalid created an endpoint"
  done
  pass "secondmate relaunch checks profile, configured model, forbidden route, seeded home and launch config before stop"
}

test_secondmate_preflight_cannot_bypass_worker_launch_guards() {
  local dir out rc
  dir=$(new_case worker-preflight worker-preflight)
  add_ship_task "$dir" worker-preflight claude
  out=$(run_spawn "$dir" worker-preflight --relaunch --preflight-secondmate); rc=$?
  expect_code 1 "$rc" "preflight must not apply to a worker: $out"
  assert_contains "$out" 'requires a recorded secondmate' "preflight must be kind-limited"
  out=$(run_spawn "$dir" worker-preflight --preflight-secondmate); rc=$?
  expect_code 1 "$rc" "preflight must require an existing relaunch: $out"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "preflight touched the worker"
  pass "secondmate preflight cannot waive worker or fresh-spawn launch guards"
}

test_mac_placement_refusal_happens_before_the_agent_stops() {
  local dir out rc id=rl-mac-place
  dir=$(new_case mac-place "$id")
  add_ship_task "$dir" "$id" claude
  # A Mac home with no remote partner and no recorded Mac-only reason.
  cat > "$dir/fakebin/uname" <<'SH'
#!/bin/sh
case "${1:-}" in ""|-s) echo Darwin ;; *) exec /usr/bin/env -i PATH=/usr/bin:/bin uname "$@" ;; esac
SH
  chmod +x "$dir/fakebin/uname"
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(run_control "$dir" "$id" relaunch --harness codex --note "switch runtime"); rc=$?
  expect_code 1 "$rc" "a Mac replacement without a valid placement must refuse"
  assert_contains "$out" "no remote partner registered" "refusal must name the placement outcome"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a placement refusal stopped the running agent"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch sent lifecycle input"
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "a refused relaunch must leave the task record untouched"
  pass "fm-control relaunch: a Mac placement refusal happens before the running agent stops"
}

if [ -n "${FM_TEST_ONLY:-}" ]; then
  "$FM_TEST_ONLY"
  exit 0
fi

test_secondmate_omp_relaunch_preconditions_preserve_the_running_agent
test_secondmate_omp_relaunch_uses_its_profile_and_keeps_its_endpoint
test_secondmate_omp_relaunch_recovers_a_proven_gone_endpoint
test_secondmate_relaunch_spawn_preflight_preserves_live_agent
test_secondmate_preflight_cannot_bypass_worker_launch_guards

# --- 1. same-harness relaunch -----------------------------------------------

test_same_harness_relaunch_keeps_identity_and_reuses_the_endpoint() {
  local dir out rc gen_before gen_after
  dir=$(new_case same rl1)
  add_ship_task "$dir" rl1 claude
  gen_before=$("$ROOT/bin/fm-busy-event.sh" arm "$dir/home/state" rl1)
  printf 'busy_gen=%s\n' "$gen_before" >> "$dir/home/state/rl1.meta"
  out=$(run_control "$dir" rl1 relaunch --note "stopped mid-refactor"); rc=$?
  expect_code 0 "$rc" "a same-harness relaunch should succeed"$'\n'"$out"
  assert_contains "$out" "relaunched rl1 harness=claude from=claude" "the outcome should name the transition"
  [ "$(meta_field "$dir" rl1 window)" = "fmses:fm-rl1" ] \
    || fail "the endpoint must be reused, not recreated"
  [ "$(meta_field "$dir" rl1 worktree)" = "$dir/wt" ] \
    || fail "the worktree must be reused, not reallocated"
  [ "$(meta_field "$dir" rl1 kind)" = ship ] || fail "kind must survive the relaunch"
  [ "$(meta_field "$dir" rl1 project)" = "$dir/proj" ] || fail "project must survive the relaunch"
  gen_after=$(meta_field "$dir" rl1 busy_gen)
  [ -n "$gen_after" ] && [ "$gen_after" != "$gen_before" ] \
    || fail "a relaunch must arm a fresh busy generation, got '$gen_after'"
  [ "$(journal_field "$dir" rl1 phase)" = complete ] \
    || fail "the transaction journal should end complete"
  assert_grep "/exit" "$dir/fake/literal" "the previous agent should have been exited"
  assert_grep "cd -- '$dir/wt'" "$dir/fake/keys" "the replacement launch must enter the recorded worktree"
  assert_grep "Firstmate operational input waiting: read" "$dir/fake/literal" "the replacement should have been launched"
  pass "fm-control relaunch: a same-harness relaunch replaces the agent in the same endpoint and worktree"
}

# Claude Code 2.1.345: /exit while a background shell is running opens this
# picker. Confirming "Exit and stop tasks" must finish the relaunch rather
# than leaving the restart half-done on the dialog.
relaunch_exit_picker_screen() {
  printf '%s\n' \
    'Background work is running' \
    'The following will stop when you exit:' \
    'shell · ahrexitdlg hung ntn stand-in' \
    '❯ 1. Exit and stop tasks' \
    '  2. Move to background and exit' \
    '  3. Stay' \
    'enter to confirm · esc to cancel'
}

test_relaunch_finishes_when_the_background_picker_opens() {
  local dir out rc enters
  dir=$(new_case picker-relaunch rlpicker)
  add_ship_task "$dir" rlpicker claude
  relaunch_exit_picker_screen > "$dir/fake/after-enter"
  out=$(run_control "$dir" rlpicker relaunch --note "restart after hung background work"); rc=$?
  expect_code 0 "$rc" "a relaunch that meets the background-task picker should finish"$'\n'"$out"
  assert_contains "$out" "relaunched rlpicker harness=claude from=claude" \
    "the outcome should name the completed transition"
  assert_contains "$out" "background-work=shell · ahrexitdlg hung ntn stand-in" \
    "the listed background work must not be lost silently"
  assert_contains "$(cat "$dir/home/state/rlpicker.status" 2>/dev/null)" \
    "shell · ahrexitdlg hung ntn stand-in" \
    "the listed background work must be recorded in the task status"
  assert_grep "/exit" "$dir/fake/literal" "the previous agent should have been sent /exit"
  enters=$(grep -c '^Enter$' "$dir/fake/keys" || true)
  [ "$enters" -ge 2 ] || fail "submit plus confirming Enter should be sent, got $enters"
  [ "$(journal_field "$dir" rlpicker phase)" = complete ] \
    || fail "the transaction journal should end complete, not half-done"
  assert_grep "Firstmate operational input waiting: read" "$dir/fake/literal" \
    "the replacement should have been launched"
  pass "fm-control relaunch: a background-task exit picker is confirmed and the restart finishes"
}

# An update-restart can leave the pane itself dead once the agent exits: the
# agent was the pane's own process under remain-on-exit, so tmux keeps the pane,
# titled with the start command's first word and reporting no working folder.
# The exit must read that as stopped, and the relaunch must revive the pane as a
# login shell in the recorded worktree before its working-folder check. The
# agent-named title read alive before the fix; the `sh` title (the account-swap
# helper's /bin/sh -c shape) read dead but then failed the folder check.
test_relaunch_revives_a_pane_the_exit_left_dead() {
  local dir out rc title
  for title in claude sh; do
    dir=$(new_case dead-pane-$title rl9)
    add_ship_task "$dir" rl9 claude
    out=$(FM_FAKE_EXIT_KILLS_PANE=$title run_control "$dir" rl9 relaunch --note "update restart"); rc=$?
    expect_code 0 "$rc" "a relaunch whose exit left a dead pane titled $title should succeed"$'\n'"$out"
    assert_grep "-c $dir/wt /bin/zsh -l" "$dir/fake/respawned" "the dead pane must be revived as a login shell in the recorded worktree"
    assert_grep "set-option -p -u -t fmses:fm-rl9 remain-on-exit" "$dir/fake/set-options" "the revive must clear the pane's remain-on-exit"
    [ ! -e "$dir/fake/pane-dead" ] || fail "the pane must be live again before the launch"
    assert_grep "Firstmate operational input waiting: read" "$dir/fake/literal" "the replacement should have been launched"
    [ "$(meta_field "$dir" rl9 window)" = "fmses:fm-rl9" ] || fail "the endpoint must be reused, not recreated"
    [ "$(journal_field "$dir" rl9 phase)" = complete ] || fail "the transaction journal should end complete"
  done
  pass "fm-control relaunch: a pane the exit left dead is revived in its worktree and reused"
}

# Revival never replaces a process: when the agent is back by the time the
# revive runs, respawn-pane without -k refuses and nothing is launched over it.
test_relaunch_refuses_when_the_dead_pane_came_back() {
  local dir out rc
  dir=$(new_case dead-pane-back rl8)
  add_ship_task "$dir" rl8 claude
  out=$(FM_FAKE_EXIT_KILLS_PANE=claude FM_FAKE_RESPAWN_REFUSES=1 run_control "$dir" rl8 relaunch --note "update restart"); rc=$?
  [ "$rc" -ne 0 ] || fail "a relaunch whose revive was refused must fail"$'\n'"$out"
  assert_contains "$out" "dead pane that could not be revived" "the refusal must name the failed revive"
  [ ! -e "$dir/fake/respawned" ] || fail "a refused revive must not have replaced the pane"
  assert_no_grep "Firstmate operational input waiting: read" "$dir/fake/literal" "nothing may be launched into a pane that was not revived"
  pass "fm-control relaunch: a refused revive launches nothing over the pane"
}

test_relaunch_refuses_before_exit_when_the_composer_holds_pending_text() {
  local dir out rc
  dir=$(new_case pending-exit rl43)
  add_ship_task "$dir" rl43 claude
  printf 'i' > "$dir/fake/composer"

  out=$(run_control "$dir" rl43 relaunch --note "preserve the pending draft"); rc=$?

  expect_code 1 "$rc" "a relaunch must refuse before typing an exit command into pending composer text"
  assert_contains "$out" "composer visibly holds pending text" \
    "the refusal should name the pending composer text"
  [ "$(cat "$dir/fake/command")" = claude ] \
    || fail "a pending composer refusal must leave the old agent running"
  assert_no_grep "/exit" "$dir/fake/literal" \
    "the exit command must not be concatenated onto pending composer text"
  pass "fm-control relaunch: pending composer text refuses before the exit command is typed"
}

test_relaunch_refuses_before_exit_when_the_composer_state_is_unproven() {
  local dir out rc
  dir=$(new_case unproven-exit rl44)
  add_ship_task "$dir" rl44 claude

  out=$(FM_FAKE_COMPOSER_READ_FAIL=1 \
    run_control "$dir" rl44 relaunch --note "preserve on an unreadable composer"); rc=$?

  expect_code 1 "$rc" "a relaunch must refuse before typing an exit command when the composer state cannot be proven empty"
  assert_contains "$out" "not proven empty" \
    "the refusal should name the unproven composer state, not claim pending text"
  assert_not_contains "$out" "visibly holds pending text" \
    "an unreadable composer is not the same claim as observed pending text"
  [ "$(cat "$dir/fake/command")" = claude ] \
    || fail "an unproven composer refusal must leave the old agent running"
  assert_no_grep "/exit" "$dir/fake/literal" \
    "the exit command must not be typed when the composer state is not proven empty"
  pass "fm-control relaunch: an unreadable composer fails safe before the exit command is typed"
}

# The steering doorbell firstmate types for <record>, from its one owner.
doorbell_line() {  # <record>
  bash -c '. "$1/bin/fm-task-inbox-lib.sh" && fm_task_inbox_doorbell_line "$2"' _ "$ROOT" "$1"
}

# An interrupted omp restores a queued steering doorbell into its composer
# (verified live on omp 18.22.2 and 19.4.4): that constant line is firstmate's
# own, so the stop step clears it and stops the agent. The steering record it
# announced stays durable in the inbox for the next incarnation.
test_relaunch_clears_a_leftover_doorbell_before_exit() {
  local dir out rc
  dir=$(new_case leftover-doorbell rl45)
  add_ship_task "$dir" rl45 claude
  doorbell_line "$dir/home/state/rl45.inbox/001.msg" > "$dir/fake/composer" \
    || fail "the doorbell line could not be rendered"

  out=$(run_control "$dir" rl45 relaunch --note "leftover doorbell"); rc=$?

  expect_code 0 "$rc" "a composer holding only firstmate's own doorbell must not block the stop"$'\n'"$out"
  assert_grep 'C-u' "$dir/fake/keys" "the leftover doorbell must be cleared before the exit command"
  assert_grep '/exit' "$dir/fake/literal" "the exit command must be typed once the composer is proven empty"
  pass "fm-control relaunch: a leftover steering doorbell is cleared, not a refusal"
}

# Text that appears while the clear presses C-u row by row is someone's, so
# the clear stops, the stop refuses, and that text is never typed onto.
test_relaunch_stops_clearing_when_text_appears() {
  local dir out rc
  dir=$(new_case doorbell-typed rl47)
  add_ship_task "$dir" rl47 claude
  fm_task_inbox_doorbell_line "$dir/home/state/rl47.inbox/001.msg" > "$dir/fake/composer" \
    || fail "the doorbell line could not be rendered"

  out=$(FM_FAKE_CU_ROW=60 FM_FAKE_CU_TYPED=' and fix the docs' run_control "$dir" rl47 relaunch --note "typed mid-clear"); rc=$?

  expect_code 1 "$rc" "text typed during the clear must refuse the stop"$'\n'"$out"
  [ "$(grep -c '^C-u$' "$dir/fake/keys")" = 1 ] || fail "the clear must stop at the first read that is not a shorter prefix: $out"
  assert_contains "$(cat "$dir/fake/composer")" 'and fix the docs' "the typed text must be left in place"
  assert_no_grep '/exit' "$dir/fake/literal" "the exit command must not be typed onto the typed text"
  pass "fm-control relaunch: text that appears mid-clear stops the clear and refuses"
}

# Anything beyond firstmate's own doorbell lines may be someone's draft, so the
# stop step still refuses and touches nothing.
test_relaunch_keeps_a_doorbell_with_added_text() {
  local dir out rc held
  dir=$(new_case doorbell-plus rl46)
  add_ship_task "$dir" rl46 claude
  held="$(doorbell_line "$dir/home/state/rl46.inbox/001.msg") and also fix the docs"
  printf '%s' "$held" > "$dir/fake/composer"

  out=$(run_control "$dir" rl46 relaunch --note "doorbell plus a draft"); rc=$?

  expect_code 1 "$rc" "a doorbell with added text must still refuse"$'\n'"$out"
  assert_contains "$out" "refusing to type the /exit exit command" "the refusal must name the composer text"
  assert_no_grep 'C-u' "$dir/fake/keys" "text that is not only firstmate's doorbell must never be cleared"
  [ "$(cat "$dir/fake/composer")" = "$held" ] || fail "the draft must be left exactly as it was"
  assert_no_grep '/exit' "$dir/fake/literal" "the exit command must not be typed onto a draft"
  pass "fm-control relaunch: a doorbell with added text is left alone and refuses"
}

# A stopped worker's clean Treehouse slot can be handed to another task while
# this record still names it; neither relaunch path may start a worker there,
# and fm-control refuses before stopping anything.
test_relaunch_refuses_a_slot_another_task_now_holds() {
  local dir out rc slot
  dir=$(new_case slot-reassigned rl60)
  add_ship_task "$dir" rl60 claude
  slot="$dir/pool/1/proj"
  mkdir -p "$dir/pool/1"
  git -C "$dir/proj" worktree move "$dir/wt" "$slot"
  printf '{"worktrees":[{"name":"1","path":"%s"}]}\n' "$slot" > "$dir/pool/treehouse-state.json"
  sed "s|^worktree=.*|worktree=$slot|" "$dir/home/state/rl60.meta" > "$dir/moved.meta"
  mv "$dir/moved.meta" "$dir/home/state/rl60.meta"
  printf '%s' "$slot" > "$dir/fake/cwd"
  printf 'task=successor\nhome=%s\n' "$dir/home" > "$dir/pool/1/.fm-slot-owner"

  out=$(run_control "$dir" rl60 relaunch --note "resume"); rc=$?
  [ "$rc" -ne 0 ] || fail "fm-control relaunched into a slot another task holds"$'\n'"$out"
  assert_contains "$out" "now belongs to task successor" "fm-control did not name the task holding the slot"
  assert_no_grep "/exit" "$dir/fake/literal" "fm-control stopped the agent before refusing"
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl60 --relaunch); rc=$?
  [ "$rc" -ne 0 ] || fail "fm-spawn relaunched into a slot another task holds"$'\n'"$out"
  assert_contains "$out" "now belongs to task successor" "fm-spawn did not name the task holding the slot"
  grep -Fxq "task=successor" "$dir/pool/1/.fm-slot-owner" || fail "a refused relaunch changed the slot claim"
  pass "relaunch: a recorded slot another task now holds is refused by fm-control before stopping and by fm-spawn"
}

test_relaunch_from_linked_home_preserves_recorded_worktree() {
  local dir out rc head fetch_head
  dir=$(new_case linked-home rl42)
  add_ship_task "$dir" rl42 claude
  git -C "$dir/proj" worktree add --quiet --detach "$dir/secondmate" HEAD
  sed "s|^project=.*|project=$dir/secondmate|" "$dir/home/state/rl42.meta" > "$dir/linked.meta"
  mv "$dir/linked.meta" "$dir/home/state/rl42.meta"
  printf 'committed task work\n' > "$dir/wt/task.txt"
  git -C "$dir/wt" add task.txt
  git -C "$dir/wt" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm task-work
  head=$(git -C "$dir/wt" rev-parse HEAD)
  printf 'unfinished task work\n' >> "$dir/wt/task.txt"
  fetch_head=$(git -C "$dir/wt" rev-parse --git-path FETCH_HEAD)

  out=$(run_control "$dir" rl42 relaunch --note "continue from linked home"); rc=$?
  if [ "${FM_TEST_EVIDENCE:-0}" = 1 ]; then
    printf '# evidence begin: linked-home relaunch\n'
    printf '$ bin/fm-control.sh rl42 relaunch --note "continue from linked home"\n%s\nexit=%s\n' "$out" "$rc"
    printf 'worker HEAD before=%s after=%s\n' "$head" "$(git -C "$dir/wt" rev-parse HEAD)"
    printf 'saved task metadata:\n'; cat "$dir/home/state/rl42.meta"
    printf 'worker status:\n'; git -C "$dir/wt" status --short
    printf 'preserved task.txt:\n'; cat "$dir/wt/task.txt"
    if [ -e "$fetch_head" ]; then
      printf 'worker FETCH_HEAD:\n'; cat "$fetch_head"
    else
      printf 'worker FETCH_HEAD absent\n'
    fi
    printf '# evidence end\n'
  fi
  expect_code 0 "$rc" "a linked spawning home should relaunch its recorded copy"$'\n'"$out"
  [ "$(meta_field "$dir" rl42 worktree)" = "$dir/wt" ] || fail "relaunch replaced the recorded copy"
  [ "$(meta_field "$dir" rl42 project)" = "$dir/secondmate" ] || fail "relaunch replaced the linked spawning home"
  [ "$(git -C "$dir/wt" rev-parse HEAD)" = "$head" ] || fail "relaunch reset committed task work"
  assert_grep 'unfinished task work' "$dir/wt/task.txt" "relaunch discarded unfinished task work"
  [ ! -e "$fetch_head" ] || fail "relaunch fetched instead of preserving the recorded copy"
  pass "fm-control relaunch: a linked spawning home preserves committed and unfinished work in the recorded copy"
}

test_relaunch_preserves_durable_task_metadata() {
  local dir out rc
  dir=$(new_case durable-meta rl19)
  add_ship_task "$dir" rl19 claude
  {
    printf '%s\n' 'x_request=request-19'
    printf '%s\n' 'decisions_reviewed=1'
    printf '%s\n' 'pr=https://github.com/example/repo/pull/19'
    printf '%s\n' 'pr_head=0123456789012345678901234567890123456789'
  } >> "$dir/home/state/rl19.meta"
  fm_pr_poll_prepare "$dir/home/state" rl19 github \
    https://github.com/example/repo/pull/19 github.com example/repo 19 \
    "$ROOT/bin/fm-pr-poll.sh" \
    || fail "could not prepare the PR poll fixture for relaunch"
  fm_pr_poll_publish_prepared \
    || fail "could not publish the PR poll fixture for relaunch"
  fm_pr_poll_artifacts_valid "$dir/home/state" rl19 "$ROOT/bin/fm-pr-poll.sh" \
    || fail "the PR poll fixture did not authenticate before relaunch"

  out=$(run_control "$dir" rl19 relaunch --note "continuing review work"); rc=$?
  expect_code 0 "$rc" "relaunch should preserve durable metadata"$'\n'"$out"
  [ "$(meta_field "$dir" rl19 pr)" = "https://github.com/example/repo/pull/19" ] \
    || fail "the task PR must survive relaunch"
  [ "$(meta_field "$dir" rl19 pr_head)" = "0123456789012345678901234567890123456789" ] \
    || fail "the task PR head must survive relaunch"
  [ "$(meta_field "$dir" rl19 x_request)" = "request-19" ] \
    || fail "the task X request must survive relaunch"
  [ "$(meta_field "$dir" rl19 decisions_reviewed)" = 1 ] \
    || fail "the task decision state must survive relaunch"
  fm_pr_poll_artifacts_valid "$dir/home/state" rl19 "$ROOT/bin/fm-pr-poll.sh" \
    || fail "relaunch must keep an armed PR poll authenticated"
  pass "fm-control relaunch: an armed PR poll survives replacement launch publication"
}

# A relaunch restarts the required-skill proof window: the replacement session
# must prove its skill load afresh, an earlier session's proofs no longer count,
# and an earlier session that wrote other lines first cannot expire the window
# for the replacement.
test_relaunch_restarts_the_required_skill_proof_window() {
  local dir out rc id state status prior
  for prior in proven unproven; do
    id=rq-$prior
    dir=$(new_case "reqskill-$prior" "$id")
    add_ship_task "$dir" "$id" claude
    state="$dir/home/state"
    status="$state/$id.status"
    echo "required_skills=tdd" >> "$state/$id.meta"
    if [ "$prior" = proven ]; then
      {
        printf 'working [at=1]: skill-start tdd path=/s/tdd/SKILL.md route=red test first\n'
        printf 'working [at=2]: skill-shaped tdd: red test drove the first change\n'
      } > "$status"
    else
      printf 'working [at=1]: started work before proving the skill\n' > "$status"
    fi
    out=$(run_control "$dir" "$id" relaunch --note "continue"); rc=$?
    expect_code 0 "$rc" "a relaunch of a required-skill task should succeed"$'\n'"$out"
    [ "$(meta_field "$dir" "$id" required_skills)" = tdd ] || fail "the relaunch lost the required skills"
    fm_required_skills_task_done_refusal "$state" "$id" "$state/$id.meta" >/dev/null \
      && fail "($prior) a done was accepted before the relaunched session proved its skill"
    assert_equals ring "$(FM_TASK_INBOX_GRACE_SECS=0 fm_task_inbox_due_action "$state" "$id" | cut -d' ' -f1)" \
      "($prior) the relaunched session is not rung for its start proof"
    {
      printf 'working [at=3]: skill-start tdd path=/s/tdd/SKILL.md route=red test for the relaunch\n'
      printf 'working [at=4]: skill-shaped tdd: red test drove the relaunch fix\n'
    } >> "$status"
    out=$(fm_required_skills_task_done_refusal "$state" "$id" "$state/$id.meta") \
      || fail "($prior) the relaunched session's own proofs were refused: $out"
    mv "$state/$id.inbox/"*.msg "$state/$id.inbox/handled/" || fail "could not acknowledge the start-proof record"
    assert_equals quiet "$(FM_TASK_INBOX_GRACE_SECS=0 fm_task_inbox_due_action "$state" "$id" | cut -d' ' -f1)" \
      "($prior) a proven acknowledgement still rang after the relaunch"
  done
  pass "fm-control relaunch: the required-skill proof window restarts for the replacement session"
}

test_traced_relaunch_keeps_an_armed_pr_poll_authenticated() {
  local dir out rc
  dir=$(new_case traced-pr-poll rl52)
  add_ship_task "$dir" rl52 claude
  {
    printf '%s\n' 'pr=https://github.com/example/repo/pull/52'
    printf '%s\n' 'pr_head=0123456789012345678901234567890123456789'
    printf '%s\n' 'x_request=request-52'
  } >> "$dir/home/state/rl52.meta"
  printf '%s\n' "$$" > "$dir/home/state/.lock"
  printf '%s on\n' "$$" > "$dir/home/state/.trace-context-effective"
  fm_pr_poll_prepare "$dir/home/state" rl52 github \
    https://github.com/example/repo/pull/52 github.com example/repo 52 \
    "$ROOT/bin/fm-pr-poll.sh" \
    || fail "could not prepare the PR poll fixture for traced relaunch"
  fm_pr_poll_publish_prepared \
    || fail "could not publish the PR poll fixture for traced relaunch"
  fm_pr_poll_artifacts_valid "$dir/home/state" rl52 "$ROOT/bin/fm-pr-poll.sh" \
    || fail "the PR poll fixture did not authenticate before traced relaunch"

  out=$(run_control "$dir" rl52 relaunch --note "continuing traced review"); rc=$?
  expect_code 0 "$rc" "traced relaunch should succeed"$'\n'"$out"
  fm_trace_context_valid "$(meta_field "$dir" rl52 traceparent)" \
    || fail "traced relaunch must record the replacement trace carrier"
  [ "$(grep -c '^traceparent=' "$dir/home/state/rl52.meta")" = 1 ] \
    || fail "traced relaunch must leave exactly one trace carrier"
  [ "$(meta_field "$dir" rl52 x_request)" = request-52 ] \
    || fail "traced relaunch must keep the X request"
  fm_pr_poll_artifacts_valid "$dir/home/state" rl52 "$ROOT/bin/fm-pr-poll.sh" \
    || fail "traced relaunch must keep an armed PR poll authenticated"
  pass "fm-control relaunch: a traced replacement keeps an armed PR poll authenticated"
}

test_relaunch_serializes_concurrent_durable_metadata_publication() {
  local dir control_pid link_pid rc i=0 traceparent prepare launch_release waiting ready release
  dir=$(new_case metadata-race rl28)
  add_ship_task "$dir" rl28 claude
  printf '%s\n' "$$" > "$dir/home/state/.lock"
  printf '%s on\n' "$$" > "$dir/home/state/.trace-context-effective"
  make_mv_failure_stub "$dir"
  prepare="$dir/trace-prepare"
  launch_release="$dir/trace-release"
  waiting="$dir/meta-writer-waiting"
  ready="$dir/meta-writer-ready"
  release="$dir/meta-writer-release"
  FM_REAL_MV=$(command -v mv) \
    FM_FAKE_TRACE_PREPARE="$prepare" \
    FM_FAKE_TRACE_RELEASE="$launch_release" \
    run_control "$dir" rl28 relaunch --note "continue after publication" > "$dir/control.out" &
  control_pid=$!
  while [ ! -e "$prepare" ] && [ "$i" -lt 500 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$prepare" ] || {
    kill "$control_pid" 2>/dev/null || true
    wait "$control_pid" 2>/dev/null || true
    fail "relaunch did not reach trace delivery"
  }
  env PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_ROOT_OVERRIDE="$ROOT" \
    FM_REAL_MV="$(command -v mv)" \
    FM_FAKE_LOCK_WAITING="$waiting" \
    FM_FAKE_META_WRITER_TARGET="$dir/home/state/rl28.meta" \
    FM_FAKE_META_WRITER_READY="$ready" \
    FM_FAKE_META_WRITER_RELEASE="$release" \
    "$X_LINK" rl28 request-28 --carry-count 1 --carry-ts 1700000000 \
      --carry-platform x --carry-max 280 > "$dir/link.out" 2>&1 &
  link_pid=$!
  i=0
  while [ ! -e "$waiting" ] && [ "$i" -lt 500 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$waiting" ] && [ ! -e "$ready" ] || {
    : > "$launch_release"
    : > "$release"
    wait "$link_pid" 2>/dev/null || true
    wait "$control_pid" 2>/dev/null || true
    fail "a durable metadata writer was not blocked during relaunch delivery"
  }
  : > "$launch_release"
  i=0
  while [ ! -e "$ready" ] && [ "$i" -lt 500 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$ready" ] || {
    kill "$link_pid" "$control_pid" 2>/dev/null || true
    wait "$link_pid" 2>/dev/null || true
    wait "$control_pid" 2>/dev/null || true
    fail "durable metadata writer did not resume after relaunch delivery committed"
  }
  : > "$release"
  wait "$link_pid"; rc=$?
  expect_code 0 "$rc" "concurrent X metadata publication should serialize"$'\n'"$(cat "$dir/link.out")"
  wait "$control_pid"; rc=$?
  expect_code 0 "$rc" "relaunch should complete before serialized metadata publication"$'\n'"$(cat "$dir/control.out")"
  [ "$(meta_field "$dir" rl28 x_request)" = request-28 ] \
    || fail "relaunch erased metadata published concurrently through the X interface"
  [ "$(meta_field "$dir" rl28 x_followups)" = 1 ] \
    || fail "relaunch erased the concurrent follow-up count"
  traceparent=$(meta_field "$dir" rl28 traceparent)
  fm_trace_context_valid "$traceparent" \
    || fail "concurrent metadata publication erased the replacement's trace carrier"
  pass "fm-control relaunch: delivery and concurrent task metadata publication serialize"
}

test_disabled_relaunch_clears_prior_trace_context() {
  local dir out rc
  dir=$(new_case trace-off rl33)
  add_ship_task "$dir" rl33 claude
  printf '%s\n' 'traceparent=00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01' \
    >> "$dir/home/state/rl33.meta"
  printf '%s\n' "$$" > "$dir/home/state/.lock"
  printf '%s off\n' "$$" > "$dir/home/state/.trace-context-effective"

  out=$(run_control "$dir" rl33 relaunch --note "crossing trace boundary"); rc=$?
  expect_code 0 "$rc" "disabled relaunch should succeed"$'\n'"$out"
  [ -z "$(meta_field "$dir" rl33 traceparent)" ] \
    || fail "disabled relaunch must remove the prior trace carrier from metadata"
  grep -q '^unset TRACEPARENT; .*claude' "$dir/fake/literal" \
    || fail "disabled relaunch must clear the pane carrier before replacement launch"
  ! grep -q '^export TRACEPARENT=' "$dir/fake/literal" \
    || fail "disabled relaunch must not export a replacement trace carrier"
  pass "fm-control relaunch: disabling tracing clears metadata and pane context"
}

test_relaunch_appends_the_progress_note_to_the_instructions() {
  local dir out rc brief launch_brief first_line role_line task_line
  dir=$(new_case note rl2)
  add_ship_task "$dir" rl2 claude
  cp "$ROOT/AGENTS.md" "$dir/wt/AGENTS.md"
  out=$(run_control "$dir" rl2 relaunch --note "reproduced the crash in parser.go"); rc=$?
  expect_code 0 "$rc" "relaunch should succeed"$'\n'"$out"
  brief="$dir/home/data/rl2/brief.md"
  assert_grep "Exercise relaunch behavior for rl2." "$brief" "the original instructions must survive"
  assert_grep "## Progress note" "$brief" "the note should be a dated section in the instructions"
  assert_grep "reproduced the crash in parser.go" "$brief" "the note text should reach the replacement"
  assert_grep "reproduced the crash in parser.go" "$dir/home/state/rl2.control-relaunch.note" \
    "the note should also be preserved beside the transaction record"
  launch_brief="$dir/home/data/rl2/launch-brief.md"
  first_line=$(sed -n '1p' "$launch_brief")
  [ "$first_line" = '# Current worker role contract' ] ||
    fail "a Firstmate-worktree relaunch did not establish the crewmate identity first"
  role_line=$(grep -n '^# Current worker role contract$' "$launch_brief" | cut -d: -f1)
  task_line=$(grep -n '^# Task$' "$launch_brief" | head -1 | cut -d: -f1)
  [ "$role_line" -lt "$task_line" ] || fail "the relaunched worker identity followed its task content"
  assert_grep "$dir/home/state/rl2.inbox" "$launch_brief" \
    "the Firstmate-worktree relaunch omitted the worker's exact steering inbox"
  assert_grep 'do not reject it as another home' "$launch_brief" \
    "the Firstmate-worktree relaunch did not distinguish its inbox from cross-home state"
  pass "fm-control relaunch: progress and the Firstmate-worktree worker identity reach the replacement"
}

test_relaunch_note_inbox_listing_is_safe_on_empty_inbox() {
  local dir out rc brief cmd inbox shell_name status
  dir=$(new_case notelist rl2b)
  add_ship_task "$dir" rl2b claude
  out=$(run_control "$dir" rl2b relaunch --note "resume"); rc=$?
  expect_code 0 "$rc" "relaunch should succeed"$'\n'"$out"
  brief="$dir/home/data/rl2b/brief.md"
  # shellcheck disable=SC2016
  cmd=$(sed -n 's/^`\(find [^`]*\)`.*/\1/p' "$brief" | head -1)
  [ -n "$cmd" ] || fail "the progress note does not give a find-based inbox listing command"
  inbox="$dir/home/state/rl2b.inbox"
  for shell_name in bash zsh; do
    command -v "$shell_name" >/dev/null 2>&1 || continue
    rm -rf "$inbox"
    status=0
    out=$("$shell_name" -c "$cmd" 2>&1) || status=$?
    [ "$status" -eq 0 ] && [ -z "$out" ] || fail "$shell_name: absent inbox listing was not silent success (exit $status): $out"
    mkdir -p "$inbox"
    status=0
    out=$("$shell_name" -c "$cmd" 2>&1) || status=$?
    [ "$status" -eq 0 ] && [ -z "$out" ] || fail "$shell_name: empty inbox listing was not silent success (exit $status): $out"
    : > "$inbox/1000.msg"
    : > "$inbox/999.msg"
    out=$("$shell_name" -c "$cmd" 2>&1 | sed 's#.*/##' | tr '\n' ' ')
    [ "$out" = "999.msg 1000.msg " ] || fail "$shell_name: messages not listed in numeric order: $out"
  done
  pass "fm-control relaunch: the progress note's inbox listing is silent on an empty inbox"
}

test_relaunch_requires_a_note_for_a_ship_task() {
  local dir out rc before
  dir=$(new_case nonote rl3)
  add_ship_task "$dir" rl3 claude
  before=$(cat "$dir/home/data/rl3/brief.md")
  out=$(run_control "$dir" rl3 relaunch); rc=$?
  expect_code 1 "$rc" "a ship relaunch without a note should refuse"
  assert_contains "$out" "requires --note" "the refusal should name the missing note"
  [ "$(cat "$dir/home/data/rl3/brief.md")" = "$before" ] \
    || fail "a refused relaunch must not touch the instructions"
  [ -z "$(cat "$dir/fake/literal")" ] || fail "a refused relaunch must send nothing"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  pass "fm-control relaunch: a ship task refuses without the progress note its replacement needs"
}

# --- 2. harness switch -------------------------------------------------------

test_harness_switch_moves_the_record_and_clears_prior_wiring() {
  local dir out rc
  dir=$(new_case switch rl4)
  add_ship_task "$dir" rl4 claude
  # Wiring the previous claude incarnation left in the worktree.
  mkdir -p "$dir/wt/.claude"
  printf '{"hooks":{}}\n' > "$dir/wt/.claude/settings.local.json"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" rl4 relaunch --harness codex --note "switching runtime"); rc=$?
  expect_code 0 "$rc" "a harness switch should succeed"$'\n'"$out"
  assert_contains "$out" "harness=codex from=claude" "the outcome should name both harnesses"
  [ "$(meta_field "$dir" rl4 harness)" = codex ] || fail "the record should follow the switch"
  [ ! -e "$dir/wt/.claude/settings.local.json" ] \
    || fail "the previous harness's per-task wiring must be cleared on a switch"
  assert_grep "codex" "$dir/fake/literal" "the replacement launch should be the new harness"
  [ "$(journal_field "$dir" rl4 from_harness)" = claude ] || fail "the journal should record the origin harness"
  [ "$(journal_field "$dir" rl4 to_harness)" = codex ] || fail "the journal should record the target harness"
  pass "fm-control relaunch: switching harness is one ordinary relaunch, and the old wiring goes with the old agent"
}

test_refused_relaunch_onto_polytoken_keeps_the_project_hook_layer() {
  local dir out rc
  dir=$(new_case polytokenownhooks rl45)
  add_ship_task "$dir" rl45 claude
  # The project's own polytoken hook layer and a same-named facet, neither
  # generated by firstmate; the refused arm and its abort cleanup must keep both.
  mkdir -p "$dir/wt/.polytoken/facets"
  printf '[{"name":"project-own","event":"stop","handler":{"bash":"/bin/true"}}]\n' \
    > "$dir/wt/.polytoken/hooks.json"
  printf -- '---\nname: firstmate-worker\n---\nproject facet\n' \
    > "$dir/wt/.polytoken/facets/firstmate-worker.md"
  printf 'polytoken' > "$dir/fake/becomes"
  # Profile validation precedes the hook-layer refusal, so the fixture must
  # advertise its explicit pin without requiring a real Polytoken installation.
  cat > "$dir/fakebin/polytoken" <<'SH'
#!/usr/bin/env bash
case "$*" in
  'print models') printf '%s\n' 'zai/glm-5.3-flash' 'zai/glm-5.3-flash(low)' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$dir/fakebin/polytoken"
  out=$(run_control "$dir" rl45 relaunch --harness polytoken \
    --model zai/glm-5.3-flash --effort low --note "switching runtime"); rc=$?
  [ "$rc" -ne 0 ] || fail "a relaunch onto polytoken over a project hook layer must refuse"$'\n'"$out"
  assert_contains "$out" "not firstmate's to clobber" \
    "the refusal must come from the polytoken arm"$'\n'"$out"
  assert_contains "$(cat "$dir/wt/.polytoken/hooks.json" 2>/dev/null)" "project-own" \
    "an aborted relaunch must leave the project's own hook layer in place"
  assert_contains "$(cat "$dir/wt/.polytoken/facets/firstmate-worker.md" 2>/dev/null)" "project facet" \
    "an aborted relaunch must leave a facet it did not generate in place"
  [ "$(meta_field "$dir" rl45 harness)" = claude ] \
    || fail "a refused relaunch must keep the prior record"
  [ -z "$(cat "$dir/fake/literal")" ] || fail "a refused relaunch onto polytoken must send nothing"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch onto polytoken must not stop the agent"
  pass "fm-control relaunch: a refused relaunch onto polytoken keeps the project's own hook layer and the running agent"
}

test_refused_polytoken_profile_leaves_the_running_agent() {
  local dir out rc
  dir=$(new_case polytokenprofile rl47)
  add_ship_task "$dir" rl47 claude
  printf 'polytoken' > "$dir/fake/becomes"
  cat > "$dir/fakebin/polytoken" <<'SH'
#!/usr/bin/env bash
case "$*" in
  'print models') printf '%s\n' 'zai/glm-5.3-flash' 'zai/glm-5.3-flash(low)' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$dir/fakebin/polytoken"
  out=$(run_control "$dir" rl47 relaunch --harness polytoken --note "switching runtime"); rc=$?
  [ "$rc" -ne 0 ] || fail "a switch onto polytoken with default axes must refuse"$'\n'"$out"
  assert_contains "$out" "requires concrete --model and --effort" \
    "the refusal must name the missing worker profile"$'\n'"$out"
  out=$(run_control "$dir" rl47 relaunch --harness polytoken \
    --model zai/unlisted --effort low --note "switching runtime"); rc=$?
  [ "$rc" -ne 0 ] || fail "a switch onto an unlisted polytoken model must refuse"$'\n'"$out"
  assert_contains "$out" "is not listed by 'polytoken print models'" \
    "the refusal must come from the polytoken catalog"$'\n'"$out"
  [ -z "$(cat "$dir/fake/literal")" ] || fail "a refused polytoken profile must send nothing"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused polytoken profile must not stop the agent"
  [ "$(meta_field "$dir" rl47 harness)" = claude ] || fail "a refused polytoken profile must keep the prior record"
  [ ! -e "$dir/wt/.polytoken" ] || fail "a refused polytoken profile must write no wiring"
  pass "fm-control relaunch: a refused polytoken profile leaves the running agent untouched"
}

test_relaunch_off_opencode_removes_tracked_wiring() {
  local dir out
  dir=$(new_case opencodetracked rl78)
  add_ship_task "$dir" rl78 opencode
  mkdir -p "$dir/wt/.opencode/plugins"
  printf 'prior busy plugin\n' > "$dir/wt/.opencode/plugins/fm-busy-state.js"
  git -C "$dir/wt" add .opencode/plugins/fm-busy-state.js
  git -C "$dir/wt" -c user.email=t@t -c user.name=t commit -q -m "tracked prior wiring"
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl78 --relaunch --harness claude)
  assert_contains "$out" "spawned rl78 harness=claude" "the relaunch off opencode should complete"
  [ ! -e "$dir/wt/.opencode/plugins/fm-busy-state.js" ] \
    || fail "retiring opencode wiring must still remove tracked files as on main"
  pass "fm-spawn --relaunch: tracked opencode wiring is retired as on main"
}

test_relaunch_from_a_raw_polytoken_launch_keeps_the_project_layers() {
  local dir out
  dir=$(new_case polytokenrawprior rl46)
  add_ship_task "$dir" rl46 polytoken
  # A raw-launched polytoken task never had firstmate wiring, so the tracked
  # project hook layer and an untracked facet it did not generate both belong
  # to the project and must outlive the prior-wiring retirement.
  mkdir -p "$dir/wt/.polytoken/facets"
  printf '[{"name":"project-own","event":"stop","handler":{"bash":"/bin/true"}}]\n' \
    > "$dir/wt/.polytoken/hooks.json"
  git -C "$dir/wt" add .polytoken/hooks.json
  git -C "$dir/wt" -c user.email=t@t -c user.name=t commit -q -m "project hook layer"
  printf -- '---\nname: firstmate-worker\n---\nproject facet\n' \
    > "$dir/wt/.polytoken/facets/firstmate-worker.md"
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl46 --relaunch --harness claude)
  assert_contains "$out" "spawned rl46 harness=claude" "the relaunch off polytoken should complete"
  assert_contains "$(cat "$dir/wt/.polytoken/hooks.json" 2>/dev/null)" "project-own" \
    "retiring the prior polytoken wiring must keep the project's tracked hook layer"
  assert_contains "$(cat "$dir/wt/.polytoken/facets/firstmate-worker.md" 2>/dev/null)" "project facet" \
    "retiring the prior polytoken wiring must keep a facet firstmate did not generate"
  [ -z "$(git -C "$dir/wt" status --porcelain -- .polytoken/hooks.json)" ] \
    || fail "the tracked project hook layer must be left unmodified"
  pass "fm-spawn --relaunch: retiring a raw polytoken launch's wiring keeps the project's own layers"
}

test_harness_switch_does_not_carry_the_old_profile_axes() {
  local dir out rc
  dir=$(new_case profile rl5)
  add_ship_task "$dir" rl5 claude
  sed 's/^model=default$/model=opus/; s/^effort=default$/effort=xhigh/' \
    "$dir/home/state/rl5.meta" > "$dir/home/state/rl5.meta.tmp"
  mv "$dir/home/state/rl5.meta.tmp" "$dir/home/state/rl5.meta"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" rl5 relaunch --harness codex --note "switching runtime"); rc=$?
  expect_code 0 "$rc" "a harness switch should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" rl5 model)" = default ] \
    || fail "a model chosen for the old harness must not carry to a different one"
  [ "$(meta_field "$dir" rl5 effort)" = default ] \
    || fail "an effort chosen for the old harness must not carry to a different one"
  pass "fm-control relaunch: a harness switch resets model and effort unless they are named too"
}

test_harness_switch_resolves_a_prefixed_recorded_harness() {
  local dir out rc auth
  dir=$(new_case prefixcontrol rl32)
  add_ship_task "$dir" rl32 grok-2
  printf 'grok-2' > "$dir/fake/command"
  mkdir -p "$dir/grokhome/hooks/fm-turn-end.d"
  printf 'fm.abcdefabcdef\n' > "$dir/home/state/rl32.grok-turnend-token"
  auth="$dir/grokhome/hooks/fm-turn-end.d/fm.abcdefabcdef"
  printf '%s\n' "$dir/home/state/rl32.turn-ended" > "$auth"
  printf 'token=fm.abcdefabcdef\n' > "$dir/wt/.fm-grok-turnend"

  out=$(run_control "$dir" rl32 relaunch --harness claude --note "switching runtime"); rc=$?
  expect_code 0 "$rc" "relaunch should resolve a prefixed recorded harness"$'\n'"$out"
  [ "$(sed -n '1p' "$dir/fake/literal")" = /exit ] \
    || fail "relaunch should stop a grok-prefixed task with grok's exit command"
  [ "$(meta_field "$dir" rl32 harness)" = claude ] \
    || fail "relaunch should publish the explicitly selected replacement harness"
  [ "$(journal_field "$dir" rl32 from_harness)" = grok-2 ] \
    || fail "relaunch should retain the recorded harness basename in its provenance"
  assert_contains "$out" "harness=claude from=grok-2" \
    "relaunch should report the recorded-to-selected harness transition"
  [ ! -e "$auth" ] && [ ! -e "$dir/home/state/rl32.grok-turnend-token" ] \
    && [ ! -e "$dir/wt/.fm-grok-turnend" ] \
    || fail "relaunch should retire wiring owned by the prefixed prior harness"
  pass "fm-control relaunch: a prefixed recorded harness can switch adapters transactionally"
}

test_prefixed_recorded_harness_requires_explicit_replacement() {
  local dir out rc meta brief
  dir=$(new_case prefixrefuse rl34)
  add_ship_task "$dir" rl34 grok-2
  printf 'grok-2' > "$dir/fake/command"
  meta="$dir/home/state/rl34.meta"
  brief="$dir/home/data/rl34/brief.md"
  cp "$meta" "$dir/meta.before"
  cp "$brief" "$dir/brief.before"

  out=$(run_control "$dir" rl34 relaunch --note "continue safely"); rc=$?
  expect_code 1 "$rc" "implicit relaunch from a prefixed command should refuse"
  assert_contains "$out" "original launch command cannot be reconstructed from its recorded basename" \
    "the refusal should name the missing launch identity"
  assert_contains "$out" "would substitute the canonical adapter 'grok'" \
    "the refusal should name the unsafe substitution"
  assert_contains "$out" "Pass an explicit --harness" \
    "the refusal should name the deliberate replacement path"
  cmp -s "$meta" "$dir/meta.before" \
    || fail "a refused prefixed relaunch must leave metadata byte-identical"
  cmp -s "$brief" "$dir/brief.before" \
    || fail "a refused prefixed relaunch must leave instructions byte-identical"
  [ "$(cat "$dir/fake/command")" = grok-2 ] \
    || fail "a refused prefixed relaunch must leave the original agent alive"
  [ -z "$(cat "$dir/fake/literal")" ] && [ -z "$(cat "$dir/fake/keys")" ] \
    || fail "a refused prefixed relaunch must deliver no lifecycle input"
  [ ! -e "$dir/home/state/rl34.control-relaunch" ] \
    || fail "a refused prefixed relaunch must not create a durable journal"
  pass "fm-control relaunch: a prefixed command requires an explicit replacement harness"
}

test_same_harness_relaunch_keeps_the_profile_axes() {
  local dir out rc
  dir=$(new_case keepprofile rl6)
  add_ship_task "$dir" rl6 claude
  sed 's/^model=default$/model=opus/; s/^effort=default$/effort=high/' \
    "$dir/home/state/rl6.meta" > "$dir/home/state/rl6.meta.tmp"
  mv "$dir/home/state/rl6.meta.tmp" "$dir/home/state/rl6.meta"
  out=$(run_control "$dir" rl6 relaunch --note "same runtime"); rc=$?
  expect_code 0 "$rc" "a same-harness relaunch should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" rl6 model)" = opus ] || fail "the model should carry across a same-harness relaunch"
  [ "$(meta_field "$dir" rl6 effort)" = high ] || fail "the effort should carry across a same-harness relaunch"
  pass "fm-control relaunch: a same-harness relaunch keeps the profile axes it was running with"
}

test_worker_omp_profile_survives_relaunch_and_refuses_before_stop() {
  local dir out rc kind id
  for kind in ship scout; do
    id=omp-profile-$kind
    dir=$(new_case "$id" "$id")
    add_ship_task "$dir" "$id" omp
    if [ "$kind" = scout ]; then
      sed 's/kind=ship/kind=scout/' "$dir/home/state/$id.meta" > "$dir/meta.tmp"
      mv "$dir/meta.tmp" "$dir/home/state/$id.meta"
    fi
    printf 'omp_profile=reviewer\n' >> "$dir/home/state/$id.meta"
    printf omp > "$dir/fake/command"
    printf omp > "$dir/fake/becomes"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/fakebin/omp"
    chmod +x "$dir/fakebin/omp"
    out=$(run_control "$dir" "$id" relaunch --note 'keep the profile'); rc=$?
    expect_code 0 "$rc" "an omp $kind relaunch must succeed: $out"
    [ "$(meta_field "$dir" "$id" omp_profile)" = reviewer ] || fail "relaunch lost the $kind profile"
    assert_contains "$(cat "$dir/fake/literal")" "--profile 'reviewer'" "relaunch did not use the recorded $kind profile"
    : > "$dir/fake/literal"
    sed 's/omp_profile=reviewer/omp_profile=INVALID/' "$dir/home/state/$id.meta" > "$dir/meta.tmp"
    mv "$dir/meta.tmp" "$dir/home/state/$id.meta"
    out=$(run_control "$dir" "$id" relaunch --note 'must not stop'); rc=$?
    expect_code 1 "$rc" "a malformed recorded $kind profile must refuse: $out"
    [ ! -s "$dir/fake/literal" ] || fail "a malformed profile stopped the live $kind agent"
    sed 's/omp_profile=INVALID/omp_profile=/' "$dir/home/state/$id.meta" > "$dir/meta.tmp"
    mv "$dir/meta.tmp" "$dir/home/state/$id.meta"
    out=$(run_control "$dir" "$id" relaunch --note 'empty pin must not fall back'); rc=$?
    expect_code 1 "$rc" "an empty recorded profile must refuse: $out"
    [ ! -s "$dir/fake/literal" ] || fail 'an empty recorded profile stopped the live agent'
    sed 's/^omp_profile=$/omp_profile=reviewer/' "$dir/home/state/$id.meta" > "$dir/meta.tmp"
    mv "$dir/meta.tmp" "$dir/home/state/$id.meta"
    printf zsh > "$dir/fake/command"
    out=$(run_spawn "$dir" "$id" --relaunch --omp-profile other); rc=$?
    expect_code 1 "$rc" "relaunch must refuse a profile override: $out"
    assert_contains "$out" 'recorded omp profile' 'override refusal must explain the recorded pin'
    out=$(run_spawn "$dir" "$id" --relaunch); rc=$?
    expect_code 0 "$rc" "direct relaunch must reuse the pin: $out"
    [ "$(meta_field "$dir" "$id" omp_profile)" = reviewer ] || fail 'direct relaunch lost the pin'
    printf zsh > "$dir/fake/command"
    : > "$dir/fake/literal"
    out=$(run_spawn "$dir" "$id" --relaunch --harness claude); rc=$?
    expect_code 0 "$rc" "switching away must clear the pin: $out"
    [ -z "$(meta_field "$dir" "$id" omp_profile)" ] || fail 'switching harness retained an omp pin'
    assert_not_contains "$(cat "$dir/fake/literal")" '--profile' 'foreign launch received an omp flag'
  done
  pass "worker omp profiles survive relaunch and malformed records refuse before stop"
}

test_native_ultra_relaunch_preserves_profile_and_rejects_before_stop() {
  local dir out rc id=rl-ultra
  dir=$(new_case native-ultra "$id")
  add_ship_task "$dir" "$id" pi
  printf pi > "$dir/fake/command"
  printf pi > "$dir/fake/becomes"
  printf '#!/usr/bin/env bash\nprintf "Options: --tui-mode\\n"\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"
  sed 's|^model=default$|model=codex-native/gpt-6-astra|; s/^effort=default$/effort=ultra/' \
    "$dir/home/state/$id.meta" > "$dir/home/state/$id.meta.tmp"
  mv "$dir/home/state/$id.meta.tmp" "$dir/home/state/$id.meta"
  out=$(run_control "$dir" "$id" relaunch --model openai-codex/gpt-6-astra --note "invalid native effort transfer"); rc=$?
  expect_code 1 "$rc" "Ultra transferred to ordinary Pi"
  assert_contains "$out" "ultra effort requires pi or pi-signed" "model-aware relaunch refusal missing"
  [ "$(cat "$dir/fake/command")" = pi ] || fail "invalid Ultra relaunch stopped the running agent"
  [ ! -s "$dir/fake/literal" ] || fail "invalid Ultra relaunch sent lifecycle input"
  out=$(run_control "$dir" "$id" relaunch --note "preserve explicit native effort"); rc=$?
  expect_code 0 "$rc" "native Ultra relaunch failed: $out"
  [ "$(meta_field "$dir" "$id" effort)" = ultra ] || fail "relaunch lost Ultra metadata"
  [ "$(meta_field "$dir" "$id" model)" = codex-native/gpt-6-astra ] || fail "relaunch lost native model"
  assert_contains "$(cat "$dir/fake/literal")" "--codex-effort 'ultra'" "relaunch lost native flag"
  assert_not_contains "$(cat "$dir/fake/literal")" "--thinking 'ultra'" "relaunch used an invalid Pi level"
  pass "native Ultra relaunch preserves its profile and rejects an unsupported model before stopping"
}

# A fake claude that answers `claude auth status` the way the real runner
# does: signed in only when the selected config root holds a stored login.
make_claude_auth_stub() {  # <case-dir>
  cat > "$1/fakebin/claude" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = auth ] && [ "${2:-}" = status ] || exit 0
[ -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json" ]
SH
  chmod +x "$1/fakebin/claude"
}

test_signed_out_worker_account_pin_refuses_before_stop() {
  local dir out rc id=rl-acct-out
  dir=$(new_case acct-out "$id")
  add_ship_task "$dir" "$id" claude
  make_claude_auth_stub "$dir"
  mkdir -p "$dir/home/config" "$dir/work"
  printf '%s\n' "$dir/work" > "$dir/home/config/claude-account"
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(run_control "$dir" "$id" relaunch --note "account signed out"); rc=$?
  expect_code 1 "$rc" "a relaunch under a signed-out account pin must refuse"
  assert_contains "$out" "config/claude-account pins Claude workers to $dir/work, which is not signed in" \
    "the refusal should name the pin and the signed-out root"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a signed-out pin must refuse before the running agent stops"
  [ ! -s "$dir/fake/literal" ] || fail "a signed-out pin must refuse before any lifecycle input is sent"
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "a refused relaunch must leave the task record untouched"
  pass "fm-control relaunch: a signed-out worker account pin refuses before the old agent stops"
}

test_worker_account_pin_follows_the_relaunch() {
  local dir out rc id=rl-acct
  dir=$(new_case acct "$id")
  add_ship_task "$dir" "$id" claude
  make_claude_auth_stub "$dir"
  mkdir -p "$dir/home/config" "$dir/work"
  : > "$dir/work/.credentials.json"
  printf '%s\n' "$dir/work" > "$dir/home/config/claude-account"
  out=$(run_control "$dir" "$id" relaunch --note "pinned account"); rc=$?
  expect_code 0 "$rc" "a relaunch under a signed-in account pin should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" "$id" account)" = "$dir/work" ] || fail "the relaunched record should carry the pinned account"
  assert_contains "$(cat "$dir/fake/literal")" "CLAUDE_CONFIG_DIR='$dir/work'" \
    "the replacement should launch under the pinned root"
  rm "$dir/home/config/claude-account"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" relaunch --note "pin removed"); rc=$?
  expect_code 0 "$rc" "a relaunch after the pin is removed should succeed"$'\n'"$out"
  assert_no_grep "account=" "$dir/home/state/$id.meta" "a relaunch without a pin must drop the previous account from the record"
  assert_not_contains "$(cat "$dir/fake/literal")" "CLAUDE_CONFIG_DIR=" \
    "an unpinned replacement must launch exactly as before"
  pass "fm-control relaunch: the replacement follows the home's current worker account pin"
}

test_secondmate_account_pin_follows_relaunch_and_refuses_before_stop() {
  local dir out rc id=rl-sm-acct harness file variable pin
  for harness in claude pi; do
    dir=$(new_case "sm-account-$harness" "$id")
    add_ship_task "$dir" "$id" "$harness"
    make_claude_auth_stub "$dir"
    cat > "$dir/fakebin/pi" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  --help) printf 'Options: --tui-mode\n' ;;
  auth)
    if grep -qx "$4" "$PI_CODING_AGENT_DIR/signed-in" 2>/dev/null; then
      printf '{"status":"ready"}\n'
    else
      printf '{"status":"not_ready","reason":"credentials_not_configured"}\n'
      exit 1
    fi ;;
esac
SH
    chmod +x "$dir/fakebin/pi"
    file=claude-account; variable=CLAUDE_CONFIG_DIR
    if [ "$harness" = pi ]; then file=pi-account; variable=PI_CODING_AGENT_DIR; fi
    printf '%s' "$harness" > "$dir/fake/command"
    printf '%s' "$harness" > "$dir/fake/becomes"
    mkdir -p "$dir/wt/state" "$dir/wt/data" "$dir/wt/bin" \
      "$dir/home/config/secondmate-accounts/$id" "$dir/primary" "$dir/mate" "$dir/new-mate"
    printf '%s\n' "$id" > "$dir/wt/.fm-secondmate-home"
    printf '# agents\n' > "$dir/wt/AGENTS.md"
    printf '# charter\n' > "$dir/wt/data/charter.md"
    printf '%s openai-codex/gpt-5.5\n' "$harness" > "$dir/home/config/secondmate-harness"
    {
      printf 'window=fmses:fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
      printf 'worktree=%s\nproject=%s\nhome=%s\n' "$dir/wt" "$dir/wt" "$dir/wt"
      printf 'harness=%s\nkind=secondmate\nmode=secondmate\nyolo=off\nmodel=default\neffort=default\n' "$harness"
    } > "$dir/home/state/$id.meta"
    : > "$dir/primary/.credentials.json"
    : > "$dir/mate/.credentials.json"
    : > "$dir/new-mate/.credentials.json"
    printf 'openai-codex\n' > "$dir/primary/signed-in"
    printf 'openai-codex\n' > "$dir/mate/signed-in"
    printf 'openai-codex\n' > "$dir/new-mate/signed-in"
    printf '%s\n' "$dir/primary" > "$dir/home/config/$file"
    [ "$harness" = claude ] || printf 'openai-codex\n' >> "$dir/home/config/$file"
    pin="$dir/home/config/secondmate-accounts/$id/$file"
    printf '%s\n' "$dir/mate" > "$pin"
    [ "$harness" = claude ] || printf 'openai-codex\n' >> "$pin"
    out=$(run_control "$dir" "$id" relaunch); rc=$?
    expect_code 0 "$rc" "the secondmate should relaunch on its $harness pin: $out"
    assert_contains "$(cat "$dir/fake/literal")" "$variable='$dir/mate'" "the replacement must use the mate's pin"
    [ "$(meta_field "$dir" "$id" account)" = "$dir/mate" ] || fail "the record must name the mate's account"
    printf '%s\n' "$dir/new-mate" > "$pin"
    [ "$harness" = claude ] || printf 'openai-codex\n' >> "$pin"
    : > "$dir/fake/literal"
    out=$(run_control "$dir" "$id" relaunch); rc=$?
    expect_code 0 "$rc" "a changed durable pin should govern relaunch: $out"
    assert_contains "$(cat "$dir/fake/literal")" "$variable='$dir/new-mate'" "relaunch must not reuse the old recorded account"
    rm "$dir/new-mate/.credentials.json" "$dir/new-mate/signed-in"
    cp "$dir/home/state/$id.meta" "$dir/meta-before"
    : > "$dir/fake/literal"
    out=$(run_control "$dir" "$id" relaunch); rc=$?
    expect_code 1 "$rc" "a signed-out mate account must refuse before stop"
    assert_contains "$out" "$pin" "the refusal must name the mate setting"
    assert_contains "$out" 'not signed in' "the refusal must name the reason"
    [ "$(cat "$dir/fake/command")" = "$harness" ] || fail "the running mate must remain alive"
    [ ! -s "$dir/fake/literal" ] || fail "the refused relaunch must send no lifecycle input"
    cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "the refused relaunch must preserve metadata"
    rm "$pin"
    out=$(run_control "$dir" "$id" relaunch); rc=$?
    expect_code 0 "$rc" "removing the mate pin should restore the primary's pin: $out"
    assert_contains "$(cat "$dir/fake/literal")" "$variable='$dir/primary'" "an absent mate setting must restore the primary's pin"
  done
  pass "fm-control relaunch: mate pins are re-read for Claude and Pi, and unusable pins refuse before stopping the agent"
}

test_pi_exclude_tools_follow_the_relaunch() {
  local dir out rc id=rl-pi-excl
  dir=$(new_case pi-exclude "$id")
  add_ship_task "$dir" "$id" pi
  printf pi > "$dir/fake/command"
  printf pi > "$dir/fake/becomes"
  printf '#!/usr/bin/env bash\nprintf "Options: --tui-mode\\n"\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"
  mkdir -p "$dir/home/config"
  printf '%s\n' '# hide writes' 'mcp__srv__writeTool' 'mcp__srv__adminTool' > "$dir/home/config/crew-exclude-tools"
  out=$(run_control "$dir" "$id" relaunch --note "keep exclusions"); rc=$?
  expect_code 0 "$rc" "a Pi relaunch with exclusions should succeed"$'\n'"$out"
  assert_contains "$(cat "$dir/fake/literal")" "--exclude-tools 'mcp__srv__writeTool,mcp__srv__adminTool'" \
    "the relaunched Pi worker must keep the home's tool exclusions"
  rm "$dir/home/config/crew-exclude-tools"
  : > "$dir/fake/literal"
  printf pi > "$dir/fake/command"
  out=$(run_control "$dir" "$id" relaunch --note "exclusions removed"); rc=$?
  expect_code 0 "$rc" "a Pi relaunch after the file is removed should succeed"$'\n'"$out"
  assert_not_contains "$(cat "$dir/fake/literal")" "--exclude-tools" \
    "a relaunch without the file must launch with no exclusions"
  pass "fm-control relaunch: a Pi replacement keeps the home's tool exclusions"
}

# fm-spawn refuses a non-ship workflow opener the target adapter has no
# verified form for, so fm-control must refuse it before stopping the agent.
test_workflow_scout_onto_unverified_skill_form_refuses_before_stop() {
  local dir out rc id=rl-skill-refuse
  dir=$(new_case skill-refuse "$id")
  add_ship_task "$dir" "$id" claude
  sed -i.bak -e 's/^kind=ship$/kind=scout/' -e '/^mode=/d' -e '/^yolo=/d' "$dir/home/state/$id.meta"
  rm -f "$dir/home/state/$id.meta.bak"
  { printf '/grilling\n\n'; cat "$dir/home/data/$id/brief.md"; } > "$dir/brief.next"
  mv "$dir/brief.next" "$dir/home/data/$id/brief.md"
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(run_control "$dir" "$id" relaunch --harness opencode --note "switch runtime"); rc=$?
  expect_code 1 "$rc" "a workflow scout relaunch onto an adapter without a verified skill form must refuse"
  assert_contains "$out" "no verified invocation for the /grilling workflow" "refusal must name the workflow skill"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "the refusal stopped the running agent"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch sent lifecycle input"
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "a refused relaunch must leave the task record untouched"
  pass "fm-control relaunch: a workflow scout onto an adapter without a verified skill form refuses before the agent stops"
}

test_exclude_tools_refusals_happen_before_the_agent_stops() {
  local dir out rc id=rl-excl-refuse
  dir=$(new_case excl-refuse "$id")
  add_ship_task "$dir" "$id" pi
  printf pi > "$dir/fake/command"
  printf pi > "$dir/fake/becomes"
  printf '#!/usr/bin/env bash\nprintf "Options: --tui-mode\\n"\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"
  mkdir -p "$dir/home/config"
  printf '%s\n' 'two words' > "$dir/home/config/crew-exclude-tools"
  out=$(run_control "$dir" "$id" relaunch --note "bad list"); rc=$?
  expect_code 1 "$rc" "a malformed exclusion list must refuse the relaunch"
  assert_contains "$out" "config/crew-exclude-tools has a malformed entry" "refusal must name the entry"
  [ "$(cat "$dir/fake/command")" = pi ] || fail "a malformed exclusion list stopped the running agent"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch sent lifecycle input"
  printf '%s\n' 'mcp__srv__writeTool' > "$dir/home/config/crew-exclude-tools"
  out=$(run_control "$dir" "$id" relaunch --harness codex --note "switch runtime"); rc=$?
  expect_code 1 "$rc" "relaunching onto a runtime that cannot hide tools must refuse"
  assert_contains "$out" "config/crew-exclude-tools" "refusal must name the config file"
  [ "$(cat "$dir/fake/command")" = pi ] || fail "an unhonorable exclusion list stopped the running agent"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch sent lifecycle input"
  pass "fm-control relaunch: exclusion-list refusals happen before the running agent stops"
}

test_explicit_model_wins_over_the_recorded_one() {
  local dir out rc
  dir=$(new_case explicit rl7)
  add_ship_task "$dir" rl7 claude
  out=$(run_control "$dir" rl7 relaunch --model sonnet --effort low --note "dialling down"); rc=$?
  expect_code 0 "$rc" "relaunch with explicit axes should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" rl7 model)" = sonnet ] || fail "an explicit model should be recorded"
  [ "$(meta_field "$dir" rl7 effort)" = low ] || fail "an explicit effort should be recorded"
  pass "fm-control relaunch: explicit model and effort win over the recorded ones"
}

test_relaunch_onto_an_unverified_harness_is_refused() {
  local dir out rc
  dir=$(new_case badharness rl8)
  add_ship_task "$dir" rl8 claude
  out=$(run_control "$dir" rl8 relaunch --harness someagent --note "x"); rc=$?
  expect_code 1 "$rc" "an unverified target harness should refuse"
  assert_contains "$out" "not a verified harness" "the refusal should name the unverified adapter"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  pass "fm-control relaunch: refuses to relaunch onto an adapter with no verified mechanics"
}

test_prior_harness_turnend_registry_entry_is_cleared() {
  local dir auth
  dir=$(new_case grokauth rl9)
  add_ship_task "$dir" rl9 grok
  mkdir -p "$dir/grokhome/hooks/fm-turn-end.d"
  printf 'fm.abcdefabcdef\n' > "$dir/home/state/rl9.grok-turnend-token"
  auth="$dir/grokhome/hooks/fm-turn-end.d/fm.abcdefabcdef"
  printf '%s\n' "$dir/home/state/rl9.turn-ended" > "$auth"
  printf 'grok' > "$dir/fake/command"
  printf 'grok' > "$dir/fake/becomes"
  run_control "$dir" rl9 relaunch --note "restart on the same runtime" >/dev/null
  [ ! -e "$auth" ] \
    || fail "the previous incarnation's turn-end registry entry must not outlive it"
  pass "fm-control relaunch: the retired incarnation's global turn-end token is revoked"
}

test_wiring_removal_failure_refuses_before_replacement_arm() {
  local dir hook out rc real_rm
  dir=$(new_case wiring-failure rl29)
  add_ship_task "$dir" rl29 claude
  hook="$dir/wt/.claude/settings.local.json"
  mkdir -p "${hook%/*}"
  printf '{}\n' > "$hook"
  real_rm=$(command -v rm)
  make_rm_failure_stub "$dir"
  out=$(FM_REAL_RM="$real_rm" FM_FAKE_RM_FAIL_PATH="$hook" \
    run_control "$dir" rl29 relaunch --note "retry after wiring cleanup"); rc=$?
  expect_code 1 "$rc" "an undeletable prior hook must fail closed"$'\n'"$out"
  assert_contains "$out" "could not retire claude wiring" \
    "the failure should identify prior wiring cleanup"
  [ -e "$hook" ] || fail "the fixture should retain the undeletable prior hook"
  assert_no_grep "Firstmate operational input waiting: read" "$dir/fake/literal" \
    "replacement launch must not be armed after wiring cleanup fails"
  [ "$(journal_field "$dir" rl29 phase)" = failed:launching ] \
    || fail "the transaction should record the partial launch failure"
  [ "$(journal_field "$dir" rl29 rollback)" = prior-record-kept ] \
    || fail "unpublished rollback should retain the live durable record"
  pass "fm-control relaunch: wiring cleanup failure refuses replacement arming"
}

test_turnend_auth_paths_are_owned_by_the_control_adapter() {
  local dir state grok_path kimi_path token_path
  dir=$(fm_test_tmproot fm-control-auth)
  state="$dir/state"
  mkdir -p "$state"
  printf 'fm.111111111111\n' > "$state/x.grok-turnend-token"
  printf 'fm.222222222222\n' > "$state/x.kimi-turnend-token"
  token_path=$(fm_control_harness_turnend_token_path grok "$state" x)
  [ "$token_path" = "$state/x.grok-turnend-token" ] \
    || fail "the grok token path should be computed without reading it"
  grok_path=$(GROK_HOME="$dir/gh" fm_control_harness_turnend_auth_path grok fm.111111111111)
  [ "$grok_path" = "$dir/gh/hooks/fm-turn-end.d/fm.111111111111" ] \
    || fail "grok's registry path should resolve under GROK_HOME, got '$grok_path'"
  kimi_path=$(HOME="$dir/kh" fm_control_harness_turnend_auth_path kimi fm.222222222222)
  [ "$kimi_path" = "$dir/kh/.kimi-code/fm-turn-end.d/fm.222222222222" ] \
    || fail "kimi's registry path should resolve under the home store, got '$kimi_path'"
  grok_path=$(GROK_HOME="$dir/gh" fm_control_harness_turnend_auth_path grok 'not a token/../..')
  [ -z "$grok_path" ] || fail "a malformed token must resolve to no path, got '$grok_path'"
  pass "fm-control-lib: one owner resolves each harness's turn-end registry entry, and refuses a malformed token"
}

test_secondmate_relaunch_picks_up_the_configured_harness_pin() {
  local dir home out rc
  dir=$(new_case smpin sm3)
  home="$dir/home"
  mkdir -p "$home/config"
  printf 'codex some-model high\n' > "$home/config/secondmate-harness"
  mkdir -p "$home/data/sm3"
  printf '# secondmate brief\n' > "$home/data/sm3/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'sm3\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  {
    echo "window=fmses:fm-sm3"
    echo "endpoint_task_id=sm3"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
  } > "$home/state/sm3.meta"
  printf '%s\n' "fm-sm3" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" sm3 relaunch); rc=$?
  expect_code 0 "$rc" "a configured secondmate harness should relaunch"$'\n'"$out"
  [ "$(journal_field "$dir" sm3 to_harness)" = codex ] \
    || fail "a secondmate relaunch should pick up the configured harness pin, got '$(journal_field "$dir" sm3 to_harness)'"
  [ "$(journal_field "$dir" sm3 to_model)" = some-model ] \
    || fail "the configured model token should come with the pin"
  [ "$(journal_field "$dir" sm3 to_effort)" = high ] \
    || fail "the configured effort token should come with the pin"
  assert_not_contains "$out" "not a verified harness" "codex is a verified harness"
  pass "fm-control relaunch: a secondmate relaunch re-resolves its durable configured harness pin"
}

# The relaunch half of the opt-in scope: a pin file that declares no
# "mate <id>:" line is read exactly as it was before that grammar existed, so a
# second default line and a fourth token must not stop the relaunch. The mate
# still lands on the first line's runtime.
test_secondmate_relaunch_with_a_legacy_pin_file_uses_the_first_line() {
  local dir home out rc
  dir=$(new_case smlegacy sml2)
  home="$dir/home"
  mkdir -p "$home/config" "$home/data/sml2"
  printf 'codex some-model high extra\ngrok other-model low\n' > "$home/config/secondmate-harness"
  printf '# secondmate brief\n' > "$home/data/sml2/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'sml2\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  {
    echo "window=fmses:fm-sml2"
    echo "endpoint_task_id=sml2"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
  } > "$home/state/sml2.meta"
  printf '%s\n' "fm-sml2" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" sml2 relaunch); rc=$?
  expect_code 0 "$rc" "a legacy pin file must not refuse a secondmate relaunch"$'\n'"$out"
  [ "$(journal_field "$dir" sml2 to_harness)" = codex ] \
    || fail "the relaunch should take the first line's harness, got '$(journal_field "$dir" sml2 to_harness)'"
  [ "$(journal_field "$dir" sml2 to_model)" = some-model ] \
    || fail "the relaunch should take the first line's model token, got '$(journal_field "$dir" sml2 to_model)'"
  [ "$(journal_field "$dir" sml2 to_effort)" = high ] \
    || fail "the relaunch should take the first line's effort token, got '$(journal_field "$dir" sml2 to_effort)'"
  pass "fm-control relaunch: a legacy secondmate pin file still relaunches the mate onto its first line"
}

test_secondmate_claude_relaunch_keeps_local_settings() {
  local dir home prior settings out rc
  dir=$(new_case smlocal sml)
  home="$dir/home"
  mkdir -p "$home/config" "$home/data/sml"
  printf 'codex\n' > "$home/config/secondmate-harness"
  printf '# secondmate brief\n' > "$home/data/sml/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-local-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin" "$dir/smhome/.claude"
  printf 'sml\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  prior='{"permissions":{"allow":["Bash(echo hi)"]}}'
  printf '%s\n' "$prior" > "$dir/smhome/.claude/settings.local.json"
  printf '%s\n' '{"feedbackDrafts":"on"}' > "$home/state/sml.claude-settings.json"
  printf 'gen=retired\n' > "$dir/smhome/.fm-busy-stop"
  {
    echo "window=fmses:fm-sml"
    echo "endpoint_task_id=sml"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
  } > "$home/state/sml.meta"
  printf '%s\n' "fm-sml" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" sml relaunch); rc=$?
  expect_code 0 "$rc" "a claude secondmate relaunch should retire wiring without touching local settings"$'\n'"$out"
  settings="$dir/smhome/.claude/settings.local.json"
  [ "$(cat "$settings")" = "$prior" ] \
    || fail "relaunch rewrote the mate home's settings.local.json"
  [ ! -e "$home/state/sml.claude-settings.json" ] \
    || fail "relaunch left the retired claude settings file in place"
  [ ! -e "$dir/smhome/.fm-busy-stop" ] \
    || fail "relaunch left the retired Stop pointer in the mate home"
  pass "fm-control relaunch: a claude secondmate keeps settings.local.json and retires the state settings file and the Stop pointer"
}

# The captain's per-mate override line must win at the relaunch decision, so a
# later change to the default pin cannot migrate a mate that has its own runtime
# ruling onto the default. Synthetic mate ids only - no real home's pin values.
test_secondmate_relaunch_lands_on_the_per_mate_pin() {
  local dir home out rc
  dir=$(new_case smpinmate smp1)
  home="$dir/home"
  mkdir -p "$home/config" "$home/data/smp1"
  printf 'codex default-model high\nmate smp1: claude mate-model xhigh\n' > "$home/config/secondmate-harness"
  printf '# secondmate brief\n' > "$home/data/smp1/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'smp1\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  {
    echo "window=fmses:fm-smp1"
    echo "endpoint_task_id=smp1"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=codex"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
  } > "$home/state/smp1.meta"
  printf '%s\n' "fm-smp1" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  printf 'claude' > "$dir/fake/becomes"
  out=$(run_control "$dir" smp1 relaunch); rc=$?
  expect_code 0 "$rc" "a per-mate pin should relaunch that mate onto its own runtime"$'\n'"$out"
  [ "$(journal_field "$dir" smp1 to_harness)" = claude ] \
    || fail "the mate's own override should win over the default pin, got '$(journal_field "$dir" smp1 to_harness)'"
  [ "$(journal_field "$dir" smp1 to_model)" = mate-model ] \
    || fail "the override's model token should be used, got '$(journal_field "$dir" smp1 to_model)'"
  [ "$(journal_field "$dir" smp1 to_effort)" = xhigh ] \
    || fail "the override's effort token should be used, got '$(journal_field "$dir" smp1 to_effort)'"
  pass "fm-control relaunch: a mate with a per-mate override line lands on that override, not the default pin"
}

# A mate with no override line keeps resolving through the default line, so
# adding the override grammar cannot change any other mate's resolution.
test_secondmate_relaunch_uses_the_default_for_an_unpinned_mate() {
  local dir home out rc
  dir=$(new_case smdefault smp2)
  home="$dir/home"
  mkdir -p "$home/config" "$home/data/smp2"
  printf 'codex default-model high\nmate some-other-mate: claude opus max\n' > "$home/config/secondmate-harness"
  printf '# secondmate brief\n' > "$home/data/smp2/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'smp2\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  {
    echo "window=fmses:fm-smp2"
    echo "endpoint_task_id=smp2"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=codex"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
  } > "$home/state/smp2.meta"
  printf '%s\n' "fm-smp2" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" smp2 relaunch); rc=$?
  expect_code 0 "$rc" "an unpinned mate should relaunch onto the default pin"$'\n'"$out"
  [ "$(journal_field "$dir" smp2 to_harness)" = codex ] \
    || fail "a mate with no override must take the default harness, got '$(journal_field "$dir" smp2 to_harness)'"
  [ "$(journal_field "$dir" smp2 to_model)" = default-model ] \
    || fail "the default model token should be used, got '$(journal_field "$dir" smp2 to_model)'"
  [ "$(journal_field "$dir" smp2 to_effort)" = high ] \
    || fail "the default effort token should be used, got '$(journal_field "$dir" smp2 to_effort)'"
  pass "fm-control relaunch: a mate with no override line still resolves the default pin"
}

# A pin file this home cannot parse must stop the relaunch, because the
# alternative is launching the mate onto whatever it happened to run last time -
# the silent migration the override grammar exists to prevent.
test_secondmate_relaunch_refuses_an_unreadable_configured_pin_before_stop() {
  local dir home out rc
  dir=$(new_case smbadminpin smp3)
  home="$dir/home"
  mkdir -p "$home/config" "$home/data/smp3"
  printf 'codex default-model high\nmate smp3: claude mate-model xhigh\nmate smp3: grok other-model max\n' > "$home/config/secondmate-harness"
  printf '# secondmate brief\n' > "$home/data/smp3/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'smp3\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  {
    echo "window=fmses:fm-smp3"
    echo "endpoint_task_id=smp3"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
  } > "$home/state/smp3.meta"
  printf '%s\n' "fm-smp3" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  out=$(run_control "$dir" smp3 relaunch); rc=$?
  expect_code 1 "$rc" "an unparseable configured pin must refuse the relaunch"$'\n'"$out"
  assert_contains "$out" "config/secondmate-harness" \
    "the refusal should name the pin file the mate cannot be resolved from"
  assert_contains "$out" "line 3" "the refusal should name the offending line"
  [ "$(cat "$dir/fake/command")" = claude ] \
    || fail "a refused relaunch must not stop or replace the running agent"
  [ "$(meta_field "$dir" smp3 harness)" = claude ] \
    || fail "a refused relaunch must leave the durable record on the recorded harness"
  pass "fm-control relaunch: an unparseable secondmate pin refuses before anything is stopped"
}

test_secondmate_relaunch_ignores_invalid_configured_effort_before_stop() {
  local dir home out rc
  dir=$(new_case invalid-effort sm6)
  home="$dir/home"
  mkdir -p "$home/config" "$home/data/sm6"
  printf 'codex some-model impossible\n' > "$home/config/secondmate-harness"
  printf '# secondmate brief\n' > "$home/data/sm6/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'sm6\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  {
    echo "window=fmses:fm-sm6"
    echo "endpoint_task_id=sm6"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
  } > "$home/state/sm6.meta"
  printf '%s\n' "fm-sm6" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" sm6 relaunch); rc=$?
  expect_code 0 "$rc" "an invalid configured effort should be ignored before stop"$'\n'"$out"
  assert_contains "$out" "effort token 'impossible'" \
    "relaunch should surface the same warning as a normal secondmate spawn"
  [ "$(journal_field "$dir" sm6 to_effort)" = default ] \
    || fail "invalid configured effort should normalize to default"
  pass "fm-control relaunch: invalid configured effort is ignored before stop"
}

# muse is a verified adapter, but only for crewmates and scouts: it has no
# primary supervision protocol, so bin/fm-spawn.sh refuses it for a secondmate.
# That refusal alone is not enough here, because the launch owner is reached
# only AFTER the running agent has been stopped - a secondmate would be left
# with no agent at all. The control plane asks the same capability question
# before it touches anything, so the refusal lands while the agent is still up.
test_secondmate_relaunch_onto_a_crewmate_only_adapter_refuses_before_stop() {
  local dir home out rc
  dir=$(new_case smkind sm7)
  home="$dir/home"
  mkdir -p "$home/config" "$home/data/sm7"
  printf '# secondmate brief\n' > "$home/data/sm7/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'sm7\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  {
    echo "window=fmses:fm-sm7"
    echo "endpoint_task_id=sm7"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
  } > "$home/state/sm7.meta"
  printf '%s\n' "fm-sm7" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  out=$(run_control "$dir" sm7 relaunch --harness muse); rc=$?
  expect_code 1 "$rc" "a crewmate-only adapter should refuse a secondmate relaunch"
  assert_contains "$out" "not verified to run a secondmate task" \
    "the refusal should name the kind the adapter cannot run"
  [ "$(cat "$dir/fake/command")" = claude ] \
    || fail "the refusal must land before the running agent is stopped"
  [ "$(meta_field "$dir" sm7 harness)" = claude ] \
    || fail "a refused relaunch must leave the durable record on the recorded harness"
  pass "fm-control relaunch: an adapter unverified for this task kind refuses before the agent is stopped"
}

test_explicit_secondmate_harness_ignores_configured_profile_axes() {
  local dir home out rc
  dir=$(new_case smexplicit sm4)
  home="$dir/home"
  mkdir -p "$home/config"
  printf 'claude opus high\n' > "$home/config/secondmate-harness"
  mkdir -p "$home/data/sm4"
  printf '# secondmate brief\n' > "$home/data/sm4/brief.md"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'sm4\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  {
    echo "window=fmses:fm-sm4"
    echo "endpoint_task_id=sm4"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=opus"
    echo "effort=high"
    echo "home=$dir/smhome"
  } > "$home/state/sm4.meta"
  printf '%s\n' "fm-sm4" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" sm4 relaunch --harness codex); rc=$?
  expect_code 0 "$rc" "an explicit secondmate harness should relaunch"$'\n'"$out"
  [ "$(meta_field "$dir" sm4 model)" = default ] \
    || fail "an explicit secondmate harness must not inherit the configured model"
  [ "$(meta_field "$dir" sm4 effort)" = default ] \
    || fail "an explicit secondmate harness must not inherit the configured effort"
  printf 'claude opus high\nmate sm4: claude opus high\nmate sm4: codex other-model max\n' > "$home/config/secondmate-harness"
  out=$(run_control "$dir" sm4 relaunch --harness codex --model explicit-model --effort xhigh); rc=$?
  expect_code 0 "$rc" "an explicit profile must ignore an unreadable configured pin"$'\n'"$out"
  [ "$(meta_field "$dir" sm4 harness)" = codex ] \
    || fail "the explicit harness must be published"
  [ "$(meta_field "$dir" sm4 model)" = explicit-model ] \
    || fail "the explicit model must be published"
  [ "$(meta_field "$dir" sm4 effort)" = xhigh ] \
    || fail "the explicit effort must be published"
  # The same explicit profile must succeed whatever the file holds, including a
  # legacy file whose later lines and fourth token the strict rules would have
  # rejected, and a file with no usable line at all.
  printf 'claude opus high extra\ngrok other-model low\n' > "$home/config/secondmate-harness"
  out=$(run_control "$dir" sm4 relaunch --harness codex --model explicit-model --effort xhigh); rc=$?
  expect_code 0 "$rc" "an explicit profile must ignore a legacy configured pin"$'\n'"$out"
  [ "$(meta_field "$dir" sm4 harness)" = codex ] \
    || fail "the explicit harness must be published"
  [ "$(meta_field "$dir" sm4 model)" = explicit-model ] \
    || fail "the explicit model must be published"
  [ "$(meta_field "$dir" sm4 effort)" = xhigh ] \
    || fail "the explicit effort must be published"
  printf '# only a comment\n' > "$home/config/secondmate-harness"
  out=$(run_control "$dir" sm4 relaunch --harness codex --model explicit-model --effort xhigh); rc=$?
  expect_code 0 "$rc" "an explicit profile must ignore a configured pin with no usable line"$'\n'"$out"
  [ "$(meta_field "$dir" sm4 harness)" = codex ] \
    || fail "the explicit harness must be published"
  [ "$(meta_field "$dir" sm4 model)" = explicit-model ] \
    || fail "the explicit model must be published"
  [ "$(meta_field "$dir" sm4 effort)" = xhigh ] \
    || fail "the explicit effort must be published"
  pass "fm-control relaunch: explicit secondmate harness resets unnamed profile axes"
}

test_ship_relaunch_ignores_the_crew_harness_config() {
  local dir out
  dir=$(new_case crewcfg rl20)
  add_ship_task "$dir" rl20 claude
  mkdir -p "$dir/home/config"
  printf 'codex\n' > "$dir/home/config/crew-harness"
  out=$(run_control "$dir" rl20 relaunch --note "same worker, same runtime")
  assert_contains "$out" "harness=claude from=claude" \
    "a ship relaunch must keep its recorded harness rather than re-reading crew config"
  [ "$(meta_field "$dir" rl20 harness)" = claude ] \
    || fail "a ship relaunch must not silently move onto the configured crew harness"
  pass "fm-control relaunch: a ship task keeps its recorded harness instead of re-reading crew config"
}

test_spawn_relaunch_without_a_harness_reuses_the_recorded_one() {
  local dir out
  dir=$(new_case spawnharness rl21)
  add_ship_task "$dir" rl21 claude
  mkdir -p "$dir/home/config"
  printf 'codex\n' > "$dir/home/config/crew-harness"
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl21 --relaunch)
  [ "$(meta_field "$dir" rl21 harness)" = claude ] \
    || fail "fm-spawn --relaunch without --harness must reuse the recorded harness, got '$(meta_field "$dir" rl21 harness)'"
  assert_contains "$out" "spawned rl21 harness=claude" "the launch should report the recorded harness"
  pass "fm-spawn --relaunch: with no explicit harness it reuses the task's recorded one, never the crew default"
}

# A promoted scout records kind=ship and a custom ship branch in its meta, but
# its brief is the scout scaffold: it never gained a Ship branch line, and a
# relaunch cannot regenerate the brief (--branch-prefix is refused there). The
# recorded branch is authoritative, so the relaunch must proceed on it.
test_spawn_relaunch_of_promoted_scout_uses_the_recorded_branch() {
  local dir out
  dir=$(new_case promotebranch rl42)
  add_ship_task "$dir" rl42 claude
  printf 'branch=fix/rl42\n' >> "$dir/home/state/rl42.meta"
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl42 --relaunch)
  assert_contains "$out" "spawned rl42" "the relaunch should complete on the recorded branch"
  assert_contains "$out" "records no ship branch" "the brief gap should be reported, not silent"
  assert_contains "$out" "recorded branch fix/rl42" "the relaunch should name the branch it adopted"
  [ "$(meta_field "$dir" rl42 branch)" = "fix/rl42" ] \
    || fail "the recorded branch must survive the relaunch"
  pass "fm-spawn --relaunch: a promoted scout with a recorded custom branch relaunches on it instead of being refused"
}

test_promoted_scout_relaunch_receives_the_current_delivery_contract() {
  local dir home id brief launch out mode rule
  for mode in no-mistakes direct-PR local-only; do
    id="rl-promoted-${mode}"
    dir=$(new_case "promoted-scout-$mode" "$id")
    home="$dir/home"
    fm_git_worktree "$dir/proj" "$dir/wt" "task-$id"
    FM_HOME="$home" "$BRIEF" "$id" firstmate --scout >/dev/null \
      || fail "$mode: could not scaffold the scout brief"
    brief="$home/data/$id/brief.md"
    sed 's/{TASK}/Fix the promotion relaunch contract./; s/{FIRSTMATE_SPEC}/Preserve the current delivery mode./' \
      "$brief" > "$brief.filled"
    mv "$brief.filled" "$brief"
    {
      echo "window=fmses:fm-$id"
      echo "endpoint_task_id=$id"
      echo "worktree=$dir/wt"
      echo "project=$dir/proj"
      echo "harness=claude"
      echo "kind=scout"
      echo "tasktmp=/tmp/fm-$id"
      echo "model=default"
      echo "effort=default"
    } > "$home/state/$id.meta"
    printf '%s\n' "fm-$id" > "$dir/fake/windows"
    printf '%s' "$dir/wt" > "$dir/fake/cwd"

    out=$(FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
      "$PROMOTE" "$id" --mode "$mode" --yolo off 2>&1) \
      || fail "$mode: scout promotion should succeed: $out"
    assert_grep 'This is a SCOUT task' "$brief" \
      "$mode: the reproduction fixture lost the original scout delivery text"
    assert_grep 'Never push to any remote and never open a PR' "$brief" \
      "$mode: the reproduction fixture lost the stale scout prohibition"

    printf 'zsh' > "$dir/fake/command"
    out=$(run_spawn "$dir" "$id" --relaunch) \
      || fail "$mode: promoted scout relaunch should succeed: $out"
    launch="$home/data/$id/launch-brief.md"
    assert_grep "This task is now kind=ship with mode=$mode" "$launch" \
      "$mode: the replacement launch did not receive the promoted task identity"
    assert_grep 'Any earlier "Never push" or scout-only delivery language in this file is superseded' "$launch" \
      "$mode: the replacement launch left the stale scout prohibition readable at face value"
    case "$mode" in
      direct-PR)
        rule="1. Never push to the default branch (push only your \`fm/$id\` branch). Never merge a PR." ;;
      local-only)
        rule="1. Never push to any remote and never open a PR. Work only on your \`fm/$id\` branch; firstmate handles the merge into local \`main\`." ;;
      *)
        rule='1. Never push to the default branch. Never merge a PR.' ;;
    esac
    assert_grep "$rule" "$launch" \
      "$mode: the replacement launch did not receive the current ship push and merge safety rule"
    assert_grep "git checkout -b fm/$id" "$launch" \
      "$mode: the replacement launch did not receive its promoted branch name"
    assert_grep 'Inventory this worktree' "$launch" \
      "$mode: the replacement launch did not receive the scratch-state inventory step"
    assert_grep 'Carry over only the intended fix changes' "$launch" \
      "$mode: the replacement launch did not receive the carry-over boundary"
    assert_grep "Delivery contract: mode=$mode" "$launch" \
      "$mode: the replacement launch did not receive the actual ship delivery mode"
  done
  pass "fm-promote/fm-spawn --relaunch: the current ship contract supersedes stale scout delivery text"
}

# fm-spawn arms per-task wiring on harness PREFIXES, because a task launched
# from a raw command records that command's basename rather than the exact
# adapter name. Retirement must resolve the same way, or a task recorded as
# `grok-2` would have its turn-end token and hook pointer armed and never
# retired - leaving a registry entry that outlives the agent that owned it.
test_prefixed_prior_harness_wiring_is_still_retired() {
  local dir auth
  dir=$(new_case prefixwiring rl30)
  add_ship_task "$dir" rl30 grok-2
  mkdir -p "$dir/grokhome/hooks/fm-turn-end.d"
  printf 'fm.abcdefabcdef\n' > "$dir/home/state/rl30.grok-turnend-token"
  auth="$dir/grokhome/hooks/fm-turn-end.d/fm.abcdefabcdef"
  printf '%s\n' "$dir/home/state/rl30.turn-ended" > "$auth"
  printf 'token=fm.abcdefabcdef\n' > "$dir/wt/.fm-grok-turnend"
  printf 'zsh' > "$dir/fake/command"
  run_spawn "$dir" rl30 --relaunch --harness claude >/dev/null
  [ ! -e "$auth" ] \
    || fail "a prefixed prior harness must still have its turn-end registry entry revoked"
  [ ! -e "$dir/home/state/rl30.grok-turnend-token" ] \
    || fail "a prefixed prior harness must still have its private token retired"
  [ ! -e "$dir/wt/.fm-grok-turnend" ] \
    || fail "a prefixed prior harness must still have its worktree hook pointer removed"
  pass "fm-spawn --relaunch: wiring armed under a prefixed harness name is still retired"
}

# muse installs no hook; its busy source is its own session event log, bound to
# the pane by two firstmate-owned sidecars. Relaunching AWAY from muse must
# retire that binding, or a retired incarnation's session pin outlives the agent
# that produced it.
test_muse_session_binding_is_retired_on_a_harness_switch() {
  local dir
  dir=$(new_case musewiring rl31)
  add_ship_task "$dir" rl31 muse
  printf 'sessions_root=/nonexistent\nworkspace_root=%s\nbinding_id=1.2.3\n' "$dir/wt" \
    > "$dir/home/state/rl31.muse-session"
  printf '/nonexistent/session.jsonl\n' > "$dir/home/state/rl31.muse-session-current"
  printf 'zsh' > "$dir/fake/command"
  run_spawn "$dir" rl31 --relaunch --harness claude >/dev/null
  [ ! -e "$dir/home/state/rl31.muse-session" ] \
    || fail "the retired muse incarnation's session binding must not outlive it"
  [ ! -e "$dir/home/state/rl31.muse-session-current" ] \
    || fail "the retired muse incarnation's resolved session pin must not outlive it"
  pass "fm-spawn --relaunch: switching away from muse retires its session binding"
}

test_cursor_session_binding_is_retired_on_a_harness_switch() {
  local dir
  dir=$(new_case cursorwiring rl35)
  add_ship_task "$dir" rl35 cursor
  printf 'workspace=%s\nprior_conversation=old-conversation\n' "$dir/wt" \
    > "$dir/home/state/rl35.cursor-session"
  printf 'zsh' > "$dir/fake/command"
  run_spawn "$dir" rl35 --relaunch --harness claude >/dev/null
  [ ! -e "$dir/home/state/rl35.cursor-session" ] \
    || fail "the retired cursor incarnation's session binding must not outlive it"
  pass "fm-spawn --relaunch: switching away from cursor retires its session binding"
}

# --- 3 and 4. refusals before the agent is touched ---------------------------

test_missing_worktree_refuses_before_stopping_anything() {
  local dir out rc
  dir=$(new_case nowt rl10)
  add_ship_task "$dir" rl10 claude
  rm -rf "$dir/wt"
  out=$(run_control "$dir" rl10 relaunch --note "x"); rc=$?
  expect_code 1 "$rc" "a missing worktree should refuse"
  assert_contains "$out" "recorded worktree" "the refusal should name the missing local copy"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  [ -z "$(cat "$dir/fake/literal")" ] || fail "a refused relaunch must send nothing"
  pass "fm-control relaunch: an unaccountable local copy refuses before the agent is touched"
}

test_missing_instructions_refuse_before_stopping_anything() {
  local dir out rc
  dir=$(new_case nobrief rl11)
  add_ship_task "$dir" rl11 claude
  rm -f "$dir/home/data/rl11/brief.md"
  out=$(run_control "$dir" rl11 relaunch --note "x"); rc=$?
  expect_code 1 "$rc" "missing instructions should refuse"
  assert_contains "$out" "no instructions" "the refusal should name the missing instructions"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  pass "fm-control relaunch: a worker with nothing to work from is never launched"
}

test_checkpoint_refusal_leaves_the_record_byte_identical() {
  local dir before after
  dir=$(new_case bytes rl12)
  add_ship_task "$dir" rl12 claude
  before=$(cat "$dir/home/state/rl12.meta")
  rm -rf "$dir/wt/.git"
  run_control "$dir" rl12 relaunch --note "x" >/dev/null 2>&1
  after=$(cat "$dir/home/state/rl12.meta")
  [ "$before" = "$after" ] || fail "a refused relaunch must leave the durable record byte-identical"
  pass "fm-control relaunch: a refusal before the agent is stopped leaves the durable record untouched"
}

test_checkpoint_refuses_uninspectable_head_and_status() {
  local dir out rc real_git
  real_git=$(command -v git)

  dir=$(new_case badhead rl22)
  add_ship_task "$dir" rl22 claude
  make_git_failure_stub "$dir"
  out=$(FM_REAL_GIT="$real_git" FM_FAKE_GIT_FAILURE=head \
    run_control "$dir" rl22 relaunch --note "x"); rc=$?
  expect_code 1 "$rc" "an uninspectable HEAD should refuse"
  assert_contains "$out" "HEAD cannot be inspected" "the refusal should name the failed HEAD proof"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "HEAD inspection failure must not stop the agent"

  dir=$(new_case badstatus rl23)
  add_ship_task "$dir" rl23 claude
  make_git_failure_stub "$dir"
  out=$(FM_REAL_GIT="$real_git" FM_FAKE_GIT_FAILURE=status \
    run_control "$dir" rl23 relaunch --note "x"); rc=$?
  expect_code 1 "$rc" "an uninspectable worktree status should refuse"
  assert_contains "$out" "status cannot be inspected" "the refusal should name the failed dirty-state proof"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "status inspection failure must not stop the agent"
  pass "fm-control relaunch: checkpoint inspection failures refuse before stopping"
}

# --- 5. failure after the agent is stopped -----------------------------------

test_launch_failure_keeps_the_prior_record_and_reports_it() {
  local dir out rc before
  dir=$(new_case rollback rl13)
  add_ship_task "$dir" rl13 claude
  before=$(cat "$dir/home/state/rl13.meta")
  # The endpoint's shell is not in the recorded worktree, so the launch owner
  # refuses AFTER the previous agent has already been stopped.
  printf '%s' "$dir/proj" > "$dir/fake/cwd"
  out=$(run_control "$dir" rl13 relaunch --harness codex --note "carry this forward"); rc=$?
  expect_code 1 "$rc" "a failed launch should fail closed"$'\n'"$out"
  assert_contains "$out" "no agent is running" "the failure should say no agent is running"
  assert_contains "$out" "$dir/wt" "the failure should say where the work is preserved"
  [ "$(cat "$dir/home/state/rl13.meta")" = "$before" ] \
    || fail "a failed launch must keep the prior durable record"
  [ "$(journal_field "$dir" rl13 phase)" = "failed:launching" ] \
    || fail "the journal should record the failed phase, got '$(journal_field "$dir" rl13 phase)'"
  [ "$(journal_field "$dir" rl13 rollback)" = "prior-record-kept" ] \
    || fail "the journal should record what the rollback did"
  assert_grep "carry this forward" "$dir/home/data/rl13/brief.md" \
    "the progress note must survive so a later recovery still has it"
  pass "fm-control relaunch: a launch failure after the stop keeps the prior record and reports the real state"
}

test_prepublication_failure_keeps_concurrent_durable_metadata() {
  local dir control_pid link_out rc i=0
  dir=$(new_case rollback-race rl30)
  add_ship_task "$dir" rl30 claude
  printf '%s' "$dir/proj" > "$dir/fake/cwd"
  FM_FAKE_CWD_RACE_READY="$dir/cwd-race-ready" \
    run_control "$dir" rl30 relaunch --harness codex --note "preserve concurrent metadata" \
      > "$dir/control.out" &
  control_pid=$!
  while [ ! -e "$dir/cwd-race-ready" ] && [ "$i" -lt 200 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$dir/cwd-race-ready" ] || {
    kill "$control_pid" 2>/dev/null || true
    wait "$control_pid" 2>/dev/null || true
    fail "relaunch did not reach its pre-publication endpoint check"
  }
  link_out=$(env PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_ROOT_OVERRIDE="$ROOT" \
    "$X_LINK" rl30 request-30 --carry-count 2 --carry-ts 1700000000 \
      --carry-platform x --carry-max 280 2>&1); rc=$?
  expect_code 0 "$rc" "concurrent durable metadata publication should succeed"$'\n'"$link_out"
  wait "$control_pid"; rc=$?
  expect_code 1 "$rc" "the staged pre-publication launch failure should fail closed"
  [ "$(meta_field "$dir" rl30 x_request)" = request-30 ] \
    || fail "rollback erased the concurrent X request"
  [ "$(meta_field "$dir" rl30 x_followups)" = 2 ] \
    || fail "rollback erased the concurrent follow-up count"
  [ "$(journal_field "$dir" rl30 rollback)" = prior-record-kept ] \
    || fail "pre-publication rollback should leave the live record untouched"
  pass "fm-control relaunch: unpublished rollback keeps concurrent durable metadata"
}

test_post_publication_launch_failure_keeps_the_new_record() {
  local dir out rc
  dir=$(new_case published rl24)
  add_ship_task "$dir" rl24 claude
  printf 'codex' > "$dir/fake/becomes"
  out=$(FM_FAKE_LAUNCH_TRANSPORT_FAIL_AFTER_START=1 \
    run_control "$dir" rl24 relaunch --harness codex --note "keep the published record"); rc=$?
  expect_code 1 "$rc" "a post-publication launch failure should fail closed"$'\n'"$out"
  [ "$(meta_field "$dir" rl24 harness)" = codex ] \
    || fail "a published replacement record must not be rewritten to the prior harness"
  [ -n "$(meta_field "$dir" rl24 control_relaunch_tx)" ] \
    || fail "the published replacement record should identify its relaunch transaction"
  [ "$(journal_field "$dir" rl24 rollback)" = none-new-record-kept ] \
    || fail "the journal should record that the published replacement record was kept"
  pass "fm-control relaunch: post-publication failure keeps the new durable record"
}

test_stop_transport_failure_reconciles_a_dead_agent() {
  local dir out rc
  dir=$(new_case stopfail rl25)
  add_ship_task "$dir" rl25 claude
  out=$(FM_FAKE_EXIT_TRANSPORT_FAIL_AFTER_STOP=1 \
    run_control "$dir" rl25 relaunch --note "preserve this after stop"); rc=$?
  expect_code 1 "$rc" "a stop transport failure should fail closed"$'\n'"$out"
  [ "$(cat "$dir/fake/command")" = zsh ] || fail "the fixture should stop the old agent before reporting transport failure"
  [ "$(journal_field "$dir" rl25 phase)" = failed:stopping ] \
    || fail "the journal should retain the pre-stop phase on a partial stop"
  [ "$(journal_field "$dir" rl25 rollback)" = prior-record-kept-agent-dead ] \
    || fail "rollback should reconcile the observed dead agent"
  assert_contains "$out" "no agent is running" "the failure should report the reconciled dead state"
  assert_grep "preserve this after stop" "$dir/home/data/rl25/brief.md" \
    "the progress note should survive once the old agent has stopped"
  pass "fm-control relaunch: partial stop reconciles actual agent state"
}

test_complete_journal_failure_rolls_back_from_durable_phase() {
  local dir out rc real_mv
  dir=$(new_case completejournal rl27)
  add_ship_task "$dir" rl27 claude
  printf 'codex' > "$dir/fake/becomes"
  real_mv=$(command -v mv)
  make_mv_failure_stub "$dir"
  out=$(FM_REAL_MV="$real_mv" FM_FAKE_COMPLETE_JOURNAL_MV_FAIL=1 \
    run_control "$dir" rl27 relaunch --harness codex --note "keep durable phase honest"); rc=$?
  expect_code 1 "$rc" "a failed complete journal replacement should fail closed"$'\n'"$out"
  [ "$(journal_field "$dir" rl27 phase)" = failed:launching ] \
    || fail "rollback should start from the last durable launching phase"
  [ "$(journal_field "$dir" rl27 rollback)" = none-new-agent-confirmed ] \
    || fail "rollback should retain the confirmed-running replacement"
  [ "$(meta_field "$dir" rl27 harness)" = codex ] \
    || fail "journal failure must not rewrite the published replacement record"
  assert_contains "$out" "replacement is running" \
    "journal failure should report the confirmed-running replacement"
  assert_not_contains "$out" "no running agent could be confirmed" \
    "journal failure should not contradict the confirmed agent state"
  pass "fm-control relaunch: failed journal replacement preserves durable phase"
}

test_prepublication_abort_retires_replacement_wiring_and_busy_state() {
  local dir out rc real_mv meta
  dir=$(new_case prepublishcleanup rl28)
  add_ship_task "$dir" rl28 claude
  meta="$dir/home/state/rl28.meta"
  real_mv=$(command -v mv)
  make_mv_failure_stub "$dir"
  out=$(FM_REAL_MV="$real_mv" FM_FAKE_META_PUBLISH_MV_FAIL="$meta" \
    run_control "$dir" rl28 relaunch --note "clean partial replacement state"); rc=$?
  expect_code 1 "$rc" "a failed metadata publication should fail closed"$'\n'"$out"
  [ "$(meta_field "$dir" rl28 harness)" = claude ] \
    || fail "a failed publication should retain the prior durable record"
  [ ! -e "$dir/wt/.claude/settings.local.json" ] \
    || fail "an aborted replacement should remove its harness wiring"
  [ ! -e "$dir/home/state/rl28.busy-gen" ] \
    || fail "an aborted replacement should retire its busy generation"
  [ ! -e "$dir/home/state/rl28.busy-state" ] \
    || fail "an aborted replacement should remove its seeded busy record"
  [ "$(journal_field "$dir" rl28 rollback)" = prior-record-kept ] \
    || fail "the journal should record the unpublished replacement rollback"
  pass "fm-spawn relaunch: prepublication abort removes replacement state"
}

test_journal_records_the_checkpoint_it_proved() {
  local dir head
  dir=$(new_case journal rl14)
  add_ship_task "$dir" rl14 claude
  printf 'scratch\n' > "$dir/wt/uncommitted.txt"
  head=$(git -C "$dir/wt" rev-parse HEAD)
  run_control "$dir" rl14 relaunch --note "keeping the scratch file" >/dev/null
  [ "$(journal_field "$dir" rl14 worktree_head)" = "$head" ] \
    || fail "the checkpoint should record the head it preserved"
  [ "$(journal_field "$dir" rl14 worktree_dirty)" = yes ] \
    || fail "the checkpoint should record that uncommitted work was present"
  [ -f "$dir/wt/uncommitted.txt" ] || fail "uncommitted work must survive a relaunch"
  pass "fm-control relaunch: the checkpoint records the exact unlanded work it preserved"
}

# --- secondmate child-work safety -------------------------------------------

test_secondmate_relaunch_checkpoints_child_work_and_spares_the_charter() {
  local dir home out rc
  dir=$(new_case sm sm1)
  home="$dir/home"
  mkdir -p "$home/config"
  printf 'claude\n' > "$home/config/secondmate-harness"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'sm1\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# charter\n' > "$dir/smhome/data/charter.md"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  printf 'window=x:fm-c1\n' > "$dir/smhome/state/c1.meta"
  printf 'window=x:fm-c2\n' > "$dir/smhome/state/c2.meta"
  {
    echo "window=fmses:fm-sm1"
    echo "endpoint_task_id=sm1"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
    echo "projects="
  } > "$home/state/sm1.meta"
  printf '%s\n' "fm-sm1" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  # No --note: a secondmate reconciles its own home's records at startup, so
  # the note is optional there.
  out=$(run_control "$dir" sm1 relaunch); rc=$?
  expect_code 0 "$rc" "a checkpointed secondmate should relaunch"$'\n'"$out"
  [ "$(journal_field "$dir" sm1 children)" = 2 ] \
    || fail "the checkpoint must account for the secondmate's child work, got '$(journal_field "$dir" sm1 children)'"
  assert_not_contains "$out" "requires --note" "a secondmate relaunch must not demand a progress note"
  [ "$(cat "$dir/smhome/data/charter.md")" = "# charter" ] \
    || fail "a secondmate's standing charter must never be rewritten by a relaunch"
  assert_present "$dir/smhome/state/c1.meta" "child records must survive the relaunch"
  assert_present "$dir/smhome/state/c2.meta" "child records must survive the relaunch"
  pass "fm-control relaunch: a secondmate's child work is accounted for and its charter is left alone"
}

test_secondmate_relaunch_refuses_an_unmarked_home() {
  local dir home out rc
  dir=$(new_case smbad sm2)
  home="$dir/home"
  mkdir -p "$home/config"
  printf 'claude\n' > "$home/config/secondmate-harness"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state"
  printf 'someone-else\n' > "$dir/smhome/.fm-secondmate-home"
  {
    echo "window=fmses:fm-sm2"
    echo "endpoint_task_id=sm2"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
  } > "$home/state/sm2.meta"
  printf '%s\n' "fm-sm2" > "$dir/fake/windows"
  out=$(run_control "$dir" sm2 relaunch); rc=$?
  expect_code 1 "$rc" "a home marked for another secondmate should refuse"
  assert_contains "$out" "not marked as its own seeded secondmate home" \
    "the refusal should name the identity mismatch"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  pass "fm-control relaunch: a secondmate home that is not this secondmate's is refused"
}

test_secondmate_checkpoint_refuses_unreadable_child_state() {
  local dir home out rc
  dir=$(new_case smchildren sm5)
  home="$dir/home"
  mkdir -p "$home/config"
  printf 'claude\n' > "$home/config/secondmate-harness"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state/bad.meta"
  printf 'sm5\n' > "$dir/smhome/.fm-secondmate-home"
  {
    echo "window=fmses:fm-sm5"
    echo "endpoint_task_id=sm5"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "home=$dir/smhome"
  } > "$home/state/sm5.meta"
  printf '%s\n' "fm-sm5" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  out=$(run_control "$dir" sm5 relaunch); rc=$?
  expect_code 1 "$rc" "a non-readable child record should refuse"
  assert_contains "$out" "not a readable regular file" "the refusal should name the unreadable child record"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "child record failure must not stop the secondmate"
  pass "fm-control relaunch: unreadable child records fail checkpoint"
  if [ "$(id -u)" = 0 ]; then
    pass "fm-control relaunch: unlistable state check skipped as root (mode 000 does not restrict root)"
    return 0
  fi
  rmdir "$dir/smhome/state/bad.meta"
  printf 'window=x:c1\n' > "$dir/smhome/state/c1.meta"
  chmod 000 "$dir/smhome/state"
  out=$(run_control "$dir" sm5 relaunch); rc=$?
  chmod 755 "$dir/smhome/state"
  expect_code 1 "$rc" "an unlistable state directory should refuse"
  assert_contains "$out" "no readable state directory" \
    "the refusal should name the unlistable home state directory"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "unlistable child state must not stop the secondmate"
  pass "fm-control relaunch: unlistable state fails checkpoint"
}

test_secondmate_checkpoint_ignores_a_vanished_scratch_find_walk() {
  local dir home out rc real_find
  dir=$(new_case smfindrace sm6)
  home="$dir/home"
  mkdir -p "$home/config"
  printf 'claude\n' > "$home/config/secondmate-harness"
  fm_git_worktree "$dir/proj" "$dir/smhome" sm-branch
  mkdir -p "$dir/smhome/state" "$dir/smhome/data" "$dir/smhome/bin"
  printf 'sm6\n' > "$dir/smhome/.fm-secondmate-home"
  printf '# charter\n' > "$dir/smhome/data/charter.md"
  printf '# agents\n' > "$dir/smhome/AGENTS.md"
  printf 'window=x:fm-c1\n' > "$dir/smhome/state/c1.meta"
  printf 'window=x:fm-c2\n' > "$dir/smhome/state/c2.meta"
  : > "$dir/smhome/state/.hash-0"
  : > "$dir/smhome/state/.count-0"
  : > "$dir/smhome/state/.last-0"
  {
    echo "window=fmses:fm-sm6"
    echo "endpoint_task_id=sm6"
    echo "worktree=$dir/smhome"
    echo "project=$dir/smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/smhome"
    echo "projects="
  } > "$home/state/sm6.meta"
  printf '%s\n' "fm-sm6" > "$dir/fake/windows"
  printf '%s' "$dir/smhome" > "$dir/fake/cwd"
  real_find=$(command -v find)
  cat > "$dir/fakebin/find" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = "$dir/smhome/state" ]; then
    echo "find: \$arg/.hash-0: No such file or directory" >&2
    exit 1
  fi
done
exec "$real_find" "\$@"
SH
  chmod +x "$dir/fakebin/find"
  out=$(run_control "$dir" sm6 relaunch); rc=$?
  expect_code 0 "$rc" "a vanished watcher scratch file must not refuse relaunch"$'\n'"$out"
  assert_contains "$out" "relaunched sm6" "readable child metas must still allow the replacement launch"
  [ "$(journal_field "$dir" sm6 children)" = 2 ] \
    || fail "readable child metas must still be counted, got '$(journal_field "$dir" sm6 children)'"
  pass "fm-control relaunch: a vanished watcher scratch file does not fail the child-record checkpoint"
}

test_concurrent_relaunch_is_refused() {
  local dir out rc lock holder i
  dir=$(new_case lock rl19)
  add_ship_task "$dir" rl19 claude
  lock="$dir/home/state/.control-rl19.lock"
  # A live holder of this task's control lock, taken through the same lock
  # library fm-control uses.
  (
    # shellcheck source=/dev/null
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    sleep 30
  ) &
  holder=$!
  i=0
  while [ ! -e "$lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$lock" ] || { kill "$holder" 2>/dev/null; fail "could not stage a held control lock"; }
  printf 'held\n' > "$dir/home/state/rl19.composer-dialog"
  out=$(run_control "$dir" rl19 relaunch --note "concurrent"); rc=$?
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  expect_code 1 "$rc" "a second concurrent control action should refuse"
  assert_contains "$out" "another lifecycle action is already running" \
    "the refusal should name the concurrent action"
  [ "$(cat "$dir/fake/command")" = claude ] \
    || fail "a refused concurrent relaunch must not stop the agent"
  [ "$(cat "$dir/home/state/rl19.composer-dialog" 2>/dev/null)" = held ] \
    || fail "a refused concurrent relaunch must not remove the lock holder's dialog file"
  pass "fm-control relaunch: two control actions on one task serialize instead of interleaving"
}

# Descending from the holder is not delegation: a holder's other child still
# serializes, and only the one command the holder names itself to
# (FM_CONTROL_LOCK_OWNER, as a liveness relaunch does) runs under its hold.
test_only_a_delegated_descendant_runs_under_the_holders_lock() {
  local dir id=rl19d lock
  dir=$(new_case delegated "$id")
  add_ship_task "$dir" "$id" claude
  lock="$dir/home/state/.control-$id.lock"
  # Every backend command the delegated action runs records whether it
  # inherited the owner token; only that action's own launches may carry it.
  mv "$dir/fakebin/tmux" "$dir/fakebin/tmux.real"
  # shellcheck disable=SC2016 # The stub expands these when it runs.
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${FM_CONTROL_LOCK_OWNER:-unset}" >> "%s"\nexec "%s" "$@"\n' \
    "$dir/tmux-owner" "$dir/fakebin/tmux.real" > "$dir/fakebin/tmux"
  chmod +x "$dir/fakebin/tmux"
  (
    # shellcheck source=/dev/null
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    run_control "$dir" "$id" exit > "$dir/undelegated.out"
    FM_CONTROL_LOCK_OWNER=$BASHPID run_control "$dir" "$id" exit > "$dir/delegated.out"
    [ -e "$lock" ] || printf 'released\n' > "$dir/released"
  )
  assert_contains "$(cat "$dir/undelegated.out")" "another lifecycle action is already running" \
    "a holder's undelegated child must still refuse"
  assert_not_contains "$(cat "$dir/delegated.out")" "another lifecycle action is already running" \
    "the command the holder delegated to must run under its hold"
  [ ! -e "$dir/released" ] || fail "a delegated action must not release the holder's lock"
  [ -s "$dir/tmux-owner" ] || fail "the delegated action ran no backend command to observe"
  [ "$(sort -u "$dir/tmux-owner")" = unset ] \
    || fail "a delegated action must not pass its owner token to its other children: $(sort -u "$dir/tmux-owner")"
  pass "fm-control: only the action its holder delegates runs under a held control lock"
}

# shellcheck disable=SC2031
test_direct_spawn_relaunch_participates_in_the_lifecycle_lock() {
  local dir out rc lock holder i=0
  dir=$(new_case spawnlock rl26)
  add_ship_task "$dir" rl26 claude
  printf 'zsh' > "$dir/fake/command"
  lock="$dir/home/state/.control-rl26.lock"
  (
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    sleep 30
  ) &
  holder=$!
  while [ ! -e "$lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$lock" ] || fail "could not stage the lifecycle lock"
  out=$(run_spawn "$dir" rl26 --relaunch --harness claude); rc=$?
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  expect_code 1 "$rc" "direct relaunch spawn should refuse a held lifecycle lock"
  assert_contains "$out" "another lifecycle action is already running" \
    "direct relaunch spawn should name lifecycle contention"
  [ -z "$(cat "$dir/fake/literal")" ] || fail "contended direct relaunch spawn must deliver no launch bytes"
  pass "fm-spawn relaunch: direct entry participates in lifecycle serialization"
}

# shellcheck disable=SC2031
test_promotion_participates_in_the_lifecycle_lock_before_metadata_resolution() {
  local dir out rc lock holder i=0
  dir=$(new_case promotelock rl29)
  add_ship_task "$dir" rl29 claude
  lock="$dir/home/state/.control-rl29.lock"
  (
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    sleep 30
  ) &
  holder=$!
  while [ ! -e "$lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$lock" ] || fail "could not stage the promotion lifecycle lock"
  out=$(FM_HOME="$dir/home" "$PROMOTE" rl29 --mode direct-PR --yolo on 2>&1); rc=$?
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  expect_code 1 "$rc" "promotion should refuse a concurrent lifecycle action"
  assert_contains "$out" "another lifecycle action is already running" \
    "promotion should lock before interpreting the task metadata"
  [ "$(meta_field "$dir" rl29 kind)" = ship ] \
    || fail "a contended promotion must leave task metadata unchanged"
  pass "fm-promote: promotion participates in lifecycle serialization"
}

# --- 6. fm-spawn --relaunch's own refusals -----------------------------------

test_spawn_relaunch_refuses_a_live_agent() {
  local dir out rc
  dir=$(new_case live rl15)
  add_ship_task "$dir" rl15 claude
  out=$(run_spawn "$dir" rl15 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "relaunching into a live endpoint should refuse"
  assert_contains "$out" "positively agent-free endpoint" "the refusal should demand an agent-free endpoint"
  assert_contains "$out" "fm-control.sh rl15 exit" "the refusal should point at the way to stop it"
  pass "fm-spawn --relaunch: refuses to launch a second agent into a live endpoint"
}

test_spawn_relaunch_refuses_a_symlinked_task_record_before_inspection() {
  local dir meta target out rc
  dir=$(new_case symlink-meta rl37)
  add_ship_task "$dir" rl37 claude
  meta="$dir/home/state/rl37.meta"
  target="$dir/foreign-task-record"
  mv "$meta" "$target"
  ln -s "$target" "$meta"
  mv "$dir/fakebin/tmux" "$dir/fakebin/tmux-real"
  cat > "$dir/fakebin/tmux" <<SH
#!/usr/bin/env bash
: > "$dir/relaunch-endpoint-inspected"
exec "$dir/fakebin/tmux-real" "\$@"
SH
  chmod +x "$dir/fakebin/tmux"

  out=$(run_spawn "$dir" rl37 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "relaunching from symlinked metadata should refuse"
  assert_contains "$out" "task record resolves outside its authorized directory" \
    "relaunch did not identify the unsafe task record"
  [ -L "$meta" ] || fail "relaunch replaced or removed the symlinked record"
  assert_present "$target" "relaunch removed the foreign record target"
  assert_absent "$dir/relaunch-endpoint-inspected" \
    "relaunch inspected or acted on an endpoint from unsafe metadata"
  pass "fm-spawn --relaunch: symlinked records refuse before inspection"
}

test_spawn_relaunch_keeps_its_early_meta_lock_continuous() {
  local dir lock out rc
  dir=$(new_case continuous-meta-lock rl38)
  add_ship_task "$dir" rl38 claude
  printf 'zsh' > "$dir/fake/command"
  lock="$dir/home/state/.meta-rl38.lock"
  mv "$dir/fakebin/tmux" "$dir/fakebin/tmux-real"
  cat > "$dir/fakebin/tmux" <<SH
#!/usr/bin/env bash
if [ -d "$lock" ]; then
  if [ ! -e "$dir/lock-observation-started" ]; then
    : > "$dir/lock-observation-started"
    : > "$lock/continuity-sentinel"
  elif [ ! -e "$lock/continuity-sentinel" ]; then
    : > "$dir/meta-lock-was-recreated"
  fi
fi
exec "$dir/fakebin/tmux-real" "\$@"
SH
  chmod +x "$dir/fakebin/tmux"

  out=$(run_spawn "$dir" rl38 --relaunch --harness claude); rc=$?
  expect_code 0 "$rc" "relaunch with one continuous meta lock should succeed"$'\n'"$out"
  assert_present "$dir/lock-observation-started" \
    "test did not observe the relaunch-held meta lock"
  assert_absent "$dir/meta-lock-was-recreated" \
    "relaunch released or recreated its already-held meta lock"
  pass "fm-spawn --relaunch: keeps its early meta lock continuous"
}

test_spawn_relaunch_refuses_a_pending_authoritative_close() {
  local dir meta marker out rc
  dir=$(new_case pending-close rl36)
  add_ship_task "$dir" rl36 claude
  meta="$dir/home/state/rl36.meta"
  printf 'spawn_gen=spawn-pending\n' >> "$meta"
  cp "$meta" "$dir/meta.before"
  mkdir -p "$dir/wt/.claude"
  printf 'prior wiring\n' > "$dir/wt/.claude/settings.local.json"
  marker="$dir/home/state/rl36.backlog-close"
  printf 'id=rl36\ndata=%s\nspawn_gen=spawn-pending\narg=--note\narg=local%%20main\n' \
    "$dir/home/data" > "$marker"
  printf 'zsh' > "$dir/fake/command"

  out=$(run_spawn "$dir" rl36 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "relaunching over a pending close should refuse"
  assert_contains "$out" "pending authoritative backlog close" \
    "the refusal should identify the close that still owns the task"
  cmp -s "$dir/meta.before" "$meta" \
    || fail "pending-close refusal replaced the task incarnation"
  assert_grep 'prior wiring' "$dir/wt/.claude/settings.local.json" \
    "pending-close refusal cleared the prior worker wiring"
  assert_present "$marker" "pending-close refusal discarded the authoritative close"
  pass "fm-spawn --relaunch: pending closes refuse before replacement begins"
}

test_spawn_relaunch_refuses_contradicting_flags() {
  local dir out rc
  dir=$(new_case flags rl16)
  add_ship_task "$dir" rl16 claude
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl16 --relaunch --backend herdr); rc=$?
  expect_code 1 "$rc" "--backend should be refused alongside --relaunch"
  assert_contains "$out" "recorded backend" "the refusal should name the recorded backend rule"
  out=$(run_spawn "$dir" rl16 --relaunch --scout); rc=$?
  expect_code 1 "$rc" "--scout should be refused alongside --relaunch"
  assert_contains "$out" "recorded kind" "the refusal should name the recorded kind rule"
  out=$(run_spawn "$dir" rl16 "$dir/proj" --relaunch); rc=$?
  expect_code 1 "$rc" "a project positional should be refused alongside --relaunch"
  assert_contains "$out" "takes the task id only" "the refusal should name the positional rule"
  pass "fm-spawn --relaunch: every identity axis comes from the record, and a contradicting flag refuses"
}

test_spawn_relaunch_refuses_an_unrecorded_task() {
  local dir out rc
  dir=$(new_case norecord rl17)
  add_ship_task "$dir" rl17 claude
  out=$(run_spawn "$dir" nosuchtask --relaunch); rc=$?
  expect_code 1 "$rc" "an unrecorded task should refuse"
  assert_contains "$out" "needs an existing task record" "the refusal should name the missing record"
  pass "fm-spawn --relaunch: an unrecorded task is refused"
}

test_spawn_relaunch_refuses_a_pane_outside_the_worktree() {
  local dir out rc
  dir=$(new_case wrongcwd rl18)
  add_ship_task "$dir" rl18 claude
  printf 'zsh' > "$dir/fake/command"
  printf '%s' "$dir/proj" > "$dir/fake/cwd"
  out=$(run_spawn "$dir" rl18 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "a pane outside the worktree should refuse"
  assert_contains "$out" "not its recorded worktree" "the refusal should name the wrong location"
  [ ! -s "$dir/fake/keys" ] || fail "a refused tmux relaunch must send nothing to the pane"
  pass "fm-spawn --relaunch: refuses to start a replacement outside the copy holding its work"
}

# --- 7. reclaiming a task whose endpoint is gone ----------------------------
#
# Before this, `missing` was a terminal state: fm-spawn --relaunch accepted only
# `dead` and told the caller to stop the agent first, while fm-control exit
# refused `missing` outright and told the caller to reconcile the task first -
# and there is no reconcile verb. Each command named the other as its
# prerequisite, so a task whose pane or workspace was destroyed could not be
# reclaimed by anything, and any no-mistakes approval it was parked on had no
# seat left to answer it.

# strand_endpoint <case-dir> <id>: make a tmux endpoint read `missing` the way
# a destroyed window does - a successful session inventory that omits the exact
# window.
strand_endpoint() {  # <case-dir> <id>
  : > "$1/fake/windows"
}

# Every tmux `missing` refuses on BOTH verbs, whatever produced it, unless the
# host rebooted since the record was written (tested separately below). Short
# of that, tmux absence cannot be proven from a task record: the
# record carries no socket identity for the endpoint, and any inventory
# describes only the server this process happens to address. So a window that
# is merely on a server this seat cannot reach is indistinguishable from one
# that was destroyed, and neither verb will guess.
assert_tmux_missing_refuses() {  # <case-dir> <id> <what-was-staged>
  local dir=$1 id=$2 what=$3 out rc brief_before

  out=$(run_spawn "$dir" "$id" --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "relaunch must refuse a tmux endpoint whose absence cannot be proven ($what)"$'\n'"$out"
  assert_absent "$dir/fake/created-windows" "a refused relaunch must not create a window ($what)"
  assert_absent "$dir/fake/created-sessions" "a refused relaunch must not create a session ($what)"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch must send nothing into any pane ($what)"

  brief_before=$(cat "$dir/home/data/$id/brief.md")
  out=$(run_control "$dir" "$id" exit); rc=$?
  expect_code 1 "$rc" "exit must refuse a tmux endpoint whose absence cannot be proven ($what)"$'\n'"$out"
  assert_not_contains "$out" "endpoint-gone" \
    "exit must not report a stop it cannot see ($what)"
  [ ! -s "$dir/fake/literal" ] || fail "a refused exit must send nothing into any pane ($what)"

  out=$(run_control "$dir" "$id" relaunch --note "this note must never reach a live agent"); rc=$?
  expect_code 1 "$rc" "the relaunch transaction must fail closed ($what)"$'\n'"$out"
  [ "$(cat "$dir/home/data/$id/brief.md")" = "$brief_before" ] \
    || fail "a refused relaunch edited instructions an agent that may still be running is reading ($what)"
  assert_absent "$dir/fake/created-windows" "a refused transaction must not create a window ($what)"
  assert_absent "$dir/fake/created-sessions" "a refused transaction must not create a session ($what)"
  [ ! -s "$dir/fake/literal" ] || fail "a refused transaction must launch nothing ($what)"
}

test_tmux_refuses_a_window_missing_from_its_session() {
  local dir
  dir=$(new_case tmux-gone rl60)
  add_ship_task "$dir" rl60 claude
  strand_endpoint "$dir" rl60
  assert_tmux_missing_refuses "$dir" rl60 "window absent from a readable session inventory"
  pass "tmux: a window absent from its session refuses both verbs rather than being assumed gone"
}

test_tmux_refuses_a_session_that_cannot_be_found() {
  local dir
  dir=$(new_case tmux-nosession rl61)
  add_ship_task "$dir" rl61 claude
  # Real tmux's answer to a renamed session, and to a different
  # TMUX_TMPDIR/socket: definitive about the SESSION, silent about whether the
  # window and its agent survived elsewhere.
  : > "$dir/fake/session-missing"
  assert_tmux_missing_refuses "$dir" rl61 "recorded session not found"
  pass "tmux: an unfindable session refuses both verbs, so a live agent is never duplicated"
}

test_tmux_refuses_when_the_server_is_gone() {
  local dir
  dir=$(new_case tmux-noserver rl62)
  add_ship_task "$dir" rl62 claude
  # No server on the socket this process addresses. Another server may still be
  # running the task's window, and the record cannot say which socket is its.
  : > "$dir/fake/server-dead"
  assert_tmux_missing_refuses "$dir" rl62 "no tmux server on this socket"
  pass "tmux: a dead server on this socket refuses both verbs rather than proving absence"
}

test_tmux_recovers_only_with_its_recorded_socket_and_window_id() {
  local dir out rc id=rl-socket
  dir=$(new_case tmux-socket "$id")
  add_ship_task "$dir" "$id" claude
  printf 'tmux_socket=/private/task-socket\ntmux_window_id=@9\n' >> "$dir/home/state/$id.meta"
  strand_endpoint "$dir" "$id"
  printf '/private/other-socket\n' > "$dir/fake/socket"
  : > "$dir/fake/window-ids"
  out=$(run_control "$dir" "$id" exit); rc=$?
  expect_code 1 "$rc" 'a different socket cannot prove this endpoint gone'
  printf '/private/task-socket\n' > "$dir/fake/socket"
  printf '@9\n' > "$dir/fake/window-ids"
  out=$(run_control "$dir" "$id" exit); rc=$?
  expect_code 1 "$rc" 'a renamed window is still live on its stable id'
  : > "$dir/fake/window-ids"
  out=$(run_control "$dir" "$id" exit); rc=$?
  expect_code 0 "$rc" "the recorded window is absent from its own server: $out"
  assert_contains "$out" endpoint-gone 'socket-bound absence proves the stop'
  out=$(run_control "$dir" "$id" relaunch --note 'recover the socket-bound missing endpoint'); rc=$?
  expect_code 0 "$rc" "a proven-gone window can be recreated: $out"
  assert_grep 'fm-rl-socket' "$dir/fake/created-windows" 'relaunch recreates the task window'
  pass 'tmux: recorded socket plus stable window id recovers absence without guessing on another server or a renamed window'
}
test_tmux_recovers_only_with_its_recorded_socket_and_window_id

# A host reboot ends every tmux server on every socket, so a window whose
# record predates the last boot is proven gone and the task is reclaimed into
# one fresh window in its recorded worktree. A record created after the boot
# still refuses: that window may be alive on a server this seat cannot see.
test_tmux_reclaims_a_window_that_predates_a_reboot() {
  local dir out rc
  dir=$(new_case tmux-reboot rl64)
  add_ship_task "$dir" rl64 claude
  printf 'host_boot_id=boot-a\n' >> "$dir/home/state/rl64.meta"
  : > "$dir/fake/server-dead"

  out=$(FM_TEST_SEAM=1 FM_TEST_HOST_BOOT_ID=boot-a run_control "$dir" rl64 exit); rc=$?
  expect_code 1 "$rc" "a record created after the boot must still refuse"$'\n'"$out"
  assert_absent "$dir/fake/created-windows" "a refused exit must not create a window"
  out=$(FM_TEST_SEAM=1 FM_TEST_HOST_BOOT_ID=boot-a run_control "$dir" rl64 relaunch --note "same boot"); rc=$?
  expect_code 1 "$rc" "relaunch must refuse a record created in this boot"$'\n'"$out"
  assert_absent "$dir/fake/created-windows" "a refused relaunch must not create a window"

  out=$(FM_TEST_SEAM=1 FM_TEST_HOST_BOOT_ID=boot-b run_control "$dir" rl64 exit); rc=$?
  expect_code 0 "$rc" "exit must accept a window that predates the boot"$'\n'"$out"
  assert_contains "$out" "endpoint-gone" "exit must report the pre-boot window gone"

  rm -f "$dir/fake/server-dead"
  : > "$dir/fake/windows"
  out=$(FM_TEST_SEAM=1 FM_TEST_HOST_BOOT_ID=boot-b run_control "$dir" rl64 relaunch --note "the host rebooted"); rc=$?
  expect_code 0 "$rc" "relaunch must reclaim a window that predates the boot"$'\n'"$out"
  [ "$(cat "$dir/fake/created-windows")" = fm-rl64 ] \
    || fail "reclaim must create exactly one window for the task: $(cat "$dir/fake/created-windows")"
  assert_contains "$(meta_field "$dir" rl64 window)" ":fm-rl64" "the record must rebind to the fresh window"
  [ "$(meta_field "$dir" rl64 host_boot_id)" = boot-b ] \
    || fail "the rebound record must carry this boot's id"
  pass "tmux: a window that predates a host reboot is reclaimed; a newer one still refuses"
}

test_reclaim_refuses_an_unreadable_endpoint() {
  local dir out rc
  dir=$(new_case gone-unreadable rl63)
  add_ship_task "$dir" rl63 claude
  # The inventory itself fails non-definitively. That is not evidence of
  # absence, and reading it as one is exactly how two agents end up in one
  # endpoint.
  : > "$dir/fake/inventory-broken"

  out=$(run_spawn "$dir" rl63 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "an unreadable endpoint must still refuse"
  assert_contains "$out" "positively agent-free endpoint" \
    "only a POSITIVELY proven agent-free endpoint may be relaunched into"
  assert_absent "$dir/fake/created-windows" \
    "a refused relaunch must not create an endpoint"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch must launch nothing"
  pass "reclaim: an unclassifiable endpoint is still refused, so two agents cannot share one"
}

# --- herdr: a stopped server is not a destroyed endpoint --------------------
#
# Stopping and restarting a named Herdr server preserves workspace, tab, pane
# and label ids; only the harness processes and their registrations die
# (docs/herdr-backend.md "Restart and liveness behavior"). The recovery-grade
# classifier still reads a stopped server as `missing`, so a reclaim that
# believed that verdict would abandon a pane that was about to come back and
# open a second tab beside it.
#
# Canned/stateful fake only - never a real herdr session.
make_herdr_stub() {  # <case-dir>
  local fb="$1/fakebin"
  mkdir -p "$fb"
  # The herdr server-ensure poll must actually wait between reads, so this case
  # keeps the real sleep rather than the tmux cases' instant stub.
  rm -f "$fb/sleep"
  cat > "$fb/herdr" <<'SH'
#!/usr/bin/env bash
set -u
D=$FM_FAKE_DIR
printf '%s\n' "$*" >> "$D/herdr-log"
if [ "${1:-}" = status ] && [ "${2:-}" = --json ]; then
  if [ -f "$D/herdr-stopped" ]; then
    printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":false}}\n'
  else
    printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":true}}\n'
  fi
  exit 0
fi
if [ "${1:-}" = server ]; then
  rm -f "$D/herdr-stopped"
  exit 0
fi
if [ -f "$D/herdr-stopped" ]; then
  # Every operational call against a stopped server fails at the transport,
  # with no JSON body to classify.
  echo 'error: could not connect to the herdr server' >&2
  exit 1
fi
case "${1:-} ${2:-}" in
  'pane get')
    if [ "${3:-}" = "$(cat "$D/herdr-pane")" ]; then
      printf '{"result":{"pane":{"pane_id":"%s","foreground_cwd":"%s"}}}\n' \
        "${3:-}" "$(cat "$D/cwd")"
    else
      # Only the pane this case says survived can be read back. Any other pane
      # id is structurally gone, which is herdr's `pane_not_found`.
      printf '{"error":{"code":"pane_not_found"}}\n'
    fi
    exit 0 ;;
  'agent get')
    if [ -f "$D/herdr-agent-registration" ]; then
      cat "$D/herdr-agent-registration"
    elif [ -f "$D/herdr-agent-live" ]; then
      # The agent came back with its server. Nothing here is reclaimable.
      printf '{"result":{"agent":{"agent_status":"idle"}}}\n'
    else
      # A pane that comes back holding no agent is the adoptable state.
      printf '{"error":{"code":"agent_not_found"}}\n'
    fi
    exit 0 ;;
  'pane process-info')
    # A retained registration with a shell-only pane models an exited agent
    # whose Herdr status authority still belongs to its previous session.
    if [ -f "$D/herdr-agent-registration" ]; then
      printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"%s","shell_pid":4242,"foreground_processes":[]}}}\n' \
        "$(cat "$D/herdr-pane")"
    else
      printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"%s","shell_pid":4242,"foreground_processes":[{"pid":4243,"name":"claude","argv":["claude"],"cmdline":"claude"}]}}}\n' \
        "$(cat "$D/herdr-pane")"
    fi
    exit 0 ;;
  'pane send-text')
    # Mirrors the tmux fake's `becomes`: delivering the launch brief is what
    # makes an agent exist on this pane, so the control plane's alive-wait can
    # observe the replacement come up. A launch arrives as a short line sourcing
    # the staged launch file rather than the literal command, so read that file
    # back before deciding what was delivered - exactly as the tmux fake above
    # and tests/fixtures.sh do.
    payload=${4:-}
    case "$payload" in
      ". '"*"'") staged=${payload#". '"}; staged=${staged%"'"}; [ ! -f "$staged" ] || payload=$(cat "$staged") ;;
    esac
    case "$payload" in
      *'fm-skill-opener.sh'*'encode'* | *'Firstmate operational input waiting: read'*)
        printf '%s\n' "$payload" > "$D/launched-command"
        : > "$D/herdr-agent-live" ;;
    esac
    exit 0 ;;
  'workspace list')
    printf '{"result":{"workspaces":[]}}\n'
    exit 0 ;;
  'workspace create')
    if [ -f "$D/herdr-workspace-create-fails" ]; then
      echo 'error: workspace create failed' >&2
      exit 1
    fi
    printf '{"result":{"workspace":{"workspace_id":"wsnew"},"tab":{"tab_id":"seedtab"}}}\n'
    exit 0 ;;
  'tab list')
    printf '{"result":{"tabs":[]}}\n'
    exit 0 ;;
  'tab create')
    # The re-created endpoint. Recording it lets a case prove the pane the
    # record ends up naming is the one this call minted.
    printf '%s\n' "$*" >> "$D/herdr-created-tabs"
    printf '{"result":{"tab":{"tab_id":"tabnew"},"root_pane":{"pane_id":"%%9"}}}\n'
    # From here on the new pane is the one that reads back.
    printf '%s' '%9' > "$D/herdr-pane"
    exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/herdr"
  cat > "$fb/ps" <<'SH'
#!/usr/bin/env bash
if [ -f "$FM_FAKE_DIR/herdr-agent-registration" ]; then
  case "$*" in
    '-axo pid=,ppid=,comm=') printf '4242 1 bash\n' ;;
    '-p 4242 -o args=') printf 'bash\n' ;;
    *) exec /bin/ps "$@" ;;
  esac
else
  exec /bin/ps "$@"
fi
SH
  chmod +x "$fb/ps"
}

# add_herdr_ship_task <case-dir> <id> [session] [surviving-pane]: a ship task
# recorded on the herdr backend, with its server stopped so its endpoint
# classifies `missing`. <surviving-pane> is the pane id the fake will answer for
# once that server is back; default is the recorded one (it survived the
# restart). Pass a different id to model a pane that genuinely did not.
add_herdr_ship_task() {  # <case-dir> <id> [session] [surviving-pane]
  local dir=$1 id=$2 ses=${3:-fmlab} survivor=${4:-'%7'}
  local home="$dir/home" proj="$dir/proj" wt="$dir/wt"
  fm_git_worktree "$proj" "$wt" "task-$id"
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<EOF
# Task
## Captain's intent
Exercise a herdr reclaim safely.

## Firstmate spec
Keep the recorded endpoint when it outlives its server.
EOF
  {
    echo "window=$ses:%7"
    echo "endpoint_task_id=$id"
    echo "worktree=$wt"
    echo "project=$proj"
    echo "harness=claude"
    echo "kind=ship"
    echo "mode=no-mistakes"
    echo "yolo=off"
    echo "tasktmp=/tmp/fm-$id"
    echo "model=default"
    echo "effort=default"
    echo "backend=herdr"
    echo "herdr_session=$ses"
    echo "herdr_workspace_id=ws1"
    echo "herdr_tab_id=tab1"
    echo "herdr_pane_id=%7"
  } > "$home/state/$id.meta"
  printf '%s' "$wt" > "$dir/fake/cwd"
  printf '%s' "$survivor" > "$dir/fake/herdr-pane"
  : > "$dir/fake/herdr-log"
  : > "$dir/fake/herdr-stopped"
  TASK_TMPS+=("/tmp/fm-$id")
}

# Sets HERDR_CASE_DIR rather than echoing it, so callers invoke it as a plain
# statement. A `dir=$(herdr_case_or_skip ...)` would run add_herdr_ship_task in
# a command-substitution subshell, where its TASK_TMPS registration would
# mutate a discarded copy and the EXIT trap would never remove the
# out-of-tmproot /tmp/fm-<id> root the spawn creates.
HERDR_CASE_DIR=
herdr_case_or_skip() {  # <name> <id> [session] [surviving-pane]
  HERDR_CASE_DIR=
  command -v jq >/dev/null 2>&1 || return 1
  HERDR_CASE_DIR=$(new_case "$1" "$2")
  add_herdr_ship_task "$HERDR_CASE_DIR" "$2" "${3:-fmlab}" "${4:-%7}"
  make_herdr_stub "$HERDR_CASE_DIR"
  return 0
}

test_herdr_relaunch_resumes_only_the_registered_pi_session() {
  local dir out rc=0 command registered
  for registered in pi claude; do
    herdr_case_or_skip "resume-$registered" "resume-$registered" || {
      echo "skip - herdr relaunch needs jq (the herdr adapter parses JSON with it)"
      return 0
    }
    dir=$HERDR_CASE_DIR
    rm -f "$dir/fake/herdr-stopped"
    sed -i 's/^harness=claude$/harness=pi/' "$dir/home/state/resume-$registered.meta"
    # Keep the pane's status authority registered to an existing Pi session,
    # while process-info proves that its previous agent has exited.
    printf '{"result":{"agent":{"agent":"%s","agent_status":"idle","agent_session":{"kind":"path","value":"/tmp/pi-bound-session.jsonl"}}}}\n' \
      "$registered" > "$dir/fake/herdr-agent-registration"
    echo "agent_session_id=11111111-1111-4111-8111-111111111111" >> "$dir/home/state/resume-$registered.meta"
    out=$(run_spawn "$dir" "resume-$registered" --relaunch --harness pi) || rc=$?
    expect_code 0 "$rc" "Herdr Pi relaunch should complete ($registered registration)"$'\n'"$out"
    command=$(cat "$dir/fake/launched-command")
    if [ "$registered" = pi ]; then
      assert_contains "$command" "--session '/tmp/pi-bound-session.jsonl'" \
        "the replacement Pi must resume the session that owns Herdr status authority"
      assert_not_contains "$command" "--session-id" "a bound-session relaunch must not pass a second session flag"
      assert_not_contains "$(cat "$dir/home/state/resume-$registered.meta")" "agent_session_id=" \
        "the record must not name a session id the running session does not carry"
    else
      assert_not_contains "$command" "--session '" \
        "a Pi replacement must not resume a foreign adapter's conversation"
      assert_not_contains "$(cat "$dir/home/state/resume-$registered.meta")" "11111111-1111-4111-8111-111111111111" \
        "a fresh replacement must record its own new session id"
      [[ "$(grep '^agent_session_id=' "$dir/home/state/resume-$registered.meta" | cut -d= -f2-)" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] \
        || fail "a fresh replacement must record a newly minted session id"
      assert_contains "$command" "--session-id '" "a fresh replacement must fix its new session id at launch"
    fi
    rc=0
  done
  pass "fm-spawn --relaunch: resumes the bound Pi session only for a Pi registration"
}

test_herdr_reclaim_adopts_a_pane_that_outlived_its_server() {
  local dir out rc=0 log stray
  herdr_case_or_skip gone-herdr rl68 || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR

  out=$(run_spawn "$dir" rl68 --relaunch --harness claude) || rc=$?
  log=$(cat "$dir/fake/herdr-log")
  expect_code 0 "$rc" "a pane that outlived its stopped server is adoptable"$'\n'"$out"$'\n'"$log"

  assert_contains "$log" "server --session fmlab" \
    "the reclaim must bring the RECORDED session's server back before deciding anything"
  assert_contains "$log" "agent get %7 --session fmlab" \
    "the reclaim must re-read the recorded pane once its server is running"
  assert_not_contains "$log" "workspace create" \
    "adopting a preserved pane must not create a workspace"
  assert_not_contains "$log" "tab create" \
    "adopting a preserved pane must not open a second tab beside it"
  # Every call belongs to the session the record names. A rebind resolves its
  # container from the ambient session instead, which is how the preserved pane
  # ends up orphaned in a workspace nothing points at.
  stray=$(printf '%s\n' "$log" | grep -v -- '--session fmlab$' | grep -v '^status --json$' || true)
  [ -z "$stray" ] || fail "a herdr reclaim touched a session the record does not name: $stray"
  assert_contains "$out" "window=fmlab:%7" "the reclaim should report the adopted endpoint"
  [ "$(meta_field "$dir" rl68 herdr_pane_id)" = '%7' ] \
    || fail "the adopted record's pane id changed, got $(meta_field "$dir" rl68 herdr_pane_id)"
  [ "$(meta_field "$dir" rl68 herdr_tab_id)" = tab1 ] \
    || fail "the adopted record's tab id changed, got $(meta_field "$dir" rl68 herdr_tab_id)"
  [ "$(meta_field "$dir" rl68 window)" = 'fmlab:%7' ] \
    || fail "the adopted record's endpoint moved, got $(meta_field "$dir" rl68 window)"
  assert_contains "$log" "pane send-text %7 " \
    "the replacement's launch brief must be delivered into the adopted pane"
  pass "reclaim: a herdr pane that outlived its stopped server is adopted, never orphaned beside a new tab"
}

test_herdr_exit_reports_already_stopped_when_the_pane_outlived_its_server() {
  local dir out rc=0
  herdr_case_or_skip gone-herdr-exit rl72 || {
    echo "skip - herdr exit needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR

  out=$(run_control "$dir" rl72 exit) || rc=$?
  expect_code 0 "$rc" "a pane that outlived its stopped server holds no agent, which is success"$'\n'"$out"
  assert_contains "$out" "already-stopped" \
    "the endpoint is there and idle, which is the ordinary already-stopped outcome"
  assert_not_contains "$out" "endpoint-gone" \
    "a pane that survived its server's restart was never gone"
  [ "$(meta_field "$dir" rl72 window)" = 'fmlab:%7' ] \
    || fail "exit must leave the recorded endpoint exactly as it found it"
  pass "fm-control exit: a herdr pane that outlived its stopped server is already-stopped, not gone"
}

test_herdr_rebind_stays_in_the_recorded_session() {
  local dir out rc=0 log
  # The record names session `fmlab`; this seat has no ambient HERDR_SESSION, so
  # the adapter's own default is `default`. The recorded pane does NOT come back
  # with the server, so this reclaim really does rebind - and the rebind must
  # land in `fmlab`, never in `default`.
  herdr_case_or_skip gone-herdr-pin rl73 fmlab '%none' || {
    echo "skip - herdr rebind needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR

  out=$(run_spawn "$dir" rl73 --relaunch --harness claude) || rc=$?
  log=$(cat "$dir/fake/herdr-log")
  expect_code 0 "$rc" "a herdr pane that did not survive its server should be rebound"$'\n'"$out"$'\n'"$log"

  assert_contains "$log" "tab create" "a destroyed pane must be replaced by a fresh tab"
  [ -z "$(grep -v -- '--session fmlab$' <<<"$log" | grep -v '^status --json$' || true)" ] \
    || fail "the rebind used a herdr session the record does not name: $log"
  [ "$(meta_field "$dir" rl73 herdr_session)" = fmlab ] \
    || fail "the rebound record left its recorded herdr session, got $(meta_field "$dir" rl73 herdr_session)"
  [ "$(meta_field "$dir" rl73 window)" = 'fmlab:%9' ] \
    || fail "the rebound endpoint should be the new pane in the recorded session, got $(meta_field "$dir" rl73 window)"
  [ "$(meta_field "$dir" rl73 herdr_pane_id)" = '%9' ] \
    || fail "the rebound record should name the pane the reclaim minted, got $(meta_field "$dir" rl73 herdr_pane_id)"
  pass "reclaim: a herdr rebind is created in the session the record names, never the ambient one"
}

test_herdr_reclaim_refuses_an_agent_that_came_back() {
  local dir out rc log
  herdr_case_or_skip gone-herdr-alive rl74 || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR
  # The server was stopped, so the first read says `missing` - but starting it
  # brings the pane AND its agent back. A rebind here would put a second agent
  # in this task's worktree, which is the whole reason absence is re-proven.
  : > "$dir/fake/herdr-agent-live"

  out=$(run_spawn "$dir" rl74 --relaunch --harness claude); rc=$?
  log=$(cat "$dir/fake/herdr-log")
  expect_code 1 "$rc" "a returning agent must refuse, never be duplicated"$'\n'"$out"$'\n'"$log"
  assert_contains "$out" "alive" "the refusal should name the state it actually read"
  assert_not_contains "$log" "tab create" "a refused reclaim must not mint a second tab"
  assert_not_contains "$log" "workspace create" "a refused reclaim must not create a workspace"
  [ "$(meta_field "$dir" rl74 herdr_pane_id)" = '%7' ] \
    || fail "a refused reclaim rewrote the record's pane id"
  pass "reclaim: a herdr agent that came back with its server refuses, so one worktree keeps one agent"
}

test_herdr_reclaim_keeps_the_task_whole() {
  local dir out rc=0 head_before
  herdr_case_or_skip gone-herdr-work rl75 fmlab '%none' || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR
  printf 'landed on the branch\n' > "$dir/wt/committed.txt"
  git -C "$dir/wt" add committed.txt
  git -C "$dir/wt" -c user.email=t@example.com -c user.name=t commit -qm "work in progress"
  head_before=$(git -C "$dir/wt" rev-parse HEAD)
  printf 'never committed\n' > "$dir/wt/dirty.txt"

  # A reclaim rebinds the ENDPOINT and nothing else. Everything that identifies
  # the task must come through untouched: a record row the reclaim does not
  # own, the armed watcher check and the private binding that authorizes it,
  # and the status log the supervisor reads.
  printf '%s\n' "pr=https://example.invalid/pr/7" >> "$dir/home/state/rl75.meta"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$dir/home/state/rl75.check.sh"
  chmod 0700 "$dir/home/state/rl75.check.sh"
  FM_HOME="$dir/home" "$ROOT/bin/fm-check-register.sh" rl75 >/dev/null \
    || fail "could not arm a custom check for the reclaim fixture"
  printf 'working: parked on an approval nobody can answer\n' >> "$dir/home/state/rl75.status"

  out=$(run_control "$dir" rl75 relaunch --note "the pane was destroyed; pick the work back up") || rc=$?
  expect_code 0 "$rc" "the owning seat should be able to reclaim a task whose pane is gone"$'\n'"$out"

  [ "$(git -C "$dir/wt" rev-parse HEAD)" = "$head_before" ] \
    || fail "a reclaim moved the worktree's HEAD"
  [ "$(git -C "$dir/wt" rev-parse --abbrev-ref HEAD)" = "task-rl75" ] \
    || fail "a reclaim changed the worktree's branch"
  assert_contains "$(cat "$dir/wt/dirty.txt")" "never committed" \
    "a reclaim destroyed or rewrote an uncommitted change"
  assert_present "$dir/wt/committed.txt" "a reclaim destroyed committed work"

  [ "$(meta_field "$dir" rl75 worktree)" = "$dir/wt" ] \
    || fail "a reclaim must keep the recorded worktree"
  [ "$(meta_field "$dir" rl75 pr)" = "https://example.invalid/pr/7" ] \
    || fail "a reclaim dropped a record row it does not own"
  assert_present "$dir/home/state/rl75.check.sh" "a reclaim retired the task's armed check"
  assert_present "$dir/home/state/rl75.check-trust" "a reclaim broke the armed check's registration"
  assert_contains "$(cat "$dir/home/state/rl75.status")" "parked on an approval nobody can answer" \
    "a reclaim truncated the status log"
  assert_contains "$(cat "$dir/home/data/rl75/brief.md")" "the pane was destroyed" \
    "the replacement must inherit the progress note"
  [ "$(journal_field "$dir" rl75 exit_result)" = endpoint-gone ] \
    || fail "the transaction should record that the endpoint was already gone"
  pass "reclaim: a herdr reclaim rebinds the endpoint and leaves the whole rest of the task alone"
}

test_herdr_rebind_failure_from_a_plain_shell_names_the_real_cause() {
  local dir out rc
  # No HERDR_* env at all, which is how an operator reclaims from ssh or cron.
  # The adapter's ambient session then reads `default` while the record names
  # `fmlab`, but the cross-session launcher guard was never consulted - this
  # seat claims no launcher pane, so placement fell back to the recorded
  # session's labeled container and the container failed for its own reason.
  herdr_case_or_skip gone-herdr-plain rl77 fmlab '%none' || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR
  : > "$dir/fake/herdr-workspace-create-fails"

  out=$(run_spawn "$dir" rl77 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "a container that cannot be ensured must refuse"$'\n'"$out"
  assert_contains "$out" "fmlab" "the refusal should name the session the reclaim was targeting"
  assert_not_contains "$out" "this seat is running in herdr session" \
    "a seat with no launcher pane never hit the cross-session guard, so the refusal must not blame one"
  assert_not_contains "$out" "a reclaim never moves a task to another session" \
    "the operator must not be sent to re-run from another seat when that would not help"
  pass "reclaim: a rebind refused from a plain shell reports the real cause, not a fabricated session mismatch"
}

test_herdr_reclaim_of_an_unseeded_secondmate_refuses_before_launch() {
  local dir out rc
  herdr_case_or_skip gone-herdr-secondmate rl76 fmlab '%none' || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR
  printf '%s\n' "kind=secondmate" "home=$dir/wt" >> "$dir/home/state/rl76.meta"

  out=$(run_spawn "$dir" rl76 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "a secondmate reclaim must validate the seeded home before launch"
  assert_contains "$out" "not a seeded secondmate home" "the refusal should name the missing home precondition"
  assert_not_contains "$(cat "$dir/fake/herdr-log")" "tab create" \
    "the refusal must happen before any endpoint is created"
  pass "reclaim: an unseeded secondmate home refuses before creating an endpoint"
}

test_relaunch_reverifies_an_already_in_flight_item_instead_of_rewriting_it() {
  local dir out rc=0
  command -v tasks-axi >/dev/null 2>&1 || {
    pass "skipped: tasks-axi is not installed, so the backlog transition is inert"
    return 0
  }
  fm_tasks_axi_compatible || {
    pass "skipped: installed tasks-axi predates ${FM_TASKS_AXI_MIN}, so dispatch refuses automatic backlog transitions"
    return 0
  }
  dir=$(new_case reverify rl40)
  add_ship_task "$dir" rl40 claude
  seed_backlog "$dir" rl40 in_flight
  break_tasks_axi_start "$dir"

  out=$(run_control "$dir" rl40 relaunch --note "picking the work back up") || rc=$?
  expect_code 0 "$rc" "a relaunch must not re-run a transition the row already reflects"$'\n'"$out"
  [ "$(backlog_state "$dir" rl40)" = in_flight ] \
    || fail "a relaunch changed an already In-flight item to $(backlog_state "$dir" rl40)"
  pass "relaunch re-reads the backlog item instead of blindly re-running the transition"
}

test_relaunch_moves_a_drifted_item_back_in_flight() {
  local dir out rc=0
  command -v tasks-axi >/dev/null 2>&1 || {
    pass "skipped: tasks-axi is not installed, so the backlog transition is inert"
    return 0
  }
  fm_tasks_axi_compatible || {
    pass "skipped: installed tasks-axi predates ${FM_TASKS_AXI_MIN}, so dispatch refuses automatic backlog transitions"
    return 0
  }
  dir=$(new_case drifted rl41)
  add_ship_task "$dir" rl41 claude
  seed_backlog "$dir" rl41 queued

  out=$(run_control "$dir" rl41 relaunch --note "picking the work back up") || rc=$?
  expect_code 0 "$rc" "a relaunch onto a drifted item should succeed"$'\n'"$out"
  [ "$(backlog_state "$dir" rl41)" = in_flight ] \
    || fail "a relaunch left its item at $(backlog_state "$dir" rl41)"
  pass "relaunch heals an item that drifted out of In flight while the task stayed live"
}

test_away_branch_relaunch_accepts_existing_dispatchable_items() {
  local dir id out rc state
  command -v tasks-axi >/dev/null 2>&1 || {
    pass "skipped: tasks-axi is not installed, so the backlog transition is inert"
    return 0
  }
  fm_tasks_axi_compatible || {
    pass "skipped: installed tasks-axi predates ${FM_TASKS_AXI_MIN}, so dispatch refuses automatic backlog transitions"
    return 0
  }

  for state in in_flight queued; do
    id="rl-away-$state"
    dir=$(new_case "away-$state" "$id")
    add_ship_task "$dir" "$id" claude
    seed_backlog "$dir" "$id" "$state"
    FM_HOME="$dir/home" "$ROOT/bin/fm-afk-contract.sh" enter --spend 1 >/dev/null \
      || fail "away entry failed for a $state relaunch"

    rc=0
    out=$(FM_SUPERVISION_ACTOR=branch run_control "$dir" "$id" relaunch \
      --note "continue the existing task under away supervision") || rc=$?
    expect_code 0 "$rc" "the away branch must relaunch an existing $state item"$'\n'"$out"
    assert_contains "$out" "relaunched $id" \
      "the away branch did not complete the existing $state task's relaunch"
    [ "$(backlog_state "$dir" "$id")" = in_flight ] \
      || fail "the away branch left a relaunched $state item at $(backlog_state "$dir" "$id")"
  done
  pass "away supervision relaunches existing In-flight and queued items under the saturated fresh-spawn spend cap"
}

test_exit_and_relaunch_remove_the_dialog_file() {
  local dir out rc
  dir=$(new_case dialog-file-exit rl70)
  add_ship_task "$dir" rl70 claude
  out=$(run_control "$dir" rl70 exit); rc=$?
  expect_code 0 "$rc" "exit should stop the agent"$'\n'"$out"
  [ ! -e "$dir/home/state/rl70.composer-dialog" ] \
    || fail "exit should remove the dialog file"

  dir=$(new_case dialog-file-relaunch rl71)
  add_ship_task "$dir" rl71 claude
  out=$(run_control "$dir" rl71 relaunch --note "replace the agent"); rc=$?
  expect_code 0 "$rc" "relaunch should replace the agent"$'\n'"$out"
  [ ! -e "$dir/home/state/rl71.composer-dialog" ] \
    || fail "relaunch should remove the dialog file"
  pass "fm-control removes the dialog file after exit and after relaunch"
}

# The lock release removes paths at or under the control lock with rm, so a
# recording rm sees the state directory at the moment of release without a
# second overlapping command.
test_exit_removes_the_dialog_file_before_releasing_the_lock() {
  local dir out rc lock sink trace
  dir=$(new_case dialog-file-order rl72)
  add_ship_task "$dir" rl72 claude
  lock="$dir/home/state/.control-rl72.lock"
  sink="$dir/home/state/rl72.composer-dialog"
  trace="$dir/fake/rm-trace"
  cat > "$dir/fakebin/rm" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  case "\$arg" in
    "$lock"|"$lock"/*)
      if [ -e "$sink" ]; then echo present; else echo absent; fi >> "$trace"
      break
      ;;
  esac
done
exec "$(command -v rm)" "\$@"
SH
  chmod +x "$dir/fakebin/rm"
  out=$(run_control "$dir" rl72 exit); rc=$?
  expect_code 0 "$rc" "exit should stop the agent"$'\n'"$out"
  [ ! -e "$lock" ] || fail "exit should release the control lock"
  [ "$(tail -n 1 "$trace" 2>/dev/null)" = absent ] \
    || fail "the dialog file must be gone when the control lock is released, got: $(cat "$trace" 2>/dev/null)"
  pass "fm-control exit removes the dialog file before it releases the control lock"
}

# A relaunch must bring a loadout worker back on its recorded role and
# workflows lever, never on the home's defaults.
test_relaunch_reuses_recorded_loadout_and_workflows() {
  local dir out stub
  dir=$(new_case loadoutreuse rl90)
  add_ship_task "$dir" rl90 claude
  printf 'loadout=implement\nworkflows=on\n' >> "$dir/home/state/rl90.meta"
  mkdir -p "$dir/home/config"
  stub="$dir/loadout-line"
  cat > "$stub" <<SH
#!/bin/sh
printf '%s\n' "\$@" > "$dir/loadout.argv"
printf '%s' '{"tools":"Bash,Read","settings":"{}","mcp":"{\\"mcpServers\\":{}}","setting_sources":"all","permission_args":["--dangerously-skip-permissions"],"plugin_args":[],"design_args":[]}'
SH
  chmod +x "$stub"
  printf '%s\n' "$stub" > "$dir/home/config/loadout-command"
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl90 --relaunch)
  assert_contains "$out" "spawned rl90 harness=claude" "the loadout relaunch should complete"
  assert_equals "implement" "$(grep -A1 -x -- --role "$dir/loadout.argv" | tail -n 1)" \
    "the relaunch should ask the loadout command for the recorded role"
  assert_contains "$(cat "$dir/fake/literal")" "env -u CLAUDE_CODE_DISABLE_WORKFLOWS" \
    "the relaunch should keep the recorded workflows lever on"
  assert_contains "$(cat "$dir/fake/literal")" "'--tools' 'Bash,Read,Workflow'" \
    "the relaunch should start on the role's launch string, with Workflow added by the lever (#5101)"
  assert_equals "implement" "$(meta_field "$dir" rl90 loadout)" "the republished record should keep the role"
  assert_equals "on" "$(meta_field "$dir" rl90 workflows)" "the republished record should keep the lever"
  pass "fm-spawn --relaunch: a loadout worker comes back on its recorded role and workflows lever"
}

test_relaunch_off_opencode_removes_tracked_wiring
test_exit_and_relaunch_remove_the_dialog_file
test_exit_removes_the_dialog_file_before_releasing_the_lock
test_same_harness_relaunch_keeps_identity_and_reuses_the_endpoint
test_relaunch_finishes_when_the_background_picker_opens
test_relaunch_revives_a_pane_the_exit_left_dead
test_relaunch_refuses_when_the_dead_pane_came_back
test_relaunch_under_account_rules_reports_the_switch
test_secondmate_relaunch_pre_check_and_launch_match_the_same_project_rule
test_secondmate_relaunch_refuses_a_stale_stored_login_before_stop
test_relaunch_refuses_before_exit_when_the_composer_holds_pending_text
test_relaunch_refuses_before_exit_when_the_composer_state_is_unproven
test_relaunch_clears_a_leftover_doorbell_before_exit
test_relaunch_keeps_a_doorbell_with_added_text
test_relaunch_stops_clearing_when_text_appears
test_relaunch_from_linked_home_preserves_recorded_worktree
test_relaunch_preserves_durable_task_metadata
test_relaunch_restarts_the_required_skill_proof_window
test_traced_relaunch_keeps_an_armed_pr_poll_authenticated
test_relaunch_serializes_concurrent_durable_metadata_publication
test_disabled_relaunch_clears_prior_trace_context
test_relaunch_appends_the_progress_note_to_the_instructions
test_relaunch_note_inbox_listing_is_safe_on_empty_inbox
test_relaunch_requires_a_note_for_a_ship_task
test_harness_switch_moves_the_record_and_clears_prior_wiring
test_refused_relaunch_onto_polytoken_keeps_the_project_hook_layer
test_refused_polytoken_profile_leaves_the_running_agent
test_relaunch_from_a_raw_polytoken_launch_keeps_the_project_layers
test_harness_switch_does_not_carry_the_old_profile_axes
test_harness_switch_resolves_a_prefixed_recorded_harness
test_prefixed_recorded_harness_requires_explicit_replacement
test_same_harness_relaunch_keeps_the_profile_axes
test_worker_omp_profile_survives_relaunch_and_refuses_before_stop
test_native_ultra_relaunch_preserves_profile_and_rejects_before_stop
test_signed_out_worker_account_pin_refuses_before_stop
test_worker_account_pin_follows_the_relaunch
test_secondmate_account_pin_follows_relaunch_and_refuses_before_stop
test_pi_exclude_tools_follow_the_relaunch
test_workflow_scout_onto_unverified_skill_form_refuses_before_stop
test_exclude_tools_refusals_happen_before_the_agent_stops
test_mac_placement_refusal_happens_before_the_agent_stops
test_explicit_model_wins_over_the_recorded_one
test_relaunch_onto_an_unverified_harness_is_refused
test_prior_harness_turnend_registry_entry_is_cleared
test_wiring_removal_failure_refuses_before_replacement_arm
test_turnend_auth_paths_are_owned_by_the_control_adapter
test_secondmate_relaunch_picks_up_the_configured_harness_pin
test_secondmate_claude_relaunch_keeps_local_settings
test_secondmate_relaunch_lands_on_the_per_mate_pin
test_secondmate_relaunch_uses_the_default_for_an_unpinned_mate
test_secondmate_relaunch_with_a_legacy_pin_file_uses_the_first_line
test_secondmate_relaunch_refuses_an_unreadable_configured_pin_before_stop
test_secondmate_relaunch_ignores_invalid_configured_effort_before_stop
test_secondmate_relaunch_onto_a_crewmate_only_adapter_refuses_before_stop
test_explicit_secondmate_harness_ignores_configured_profile_axes
test_ship_relaunch_ignores_the_crew_harness_config
test_spawn_relaunch_without_a_harness_reuses_the_recorded_one
test_spawn_relaunch_of_promoted_scout_uses_the_recorded_branch
test_promoted_scout_relaunch_receives_the_current_delivery_contract
test_prefixed_prior_harness_wiring_is_still_retired
test_muse_session_binding_is_retired_on_a_harness_switch
test_cursor_session_binding_is_retired_on_a_harness_switch

# --- agent session identity and the resume verb -----------------------------

uuid_in() {  # <text> <flag> -> the quoted value following <flag>
  printf '%s\n' "$1" | sed -n "s/.*$2 '\([0-9a-f-]*\)'.*/\1/p" | tail -1
}

test_relaunch_fixes_a_fresh_session_id_in_launch_and_record() {
  local dir out rc first second id=rl-sid
  dir=$(new_case sid "$id")
  add_ship_task "$dir" "$id" claude
  out=$(run_control "$dir" "$id" relaunch --note "first restart"); rc=$?
  expect_code 0 "$rc" "a claude relaunch should succeed"$'\n'"$out"
  first=$(uuid_in "$(cat "$dir/fake/literal")" --session-id)
  [[ "$first" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] \
    || fail "the launch must fix a UUID session id, got '$first'"$'\n'"$(cat "$dir/fake/literal")"
  [ "$(meta_field "$dir" "$id" agent_session_id)" = "$first" ] \
    || fail "the record must carry the session id the launch fixed"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" relaunch --note "second restart"); rc=$?
  expect_code 0 "$rc" "a second relaunch should succeed"$'\n'"$out"
  second=$(uuid_in "$(cat "$dir/fake/literal")" --session-id)
  [ -n "$second" ] && [ "$second" != "$first" ] \
    || fail "a default relaunch restarts from the brief on a NEW session, got '$second' after '$first'"
  assert_not_contains "$(cat "$dir/fake/literal")" "--resume" "a default relaunch must not resume"
  assert_grep "Firstmate operational input waiting: read" "$dir/fake/literal" \
    "a default relaunch still launches from the brief"
  [ "$(meta_field "$dir" "$id" agent_session_id)" = "$second" ] \
    || fail "the record must follow the new session id"
  pass "fm-control relaunch: every launch fixes a fresh session id and records it; restart stays the default"
}

test_pi_relaunch_fixes_a_fresh_session_id() {
  local dir out rc sid id=rl-pisid
  dir=$(new_case pisid "$id")
  add_ship_task "$dir" "$id" pi
  printf pi > "$dir/fake/command"
  printf pi > "$dir/fake/becomes"
  printf '#!/usr/bin/env bash\nprintf "Options:\\n"\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"
  out=$(run_control "$dir" "$id" relaunch --note "pi restart"); rc=$?
  expect_code 0 "$rc" "a Pi relaunch should succeed"$'\n'"$out"
  sid=$(uuid_in "$(cat "$dir/fake/literal")" --session-id)
  [ -n "$sid" ] && [ "$(meta_field "$dir" "$id" agent_session_id)" = "$sid" ] \
    || fail "a Pi launch must fix and record its session id, got '$sid'"$'\n'"$(cat "$dir/fake/literal")"
  pass "fm-control relaunch: a Pi launch fixes and records its session id"
}

test_resume_returns_the_recorded_session() {
  local dir out rc harness id lit sid=0f9e8d7c-1111-4222-8333-444455556666
  for harness in claude pi; do
    id=rs-$harness
    dir=$(new_case "resume-$harness" "$id")
    add_ship_task "$dir" "$id" "$harness"
    printf '%s' "$harness" > "$dir/fake/command"
    printf '%s' "$harness" > "$dir/fake/becomes"
    printf '#!/usr/bin/env bash\nprintf "Options:\\n"\n' > "$dir/fakebin/pi"
    chmod +x "$dir/fakebin/pi"
    echo "agent_session_id=$sid" >> "$dir/home/state/$id.meta"
    cp "$dir/home/data/$id/brief.md" "$dir/brief-before"
    out=$(run_control "$dir" "$id" resume); rc=$?
    expect_code 0 "$rc" "a $harness resume should succeed"$'\n'"$out"
    assert_contains "$out" "resumed $id harness=$harness session=$sid" "the outcome should name the session resumed"
    lit=$(cat "$dir/fake/literal")
    case "$lit" in
      */exit*|*/quit*) ;;
      *) fail "resume must stop the running agent first"$'\n'"$lit" ;;
    esac
    if [ "$harness" = claude ]; then
      assert_contains "$lit" "--resume '$sid'" "claude must resume the recorded session"
      assert_not_contains "$lit" "--session-id" "a claude resume must not also fix a new id"
    else
      assert_contains "$lit" "--session-id '$sid'" "pi must reopen the recorded session id"
    fi
    [ "$(meta_field "$dir" "$id" agent_session_id)" = "$sid" ] \
      || fail "a resume must keep the recorded session id"
    cmp -s "$dir/brief-before" "$dir/home/data/$id/brief.md" \
      || fail "a resume must not rewrite the instructions the session already holds"
    [ "$(journal_field "$dir" "$id" phase)" = complete ] || fail "the resume journal should end complete"
  done
  pass "fm-control resume: claude and pi relaunch onto the recorded session, not a fresh one"
}

test_secondmate_plugins_survive_relaunch_and_resume() {
  local dir sm out rc verb label lit id=seat-trial sid=0f9e8d7c-1111-4222-8333-444455557788
  for verb in relaunch resume; do
    for label in mapped unmapped; do
      dir=$(new_case "seat-$verb-$label" "$id")
      sm="$dir/smhome"
      mkdir -p "$sm/bin" "$sm/data" "$sm/state" "$dir/home/config" "$dir/home/data/$id"
      git -C "$sm" init -q -b main || fail "could not initialize scratch secondmate"
      printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
      printf '# Firstmate\n' > "$sm/AGENTS.md"
      printf '# charter\n' > "$sm/data/charter.md"
      printf '# charter\n' > "$dir/home/data/$id/brief.md"
      printf 'claude\n' > "$dir/home/config/secondmate-harness"
      printf '%s' "$sm" > "$dir/fake/cwd"
      {
        printf 'window=fmses:fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
        printf 'home=%s\nworktree=%s\nproject=%s\n' "$sm" "$sm" "$sm"
        printf 'harness=claude\nkind=secondmate\nmode=secondmate\nyolo=off\nmodel=default\neffort=default\nagent_session_id=%s\n' "$sid"
      } > "$dir/home/state/$id.meta"
      printf '%s\n' "$dir/map.json" > "$dir/home/config/secondmate-seat-plugins"
      node - "$dir/map.json" "$label" <<'JS' || fail "could not write seat map"
const fs = require('fs');
const [file, label] = process.argv.slice(2);
fs.writeFileSync(file, JSON.stringify({seats: {[label === 'mapped' ? 'fm-seat-trial' : 'fm-other']: {launch: {plugin_dirs: ['/plugins/seat trial'], settings: {env: {TRIAL_VERSION: 'v5'}, skillOverrides: {implement: 'on', 'writing-for-agents': 'user-invocable-only'}}, disallowed_tools: ['WebFetch', 'WebSearch']}}}}));
JS
      out=$(run_control "$dir" "$id" "$verb"); rc=$?
      expect_code 0 "$rc" "secondmate $label $verb should succeed: $out"
      lit=$(cat "$dir/fake/literal")
      if [ "$label" = mapped ]; then
        assert_contains "$lit" "--plugin-dir '/plugins/seat trial'" "seat plugin must reach the new Claude command"
        assert_equals v5 "$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).env.TRIAL_VERSION' "$dir/home/state/$id.claude-settings.json")" "seat env must survive lifecycle replacement"
        assert_contains "$lit" "--disallowedTools 'WebFetch,WebSearch'" "web tool exclusions must survive lifecycle replacement"
        assert_equals user-invocable-only "$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).skillOverrides["writing-for-agents"]' "$dir/home/state/$id.claude-settings.json")" "typed-only skill posture must survive lifecycle replacement"
      else
        assert_not_contains "$lit" '--plugin-dir' "unmapped seat must stay unchanged"
        assert_not_contains "$lit" '--disallowedTools' "unmapped seat must retain native web tools"
      fi
      if [ "$verb" = resume ]; then
        assert_contains "$lit" "--resume '$sid'" "plugin launch must still resume the recorded session"
      fi
    done
  done
  pass "secondmate seat plugins survive relaunch and exact-session resume; unmapped seats stay unchanged"
}

# A stale relaunch journal from an earlier Fable launch (state/<id>.control-relaunch
# and its .meta-prior, still named by control_relaunch_tx) must never choose the
# model: every relaunch and resume path launches the configured pin.
test_secondmate_relaunch_and_resume_ignore_a_stale_journal_model() {
  local dir sm out rc verb lit id=sm-stalepin sid=0f9e8d7c-1111-4222-8333-444455559999
  for verb in relaunch resume watch-respawn spawn-relaunch; do
    dir=$(new_case "stalepin-$verb" "$id")
    sm="$dir/smhome"
    mkdir -p "$sm/bin" "$sm/data" "$sm/state" "$dir/home/config" "$dir/home/data/$id"
    git -C "$sm" init -q -b main || fail "could not initialize scratch secondmate"
    printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
    printf '# Firstmate\n' > "$sm/AGENTS.md"
    printf '# charter\n' > "$sm/data/charter.md"
    printf '# charter\n' > "$dir/home/data/$id/brief.md"
    printf 'claude claude-opus-5-5\nmate %s: claude claude-opus-5-5\n' "$id" > "$dir/home/config/secondmate-harness"
    printf '%s' "$sm" > "$dir/fake/cwd"
    {
      printf 'window=fmses:fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
      printf 'home=%s\nworktree=%s\nproject=%s\n' "$sm" "$sm" "$sm"
      printf 'harness=claude\nkind=secondmate\nmode=secondmate\nyolo=off\nmodel=claude-opus-5-5\neffort=default\nagent_session_id=%s\n' "$sid"
      printf 'control_relaunch_tx=15770.20261205T232653Z.7447\n'
    } > "$dir/home/state/$id.meta"
    sed 's/^model=.*/model=claude-fable-5-2/' "$dir/home/state/$id.meta" > "$dir/home/state/$id.control-relaunch.meta-prior"
    printf 'v1\ntask=%s\nphase=complete\nts=2026-12-05T23:28:04Z\nbackend=tmux\nendpoint=fmses:fm-%s\nworktree=%s\nkind=secondmate\nfrom_harness=claude\nfrom_model=claude-fable-5-2\nfrom_effort=default\nto_harness=claude\nto_model=claude-fable-5-2\nto_effort=default\nexit_result=stopped\n' \
      "$id" "$id" "$sm" > "$dir/home/state/$id.control-relaunch"
    if [ "$verb" = spawn-relaunch ]; then
      printf zsh > "$dir/fake/command"
      out=$(run_spawn "$dir" "$id" --relaunch); rc=$?
    elif [ "$verb" = watch-respawn ]; then
      # fm_secondmate_liveness_relaunch's own launch after the endpoint is gone.
      : > "$dir/fake/windows"
      out=$(run_spawn "$dir" "$id" --secondmate); rc=$?
    else
      out=$(run_control "$dir" "$id" "$verb"); rc=$?
    fi
    expect_code 0 "$rc" "secondmate $verb over a stale Fable journal should succeed: $out"
    lit=$(cat "$dir/fake/literal")
    assert_contains "$lit" "--model 'claude-opus-5-5'" "$verb must launch the configured pin"
    assert_not_contains "$lit" "claude-fable" "$verb must not take the stale journal's model"
    [ "$(meta_field "$dir" "$id" model)" = claude-opus-5-5 ] \
      || fail "$verb must record the configured pin, got '$(meta_field "$dir" "$id" model)'"
  done
  pass "secondmate relaunch, resume, and fm-spawn --relaunch launch the configured pin over a stale Fable journal"
}

# Rotation owns agent_session_id in the seat record; the launch receipt can
# legitimately still describe the pre-/clear conversation in the same process.
new_rotated_resume_seat() {  # <case> <id> <pointer>
  local dir sm gen id=$2 current=$3
  local old=6cb92483-1111-4222-8333-444455556666
  dir=$(new_move_seat "$1" "$id" "$old")
  sm=$(meta_field "$dir" "$id" worktree)
  gen=$(bash "$ROOT/bin/fm-busy-event.sh" arm "$dir/home/state" "$id") || fail 'arm rotation fixture'
  printf 'busy_gen=%s\n' "$gen" >> "$dir/home/state/$id.meta"
  printf '{"session_id":"%s","cwd":"%s"}\n' "$old" "$sm" \
    | python3 "$ROOT/bin/fm-launch-verify.py" record-claude "$dir/home/state/$id.launch-readback.json" "$gen" \
    || fail 'record pre-rotation SessionStart'
  # Match self-rotate's pointer update, without altering the launch receipt.
  python3 - "$dir/home/state/$id.meta" "$current" <<'PY' || fail 'rotate seat pointer'
from pathlib import Path
import sys
path = Path(sys.argv[1])
rows = path.read_text().splitlines()
path.write_text('\n'.join('agent_session_id=' + sys.argv[2] if row.startswith('agent_session_id=') else row
                          for row in rows) + '\n')
PY
  printf '%s\n' "$dir"
}

test_secondmate_resume_keeps_the_rotated_session() {
  local dir out rc lit id=rs-rotated
  local old=6cb92483-1111-4222-8333-444455556666
  local current=270a83df-1111-4222-8333-444455556666
  dir=$(new_rotated_resume_seat resume-rotated "$id" "$current")
  out=$(run_control "$dir" "$id" resume); rc=$?
  expect_code 0 "$rc" "rotated secondmate resume should succeed: $out"
  assert_contains "$out" "session=$current" "resume must report the post-rotation conversation, not the launch receipt: $out"
  lit=$(cat "$dir/fake/literal")
  assert_contains "$lit" "--resume '$current'" 'the replacement must reopen the rotated session'
  assert_not_contains "$lit" "--resume '$old'" 'the pre-rotation session must not be reopened'
  assert_equals "$current" "$(meta_field "$dir" "$id" agent_session_id)" 'resume must preserve the rotation-owned pointer'
  pass 'secondmate resume keeps the rotated session despite a same-generation pre-rotation launch receipt'
}

test_secondmate_resume_refuses_a_malformed_pointer() {
  local dir out rc id=rs-invalid-pointer
  dir=$(new_rotated_resume_seat resume-invalid-pointer "$id" not-a-session)
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(run_control "$dir" "$id" resume); rc=$?
  expect_code 1 "$rc" "malformed authoritative pointer must refuse: $out"
  assert_contains "$out" 'invalid Claude session id' 'the refusal names the malformed pointer'
  assert_equals claude "$(cat "$dir/fake/command")" 'a malformed pointer must not stop the live agent'
  [ ! -s "$dir/fake/literal" ] || fail 'a malformed pointer must send no lifecycle input'
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail 'a refusal must not repair the pointer from the receipt'
  pass 'secondmate resume refuses a malformed authoritative pointer before stopping the agent'
}

test_resume_of_a_stopped_agent_relaunches_its_session() {
  local dir out rc id=rs-stopped sid=0f9e8d7c-1111-4222-8333-444455557777
  dir=$(new_case resume-stopped "$id")
  add_ship_task "$dir" "$id" claude
  printf zsh > "$dir/fake/command"
  echo "agent_session_id=$sid" >> "$dir/home/state/$id.meta"
  out=$(run_control "$dir" "$id" resume --note "you were stopped for a host restart"); rc=$?
  expect_code 0 "$rc" "resuming an already-stopped agent should succeed"$'\n'"$out"
  assert_contains "$(cat "$dir/fake/literal")" "--resume '$sid'" "the stopped session must be resumed"
  assert_contains "$(cat "$dir/home/state/$id.resume-prompt.md")" "you were stopped for a host restart" \
    "the resume note must reach the resumed session's first prompt"
  pass "fm-control resume: a stopped agent comes back on its recorded session with the note"
}

test_resume_refuses_before_stop_without_a_session_or_resume_form() {
  local dir out rc id
  id=rs-none
  dir=$(new_case resume-none "$id")
  add_ship_task "$dir" "$id" claude
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(run_control "$dir" "$id" resume); rc=$?
  expect_code 1 "$rc" "a record with no session id cannot be resumed"
  assert_contains "$out" "records no agent session id" "the refusal should name the missing id"
  assert_contains "$out" "relaunch" "the refusal should point at relaunch"
  assert_not_contains "$(cat "$dir/fake/literal")" "/exit" "a refused resume must not stop the agent"
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "a refused resume must leave the record untouched"

  id=rs-codex
  dir=$(new_case resume-codex "$id")
  add_ship_task "$dir" "$id" codex
  printf codex > "$dir/fake/command"
  echo "agent_session_id=0f9e8d7c-1111-4222-8333-444455558888" >> "$dir/home/state/$id.meta"
  out=$(run_control "$dir" "$id" resume); rc=$?
  expect_code 1 "$rc" "codex has no verified resume form"
  assert_contains "$out" "no verified resume" "the refusal should name the missing resume form"
  assert_not_contains "$(cat "$dir/fake/literal")" "/exit" "a refused resume must not stop the agent"

  out=$(run_control "$dir" "$id" resume --harness claude); rc=$?
  expect_code 1 "$rc" "resume keeps the recorded profile"
  assert_contains "$out" "apply to 'relaunch' only" "profile axes belong to relaunch"
  pass "fm-control resume: refuses before stopping anything without a recorded session or a resume form"
}

test_resume_uses_the_config_dir_that_holds_the_session() {
  local dir out rc id=rs-transcript sid=0a88f8a7-cae5-4d49-b81d-eb86b5c55b8b
  local ordinary recorded
  dir=$(new_case resume-transcript "$id")
  add_ship_task "$dir" "$id" claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 2 1:10:10 2:50:50
  mkdir -p "$dir/home/config"
  printf 'forbid 3\n' > "$dir/home/config/account-rules"
  ordinary="$dir/user-home/.claude"
  recorded="$dir/sessions/1"
  mkdir -p "$ordinary/projects/proj" "$recorded/projects/proj"
  printf '{}\n' > "$ordinary/.credentials.json"
  printf '{}\n' > "$recorded/.credentials.json"
  printf '{}\n' > "$ordinary/projects/proj/$sid.jsonl"
  {
    printf '%s\n' "agent_session_id=$sid"
    printf '%s\n' 'account=cswap:1' 'account_override=cswap:1'
    printf 'account_root=%s\n' "$recorded"
  } >> "$dir/home/state/$id.meta"
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(run_control "$dir" "$id" resume); rc=$?
  expect_code 0 "$rc" "resume should launch under the store that holds the transcript"$'\n'"$out"
  assert_contains "$(cat "$dir/fake/literal")" "--resume '$sid'" "the recorded session must still be resumed"
  assert_not_contains "$(cat "$dir/fake/literal")" "cswap run 1" \
    "a transcript only in the ordinary store must not resume through the recorded cswap profile"
  # The successful resume rewrites account_root to the ordinary store. Put the
  # recorded pin back so the next checks still see two distinct config dirs.
  awk -v root="$recorded" -F= '
    $1 == "account_root" { print "account_root=" root; next }
    $1 == "account" { print "account=cswap:1"; next }
    $1 == "account_override" { print "account_override=cswap:1"; next }
    { print }
  ' "$dir/home/state/$id.meta" > "$dir/home/state/$id.meta.restored"
  mv "$dir/home/state/$id.meta.restored" "$dir/home/state/$id.meta"

  # Ordinary resume must still use the recorded root when only it owns the
  # transcript, despite the account-move exception for explicit destinations.
  mv "$ordinary/projects/proj/$sid.jsonl" "$recorded/projects/proj/$sid.jsonl"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" resume); rc=$?
  expect_code 0 "$rc" "ordinary resume must retain its recorded transcript root: $out"
  assert_equals "$recorded" "$(meta_field "$dir" "$id" account_root)" "ordinary resume keeps the recorded root"
  assert_contains "$(cat "$dir/fake/literal")" "CLAUDE_CONFIG_DIR='$recorded'" "ordinary resume launches under the recorded root"
  printf '{}\n' > "$ordinary/projects/proj/$sid.jsonl"
  cp "$dir/home/state/$id.meta" "$dir/meta-two"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" resume); rc=$?
  expect_code 1 "$rc" "a session in two config dirs must refuse"$'\n'"$out"
  assert_contains "$out" "$recorded" "the refusal must name the recorded config dir"
  assert_contains "$out" "$ordinary" "the refusal must name the ordinary config dir"
  assert_contains "$out" "account=cswap:1 and account_root=$recorded" \
    "the refusal must name the record rows that may be stale"
  assert_contains "$out" "account_root=$(cd "$ordinary" && pwd -P) " \
    "the refusal must name the account_root value that would match the other copy"
  cmp -s "$dir/home/state/$id.meta" "$dir/meta-two" || fail "an ambiguous-transcript refusal must not rewrite the record"
  assert_not_contains "$(cat "$dir/fake/literal")" "/exit" "an ambiguous transcript must not stop the agent"
  rm -f "$ordinary/projects/proj/$sid.jsonl" "$recorded/projects/proj/$sid.jsonl"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" resume); rc=$?
  expect_code 1 "$rc" "a session in neither config dir must refuse"$'\n'"$out"
  assert_contains "$out" "$recorded" "the missing-transcript refusal must name the recorded config dir"
  assert_contains "$out" "$ordinary" "the missing-transcript refusal must name the ordinary config dir"
  assert_not_contains "$(cat "$dir/fake/literal")" "/exit" "a missing transcript must not stop the agent"
  pass "fm-control resume: launches under the unique transcript store, or refuses both paths before stop"
}

test_account_move_resumes_restores_and_persists() {
  local dir id=account-proof out rc sid=8c7ad320-1111-4222-8333-444455558888 root
  dir=$(new_case account-move "$id")
  add_ship_task "$dir" "$id" claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 1:10:10 4:0:0
  # Distinct login roots share the exact transcript, not the authentication
  # pin: an explicit account destination must outrank ordinary resume's root.
  root="$dir/sessions/1"
  mkdir -p "$root/sessions" "$dir/user-home/.claude/projects/test" "$dir/sessions/4/sessions" "$dir/bridge"
  ln -s "$dir/user-home/.claude/projects" "$root/projects"
  printf '{}\n' > "$root/.credentials.json"
  printf '{}\n' > "$root/projects/test/$sid.jsonl"
  printf 'retained draft  ' > "$dir/fake/composer"
  cp "$dir/fake/composer" "$dir/expected-draft"
  printf '%s\n' "agent_session_id=$sid" "account=$root" "account_root=$root" "claude_draft_dir=$dir/bridge" >> "$dir/home/state/$id.meta"
  # Real live parent PID; only ps's platform-dependent labels are synthetic.
  python3 - "$root" "$dir/sessions/4" "$$" "$sid" "$dir/wt" <<'PY'
import json,pathlib,sys
root,target,pid,sid,cwd=sys.argv[1:]
record={'pid':int(pid),'sessionId':sid,'cwd':cwd,'status':'idle','procStart':'Fri Nov 6 10:00:00 2026'}
for directory in (root,target):
    # The resumed process can start a turn immediately; its identity is still
    # the same session even while busy. Only the SOURCE must be idle to move.
    record['status'] = 'idle' if directory == root else 'busy'
    pathlib.Path(directory,'sessions',pid+'.json').write_text(json.dumps(record))
PY
  cat > "$dir/fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"-p $FM_FAKE_NATIVE_PID -o comm="*) printf '/synthetic/claude\n' ;;
  *"-p $FM_FAKE_NATIVE_PID -o lstart="*) printf 'Fri Nov 6 10:00:00 2026\n' ;;
  *) exec /bin/ps "$@" ;;
esac
SH
  cat > "$dir/fakebin/claude" <<'SH'
#!/usr/bin/env bash
[ -n "${USER:-}" ] && [ -n "${LOGNAME:-}" ] || exit 1
[ -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json" ] || exit 1
if [ -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/auth.json" ]; then
  cat "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/auth.json"
  exit
fi
email=a4@example.test
[ ! -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/wrong-account" ] || email=wrong@example.test
printf '{"loggedIn":true,"authMethod":"claude.ai","email":"%s","orgId":null}\n' "$email"
SH
  chmod +x "$dir/fakebin/ps" "$dir/fakebin/claude"
  export FM_FAKE_EDITOR_HELPER="$ROOT/bin/fm-claude-draft.py" FM_FAKE_ACCOUNT_ID="$id" FM_FAKE_NATIVE_PID=$$
  out=$(run_control "$dir" "$id" account 4); rc=$?
  expect_code 0 "$rc" "account move should succeed: $out"
  assert_contains "$out" 'account-moved' "success follows verification"
  assert_grep "agent_session_id=$sid" "$dir/home/state/$id.meta" "account move keeps the session"
  assert_grep 'account_override=cswap:4' "$dir/home/state/$id.meta" "future launches keep the chosen account"
  assert_equals "$dir/sessions/4" "$(meta_field "$dir" "$id" account_root)" "the explicit destination outranks the distinct recorded root"
  assert_contains "$(cat "$dir/fake/literal")" "CLAUDE_CONFIG_DIR='$dir/sessions/4'" "replacement launches under the destination login root"
  assert_grep "--resume '$sid'" "$dir/fake/literal" "the actual replacement resumes the original ID"
  assert_not_contains "$(cat "$dir/fake/literal")" 'Firstmate operational input waiting:' "account moves submit no startup prompt"
  cmp -s "$dir/expected-draft" "$dir/fake/composer" || fail "restored draft differs"
  local backup
  backup=$(find "$dir/home/state" -name "$id.composer.*.txt" -print -quit)
  cmp -s "$dir/expected-draft" "$backup" || fail "retained backup differs"
  assert_equals complete "$(journal_field "$dir" "$id" phase)" 'a busy resumed session must complete the transaction'
  assert_not_contains "$out" 'transaction completion could not be persisted' 'postcondition failures are not persistence failures'
  python3 - "$dir/sessions/4/sessions/$$.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
record = json.loads(path.read_text())
record['status'] = 'idle'
path.write_text(json.dumps(record))
PY
  # Publication is not proof of startup: transport can fail after replacement
  # metadata is durable but while the endpoint is still a dead shell.
  local source_gen
  source_gen=$(meta_field "$dir" "$id" spawn_gen)
  # Real seats retain their previous generation's readback when a new launch
  # dies before SessionStart. It must not strand a proven-stopped replacement.
  printf '{"session_id":"%s","cwd":"%s"}\n' "$sid" "$dir/wt" \
    | python3 "$ROOT/bin/fm-launch-verify.py" record-claude \
      "$dir/home/state/$id.launch-readback.json" "$(meta_field "$dir" "$id" busy_gen)" \
    || fail 'record the source SessionStart before the failed replacement'
  out=$(FM_FAKE_ACCOUNT_STOP_NATIVE="$dir/sessions/4/sessions/$$.json" \
    FM_FAKE_LAUNCH_TRANSPORT_FAIL_BEFORE_START=1 run_control "$dir" "$id" account 4); rc=$?
  expect_code 1 "$rc" "launch transport failure must not claim a completed move: $out"
  [ -f "$dir/fake/launch-failed-before-start" ] || fail 'fault missed the launch boundary'
  [ "$(meta_field "$dir" "$id" spawn_gen)" != "$source_gen" ] || fail 'replacement metadata must already be published'
  assert_equals zsh "$(cat "$dir/fake/command")" 'published replacement has not started'
  backup=$(journal_field "$dir" "$id" composer_backup)
  cmp -s "$dir/expected-draft" "$backup" || fail 'failed startup lost its captured draft'
  printf claude > "$dir/fake/command"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" account 4); rc=$?
  expect_code 1 "$rc" 'a retired receipt cannot authorize stopping a possibly-live replacement'
  assert_not_contains "$(cat "$dir/fake/literal")" /exit 'retired receipt refusal sends no lifecycle input'
  cmp -s "$dir/expected-draft" "$backup" || fail 'retired receipt refusal changed the saved draft'
  printf zsh > "$dir/fake/command"
  out=$(FM_FAKE_ACCOUNT_RETRY_NATIVE="$dir/sessions/4/sessions/$$.json" run_control "$dir" "$id" account 4); rc=$?
  expect_code 0 "$rc" "a published but proven-stopped replacement must resume on retry: $out"
  assert_equals complete "$(journal_field "$dir" "$id" phase)" 'published-but-stopped retry completes'
  assert_equals "$backup" "$(journal_field "$dir" "$id" composer_backup)" 'retry preserves the original backup path'
  cmp -s "$dir/expected-draft" "$dir/fake/composer" || fail 'published-but-stopped retry lost its draft'
  # This synthetic launcher has no SessionStart hook; retain the injected old
  # receipt outside state before the remaining independent account scenarios.
  mv "$dir/home/state/$id.launch-readback.json" "$dir/source-readback-before-published-retry.json" \
    || fail 'retain the injected retired-generation receipt'
  # Reproduce a killed caller between stop and replacement launch: the pane
  # and native record are gone, but its journal still owns the saved draft.
  printf 'zsh' > "$dir/fake/command"
  strand_endpoint "$dir" "$id"
  : > "$dir/fake/composer"
  mv "$dir/sessions/4/sessions/$$.json" "$dir/sessions/4/sessions/$$.json.pending"
  cat > "$dir/home/state/$id.control-relaunch" <<EOF
v1
phase=exited
worktree=$dir/wt
resume_session=$sid
account_number=4
account_spawn_gen=$(meta_field "$dir" "$id" spawn_gen)
composer_backup=$backup
EOF
  out=$(run_control "$dir" "$id" account 1); rc=$?
  expect_code 1 "$rc" 'retrying an interrupted account move with a different target must refuse'
  assert_contains "$out" 'unfinished account move targets cswap:4' 'refusal names the original destination'
  export FM_FAKE_ACCOUNT_RETRY_NATIVE="$dir/sessions/4/sessions/$$.json"
  out=$(run_control "$dir" "$id" account 4); rc=$?
  unset FM_FAKE_ACCOUNT_RETRY_NATIVE
  expect_code 0 "$rc" "a stopped interrupted move resumes from its journal: $out"
  assert_contains "$out" account-moved 'retry completes on the original account'
  cmp -s "$dir/expected-draft" "$dir/fake/composer" || fail 'retry lost the previously captured draft'
  assert_equals complete "$(journal_field "$dir" "$id" phase)" 'retry completes the durable transaction'
  assert_grep 'account_override=cswap:4' "$dir/home/state/$id.meta" 'retry persists the intended pin'
  # The shared verifier applies to every backend: only absent organization
  # representations are equivalent. Email and populated organizations stay exact.
  local identity_case expected_org actual_org auth_email expected_rc
  cp "$dir/cswap-list.json" "$dir/cswap-list-original.json"
  for identity_case in empty-null null-empty missing-empty empty-missing missing-null matching-org org-absent absent-org different-org different-email; do
    expected_org=null; actual_org=null; auth_email=a4@example.test; expected_rc=0
    case "$identity_case" in
      empty-null) expected_org='""' ;;
      null-empty) actual_org='""' ;;
      missing-empty) expected_org=missing; actual_org='""' ;;
      empty-missing) expected_org='""'; actual_org=missing ;;
      missing-null) expected_org=missing ;;
      matching-org) expected_org='"org-a"'; actual_org='"org-a"' ;;
      org-absent) expected_org='"org-a"'; expected_rc=1 ;;
      absent-org) actual_org='"org-a"'; expected_rc=1 ;;
      different-org) expected_org='"org-a"'; actual_org='"org-b"'; expected_rc=1 ;;
      different-email) expected_org='""'; auth_email=A4@example.test; expected_rc=1 ;;
    esac
    jq --arg org "$expected_org" '.accounts |= map(if .number == 4 then
      if $org == "missing" then del(.organizationUuid) else .organizationUuid = ($org | fromjson) end
      else . end)' "$dir/cswap-list-original.json" > "$dir/cswap-list.json" || fail 'identity fixture list'
    jq -n --arg org "$actual_org" --arg email "$auth_email" '
      {loggedIn:true,authMethod:"claude.ai",email:$email} |
      if $org == "missing" then . else .orgId = ($org | fromjson) end' > "$dir/sessions/4/auth.json" || fail 'identity fixture auth'
    cp "$dir/expected-draft" "$dir/fake/composer"
    out=$(run_control "$dir" "$id" account 4); rc=$?
    expect_code "$expected_rc" "$rc" "account identity $identity_case: $out"
    if [ "$expected_rc" = 0 ]; then
      assert_contains "$out" account-moved "equivalent identity must complete ($identity_case)"
      cmp -s "$dir/expected-draft" "$dir/fake/composer" || fail "identity $identity_case lost draft"
    else
      assert_contains "$out" 'authenticated identity does not match' "strict identity refusal ($identity_case)"
      assert_contains "$out" 'draft retained' "identity refusal retains draft ($identity_case)"
      [ ! -s "$dir/fake/composer" ] || fail 'unverified identity must not receive the draft'
      # Reconcile the already-launched replacement, rather than treating the
      # next identity case as authority to discard this move's saved draft.
      jq -n --arg org "$expected_org" '
        {loggedIn:true,authMethod:"claude.ai",email:"a4@example.test"} |
        if $org == "missing" then . else .orgId = ($org | fromjson) end' > "$dir/sessions/4/auth.json" || fail 'repair fixture identity'
      : > "$dir/fake/literal"
      out=$(run_control "$dir" "$id" account 4); rc=$?
      expect_code 0 "$rc" "retry verifies the existing replacement ($identity_case): $out"
      assert_not_contains "$(cat "$dir/fake/literal")" '/exit' 'reconciliation must not stop a verified replacement again'
      cmp -s "$dir/expected-draft" "$dir/fake/composer" || fail 'identity retry lost saved draft'
    fi
  done
  rm "$dir/sessions/4/auth.json" || fail 'remove auth override'
  cp "$dir/cswap-list-original.json" "$dir/cswap-list.json"
  cp "$dir/expected-draft" "$dir/fake/composer"
  cp "$dir/home/state/$id.meta" "$dir/meta-with-bridge"
  awk -F= '$1 != "claude_draft_dir"' "$dir/meta-with-bridge" > "$dir/home/state/$id.meta"
  out=$(run_control "$dir" "$id" account 4); rc=$?
  expect_code 1 "$rc" "legacy composer text refuses: $out"
  assert_contains "$out" "move waits for an empty composer or the lane's next relaunch" "legacy compatibility boundary"
  cmp -s "$dir/expected-draft" "$dir/fake/composer" || fail "legacy refusal changed text"
  cp "$dir/meta-with-bridge" "$dir/home/state/$id.meta"
  : > "$dir/fake/composer"
  out=$(run_control "$dir" "$id" account 4); rc=$?
  expect_code 0 "$rc" "empty composer does not require opening the editor: $out"
  [ ! -s "$dir/fake/composer" ] || fail "empty draft gained text"
  cp "$dir/expected-draft" "$dir/fake/composer"
  : > "$dir/sessions/4/wrong-account"
  out=$(run_control "$dir" "$id" account 4); rc=$?
  mv "$dir/sessions/4/wrong-account" "$dir/sessions/4/verified-wrong-account"
  expect_code 1 "$rc" "wrong authenticated identity is not a successful move"
  assert_contains "$out" "authenticated identity does not match" "identity mismatch is explicit"
  assert_contains "$out" "draft retained" "failed move names its saved draft"
  for backup in "$dir/home/state/$id.composer."*.txt; do
    [ ! -s "$backup" ] || cmp -s "$dir/expected-draft" "$backup" || fail "failure lost saved text"
  done
  out=$(run_control "$dir" "$id" account 4); rc=$?
  expect_code 0 "$rc" "retry after repairing the authenticated identity must reconcile the running replacement: $out"
  # A non-shared source login is a known limitation: prove the refusal is
  # before stop/draft capture, rather than silently pretending the target can
  # see a conversation that exists only under the recorded private root.
  local private_root="$dir/private-login"
  mkdir -p "$private_root/sessions" "$private_root/projects/test"
  cp "$root/sessions/$$.json" "$private_root/sessions/$$.json"
  mv "$root/projects/test/$sid.jsonl" "$private_root/projects/test/$sid.jsonl"
  awk -F= -v root="$private_root" '
    $1 == "account" { print "account=ordinary"; next }
    $1 == "account_root" { print "account_root=" root; next }
    { print }
  ' "$dir/meta-with-bridge" > "$dir/home/state/$id.meta"
  cp "$dir/expected-draft" "$dir/fake/composer"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" account 4); rc=$?
  expect_code 1 "$rc" "unshared source transcript must not claim a successful account move: $out"
  assert_contains "$out" "session $sid has no shared transcript; the session remains running" 'known unshared-store limitation must be explicit'
  assert_not_contains "$(cat "$dir/fake/literal")" '/exit' 'unshared-store refusal must not stop the source session'
  cmp -s "$dir/expected-draft" "$dir/fake/composer" || fail 'unshared-store refusal changed the draft'
  pass 'fm-control account: private source transcript reproduces the no-shared-transcript refusal before stop'
  unset FM_FAKE_EDITOR_HELPER FM_FAKE_ACCOUNT_ID FM_FAKE_NATIVE_PID
  pass "fm-control account: same session, exact draft, no prompt, durable pin, legacy/empty paths, failure recovery"
}

test_account_move_resumes_restores_and_persists

# An Orca-backed Claude worker must reach the account move's own session
# checks rather than the backend refusal Orca raised before it delivered Ctrl-G.
test_orca_account_move_passes_the_backend_gate() {
  local dir id=account-orca out rc sid=8c7ad320-1111-4222-8333-444455559999 root
  dir=$(new_case account-orca "$id")
  add_ship_task "$dir" "$id" claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 1:10:10 4:0:0
  root="$dir/sessions/1"
  mkdir -p "$root/sessions" "$dir/user-home/.claude/projects/test" "$dir/sessions/4/sessions" "$dir/bridge"
  ln -s "$dir/user-home/.claude/projects" "$root/projects"
  printf '{}\n' > "$root/.credentials.json"
  printf '{}\n' > "$root/projects/test/$sid.jsonl"
  sed "s|^window=.*|window=fm-$id|" "$dir/home/state/$id.meta" > "$dir/meta"
  printf '%s\n' backend=orca terminal=term-1 orca_worktree_id=wt-1::/orca/wt-1 "agent_session_id=$sid" \
    "account=$root" "account_root=$root" "claude_draft_dir=$dir/bridge" >> "$dir/meta"
  mv "$dir/meta" "$dir/home/state/$id.meta"
  cat > "$dir/fakebin/orca" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$FM_FAKE_DIR/orca-calls"
printf '{"ok":true,"result":{"terminal":{"handle":"term-1","status":"running","source":"screen","tail":["ready"],"worktreeId":"wt-1::/orca/wt-1","tabId":"tab-1","leafId":"leaf-1"},"agents":[{"kind":"terminal","agent":"claude","state":"idle","paneKey":"tab-1:leaf-1"}]}}\n'
SH
  chmod +x "$dir/fakebin/orca"
  ln -sf orca "$dir/fakebin/orca-ide"
  : > "$dir/fake/orca-calls"
  # No native session record exists, so the move must stop at its idle check.
  out=$(run_control "$dir" "$id" account 4); rc=$?
  expect_code 1 "$rc" "a session with no native record must refuse: $out"
  assert_not_contains "$out" "account moves require a backend" "orca must pass the account move's backend gate"
  assert_contains "$out" "expected one live Claude record for session $sid" "the refusal must come from the move's session check"
  assert_not_contains "$(cat "$dir/fake/orca-calls")" "terminal send" "a refused move must type nothing"
  pass "fm-control account: an Orca Claude worker passes the backend gate and refuses only on its session checks"
}

test_orca_account_move_passes_the_backend_gate

test_account_move_refuses_pinned_claude_seat_before_stop() {
  local dir id=andrew-pm out rc pin sid=8c7ad320-1111-4222-8333-444455557777
  dir=$(new_case account-pinned-mate "$id")
  add_ship_task "$dir" "$id" claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 2:100:100 8:0:0
  mkdir -p "$dir/wt/state" "$dir/wt/data" "$dir/wt/bin" \
    "$dir/home/config/secondmate-accounts/$id" "$dir/login2"
  printf '%s\n' "$id" > "$dir/wt/.fm-secondmate-home"
  printf '# agents\n' > "$dir/wt/AGENTS.md"
  printf '# charter\n' > "$dir/wt/data/charter.md"
  printf 'claude\n' > "$dir/home/config/secondmate-harness"
  pin="$dir/home/config/secondmate-accounts/$id/claude-account"
  printf '%s\n' "$dir/login2" > "$pin"
  {
    printf 'window=fmses:fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
    printf 'worktree=%s\nproject=%s\nhome=%s\n' "$dir/wt" "$dir/wt" "$dir/wt"
    printf 'harness=claude\nkind=secondmate\nmode=secondmate\nyolo=off\nmodel=default\neffort=default\n'
    printf 'agent_session_id=%s\naccount=%s\naccount_root=%s\n' "$sid" "$dir/login2" "$dir/login2"
  } > "$dir/home/state/$id.meta"
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" account 8); rc=$?
  expect_code 1 "$rc" "fm-control account must refuse a per-secondmate pinned Claude seat: $out"
  assert_contains "$out" "$pin" "the refusal must name the per-secondmate pin"
  assert_equals claude "$(cat "$dir/fake/command")" "a pinned account refusal must not stop the live agent"
  assert_not_contains "$(cat "$dir/fake/literal")" '/exit' "a pinned account refusal must send no exit command"
  assert_absent "$dir/home/state/$id.control-relaunch" "a pinned account refusal must not start a relaunch journal"
  assert_absent "$dir/cswap-runs" "a pinned account refusal must not prepare a cswap profile"
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "a pinned account refusal must leave task metadata untouched"

  # A stored account_override= from an earlier move also refuses ordinary relaunch while pinned.
  printf 'account_override=cswap:8\n' >> "$dir/home/state/$id.meta"
  cp "$dir/home/state/$id.meta" "$dir/meta-override"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" relaunch); rc=$?
  expect_code 1 "$rc" "ordinary relaunch with stored account_override must refuse while pinned: $out"
  assert_contains "$out" "$pin" "the stored-override relaunch refusal must name the pin"
  assert_equals claude "$(cat "$dir/fake/command")" "a stored-override refusal must not stop the live agent"
  assert_not_contains "$(cat "$dir/fake/literal")" '/exit' "a stored-override refusal must send no exit command"
  cmp -s "$dir/meta-override" "$dir/home/state/$id.meta" || fail "a stored-override refusal must leave task metadata untouched"

  # Home-wide config/claude-account pin refuses an ordinary ship move too.
  dir=$(new_case account-pinned-ship pinned-ship)
  add_ship_task "$dir" pinned-ship claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 2:100:100 8:0:0
  mkdir -p "$dir/home/config" "$dir/login2"
  printf '%s\n' "$dir/login2" > "$dir/home/config/claude-account"
  printf 'agent_session_id=%s\naccount=%s\naccount_root=%s\n' "$sid" "$dir/login2" "$dir/login2" >> "$dir/home/state/pinned-ship.meta"
  cp "$dir/home/state/pinned-ship.meta" "$dir/meta-before"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" pinned-ship account 8); rc=$?
  expect_code 1 "$rc" "fm-control account must refuse a home-pinned Claude ship: $out"
  assert_contains "$out" "$dir/home/config/claude-account" "the refusal must name config/claude-account"
  assert_equals claude "$(cat "$dir/fake/command")" "a home-pinned refusal must not stop the live agent"
  assert_not_contains "$(cat "$dir/fake/literal")" '/exit' "a home-pinned refusal must send no exit command"
  assert_absent "$dir/cswap-runs" "a home-pinned refusal must not prepare a cswap profile"
  cmp -s "$dir/meta-before" "$dir/home/state/pinned-ship.meta" || fail "a home-pinned refusal must leave task metadata untouched"
  pass "fm-control account: pinned Claude seats refuse before stopping the live agent"
}

test_account_move_refuses_pinned_claude_seat_before_stop

test_relaunch_allows_stored_override_matching_pin() {
  local dir id=andrew-pm out rc pin
  dir=$(new_case relaunch-agreeing-pin "$id")
  add_ship_task "$dir" "$id" claude
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 1:10:10 2:100:100 8:0:0
  mkdir -p "$dir/wt/state" "$dir/wt/data" "$dir/wt/bin" \
    "$dir/home/config/secondmate-accounts/$id" "$dir/sessions/2" "$dir/sessions/8"
  printf '{}\n' > "$dir/sessions/2/.credentials.json"
  printf '{}\n' > "$dir/sessions/8/.credentials.json"
  printf '%s\n' "$id" > "$dir/wt/.fm-secondmate-home"
  printf '# agents\n' > "$dir/wt/AGENTS.md"
  printf '# charter\n' > "$dir/wt/data/charter.md"
  printf 'claude\n' > "$dir/home/config/secondmate-harness"
  pin="$dir/home/config/secondmate-accounts/$id/claude-account"
  printf '%s\n' "$dir/sessions/2" > "$pin"
  {
    printf 'window=fmses:fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
    printf 'worktree=%s\nproject=%s\nhome=%s\n' "$dir/wt" "$dir/wt" "$dir/wt"
    printf 'harness=claude\nkind=secondmate\nmode=secondmate\nyolo=off\nmodel=default\neffort=default\n'
    printf 'account=cswap:2\naccount_override=cswap:2\naccount_root=%s\n' "$dir/sessions/2"
  } > "$dir/home/state/$id.meta"

  out=$(run_control "$dir" "$id" relaunch); rc=$?
  expect_code 0 "$rc" "fm-control relaunch must succeed when stored account_override matches the pin: $out"
  assert_contains "$out" "relaunched $id" "agreeing pin relaunch should complete"
  [ "$(meta_field "$dir" "$id" account)" = cswap:2 ] \
    || fail "agreeing pin relaunch should keep account=cswap:2: $(cat "$dir/home/state/$id.meta")"

  # Switching the stored override to a different login must still refuse before stopping.
  printf 'account_override=cswap:8\n' >> "$dir/home/state/$id.meta"
  : > "$dir/fake/literal"
  rm -f "$dir/cswap-runs"
  out=$(run_control "$dir" "$id" relaunch); rc=$?
  expect_code 1 "$rc" "fm-control relaunch must refuse when stored account_override disagrees with the pin: $out"
  assert_contains "$out" "$pin" "disagreeing relaunch refusal must name the pin"
  assert_not_contains "$(cat "$dir/fake/literal")" '/exit' "disagreeing relaunch must not stop the agent"
  assert_absent "$dir/cswap-runs" "disagreeing relaunch must not prepare cswap:8"
  pass "fm-control relaunch: allows stored account_override matching the pin and refuses mismatches before stop"
}

test_relaunch_allows_stored_override_matching_pin

# A fake Orca for a secondmate home entry that already holds a FOREIGN terminal
# (term-audit) beside the seat's own. A launch sent into term-seat starts a
# real fixture agent process carrying the resumed session on that handle, so
# the exact-session postcondition reads a real kernel process.
make_move_orca_stub() {  # <case-dir> <home> [seat-handle]
  local dir=$1 seat=${3:-term-seat}
  printf '%s' "$2" > "$dir/fake/orca-home"
  printf '%s' "$seat" > "$dir/fake/orca-seat"
  printf '%s\n' "$$" > "$dir/fake/orca-create-process-id"
  cat > "$dir/agent.c" <<'C'
#include <unistd.h>
int main(void) { sleep(120); return 0; }
C
  cc "$dir/agent.c" -o "$dir/fake/claude" || fail 'compile move fixture agent'
  cat > "$dir/fakebin/orca-ide" <<'SH'
#!/usr/bin/env bash
D=$FM_FAKE_DIR
home=$(cat "$D/orca-home"); seat=$(cat "$D/orca-seat")
printf '%s\n' "$*" >> "$D/orca-log"
ok() { printf '{"ok":true,"result":%s}\n' "$1"; }
case "$1 $2" in
  'status --json') ok '{"runtime":{"reachable":true,"state":"ready"}}' ;;
  'repo show') exit 1 ;;
  'repo add') ok '{"repo":{"id":"repo-home","kind":"folder"}}' ;;
  'worktree show') ok "{\"worktree\":{\"id\":\"repo-home::$home\",\"path\":\"$home\"}}" ;;
  'terminal create') : > "$D/orca-created"; ok "{\"terminal\":{\"handle\":\"$seat\",\"executionHostId\":\"local\",\"processId\":$(cat "$D/orca-create-process-id")}}" ;;
  'terminal read')
    if [ -f "$D/orca-exited" ]; then ok '{"terminal":{"status":"exited","source":"screen","tail":[]}}'
    elif [ -f "$D/orca-agent.pid" ] && kill -0 "$(cat "$D/orca-agent.pid")" 2>/dev/null \
      && [ "${FM_FAKE_ORCA_SCREEN:-}" = agy ]; then
      # Antigravity on Orca as captured on the Mac: a rule, the bare `>` row
      # holding the composer text, a rule, `? for shortcuts`, the status row.
      ok "{\"terminal\":{\"status\":\"running\",\"source\":\"screen\",\"tail\":[\"  ⎿  Interrupted · What should Antigravity CLI do instead?\",\"──────────────────────────────────────────────────\",$(jq -Rn --rawfile c "$D/composer" '"> " + $c'),\"──────────────────────────────────────────────────\",\"? for shortcuts\",\"~/vcse                          Gemini 3.8 Flash · high\"]}}"
    elif [ -f "$D/orca-agent.pid" ] && kill -0 "$(cat "$D/orca-agent.pid")" 2>/dev/null \
      && [ "${FM_FAKE_ORCA_SCREEN:-}" = pi ]; then
      # Pi on Orca as captured on ahrdell: a rule, the composer text with no
      # glyph (Orca elides the row while it is blank), a rule, the model row,
      # the extension row.
      ok "{\"terminal\":{\"status\":\"running\",\"source\":\"screen\",\"tail\":[\" Observational memory: reflector running (~40,518 tokens)\",\"──────────────────────────────────────────────────\",$(jq -Rrn --rawfile c "$D/composer" 'if $c == "" then empty else ($c | @json) + "," end')\"──────────────────────────────────────────────────\",\"GPT-6.1 Sol · thinking: high · context: 79.1k/500k · ~/orca/workspaces/fm-seat\",\"web ✓  memory ✓  hypa ✓  browser —  fork —  goals —\"]}}"
    elif [ -f "$D/orca-agent.pid" ] && kill -0 "$(cat "$D/orca-agent.pid")" 2>/dev/null; then
      ok '{"terminal":{"status":"running","source":"screen","tail":["────────────────","❯ ","────────────────","  ? for shortcuts"]}}'
    else ok '{"terminal":{"status":"running","source":"screen","tail":["seat$"]}}'; fi ;;
  'terminal show') ok "{\"terminal\":{\"handle\":\"$seat\",\"worktreeId\":\"repo-home::$home\",\"worktreePath\":\"$home\",\"executionHostId\":\"local\",\"tabId\":\"tab-1\",\"leafId\":\"leaf-1\"}}" ;;
  'terminal list') ok "{\"terminals\":[{\"handle\":\"$seat\",\"worktreeId\":\"repo-home::$home\",\"worktreePath\":\"$home\",\"executionHostId\":\"local\",\"connected\":true,\"orphaned\":false},{\"handle\":\"term-audit\",\"worktreeId\":\"repo-home::$home\",\"worktreePath\":\"$home\",\"executionHostId\":\"local\",\"connected\":true,\"orphaned\":false}]}" ;;
  'agent list')
    if [ -f "$D/orca-agent.pid" ] && kill -0 "$(cat "$D/orca-agent.pid")" 2>/dev/null; then
      ok '{"agents":[{"kind":"terminal","paneKey":"tab-1:leaf-1","state":"idle"}]}'
    else ok '{"agents":[]}'; fi ;;
  'terminal send')
    text=
    while [ $# -gt 0 ]; do [ "$1" = --text ] && text=$2; shift; done
    case "$text" in
      ". '"*)
        ORCA_TERMINAL_HANDLE=$seat "$D/claude" --resume "$FM_FAKE_SESSION" >/dev/null 2>&1 &
        printf '%s\n' "$!" > "$D/orca-agent.pid" ;;
      /exit|/quit)
        printf '%s\n' "$text" >> "$D/literal"
        kill "$(cat "$D/orca-agent.pid")" 2>/dev/null; : > "$D/orca-exited" ;;
      $'\x15') printf 'C-u\n' >> "$D/keys"; : > "$D/composer" ;;
    esac
    ok '{}' ;;
  'terminal wait') ok '{"wait":{"status":"exited"}}' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$dir/fakebin/orca-ide"
}

stop_move_fixture_agents() {  # <case-dir>
  local f
  for f in "$1/fake/orca-agent.pid" "$1/fake/elsewhere.pid"; do
    [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null
  done
  return 0
}

# new_move_seat <case-name> <id> <session> -> echoes a case dir holding a live
# claude secondmate on tmux with a recorded session.
new_move_seat() {
  local dir sm id=$2
  dir=$(new_case "$1" "$id")
  sm="$dir/smhome"
  mkdir -p "$sm/bin" "$sm/data" "$sm/state" "$dir/home/config"
  git -C "$sm" init -q -b main || fail 'could not initialize scratch secondmate'
  sm=$(cd "$sm" && pwd -P)
  printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
  printf '# Firstmate\n' > "$sm/AGENTS.md"
  printf '# charter\n' > "$sm/data/charter.md"
  printf 'claude\n' > "$dir/home/config/secondmate-harness"
  {
    echo "window=fmses:fm-$id"
    echo "endpoint_task_id=$id"
    echo "worktree=$sm"
    echo "project=$sm"
    echo "home=$sm"
    echo "projects="
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "agent_session_id=$3"
  } > "$dir/home/state/$id.meta"
  printf '%s' "$sm" > "$dir/fake/cwd"
  make_move_orca_stub "$dir" "$sm"
  printf '%s\n' "$dir"
}

test_resume_moves_a_tmux_seat_to_orca_keeping_its_session_and_fallback() {
  local dir out rc id=mv1 sid=0f9e8d7c-1111-4222-8333-4444555566aa
  dir=$(new_move_seat move-orca "$id" "$sid")
  out=$(FM_FAKE_SESSION=$sid FM_CONTROL_LAUNCH_WAIT=5 run_control "$dir" "$id" resume --backend orca); rc=$?
  stop_move_fixture_agents "$dir"
  expect_code 0 "$rc" "a tmux seat should move to Orca on its recorded session"$'\n'"$out"
  assert_contains "$out" "moved $id harness=claude session=$sid from=tmux:fmses:fm-$id backend=orca endpoint=term-seat" \
    "the outcome should name the session, the fallback and the new endpoint"
  assert_contains "$(cat "$dir/fake/literal")" "/exit" "the tmux agent must be stopped before the Orca copy starts"
  [ "$(meta_field "$dir" "$id" backend)" = orca ] || fail "the record must move to Orca"
  [ "$(meta_field "$dir" "$id" terminal)" = term-seat ] || fail "the record must name the seat's own Orca terminal"
  [ "$(meta_field "$dir" "$id" agent_session_id)" = "$sid" ] || fail "the move must keep the recorded session"
  assert_grep "terminal create --worktree id:repo-home::$(meta_field "$dir" "$id" home)" "$dir/fake/orca-log" \
    "the seat terminal must open in the home's Orca entry"
  if grep -E 'terminal (send|close|wait|switch).*term-audit' "$dir/fake/orca-log"; then
    fail "the foreign terminal in the destination entry must stay untouched"
  fi
  if grep -q 'terminal close' "$dir/fake/orca-log"; then fail "a move closes no terminal"; fi
  if grep -qx "kill-window.*\|kill-pane.*" "$dir/fake/keys" 2>/dev/null; then fail "the tmux fallback must not be killed"; fi
  assert_grep "fm-$id" "$dir/fake/windows" "the tmux fallback window must survive the move"
  [ "$(journal_field "$dir" "$id" phase)" = complete ] || fail "the move journal should end complete"
  [ "$(journal_field "$dir" "$id" move_from)" = "tmux:fmses:fm-$id" ] || fail "the journal must keep the fallback endpoint"
  pass "fm-control resume --backend orca: moves a tmux seat onto Orca on the same session, beside a foreign terminal, keeping the tmux fallback"
}

# shellcheck disable=SC2031
test_resume_move_refuses_while_the_session_runs_elsewhere() {
  local dir out rc id=mv2 sid=0f9e8d7c-1111-4222-8333-4444555566bb
  dir=$(new_move_seat move-elsewhere "$id" "$sid")
  "$dir/fake/claude" --resume "$sid" >/dev/null 2>&1 &
  printf '%s\n' "$!" > "$dir/fake/elsewhere.pid"
  # A second copy is already live, beside the tmux agent the record names.
  "$dir/fake/claude" --session-id "$sid" >/dev/null 2>&1 &
  printf '%s\n' "$!" >> "$dir/fake/elsewhere.pid"
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(FM_FAKE_SESSION=$sid run_control "$dir" "$id" resume --backend orca); rc=$?
  xargs kill < "$dir/fake/elsewhere.pid" 2>/dev/null
  rm -f "$dir/fake/elsewhere.pid"
  stop_move_fixture_agents "$dir"
  expect_code 1 "$rc" "a move must refuse while the session runs in more than one place"$'\n'"$out"
  assert_contains "$out" "second live copy" "the refusal must say why"
  assert_not_contains "$(cat "$dir/fake/literal")" "/exit" "a refused move must not stop the seat"
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "a refused move must leave the record untouched"
  assert_absent "$dir/fake/orca-created" "a refused move must open no destination terminal"
  pass "fm-control resume --backend orca: refuses before stopping anything while the session is live elsewhere"
}

# shellcheck disable=SC2031
test_resume_move_refuses_a_copy_left_live_after_the_stop() {
  local dir out rc id=mv3 sid=0f9e8d7c-1111-4222-8333-4444555566cc
  dir=$(new_move_seat move-after-stop "$id" "$sid")
  # One copy outside the recorded endpoint: allowed before the stop (it could
  # be the seat itself), but still live once the seat's own agent is stopped.
  "$dir/fake/claude" --resume "$sid" >/dev/null 2>&1 &
  printf '%s\n' "$!" > "$dir/fake/elsewhere.pid"
  out=$(FM_FAKE_SESSION=$sid run_control "$dir" "$id" resume --backend orca); rc=$?
  stop_move_fixture_agents "$dir"
  expect_code 1 "$rc" "a move must refuse when the session is still live after the stop"$'\n'"$out"
  assert_contains "$out" "second live copy" "the refusal must say why"
  [ "$(meta_field "$dir" "$id" window)" = "fmses:fm-$id" ] || fail "the record must stay on the tmux fallback"
  [ -z "$(meta_field "$dir" "$id" backend)" ] || fail "the record must stay on tmux"
  assert_absent "$dir/fake/orca-created" "no destination terminal may open while another copy runs"
  pass "fm-control resume --backend orca: refuses to launch while a copy outlives the seat's own stop"
}

# shellcheck disable=SC2031
test_resume_moves_an_orca_seat_back_to_tmux() {
  local dir out rc id=mv4 sid=0f9e8d7c-1111-4222-8333-4444555566dd sm
  dir=$(new_move_seat move-back "$id" "$sid")
  sm=$(meta_field "$dir" "$id" home)
  sed -i.bak "s|^window=.*|window=fm-$id|" "$dir/home/state/$id.meta"
  printf 'backend=orca\nterminal=term-seat\norca_worktree_id=repo-home::%s\n' "$sm" >> "$dir/home/state/$id.meta"
  ORCA_TERMINAL_HANDLE=term-seat "$dir/fake/claude" --resume "$sid" >/dev/null 2>&1 &
  printf '%s\n' "$!" > "$dir/fake/orca-agent.pid"
  : > "$dir/fake/windows"
  out=$(FM_FAKE_SESSION=$sid run_control "$dir" "$id" resume --backend tmux); rc=$?
  stop_move_fixture_agents "$dir"
  expect_code 0 "$rc" "an Orca seat should move back to tmux on its recorded session"$'\n'"$out"
  assert_contains "$out" "moved $id harness=claude session=$sid from=orca:term-seat backend=tmux" "the outcome should name both sides"
  assert_grep "/exit" "$dir/fake/orca-log" "the Orca agent must be stopped first"
  [ -z "$(meta_field "$dir" "$id" backend)" ] || fail "the record must move to tmux"
  [ -z "$(meta_field "$dir" "$id" terminal)" ] || fail "the Orca terminal row must leave the record"
  assert_contains "$(cat "$dir/fake/literal")" "--resume '$sid'" "tmux must resume the recorded session"
  if grep -q 'terminal close' "$dir/fake/orca-log"; then fail "a move closes no terminal"; fi
  pass "fm-control resume --backend tmux: the same path moves an Orca seat back to tmux on its session"
}

# new_orca_pair_seat <case-name> <id> [harness] -> a live agy (or the named
# separator-pair harness) secondmate on Orca, the shape whose stop refused on
# the Mac on 2026-12-05 (agy) and on ahrdell on 2026-12-06 (pi).
# shellcheck disable=SC2031
new_orca_pair_seat() {
  local dir sm id=$2 harness=${3:-agy}
  dir=$(new_move_seat "$1" "$id" 0f9e8d7c-1111-4222-8333-4444555566ee)
  sm=$(meta_field "$dir" "$id" home)
  sed -i.bak -e "s|^window=.*|window=fm-$id|" -e "s|^harness=.*|harness=$harness|" -e '/^agent_session_id=/d' \
    "$dir/home/state/$id.meta"
  printf 'backend=orca\nterminal=term-seat\norca_worktree_id=repo-home::%s\n' "$sm" >> "$dir/home/state/$id.meta"
  cp "$dir/fake/claude" "$dir/fake/$harness"
  ORCA_TERMINAL_HANDLE=term-seat "$dir/fake/$harness" >/dev/null 2>&1 &
  printf '%s\n' "$!" > "$dir/fake/orca-agent.pid"
  : > "$dir/fake/windows"
  : > "$dir/fake/composer"
  printf '%s\n' "$dir"
}

# The Mac's own reproduction: an idle agy on Orca with a visibly empty `>` box
# must stop, not refuse as an unproven composer.
test_orca_agy_exit_stops_an_empty_composer() {
  local dir out rc
  dir=$(new_orca_pair_seat orca-agy-empty ag1)
  out=$(FM_FAKE_ORCA_SCREEN=agy run_control "$dir" ag1 exit); rc=$?
  stop_move_fixture_agents "$dir"
  expect_code 0 "$rc" "an empty agy composer on Orca must not block the stop"$'\n'"$out"
  assert_grep '/quit' "$dir/fake/literal" "agy's exit command must be typed into its empty composer"
  assert_no_grep 'C-u' "$dir/fake/keys" "an empty agy composer needs no clear"
  pass "fm-control exit: an idle agy on Orca with an empty composer stops"
}

# An agy box holding only firstmate's own doorbell is cleared, then stopped.
test_orca_agy_exit_clears_an_unsent_doorbell() {
  local dir out rc
  dir=$(new_orca_pair_seat orca-agy-doorbell ag2)
  doorbell_line "$dir/home/state/ag2.inbox/001.msg" | tr -d '\n' > "$dir/fake/composer" \
    || fail "the doorbell line could not be rendered"
  out=$(FM_FAKE_ORCA_SCREEN=agy run_control "$dir" ag2 exit); rc=$?
  stop_move_fixture_agents "$dir"
  expect_code 0 "$rc" "an agy box holding only firstmate's doorbell must not block the stop"$'\n'"$out"
  assert_grep 'C-u' "$dir/fake/keys" "the unsent doorbell must be cleared before the exit command"
  assert_grep '/quit' "$dir/fake/literal" "agy's exit command must follow the clear"
  pass "fm-control exit: an unsent doorbell in an agy box on Orca is cleared, then the agent stops"
}

# Anything else in an agy box may be someone's draft: refuse and touch nothing.
test_orca_agy_exit_keeps_a_draft() {
  local dir out rc
  dir=$(new_orca_pair_seat orca-agy-draft ag3)
  printf 'fix the docs' > "$dir/fake/composer"
  out=$(FM_FAKE_ORCA_SCREEN=agy run_control "$dir" ag3 exit); rc=$?
  stop_move_fixture_agents "$dir"
  expect_code 1 "$rc" "an agy box holding a draft must still refuse"$'\n'"$out"
  assert_contains "$out" "composer visibly holds pending text" "the refusal must name the pending text"
  assert_no_grep 'C-u' "$dir/fake/keys" "a draft must never be cleared"
  [ "$(cat "$dir/fake/composer")" = 'fix the docs' ] || fail "the draft must be left exactly as it was"
  assert_no_grep '/quit' "$dir/fake/literal" "the exit command must not be typed onto a draft"
  pass "fm-control exit: a draft in an agy box on Orca is left alone and refuses"
}

# ahrdell's reproduction: an idle Pi on Orca, whose read carries no Pi
# identity, with a blank composer between the rules must stop, not refuse.
test_orca_pi_exit_stops_an_empty_composer() {
  local dir out rc harness
  for harness in pi pi-signed; do
    dir=$(new_orca_pair_seat "orca-$harness-empty" pe1 "$harness")
    out=$(FM_FAKE_ORCA_SCREEN=pi run_control "$dir" pe1 exit); rc=$?
    stop_move_fixture_agents "$dir"
    expect_code 0 "$rc" "an empty $harness composer on Orca must not block the stop"$'\n'"$out"
    assert_grep '/quit' "$dir/fake/literal" "$harness's exit command must be typed into its empty composer"
    assert_no_grep 'C-u' "$dir/fake/keys" "an empty $harness composer needs no clear"
  done
  pass "fm-control exit: an idle pi or pi-signed seat on Orca with an empty composer stops"
}

# Text between a Pi seat's rules may be someone's draft: refuse and touch nothing.
test_orca_pi_exit_keeps_a_draft() {
  local dir out rc
  dir=$(new_orca_pair_seat orca-pi-draft pd1 pi)
  printf 'fix the docs' > "$dir/fake/composer"
  out=$(FM_FAKE_ORCA_SCREEN=pi run_control "$dir" pd1 exit); rc=$?
  stop_move_fixture_agents "$dir"
  expect_code 1 "$rc" "a Pi composer holding a draft must still refuse"$'\n'"$out"
  assert_contains "$out" "composer visibly holds pending text" "the refusal must name the pending text"
  assert_no_grep 'C-u' "$dir/fake/keys" "a draft must never be cleared"
  [ "$(cat "$dir/fake/composer")" = 'fix the docs' ] || fail "the draft must be left exactly as it was"
  assert_no_grep '/quit' "$dir/fake/literal" "the exit command must not be typed onto a draft"
  pass "fm-control exit: a draft in a Pi composer on Orca is left alone and refuses"
}

# A move whose replacement fails launch readback must stop that replacement on
# the backend it was launched on, not the source backend still in hand.
# shellcheck disable=SC2031
test_resume_move_stops_a_mismatched_replacement_on_its_new_backend() {
  local dir out rc id=mv6 sid=0f9e8d7c-1111-4222-8333-4444555566ff sm
  dir=$(new_move_seat move-mismatch "$id" "$sid")
  sm=$(meta_field "$dir" "$id" home)
  sed -i.bak "s|^window=.*|window=fm-$id|" "$dir/home/state/$id.meta"
  printf 'backend=orca\nterminal=term-seat\norca_worktree_id=repo-home::%s\n' "$sm" >> "$dir/home/state/$id.meta"
  ORCA_TERMINAL_HANDLE=term-seat "$dir/fake/claude" --resume "$sid" >/dev/null 2>&1 &
  printf '%s\n' "$!" > "$dir/fake/orca-agent.pid"
  : > "$dir/fake/windows"
  mkdir -p "$dir/requested-root/projects/seat" "$dir/user-home/.claude"
  printf '{}\n' > "$dir/requested-root/projects/seat/$sid.jsonl"
  printf '%s\n' "$dir/requested-root" > "$dir/home/config/claude-account"
  fm_fake_exit0 "$dir/fakebin" claude
  fm_test_claude_launch_readback "$dir/fakebin"
  # The shared readback stand-in reads --session-id; a move resumes instead.
  # The shared readback stand-in reads --session-id and the worktree's hooks; a
  # moved seat resumes instead and carries its hooks in a --settings file.
  sed -i.bak -e "s/args.index('--session-id')/args.index('--resume' if '--resume' in args else '--session-id')/" \
    -e "s|(pathlib.Path(wt) / '.claude/settings.local.json')|pathlib.Path(args[args.index('--settings') + 1] if '--settings' in args else pathlib.Path(wt) / '.claude/settings.local.json')|" \
    "$dir/fakebin/claude"
  out=$(FM_FAKE_SESSION=$sid FM_FAKE_EXEC_LAUNCH=1 FM_READBACK_CASE="$dir" FM_READBACK_WT="$sm" \
    FM_READBACK_SERVED_ROOT="$dir/wrong-root" \
    run_control "$dir" "$id" resume --backend tmux 2>&1); rc=$?
  stop_move_fixture_agents "$dir"
  expect_code 1 "$rc" "a mismatched replacement must fail the move: $out"
  assert_contains "$out" "LAUNCH MISMATCH $id" 'the mismatch must be reported'
  [ -f "$dir/agent-alive" ] || fail "the replacement must actually execute its native hook: $out"
  [ "$(cat "$dir/fake/command")" = zsh ] || fail "the mismatched tmux replacement was not stopped on tmux: $out"
  if grep -q 'terminal close' "$dir/fake/orca-log"; then fail "a failed move closes no terminal"; fi
  pass "fm-control resume --backend: a mismatched replacement is stopped on its new backend"
}

test_resume_move_refuses_what_it_cannot_carry() {
  local dir out rc id=mv5 sid=0f9e8d7c-1111-4222-8333-4444555566ee
  dir=$(new_move_seat move-refusals "$id" "$sid")
  out=$(run_control "$dir" "$id" resume --backend tmux); rc=$?
  expect_code 1 "$rc" "a move to the recorded backend must refuse"
  assert_contains "$out" "already on tmux" "the refusal must name the recorded backend"
  out=$(run_control "$dir" "$id" relaunch --backend orca); rc=$?
  expect_code 1 "$rc" "only resume moves a backend"
  out=$(run_control "$dir" "$id" resume --backend t3code); rc=$?
  expect_code 1 "$rc" "a destination without replacement support must refuse"
  sed -i.bak 's/^kind=secondmate$/kind=scout/' "$dir/home/state/$id.meta"
  out=$(run_control "$dir" "$id" resume --backend orca); rc=$?
  expect_code 1 "$rc" "only a secondmate seat moves backend"
  assert_contains "$out" "secondmate" "the refusal must name the supported kind"
  assert_not_contains "$(cat "$dir/fake/literal")" "/exit" "no refusal may stop the seat"
  assert_absent "$dir/fake/orca-created" "no refusal may open a destination terminal"
  pass "fm-control resume --backend: refuses a same-backend, non-resume, unsupported-destination or non-seat move before stopping anything"
}

test_ambiguous_stop_refuses_with_nonzero_status() {
  local dir out rc before verb
  dir=$(new_case ambiguous-stop rlomp)
  add_ship_task "$dir" rlomp omp
  printf 'bun' > "$dir/fake/command"
  before=$(cat "$dir/home/data/rlomp/brief.md")
  for verb in exit relaunch; do
    if [ "$verb" = exit ]; then
      out=$(run_control "$dir" rlomp exit); rc=$?
    else
      out=$(run_control "$dir" rlomp relaunch --note "preserve the old instructions"); rc=$?
    fi
    expect_code 1 "$rc" "$verb must propagate an ambiguous stop refusal"$'\n'"$out"
    assert_contains "$out" "endpoint reads 'ambiguous'" "$verb must name its unattributed endpoint"
    [ ! -s "$dir/fake/literal" ] || fail "$verb sent text to an ambiguous endpoint"
    [ ! -s "$dir/fake/keys" ] || fail "$verb sent keys to an ambiguous endpoint"
    [ "$(cat "$dir/home/data/rlomp/brief.md")" = "$before" ] \
      || fail "$verb changed the original instructions"
  done
  assert_contains "$(cat "$dir/home/state/rlomp.control-relaunch")" 'phase=failed:stopping' \
    "refused relaunch must retain its failed stop phase"
  pass "ambiguous stop: exit and relaunch return nonzero and preserve the agent's instructions"
}
test_ambiguous_stop_refuses_with_nonzero_status

test_relaunch_stops_a_readback_mismatch_under_its_own_control_lock() {
  local dir out rc id=readback-relaunch
  dir=$(new_case readback-relaunch "$id")
  add_ship_task "$dir" "$id"
  fm_fake_exit0 "$dir/fakebin" claude
  mkdir -p "$dir/requested-root" "$dir/home/config"
  printf '%s\n' "$dir/requested-root" > "$dir/home/config/claude-account"
  fm_test_claude_launch_readback "$dir/fakebin"
  # A real launch hook receipt proves the new worker's wrong root. The
  # relaunch transaction must stop it without nesting another control lock.
  out=$(FM_FAKE_EXEC_LAUNCH=1 FM_READBACK_CASE="$dir" FM_READBACK_WT="$dir/wt" \
    FM_READBACK_SERVED_ROOT="$dir/wrong-root" \
    run_control "$dir" "$id" relaunch --note 'Continue the existing task.' --model opus 2>&1); rc=$?
  expect_code 1 "$rc" "a mismatched replacement must fail its relaunch: $out"
  assert_contains "$out" "LAUNCH MISMATCH $id" 'mismatch must survive the parent spawn output redirection'
  [ -f "$dir/agent-alive" ] || fail "replacement must actually execute its native hook: $out"
  [ "$(cat "$dir/fake/command")" = zsh ] || fail "mismatched replacement was not stopped: $out"
  [ -f "$dir/home/state/$id.meta" ] && [ -d "$dir/wt" ] || fail 'failed relaunch preserves work'
  assert_not_contains "$out" 'another lifecycle action' 'parent must not race its own control lock'
  assert_contains "$(tail -n 1 "$dir/home/state/$id.status")" 'LAUNCH MISMATCH; the mismatched worker was stopped' \
    'the status record must say the mismatched worker was stopped'
  pass 'relaunch stops its mismatched replacement under the parent-owned control lock'
}
test_relaunch_stops_a_readback_mismatch_under_its_own_control_lock

# An interrupted Claude puts its unanswered resume doorbell back into the
# composer a moment after the interrupt (verified live on Claude Code
# 2.1.337). The stop must wait for that, clear the line, and then stop the
# replacement; an exit typed onto it is only a chat message.
test_relaunch_clears_a_restored_doorbell_and_stops_the_mismatch() {
  local dir out rc id=readback-restored
  dir=$(new_case readback-restored "$id")
  add_ship_task "$dir" "$id"
  fm_fake_exit0 "$dir/fakebin" claude
  mkdir -p "$dir/requested-root" "$dir/home/config"
  printf '%s\n' "$dir/requested-root" > "$dir/home/config/claude-account"
  fm_test_claude_launch_readback "$dir/fakebin"
  out=$(FM_FAKE_CU_ROW=60 FM_FAKE_RESTORE_PROMPT=1 FM_FAKE_EXEC_LAUNCH=1 FM_READBACK_CASE="$dir" FM_READBACK_WT="$dir/wt" \
    FM_READBACK_SERVED_ROOT="$dir/wrong-root" \
    run_control "$dir" "$id" relaunch --note 'Continue the existing task.' --model opus 2>&1); rc=$?
  expect_code 1 "$rc" "a mismatched replacement must fail its relaunch: $out"
  assert_grep 'Escape' "$dir/fake/keys" 'the busy replacement must be interrupted, which restores its prompt'
  [ ! -e "$dir/fake/restorable" ] || fail "the prompt was never restored, so this case proves nothing: $out"
  [ "$(grep -c '^C-u$' "$dir/fake/keys")" -gt 1 ] || fail "the wrapped doorbell must be cleared one row per press: $out"
  [ "$(cat "$dir/fake/command")" = zsh ] || fail "the replacement was not stopped: $(cat "$dir/fake/composer") $out"
  assert_contains "$(tail -n 1 "$dir/home/state/$id.status")" 'LAUNCH MISMATCH; the mismatched worker was stopped' \
    'the status record must say the mismatched worker was stopped'
  pass 'relaunch clears a restored resume doorbell and stops its mismatched replacement'
}
test_relaunch_clears_a_restored_doorbell_and_stops_the_mismatch

# A composer that never settles after the interrupt may still be refilling, so
# the stop refuses rather than type its exit command, and says so.
test_relaunch_refuses_to_exit_into_an_unsettled_composer() {
  local dir out rc id=readback-unsettled
  dir=$(new_case readback-unsettled "$id")
  add_ship_task "$dir" "$id"
  fm_fake_exit0 "$dir/fakebin" claude
  mkdir -p "$dir/requested-root" "$dir/home/config"
  printf '%s\n' "$dir/requested-root" > "$dir/home/config/claude-account"
  fm_test_claude_launch_readback "$dir/fakebin"
  out=$(FM_FAKE_COMPOSER_FLICKER=1 FM_CONTROL_SETTLE_WAIT=0.1 FM_FAKE_EXEC_LAUNCH=1 FM_READBACK_CASE="$dir" \
    FM_READBACK_WT="$dir/wt" FM_READBACK_SERVED_ROOT="$dir/wrong-root" \
    run_control "$dir" "$id" relaunch --note 'Continue the existing task.' --model opus 2>&1); rc=$?
  expect_code 1 "$rc" "an unsettled composer must fail the relaunch: $out"
  assert_contains "$out" 'kept changing' 'the refusal must say the composer never settled'
  # The one /exit is the original agent's ordinary stop before the relaunch.
  [ "$(grep -cx /exit "$dir/fake/literal")" = 1 ] || fail "no exit command may be typed into an unsettled composer: $out"
  assert_contains "$(tail -n 1 "$dir/home/state/$id.status")" 'could NOT be proven stopped' \
    'the status record must say the mismatched worker may still be running'
  pass 'relaunch refuses to type an exit into a composer that never settles'
}
test_relaunch_refuses_to_exit_into_an_unsettled_composer

# A mismatched replacement that does not act on its exit command is still
# running: the transaction says so, never that no agent is running.
test_relaunch_reports_a_mismatched_replacement_it_could_not_stop() {
  local dir out rc id=readback-stuck
  dir=$(new_case readback-stuck "$id")
  add_ship_task "$dir" "$id"
  fm_fake_exit0 "$dir/fakebin" claude
  mkdir -p "$dir/requested-root" "$dir/home/config"
  printf '%s\n' "$dir/requested-root" > "$dir/home/config/claude-account"
  fm_test_claude_launch_readback "$dir/fakebin"
  out=$(FM_FAKE_EXIT_IGNORED_AFTER_LAUNCH=1 FM_FAKE_EXEC_LAUNCH=1 FM_READBACK_CASE="$dir" FM_READBACK_WT="$dir/wt" \
    FM_READBACK_SERVED_ROOT="$dir/wrong-root" \
    run_control "$dir" "$id" relaunch --note 'Continue the existing task.' --model opus 2>&1); rc=$?
  expect_code 1 "$rc" "an unstopped mismatched replacement must fail its relaunch: $out"
  assert_contains "$out" "LAUNCH MISMATCH $id" 'the mismatch must be reported'
  [ "$(cat "$dir/fake/command")" = claude ] || fail "case must leave the replacement running: $out"
  assert_contains "$out" 'could not be proven stopped' 'the failed stop must be reported'
  assert_not_contains "$out" 'no running agent could be confirmed' 'a running replacement must not be reported absent'
  assert_contains "$(tail -n 1 "$dir/home/state/$id.status")" 'LAUNCH MISMATCH; the mismatched worker could NOT be proven stopped' \
    'the status record must say the mismatched worker may still be running'
  assert_contains "$(cat "$dir/home/state/$id.control-relaunch")" 'rollback=mismatched-replacement-not-stopped' \
    'the journal must name the unstopped replacement'
  [ -f "$dir/home/state/$id.meta" ] && [ -d "$dir/wt" ] || fail 'failed relaunch preserves work'
  pass 'relaunch reports a mismatched replacement it could not stop as possibly still running'
}
test_relaunch_reports_a_mismatched_replacement_it_could_not_stop

test_missing_worktree_refuses_before_stopping_anything
test_missing_instructions_refuse_before_stopping_anything
test_checkpoint_refusal_leaves_the_record_byte_identical
test_checkpoint_refuses_uninspectable_head_and_status
test_launch_failure_keeps_the_prior_record_and_reports_it
test_prepublication_failure_keeps_concurrent_durable_metadata
test_post_publication_launch_failure_keeps_the_new_record
test_stop_transport_failure_reconciles_a_dead_agent
test_complete_journal_failure_rolls_back_from_durable_phase
test_prepublication_abort_retires_replacement_wiring_and_busy_state
test_journal_records_the_checkpoint_it_proved
test_secondmate_relaunch_checkpoints_child_work_and_spares_the_charter
test_secondmate_relaunch_refuses_an_unmarked_home
test_secondmate_checkpoint_refuses_unreadable_child_state
test_secondmate_checkpoint_ignores_a_vanished_scratch_find_walk
test_concurrent_relaunch_is_refused
test_only_a_delegated_descendant_runs_under_the_holders_lock
test_direct_spawn_relaunch_participates_in_the_lifecycle_lock
test_promotion_participates_in_the_lifecycle_lock_before_metadata_resolution
test_spawn_relaunch_refuses_a_live_agent
test_spawn_relaunch_refuses_a_symlinked_task_record_before_inspection
test_spawn_relaunch_keeps_its_early_meta_lock_continuous
test_spawn_relaunch_refuses_a_pending_authoritative_close
test_spawn_relaunch_refuses_contradicting_flags
test_spawn_relaunch_refuses_an_unrecorded_task
test_spawn_relaunch_refuses_a_pane_outside_the_worktree
test_tmux_refuses_a_window_missing_from_its_session
test_tmux_refuses_a_session_that_cannot_be_found
test_tmux_refuses_when_the_server_is_gone
test_tmux_reclaims_a_window_that_predates_a_reboot
test_reclaim_refuses_an_unreadable_endpoint
test_herdr_relaunch_resumes_only_the_registered_pi_session
test_herdr_reclaim_adopts_a_pane_that_outlived_its_server
test_herdr_exit_reports_already_stopped_when_the_pane_outlived_its_server
test_herdr_rebind_stays_in_the_recorded_session
test_herdr_reclaim_refuses_an_agent_that_came_back
test_herdr_reclaim_keeps_the_task_whole
test_herdr_reclaim_of_an_unseeded_secondmate_refuses_before_launch
test_herdr_rebind_failure_from_a_plain_shell_names_the_real_cause
test_relaunch_reverifies_an_already_in_flight_item_instead_of_rewriting_it
test_relaunch_moves_a_drifted_item_back_in_flight
test_away_branch_relaunch_accepts_existing_dispatchable_items
test_relaunch_fixes_a_fresh_session_id_in_launch_and_record
test_pi_relaunch_fixes_a_fresh_session_id
test_resume_returns_the_recorded_session
test_secondmate_resume_keeps_the_rotated_session
test_secondmate_resume_refuses_a_malformed_pointer
test_secondmate_plugins_survive_relaunch_and_resume
test_secondmate_relaunch_and_resume_ignore_a_stale_journal_model
test_resume_of_a_stopped_agent_relaunches_its_session
test_resume_refuses_before_stop_without_a_session_or_resume_form
test_resume_uses_the_config_dir_that_holds_the_session
test_relaunch_reuses_recorded_loadout_and_workflows
test_relaunch_refuses_a_slot_another_task_now_holds
test_resume_moves_a_tmux_seat_to_orca_keeping_its_session_and_fallback
test_resume_move_refuses_while_the_session_runs_elsewhere
test_orca_agy_exit_stops_an_empty_composer
test_orca_agy_exit_clears_an_unsent_doorbell
test_orca_agy_exit_keeps_a_draft
test_orca_pi_exit_stops_an_empty_composer
test_orca_pi_exit_keeps_a_draft
test_resume_move_refuses_a_copy_left_live_after_the_stop
test_resume_moves_an_orca_seat_back_to_tmux
test_resume_move_refuses_what_it_cannot_carry
test_resume_move_stops_a_mismatched_replacement_on_its_new_backend
