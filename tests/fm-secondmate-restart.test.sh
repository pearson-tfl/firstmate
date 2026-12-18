#!/usr/bin/env bash
# bin/fm-secondmate-restart.sh: persist-then-restart, and the honest fallback.
#
# What these pin, all through the real commands (real fm-send, real durable
# steering inbox, real parent-owned reply expectation, real fm-control
# transaction) against a lifecycle-modelling session-provider stub:
#
#   1. The persist request is a GATE. Nothing is stopped until that mate's own
#      correlated answer lands on the parent channel, and a mate that never
#      answers keeps its agent and gets the re-read message instead.
#   2. The order is persist THEN restart, observable in what reaches the pane.
#   3. The persist request is the task-subset of /stow: it asks for open records
#      and task status, and explicitly not for the memory, learnings, or
#      captain-preference sweeps.
#   4. Every unsafe case says what is known: pre-restart capability and persist
#      failures use the nudge path, while a failed relaunch is reported as an
#      unknown outcome; none is reported as a clean reload.
#   5. A remote mate restarts by running the SAME local control-plane relaunch on
#      its host, over the fm-on transport, with the profile resolved from the
#      PARENT's own pin rather than the remote home's copy of it.
#   6. End to end with bin/fm-update.sh: a live mate whose home needed no
#      fast-forward is still named for restart and genuinely restarted, and one
#      whose runtime cannot prove a restart keeps the honest re-read path with
#      its agent left running.
#   7. A T3 mate, whose thread keeps its conversation so no replacement can be
#      launched into it, is routed by both passes to the re-read message on its
#      thread and never asked to persist for a restart that cannot come.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# shellcheck source=tests/t3-fake-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/t3-fake-lib.sh"

RESTART="$ROOT/bin/fm-secondmate-restart.sh"

fm_git_identity fmtest fmtest@example.com
TMP_ROOT=$(fm_test_tmproot fm-secondmate-restart)
mkdir -p "$TMP_ROOT"
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
trap 't3_fake_stop; chmod -R u+w -- "$TMP_ROOT" 2>/dev/null || true; rm -rf -- "$TMP_ROOT"' EXIT

# A session-provider stub that models the two things this pass depends on: the
# harness exit command stops the agent, a launch brief starts the replacement,
# and - when armed - the live mate ANSWERS a doorbell by doing what the persist
# request asks and reporting it on the parent channel with the correlation token
# the request carried. That answer is a real status append read by the real
# pending-reply machinery, not a stubbed verdict.
make_stub() {  # <case-dir>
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
    target=
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) target=$2; shift 2 ;;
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
        /exit|/quit)
          if [ -e "$D/remote-relaunch-start" ] && [ ! -e "$D/remote-relaunch-end" ]; then
            : > "$D/local-relaunch-during-remote"
          fi
          printf 'zsh' > "$D/command.$target"
          ;;
        *'fm-skill-opener.sh'*'encode'* | *'Firstmate operational input waiting: read'*)
          if [ "${FM_FAKE_EXEC_LAUNCH:-0}" = 1 ]; then
            bash -c "$payload" > "$D/launch.out" 2>&1 || exit 1
          fi
          cat "$D/becomes" > "$D/command.$target"
          ;;
        ': Firstmate instruction waiting: list '*)
          printf 'doorbell\n' >> "$D/rings"
          if [ -x "$D/on-doorbell" ]; then
            "$D/on-doorbell" "$payload"
          fi
          if [ -f "$D/answer-inbox" ]; then
            # Model the mate: read the newest instruction it was handed and
            # report back on the parent channel, carrying the correlation token
            # the request itself embedded.
            inbox=$(cat "$D/answer-inbox")
            corr=$(cat "$inbox"/*.msg 2>/dev/null \
              | grep -oE 'corr=[0-9a-f]{16}' | head -1)
            if [ -n "$corr" ]; then
              printf 'done [%s]: open records written down\n' "$corr" \
                >> "$(cat "$D/answer-status")"
            fi
          fi
          ;;
      esac
    else
      printf '%s\n' "$payload" >> "$D/keys"
    fi
    exit 0 ;;
  display-message)
    target=
    prev=
    for a in "$@"; do
      if [ "$prev" = -t ]; then target=$a; fi
      case "$a" in
        *pane_id*) printf '%%901\n'; exit 0 ;;
        *cursor_y*) printf '1\n'; exit 0 ;;
        *pane_current_command*)
          if [ -f "$D/command.$target" ]; then cat "$D/command.$target"; else cat "$D/command"; fi
          printf '\n'; exit 0 ;;
        *pane_current_path*) cat "$D/cwd"; printf '\n'; exit 0 ;;
      esac
      prev=$a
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
case "${1:-}" in
  ''|*[!0-9]*) ;;
  *) /bin/sleep 0.01 ;;
esac
exit 0
SH
  chmod +x "$fb/sleep"
}

# new_case <name> -> a parent home with a stub session provider.
new_case() {
  local dir="$TMP_ROOT/$1-$RANDOM"
  mkdir -p "$dir/home/state" "$dir/home/data" "$dir/home/config" "$dir/fake"
  printf 'claude\n' > "$dir/home/config/secondmate-harness"
  : > "$dir/fake/literal"
  : > "$dir/fake/keys"
  : > "$dir/fake/rings"
  printf 'claude' > "$dir/fake/command"
  printf 'claude' > "$dir/fake/becomes"
  make_stub "$dir"
  printf '%s\n' "$dir"
}

# add_local_mate <case-dir> <id> [harness] [backend-line]
# A live LOCAL second mate: a real git worktree for its home, plus the durable
# record this home keeps for it.
add_local_mate() {
  local dir=$1 id=$2 harness=${3:-claude} backend=${4:-}
  local home="$dir/home" smhome="$dir/$id-home"
  fm_git_worktree "$dir/$id-repo" "$smhome" "sm-$id"
  mkdir -p "$smhome/state" "$smhome/data" "$smhome/bin" "$home/data/$id"
  printf '%s\n' "$id" > "$smhome/.fm-secondmate-home"
  printf '# agents\n' > "$smhome/AGENTS.md"
  printf '# charter\n' > "$home/data/$id/brief.md"
  {
    echo "window=fmses:fm-$id"
    echo "endpoint_task_id=$id"
    echo "worktree=$smhome"
    echo "project=$smhome"
    echo "harness=$harness"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$smhome"
    [ -z "$backend" ] || echo "backend=$backend"
  } > "$home/state/$id.meta"
  printf '%s\n' "fm-$id" >> "$dir/fake/windows"
  printf '%s' "$smhome" > "$dir/fake/cwd"
}

# add_repo_backed_mate <case-dir> <id> [harness] [backend-line]
# Like add_local_mate, but the world is the one /updatefirstmate actually runs
# against: a bare origin, a firstmate repo clone on its default branch, and the
# mate's home as a DETACHED worktree of that repo already sitting on origin's tip.
# That "already current" home is the shape the old classifier skipped entirely.
add_repo_backed_mate() {  # <case-dir> <id> [harness] [backend]
  local dir=$1 id=$2 harness=${3:-claude} backend=${4:-}
  local home="$dir/home" repo="$dir/fmrepo" smhome="$dir/$id-home"
  if [ ! -d "$repo" ]; then
    git init -q --bare "$dir/origin.git"
    git -C "$dir/origin.git" symbolic-ref HEAD refs/heads/main
    git clone -q "$dir/origin.git" "$dir/seed" 2>/dev/null
    mkdir -p "$dir/seed/bin" "$dir/seed/.agents/skills"
    printf '# agents\n' > "$dir/seed/AGENTS.md"
    printf 'echo a\n' > "$dir/seed/bin/tool.sh"
    printf 's1\n' > "$dir/seed/.agents/skills/note.md"
    # The operational dirs a live home carries are gitignored in a real firstmate
    # checkout; without that the home would read as dirty and be skipped.
    printf '/data/\n/state/\n/config/\n/projects/\n/.no-mistakes/\n.fm-secondmate-home\n' \
      > "$dir/seed/.gitignore"
    git -C "$dir/seed" add -A
    git -C "$dir/seed" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm c1
    git -C "$dir/seed" push -q origin main
    git clone -q "$dir/origin.git" "$repo"
    git -C "$repo" remote set-head origin main >/dev/null 2>&1 || true
    touch "$home/state/.last-watcher-beat"
  fi
  git -C "$repo" worktree add -q --detach "$smhome" main
  mkdir -p "$smhome/state" "$smhome/data" "$home/data/$id"
  printf '%s\n' "$id" > "$smhome/.fm-secondmate-home"
  printf '# charter\n' > "$home/data/$id/brief.md"
  {
    echo "window=fmses:fm-$id"
    echo "endpoint_task_id=$id"
    echo "worktree=$smhome"
    echo "project=$smhome"
    echo "harness=$harness"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$smhome"
    [ -z "$backend" ] || echo "backend=$backend"
  } > "$home/state/$id.meta"
  printf '%s\n' "fm-$id" >> "$dir/fake/windows"
  printf '%s' "$smhome" > "$dir/fake/cwd"
}

# run_update_in_case <case-dir>: the real /updatefirstmate mechanics over that world.
run_update_in_case() {
  local dir=$1
  env PATH="$dir/fakebin:$PATH" FM_FAKE_DIR="$dir/fake" \
    FM_ROOT_OVERRIDE="$dir/fmrepo" FM_HOME="$dir/home" \
    FM_SSH_BIN="${FM_TEST_SSH_BIN:-ssh}" \
    "$ROOT/bin/fm-update.sh" 2>/dev/null
}

# arm_answer <case-dir> <id>: make the modelled mate answer the persist request.
arm_answer() {
  local dir=$1 id=$2
  printf '%s' "$dir/home/state/$id.inbox" > "$dir/fake/answer-inbox"
  printf '%s' "$dir/home/state/$id.status" > "$dir/fake/answer-status"
}

run_restart() {  # <case-dir> <args...>
  local dir=$1; shift
  env PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    FM_SPAWN_NO_GUARD=1 FM_SECONDMATE_PERSIST_POLL=1 \
    FM_SECONDMATE_PERSIST_WAIT="${FM_TEST_PERSIST_WAIT:-30}" \
    FM_CONTROL_POLL=0.01 FM_CONTROL_EXIT_WAIT=0.05 FM_CONTROL_LAUNCH_WAIT=0.05 \
    FM_SSH_BIN="${FM_TEST_SSH_BIN:-ssh}" \
    "$RESTART" "$@" 2>&1
}

# --- T1: the persist request is the task subset of /stow, and it gates --------
test_persist_gates_and_asks_only_for_open_records() {
  local dir out rc request
  dir=$(new_case gate)
  add_local_mate "$dir" sm1
  # No answer armed: the mate never confirms its open work is written down.
  out=$(FM_TEST_PERSIST_WAIT=0 run_restart "$dir" fm-sm1); rc=$?

  expect_code 3 "$rc" "an unconfirmed persist is a fallback, not a success"$'\n'"$out"
  assert_contains "$out" "nudged: sm1:" "an unconfirmed persist must fall back to the re-read message"
  assert_contains "$out" "its open work is written down" "the fallback must name the missing confirmation"
  assert_not_contains "$out" "restarted: sm1" "a mate that never confirmed must not be restarted"
  assert_contains "$out" "summary: 0 of 1 restarted" "the summary must not claim a reload"
  # The agent is untouched: nothing exited, nothing relaunched.
  assert_no_grep '^/exit$' "$dir/fake/literal" "the agent was stopped without a confirmed persist"
  assert_absent "$dir/home/state/sm1.control-relaunch" \
    "a restart transaction was opened without a confirmed persist"
  grep -h '^phase=' "$dir/home/state/pending-replies"/* | grep -q '^phase=awaiting_report$' \
    || fail "the timed-out persist expectation was closed instead of left to recovery"

  # The request the mate actually received is the open-record half of /stow only.
  request=$(cat "$dir/home/state/sm1.inbox"/*.msg)
  assert_contains "$request" "Open-record persistence" "the request must reuse stow's open-record contract"
  assert_contains "$request" "file a task for each open record" "the request must ask for the unfiled open records"
  assert_contains "$request" "correct any task whose status" "the request must ask for stale task status"
  assert_contains "$request" "captain call you had formed but never registered" \
    "the request must flush an unregistered captain call"
  assert_contains "$request" "Do NOT run the memory, learnings, or captain-preference sweeps" \
    "the request must exclude the memory curation half of stow"
  pass "T1 persist is a gate, and asks for open records and task status only"
}

# --- T2: persist THEN restart, in that order --------------------------------
test_persist_precedes_restart() {
  local dir out rc doorbell_line exit_line
  dir=$(new_case order)
  add_local_mate "$dir" sm1
  arm_answer "$dir" sm1

  out=$(run_restart "$dir" sm1); rc=$?

  expect_code 0 "$rc" "a confirmed persist should restart the mate"$'\n'"$out"
  assert_contains "$out" "restarted: sm1 (claude)" "the mate should be restarted on its pinned runtime"
  assert_contains "$out" "summary: 1 of 1 restarted, 0 nudged, 0 unreached" "the summary should report the reload"
  # The pane transcript orders the two phases: the instruction doorbell first,
  # the harness exit command only after it.
  doorbell_line=$(grep -n '^: Firstmate instruction waiting: ' "$dir/fake/literal" | head -1 | cut -d: -f1)
  exit_line=$(grep -n '^/exit$' "$dir/fake/literal" | head -1 | cut -d: -f1)
  [ -n "$doorbell_line" ] || fail "the persist request never reached the mate"
  [ -n "$exit_line" ] || fail "the mate was never stopped, so it was not restarted"
  [ "$doorbell_line" -lt "$exit_line" ] \
    || fail "the agent was stopped before it was asked to persist (persist line $doorbell_line, exit line $exit_line)"
  # The reply expectation is settled rather than left open behind the restart.
  grep -h '^phase=' "$dir/home/state/pending-replies"/* | grep -q '^phase=resolved$' \
    || fail "the persist answer did not settle its durable expectation"
  pass "T2 the mate persists before anything is stopped"
}

# --- T2b: an answer delivered at a zero-second bound still releases the gate -
test_arrived_answer_precedes_deadline_check() {
  local dir out rc
  dir=$(new_case arrived-at-bound)
  add_local_mate "$dir" sm1
  arm_answer "$dir" sm1

  out=$(FM_TEST_PERSIST_WAIT=0 run_restart "$dir" sm1); rc=$?

  expect_code 0 "$rc" "an answer delivered with the request must beat the deadline check"$'\n'"$out"
  assert_contains "$out" "restarted: sm1" "the arrived persist answer was ignored at the deadline"
  pass "T2b an arrived persist answer is resolved before timeout"
}

# --- T2c: an answer arriving between resolution and timeout wins -------------
test_answer_between_resolution_and_timeout_wins() {
  local dir out rc
  dir=$(new_case answer-at-timeout-decision)
  add_local_mate "$dir" sm1

  # Delay the modelled answer until the first resolution attempt has completed
  # its unsuccessful status scan. The real pending-reply machinery publishes
  # that scan signature with mv; this wrapper appends the correlated answer only
  # after that publication, reproducing the boundary race deterministically.
  cat > "$dir/fakebin/mv" <<'SH'
#!/usr/bin/env bash
set -u
/bin/mv "$@" || exit $?
target=${!#}
case "$target" in
  "${FM_FAKE_DIR%/fake}"/home/state/pending-replies/*)
    if [ ! -e "$FM_FAKE_DIR/answer-after-scan" ] \
      && grep -q '^parent_status_scan_signature=.' "$target"; then
      : > "$FM_FAKE_DIR/answer-after-scan"
      corr=${target##*/}
      status=$(sed -n 's/^parent_status=//p' "$target")
      printf 'done [corr=%s]: open records written down\n' "$corr" >> "$status"
    fi
    ;;
esac
SH
  chmod +x "$dir/fakebin/mv"

  out=$(FM_TEST_PERSIST_WAIT=0 run_restart "$dir" sm1); rc=$?

  expect_code 0 "$rc" "an answer already on disk at the timeout decision must release the gate"$'\n'"$out"
  assert_contains "$out" "restarted: sm1" "the reply that raced the timeout was ignored"
  assert_not_contains "$out" "nudged: sm1" "a confirmed mate must not take the timeout fallback"
  pass "T2c a reply between the preliminary scan and timeout decision wins"
}

# --- T3: a runtime that cannot prove a restart never gets one ----------------
test_unprovable_runtime_falls_back() {
  local dir out rc
  dir=$(new_case unprovable)
  # zellij has no recovery-grade agent-state classifier, so "the old agent
  # stopped and the replacement came up" can never be established there.
  add_local_mate "$dir" sm1 claude zellij

  out=$(run_restart "$dir" sm1); rc=$?

  expect_code 3 "$rc" "an unprovable runtime must not report a reload"$'\n'"$out"
  assert_contains "$out" "nudged: sm1:" "an unprovable runtime must fall back to the re-read message"
  assert_contains "$out" "cannot prove an agent stopped" "the fallback must name the runtime limit"
  assert_not_contains "$out" "restarted: sm1" "an unprovable runtime must not be reported as restarted"
  # It is never even asked to spend a turn persisting, because it could not be
  # restarted afterwards either way; the only thing it was handed is the nudge.
  assert_no_grep 'Open-record persistence' "$dir/home/state/sm1.inbox/001.msg" \
    "a mate that cannot be restarted should not be asked to persist first"
  assert_grep 're-read your AGENTS.md' "$dir/home/state/sm1.inbox/001.msg" \
    "the fallback should hand the mate the ordinary re-read message"
  pass "T3 a runtime that cannot prove a restart falls back to the re-read message"
}

# --- T4: a mate with no durable record in this home --------------------------
test_unknown_mate_is_accounted_for() {
  local dir out rc
  dir=$(new_case unknown)
  add_local_mate "$dir" sm1
  arm_answer "$dir" sm1

  out=$(run_restart "$dir" sm1 ghost); rc=$?

  expect_code 3 "$rc" "an unknown mate must not pass silently"$'\n'"$out"
  assert_contains "$out" "restarted: sm1" "the known mate should still be restarted"
  assert_contains "$out" "ghost:" "the unknown mate must be accounted for by name"
  assert_contains "$out" "no durable record" "the unknown mate's reason must be concrete"
  assert_contains "$out" "summary: 1 of 2 restarted, 0 nudged, 1 unreached" "the summary must count both mates"
  pass "T4 every named mate is accounted for, including one this home does not know"
}

# --- T5: a refused restart leaves the mate running and says so ---------------
test_refused_restart_falls_back_without_claiming_a_reload() {
  local dir out rc before
  dir=$(new_case refused)
  add_local_mate "$dir" sm1
  arm_answer "$dir" sm1
  # muse is a crewmate-only adapter, so the control plane refuses a secondmate
  # relaunch onto it BEFORE stopping anything.
  printf 'muse\n' > "$dir/home/config/secondmate-harness"
  before=$(cat "$dir/fake/command")

  out=$(run_restart "$dir" sm1); rc=$?

  expect_code 3 "$rc" "a refused restart must not be reported as a reload"$'\n'"$out"
  assert_contains "$out" "unreached: sm1:" "a failed restart must be reported as unknown"
  assert_contains "$out" "restart outcome is unknown" "the report must not attribute an ambiguous failure"
  assert_not_contains "$out" "nudged: sm1" "a failed restart must not claim the old agent was nudged"
  assert_not_contains "$out" "restarted: sm1" "a refused restart must not be reported as restarted"
  [ "$(cat "$dir/fake/command")" = "$before" ] \
    || fail "a refusal before the stop should leave the running agent exactly as it was"
  assert_no_grep '^/exit$' "$dir/fake/literal" "a pre-stop refusal must not have stopped the agent"
  pass "T5 a refused restart leaves the mate running and reports an unknown outcome"
}

# --- T5b: the reason carries the refusal, not a guard warning ahead of it -----
# A real relaunch can print the supervision guard's warnings before its own
# refusal; the report must name the refusal. The stand-in replaces only
# fm-control.sh in a bin of links to the real scripts, and leads its output
# with the queued-wakes warning exactly as bin/fm-guard.sh prints it.
test_refusal_reason_skips_guard_warnings() {
  local dir out rc f
  dir=$(new_case guard-warning)
  add_local_mate "$dir" sm1
  arm_answer "$dir" sm1
  mkdir -p "$dir/bin"
  for f in "$ROOT"/bin/*; do ln -s "$f" "$dir/bin/${f##*/}"; done
  rm -f "$dir/bin/fm-control.sh"
  cat > "$dir/bin/fm-control.sh" <<'SH'
#!/usr/bin/env bash
echo "WARNING: queued wakes pending - drain them with bin/fm-wake-drain.sh before anything else." >&2
echo "NOTICE: wake rows held by the live supervision branch - it presents and acknowledges them; do not drain them from here." >&2
echo "error: task sm1's composer state is 'unknown', not proven empty; refusing to type the /quit exit command" >&2
exit 1
SH
  chmod +x "$dir/bin/fm-control.sh"

  out=$(RESTART="$dir/bin/fm-secondmate-restart.sh" run_restart "$dir" sm1); rc=$?

  expect_code 3 "$rc" "a refused restart must not be reported as a reload"$'\n'"$out"
  assert_contains "$out" "unreached: sm1: the restart outcome is unknown: task sm1's composer state is 'unknown', not proven empty" \
    "the reason must carry fm-control's own refusal"
  assert_not_contains "$out" "queued wakes" "a guard warning must not stand in for the refusal"
  pass "T5b the restart reason skips guard warnings and carries the refusal"
}

# --- T6: a remote mate restarts over the fm-on hop, on the parent's pin -------
# The seam decodes what fm-on.sh actually put on the wire, so this pins the
# host-local command and the profile the PARENT resolved, not a local shortcut.
# The far side also models the live mate: it answers the persist request that
# crossed the same hop, on the parent channel, with that request's own token.
setup_remote_case() {  # <case-dir> <id> <ssh-mode>
  local dir=$1 id=$2 mode=$3
  local fb="$dir/fakebin"
  mkdir -p "$dir/$id-home"
  {
    echo "window=remote:$id"
    echo "endpoint_task_id=$id"
    echo "worktree=$dir/$id-home"
    echo "project=$dir/$id-home"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$dir/$id-home"
    echo "remote_host=remote-mac"
    echo "remote_backend=herdr"
    echo "remote_target=fm-remote:2ndmate-$id"
  } > "$dir/home/state/$id.meta"
  printf -- '- %s - remote domain (host: remote-mac; root: /srv/fm; home: /srv/%s; scope: things; projects: p; added 2026-09-03)\n' \
    "$id" "$id" > "$dir/home/data/secondmates.md"
  cat > "$fb/fake-ssh" <<'SH'
#!/usr/bin/env bash
set -u
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift 2 ;; --) shift; break ;; *) exit 90 ;; esac
done
shift 2  # host, fm-remote-entrypoint.sh
argv_b64=$4
decode() { printf '%s' "$1" | base64 --decode 2>/dev/null || printf '%s' "$1" | base64 -D; }
rargs=()
while IFS= read -r -d '' a; do rargs+=("$a"); done < <(decode "$argv_b64")
stdin_payload=$(cat)
printf '%s\n' "${rargs[*]}" >> "$FM_FAKE_SSH_LOG"
case "${FM_FAKE_SSH_MODE:-ok}" in
  unreachable) exit 255 ;;
esac
case "${rargs[1]:-}" in
  send-stdin)
    # Model the live remote mate: act on the instruction and report back on the
    # parent channel, carrying the correlation token the request embedded.
    if [ -n "${FM_FAKE_ANSWER_STATUS:-}" ]; then
      corr=$(printf '%s' "$stdin_payload" | grep -oE 'corr=[0-9a-f]{16}' | head -1)
      [ -z "$corr" ] || printf 'done [%s]: open records written down\n' "$corr" \
        >> "$FM_FAKE_ANSWER_STATUS"
    fi
    ;;
  relaunch)
    case "${FM_FAKE_SSH_MODE:-ok}" in
      slow-relaunch)
        : > "$FM_FAKE_DIR/remote-relaunch-start"
        /bin/sleep 2
        : > "$FM_FAKE_DIR/remote-relaunch-end"
        ;;
    esac
    printf 'relaunched %s harness=%s from=claude model=%s effort=%s backend=herdr endpoint=fm-remote:2ndmate-%s worktree=/srv/fm\n' \
      "${rargs[2]}" "${rargs[3]}" "${rargs[4]}" "${rargs[5]}" "${rargs[2]}"
    printf 'schema=fm-remote-secondmate-control.v1\n'
    printf 'backend=herdr\n'
    printf 'target=fm-remote:2ndmate-%s\n' "${rargs[2]}"
    printf 'herdr_session=fm-remote\n'
    printf 'harness=%s\n' "${rargs[3]}"
    printf 'model=%s\n' "${rargs[4]}"
    printf 'effort=%s\n' "${rargs[5]}"
    ;;
esac
exit 0
SH
  chmod +x "$fb/fake-ssh"
  : > "$dir/ssh.log"
  export FM_FAKE_SSH_LOG="$dir/ssh.log"
  export FM_FAKE_SSH_MODE="$mode"
  export FM_TEST_SSH_BIN="$fb/fake-ssh"
}

test_remote_mate_restarts_over_the_transport_hop() {
  local dir out rc relaunch_line
  dir=$(new_case remote)
  setup_remote_case "$dir" sm2 ok
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm2.status"
  # The parent's own pin is what the replacement must run on; the remote home's
  # copy of config/secondmate-harness is a different home's file.
  printf 'codex big-model high\n' > "$dir/home/config/secondmate-harness"

  out=$(run_restart "$dir" fm-sm2); rc=$?
  unset FM_FAKE_ANSWER_STATUS

  expect_code 0 "$rc" "a remote mate should restart over its transport hop"$'\n'"$out"
  assert_contains "$out" "restarted: sm2 on remote-mac (codex)" \
    "a remote restart should be reported with its host and the parent's pinned runtime"
  relaunch_line=$(grep '^fm-remote-secondmate-control.sh relaunch' "$dir/ssh.log" | head -1)
  [ -n "$relaunch_line" ] || fail "no relaunch crossed the transport hop"$'\n'"$(cat "$dir/ssh.log")"
  [ "$relaunch_line" = "fm-remote-secondmate-control.sh relaunch sm2 codex big-model high" ] \
    || fail "the host-local relaunch did not carry the parent's resolved profile: $relaunch_line"
  # The persist request crossed the SAME hop before the restart did.
  [ "$(grep -n '^fm-remote-secondmate-control.sh send-stdin' "$dir/ssh.log" | head -1 | cut -d: -f1)" \
     -lt "$(grep -n '^fm-remote-secondmate-control.sh relaunch' "$dir/ssh.log" | head -1 | cut -d: -f1)" ] \
    || fail "the remote mate was restarted before it was asked to persist"$'\n'"$(cat "$dir/ssh.log")"
  pass "T6 a remote mate restarts through the host-local control plane over the fm-on hop"
}

# --- T6b: a per-mate override decides which runtime that mate lands on -------
# The default line is what a mate without its own override gets; a mate with one
# gets its own, and an unreadable pin is a per-mate refusal that keeps the
# running agent instead of migrating it onto whatever the default says today.
test_remote_restart_lands_on_the_per_mate_pin() {
  local dir out rc relaunch_line
  dir=$(new_case matepin)
  setup_remote_case "$dir" sm2 ok
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm2.status"
  printf 'codex big-model high\nmate sm2: pi mate-model max\n' > "$dir/home/config/secondmate-harness"

  out=$(run_restart "$dir" sm2); rc=$?
  unset FM_FAKE_ANSWER_STATUS

  expect_code 0 "$rc" "a mate with its own override should restart onto it"$'\n'"$out"
  relaunch_line=$(grep '^fm-remote-secondmate-control.sh relaunch' "$dir/ssh.log" | head -1)
  [ "$relaunch_line" = "fm-remote-secondmate-control.sh relaunch sm2 pi mate-model max" ] \
    || fail "the mate's own override did not reach the host relaunch: $relaunch_line\n$out"
  pass "T6a a remote mate with a per-mate override restarts onto that override, not the default pin"
}

test_remote_restart_uses_the_default_for_an_unpinned_mate() {
  local dir out rc relaunch_line
  dir=$(new_case matenopin)
  setup_remote_case "$dir" sm2 ok
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm2.status"
  printf 'codex big-model high\nmate some-other-mate: muse other-model low\n' > "$dir/home/config/secondmate-harness"

  out=$(run_restart "$dir" sm2); rc=$?
  unset FM_FAKE_ANSWER_STATUS

  expect_code 0 "$rc" "a mate with no override should restart onto the default pin"$'\n'"$out"
  relaunch_line=$(grep '^fm-remote-secondmate-control.sh relaunch' "$dir/ssh.log" | head -1)
  [ "$relaunch_line" = "fm-remote-secondmate-control.sh relaunch sm2 codex big-model high" ] \
    || fail "an unpinned mate did not resolve the default pin: $relaunch_line\n$out"
  pass "T6b a remote mate with no override line still restarts onto the default pin"
}

# The restart half of the opt-in scope: a pin file that declares no
# "mate <id>:" line is read exactly as it was before that grammar existed, so a
# second default line and a fourth token must not stop the restart. The mate
# still restarts onto the first line's runtime.
test_remote_restart_with_a_legacy_pin_file_uses_the_first_line() {
  local dir out rc relaunch_line
  dir=$(new_case matelegacypin)
  setup_remote_case "$dir" sm2 ok
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm2.status"
  printf 'codex big-model high extra\ngrok other-model low\n' > "$dir/home/config/secondmate-harness"

  out=$(run_restart "$dir" sm2); rc=$?
  unset FM_FAKE_ANSWER_STATUS

  expect_code 0 "$rc" "a legacy pin file must not refuse a restart"$'\n'"$out"
  relaunch_line=$(grep '^fm-remote-secondmate-control.sh relaunch' "$dir/ssh.log" | head -1)
  [ "$relaunch_line" = "fm-remote-secondmate-control.sh relaunch sm2 codex big-model high" ] \
    || fail "the restart did not use the first line of the legacy pin: $relaunch_line\n$out"
  pass "T6d a legacy pin file still restarts the mate onto its first line"
}

test_remote_restart_refuses_an_unreadable_per_mate_pin() {
  local dir out rc
  dir=$(new_case matebadpin)
  setup_remote_case "$dir" sm2 ok
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm2.status"
  printf 'codex big-model high\nmate sm2: pi mate-model max\nmate sm2: muse other-model low\n' > "$dir/home/config/secondmate-harness"

  out=$(run_restart "$dir" sm2); rc=$?
  unset FM_FAKE_ANSWER_STATUS

  expect_code 3 "$rc" "an unreadable pin is a fallback, never a claimed reload"$'\n'"$out"
  assert_contains "$out" "its configured runtime pin could not be read" \
    "the per-mate refusal must name what could not be resolved"
  assert_contains "$out" "line 3" "the per-mate refusal must carry the pin file's line number"
  assert_contains "$out" "summary: 0 of 1 restarted" "an unreadable pin must not be reported as a reload"
  [ -z "$(grep '^fm-remote-secondmate-control.sh relaunch' "$dir/ssh.log" || true)" ] \
    || fail "a mate with an unreadable pin must not be restarted over the transport hop"
  pass "T6c an unreadable per-mate pin falls back to the re-read path with its agent left running"
}

# --- T7: an unreachable host is unknown, never a claimed reload --------------
test_unreachable_host_is_reported_unknown() {
  local dir out rc
  dir=$(new_case unreachable)
  setup_remote_case "$dir" sm3 unreachable

  out=$(run_restart "$dir" sm3); rc=$?

  expect_code 3 "$rc" "an unreachable host must not be reported as a reload"$'\n'"$out"
  assert_not_contains "$out" "restarted: sm3" "an unreachable host must not be claimed as restarted"
  assert_contains "$out" "sm3:" "the unreachable mate must still be named"
  assert_contains "$out" "could not be delivered" "an unreachable host must be reported as undelivered, not as reloaded"
  pass "T7 an unreachable host is reported honestly instead of claimed as reloaded"
}

# --- T8: a local restart lands on this home's durable pin, and says which -----
test_local_restart_uses_the_home_pin_and_reports_what_ran() {
  local dir out rc
  dir=$(new_case pin)
  add_local_mate "$dir" sm1
  arm_answer "$dir" sm1
  printf 'codex\n' > "$dir/home/config/secondmate-harness"
  printf 'codex' > "$dir/fake/becomes"

  out=$(run_restart "$dir" sm1); rc=$?

  expect_code 0 "$rc" "a pinned local restart should succeed"$'\n'"$out"
  assert_contains "$out" "restarted: sm1 (codex)" \
    "the restart should land on this home's pin and report the runtime that actually came up"
  [ "$(grep '^harness=' "$dir/home/state/sm1.meta" | tail -1)" = "harness=codex" ] \
    || fail "the durable record did not follow the replacement onto the pinned runtime"
  pass "T8 a local restart re-resolves this home's pin and reports the runtime that came up"
}

test_native_ultra_restart_keeps_local_and_remote_profiles() {
  local dir out rc relaunch_line
  dir=$(new_case native-local)
  add_local_mate "$dir" sm1
  arm_answer "$dir" sm1
  printf 'pi codex-native/gpt-6-astra ultra\n' > "$dir/home/config/secondmate-harness"
  printf 'pi' > "$dir/fake/becomes"
  printf '#!/usr/bin/env bash\nprintf "Options: --tui-mode\\n"\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"
  out=$(run_restart "$dir" sm1); rc=$?
  expect_code 0 "$rc" "native local restart failed: $out"
  assert_contains "$out" "restarted: sm1 (pi)" "native local restart did not complete"
  assert_contains "$(cat "$dir/home/state/sm1.meta")" "effort=ultra" "local restart dropped native effort"
  assert_contains "$(cat "$dir/fake/literal")" "--codex-effort 'ultra'" "local restart dropped native launch flag"

  dir=$(new_case native-remote)
  setup_remote_case "$dir" sm2 ok
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm2.status"
  printf 'pi-signed codex-native/gpt-6-astra ultra\n' > "$dir/home/config/secondmate-harness"
  out=$(run_restart "$dir" sm2); rc=$?
  unset FM_FAKE_ANSWER_STATUS
  expect_code 0 "$rc" "native remote restart failed: $out"
  relaunch_line=$(grep '^fm-remote-secondmate-control.sh relaunch' "$dir/ssh.log" | head -1)
  [ "$relaunch_line" = "fm-remote-secondmate-control.sh relaunch sm2 pi-signed codex-native/gpt-6-astra ultra" ] \
    || fail "remote restart dropped native profile: $relaunch_line"
  pass "native Ultra survives local restart and the remote restart transport"
}

# --- T9: an unrelated concurrent reply cannot release the persist gate -------
test_concurrent_reply_cannot_release_persist_gate() {
  local dir out rc state corr rec
  dir=$(new_case correlation)
  add_local_mate "$dir" sm1
  state="$dir/home/state"
  corr=ffffffffffffffff
  rec="$state/pending-replies/$corr"
  cat > "$dir/fake/on-doorbell" <<SH
#!/usr/bin/env bash
[ ! -e "$dir/fake/concurrent-created" ] || exit 0
: > "$dir/fake/concurrent-created"
mkdir -p "$state/pending-replies"
cat > "$rec" <<EOF
phase=awaiting_report
task_id=sm1
parent_status=$state/sm1.status
parent_status_scan_signature=
delivered_epoch=1
resolved_epoch=
resolved_via=
EOF
printf 'done [corr=$corr]: unrelated request answered\n' >> "$state/sm1.status"
SH
  chmod +x "$dir/fake/on-doorbell"

  out=$(FM_TEST_PERSIST_WAIT=0 run_restart "$dir" sm1); rc=$?

  expect_code 3 "$rc" "an unrelated concurrent answer must not release the persist gate"$'\n'"$out"
  assert_not_contains "$out" "restarted: sm1" "the unrelated answer authorized a restart"
  assert_no_grep '^/exit$' "$dir/fake/literal" "the unrelated answer stopped the mate"
  pass "T9 the persist gate retains its explicitly allocated correlation"
}

# --- T10: one unanswered mate does not hold a confirmed mate behind it -------
test_persist_waits_are_polled_together() {
  local dir out rc exit_line nudge_line
  dir=$(new_case concurrent-waits)
  add_local_mate "$dir" sm1
  add_local_mate "$dir" sm2
  arm_answer "$dir" sm2

  out=$(FM_TEST_PERSIST_WAIT=3 run_restart "$dir" sm1 sm2); rc=$?

  expect_code 3 "$rc" "the unanswered mate should fall back after the confirmed mate restarts"$'\n'"$out"
  exit_line=$(grep -n '^/exit$' "$dir/fake/literal" | head -1 | cut -d: -f1)
  nudge_line=$(grep -n '^: Firstmate instruction waiting: ' "$dir/fake/literal" | tail -1 | cut -d: -f1)
  [ -n "$exit_line" ] && [ -n "$nudge_line" ] && [ "$exit_line" -lt "$nudge_line" ] \
    || fail "the first mate's timeout held the confirmed second mate behind it: $out"
  pass "T10 pending persist answers are polled as one fleet"
}

# --- T11: a failed post-stop relaunch is not described as a nudge ------------
test_post_stop_failure_is_reported_unreached() {
  local dir out rc
  dir=$(new_case post-stop)
  add_local_mate "$dir" sm1
  arm_answer "$dir" sm1
  printf 'zsh' > "$dir/fake/becomes"

  out=$(run_restart "$dir" sm1); rc=$?

  expect_code 3 "$rc" "a post-stop relaunch failure must remain accounted for"$'\n'"$out"
  assert_contains "$out" "unreached: sm1:" "a stopped mate must be reported as unreached"
  assert_contains "$out" "restart outcome is unknown" "the report must not attribute the failed lifecycle operation"
  assert_not_contains "$out" "nudged: sm1" "a durable enqueue must not masquerade as a running mate's nudge"
  assert_contains "$out" "summary: 0 of 1 restarted, 0 nudged, 1 unreached" \
    "the summary must not claim that a stopped mate remains on older instructions with a message"
  pass "T11 post-stop restart failure is never misreported as a nudge"
}

# --- T12: relaunch work does not stop polling other persist answers ----------
test_relaunches_do_not_block_persist_polling() {
  local dir out rc
  dir=$(new_case relaunch-polling)
  setup_remote_case "$dir" sm1 slow-relaunch
  add_local_mate "$dir" sm2
  printf -- '- sm2 - local domain (home: %s; scope: things; projects: p; added 2026-09-03)\n' \
    "$dir/sm2-home" >> "$dir/home/data/secondmates.md"
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm1.status"
  arm_answer "$dir" sm2

  out=$(FM_TEST_PERSIST_WAIT=5 run_restart "$dir" sm1 sm2); rc=$?
  unset FM_FAKE_ANSWER_STATUS

  expect_code 0 "$rc" "both confirmed mates should restart independently"$'\n'"$out"
  assert_present "$dir/fake/local-relaunch-during-remote" \
    "the slow first relaunch blocked lifecycle progress for the second mate"
  assert_contains "$out" "summary: 2 of 2 restarted, 0 nudged, 0 unreached" \
    "parallel relaunches were not both accounted for"
  assert_grep 'fm-remote-secondmate-control.sh relaunch sm1 claude default default' "$dir/ssh.log" \
    "an absent remote model and effort pin were not expressed as explicit defaults"
  pass "T12 relaunch waits do not block fleet persistence polling"
}

# --- T13: a worker that cannot publish its result cannot hang the pass -------
test_unpublished_worker_result_is_accounted_for() {
  local dir out rc_file driver i result_dir
  dir=$(new_case worker-result)
  setup_remote_case "$dir" sm1 slow-relaunch
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm1.status"
  out="$dir/restart.out"
  rc_file="$dir/restart.rc"

  ( run_restart "$dir" sm1 > "$out" 2>&1; printf '%s\n' "$?" > "$rc_file" ) &
  driver=$!
  result_dir=
  i=0
  while [ "$i" -lt 200 ]; do
    result_dir=$(find "$dir/home/state" -maxdepth 1 -type d -name '.secondmate-restart.*' -print -quit)
    [ -e "$dir/fake/remote-relaunch-start" ] && [ -n "$result_dir" ] && break
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -n "$result_dir" ] || { kill "$driver" 2>/dev/null || true; fail "restart result directory never appeared"; }
  rm -rf -- "$result_dir"
  i=0
  while kill -0 "$driver" 2>/dev/null && [ "$i" -lt 400 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  if kill -0 "$driver" 2>/dev/null; then
    kill "$driver" 2>/dev/null || true
    wait "$driver" 2>/dev/null || true
    fail "a terminated restart worker left the parent hung"
  fi
  wait "$driver" 2>/dev/null || true
  unset FM_FAKE_ANSWER_STATUS

  [ "$(cat "$rc_file")" = 3 ] || fail "an unpublished worker result did not fail as accounted"
  assert_contains "$(cat "$out")" "restart worker exited before publishing an outcome" \
    "the missing worker result was not reported"
  assert_contains "$(cat "$out")" "summary: 0 of 1 restarted, 0 nudged, 1 unreached" \
    "the missing worker result was not included in the summary"
  pass "T13 a dead restart worker cannot hang the parent"
}

# --- T14: result publication after the first probe remains authoritative -----
test_result_published_while_reaping_is_honored() {
  local dir out rc
  dir=$(new_case result-race)
  setup_remote_case "$dir" sm1 slow-relaunch
  export FM_FAKE_ANSWER_STATUS="$dir/home/state/sm1.status"
  cat > "$dir/fakebin/ps" <<'SH'
#!/usr/bin/env bash
if [ -e "$FM_FAKE_DIR/remote-relaunch-start" ] && [ ! -e "$FM_FAKE_DIR/result-race-injected" ]; then
  result=$(find "$FM_HOME/state" -maxdepth 2 -name '0.result' -print -quit)
  if [ -z "$result" ]; then
    result_dir=$(find "$FM_HOME/state" -maxdepth 1 -type d -name '.secondmate-restart.*' -print -quit)
    if [ -n "$result_dir" ]; then
      printf 'restarted: sm1 on remote-mac (claude)\n' > "$result_dir/0.result"
      : > "$FM_FAKE_DIR/result-race-injected"
      printf 'Z\n'
      exit 0
    fi
  fi
fi
exec /bin/ps "$@"
SH
  chmod +x "$dir/fakebin/ps"

  out=$(run_restart "$dir" sm1); rc=$?
  unset FM_FAKE_ANSWER_STATUS

  expect_code 0 "$rc" "a result published while the worker is reaped must remain authoritative"$'\n'"$out"
  assert_contains "$out" "restarted: sm1 on remote-mac (claude)" \
    "the result published during the reap window was replaced with a worker failure"
  assert_not_contains "$out" "exited before publishing" \
    "the parent failed to recheck the worker result after wait"
  pass "T14 a result published during reaping is honored"
}

# --- T15: an already-current mate still restarts, end to end -----------------
# The SSHHIP regression, driven through BOTH real commands rather than either
# one's own idea of the other. The mate's home needs no fast-forward at all, so
# the old instruction-diff classifier left it out of every action set and its
# agent kept running the launch-time wiring it started with. The update pass must
# now name it, and the restart pass must then persist its open records and only
# afterwards replace the agent.
test_already_current_mate_restarts_end_to_end() {
  local dir out restart_line ids rc head_before head_after doorbell_line exit_line
  dir=$(new_case already-current)
  add_repo_backed_mate "$dir" sm1
  arm_answer "$dir" sm1
  head_before=$(git -C "$dir/sm1-home" rev-parse HEAD)

  out=$(run_update_in_case "$dir")

  assert_contains "$out" "secondmate sm1: already current" \
    "the fixture must model a home that needs no advance"
  restart_line=$(printf '%s\n' "$out" | grep '^restart-secondmates:')
  assert_contains "$restart_line" "fm-sm1" \
    "an already-current live second mate must still be named for restart"
  assert_contains "$out" "nudge-secondmates: none" \
    "a mate named for restart must not also be steered"

  ids=${restart_line#restart-secondmates: }
  # shellcheck disable=SC2086
  out=$(run_restart "$dir" $ids); rc=$?

  expect_code 0 "$rc" "the mate named by the update pass did not restart"$'\n'"$out"
  assert_contains "$out" "restarted: sm1" "an already-current mate must actually be replaced"
  assert_contains "$out" "summary: 1 of 1 restarted, 0 nudged, 0 unreached" \
    "the pass must report the reload it performed"
  # Persist strictly before replace, read off the pane transcript.
  doorbell_line=$(grep -n '^: Firstmate instruction waiting: ' "$dir/fake/literal" | head -1 | cut -d: -f1)
  exit_line=$(grep -n '^/exit$' "$dir/fake/literal" | head -1 | cut -d: -f1)
  [ -n "$doorbell_line" ] || fail "the persist request never reached the already-current mate"
  [ -n "$exit_line" ] || fail "the already-current mate was never stopped, so it was not restarted"
  [ "$doorbell_line" -lt "$exit_line" ] \
    || fail "the agent was stopped before it was asked to persist (persist line $doorbell_line, exit line $exit_line)"
  # Nothing about the home's git state was touched to buy that restart.
  head_after=$(git -C "$dir/sm1-home" rev-parse HEAD)
  [ "$head_after" = "$head_before" ] || fail "the already-current home's checkout moved"
  [ -z "$(git -C "$dir/sm1-home" status --porcelain)" ] \
    || fail "the restart left the mate's home dirty"
  pass "T15 an already-current live mate is named by the update pass and genuinely restarted"
}

# --- T16: an already-current mate that cannot prove a restart stays honest ----
# Same already-current home, a runtime with no recovery-grade state classifier.
# Unconditional restart must not become an unconditional CLAIM of one: the update
# pass routes it to the re-read steer, and the restart pass reports a nudge with
# the agent still running.
test_already_current_unprovable_mate_stays_on_the_nudge_path() {
  local dir out rc restart_line nudge_line before
  dir=$(new_case already-current-unprovable)
  # zellij can never establish "the old agent stopped and the replacement came up".
  add_repo_backed_mate "$dir" sm1 claude zellij
  arm_answer "$dir" sm1
  before=$(cat "$dir/fake/command")

  out=$(run_update_in_case "$dir")

  assert_contains "$out" "secondmate sm1: already current" \
    "the fixture must model a home that needs no advance"
  restart_line=$(printf '%s\n' "$out" | grep '^restart-secondmates:')
  nudge_line=$(printf '%s\n' "$out" | grep '^nudge-secondmates:')
  assert_not_contains "$restart_line" "sm1" \
    "a mate whose restart cannot be proven must stay out of the restart set"
  assert_contains "$nudge_line" "fm-sm1" \
    "a live mate that cannot be restarted must keep the honest re-read steer"

  out=$(run_restart "$dir" sm1); rc=$?

  expect_code 3 "$rc" "an unprovable restart must not report success"$'\n'"$out"
  assert_contains "$out" "nudged: sm1:" "the fallback must be reported as a nudge"
  assert_not_contains "$out" "restarted: sm1" "an unprovable mate must never be reported as reloaded"
  [ "$(cat "$dir/fake/command")" = "$before" ] \
    || fail "the unprovable mate's agent was stopped anyway"
  assert_no_grep '^/exit$' "$dir/fake/literal" "nothing may be stopped on the nudge path"
  pass "T16 an already-current mate with an unprovable runtime keeps the honest nudge path"
}

# --- T17: a T3 mate has no replacement to launch, so it keeps the nudge -------
# T3 proves its agent's state, but its thread keeps the conversation across
# turns, so the control plane refuses a relaunch onto it before stopping
# anything. The update pass must route a live T3 mate to the re-read steer, and
# the restart pass must deliver the re-read message on its thread without first
# asking it to persist for a restart that can never come.
test_t3_mate_stays_on_the_nudge_path() {
  local dir out rc restart_line nudge_line sends
  dir=$(new_case t3-mate)
  add_repo_backed_mate "$dir" sm1 claude t3code
  printf 't3_thread_id=thread-sm1\nt3_project_id=proj-1\n' >> "$dir/home/state/sm1.meta"
  fm_fake_exit0 "$dir/fakebin" treehouse
  t3_fake_start "$dir/t3-server"
  t3_fake_case "$dir/t3"
  FM_T3_HOME="$dir/sm1-home" t3_fake_set '
w = { tokens: [],
  projects: [{ id: "proj-1", title: "sm1-home", workspaceRoot: process.env.FM_T3_HOME, deletedAt: null,
    defaultModelSelection: { instanceId: "claudeAgent", model: "claude-sonnet-5" } }],
  threads: { "thread-sm1": { threadId: "thread-sm1", projectId: "proj-1", status: "idle", activeRunId: null,
    archived: false, worktreePath: null, pendingRequestCount: 0, providerInstanceId: "claudeAgent",
    runtimeMode: "full-access", parentThreadId: null, items: [], runs: [] } } };'
  t3_fake_credential "$dir/home/config/t3code-token"
  arm_answer "$dir" sm1

  out=$(run_update_in_case "$dir")

  restart_line=$(printf '%s\n' "$out" | grep '^restart-secondmates:')
  nudge_line=$(printf '%s\n' "$out" | grep '^nudge-secondmates:')
  assert_not_contains "$restart_line" "sm1" \
    "a T3 mate, which cannot be given a replacement agent, must stay out of the restart set"
  assert_contains "$nudge_line" "fm-sm1" \
    "a live T3 mate must keep the re-read steer"

  out=$(run_restart "$dir" sm1); rc=$?
  sends=$(t3_fake_calls t3_thread_send)
  t3_fake_stop

  expect_code 3 "$rc" "a T3 mate must not report a reload"$'\n'"$out"
  assert_contains "$out" "nudged: sm1: its runtime cannot launch a replacement agent (backend t3code)" \
    "the T3 mate must be nudged, naming the runtime limit"
  assert_not_contains "$out" "restarted: sm1" "a T3 mate must never be reported as restarted"
  assert_contains "$out" "summary: 0 of 1 restarted, 1 nudged, 0 unreached" \
    "the pass must count the T3 mate as nudged"
  assert_no_grep 'Open-record persistence' "$dir/home/state/sm1.inbox/001.msg" \
    "a T3 mate should not be asked to persist for a restart that cannot come"
  assert_grep 're-read your AGENTS.md' "$dir/home/state/sm1.inbox/001.msg" \
    "the T3 mate should be handed the ordinary re-read message"
  [ "$(printf '%s\n' "$sends" | grep -c .)" = 1 ] \
    || fail "the T3 thread should receive exactly the one re-read doorbell, got: $sends"
  assert_contains "$sends" "Firstmate instruction waiting" \
    "the re-read doorbell must reach the T3 thread"
  [ "$(t3_fake_mutations)" = t3_thread_send ] \
    || fail "nothing but the doorbell may reach the T3 thread, got '$(t3_fake_mutations)'"
  pass "T17 a T3 mate is routed to the re-read message by both passes, never restarted"
}

# --- T18: agreeing per-seat Claude pin + cswap override restarts cleanly -----
test_agreeing_claude_pin_restarts_and_mismatched_pin_refuses() {
  local dir out rc pin
  dir=$(new_case agreeing-pin)
  add_local_mate "$dir" andrew-pm
  arm_answer "$dir" andrew-pm
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 1:10:10 2:5:5 8:0:0
  mkdir -p "$dir/home/config/secondmate-accounts/andrew-pm" "$dir/sessions/2" "$dir/sessions/8"
  printf '{}\n' > "$dir/sessions/2/.credentials.json"
  printf '{}\n' > "$dir/sessions/8/.credentials.json"
  pin="$dir/home/config/secondmate-accounts/andrew-pm/claude-account"
  printf '%s\n' "$dir/sessions/2" > "$pin"
  {
    echo "account=cswap:2"
    echo "account_override=cswap:2"
    echo "account_root=$dir/sessions/2"
  } >> "$dir/home/state/andrew-pm.meta"

  out=$(run_restart "$dir" andrew-pm); rc=$?
  expect_code 0 "$rc" "an agreeing per-seat Claude pin and cswap override must restart cleanly"$'\n'"$out"
  assert_contains "$out" "restarted: andrew-pm (claude)" "the seat should report a clean restart"
  assert_contains "$out" "summary: 1 of 1 restarted, 0 nudged, 0 unreached" \
    "the summary should count the seat as restarted"

  # A pin naming a different account from the recorded override must still refuse before stop.
  dir=$(new_case mismatched-pin)
  add_local_mate "$dir" andrew-pm
  arm_answer "$dir" andrew-pm
  fm_test_cswap_fakes "$dir/fakebin" "$dir"
  fm_test_cswap_accounts "$dir" 1 1:10:10 2:5:5 8:0:0
  mkdir -p "$dir/home/config/secondmate-accounts/andrew-pm" "$dir/sessions/2" "$dir/sessions/8"
  printf '{}\n' > "$dir/sessions/2/.credentials.json"
  printf '{}\n' > "$dir/sessions/8/.credentials.json"
  pin="$dir/home/config/secondmate-accounts/andrew-pm/claude-account"
  printf '%s\n' "$dir/sessions/2" > "$pin"
  {
    echo "account=cswap:8"
    echo "account_override=cswap:8"
    echo "account_root=$dir/sessions/8"
  } >> "$dir/home/state/andrew-pm.meta"

  out=$(run_restart "$dir" andrew-pm); rc=$?
  expect_code 3 "$rc" "a disagreeing pin must still refuse the restart"$'\n'"$out"
  assert_contains "$out" "unreached: andrew-pm:" "a disagreeing pin refusal must report unreached"
  assert_contains "$out" "pins this Claude seat; refusing explicit lane account cswap:8" \
    "the refusal must name the disagreeing pin and lane account"
  assert_no_grep '^/exit$' "$dir/fake/literal" "a disagreeing pin refusal must not stop the live agent"
  pass "T18 agreeing Claude pin + cswap override restarts cleanly while mismatches still refuse"
}

# --- T18b: real-path agreeing pin restarts when slot is active or token rotated -
test_agreeing_claude_session_pin_restarts_when_active_or_rotated() {
  local dir out rc pin sess2 sess8 other_dir relocated_dir mode launch_lit
  for mode in active-slot rotated-token active-and-rotated relocated-symlink; do
    dir=$(new_case "agreeing-pin-$mode")
    add_local_mate "$dir" andrew-pm
    arm_answer "$dir" andrew-pm
    sess2="$dir/user-home/.claude-swap-backup/sessions/2-seat2.owner_example.test"
    sess8="$dir/user-home/.claude-swap-backup/sessions/8-seat8.owner_example.test"
    mkdir -p "$dir/home/config/secondmate-accounts/andrew-pm" "$sess2" "$sess8" "$dir/user-home/.claude"
    printf '{}\n' > "$sess2/.credentials.json"
    printf '{}\n' > "$sess8/.credentials.json"
    printf '{}\n' > "$dir/user-home/.claude/.credentials.json"
    fm_test_cswap_session_fakes "$dir/fakebin" "$dir" "$sess2" "$sess8"
    : > "$dir/rot-modern"
    case "$mode" in
      active-slot)
        printf '2\n' > "$dir/rot-active"
        printf 'agree\n' > "$dir/rot-whoami-verdict"
        printf '"2"\n' > "$dir/rot-whoami-slot"
        ;;
      rotated-token)
        printf '1\n' > "$dir/rot-active"
        printf 'unverified\n' > "$dir/rot-whoami-verdict"
        ;;
      active-and-rotated)
        printf '2\n' > "$dir/rot-active"
        printf 'unverified\n' > "$dir/rot-whoami-verdict"
        ;;
      relocated-symlink)
        printf '2\n' > "$dir/rot-active"
        printf 'unverified\n' > "$dir/rot-whoami-verdict"
        relocated_dir="$dir/relocated-custom-profile"
        mv "$sess2" "$relocated_dir"
        ln -s "$relocated_dir" "$sess2"
        ;;
    esac
    pin="$dir/home/config/secondmate-accounts/andrew-pm/claude-account"
    if [ "$mode" = relocated-symlink ]; then
      printf '%s\n' "$relocated_dir" > "$pin"
    else
      printf '%s\n' "$sess2" > "$pin"
    fi
    {
      echo "account=cswap:2"
      echo "account_override=cswap:2"
      echo "account_root=$sess2"
    } >> "$dir/home/state/andrew-pm.meta"

    out=$(HOME="$dir/user-home" FM_FAKE_EXEC_LAUNCH=1 run_restart "$dir" andrew-pm); rc=$?
    expect_code 0 "$rc" "agreeing real-shaped session pin ($mode) must restart cleanly"$'\n'"$out"
    assert_contains "$out" "restarted: andrew-pm (claude)" "the seat should report a clean restart ($mode)"
    assert_contains "$out" "summary: 1 of 1 restarted, 0 nudged, 0 unreached" \
      "the summary should count the seat as restarted ($mode)"
    launch_lit=$(cat "$dir/fake/literal")
    assert_contains "$launch_lit" "CLAUDE_CONFIG_DIR='$sess2'" \
      "the replacement launch must set CLAUDE_CONFIG_DIR to the pinned session store ($mode)"
    assert_not_contains "$launch_lit" "env -u CLAUDE_CONFIG_DIR cswap run 2" \
      "a session-rooted cswap launch must not unset CLAUDE_CONFIG_DIR before cswap run ($mode)"
    assert_grep "CLAUDE_CONFIG_DIR=$sess2" "$dir/claude-worker" \
      "executing the replacement launch must run Claude under the pinned session store ($mode)"
  done

  # A failing replacement cswap execution must fail the restart (proving the stub executes launch).
  dir=$(new_case exec-fail-check)
  add_local_mate "$dir" andrew-pm
  arm_answer "$dir" andrew-pm
  sess2="$dir/user-home/.claude-swap-backup/sessions/2-seat2.owner_example.test"
  sess8="$dir/user-home/.claude-swap-backup/sessions/8-seat8.owner_example.test"
  mkdir -p "$dir/home/config/secondmate-accounts/andrew-pm" "$sess2" "$sess8" "$dir/user-home/.claude"
  printf '{}\n' > "$sess2/.credentials.json"
  fm_test_cswap_session_fakes "$dir/fakebin" "$dir" "$sess2" "$sess8"
  : > "$dir/rot-modern"
  printf '2\n' > "$dir/rot-active"
  printf '97\n' > "$dir/rot-exec-fail-rc"
  pin="$dir/home/config/secondmate-accounts/andrew-pm/claude-account"
  printf '%s\n' "$sess2" > "$pin"
  {
    echo "account=cswap:2"
    echo "account_override=cswap:2"
    echo "account_root=$sess2"
  } >> "$dir/home/state/andrew-pm.meta"
  out=$(HOME="$dir/user-home" FM_FAKE_EXEC_LAUNCH=1 run_restart "$dir" andrew-pm); rc=$?
  expect_code 3 "$rc" "a replacement cswap launch exiting 97 must fail the restart"$'\n'"$out"
  assert_contains "$out" "unreached: andrew-pm:" "a failing replacement launch must report unreached"

  # Negative controls on the same real-shaped world: a different store, a non-cswap
  # folder with matching email, ~/.claude as an explicit path, a malformed pin, and
  # a forbid rule must all refuse before stopping the live agent.
  for mode in other-slot non-cswap-dir default-path malformed forbid; do
    dir=$(new_case "disagree-pin-$mode")
    add_local_mate "$dir" andrew-pm
    arm_answer "$dir" andrew-pm
    sess2="$dir/user-home/.claude-swap-backup/sessions/2-seat2.owner_example.test"
    sess8="$dir/user-home/.claude-swap-backup/sessions/8-seat8.owner_example.test"
    other_dir="$dir/other-email-dir"
    mkdir -p "$dir/home/config/secondmate-accounts/andrew-pm" "$sess2" "$sess8" "$other_dir" "$dir/user-home/.claude"
    printf '{}\n' > "$sess2/.credentials.json"
    printf '{}\n' > "$sess8/.credentials.json"
    printf '{}\n' > "$other_dir/.credentials.json"
    printf '{}\n' > "$dir/user-home/.claude/.credentials.json"
    fm_test_cswap_session_fakes "$dir/fakebin" "$dir" "$sess2" "$sess8"
    : > "$dir/rot-modern"
    printf '2\n' > "$dir/rot-active"
    pin="$dir/home/config/secondmate-accounts/andrew-pm/claude-account"
    case "$mode" in
      other-slot) printf '%s\n' "$sess8" > "$pin" ;;
      non-cswap-dir) printf '%s\n' "$other_dir" > "$pin" ;;
      default-path) printf '%s\n' "$dir/user-home/.claude" > "$pin" ;;
      malformed) printf 'relative/bad\n' > "$pin" ;;
      forbid)
        printf '%s\n' "$sess2" > "$pin"
        printf 'forbid 2\n' > "$dir/home/config/account-rules"
        ;;
    esac
    {
      echo "account=cswap:2"
      echo "account_override=cswap:2"
      echo "account_root=$sess2"
    } >> "$dir/home/state/andrew-pm.meta"

    out=$(HOME="$dir/user-home" run_restart "$dir" andrew-pm); rc=$?
    expect_code 3 "$rc" "negative control ($mode) must refuse the restart"$'\n'"$out"
    assert_contains "$out" "unreached: andrew-pm:" "negative control ($mode) must report unreached"
    if [ "$mode" = forbid ]; then
      assert_contains "$out" "config/account-rules forbids cswap account 2" \
        "forbid rule must report forbidden account"
    else
      assert_contains "$out" "pins this Claude seat; refusing explicit lane account cswap:2" \
        "negative control ($mode) must emit the pin refusal"
    fi
    assert_absent "$dir/cswap-runs" "negative control ($mode) must refuse without preparing any cswap profile"
    assert_no_grep '^/exit$' "$dir/fake/literal" "negative control ($mode) must not stop the live agent"
  done
  pass "T18b agreeing real-shaped session pin restarts when active, rotated, or symlink-relocated while mismatches/forbid still refuse"
}

# --- T19: an Orca remote secondmate stays on the honest nudge path -----------
# Remote relaunch runs only on the host's Herdr route: an Orca remote secondmate
# has no live remote restart path (bin/fm-remote-secondmate-control.sh refuses
# backend=orca, and the parent's fm-spawn --backend orca only replaces a dead
# seat). Both the update pass and the restart pass must therefore route a live
# Orca remote mate to the re-read nudge without asking it to persist for a
# restart that cannot come, and never report it as unreached/unknown.
test_remote_orca_mate_stays_on_the_nudge_path() {
  local dir out rc restart_line nudge_line rhome fb commit
  dir=$(new_case remote-orca-nudge)
  add_repo_backed_mate "$dir" local-seed
  rm -f "$dir/home/state/local-seed.meta"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/seed/bin/fm-remote-secondmate-control.sh"
  chmod +x "$dir/seed/bin/fm-remote-secondmate-control.sh"
  git -C "$dir/seed" add bin/fm-remote-secondmate-control.sh
  git -C "$dir/seed" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm c2
  git -C "$dir/seed" push -q origin main
  git -C "$dir/fmrepo" pull -q --ff-only origin main
  commit=$(git -C "$dir/fmrepo" rev-parse HEAD)
  rhome="$dir/vcpr-remote-home"
  fb="$dir/fakebin"
  mkdir -p "$rhome/state/parent-route" "$rhome/data" "$rhome/bin"
  printf 'vcpr\n' > "$rhome/.fm-secondmate-home"
  printf '# agents\n' > "$rhome/AGENTS.md"
  cat > "$rhome/state/parent-route/vcpr.meta" <<EOF
window=fm-vcpr
endpoint_task_id=vcpr
worktree=$rhome
project=$rhome
harness=claude
kind=secondmate
mode=secondmate
yolo=off
model=default
effort=default
home=$rhome
backend=orca
orca_worktree_id=repo-1::$rhome
terminal=term-vcpr
EOF
  cat > "$dir/home/state/vcpr.meta" <<EOF
window=remote:vcpr
endpoint_task_id=vcpr
worktree=$rhome
project=$rhome
harness=claude
kind=secondmate
mode=secondmate
yolo=off
model=default
effort=default
home=$rhome
remote_host=mac-host
remote_root=$ROOT
remote_backend=orca
remote_orca_environment=mac-host
remote_target=term-vcpr
EOF
  printf -- '- vcpr - remote orca domain (host: mac-host; root: %s; home: %s; scope: vcpr; projects: p; added 2026-10-01)\n' \
    "$ROOT" "$rhome" > "$dir/home/data/secondmates.md"

  cat > "$fb/fake-ssh" <<'SH'
#!/usr/bin/env bash
set -u
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift 2 ;; --) shift; break ;; *) exit 90 ;; esac
done
shift 2  # host, fm-remote-entrypoint.sh
argv_b64=$4
decode() { printf '%s' "$1" | base64 --decode 2>/dev/null || printf '%s' "$1" | base64 -D; }
rargs=()
while IFS= read -r -d '' a; do rargs+=("$a"); done < <(decode "$argv_b64")
printf '%s\n' "${rargs[*]}" >> "$FM_FAKE_SSH_LOG"
case "${FM_FAKE_SSH_MODE:-ok}" in
  unreachable) exit 255 ;;
esac
case "${rargs[1]:-}" in
  update) printf 'current: %s\n' "$FM_FAKE_COMMIT"; exit 0 ;;
  state) printf 'alive\n'; exit 0 ;;
  send-stdin|relaunch)
    FM_HOME="$FM_FAKE_REMOTE_HOME" FM_ROOT_OVERRIDE="$FM_FAKE_ROOT" \
      "$FM_FAKE_ROOT/bin/fm-remote-secondmate-control.sh" "${rargs[@]:1}"
    exit $?
    ;;
esac
exit 0
SH
  chmod +x "$fb/fake-ssh"
  : > "$dir/ssh.log"
  export FM_TEST_SSH_BIN="$fb/fake-ssh" FM_FAKE_SSH_LOG="$dir/ssh.log" \
    FM_FAKE_COMMIT="$commit" FM_FAKE_REMOTE_HOME="$rhome" FM_FAKE_ROOT="$ROOT" \
    FM_FAKE_SSH_MODE=ok

  out=$(run_update_in_case "$dir")
  restart_line=$(printf '%s\n' "$out" | grep '^restart-secondmates:')
  nudge_line=$(printf '%s\n' "$out" | grep '^nudge-secondmates:')
  assert_not_contains "$restart_line" "vcpr" \
    "a remote Orca secondmate must stay out of the restart set: $out"
  assert_contains "$nudge_line" "fm-vcpr" \
    "a live remote Orca secondmate must be routed to the re-read steer: $out"

  : > "$dir/ssh.log"
  out=$(run_restart "$dir" vcpr); rc=$?

  expect_code 3 "$rc" "a remote Orca secondmate must report a nudge fallback, not a reload"$'\n'"$out"
  assert_contains "$out" "nudged: vcpr:" "a live remote Orca mate must be reported as nudged"
  assert_contains "$out" "backend orca" "the nudge reason must name the remote Orca limit"
  assert_not_contains "$out" "unreached: vcpr:" "a delivered Orca remote nudge must not be reported unreached"
  assert_not_contains "$out" "restart outcome is unknown" "a remote Orca mate must never fail as unknown restart outcome"
  assert_not_contains "$out" "restarted: vcpr" "a remote Orca mate must never be reported as restarted"
  assert_contains "$out" "summary: 0 of 1 restarted, 1 nudged, 0 unreached" \
    "the summary must count the remote Orca mate as nudged"
  assert_no_grep '^fm-remote-secondmate-control.sh relaunch' "$dir/ssh.log" \
    "the restart pass must not attempt a remote Herdr relaunch for an Orca mate"
  assert_present "$rhome/state/parent-route/vcpr.inbox/001.msg" \
    "the re-read nudge must land in the remote Orca mate's durable inbox"
  assert_no_grep 'Open-record persistence' "$rhome/state/parent-route/vcpr.inbox/001.msg" \
    "a remote Orca mate must not be asked to persist for a restart that cannot come"
  assert_grep 're-read your AGENTS.md' "$rhome/state/parent-route/vcpr.inbox/001.msg" \
    "the remote Orca mate must receive the ordinary re-read message"

  # If the nudge itself cannot be delivered over SSH, it stays honestly unreached.
  export FM_FAKE_SSH_MODE=unreachable
  out=$(run_restart "$dir" vcpr); rc=$?
  unset FM_TEST_SSH_BIN FM_FAKE_SSH_LOG FM_FAKE_COMMIT FM_FAKE_REMOTE_HOME FM_FAKE_ROOT FM_FAKE_SSH_MODE
  expect_code 3 "$rc" "an undeliverable remote Orca nudge must stay accounted for"$'\n'"$out"
  assert_contains "$out" "unreached: vcpr:" "an unreachable remote Orca host must report unreached"
  assert_contains "$out" "the re-read message could not be delivered either" \
    "the unreachable report must say delivery failed"
  pass "T19 a live Orca remote secondmate is routed to the honest re-read nudge by both passes"
}

# --- T20: local Orca secondmate restart replaces first, then exits & closes old tab ---
make_orca_secondmate_fixture() {  # <case-dir> <id> <smhome> <old-handle> <old-mode>
  local dir=$1 id=$2 smhome=$3 old_handle=$4 old_mode=${5:-shell-surviving}
  local d="$dir/fake" fb="$dir/fakebin"
  mkdir -p "$d/terms" "$fb" "$dir/user-home/.claude"
  printf '%s' "$smhome" > "$d/orca-home"
  printf '%s' "$id" > "$d/orca-id"
  printf '%s' "$old_mode" > "$d/orca-default-mode"
  printf '0' > "$d/orca-seq"
  : > "$d/orca-events"
  : > "$d/orca-calls"

  cat > "$d/pty_shell.py" <<'PY'
import os, pty, select, signal, shutil, sys, tempfile, time
from pathlib import Path

handle, cwd, pid_file, ready_file = sys.argv[1:5]
shell = shutil.which('bash') or '/bin/bash'
home = tempfile.mkdtemp(prefix='fm-orca-sm-pty-')
pid, fd = pty.fork()
if pid == 0:
    os.chdir(cwd)
    env = dict(os.environ, ORCA_TERMINAL_HANDLE=handle, HOME=home,
               PS1='FM_ORCA_SHELL> ')
    env.pop('BASH_ENV', None)
    env.pop('ENV', None)
    os.execve(shell, ['-bash', '--noprofile', '--norc', '-il'], env)

Path(pid_file).write_text(str(pid) + '\n')

def cleanup(_signum, _frame):
    try:
        os.kill(pid, signal.SIGHUP)
    except OSError:
        pass
    try:
        os.close(fd)
    except OSError:
        pass
    try:
        os.waitpid(pid, os.WNOHANG)
    except OSError:
        pass
    shutil.rmtree(home, ignore_errors=True)
    sys.exit(0)

signal.signal(signal.SIGTERM, cleanup)
signal.signal(signal.SIGINT, cleanup)

buf = b''
deadline = time.monotonic() + 10
while b'FM_ORCA_SHELL> ' not in buf and time.monotonic() < deadline:
    if select.select([fd], [], [], 0.05)[0]:
        try:
            buf += os.read(fd, 4096)
        except OSError:
            break
Path(ready_file).write_text('ready\n')
while True:
    try:
        if select.select([fd], [], [], 0.5)[0]:
            if not os.read(fd, 4096):
                break
    except OSError:
        break
cleanup(0, None)
PY

  cat > "$d/claude" <<'PY'
#!/usr/bin/python3
import os, pathlib, subprocess, sys, time

if os.environ.get("FM_TEST_LOCK_SH") and os.environ.get("FM_TEST_LOCK_LOG"):
    res = subprocess.run(
        ["bash", os.environ["FM_TEST_LOCK_SH"]],
        env=os.environ,
        capture_output=True,
        text=True,
    )
    pathlib.Path(os.environ["FM_TEST_LOCK_LOG"]).write_text(
        f"rc={res.returncode}\nstdout={res.stdout}\nstderr={res.stderr}\n"
    )
if os.environ.get("FM_TEST_READY_FILE"):
    pathlib.Path(os.environ["FM_TEST_READY_FILE"]).write_text(f"{os.getpid()}\n")
while True:
    time.sleep(1)
PY
  chmod +x "$d/claude"

  start_orca_term() {  # <handle> <tab> <leaf> <title> <mode>
    local h=$1 tab=$2 leaf=$3 title=$4 mode=$5
    printf 'running' > "$d/terms/$h.status"
    printf '%s' "$tab" > "$d/terms/$h.tab"
    printf '%s' "$leaf" > "$d/terms/$h.leaf"
    printf '%s' "$title" > "$d/terms/$h.title"
    printf '%s' "$mode" > "$d/terms/$h.mode"
    printf 'none' > "$d/terms/$h.agent_state"
    python3 "$d/pty_shell.py" "$h" "$smhome" "$d/terms/$h.shell_pid" "$d/terms/$h.shell_ready" >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$d/terms/$h.pty_pid"
    local i=0
    while [ ! -f "$d/terms/$h.shell_ready" ] && [ "$i" -lt 100 ]; do
      /bin/sleep 0.05
      i=$((i + 1))
    done
    [ -f "$d/terms/$h.shell_ready" ] || fail "stand-in PTY shell for $h did not start"
  }

  local old_sid="11111111-2222-4333-8444-555555555551"
  start_orca_term "$old_handle" "tab-old1" "leaf-old1" "fm-$id" "$old_mode"
  start_orca_term "term_signalscreens" "tab-screens" "leaf-screens" "signalscreens" "shell-surviving"
  (
    cd "$smhome" || exit 1
    ORCA_TERMINAL_HANDLE="$old_handle" FM_HOME="$smhome" FM_STATE_OVERRIDE="$smhome/state" \
      FM_LOCK_HOLDER="$id" FM_TEST_LOCK_SH="$ROOT/bin/fm-lock.sh" \
      FM_TEST_LOCK_LOG="$d/lock-acquire.$old_handle" \
      FM_TEST_READY_FILE="$d/terms/$old_handle.agent_ready" \
      "$d/claude" --session-id "$old_sid" >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$d/terms/$old_handle.agent_pid"
  )
  local wait_i=0
  while [ ! -f "$d/terms/$old_handle.agent_ready" ] && [ "$wait_i" -lt 100 ]; do
    /bin/sleep 0.05
    wait_i=$((wait_i + 1))
  done
  [ -f "$d/terms/$old_handle.agent_ready" ] || fail "initial stand-in claude fixture did not start"
  printf 'idle' > "$d/terms/$old_handle.agent_state"
  python3 "$ROOT/bin/fm-orca-agent-check.py" record-root \
    "$dir/home/state/$id.orca-process.json" "$old_handle" "$(cat "$d/terms/$old_handle.shell_pid")" "$smhome" \
    || fail "record initial Orca process root"

  cat > "$fb/orca-ide" <<'SH'
#!/usr/bin/env bash
set -u
D=$FM_FAKE_DIR
home=$(cat "$D/orca-home")
id=$(cat "$D/orca-id")
wt="repo-home::$home"
printf '%s\n' "$*" >> "$D/orca-calls"
ok() { printf '{"ok":true,"result":%s}\n' "$1"; }
err() { printf '{"ok":false,"error":{"code":"%s","message":"%s"}}\n' "$1" "$2"; exit 1; }

arg_val() {
  local want=$1
  shift
  while [ $# -gt 0 ]; do
    if [ "$1" = "$want" ]; then
      printf '%s' "${2:-}"
      return 0
    fi
    shift
  done
  return 1
}

term_agent_alive() {
  local h=$1 pid
  [ -f "$D/terms/$h.agent_pid" ] || return 1
  pid=$(cat "$D/terms/$h.agent_pid" 2>/dev/null) || return 1
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

case "${1:-} ${2:-}" in
  'status --json')
    ok '{"runtime":{"reachable":true,"state":"ready"}}'
    ;;
  'repo show')
    ok "{\"repo\":{\"id\":\"repo-home\",\"path\":\"$home\",\"kind\":\"folder\"}}"
    ;;
  'repo add')
    ok "{\"repo\":{\"id\":\"repo-home\",\"path\":\"$home\",\"kind\":\"folder\"}}"
    ;;
  'worktree show')
    ok "{\"worktree\":{\"id\":\"$wt\",\"path\":\"$home\",\"isPinned\":true}}"
    ;;
  'terminal create')
    seq=$(cat "$D/orca-seq")
    seq=$((seq + 1))
    printf '%s' "$seq" > "$D/orca-seq"
    h="term_new_${seq}"
    tab="tab-new-${seq}"
    leaf="leaf-new-${seq}"
    title=$(arg_val --title "$@" || printf 'fm-%s' "$id")
    mode=$(cat "$D/orca-default-mode")
    printf 'running' > "$D/terms/$h.status"
    printf '%s' "$tab" > "$D/terms/$h.tab"
    printf '%s' "$leaf" > "$D/terms/$h.leaf"
    printf '%s' "$title" > "$D/terms/$h.title"
    printf '%s' "$mode" > "$D/terms/$h.mode"
    printf 'none' > "$D/terms/$h.agent_state"
    python3 "$D/pty_shell.py" "$h" "$home" "$D/terms/$h.shell_pid" "$D/terms/$h.shell_ready" >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$D/terms/$h.pty_pid"
    i=0
    while [ ! -f "$D/terms/$h.shell_ready" ] && [ "$i" -lt 100 ]; do
      /bin/sleep 0.05
      i=$((i + 1))
    done
    spid=$(cat "$D/terms/$h.shell_pid")
    printf 'CREATE %s\n' "$h" >> "$D/orca-events"
    ok "{\"terminal\":{\"handle\":\"$h\",\"worktreeId\":\"$wt\",\"worktreePath\":\"$home\",\"executionHostId\":\"local\",\"tabId\":\"$tab\",\"leafId\":\"$leaf\",\"title\":\"$title\",\"processId\":$spid}}"
    ;;
  'terminal show')
    h=$(arg_val --terminal "$@" || true)
    [ -f "$D/terms/$h.status" ] || err terminal_handle_stale "stale handle $h"
    st=$(cat "$D/terms/$h.status")
    [ "$st" = running ] || err terminal_handle_stale "terminal $h closed or exited"
    tab=$(cat "$D/terms/$h.tab")
    leaf=$(cat "$D/terms/$h.leaf")
    title=$(cat "$D/terms/$h.title")
    ok "{\"terminal\":{\"handle\":\"$h\",\"worktreeId\":\"$wt\",\"worktreePath\":\"$home\",\"executionHostId\":\"local\",\"connected\":true,\"writable\":true,\"orphaned\":false,\"tabId\":\"$tab\",\"leafId\":\"$leaf\",\"title\":\"$title\"}}"
    ;;
  'terminal read')
    h=$(arg_val --terminal "$@" || true)
    [ -f "$D/terms/$h.status" ] || err terminal_handle_stale "stale handle $h"
    st=$(cat "$D/terms/$h.status")
    if [ "$st" != running ]; then
      ok '{"terminal":{"status":"exited","source":"screen","tail":[]}}'
    elif term_agent_alive "$h"; then
      if [ "${FM_FAKE_ORCA_HARNESS:-claude}" = pi ]; then
        ok '{"terminal":{"status":"running","source":"screen","tail":[" Observational memory: reflector running","──────────────────────────────────────────────────","──────────────────────────────────────────────────","GPT-6.1 Sol · thinking: high · context: 10k/500k · ~/seat","web ✓  memory ✓"]}}'
      else
        ok '{"terminal":{"status":"running","source":"screen","tail":["────────────────","❯ ","────────────────","  ? for shortcuts"]}}'
      fi
    else
      ok '{"terminal":{"status":"running","source":"screen","tail":["FM_ORCA_SHELL> "]}}'
    fi
    ;;
  'terminal list')
    python3 - "$D" "$wt" "$home" <<'PY'
import json, pathlib, sys
d, wt, home = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
terms = []
by_tab = {}
for st_file in sorted((d / 'terms').glob('*.status')):
    h = st_file.name[:-7]
    st = st_file.read_text().strip()
    if st == 'closed':
        continue
    connected = (st == 'running')
    tab = (d / 'terms' / f'{h}.tab').read_text().strip()
    leaf = (d / 'terms' / f'{h}.leaf').read_text().strip()
    title = (d / 'terms' / f'{h}.title').read_text().strip()
    terms.append({
        'handle': h, 'worktreeId': wt, 'worktreePath': home,
        'executionHostId': 'local', 'connected': connected,
        'writable': connected, 'orphaned': False,
        'tabId': tab, 'leafId': leaf, 'title': title,
    })
    by_tab.setdefault(tab, []).append({'type': 'terminal', 'handle': h, 'tabId': tab, 'leafId': leaf})
tab_nodes = []
for tab, panes in by_tab.items():
    if len(panes) == 1:
        tab_nodes.append({'tabId': tab, 'panes': panes[0]})
    else:
        tab_nodes.append({'tabId': tab, 'panes': {'type': 'split', 'children': panes}})
res = {
    'ok': True,
    'result': {
        'terminals': terms,
        'totalCount': len(terms),
        'truncated': False,
        'hostScope': {'hostIds': ['local'], 'omittedHostIds': []},
        'visualLayouts': [{
            'worktreeId': wt, 'worktreePath': home,
            'root': {'tabs': tab_nodes},
        }],
    },
}
print(json.dumps(res))
PY
    ;;
  'agent list')
    python3 - "$D" <<'PY'
import json, os, pathlib, sys
d = pathlib.Path(sys.argv[1])
agents = []
for st_file in sorted((d / 'terms').glob('*.status')):
    h = st_file.name[:-7]
    if st_file.read_text().strip() != 'running':
        continue
    pid_file = d / 'terms' / f'{h}.agent_pid'
    if not pid_file.exists():
        continue
    pid = int(pid_file.read_text().strip())
    try:
        os.kill(pid, 0)
    except OSError:
        continue
    tab = (d / 'terms' / f'{h}.tab').read_text().strip()
    leaf = (d / 'terms' / f'{h}.leaf').read_text().strip()
    state = (d / 'terms' / f'{h}.agent_state').read_text().strip()
    if state != 'none':
        agents.append({'kind': 'terminal', 'agent': 'claude', 'paneKey': f'{tab}:{leaf}', 'state': state})
print(json.dumps({'ok': True, 'result': {'agents': agents}}))
PY
    ;;
  'terminal send')
    h=$(arg_val --terminal "$@" || true)
    text=$(arg_val --text "$@" || true)
    printf 'SEND %s %s\n' "$h" "$text" >> "$D/orca-events"
    [ -f "$D/terms/$h.status" ] || err terminal_handle_stale "stale handle $h"
    case "$text" in
      ': Firstmate instruction waiting: '*)
        if term_agent_alive "$h" && [ -f "$D/answer-inbox" ]; then
          inbox=$(cat "$D/answer-inbox")
          corr=$(cat "$inbox"/*.msg 2>/dev/null | grep -oE 'corr=[0-9a-f]{16}' | tail -1)
          if [ -n "$corr" ]; then
            printf 'done [%s]: safe to restart, records persisted\n' "$corr" >> "$(cat "$D/answer-status")"
          fi
        fi
        ;;
      ". '"*"'")
        staged=${text#". '"}
        staged=${staged%"'"}
        payload=$(cat "$staged" 2>/dev/null || true)
        unquoted=$(printf '%s' "$payload" | sed "s/'\\\\''/'/g")
        sid=$(printf '%s' "$unquoted" | grep -oE -- "--session-id '?[0-9a-f-]{36}'?" | head -1 | grep -oE '[0-9a-f-]{36}' || true)
        [ -n "$sid" ] || sid="00000000-0000-4000-8000-000000000000"
        holder=$(printf '%s' "$unquoted" | grep -oE "FM_LOCK_HOLDER='?[A-Za-z0-9._-]+'?" | head -1 | sed -E "s/^FM_LOCK_HOLDER='?//; s/'$//" || true)
        receipt=$(printf '%s' "$unquoted" | grep -oE "FM_LOCK_RECEIPT='?v1:[0-9a-f]{32}'?" | head -1 | grep -oE 'v1:[0-9a-f]{32}' || true)
        printf 'LAUNCH %s sid=%s receipt=%s\n' "$h" "$sid" "${receipt:-none}" >> "$D/orca-events"
        if [ "${FM_FAKE_ORCA_FAIL_LAUNCH:-0}" != 1 ]; then
          (
            cd "$home" || exit 1
            unset FM_LOCK_RECEIPT
            [ -z "$receipt" ] || export FM_LOCK_RECEIPT="$receipt"
            ORCA_TERMINAL_HANDLE="$h" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
              FM_LOCK_HOLDER="${holder:-$id}" FM_TEST_LOCK_SH="$FM_TEST_ROOT/bin/fm-lock.sh" \
              FM_TEST_LOCK_LOG="$D/lock-acquire.$h" \
              FM_TEST_READY_FILE="$D/terms/$h.agent_ready" \
              "$D/claude" --session-id "$sid" >/dev/null 2>&1 &
            printf '%s\n' "$!" > "$D/terms/$h.agent_pid"
          )
          i=0
          while [ ! -f "$D/terms/$h.agent_ready" ] && [ "$i" -lt 100 ]; do
            /bin/sleep 0.05
            i=$((i + 1))
          done
          printf 'idle' > "$D/terms/$h.agent_state"
        fi
        ;;
      /exit|/quit)
        printf 'EXIT %s %s\n' "$h" "$text" >> "$D/orca-events"
        if [ "${FM_FAKE_ORCA_IGNORE_EXIT:-0}" != 1 ]; then
          if [ -f "$D/terms/$h.agent_pid" ]; then
            apid=$(cat "$D/terms/$h.agent_pid")
            kill "$apid" 2>/dev/null || true
            for _ in 1 2 3 4 5 6 7 8 9 10; do
              kill -0 "$apid" 2>/dev/null || break
              /bin/sleep 0.05
            done
          fi
          printf 'none' > "$D/terms/$h.agent_state"
          if [ "$(cat "$D/terms/$h.mode")" = shell-exiting ]; then
            if [ -f "$D/terms/$h.pty_pid" ]; then
              kill "$(cat "$D/terms/$h.pty_pid")" 2>/dev/null || true
            fi
            printf 'exited' > "$D/terms/$h.status"
          fi
        fi
        ;;
    esac
    ok '{}'
    ;;
  'terminal close')
    h=$(arg_val --terminal "$@" || true)
    has_tab=0
    for a in "$@"; do [ "$a" != --tab ] || has_tab=1; done
    printf 'CLOSE %s tab=%s\n' "$h" "$has_tab" >> "$D/orca-events"
    [ -f "$D/terms/$h.status" ] || err terminal_handle_stale "stale handle $h"
    if [ "$(cat "$D/terms/$h.status")" = closed ]; then
      err terminal_handle_stale "already closed $h"
    fi
    if [ -f "$D/terms/$h.agent_pid" ]; then
      kill "$(cat "$D/terms/$h.agent_pid")" 2>/dev/null || true
    fi
    if [ -f "$D/terms/$h.pty_pid" ]; then
      kill "$(cat "$D/terms/$h.pty_pid")" 2>/dev/null || true
    fi
    printf 'closed' > "$D/terms/$h.status"
    ok "{\"close\":{\"handle\":\"$h\",\"closeMode\":\"$([ "$has_tab" = 1 ] && printf tab || printf pane)\"}}"
    ;;
  'terminal wait')
    ok '{"wait":{"status":"exited"}}'
    ;;
  *)
    err unsupported "unsupported orca command: $*"
    ;;
esac
SH
  chmod +x "$fb/orca-ide"
  ln -sf orca-ide "$fb/orca"
}

cleanup_orca_secondmate_fixture() {  # <case-dir>
  local f pid
  for f in "$1"/fake/terms/*.agent_pid "$1"/fake/terms/*.pty_pid; do
    [ -f "$f" ] || continue
    pid=$(cat "$f" 2>/dev/null || true)
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  done
}

test_local_orca_secondmate_restart_replaces_then_exits_and_closes_old_tab() {
  local mode dir smhome out rc old_h new_h1 new_h2 create_line launch_line exit_line close_line
  for mode in shell-surviving shell-exiting; do
    dir=$(new_case "orca-sm-$mode")
    add_local_mate "$dir" signal-pm claude orca
    smhome="$dir/signal-pm-home"
    old_h="term_old_${mode//-/_}"
    {
      echo "window=fm-signal-pm"
      echo "endpoint_task_id=signal-pm"
      echo "worktree=$smhome"
      echo "project=$smhome"
      echo "harness=claude"
      echo "kind=secondmate"
      echo "mode=secondmate"
      echo "yolo=off"
      echo "model=default"
      echo "effort=default"
      echo "home=$smhome"
      echo "backend=orca"
      echo "orca_worktree_id=repo-home::$smhome"
      echo "terminal=$old_h"
      echo "agent_session_id=11111111-2222-4333-8444-555555555551"
    } > "$dir/home/state/signal-pm.meta"
    make_orca_secondmate_fixture "$dir" signal-pm "$smhome" "$old_h" "$mode"
    arm_answer "$dir" signal-pm

    out=$(HOME="$dir/user-home" CLAUDE_CONFIG_DIR="$dir/user-home/.claude" \
      FM_TEST_ROOT="$ROOT" FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S=5 \
      FM_CONTROL_POLL=0.05 FM_CONTROL_EXIT_WAIT=5 FM_CONTROL_LAUNCH_WAIT=5 \
      run_restart "$dir" signal-pm); rc=$?

    if [ "$rc" -ne 0 ]; then
      cleanup_orca_secondmate_fixture "$dir"
      expect_code 0 "$rc" "local Orca secondmate restart ($mode) must succeed"$'\n'"$out"$'\n'"events:"$'\n'"$(cat "$dir/fake/orca-events")"
    fi
    assert_contains "$out" "restarted: signal-pm (claude)" "($mode) restart must report signal-pm restarted"$'\n'"$out"
    new_h1=$(sed -n 's/^terminal=//p' "$dir/home/state/signal-pm.meta" | tail -1)
    [ -n "$new_h1" ] && [ "$new_h1" != "$old_h" ] || {
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) meta must rebind to a new replacement terminal, got '$new_h1'"
    }
    # Order guarantee: replacement create + launch strictly precede old /exit and old close --tab.
    create_line=$(grep -n "^CREATE $new_h1\$" "$dir/fake/orca-events" | head -1 | cut -d: -f1)
    launch_line=$(grep -n "^LAUNCH $new_h1 " "$dir/fake/orca-events" | head -1 | cut -d: -f1)
    exit_line=$(grep -n "^EXIT $old_h /exit\$" "$dir/fake/orca-events" | head -1 | cut -d: -f1)
    close_line=$(grep -n "^CLOSE $old_h tab=1\$" "$dir/fake/orca-events" | head -1 | cut -d: -f1)
    if [ -z "$create_line" ] || [ -z "$launch_line" ] || [ -z "$exit_line" ] || [ -z "$close_line" ]; then
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) missing lifecycle steps (create=$create_line launch=$launch_line exit=$exit_line close=$close_line)"$'\n'"$(cat "$dir/fake/orca-events")"
    fi
    if [ "$launch_line" -ge "$exit_line" ] || [ "$exit_line" -ge "$close_line" ]; then
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) wrong order: replacement must launch before old exits and closes (create=$create_line launch=$launch_line exit=$exit_line close=$close_line)"
    fi
    # Replacement must have acquired the home's real fm-lock.sh while the old agent was still alive!
    grep -qx 'rc=0' "$dir/fake/lock-acquire.$new_h1" || {
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) replacement must acquire fm-lock.sh cleanly during overlap: $(cat "$dir/fake/lock-acquire.$new_h1" 2>/dev/null)"
    }
    # Companion tab 'signalscreens' must never receive input or close, and must stay running.
    if grep -E "^(SEND|EXIT|CLOSE) term_signalscreens\\b" "$dir/fake/orca-events"; then
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) companion tab signalscreens must never receive input or close"
    fi
    [ "$(cat "$dir/fake/terms/term_signalscreens.status")" = running ] || {
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) companion tab signalscreens must stay open"
    }
    [ "$(cat "$dir/fake/terms/$old_h.status")" = closed ] || {
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) old terminal $old_h must be closed"
    }
    if kill -0 "$(cat "$dir/fake/terms/$old_h.agent_pid")" 2>/dev/null; then
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) old Claude process must not remain alive"
    fi
    # No spurious retained-terminal alert should have been filed for signalscreens.
    if grep -rqs "term_signalscreens" "$dir/home/state/inbox" 2>/dev/null; then
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) restart must not file a retained-terminal alert for signalscreens"
    fi

    # Consecutive second restart: proves lock receipt handoff works repeatedly with no leaked terminals.
    out=$(HOME="$dir/user-home" CLAUDE_CONFIG_DIR="$dir/user-home/.claude" \
      FM_TEST_ROOT="$ROOT" FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S=5 \
      FM_CONTROL_POLL=0.05 FM_CONTROL_EXIT_WAIT=5 FM_CONTROL_LAUNCH_WAIT=5 \
      run_restart "$dir" signal-pm); rc=$?
    if [ "$rc" -ne 0 ]; then
      cleanup_orca_secondmate_fixture "$dir"
      expect_code 0 "$rc" "second consecutive Orca secondmate restart ($mode) must succeed"$'\n'"$out"
    fi
    new_h2=$(sed -n 's/^terminal=//p' "$dir/home/state/signal-pm.meta" | tail -1)
    [ -n "$new_h2" ] && [ "$new_h2" != "$new_h1" ] || {
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) second restart must rebind to a fresh terminal, got '$new_h2'"
    }
    grep -qx 'rc=0' "$dir/fake/lock-acquire.$new_h2" || {
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) second replacement must acquire fm-lock.sh via handoff-receipt: $(cat "$dir/fake/lock-acquire.$new_h2" 2>/dev/null)"
    }
    [ "$(cat "$dir/fake/terms/$new_h1.status")" = closed ] || {
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) first replacement $new_h1 must be closed after second restart"
    }
    [ "$(cat "$dir/fake/terms/term_signalscreens.status")" = running ] || {
      cleanup_orca_secondmate_fixture "$dir"
      fail "($mode) signalscreens must still be running after second restart"
    }
    cleanup_orca_secondmate_fixture "$dir"
  done
  pass "T20 local Orca secondmate restart replaces before exiting and closes only the old tab across consecutive restarts"
}

# --- T21: failed replacement rolls back and leaves old Orca seat alive --------
test_local_orca_secondmate_restart_rolls_back_on_failed_replacement() {
  local dir smhome out rc old_h="term_old_fail" old_sid="11111111-2222-4333-8444-555555555551"
  dir=$(new_case orca-sm-rollback)
  add_local_mate "$dir" signal-pm claude orca
  smhome="$dir/signal-pm-home"
  {
    echo "window=fm-signal-pm"
    echo "endpoint_task_id=signal-pm"
    echo "worktree=$smhome"
    echo "project=$smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$smhome"
    echo "backend=orca"
    echo "orca_worktree_id=repo-home::$smhome"
    echo "terminal=$old_h"
    echo "agent_session_id=$old_sid"
  } > "$dir/home/state/signal-pm.meta"
  make_orca_secondmate_fixture "$dir" signal-pm "$smhome" "$old_h" shell-surviving
  arm_answer "$dir" signal-pm
  # Capture pre-restart lock state (legacy holder, no receipt).
  [ "$(cat "$smhome/state/.lock")" = "holder:signal-pm" ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "initial fixture must hold legacy lock"
  }
  [ ! -e "$smhome/state/.lock-receipt" ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "initial fixture should start without .lock-receipt"
  }

  out=$(HOME="$dir/user-home" CLAUDE_CONFIG_DIR="$dir/user-home/.claude" \
    FM_TEST_ROOT="$ROOT" FM_FAKE_ORCA_FAIL_LAUNCH=1 FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S=5 \
    FM_CONTROL_POLL=0.05 FM_CONTROL_EXIT_WAIT=1 FM_CONTROL_LAUNCH_WAIT=0.3 \
    run_restart "$dir" signal-pm); rc=$?

  if [ "$rc" -eq 0 ]; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "failed replacement must not exit 0: $out"
  fi
  assert_not_contains "$out" "restarted: signal-pm" "failed replacement must not claim restarted"
  if grep -E "^(EXIT|CLOSE) $old_h\\b" "$dir/fake/orca-events"; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "failed replacement must never exit or close the old seat: $(cat "$dir/fake/orca-events")"
  fi
  if ! kill -0 "$(cat "$dir/fake/terms/$old_h.agent_pid")" 2>/dev/null; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "old seat agent must stay alive after failed replacement"
  fi
  assert_grep "terminal=$old_h" "$dir/home/state/signal-pm.meta" "meta must restore prior terminal on rollback"
  assert_grep "agent_session_id=$old_sid" "$dir/home/state/signal-pm.meta" "meta must restore prior session id on rollback"
  [ "$(cat "$smhome/state/.lock")" = "holder:signal-pm" ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "rollback must restore holder lock"
  }
  [ ! -e "$smhome/state/.lock-receipt" ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "rollback must remove uncommitted handoff receipt"
  }
  [ "$(cat "$dir/fake/terms/term_new_1.status")" = closed ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "rollback should close the unconfirmed empty replacement terminal"
  }
  [ "$(cat "$dir/fake/terms/term_signalscreens.status")" = running ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "signalscreens must stay open after rollback"
  }
  cleanup_orca_secondmate_fixture "$dir"

  # Also prove a partial rollback failure (unreadable manifest.tsv, truncated
  # manifest row, unreadable snapshot files, and corrupted META_PRIOR digest)
  # is never concealed and retains its snapshot.
  local dir2 smhome2 out2 rc2 break_mode
  for break_mode in manifest manifest-truncated file meta-corrupt; do
    dir2=$(new_case "orca-sm-rollback-partial-$break_mode")
    add_local_mate "$dir2" signal-pm claude orca
    smhome2="$dir2/signal-pm-home"
    {
      echo "window=fm-signal-pm"
      echo "endpoint_task_id=signal-pm"
      echo "worktree=$smhome2"
      echo "project=$smhome2"
      echo "harness=claude"
      echo "kind=secondmate"
      echo "mode=secondmate"
      echo "yolo=off"
      echo "model=default"
      echo "effort=default"
      echo "home=$smhome2"
      echo "backend=orca"
      echo "orca_worktree_id=repo-home::$smhome2"
      echo "terminal=$old_h"
      echo "agent_session_id=$old_sid"
    } > "$dir2/home/state/signal-pm.meta"
    make_orca_secondmate_fixture "$dir2" signal-pm "$smhome2" "$old_h" shell-surviving
    mv "$dir2/fakebin/orca-ide" "$dir2/fakebin/orca-ide-real"
    # Break snapshot readability/integrity right when replacement fails launch so rollback restore fails.
    cat > "$dir2/fakebin/orca-ide" <<'SH'
#!/usr/bin/env bash
if [ "${1:-} ${2:-}" = 'terminal send' ]; then
  case "$*" in
    *launch.*.sh*)
      case "${FM_PARTIAL_BREAK_MODE:-file}" in
        manifest)
          chmod 000 "$FM_PARTIAL_SNAP_DIR/manifest.tsv" 2>/dev/null || true
          ;;
        manifest-truncated)
          printf '1\t1\n' > "$FM_PARTIAL_SNAP_DIR/manifest.tsv" 2>/dev/null || true
          ;;
        meta-corrupt)
          printf 'garbage\n' > "$FM_PARTIAL_META_PRIOR" 2>/dev/null || true
          ;;
        *)
          chmod 000 "$FM_PARTIAL_SNAP_DIR"/file.* 2>/dev/null || true
          ;;
      esac
      ;;
  esac
fi
exec "$FM_PARTIAL_ORIG_ORCA" "$@"
SH
    chmod +x "$dir2/fakebin/orca-ide"
    ln -sf orca-ide "$dir2/fakebin/orca"
    out2=$(env PATH="$dir2/fakebin:$PATH" HOME="$dir2/user-home" CLAUDE_CONFIG_DIR="$dir2/user-home/.claude" \
      FM_HOME="$dir2/home" FM_FAKE_DIR="$dir2/fake" \
      FM_TEST_ROOT="$ROOT" FM_SPAWN_NO_GUARD=1 FM_FAKE_ORCA_FAIL_LAUNCH=1 \
      FM_PARTIAL_BREAK_MODE="$break_mode" \
      FM_PARTIAL_ORIG_ORCA="$dir2/fakebin/orca-ide-real" \
      FM_PARTIAL_SNAP_DIR="$dir2/home/state/signal-pm.control-relaunch.orca-replace-prior" \
      FM_PARTIAL_META_PRIOR="$dir2/home/state/signal-pm.control-relaunch.meta-prior" \
      FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S=5 FM_CONTROL_POLL=0.05 FM_CONTROL_EXIT_WAIT=1 FM_CONTROL_LAUNCH_WAIT=0.3 \
      bash "$ROOT/bin/fm-control.sh" signal-pm relaunch 2>&1); rc2=$?
    chmod -R u+rwX "$dir2/home/state/signal-pm.control-relaunch.orca-replace-prior" 2>/dev/null || true
    if [ "$rc2" -eq 0 ]; then
      cleanup_orca_secondmate_fixture "$dir2"
      fail "partial rollback failure ($break_mode) must fail loudly: $out2"
    fi
    assert_grep 'rollback=partial-restore-failed' "$dir2/home/state/signal-pm.control-relaunch" \
      "partial rollback failure ($break_mode) must be recorded in the relaunch journal"
    [ -d "$dir2/home/state/signal-pm.control-relaunch.orca-replace-prior" ] || {
      cleanup_orca_secondmate_fixture "$dir2"
      fail "partial rollback failure ($break_mode) must retain its recovery snapshot directory"
    }
    if [ "$break_mode" = meta-corrupt ]; then
      if grep -qx 'garbage' "$dir2/home/state/signal-pm.meta" 2>/dev/null; then
        cleanup_orca_secondmate_fixture "$dir2"
        fail "corrupted META_PRIOR must never be published over state/signal-pm.meta"
      fi
    fi
    cleanup_orca_secondmate_fixture "$dir2"
  done
  pass "T21 failed replacement rolls back cleanly, keeps the live old Orca seat untouched, and surfaces partial rollback failures"
}

# --- T22: split-tab pane-only close safety & post-replacement retire failure ---
test_local_orca_secondmate_restart_split_tab_and_retire_failure_safety() {
  local dir smhome out rc old_h new_h
  # Part A: old seat shares tabId with companion signalscreens -> pane-only close (tab=0).
  dir=$(new_case orca-sm-split)
  add_local_mate "$dir" signal-pm claude orca
  smhome="$dir/signal-pm-home"
  old_h="term_old_split"
  {
    echo "window=fm-signal-pm"
    echo "endpoint_task_id=signal-pm"
    echo "worktree=$smhome"
    echo "project=$smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$smhome"
    echo "backend=orca"
    echo "orca_worktree_id=repo-home::$smhome"
    echo "terminal=$old_h"
    echo "agent_session_id=11111111-2222-4333-8444-555555555551"
  } > "$dir/home/state/signal-pm.meta"
  make_orca_secondmate_fixture "$dir" signal-pm "$smhome" "$old_h" shell-surviving
  # Put old seat and signalscreens in the same split tabId.
  printf 'tab-shared' > "$dir/fake/terms/$old_h.tab"
  printf 'tab-shared' > "$dir/fake/terms/term_signalscreens.tab"
  arm_answer "$dir" signal-pm

  out=$(HOME="$dir/user-home" CLAUDE_CONFIG_DIR="$dir/user-home/.claude" \
    FM_TEST_ROOT="$ROOT" FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S=5 \
    FM_CONTROL_POLL=0.05 FM_CONTROL_EXIT_WAIT=5 FM_CONTROL_LAUNCH_WAIT=5 \
    run_restart "$dir" signal-pm); rc=$?
  if [ "$rc" -ne 0 ]; then
    cleanup_orca_secondmate_fixture "$dir"
    expect_code 0 "$rc" "split-tab Orca restart must succeed with pane-only close: $out"
  fi
  if ! grep -qx "CLOSE $old_h tab=0" "$dir/fake/orca-events"; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "split-tab close must omit --tab (tab=0): $(cat "$dir/fake/orca-events")"
  fi
  if grep -qx "CLOSE $old_h tab=1" "$dir/fake/orca-events"; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "split-tab close must never pass --tab"
  fi
  [ "$(cat "$dir/fake/terms/term_signalscreens.status")" = running ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "sibling pane in split tab must stay open"
  }
  cleanup_orca_secondmate_fixture "$dir"

  # Part B: old seat refuses /exit after replacement is live -> fail loudly, keep meta on new, never close old.
  dir=$(new_case orca-sm-retire-fail)
  add_local_mate "$dir" signal-pm claude orca
  smhome="$dir/signal-pm-home"
  old_h="term_old_stuck"
  {
    echo "window=fm-signal-pm"
    echo "endpoint_task_id=signal-pm"
    echo "worktree=$smhome"
    echo "project=$smhome"
    echo "harness=claude"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$smhome"
    echo "backend=orca"
    echo "orca_worktree_id=repo-home::$smhome"
    echo "terminal=$old_h"
    echo "agent_session_id=11111111-2222-4333-8444-555555555551"
  } > "$dir/home/state/signal-pm.meta"
  make_orca_secondmate_fixture "$dir" signal-pm "$smhome" "$old_h" shell-surviving

  out=$(env PATH="$dir/fakebin:$PATH" HOME="$dir/user-home" CLAUDE_CONFIG_DIR="$dir/user-home/.claude" \
    FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    FM_TEST_ROOT="$ROOT" FM_SPAWN_NO_GUARD=1 FM_FAKE_ORCA_IGNORE_EXIT=1 \
    FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S=5 FM_CONTROL_POLL=0.05 FM_CONTROL_EXIT_WAIT=0.2 FM_CONTROL_LAUNCH_WAIT=5 \
    bash "$ROOT/bin/fm-control.sh" signal-pm relaunch 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "failed old-seat retirement must fail loudly: $out"
  fi
  new_h=$(sed -n 's/^terminal=//p' "$dir/home/state/signal-pm.meta" | tail -1)
  [ "$new_h" = term_new_1 ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "meta must stay on live replacement term_new_1 after retire failure, got '$new_h'"
  }
  assert_contains "$out" "term_new_1" "retire failure must name live replacement"
  assert_contains "$out" "$old_h" "retire failure must name unretired old terminal"
  if grep -q "^CLOSE $old_h " "$dir/fake/orca-events"; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "unexited old terminal must never be closed"
  fi
  [ "$(cat "$dir/fake/terms/term_signalscreens.status")" = running ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "signalscreens must stay open on retire failure"
  }
  cleanup_orca_secondmate_fixture "$dir"
  pass "T22 split-tab close protects sibling panes and retire failure keeps live replacement record without closing unexited old terminal"
}

# --- T23: non-Claude harness (pi) works & direct fm-spawn --relaunch refuses ---
test_local_orca_secondmate_non_claude_and_direct_spawn_refusal() {
  local dir smhome out rc old_h="term_old_pi" create_line exit_line close_line
  dir=$(new_case orca-sm-pi)
  printf 'pi\n' > "$dir/home/config/secondmate-harness"
  add_local_mate "$dir" pi-mate pi orca
  smhome="$dir/pi-mate-home"
  {
    echo "window=fm-pi-mate"
    echo "endpoint_task_id=pi-mate"
    echo "worktree=$smhome"
    echo "project=$smhome"
    echo "harness=pi"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
    echo "home=$smhome"
    echo "backend=orca"
    echo "orca_worktree_id=repo-home::$smhome"
    echo "terminal=$old_h"
  } > "$dir/home/state/pi-mate.meta"
  make_orca_secondmate_fixture "$dir" pi-mate "$smhome" "$old_h" shell-surviving
  # Stand-in pi binary so fm-spawn's pi binary check succeeds.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"

  # Direct fm-spawn --relaunch without fm-control must STILL refuse a live seat,
  # even if FM_CONTROL_ORCA_REPLACE_LIVE=1 is set in the environment.
  out=$(env PATH="$dir/fakebin:$PATH" HOME="$dir/user-home" CLAUDE_CONFIG_DIR="$dir/user-home/.claude" \
    FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    FM_TEST_ROOT="$ROOT" FM_SPAWN_NO_GUARD=1 FM_CONTROL_ORCA_REPLACE_LIVE=1 \
    FM_FAKE_ORCA_HARNESS=pi \
    bash "$ROOT/bin/fm-spawn.sh" pi-mate --relaunch 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "direct fm-spawn --relaunch must refuse a live Orca secondmate: $out"
  fi
  assert_contains "$out" "endpoint reads 'alive'" "direct fm-spawn refusal must cite live endpoint"
  if grep -q '^CREATE ' "$dir/fake/orca-events"; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "refused direct fm-spawn must not create any terminal"
  fi

  # Now run through fm-control.sh relaunch for non-Claude (pi) harness.
  out=$(env PATH="$dir/fakebin:$PATH" HOME="$dir/user-home" CLAUDE_CONFIG_DIR="$dir/user-home/.claude" \
    FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    FM_TEST_ROOT="$ROOT" FM_SPAWN_NO_GUARD=1 FM_FAKE_ORCA_HARNESS=pi \
    FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S=5 FM_CONTROL_POLL=0.05 FM_CONTROL_EXIT_WAIT=5 FM_CONTROL_LAUNCH_WAIT=5 \
    bash "$ROOT/bin/fm-control.sh" pi-mate relaunch 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then
    cleanup_orca_secondmate_fixture "$dir"
    expect_code 0 "$rc" "pi Orca secondmate relaunch must succeed: $out"
  fi
  create_line=$(grep -n '^CREATE term_new_1$' "$dir/fake/orca-events" | head -1 | cut -d: -f1)
  exit_line=$(grep -n "^EXIT $old_h /quit\$" "$dir/fake/orca-events" | head -1 | cut -d: -f1)
  close_line=$(grep -n "^CLOSE $old_h tab=1\$" "$dir/fake/orca-events" | head -1 | cut -d: -f1)
  if [ -z "$create_line" ] || [ -z "$exit_line" ] || [ -z "$close_line" ] || [ "$create_line" -ge "$exit_line" ] || [ "$exit_line" -ge "$close_line" ]; then
    cleanup_orca_secondmate_fixture "$dir"
    fail "pi relaunch wrong lifecycle order (create=$create_line exit=$exit_line close=$close_line): $(cat "$dir/fake/orca-events")"
  fi
  [ "$(cat "$dir/fake/terms/term_signalscreens.status")" = running ] || {
    cleanup_orca_secondmate_fixture "$dir"
    fail "signalscreens must stay open during pi relaunch"
  }
  cleanup_orca_secondmate_fixture "$dir"
  pass "T23 non-Claude (pi) Orca secondmate relaunch succeeds in order and direct fm-spawn --relaunch still refuses live seats"
}

if [ -n "${FM_TEST_ONLY:-}" ]; then
  "$FM_TEST_ONLY"
  exit 0
fi

test_persist_gates_and_asks_only_for_open_records
test_persist_precedes_restart
test_arrived_answer_precedes_deadline_check
test_answer_between_resolution_and_timeout_wins
test_unprovable_runtime_falls_back
test_unknown_mate_is_accounted_for
test_refused_restart_falls_back_without_claiming_a_reload
test_refusal_reason_skips_guard_warnings
test_local_restart_uses_the_home_pin_and_reports_what_ran
test_native_ultra_restart_keeps_local_and_remote_profiles
test_remote_mate_restarts_over_the_transport_hop
test_remote_restart_lands_on_the_per_mate_pin
test_remote_restart_uses_the_default_for_an_unpinned_mate
test_remote_restart_with_a_legacy_pin_file_uses_the_first_line
test_remote_restart_refuses_an_unreadable_per_mate_pin
test_unreachable_host_is_reported_unknown
test_concurrent_reply_cannot_release_persist_gate
test_persist_waits_are_polled_together
test_post_stop_failure_is_reported_unreached
test_relaunches_do_not_block_persist_polling
test_unpublished_worker_result_is_accounted_for
test_result_published_while_reaping_is_honored
test_already_current_mate_restarts_end_to_end
test_already_current_unprovable_mate_stays_on_the_nudge_path
test_t3_mate_stays_on_the_nudge_path
test_agreeing_claude_pin_restarts_and_mismatched_pin_refuses
test_agreeing_claude_session_pin_restarts_when_active_or_rotated
test_remote_orca_mate_stays_on_the_nudge_path
test_local_orca_secondmate_restart_replaces_then_exits_and_closes_old_tab
test_local_orca_secondmate_restart_rolls_back_on_failed_replacement
test_local_orca_secondmate_restart_split_tab_and_retire_failure_safety
test_local_orca_secondmate_non_claude_and_direct_spawn_refusal

echo "# all fm-secondmate-restart tests passed"
