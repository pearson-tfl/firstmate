#!/usr/bin/env bash
# tests/fm-backend-orca.test.sh - fake-Orca-CLI unit tests for the Orca
# terminal adapter primitives in bin/backends/orca.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Exercise the whole suite with hostile caller paths, outside the cases' temp
# root. Check even after a case fails so an escaped note cannot hide behind it.
if [ "${1:-}" != --run-cases ]; then
  SENTINEL_ROOT=$(fm_test_tmproot fm-backend-orca-sentinel) || exit 1
  sentinel="$SENTINEL_ROOT/caller"
  mkdir -p "$sentinel/home" "$sentinel/state" "$sentinel/data" \
    "$sentinel/config" "$sentinel/projects" "$sentinel/root" || exit 1
  FM_HOME="$sentinel/home" FM_ROOT="$sentinel/root" FM_ROOT_OVERRIDE="$sentinel/root" \
    STATE="$sentinel/state" FM_STATE_OVERRIDE="$sentinel/state" \
    FM_DATA_OVERRIDE="$sentinel/data" FM_CONFIG_OVERRIDE="$sentinel/config" \
    FM_PROJECTS_OVERRIDE="$sentinel/projects" FM_WAKE_QUEUE="$sentinel/state/queue" \
    FM_WAKE_QUEUE_LOCK="$sentinel/state/queue.lock" \
    bash "$ROOT/tests/fm-backend-orca.test.sh" --run-cases
  suite_status=$?
  escaped=$(find "$sentinel" -type f -print) || fail 'cannot inspect caller sentinel'
  [ -z "$escaped" ] || fail "Orca suite wrote outside its temporary home: $escaped"
  [ "$suite_status" -eq 0 ] || exit "$suite_status"
  pass 'Orca suite leaves inherited home, state, and wake paths untouched'
  exit 0
fi

TMP_ROOT=$(fm_test_tmproot fm-backend-orca-tests) || exit 1
# Retained-terminal alerts route through FM_HOME, not a case's state override.
# Give every case a throwaway operational home and discard caller path routing;
# cases may still select their own homes and overrides inside TMP_ROOT.
export FM_HOME="$TMP_ROOT/fm-home"
unset FM_ROOT FM_ROOT_OVERRIDE STATE FM_STATE_OVERRIDE FM_DATA_OVERRIDE
unset FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE FM_WAKE_QUEUE FM_WAKE_QUEUE_LOCK
mkdir -p "$FM_HOME/state" "$FM_HOME/data" "$FM_HOME/config" "$FM_HOME/projects" || exit 1
# A claude spawn writes workspace trust into the launching user's own store,
# and the script resolves it as ${CLAUDE_CONFIG_DIR:-${HOME:-}}, so the value
# is pinned EMPTY beside the throwaway HOME: an inherited one would beat that
# HOME and reach the developer's real store, while empty falls through to it
# and adds no launch prefix, since fm-spawn only prefixes a non-empty value.
SPAWN_HOME="$TMP_ROOT/user-home"
mkdir -p "$SPAWN_HOME"

write_spawn_brief() {  # <data-dir> <id>
  local data=$1 id=$2
  cat > "$data/$id/brief.md" <<'EOF'
# Task
## Captain's intent
Exercise Orca dispatch.

## Firstmate spec
Verify the Orca lifecycle behavior under test.
EOF
}

make_orca_fakebin() {  # <dir> -> echoes fakebin dir
  local fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/orca" <<'SH'
#!/usr/bin/env bash
set -u
LOG="${FM_ORCA_LOG:?}"
RESP="${FM_ORCA_RESPONSES:?}"
COUNT_FILE="$RESP/.count"
next=$(( $(cat "$COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
{
  printf 'orca'
  for a in "$@"; do printf '\x1f%s' "$a"; done
  printf '\n'
} >> "$LOG"
if [ "${1:-}" = status ] && [ "${FM_ORCA_STATUS_RESPONSE:-ready}" != sequence ]; then
  printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n'
  exit 0
fi
n=$next
echo "$n" > "$COUNT_FILE"
if [ -f "$RESP/$n.exit" ]; then
  exit "$(cat "$RESP/$n.exit")"
fi
[ -f "$RESP/$n.out" ] && cat "$RESP/$n.out"
exit 0
SH
  chmod +x "$fb/orca"
  ln -sf orca "$fb/orca-ide"
  printf '%s\n' "$fb"
}

orca_case() {  # <name> -> sets CASE_DIR LOG RESP FB
  CASE_DIR="$TMP_ROOT/$1"
  mkdir -p "$CASE_DIR/responses"
  LOG="$CASE_DIR/log"
  RESP="$CASE_DIR/responses"
  : > "$LOG"
  FB=$(make_orca_fakebin "$CASE_DIR")
}

neutral_fm_root() {  # <dir> -> echoes a minimal root with a quiet guard
  local root="$1/root"
  mkdir -p "$root/bin"
  cat > "$root/bin/fm-guard.sh" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$root/bin/fm-guard.sh"
  printf '%s\n' "$root"
}

add_tmux_fake() {
  local fb=$1
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
LOG="${FM_ORCA_LOG:?}"
{
  printf 'tmux'
  for a in "$@"; do printf '\x1f%s' "$a"; done
  printf '\n'
} >> "$LOG"
exit 0
SH
  chmod +x "$fb/tmux"
}

# Orca restored a seat's tab under a new handle after the recorded terminal
# went away. Synthetic Orca and process table; the backend proof is public.
test_vacant_restore_reuses_only_a_sole_agentless_seat_pane() {
  local mode out rc row
  orca_case vacant-restore
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
case "$1 $2" in
  'terminal list') cat "$VACANT_LIST" ;;
  'terminal read')
    case " $* " in
      *' term-old '*) printf '{"ok":false,"error":{"code":"terminal_handle_stale"}}\n' ;;
      *) printf '{"ok":true,"result":{"terminal":{"status":"running"}}}\n' ;;
    esac ;;
  'terminal show') printf '{"ok":true,"result":{"terminal":{"worktreeId":"wt-seat","tabId":"tab","leafId":"leaf","worktreePath":"/homes/seat","executionHostId":"local"}}}\n' ;;
  'agent list') printf '{"ok":true,"result":{"agents":[]}}\n' ;;
  *) exit 1 ;;
esac
SH
  cat > "$FB/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-axo pid=,ppid=,comm=") awk -F'\t' '{ print $1, $2, $3 }' "$FM_FAKE_PS" ;;
  "-o comm= -p "*) awk -F'\t' -v p="${4}" '$1 == p { print $3; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  "-ww -o args= -p "*) awk -F'\t' -v p="${5}" '$1 == p { print $4; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  *) exec /bin/ps "$@" ;;
esac
SH
  cat > "$FB/lsof" <<'SH'
#!/usr/bin/env bash
awk -v ps=",${*: -1}," '/^p/ { on = index(ps, "," substr($0, 2) ",") } on' "$FM_FAKE_LSOF"
SH
  chmod +x "$FB/orca" "$FB/ps" "$FB/lsof"
  row() { printf '{"handle":"%s","worktreeId":"%s","worktreePath":"/homes/seat","executionHostId":"local","connected":true,"orphaned":false,"title":"fm-seat"}' "$1" "$2"; }
  for mode in sole two-candidates live-agent; do
    case "$mode" in
      two-candidates) row="$(row term-new wt-seat),$(row term-twin wt-seat)" ;;
      *) row=$(row term-new wt-seat) ;;
    esac
    printf '{"ok":true,"result":{"truncated":false,"terminals":[%s]}}\n' "$row" > "$CASE_DIR/list"
    {
      printf '50\t1\tOrca Agents\t/x/Orca Agents.app/Contents/MacOS/Orca Agents\n'
      printf '51\t50\tlogin\tlogin -fp me\n'
      printf '52\t51\tzsh\t-zsh\n'
      [ "$mode" != live-agent ] || printf '53\t52\tclaude\tclaude\n'
    } > "$CASE_DIR/ps"
    printf 'p51\nn/homes/seat\np52\nn/homes/seat\n' > "$CASE_DIR/lsof"
    [ "$mode" != live-agent ] || printf 'p53\nn/homes/seat\n' >> "$CASE_DIR/lsof"
    : > "$LOG"
    # Earlier cases leave errexit on, so a refusal is captured, not fatal.
    rc=0
    out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" VACANT_LIST="$CASE_DIR/list" \
      FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
      bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source orca; fm_backend_orca_vacant_restore wt-seat /homes/seat term-old fm-seat' "$ROOT" 2>&1) || rc=$?
    case "$mode" in
      sole)
        expect_code 0 "$rc" "one agentless restored pane with the seat's title must be reused: $out"
        assert_equals term-new "$out" 'the restored pane must be the reuse target'
        out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" VACANT_LIST="$CASE_DIR/list" \
          FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" FM_HOME='' \
          bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source orca; fm_backend_orca_restore_shell term-new wt-seat /homes/seat agy fm-seat' "$ROOT" 2>&1) || rc=$?
        expect_code 0 "$rc" "the rebound restored pane must be admitted for launch: $out"
        ;;
      *) [ "$rc" -ne 0 ] || fail "$mode must refuse reuse, got $out" ;;
    esac
    assert_not_contains "$(cat "$LOG")" 'terminal send' "$mode: the proof must not type into the pane"
  done
  pass 'vacant restore: a sole agentless restored seat pane is reused; two candidates or a live agent refuse'
}

test_capture_reads_terminal_tail_json() {
  local out
  orca_case capture-tail
  printf '{"result":{"terminal":{"source":"screen","tail":["line one","line two"]}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_capture term-123 40' "$ROOT" )
  [ "$out" = $'line one\nline two' ] || fail "capture should print result.terminal.tail joined by newlines, got '$out'"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''read'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--screen'$'\x1f''--limit'$'\x1f''40'$'\x1f''--json' \
    "capture did not call orca terminal read --screen with terminal/limit/json"
  pass "fm_backend_orca_capture: reads the drawn screen and parses result.terminal.tail"
}

# Composer judgement reads rows such as a padded prompt box, so capture must
# return the cleared screen's rows byte-for-byte, runs of spaces intact.
test_capture_returns_cleared_screen_rows_with_spaces() {
  local out
  orca_case capture-cleared-screen
  printf '%s\n' '{"ok":true,"result":{"terminal":{"source":"screen","tail":["➜  fm-t1 git:(fm-t1) echo alpha beta gamma","alpha beta gamma","│ >               │"]}}}' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_capture term-123 40' "$ROOT" )
  [ "$out" = $'➜  fm-t1 git:(fm-t1) echo alpha beta gamma\nalpha beta gamma\n│ >               │' ] \
    || fail "capture should return exactly the drawn screen rows with their spaces, got '$out'"
  pass "fm_backend_orca_capture: returns only the cleared screen's rows, spaces intact"
}

# A capture deeper than the screen puts the rows a standard launch recorded
# above the screen, rendered from the raw output, then the drawn screen itself,
# as tmux's capture returns history; one the screen covers is unchanged.
test_capture_adds_recorded_history_above_the_screen() {
  local out home dir expected
  command -v tmux >/dev/null 2>&1 || { pass "skipped recorded-history capture (tmux is not installed)"; return 0; }
  orca_case capture-history
  home="$CASE_DIR/home"
  dir="$home/.local/state/firstmate/orca-scrollback/term-123"
  mkdir -p "$dir"
  printf '40 5\n' > "$dir/size"
  # Each row is first drawn as a fragment, then rewritten: only the rewrite renders.
  for i in $(seq 1 20); do printf '\033[1mdraft\033[0m\r\033[Kh-%02d\n' "$i"; done > "$dir/out.0"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["s-1","s-2","prompt"]}}}\n' | tee "$RESP/1.out" > "$RESP/2.out"
  out=$( HOME="$home" PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_capture term-123 12' "$ROOT" )
  # 20 rows and the cursor row on a 5-row screen leave h-01..h-16 above it.
  expected=$(printf 'h-%02d\n' $(seq 8 16); printf 's-1\ns-2\nprompt')
  assert_equals "$expected" "$out" "a 12-row capture must end with the drawn screen under the rendered history"
  out=$( HOME="$home" PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_capture term-123 5' "$ROOT" )
  assert_equals $'s-1\ns-2\nprompt' "$out" "a capture the screen covers must read only the screen"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''read'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--screen'$'\x1f''--limit'$'\x1f''5'$'\x1f''--json' \
    "the screen-covered capture must stay one screen read"
  pass "fm_backend_orca_capture: rows recorded above the screen come back rendered, above the drawn screen"
}

# A read Orca did not render from the drawn screen - accumulated output
# (source stream), a screen it could not render (screen-unavailable, which
# returns the accumulated output instead), or a host that predates the source
# field - is the history read that replays stale frames, so it is refused.
test_capture_refuses_reads_not_from_the_drawn_screen() {
  local case_name resp out status
  for case_name in stream screen-unavailable absent; do
    orca_case "capture-source-$case_name"
    case "$case_name" in
      absent) resp='{"ok":true,"result":{"terminal":{"tail":["stale banner"]}}}' ;;
      *) resp='{"ok":true,"result":{"terminal":{"source":"'"$case_name"'","tail":["stale banner"]}}}' ;;
    esac
    printf '%s\n' "$resp" > "$RESP/1.out"
    out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
      bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_capture term-abc 5' "$ROOT" 2>&1 )
    status=$?
    [ "$status" -ne 0 ] || fail "capture should refuse a read with source $case_name, got '$out'"
    assert_not_contains "$out" "stale banner" "capture must not print the text of a $case_name read"
    assert_contains "$out" "drawn screen" "capture should name the missing drawn-screen read for source $case_name"
    printf '%s\n' "${resp/stale banner/│ > │}" > "$RESP/2.out"
    out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
      bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_composer_state term-abc' "$ROOT" 2>/dev/null )
    [ "$out" = unknown ] || fail "composer state on a $case_name read should be unknown, got '$out'"
  done
  pass "fm_backend_orca_capture: refuses stream, screen-unavailable, and source-less reads; composer reads unknown"
}

# The viewport-only read is the whole drawn frame: --screen with no --limit,
# routed through the generic dispatcher that Kimi's trust gate and fm-control use.
test_visible_capture_reads_the_whole_drawn_screen() {
  local out
  orca_case visible-capture
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["row one","row two"]}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_visible_capture_supported orca && fm_backend_visible_capture orca term-vis fm-task' "$ROOT" )
  [ "$out" = $'row one\nrow two' ] || fail "visible capture should print the drawn screen rows, got '$out'"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''read'$'\x1f''--terminal'$'\x1f''term-vis'$'\x1f''--screen'$'\x1f''--json' \
    "visible capture should read --screen with no row limit"
  pass "fm_backend_visible_capture: orca advertises and reads the whole drawn screen"
}

# Liveness is not screen rendering: a live terminal whose screen Orca cannot
# render still exists, so the existence probe must not report it gone.
test_target_exists_accepts_live_terminal_without_a_rendered_screen() {
  local status
  orca_case target-exists-screen-unavailable
  printf '{"ok":true,"result":{"terminal":{"source":"screen-unavailable","status":"running","tail":["x"]}}}\n' > "$RESP/1.out"
  PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_target_exists orca term-live fm-task' "$ROOT"
  status=$?
  [ "$status" -eq 0 ] || fail "fm_backend_target_exists should accept a live terminal whose screen is unavailable"
  pass "fm_backend_target_exists: orca liveness does not depend on a rendered screen"
}

# Orca's drawn-screen read omits blank rows (docs/verification/runtime-backends.md
# "Orca drawn-screen read"), so an empty bordered composer whose footer sat one
# blank row below it arrives with the footer directly under the box. That is
# still an empty composer, and text in it is still pending. A stale box with
# anything but a known footer below it - the zsh prompt that evidence records,
# a harness's exit message, transcript - is not, at one row as at two.
orca_screen_state() {  # <tail-json-array> -> composer verdict
  printf '%s\n' '{"ok":true,"result":{"terminal":{"source":"screen","tail":'"$1"'}}}' > "$RESP/1.out"
  rm -f "$RESP/.count"
  PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_composer_state term-123' "$ROOT"
}

test_composer_state_empty_box_with_elided_footer_gap() {
  local box yolo tail out
  orca_case composer-elided-footer
  box='"╭──────────────────╮","│ >                │","╰──────────────────╯"'
  yolo='"╭──────────────────╮","│ permissions: YOLO│","╰──────────────────╯"'
  out=$(orca_screen_state "[$box,\"  ? for shortcuts\"]")
  [ "$out" = empty ] || fail "an empty box above an elided-gap footer should read empty, got '$out'"
  out=$(orca_screen_state '["╭──────────────────╮","│ > fix the tests  │","╰──────────────────╯","  ? for shortcuts"]')
  [ "$out" = pending ] || fail "a box holding text above an elided-gap footer should read pending, got '$out'"
  for tail in \
    "$box,\"➜  fm-pkgb git:(fm-pkgb)\"" \
    "$box,\"Error: session ended\",\"➜  fm-pkgb git:(fm-pkgb)\"" \
    "$box,\"Resume this session with:\"" \
    "$box,\"Resume this session with:\",\"claude --resume 1234\"" \
    "$yolo,\"line one\"" \
    "$yolo,\"line one\",\"line two\"" \
    "$yolo,\"line one\",\"line two\",\"line three\""; do
    out=$(orca_screen_state "[$tail]")
    [ "$out" = unknown ] || fail "a stale box above non-footer rows [$tail] should read unknown, got '$out'"
  done
  pass "fm_backend_orca_composer_state: only a known footer below a box survives the elided gap; prompts and transcript leave it stale"
}

# The steering inbox can read held text above an elided Orca footer gap.
# This reader does not submit it; Orca doorbells type the constant line after a listed agent.
test_task_inbox_reads_held_text_above_elided_footer_gap() {
  local out
  orca_case inbox-composer-text
  printf '%s\n' '{"ok":true,"result":{"terminal":{"source":"screen","tail":["╭──────────────────────╮","│ > : doorbell line x  │","╰──────────────────────╯","  ? for shortcuts"]}}}' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/fm-backend.sh"; . "$0/bin/fm-task-inbox-lib.sh"; fm_task_inbox_composer_text orca term-123' "$ROOT" )
  [ "$out" = ': doorbell line x' ] || fail "the held composer text should be read above an elided footer gap, got '$out'"
  pass "fm_task_inbox_composer_text: reads a boxed Orca composer's text above an elided footer gap"
}

test_capture_fails_on_orca_error_json() {
  local out status
  orca_case capture-error-json
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_capture term-stale 5' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "capture should fail on Orca ok:false read JSON"
  assert_contains "$out" "terminal handle stale" "capture should surface the Orca read error message"
  pass "fm_backend_orca_capture: fails closed on Orca read error JSON"
}

test_runtime_check_accepts_ready_orca_status() {
  local out
  orca_case runtime-ready
  printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" FM_ORCA_STATUS_RESPONSE=sequence \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_runtime_check' "$ROOT" )
  [ -z "$out" ] || fail "runtime_check should be quiet on ready status, got '$out'"
  assert_contains "$(cat "$LOG")" $'orca\x1f''status'$'\x1f''--json' \
    "runtime_check did not call orca status --json"
  pass "fm_backend_orca_runtime_check: accepts reachable ready runtime"
}

test_runtime_check_refuses_unready_orca_status() {
  local out status
  orca_case runtime-unready
  printf '{"ok":true,"result":{"runtime":{"reachable":false,"state":"starting"}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" FM_ORCA_STATUS_RESPONSE=sequence \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_runtime_check' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "runtime_check should fail when Orca runtime is not ready"
  assert_contains "$out" "requires a ready Orca runtime" "runtime_check should explain the readiness requirement"
  pass "fm_backend_orca_runtime_check: fails closed when runtime is not ready"
}

test_send_text_submit_verifies_empty_composer_after_enter() {
  local out
  orca_case send-submit
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/1.out"
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["╭───╮","│ > │","╰───╯"]}}}\n' > "$RESP/3.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_text_submit term-123 "hello captain" 3 0.01 0.01' "$ROOT" )
  [ "$out" = empty ] || fail "send_text_submit should report empty on successful Orca send, got '$out'"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--text'$'\x1f''hello captain'$'\x1f''--json' \
    "send_text_submit did not type the text literally before Enter"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--text'$'\x1f\r\x1f''--json' \
    "send_text_submit did not send Enter after typing"
  # The composer read is ONE bounded tail read: the old backward paging
  # (--cursor follow-ups on a limited page) is deleted, because paging into
  # scrollback is what let a stale startup banner compete with the live
  # composer (audit fm-composer-consolidation-audit-s1, section 3.3).
  assert_not_contains "$(cat "$LOG")" $'\x1f''--cursor'$'\x1f' \
    "the composer read must never page backward into scrollback"
  pass "fm_backend_orca_send_text_submit: verifies empty composer after Enter with one bounded read"
}

test_send_text_submit_borderless_claude_confirms() {
  # The #2029 analogue this adapter never received: a borderless claude
  # composer (bare `❯` row between horizontal rules) must confirm a submit.
  # Before consolidation orca knew only the bordered shape, so every steer to
  # a borderless harness exited unconfirmed and --resolve-key never closed.
  local out
  orca_case send-submit-borderless
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/1.out"
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["────────────────","❯","────────────────"]}}}\n' > "$RESP/3.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_text_submit term-123 "hello captain" 3 0.01 0.01' "$ROOT" )
  [ "$out" = empty ] || fail "a borderless claude composer should confirm the submit, got '$out'"
  pass "fm_backend_orca_send_text_submit: a borderless claude composer confirms delivery (the missing #2029 shape)"
}

test_composer_state_stale_banner_never_wins() {
  # The audit's confidently-wrong case (section 3.3): codex's startup banner
  # (`│ permissions: YOLO mode │` inside a rounded box) classified as the
  # composer, reading `pending` for a row that is not a composer at all. With
  # the full shape catalogue the live bare row below the banner wins; with a
  # plain capture its trailing hint text is unreadable, so the verdict is
  # `unknown` (defer) - never the banner's false `pending`.
  local out
  orca_case composer-stale-banner
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["╭────────────────────────╮","│ permissions: YOLO mode │","╰────────────────────────╯","› Use /skills to list available skills"]}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_composer_state term-123' "$ROOT" )
  [ "$out" != pending ] || fail "a stale startup banner must never classify as pending composer text"
  [ "$out" = unknown ] || fail "the plain-capture codex hint should defer as unknown, got '$out'"
  pass "fm_backend_orca_composer_state: a stale startup banner cannot outrank the live composer row"
}

# The window Orca's 20-row composer read returned for the exit picker of a real
# Claude Code 2.1.337 seat with 18 background shells (Orca 1.4.290): the heading
# is above it, and the picker must still reach the dialog sink exit reads.
test_composer_state_notes_a_picker_taller_than_the_read() {
  local out sink tail i
  orca_case composer-tall-picker
  tail=
  for i in 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18; do tail="$tail\"  shell · Watch lane $i\","; done
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":[%s"  ❯ 1. Exit and stop tasks","    2. Move to background and exit","    3. Stay","  Enter to confirm · Esc to cancel"]}}}\n' "$tail" > "$RESP/1.out"
  sink="$CASE_DIR/dialog"
  : > "$sink"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" FM_COMPOSER_DIALOG_SINK="$sink" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_composer_state term-123' "$ROOT" )
  [ "$out" != empty ] || fail "an open picker must never read as an empty composer"
  [ "$(cat "$sink")" = 'Claude background-task exit picker' ] \
    || fail "the picker should be noted in the dialog sink, got '$(cat "$sink")'"
  pass "fm_backend_orca_composer_state: a picker taller than the 20-row read is still noted as a blocking dialog"
}

test_send_text_submit_retries_when_composer_stays_pending() {
  local out log_text enter_count
  orca_case send-submit-pending
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/1.out"
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["╭─────────────────╮","│ > hello captain │","╰─────────────────╯"]}}}\n' > "$RESP/3.out"
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/4.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["╭─────────────────╮","│ >               │","╰─────────────────╯"]}}}\n' > "$RESP/5.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_text_submit term-123 "hello captain" 3 0.01 0.01' "$ROOT" )
  [ "$out" = empty ] || fail "send_text_submit should retry Enter until the composer clears, got '$out'"
  log_text=$(cat "$LOG")
  enter_count=$(printf '%s\n' "$log_text" | grep -c $'orca\x1fterminal\x1fsend\x1f--terminal\x1fterm-123\x1f--text\x1f\r\x1f--json')
  [ "$enter_count" -eq 2 ] || fail "send_text_submit should send Enter twice when the first read is pending, got $enter_count"
  pass "fm_backend_orca_send_text_submit: retries Enter while composer remains pending"
}

test_composer_state_popup_placeholder_fill_is_pending() {
  local out
  orca_case composer-popup-placeholder
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["  ╭──────────────────────────────────────╮","  │ ❯ /compact compaction instructions   │","  ╰──────────────── Composer ────────────╯","","  Enter:send"]}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_composer_state term-123' "$ROOT" )
  [ "$out" = pending ] || fail "a popup-close-with-placeholder-fill must still read as pending (not yet submitted), got '$out'"
  pass "fm_backend_orca_composer_state: a slash-command popup's argument-hint placeholder still reads pending"
}

# Dead-shell injection safety (task fm-composer-shellglyph-safety): a pane whose
# agent has exited to a bare login shell has no bordered composer row, so the
# classifier finds nothing and reports `unknown` - NOT a safe (empty) injection
# target. Covers the same guarantee herdr/cmux/tmux tests pin for their backends.
test_composer_state_bare_shell_prompt_is_unknown() {
  local out
  orca_case composer-bare-shell
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["some earlier output","kunchen@mac firstmate $ "]}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_composer_state term-123' "$ROOT" )
  [ "$out" = unknown ] || fail "a bare dead-shell prompt (no bordered composer row) must read unknown, got '$out'"
  pass "fm_backend_orca_composer_state: a bare dead-shell prompt reads unknown (unsafe-for-injection), never empty"
}

test_send_text_submit_popup_autocomplete_requires_second_enter() {
  local out log_text enter_count
  orca_case send-submit-popup-autocomplete
  # 1: literal send "/compact"
  # 2: Enter #1 closes the popup and fills the placeholder
  # 3: read - composer still holds real pending text
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/1.out"
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["  ╭──────────────────────────────────────╮","  │ ❯ /compact compaction instructions   │","  ╰──────────────── Composer ────────────╯","","  Enter:send"]}}}\n' > "$RESP/3.out"
  # 4: Enter #2 actually submits
  # 5: read - composer is empty
  printf '{"ok":true,"result":{"send":{"handle":"term-123","accepted":true}}}\n' > "$RESP/4.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["  ╭────────────────────────╮","  │ ❯                      │","  ╰──────── Composer ──────╯","","  Shift+Tab:mode"]}}}\n' > "$RESP/5.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_text_submit term-123 "/compact" 3 0.01 1.2' "$ROOT" )
  [ "$out" = empty ] || fail "send_text_submit should eventually report empty once the SECOND Enter actually clears the composer, got '$out'"
  log_text=$(cat "$LOG")
  enter_count=$(printf '%s\n' "$log_text" | grep -c $'orca\x1fterminal\x1fsend\x1f--terminal\x1fterm-123\x1f--text\x1f\r\x1f--json')
  [ "$enter_count" -eq 2 ] || fail "send_text_submit must send a SECOND Enter after the popup-placeholder fill still reads pending, got $enter_count Enter(s)"
  pass "fm_backend_orca_send_text_submit: a slash-command popup's placeholder fill on Enter #1 does not short-circuit as submitted; Enter #2 is retried and lands it"
}

test_send_literal_constructs_non_enter_send() {
  orca_case send-literal
  PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_literal term-123 "typed only"' "$ROOT"
  expect_code 0 $? "send_literal should succeed"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--text'$'\x1f''typed only'$'\x1f''--json' \
    "send_literal did not send text without --enter"
  assert_not_contains "$(cat "$LOG")" $'\x1f''--enter' "send_literal should not submit Enter"
  pass "fm_backend_orca_send_literal: sends text without submitting"
}

test_send_text_submit_reports_send_failed() {
  local out
  orca_case send-fail
  printf '1\n' > "$RESP/1.exit"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_text_submit term-123 "hello" 1 0.01 0.01' "$ROOT" )
  [ "$out" = send-failed ] || fail "failed Orca send should report send-failed, got '$out'"
  pass "fm_backend_orca_send_text_submit: reports send-failed when Orca send fails"
}

test_send_helpers_reject_orca_error_json() {
  local out status
  orca_case send-error-json
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_text_line term-stale "hello"' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "send_text_line should fail on Orca ok:false JSON"
  assert_contains "$out" "terminal handle stale" "send_text_line should surface the Orca send error"
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/2.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_literal term-stale "typed"' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "send_literal should fail on Orca ok:false JSON"
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/3.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_key term-stale Enter' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "send_key should fail on Orca ok:false JSON"
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/4.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_text_submit term-stale "hello" 1 0.01 0.01' "$ROOT" 2>/dev/null )
  [ "$out" = send-failed ] || fail "send_text_submit should report send-failed on Orca ok:false JSON, got '$out'"
  pass "Orca send helpers: fail closed on ok:false JSON"
}

test_send_key_enter_and_interrupt() {
  orca_case send-key
  PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_key term-123 Enter; fm_backend_orca_send_key term-123 C-c' "$ROOT"
  expect_code 0 $? "send_key Enter and C-c should succeed"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--text'$'\x1f\r\x1f''--json' \
    "send_key Enter did not send a raw CR without --enter"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--interrupt'$'\x1f''--json' \
    "send_key C-c did not send --interrupt"
  assert_not_contains "$(cat "$LOG")" --enter "send_key Enter must not append --enter"
  pass "fm_backend_orca_send_key: Enter maps to raw CR, C-c maps to interrupt"
}

test_send_key_refuses_unknown_key() {
  local out status
  orca_case send-key-unknown
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_key term-123 F12' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "send_key should refuse unsupported Orca keys"
  assert_contains "$out" "unsupported Orca key 'F12'" "send_key did not name the unsupported key"
  pass "fm_backend_orca_send_key: refuses unsupported keys loudly"
}

# Real Orca 1.4.290 keeps Claude's held draft outside the drawn-screen rows.
# The editor bridge, not this field, remains the byte-preserving transfer path.
test_composer_honors_native_draft_without_trusting_unrendered_reads() {
  local source draft expected out
  for source in screen stream; do
    for draft in '"held draft"' '"  "' 'null' '42'; do
      orca_case "native-draft-$source-$draft"
      printf '{"ok":true,"result":{"terminal":{"source":"%s","tail":["────","❯","────"],"draft":%s}}}\n' "$source" "$draft" > "$RESP/1.out"
      out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
        bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_composer_state term-123' "$ROOT")
      expected=unknown
      if [ "$source" = screen ]; then
        case "$draft" in '"held draft"'|'"  "') expected=pending ;; null) expected=empty ;; esac
      fi
      assert_equals "$expected" "$out" "native draft $draft on $source must not be a false empty composer"
    done
  done
  pass "Orca native held drafts count as pending; malformed drafts and unrendered reads fail closed"
}

test_send_key_escape_and_composer_keys_are_raw_bytes() {
  local out status
  orca_case send-key-raw
  mv "$FB/orca" "$FB/orca-ide"
  out=$( PATH="$FB:$(fm_test_base_path_sans "$PATH" orca orca-ide)" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_send_key term-123 Escape && fm_backend_orca_send_key term-123 C-u && fm_backend_orca_send_key term-123 C-g' "$ROOT" 2>&1 )
  status=$?
  expect_code 0 "$status" "send_key Escape, C-u and C-g should succeed: $out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--text'$'\x1f\x1b\x1f''--json' \
    "send_key Escape did not send the raw Escape byte without --enter"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--text'$'\x1f\x15\x1f''--json' \
    "send_key C-u did not send the raw Ctrl+U byte without --enter"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--text'$'\x1f\x07\x1f''--json' \
    "send_key C-g did not send the raw Ctrl+G byte without --enter"
  case "$(cat "$LOG")" in *--enter*|*--interrupt*) fail "a raw key must not carry --enter or --interrupt" ;; esac
  pass "fm_backend_orca_send_key: Escape, C-u and C-g go as raw control bytes through orca-ide alone"
}

# A re-close of an already-closed terminal is what a cleanup re-run sends, so
# a close that exits nonzero still succeeds once the re-read reports exited.
test_kill_succeeds_when_the_reread_reports_exited() {
  orca_case kill
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  mkdir -p "$CASE_DIR/home/.local/state/firstmate/orca-scrollback/term-123"
  : > "$CASE_DIR/home/.local/state/firstmate/orca-scrollback/term-123/out.0"
  HOME="$CASE_DIR/home" PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_kill term-123' "$ROOT"
  expect_code 0 $? "kill should succeed when the re-read reports the terminal exited"
  assert_absent "$CASE_DIR/home/.local/state/firstmate/orca-scrollback/term-123" "a proven close must drop the terminal's recording"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--json' \
    "kill did not call orca terminal close"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''read'$'\x1f''--terminal'$'\x1f''term-123'$'\x1f''--limit'$'\x1f''1'$'\x1f''--json' \
    "kill did not re-read the terminal after closing it"
  pass "fm_backend_orca_kill: closes, then succeeds on a re-read that reports exited"
}

# A close that did not take - running, stale without inventory proof, or a
# re-read with no answer - is reported, never passed off as a closed terminal.
test_kill_refuses_when_the_close_did_not_take() {
  local case_name resp out status n
  for case_name in running stale silent; do
    orca_case "kill-not-closed-$case_name"
    case "$case_name" in
      running) resp='{"ok":true,"result":{"terminal":{"status":"running"}}}' ;;
      stale) resp='{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal_handle_stale"}}' ;;
      silent) resp='' ;;
    esac
    printf '{"ok":true,"result":{"close":{"ptyKilled":false}}}\n' > "$RESP/1.out"
    # Stale reads also consume one inventory response per confirmation try.
    for n in {2..21}; do
      [ -z "$resp" ] || printf '%s\n' "$resp" > "$RESP/$n.out"
    done
    out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
      bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_kill term-123' "$ROOT" 2>&1 )
    status=$?
    [ "$status" -ne 0 ] || fail "kill reported a $case_name terminal closed"
    assert_contains "$out" "Orca terminal term-123 did not close" "kill did not report the $case_name close"
    case "$case_name" in
      running) assert_contains "$out" "still reports the terminal running" "kill did not name the running terminal" ;;
      stale) assert_contains "$out" "terminal_handle_stale" "kill did not name the stale handle" ;;
    esac
  done
  pass "fm_backend_orca_kill: running, unproven stale, and silent terminals report the close failed"
}

# A forgotten handle needs positive inventory evidence, never a failed query.
# Exercise the read-only close classifier; the ship test below covers teardown.
test_terminal_closed_checks_complete_inventory_for_stale_handles() {
  local scenario out rc expected
  for scenario in absent other live unavailable error malformed missing-terminals missing-truncation truncated meta-truncated partial-count omitted-host paired-hosts-omitted local-not-listed paired-only invalid-entry read-unavailable; do
    orca_case "closed-inventory-$scenario"
    printf '%s\n' '{"ok":true,"result":{"terminals":[],"truncated":false}}' > "$RESP/inventory"
    printf '0\n' > "$RESP/inventory-exit"
    case "$scenario" in
      other) printf '%s\n' '{"ok":true,"result":{"terminals":[{"handle":"term-1234"}],"truncated":false,"totalCount":1,"hostScope":{"omittedHostIds":[]}}}' > "$RESP/inventory" ;;
      live) printf '%s\n' '{"ok":true,"result":{"terminals":[{"handle":"term-123"}],"truncated":false}}' > "$RESP/inventory" ;;
      unavailable) printf '1\n' > "$RESP/inventory-exit" ;;
      error) printf '%s\n' '{"ok":false,"error":{"code":"runtime_unreachable"},"result":{"terminals":[],"truncated":false}}' > "$RESP/inventory" ;;
      malformed) printf 'not json\n' > "$RESP/inventory" ;;
      missing-terminals) printf '%s\n' '{"ok":true,"result":{"truncated":false}}' > "$RESP/inventory" ;;
      missing-truncation) printf '%s\n' '{"ok":true,"result":{"terminals":[]}}' > "$RESP/inventory" ;;
      truncated) printf '%s\n' '{"ok":true,"result":{"terminals":[],"truncated":true}}' > "$RESP/inventory" ;;
      meta-truncated) printf '%s\n' '{"ok":true,"result":{"terminals":[],"truncated":false},"_meta":{"truncated":true}}' > "$RESP/inventory" ;;
      partial-count) printf '%s\n' '{"ok":true,"result":{"terminals":[],"truncated":false,"totalCount":1}}' > "$RESP/inventory" ;;
      omitted-host) printf '%s\n' '{"ok":true,"result":{"terminals":[],"truncated":false,"hostScope":{"omittedHostIds":["local"]}}}' > "$RESP/inventory" ;;
      # A client with paired servers lists the local host in full and omits only
      # the paired runtimes (docs/verification/runtime-backends.md).
      paired-hosts-omitted) printf '%s\n' '{"ok":true,"result":{"terminals":[{"handle":"term-1234"}],"hostScope":{"hostIds":["local"],"omittedHostIds":["runtime:paired-a","runtime:paired-b"],"omittedHostSelectors":[{"hostId":"runtime:paired-a","selector":"--environment paired-a"}]},"totalCount":1,"truncated":false}}' > "$RESP/inventory" ;;
      local-not-listed) printf '%s\n' '{"ok":true,"result":{"terminals":[],"hostScope":{"hostIds":["runtime:paired-a"],"omittedHostIds":["runtime:paired-b"]},"totalCount":0,"truncated":false}}' > "$RESP/inventory" ;;
      paired-only) printf '%s\n' '{"ok":true,"result":{"terminals":[],"hostScope":{"hostIds":["runtime:paired-a"],"omittedHostIds":[]},"totalCount":0,"truncated":false}}' > "$RESP/inventory" ;;
      invalid-entry) printf '%s\n' '{"ok":true,"result":{"terminals":[{}],"truncated":false}}' > "$RESP/inventory" ;;
    esac
    cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
case "$1 $2" in
  'terminal read')
    if [ "$FM_ORCA_SCENARIO" = read-unavailable ]; then
      printf '{"ok":false,"error":{"code":"runtime_unreachable"}}\n'
    else
      printf '{"ok":false,"error":{"code":"terminal_handle_stale"}}\n'
    fi
    exit 1 ;;
  'terminal list') cat "$FM_ORCA_RESPONSES/inventory"; exit "$(cat "$FM_ORCA_RESPONSES/inventory-exit")" ;;
  *) exit 99 ;;
esac
SH
    rc=0
    out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" FM_ORCA_SCENARIO="$scenario" \
      bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_terminal_closed term-123' "$ROOT" 2>&1 ) || rc=$?
    expected=1
    case "$scenario" in absent|other|paired-hosts-omitted) expected=0 ;; esac
    expect_code "$expected" "$rc" "closed classifier for $scenario: $out"
    if [ "$scenario" = read-unavailable ]; then
      case "$(cat "$LOG")" in *'terminal list'*) fail 'a runtime read failure must not be reinterpreted as a stale handle' ;; esac
    else
      assert_contains "$(cat "$LOG")" 'terminal list --json' "stale handle did not query the unfiltered inventory ($scenario)"
    fi
  done
  pass "fm_backend_orca_terminal_closed: only complete successful inventory absence proves a stale handle closed; paired hosts omitted beside a listed local host count as complete; live, failed, malformed, partial and local-omitting queries refuse"
}

# test_kill_succeeds_when_the_reread_reports_exited above has an `orca` stub
# present; this case is the CLI-absent direction, where no close was attempted.
test_kill_refuses_when_the_orca_cli_is_absent() {
  local out status orca_free
  orca_case kill-no-cli
  orca_free=$(fm_test_base_path_sans "$PATH" orca orca-ide)
  ! PATH="$orca_free" command -v orca >/dev/null 2>&1 \
    || fail "the orca-free search path still resolved orca"
  ! PATH="$orca_free" command -v orca-ide >/dev/null 2>&1 \
    || fail "the orca-free search path still resolved orca-ide"
  PATH="$orca_free" command -v bash >/dev/null 2>&1 \
    || fail "the orca-free search path lost bash, so this case would pass vacuously"
  out=$( PATH="$orca_free" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_kill term-123' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "kill reported success for a close its missing CLI never attempted"
  assert_contains "$out" "backend=orca selected but the Orca CLI was not found: neither 'orca' nor 'orca-ide' is on PATH" \
    "kill did not name the missing CLI as the reason the close never happened"
  [ ! -s "$LOG" ] || fail "kill invoked orca despite the CLI being absent"
  pass "fm_backend_orca_kill: a close its missing CLI never attempted reports the failure instead of a success"
}

# Restricted mode distinguishes the shebang's interpreter flags from an
# explicit /bin/bash invocation without inspecting the adapter's source.
test_cli_wraps_darwin_bash_launcher() {
  local out rc=0
  orca_case cli-darwin-bash
  cat > "$FB/orca" <<'SH'
#!/bin/bash -r
case "$-" in *r*) printf 'direct\n' ;; *) printf 'wrapped\n' ;; esac
printf '<%s>\n' "$@"
printf 'launcher stderr\n' >&2
exit 23
SH
  out=$(PATH="$FB:$PATH" /bin/bash -c '
    . "$0/bin/backends/orca.sh"
    uname() { printf "Darwin\n"; }
    fm_backend_orca_cli "two words" "" "*"
  ' "$ROOT" 2>"$CASE_DIR/stderr") || rc=$?
  expect_code 23 "$rc" "the wrapped launcher must preserve its exit status: $(cat "$CASE_DIR/stderr")"
  assert_equals $'wrapped\n<two words>\n<>\n<*>' "$out" 'Darwin bash launcher must run through /bin/bash with arguments intact'
  assert_equals 'launcher stderr' "$(cat "$CASE_DIR/stderr")" 'the wrapped launcher must preserve stderr'
  pass 'fm_backend_orca_cli: Darwin bash launcher wraps through /bin/bash'
}

test_cli_wraps_darwin_env_bash_launcher() {
  local out
  orca_case cli-darwin-env-bash
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${ORCA_TEST_INTERPRETER:-wrapped}"
SH
  # If env resolves bash, the launcher was executed directly, not wrapped.
  cat > "$FB/bash" <<'SH'
#!/bin/sh
export ORCA_TEST_INTERPRETER=direct
exec /bin/bash "$@"
SH
  chmod +x "$FB/bash"
  out=$(PATH="$FB:$PATH" ORCA_TEST_INTERPRETER=wrapped /bin/bash -c '
    . "$0/bin/backends/orca.sh"
    uname() { printf "Darwin\n"; }
    fm_backend_orca_cli
  ' "$ROOT")
  assert_equals wrapped "$out" 'Darwin env-bash launcher must bypass shebang execution'
  pass 'fm_backend_orca_cli: Darwin env-bash launcher wraps through /bin/bash'
}

test_cli_wraps_darwin_shebang_without_final_newline() {
  local out rc=0
  orca_case cli-darwin-bash-eof
  # Direct execution interprets --version; explicit bash reads a comment only.
  printf '#!/bin/bash --version' > "$FB/orca"
  out=$(PATH="$FB:$PATH" /bin/bash -c '
    . "$0/bin/backends/orca.sh"
    uname() { printf "Darwin\n"; }
    fm_backend_orca_cli
  ' "$ROOT") || rc=$?
  expect_code 0 "$rc" 'a matching shebang at EOF must still wrap successfully'
  assert_equals '' "$out" 'Darwin must wrap a bash shebang even without a final newline'
  pass 'fm_backend_orca_cli: Darwin bash shebang at EOF still wraps'
}

test_cli_keeps_other_platforms_and_interpreters_direct() {
  local scenario platform shebang out rc
  for scenario in linux-bash darwin-sh; do
    orca_case "cli-direct-$scenario"
    case "$scenario" in
      linux-bash) platform=Linux; shebang='#!/bin/bash -r' ;;
      darwin-sh) platform=Darwin; shebang='#!/bin/sh' ;;
    esac
    printf '%s\n' "$shebang" > "$FB/orca"
    cat >> "$FB/orca" <<'SH'
if [ -n "${BASH_VERSION:-}" ]; then
  case "$-" in
    *r*) printf 'direct\n' ;;
    *)
      # /bin/sh may itself be bash, in POSIX mode rather than wrapped mode.
      case ":${SHELLOPTS:-}:" in *:posix:*) printf 'direct\n' ;; *) printf 'wrapped\n' ;; esac
      ;;
  esac
else
  printf 'direct\n'
fi
printf '<%s>\n' "$@"
exit 23
SH
    rc=0
    out=$(PATH="$FB:$PATH" TEST_PLATFORM="$platform" /bin/bash -c '
      . "$0/bin/backends/orca.sh"
      uname() { printf "%s\n" "$TEST_PLATFORM"; }
      fm_backend_orca_cli "two words" "" "*"
    ' "$ROOT") || rc=$?
    expect_code 23 "$rc" "$scenario must preserve the direct launcher's exit status"
    assert_equals $'direct\n<two words>\n<>\n<*>' "$out" "$scenario must execute directly with arguments intact"
  done
  pass 'fm_backend_orca_cli: non-Darwin bash and Darwin non-bash launchers execute directly'
}

test_cli_keeps_darwin_native_executable_direct() {
  local out rc=0
  orca_case cli-darwin-native
  cp /bin/echo "$FB/orca"
  # Execute-only native files remain runnable even when shebang reads fail.
  chmod 111 "$FB/orca"
  out=$(PATH="$FB:$PATH" /bin/bash -c '
    . "$0/bin/backends/orca.sh"
    uname() { printf "Darwin\n"; }
    fm_backend_orca_cli "two words" "" "*"
  ' "$ROOT" 2>"$CASE_DIR/stderr") || rc=$?
  expect_code 0 "$rc" 'a native executable must still run when the shebang cannot be read'
  assert_equals 'two words  *' "$out" 'Darwin native executable must run directly with arguments intact'
  assert_equals '' "$(cat "$CASE_DIR/stderr")" 'an unreadable shebang must not add diagnostics'
  pass 'fm_backend_orca_cli: Darwin execute-only native executable runs directly'
}

# Linux names the Orca CLI orca-ide, and a paired Orca server's install leaves
# it in ~/.orca/cli/bin off PATH; every adapter call must reach whichever the
# host has, with `orca-ide` winning where one PATH directory holds both.
test_cli_resolves_orca_ide_and_paired_server_install() {
  local orca_free out
  orca_free=$(fm_test_base_path_sans "$PATH" orca orca-ide)

  orca_case cli-orca-ide-on-path
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  mv "$FB/orca" "$FB/orca-ide"
  PATH="$FB:$orca_free" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_kill term-123' "$ROOT"
  expect_code 0 $? "kill should succeed through orca-ide on PATH"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "orca-ide on PATH was not used when orca is absent"

  orca_case cli-both-on-path
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  mv "$FB/orca" "$FB/orca-ide"
  printf '#!/bin/sh\necho ran >> "%s"\nexit 1\n' "$CASE_DIR/bare-orca-ran" > "$FB/orca"
  chmod +x "$FB/orca"
  PATH="$FB:$orca_free" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_kill term-123' "$ROOT"
  expect_code 0 $? "kill should succeed through orca-ide beside orca"
  [ ! -e "$CASE_DIR/bare-orca-ran" ] || fail "orca should not win over orca-ide in the same PATH directory"

  orca_case cli-bare-orca-only
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  rm "$FB/orca-ide"
  out=$( PATH="$FB:$orca_free" FM_BACKEND_ORCA_BUNDLE_BIN="$CASE_DIR/no-bundle/orca-ide" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_runtime_check && fm_backend_orca_kill term-123' "$ROOT" 2>&1 )
  expect_code 0 $? "runtime check and kill should succeed through a bare orca on PATH (macOS): $out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''status' "a bare orca on PATH did not answer the readiness check"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' "a bare orca on PATH was not used as the last resort"

  orca_case cli-paired-server-install
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  mv "$FB/orca" "$FB/orca-ide"
  out=$( PATH="$orca_free" FM_BACKEND_ORCA_BUNDLE_BIN="$FB/orca-ide" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_runtime_check && fm_backend_orca_kill term-123' "$ROOT" 2>&1 )
  expect_code 0 $? "runtime check and kill should succeed through the paired-server install: $out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''status' "the paired-server install did not answer the readiness check"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' "the paired-server install was not used off PATH"
  pass "fm_backend_orca_bin: reaches orca-ide on PATH, the paired-server install, then a bare orca"
}

# A Linux GNOME desktop ships its screen reader as /usr/bin/orca. With a paired
# Orca server's CLI off PATH in ~/.orca/cli/bin, the adapter must drive that
# install and never run the screen reader.
test_paired_server_install_beats_a_non_orca_orca_on_path() {
  local orca_free gnome out
  orca_free=$(fm_test_base_path_sans "$PATH" orca orca-ide)
  orca_case cli-gnome-orca-on-path
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  mv "$FB/orca" "$FB/orca-ide"
  gnome="$CASE_DIR/gnome-bin"
  mkdir -p "$gnome"
  printf '#!/bin/sh\necho ran >> "%s"\nexit 1\n' "$CASE_DIR/gnome-ran" > "$gnome/orca"
  chmod +x "$gnome/orca"
  out=$( PATH="$gnome:$orca_free" FM_BACKEND_ORCA_BUNDLE_BIN="$FB/orca-ide" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_runtime_check && fm_backend_orca_kill term-123' "$ROOT" 2>&1 )
  expect_code 0 $? "runtime check and kill should succeed through the paired-server install: $out"
  [ ! -e "$CASE_DIR/gnome-ran" ] || fail "the non-Orca orca on PATH was run instead of the paired-server install"
  assert_contains "$(cat "$LOG")" $'orca\x1f''status' "the paired-server install did not answer the readiness check"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' "the paired-server install was not used"
  pass "fm_backend_orca_bin: a paired-server install wins over a non-Orca orca on PATH"
}

test_remove_worktree_refuses_empty_id() {
  local out status
  orca_case remove-empty
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_remove_worktree ""' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "remove_worktree should fail when the Orca worktree id is empty"
  assert_contains "$out" "missing Orca worktree id" "remove_worktree did not explain the missing id"
  [ ! -s "$LOG" ] || fail "remove_worktree should not call Orca with an empty id"
  pass "fm_backend_orca_remove_worktree: refuses empty worktree ids"
}

test_remove_worktree_rejects_orca_error_json() {
  local out status
  orca_case remove-error-json
  printf '{"ok":false,"error":{"code":"worktree_not_found","message":"worktree not found"}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_remove_worktree wt-gone::/orca/wt-gone' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "remove_worktree should fail on Orca ok:false JSON"
  assert_contains "$out" "worktree not found" "remove_worktree should surface the Orca removal error"
  pass "fm_backend_orca_remove_worktree: fails closed on ok:false JSON"
}

test_remove_worktree_deletes_the_branch_only_when_asked() {
  local out
  orca_case remove-branch-choice
  printf '{"ok":true,"result":{"removed":true}}\n' > "$RESP/1.out"
  printf '{"ok":true,"result":{"removed":true,"preservedBranch":{"branchName":"fm/kept","head":"abc"}}}\n' > "$RESP/2.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"
      fm_backend_orca_remove_worktree wt-a::/orca/wt-a || exit 1
      fm_backend_orca_remove_worktree wt-b::/orca/wt-b delete-branch' "$ROOT" 2>&1 )
  expect_code 0 $? "remove_worktree should succeed on removed:true$'\n'$out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-a::/orca/wt-a'$'\x1f''--force'$'\x1f''--json' \
    "remove_worktree without delete-branch should keep the branch"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-b::/orca/wt-b'$'\x1f''--force'$'\x1f''--delete-branch'$'\x1f''--json' \
    "remove_worktree delete-branch should pass --delete-branch"
  assert_not_contains "$(head -1 "$LOG")" "--delete-branch" "remove_worktree passed --delete-branch unasked"
  assert_contains "$out" "Orca kept branch fm/kept" "remove_worktree should name a branch Orca kept"
  pass "fm_backend_orca_remove_worktree: --delete-branch only when asked, and a branch Orca kept is named"
}

test_worktree_path_resolves_id() {
  local out
  orca_case path-resolve
  printf '{"ok":true,"result":{"worktree":{"id":"wt-123::/orca/wt-123","path":"/tmp/orca-wt"}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_worktree_path wt-123::/orca/wt-123' "$ROOT" )
  [ "$out" = /tmp/orca-wt ] || fail "worktree path helper should print the resolved path, got '$out'"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''show'$'\x1f''--worktree'$'\x1f''id:wt-123::/orca/wt-123'$'\x1f''--json' \
    "worktree path helper did not call orca worktree show"
  pass "fm_backend_orca_worktree_path: resolves an Orca worktree id to its path"
}

test_json_get_ignores_undocumented_terminal_id_shapes() {
  local out status wt_id wt_path term
  orca_case parser-pruned-terminal-shapes

  set +e
  out=$( printf '{"ok":true,"result":{"id":"term-root-id"}}\n' | \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_json_get terminal-handle' "$ROOT" )
  status=$?
  set +e
  [ "$status" -ne 0 ] || fail "terminal-handle should not treat undocumented result.id as a terminal handle, got '$out'"

  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-123"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-123::/orca/wt-123","path":"/tmp/orca-wt","terminal":{"handle":"term-nested"}}}}\n' > "$RESP/3.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_worktree_create /repo/path fm-task' "$ROOT" )
  wt_id=${out%%$'\t'*}
  wt_path=${out#*$'\t'}
  term=${wt_path#*$'\t'}
  wt_path=${wt_path%%$'\t'*}
  [ "$wt_id" = wt-123::/orca/wt-123 ] || fail "worktree helper should still print worktree id, got '$wt_id'"
  [ "$wt_path" = /tmp/orca-wt ] || fail "worktree helper should still print worktree path, got '$wt_path'"
  [ "$term" = "$wt_path" ] || fail "worktree helper should ignore undocumented result.worktree.terminal and omit an implicit terminal, got '$out'"
  pass "fm_backend_orca_json_get: ignores undocumented terminal id shapes"
}

test_worktree_and_terminal_helpers_parse_json() {
  local out wt_id wt_path term
  orca_case lifecycle-helpers
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-123"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-123::/orca/wt-123","path":"/tmp/orca-wt"}}}\n' > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminal":{"handle":"term-123"}}}\n' > "$RESP/4.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_worktree_create /repo/path fm-task' "$ROOT" )
  wt_id=${out%%$'\t'*}
  wt_path=${out#*$'\t'}
  [ "$wt_id" = wt-123::/orca/wt-123 ] || fail "worktree helper should print worktree id, got '$wt_id'"
  [ "$wt_path" = /tmp/orca-wt ] || fail "worktree helper should print worktree path, got '$wt_path'"
  term=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_terminal_create wt-123::/orca/wt-123 fm-task' "$ROOT" )
  [ "$term" = term-123 ] || fail "terminal helper should print terminal handle, got '$term'"
  assert_contains "$(cat "$LOG")" $'orca\x1f''repo'$'\x1f''show'$'\x1f''--repo'$'\x1f''path:/repo/path'$'\x1f''--json' \
    "worktree helper should first check repo registration"
  assert_contains "$(cat "$LOG")" $'orca\x1f''repo'$'\x1f''add'$'\x1f''--path'$'\x1f''/repo/path'$'\x1f''--json' \
    "worktree helper should register an absent repo"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''create'$'\x1f''--repo'$'\x1f''id:repo-123'$'\x1f''--name'$'\x1f''fm-task'$'\x1f''--no-parent'$'\x1f''--setup'$'\x1f''skip'$'\x1f''--json' \
    "worktree helper did not create an independent no-hook worktree"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''create'$'\x1f''--worktree'$'\x1f''id:wt-123::/orca/wt-123'$'\x1f''--title'$'\x1f''fm-task'$'\x1f''--json' \
    "terminal helper did not create a titled terminal for the worktree"
  pass "Orca lifecycle helpers: register repo, create worktree, create terminal, parse stable ids"
}

test_new_worktree_terminal_inventory() {
  local response out status name first="term-first-$$" ws="$TMP_ROOT/new-worktree-ws" shell_pid
  mkdir -p "$ws"
  # A real process carrying the exact handle stands in for the terminal's shell.
  (cd "$ws" && ORCA_TERMINAL_HANDLE="$first" exec sleep 300) </dev/null >/dev/null 2>&1 &
  shell_pid=$!
  for name in sole unbound empty truncated unconfirmed multiple misplaced malformed missing-handle error unreadable; do
    orca_case "new-worktree-terminal-$name"
    case "$name" in
      sole) response='{"ok":true,"result":{"terminals":[{"handle":"'"$first"'","worktreeId":"wt-new"}]}}' ;;
      unbound) response='{"ok":true,"result":{"terminals":[{"handle":"term-unbound-'"$$"'","worktreeId":"wt-new"}]}}' ;;
      empty) response='{"ok":true,"result":{"terminals":[]}}' ;;
      truncated) response='{"ok":true,"result":{"terminals":[],"truncated":true}}' ;;
      unconfirmed) response='{"result":{"terminals":[]}}' ;;
      multiple) response='{"ok":true,"result":{"terminals":[{"handle":"'"$first"'","worktreeId":"wt-new"},{"handle":"term-other","worktreeId":"wt-new"}]}}' ;;
      misplaced) response='{"ok":true,"result":{"terminals":[{"handle":"'"$first"'","worktreeId":"wt-other"}]}}' ;;
      malformed) response='not json' ;;
      missing-handle) response='{"ok":true,"result":{"terminals":[{"worktreeId":"wt-new"}]}}' ;;
      error) response='{"ok":false,"error":{"message":"unavailable"}}' ;;
      unreadable) response=''; printf '1\n' > "$RESP/1.exit" ;;
    esac
    printf '%s\n' "$response" > "$RESP/1.out"
    out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
      bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_worktree_terminal wt-new "$1" "$2"' "$ROOT" "$ws" "$CASE_DIR/record.json" 2>"$CASE_DIR/error")
    status=$?
    case "$name" in
      sole) expect_code 0 "$status" "a sole bound terminal must be reusable"$'\n'"$(cat "$CASE_DIR/error")"
        assert_equals "$first" "$out" "must return its handle"
        assert_equals "$shell_pid" "$(python3 "$ROOT/bin/fm-orca-agent-check.py" root-fields "$CASE_DIR/record.json" "$first" | sed -n 's/^orca_process_id=//p')" \
          "must save the kernel identity of the process carrying the handle" ;;
      unbound) expect_code 0 "$status" "an unbound sole terminal must fall back to explicit creation"
        assert_equals '' "$out" "an unbound terminal must not be reused"
        assert_absent "$CASE_DIR/record.json" "an unbound terminal must save no identity"
        assert_grep 'no process identity' "$CASE_DIR/error" "must explain the fallback" ;;
      empty) expect_code 0 "$status" "empty inventory must permit explicit creation"; assert_equals '' "$out" "must not invent a handle" ;;
      *) [ "$status" -ne 0 ] || fail "$name inventory must refuse rather than create another terminal"
         assert_equals '' "$out" "a refused inventory must return no handle"
         assert_absent "$CASE_DIR/record.json" "a refused inventory must save no identity"
         assert_grep 'refusing another terminal' "$CASE_DIR/error" "must explain the inventory refusal" ;;
    esac
    assert_contains "$(cat "$LOG")" $'terminal\x1flist\x1f--worktree\x1fid:wt-new\x1f--json' "inventory must be scoped to the new worktree"
  done
  kill "$shell_pid" 2>/dev/null
  pass "new Orca worktree inventory reuses one kernel-bound terminal, falls back when unbound or empty, and refuses uncertain ownership"
}

test_worktree_create_retains_identity_when_path_missing() {
  local out status
  orca_case lifecycle-missing-path
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-no-path"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-no-path::/orca/wt-no-path"},"terminal":{"handle":"term-no-path"}}}\n' > "$RESP/3.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_worktree_create /repo/path fm-task' "$ROOT" 2>&1 )
  status=$?
  expect_code 2 "$status" 'missing placement must return recoverable identity, not ordinary success'
  assert_contains "$out" "orca worktree create did not return a path for fm-task" \
    "worktree helper did not explain the missing path"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    'missing placement cannot prove the implicit terminal empty'
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    'missing placement cannot authorize eager namespace removal'
  assert_contains "$out" $'wt-no-path::/orca/wt-no-path\t\tterm-no-path' 'caller must receive both recovery identities'
  pass 'fm_backend_orca_worktree_create: missing placement preserves identity without eager cleanup'
}

# Extra panes can remain beside a worker, including disconnected entries.
# Listing placement alone cannot authorize closing them; the shared admission
# gate owns retention and alerts. Neither the worker nor a terminal under
# another worktree is a cleanup candidate.
test_close_foreign_terminals_closes_only_extras_in_that_worktree() {
  local out home count
  orca_case close-foreign-same-wt
  home="$CASE_DIR/home"
  mkdir -p "$home/state"
  printf '%s\n' '{"ok":true,"result":{"terminals":[
    {"handle":"term-companion","worktreeId":"wt-new::/orca/wt-new","connected":false},
    {"handle":"term-worker","worktreeId":"wt-new::/orca/wt-new"},
    {"handle":"term-other","worktreeId":"wt-other::/orca/wt-other"}
  ]}}' > "$RESP/1.out"
  cp "$RESP/1.out" "$RESP/2.out"
  cp "$RESP/1.out" "$RESP/3.out"
  out=$( PATH="$FB:$PATH" FM_HOME="$home" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_close_foreign_terminals "wt-new::/orca/wt-new" term-worker /orca/wt-new; fm_backend_orca_close_foreign_terminals "wt-new::/orca/wt-new" term-worker /orca/wt-new' "$ROOT" 2>&1 )
  expect_code 0 $? "unproven extras must be retained without failing safe cleanup"$'\n'"$out"
  count=$(find "$home/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
  assert_equals 1 "$count" 'a retained disconnected companion must alert exactly once'
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''list'$'\x1f''--worktree'$'\x1f''id:wt-new::/orca/wt-new'$'\x1f''--json' \
    "close_foreign_terminals must list only the new worktree"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-companion' \
    "listing an extra terminal does not prove it empty"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-worker' \
    "close_foreign_terminals must not close the worker terminal"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-other' \
    "close_foreign_terminals must not close a terminal in another worktree"
  pass "fm_backend_orca_close_foreign_terminals: never closes extras from placement alone"
}

test_close_foreign_terminals_refuses_unreadable_list_without_closing() {
  local out status
  orca_case close-foreign-bad-list
  printf '{"ok":true,"result":{"terminals":"nope"}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_close_foreign_terminals "wt-new::/orca/wt-new" term-worker /orca/wt-new' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "close_foreign_terminals should refuse an unreadable terminal list, got '$out'"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "an unreadable list must not close any terminal"
  pass "fm_backend_orca_close_foreign_terminals: refuses an unreadable list without closing"
}

test_spawn_preserves_orca_metadata_when_pathless_worktree_cleanup_fails() {
  local proj data state config id out status
  id="orcapathlessz6"
  proj="$TMP_ROOT/pathless-cleanup-project"
  data="$TMP_ROOT/pathless-cleanup-data"
  state="$TMP_ROOT/pathless-cleanup-state"
  config="$TMP_ROOT/pathless-cleanup-config"
  fm_git_init_commit "$proj"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case pathless-cleanup-fail
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-pathless-cleanup"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-pathless-cleanup::/orca/wt-pathless-cleanup"},"terminal":{"handle":"term-pathless"}}}\n' > "$RESP/3.out"
  printf '{"ok":false,"error":{"code":"worktree_not_removed","message":"worktree not removed"}}\n' > "$RESP/4.out"
  printf '{"ok":false,"error":{"code":"worktree_not_removed","message":"worktree not removed"}}\n' > "$RESP/5.out"
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend orca 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "Orca spawn should fail when path parsing and cleanup fail"
  assert_contains "$out" "orca worktree create did not return a path" \
    "pathless worktree failure should explain the missing path"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "pathless spawn must not close an implicit terminal without empty-shell proof"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    "pathless spawn must not remove a workspace with an unproven terminal"
  assert_present "$state/$id.meta" "failed pathless cleanup should preserve metadata"
  assert_grep "window=fm-$id" "$state/$id.meta" "preserved pathless metadata missing stable window alias"
  assert_grep "backend=orca" "$state/$id.meta" "preserved pathless metadata missing backend=orca"
  assert_grep "orca_worktree_id=wt-pathless-cleanup::/orca/wt-pathless-cleanup" "$state/$id.meta" "preserved pathless metadata missing Orca worktree id"
  assert_grep 'terminal=term-pathless' "$state/$id.meta" 'pathless recovery must retain the returned terminal identity'
  pass "fm-spawn.sh --backend orca: preserves metadata when pathless cleanup fails"
}

test_spawn_writes_orca_metadata_and_launches_harness() {
  local proj wt data state config id out log staged launch harness=${1:-claude}
  id="orcaspawnz1-$harness"
  proj="$TMP_ROOT/spawn-project-$harness"
  wt="$TMP_ROOT/spawn-wt-$harness"
  data="$TMP_ROOT/spawn-data-$harness"
  state="$TMP_ROOT/spawn-state-$harness"
  config="$TMP_ROOT/spawn-config-$harness"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case "spawn-$harness"
  log="$LOG"
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-spawn"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-spawn::/orca/wt-spawn","path":"%s"},"terminal":{"handle":"term-spawn","executionHostId":"local","processId":%s}}}\n' "$wt" "$$" > "$RESP/3.out"
  # Two settled reads of a bare prompt, then Orca places the terminal in the
  # new worktree and lists no agent on its pane: spawn's proof before its first key.
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["➜  %s git:(task)"]}}}\n' "${wt##*/}" | tee "$RESP/4.out" > "$RESP/5.out"
  printf '{"ok":true,"result":{"terminal":{"handle":"term-spawn","worktreeId":"wt-spawn::/orca/wt-spawn","tabId":"tab-1","leafId":"leaf-1"}}}\n' > "$RESP/6.out"
  printf '{"ok":true,"result":{"agents":[]}}\n' > "$RESP/7.out"
  printf '{"ok":true,"result":{"terminals":[{"handle":"term-spawn","worktreeId":"wt-spawn::/orca/wt-spawn"}]}}\n' > "$RESP/8.out"
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" "$harness" --mode no-mistakes --yolo off --backend orca 2>&1 )
  expect_code 0 $? "fm-spawn.sh --backend orca should succeed with fake Orca"$'\n'"$out"
  assert_contains "$out" "spawned $id harness=$harness kind=ship mode=no-mistakes yolo=off window=fm-$id worktree=$wt" \
    "spawn output missing Orca window/worktree summary"
  assert_grep "backend=orca" "$state/$id.meta" "meta missing backend=orca"
  assert_grep "window=fm-$id" "$state/$id.meta" "meta missing stable Orca window alias"
  assert_grep "terminal=term-spawn" "$state/$id.meta" "meta missing terminal handle"
  assert_grep "orca_worktree_id=wt-spawn::/orca/wt-spawn" "$state/$id.meta" "meta missing Orca worktree id"
  assert_grep "worktree=$wt" "$state/$id.meta" "meta missing Orca worktree path"
  assert_present "$state/$id.orca-process.json" 'implicit-terminal spawn must retain returned local create identity'
  assert_grep "orca_process_id=$$" "$state/$id.meta" 'implicit-terminal spawn must publish its returned create PID'
  grep -Eq '^orca_process_birth=.+$' "$state/$id.meta" || fail 'implicit-terminal spawn must publish kernel birth with its create PID'
  assert_not_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''create' \
    "spawn should reuse the implicit terminal returned by Orca worktree creation"
  assert_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''list'$'\x1f''--worktree'$'\x1f''id:wt-spawn::/orca/wt-spawn'$'\x1f''--json' \
    "spawn must list the new worktree after the worker terminal is live"
  assert_not_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-spawn' \
    "spawn must not close the worker terminal when the list has no extras"
  assert_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-spawn'$'\x1f''--text'$'\x1f'"export GOTMPDIR=/tmp/fm-$id/gotmp"$'\x1f''--enter'$'\x1f''--json' \
    "spawn did not export GOTMPDIR through the Orca terminal"
  staged=$(tr '\037' '\n' < "$log" | sed -n "s/^\. '\([^']*\)'$/\1/p" | tail -1)
  [ -n "$staged" ] && [ -f "$staged" ] \
    || fail "spawn did not send Orca a readable staged launch command"
  launch=$(cat "$staged")
  if [ "$(uname -s)" = Linux ]; then
    assert_contains "$launch" "/bin/fm-orca-scrollback.py' record '$SPAWN_HOME/.local/state/firstmate/orca-scrollback/term-spawn' /bin/sh -c " \
      "a standard Linux Orca launch must run the worker under the scrollback recorder for its terminal"
    # The worker command is quoted once more as the recorder's /bin/sh -c argument.
    launch=${launch//"'\\''"/"'"}
  fi
  add_dirs="--add-dir '$(cd "$state" && pwd -P)/operational-inbox' --add-dir '$(cd "$state" && pwd -P)/$id.inbox' --add-dir '$(cd "$data" && pwd -P)/$id' --add-dir '$(cd "$ROOT" && pwd -P)/.agents/skills'"
  if [ "$harness" = claude ]; then
    assert_contains "$launch" "CLAUDE_CODE_DISABLE_WORKFLOWS=1 CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false CLAUDE_CODE_SEND_FEEDBACK=0 claude --dangerously-skip-permissions $add_dirs --name '$id' --settings '{\"feedbackDrafts\":\"off\",\"attribution\":{\"commit\":\"\",\"pr\":\"\",\"sessionUrl\":false},\"disableWorkflows\":true}'" \
      "the staged launch sent through Orca did not select the Claude harness"
  else
    assert_contains "$launch" codex 'Orca launch selects Codex'
    assert_not_contains "$launch" '--disable hooks' 'Orca seats must retain Codex hooks for restore'
  fi
  rm -rf "/tmp/fm-$id" "$(dirname "$staged")"
  pass "fm-spawn.sh --backend orca: reuses implicit terminal, records metadata, launches harness"
}

test_spawn_refuses_implicit_terminal_without_create_identity() {
  local id=orcaunrecorded proj wt data state config out status
  proj="$TMP_ROOT/unrecorded-project"; wt="$TMP_ROOT/unrecorded-wt"
  data="$TMP_ROOT/unrecorded-data"; state="$TMP_ROOT/unrecorded-state"; config="$TMP_ROOT/unrecorded-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case unrecorded-create
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-unrecorded"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-unrecorded::%s","path":"%s"},"terminal":{"handle":"term-unrecorded","executionHostId":"local"}}}\n' "$wt" "$wt" > "$RESP/3.out"
  # The normal pre-key screen is otherwise valid. Only the create identity
  # is missing, so an unrelated renderer refusal cannot make this case pass.
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["➜  %s git:(task)"]}}}\n' "${wt##*/}" | tee "$RESP/4.out" > "$RESP/5.out"
  printf '{"ok":true,"result":{"terminal":{"handle":"term-unrecorded","worktreeId":"wt-unrecorded::%s","tabId":"tab-1","leafId":"leaf-1"}}}\n' "$wt" > "$RESP/6.out"
  printf '{"ok":true,"result":{"agents":[]}}\n' > "$RESP/7.out"
  printf '{"ok":true,"result":{"terminals":[{"handle":"term-unrecorded","worktreeId":"wt-unrecorded::%s"}]}}\n' "$wt" > "$RESP/8.out"
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    bash "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend orca 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail 'spawn must refuse an implicit terminal without a saved create identity'
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send' 'an unrecorded create must receive no launch input'
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' 'missing create identity cannot authorize terminal closure'
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' 'an unproven allocation must retain its workspace'
  assert_present "$state/$id.meta" 'unproven create refusal must retain recovery metadata'
  assert_grep 'cleanup_recovery=orca' "$state/$id.meta" 'refusal must not publish ordinary running metadata'
  assert_grep 'terminal=term-unrecorded' "$state/$id.meta" 'recovery must name the returned unrecorded terminal'
  pass 'public spawn refuses missing create identity without input or destructive cleanup and retains recovery'
}

make_native_resume_agent() {
  cat > "$CASE_DIR/agent.c" <<'C'
#include <unistd.h>
int main(void) { sleep(120); return 0; }
C
  cc "$CASE_DIR/agent.c" -o "$CASE_DIR/claude" || fail 'compile native identity fixture'
}

test_resume_retains_tabs_without_primary_input_proof() {
  local id=orcaspawnz1-claude proj wt state data config out session rc
  mkdir -p "$TMP_ROOT/restart-direct" "$TMP_ROOT/restart-owner"
  proj="$TMP_ROOT/spawn-project-claude"; wt="$TMP_ROOT/spawn-wt-claude"
  state="$TMP_ROOT/spawn-state-claude"; data="$TMP_ROOT/spawn-data-claude"
  config="$TMP_ROOT/spawn-config-claude"
  # Unlike the earlier protocol-only fixture, a real create-PID record needs
  # an address whose path is the actual PTY workspace.
  awk -v "address=wt-spawn::$wt" '/^orca_worktree_id=/{print "orca_worktree_id=" address; next} {print}' \
    "$state/$id.meta" > "$state/$id.meta.next" || fail 'prepare canonical workspace identity'
  mv "$state/$id.meta.next" "$state/$id.meta" || fail 'publish canonical workspace identity'
  orca_case restored-shell
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
case "$1 $2" in
  'status --json') printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n' ;;
  'terminal read')
    prompt='$'; [ "$4" != term-audit ] || prompt='$ unsaved audit draft'
    if [ "$4" = "$RESTORE_NEW_HANDLE" ]; then
      printf '{"ok":true,"result":{"terminal":{"status":"running","source":"screen","tail":["$"]}}}\n'
    else
      printf '{"ok":true,"result":{"terminal":{"status":"running","source":"screen","tail":["Folder trust refused","%s"]}}}\n' "$prompt"
    fi ;;
  'terminal show')
    printf '{"ok":true,"result":{"terminal":{"handle":"%s","worktreeId":"wt-spawn::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab-%s","leafId":"leaf-1"}}}\n' "$4" "$RESTORE_WORKSPACE" "$RESTORE_WORKSPACE" "$4" ;;
  'terminal list') python3 -c '
import json, os
from pathlib import Path
server = Path(os.environ["RESTORE_SERVER"])
handles = [] if (server / "closed").exists() else [os.environ["RESTORE_OLD_HANDLE"]]
if (server / "created").exists(): handles.append(os.environ["RESTORE_NEW_HANDLE"])
if os.environ.get("RESTORE_WITH_FOREIGN"): handles.append("term-audit")
address = "wt-spawn::" + os.environ["RESTORE_WORKSPACE"]
terminals = [dict(handle=h, worktreeId=address, worktreePath=os.environ["RESTORE_WORKSPACE"], executionHostId="local", connected=True, orphaned=False, tabId="tab-"+h, leafId="leaf-1") for h in handles]
tabs = [dict(tabId=t["tabId"], panes=dict(type="terminal", handle=t["handle"], tabId=t["tabId"], leafId="leaf-1")) for t in terminals]
print(json.dumps(dict(ok=True, result=dict(terminals=terminals, totalCount=len(terminals), truncated=False, hostScope=dict(hostIds=["local"], omittedHostIds=[]), visualLayouts=[dict(worktreeId=address, worktreePath=os.environ["RESTORE_WORKSPACE"], root=dict(type="group", tabs=tabs))]))))
' ;;
  'terminal close')
    [ "$4" = "$RESTORE_OLD_HANDLE" ] || exit 1
    case " $* " in *' --tab '*) ;; *) exit 1 ;; esac
    touch "$RESTORE_SERVER/closed"
    if [ -n "${RESTORE_WITH_FOREIGN:-}" ]; then
      python3 "$RESTORE_TEST_ROOT/tests/orca-state-fixture.py" "wt-spawn::$RESTORE_WORKSPACE" "tab-$RESTORE_OLD_HANDLE" normal tab-term-audit || exit 1
    else
      python3 "$RESTORE_TEST_ROOT/tests/orca-state-fixture.py" "wt-spawn::$RESTORE_WORKSPACE" "tab-$RESTORE_OLD_HANDLE" normal || exit 1
    fi
    printf '{"ok":true}\n' ;;
  'terminal create')
    [ -e "$RESTORE_SERVER/closed" ] || exit 1
    touch "$RESTORE_SERVER/created"
    printf '{"ok":true,"result":{"terminal":{"handle":"%s","processId":%s,"executionHostId":"local"}}}\n' "$RESTORE_NEW_HANDLE" "$FM_TEST_SHELL_PID" ;;
  'agent list')
    if [ -n "${RESTORE_AGENT:-}" ] && [ -f "$RESTORE_AGENT.pid" ]; then
      printf '{"ok":true,"result":{"agents":[{"kind":"terminal","paneKey":"tab-%s:leaf-1","state":"idle"}]}}\n' "$RESTORE_NEW_HANDLE"
    else
      printf '{"ok":true,"result":{"agents":[]}}\n'
    fi ;;
  'terminal send')
    case "${6:-}" in
      ". '"*)
        if [ -n "${RESTORE_AGENT:-}" ]; then
          ORCA_TERMINAL_HANDLE="$RESTORE_NEW_HANDLE" "$RESTORE_AGENT" --resume "$RESTORE_SESSION" >/dev/null 2>&1 &
          printf '%s\n' "$!" > "$RESTORE_AGENT.pid"
        fi ;;
    esac
    printf '{"ok":true}\n' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FB/orca"
  printf 'Continue the recorded session.\n' > "$CASE_DIR/resume.md"
  cp "$state/$id.meta" "$CASE_DIR/meta-before"
  out=$(HOME="$SPAWN_HOME" FM_HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" \
    RESTORE_WORKSPACE="$wt" RESTORE_TEST_ROOT="$ROOT" FM_TEST_SHELL_CWD="$wt" \
    FM_ORCA_LOG="$LOG" FM_CONTROL_ORCA_RESTORE=term-spawn \
    RESTORE_SERVER="$TMP_ROOT/restart-direct" RESTORE_OLD_HANDLE=term-spawn RESTORE_NEW_HANDLE=term-replacement \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    python3 "$ROOT/tests/orca-shell-fixture.py" term-spawn \
    python3 "$ROOT/tests/orca-shell-fixture.py" term-replacement \
    "$ROOT/bin/fm-spawn.sh" "$id" --relaunch --resume-session "$CASE_DIR/resume.md" 2>&1)
  expect_code 1 $? "resume must refuse a replacement without positive primary-input proof: $out"
  cmp -s "$CASE_DIR/meta-before" "$state/$id.meta" || fail 'refused direct resume changed the complete seat record'
  session=$(awk -F= '$1=="agent_session_id" {print $2}' "$state/$id.meta")
  [ -n "$session" ] || fail 'initial successful spawn must have saved its native session'
  mkdir -p "$SPAWN_HOME/.claude/projects/proj"
  printf '{}\n' > "$SPAWN_HOME/.claude/projects/proj/$session.jsonl"
  out=$(HOME="$SPAWN_HOME" FM_HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" \
    RESTORE_WORKSPACE="$wt" RESTORE_TEST_ROOT="$ROOT" FM_TEST_SHELL_CWD="$wt" \
    FM_ORCA_LOG="$LOG" RESTORE_WITH_FOREIGN=1 \
    RESTORE_SERVER="$TMP_ROOT/restart-owner" RESTORE_OLD_HANDLE=term-spawn RESTORE_NEW_HANDLE=term-replacement \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 FM_CONTROL_LAUNCH_WAIT=3 \
    python3 "$ROOT/tests/orca-shell-fixture.py" term-audit \
    python3 "$ROOT/tests/orca-shell-fixture.py" term-spawn \
    "$ROOT/bin/fm-control.sh" "$id" resume 2>&1); rc=$?
  expect_code 1 "$rc" "owner resume must retain both shells without primary-input proof: $out"
  assert_contains "$out" 'not a proven plain shell' 'owner resume must reach the input-proof refusal'
  cmp -s "$CASE_DIR/meta-before" "$state/$id.meta" || fail 'refused owner resume changed the complete seat record'
  if grep -Eq 'terminal (send|switch|create|close)' "$LOG"; then fail 'neither own nor audit shell may receive a probe, launch, replacement or close'; fi
  pass 'direct and owner resume retain unproven input and complete metadata without touching either tab'
}

test_failed_resume_preserves_meta_when_the_only_pane_has_no_seat_identity() {
  local mode=${1:-unrecognized} id proj wt home state data config out rc recorded attempt attempts notes
  id="orcarebindz1$mode"
  proj="$TMP_ROOT/rebind-$mode-project"; wt="$TMP_ROOT/rebind-$mode-wt"
  home="$TMP_ROOT/rebind-$mode-home"
  state="$home/state"; data="$home/data"; config="$home/config"
  recorded='term-stale'; attempts=1
  if [ "$mode" = recorded ]; then recorded='term-live'; attempts=2; fi
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case failed-resume-rebind
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
handle=${ORCA_LIVE_HANDLE:-term-live}
case "$1 $2" in
  'status --json') printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n' ;;
  'terminal list') printf '{"ok":true,"result":{"terminals":[{"handle":"%s","worktreeId":"wt-rebind::%s","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}],"totalCount":1,"truncated":false,"hostScope":{"hostIds":["local"],"omittedHostIds":[]}}}\n' "$handle" "$RESTORE_WORKSPACE" "$RESTORE_WORKSPACE" ;;
  'terminal show') printf '{"ok":true,"result":{"terminal":{"handle":"%s","worktreeId":"wt-rebind::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab-1","leafId":"leaf-1"}}}\n' "$handle" "$RESTORE_WORKSPACE" "$RESTORE_WORKSPACE" ;;
  'terminal read') printf '{"ok":true,"result":{"terminal":{"status":"running","source":"screen","tail":["➜  restored git:(task)"]}}}\n' ;;
  'agent list') printf '{"ok":true,"result":{"agents":[]}}\n' ;;
  'terminal send') printf '{"ok":true}\n' ;;
  'terminal wait') printf '{"ok":true,"result":{"wait":{"status":"running"}}}\n' ;;
  'terminal close') printf '{"ok":true,"result":{"close":{"ptyKilled":true}}}\n' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FB/orca"
  {
    printf 'window=fm-%s\nendpoint_task_id=%s\n' "$id" "$id"
    printf 'worktree=%s\nproject=%s\n' "$wt" "$proj"
    printf 'harness=claude\nkind=ship\nmode=no-mistakes\nyolo=off\n'
    printf 'model=default\neffort=default\nbackend=orca\n'
    printf 'terminal=%s\norca_worktree_id=wt-rebind::%s\n' "$recorded" "$wt"
    printf 'agent_session_id=0a88f8a7-cae5-4d49-b81d-eb86b5c55b8b\n'
  } > "$state/$id.meta"
  mkdir -p "$SPAWN_HOME/.claude/projects/proj"
  printf '{}\n' > "$SPAWN_HOME/.claude/projects/proj/0a88f8a7-cae5-4d49-b81d-eb86b5c55b8b.jsonl"
  cp "$state/$id.meta" "$CASE_DIR/meta-before"
  for ((attempt=1; attempt<=attempts; attempt++)); do
    out=$(HOME="$SPAWN_HOME" FM_HOME="$home" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" \
      RESTORE_WORKSPACE="$wt" RESTORE_TEST_ROOT="$ROOT" FM_TEST_SHELL_CWD="$wt" \
      FM_ORCA_LOG="$LOG" \
      FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
      FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 FM_CONTROL_LAUNCH_WAIT=0.05 \
      python3 "$ROOT/tests/orca-shell-fixture.py" "term-unattributed-$mode" \
      "$ROOT/bin/fm-control.sh" "$id" resume 2>&1); rc=$?
    expect_code 1 "$rc" "resume without a live agent should fail: $out"
    if [ "$mode" = recorded ]; then
      assert_contains "$out" 'not a proven plain shell' 'recorded selection must reach the shell-proof refusal'
    else
      assert_contains "$out" 'term-live' 'refusal must name the unverified pane'
    fi
    cmp -s "$CASE_DIR/meta-before" "$state/$id.meta" || fail 'failed proof must preserve the complete seat record'
  done
  if grep -Eq 'terminal (send|switch|create|close)' "$LOG"; then
    fail 'an unrecognized shell must not be probed, remounted, replaced or closed'
  fi
  if [ "$mode" = recorded ]; then
    notes=$(find "$home/state/inbox" -maxdepth 1 -name '*.note' -type f 2>/dev/null)
    [ "$(printf '%s\n' "$notes" | grep -c .)" = 1 ] || fail "selected unproven terminal must raise one durable alert per episode: $out"
    assert_grep "$id" "$notes" 'retained-terminal alert must name its seat'
    assert_grep 'term-live' "$notes" 'retained-terminal alert must name its terminal'
  fi
  rm -rf "/tmp/fm-$id"
  pass "owner resume retains $mode unproven shell without input/rebind and alerts selected refusal once"
}

# A companion appearing after the pre-create inventory still needs kernel
# and prompt proof; placement alone never permits closing it.
test_spawn_retains_an_unproven_companion_in_the_new_worktree() {
  local proj wt data state config id out log n
  id="orcastrayz2"
  proj="$TMP_ROOT/stray-project"
  wt="$TMP_ROOT/stray-wt"
  data="$TMP_ROOT/stray-data"
  state="$TMP_ROOT/stray-state"
  config="$TMP_ROOT/stray-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case spawn-stray
  log="$LOG"
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-stray"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-stray::%s","path":"%s"}}}\n' "$wt" "$wt" > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminal":{"handle":"term-worker","executionHostId":"local","processId":%s}}}\n' "$$" > "$RESP/4.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["➜  %s git:(task)"]}}}\n' "${wt##*/}" | tee "$RESP/5.out" > "$RESP/6.out"
  printf '{"ok":true,"result":{"terminal":{"handle":"term-worker","worktreeId":"wt-stray::%s","tabId":"tab-1","leafId":"leaf-1"}}}\n' "$wt" > "$RESP/7.out"
  printf '{"ok":true,"result":{"agents":[]}}\n' > "$RESP/8.out"
  printf '{"ok":true,"result":{"terminals":[
    {"handle":"term-companion","worktreeId":"wt-stray::%s"},
    {"handle":"term-worker","worktreeId":"wt-stray::%s"},
    {"handle":"term-other","worktreeId":"wt-other::/orca/wt-other"}
  ]}}\n' "$wt" "$wt" > "$RESP/9.out"
  printf '{"ok":true,"result":{"close":{"ptyKilled":true}}}\n' > "$RESP/10.out"
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/11.out"
  for ((n = 11; n >= 4; n--)); do mv "$RESP/$n.out" "$RESP/$((n + 1)).out"; done
  printf '{"ok":true,"result":{"terminals":[]}}\n' > "$RESP/4.out"
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend orca 2>&1 )
  expect_code 0 $? "fm-spawn.sh --backend orca should succeed while retaining the unproven companion"$'\n'"$out"
  assert_contains "$(cat "$log")" $'orca\x1f''worktree'$'\x1f''create'$'\x1f''--repo'$'\x1f''id:repo-stray'$'\x1f''--name'$'\x1f'"fm-$id"$'\x1f''--no-parent'$'\x1f''--setup'$'\x1f''skip'$'\x1f''--json' \
    "spawn must still create the worktree with --setup skip"
  assert_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''create'$'\x1f''--worktree'$'\x1f'"id:wt-stray::$wt"$'\x1f''--title'$'\x1f'"fm-$id"$'\x1f''--json' \
    "spawn must create the worker terminal when worktree create returns no handle"
  assert_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''list'$'\x1f''--worktree'$'\x1f'"id:wt-stray::$wt"$'\x1f''--json' \
    "spawn must list only the new worktree after the worker is live"
  assert_not_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-companion' \
    "spawn must not close an unproven companion merely because it is listed"
  assert_not_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-worker' \
    "spawn must not close the worker terminal"
  assert_not_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-other' \
    "spawn must not close a terminal in another worktree"
  assert_grep "terminal=term-worker" "$state/$id.meta" "meta must record the worker terminal, not the companion"
  rm -rf "/tmp/fm-$id"
  pass "fm-spawn.sh --backend orca: retains an unproven companion instead of closing it from listing alone"
}

test_spawn_orca_secondmate_opens_terminal_in_home() {
  local home subhome data state config id out status log staged received runner
  local restore=${1:-new} offset=0
  id=${2:-orcasmz1-$restore}
  home="$TMP_ROOT/secondmate-home-$id"
  subhome="$TMP_ROOT/secondmate-subhome-$id"
  data="$home/data"
  state="$home/state"
  config="$home/config"
  mkdir -p "$data" "$state" "$config" "$subhome/bin" "$subhome/data" "$subhome/state" "$subhome/config" "$subhome/projects"
  printf '%s\n' "$id" > "$subhome/.fm-secondmate-home"
  printf 'firstmate\n' > "$subhome/AGENTS.md"
  printf '# Charter\n\nSecondmate charter for %s.\n' "$id" > "$subhome/data/charter.md"
  printf 'projects/\nstate/\ndata/\nconfig/\n.no-mistakes/\n' > "$subhome/.gitignore"
  git -C "$subhome" init -q -b main
  subhome=$(cd "$subhome" && pwd -P)
  touch "$state/.last-watcher-beat"
  : > "$config/launch-env-allowlist"
  cat > "$subhome/bin/seat-env" <<'SH'
#!/bin/sh
printf '%s\n' "${ORCA_TERMINAL_HANDLE:-missing}" "${ORCA_WORKTREE_ID:-missing}" "${FM_TEST_PRIVATE_ENV:-unset}"
SH
  orca_case "secondmate-spawn-$id"
  runner="sh '$subhome/bin/seat-env'"
  if [ "${3:-}" = claude ]; then
    runner=claude
    printf '#!/bin/sh\nprintf "ARG=%%s\\n" "$@"\n' > "$FB/claude"
    chmod +x "$FB/claude"
  fi
  log="$LOG"
  if [ "$restore" != new ]; then
    printf '%s\n' "window=fm-$id" "endpoint_task_id=$id" "backend=orca" "kind=secondmate" \
      "harness=claude" "home=$subhome" "worktree=$subhome" "project=$subhome" \
      "orca_worktree_id=repo-home::$subhome" "terminal=term-old" > "$state/$id.meta"
    printf '{"ok":true,"result":{"worktree":{"id":"repo-home::%s","isPinned":true}}}\n' "$subhome" > "$RESP/1.out"
    case "$restore" in
      no-terminals) printf '{"ok":true,"result":{"terminals":[]}}\n' > "$RESP/2.out" ;;
      ambiguous) printf '{"ok":true,"result":{"terminals":[{"handle":"term-a"},{"handle":"term-b"}]}}\n' > "$RESP/2.out" ;;
      foreign-shell)
        printf '{"ok":true,"result":{"terminals":[{"handle":"term-audit","worktreeId":"repo-home::%s","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}]}}\n' "$subhome" "$subhome" > "$RESP/2.out"
        ;;
    esac
    offset=2
  fi
  # Orca does not know the home yet, registers it as a folder project, and
  # resolves the project root entry; then a fresh terminal there passes the
  # same pre-key guard as any spawn.
  printf '1\n' > "$RESP/$((offset + 1)).exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-home","kind":"folder"}}}\n' > "$RESP/$((offset + 2)).out"
  printf '{"ok":true,"result":{"worktree":{"id":"repo-home::%s","path":"%s"}}}\n' "$subhome" "$subhome" > "$RESP/$((offset + 3)).out"
  if [ "$restore" = new ]; then
    printf '{"ok":true,"result":{"worktree":{"id":"repo-home::%s","isPinned":true}}}\n' "$subhome" > "$RESP/$((offset + 4)).out"
    offset=$((offset + 1))
  fi
  printf '{"ok":true,"result":{"terminals":[]}}\n' > "$RESP/$((offset + 4)).out"
  offset=$((offset + 1))
  printf '{"ok":true,"result":{"terminal":{"handle":"term-seat","executionHostId":"local","processId":%s}}}\n' "$$" > "$RESP/$((offset + 4)).out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["seat$"]}}}\n' | tee "$RESP/$((offset + 5)).out" > "$RESP/$((offset + 6)).out"
  printf '{"ok":true,"result":{"terminal":{"handle":"term-seat","worktreeId":"repo-home::%s","tabId":"tab-1","leafId":"leaf-1"}}}\n' "$subhome" > "$RESP/$((offset + 7)).out"
  printf '{"ok":true,"result":{"agents":[]}}\n' > "$RESP/$((offset + 8)).out"
  set +e
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$subhome" "$runner" --backend orca --secondmate 2>&1 )
  status=$?
  set +e
  if [ "$restore" = foreign-shell ]; then
    expect_code 1 "$status" "a foreign plain shell must not be adopted as the seat: $out"
    assert_contains "$out" 'term-audit' 'refusal must identify the foreign pane'
    assert_grep 'terminal=term-old' "$state/$id.meta" 'foreign pane must not replace the durable seat identity'
    assert_not_contains "$(cat "$log")" $'orca\x1fterminal\x1fsend' 'foreign pane must receive no input'
    assert_not_contains "$(cat "$log")" $'orca\x1fterminal\x1fclose' 'foreign pane must not be closed'
    pass 'secondmate respawn refuses the unrelated sole shell by name, leaving identity and input untouched'
    return
  fi
  if [ "$restore" = ambiguous ]; then
    expect_code 1 "$status" "ambiguous restored panes should refuse a competing terminal: $out"
    assert_contains "$out" "Orca's restored panes for $id are ambiguous" \
      "ambiguous respawn must explain why it refused"
    assert_not_contains "$(cat "$log")" $'orca\x1fterminal\x1fcreate' \
      "ambiguous respawn must not open another terminal"
    assert_grep 'terminal=term-old' "$state/$id.meta" "refused respawn must preserve the prior terminal"
    pass "fm-spawn.sh --backend orca --secondmate: reports ambiguous restored panes without launching"
    return
  fi
  expect_code 0 "$status" "backend=orca --secondmate ($restore) should spawn with fake Orca"$'\n'"$out"
  assert_contains "$(cat "$log")" $'orca\x1f''repo'$'\x1f''add'$'\x1f''--path'$'\x1f'"$subhome"$'\x1f''--kind'$'\x1f''folder'$'\x1f''--json' \
    "a secondmate home should be registered as an Orca folder project"
  assert_contains "$(cat "$log")" $'orca\x1f''terminal'$'\x1f''create'$'\x1f''--worktree'$'\x1f'"id:repo-home::$subhome" \
    "the seat terminal should open in the home's project root entry"
  assert_not_contains "$(cat "$log")" $'orca\x1f''worktree'$'\x1f''create' \
    "a secondmate spawn must not create an Orca worktree"
  assert_contains "$(cat "$log")" $'orca\x1fterminal\x1flist\x1f--worktree\x1f'"id:repo-home::$subhome" \
    "spawn must check empty leftovers in the seat workspace"
  local list_line create_line
  list_line=$(grep -nF $'orca\x1fterminal\x1flist' "$log" | head -1 | cut -d: -f1)
  create_line=$(grep -nF $'orca\x1fterminal\x1fcreate' "$log" | head -1 | cut -d: -f1)
  [ "$list_line" -lt "$create_line" ] || fail 'seat cleanup must precede terminal creation'
  assert_not_contains "$(cat "$log")" $'orca\x1fterminal\x1fclose' \
    "a secondmate spawn must not close extra terminals in the home"
  assert_grep "kind=secondmate" "$state/$id.meta" "meta missing kind=secondmate"
  assert_grep "backend=orca" "$state/$id.meta" "meta missing backend=orca"
  assert_grep "terminal=term-seat" "$state/$id.meta" "meta missing the seat terminal"
  assert_grep "orca_worktree_id=repo-home::$subhome" "$state/$id.meta" "meta missing the home's Orca entry"
  staged=$(tr '\037' '\n' < "$log" | sed -n "s/^\. '\([^']*\)'$/\1/p" | tail -1)
  [ -n "$staged" ] && [ -f "$staged" ] || fail "seat launch command was not staged"
  # A Linux launch relays the seat through its recorder's terminal, which ends lines with CR LF.
  received=$(PATH="$FB:$PATH" ORCA_TERMINAL_HANDLE=term-seat ORCA_WORKTREE_ID="repo-home::$subhome" \
    FM_TEST_PRIVATE_ENV=private bash "$staged" | tr -d '\r'; exit "${PIPESTATUS[0]}")
  expect_code 0 $? "filtered seat launch should execute"
  if [ "${3:-}" = claude ]; then
    if [ "$id" = st-peters-pm ]; then
      [ "$(printf '%s\n' "$received" | grep -cx 'ARG=--remote-control')" = 1 ] \
        || fail "the St Peter's Orca seat must receive Remote Control exactly once: $received"
    else
      assert_not_contains "$received" 'ARG=--remote-control' "another Orca seat must not get Remote Control"
    fi
  else
    [ "$received" = "$(printf '%s\n' term-seat "repo-home::$subhome" unset)" ] \
      || fail "filtered seat launch lost destination identity or leaked private environment: $received"
  fi
  pass "fm-spawn.sh --backend orca --secondmate ($restore): opens one terminal in the home's Orca folder project"
}

test_spawn_orca_remote_control_is_seat_only() {
  test_spawn_orca_secondmate_opens_terminal_in_home new st-peters-pm claude
  test_spawn_orca_secondmate_opens_terminal_in_home new another-pm claude
  pass "Orca's emitted Claude argv enables Remote Control only for the St Peter's seat"
}

# Orca may name the seat home under a second name - a symlink, or a bind
# mount such as /Users/<user> over /home/<user>. That is the home; a different
# folder still refuses.
test_orca_home_entry_matches_the_home_by_identity() {
  local dir out status
  dir="$TMP_ROOT/home-identity"
  mkdir -p "$dir/home" "$dir/other"
  ln -s "$dir/home" "$dir/link"
  for listed in link other; do
    out=$(LISTED="$dir/$listed" bash -c '. "$1/bin/backends/orca.sh" || exit 9
      fm_backend_orca_repo_ensure() { :; }
      fm_backend_orca_cli() { printf "{\"ok\":true,\"result\":{\"worktree\":{\"id\":\"repo::%s\",\"path\":\"%s\"}}}" "$LISTED" "$LISTED"; }
      fm_backend_orca_home_worktree "$2"' _ "$ROOT" "$dir/home" 2>&1)
    status=$?
    if [ "$listed" = link ]; then
      [ "$status" -eq 0 ] && [ "$out" = "repo::$dir/link" ] || fail "a symlinked home name must be the home: $out"
    else
      [ "$status" -ne 0 ] || fail "a different folder must refuse: $out"
      assert_contains "$out" "refusing to open a seat there" "the refusal should name the seat"
    fi
  done
  pass "fm_backend_orca_home_worktree: a second name for the home is the home; another folder refuses"
}

test_spawn_orca_secondmate_refuses_a_mismatched_home_entry() {
  local home subhome data state config id out status
  id="orcasmz2"
  home="$TMP_ROOT/secondmate-mismatch-home"
  subhome="$TMP_ROOT/secondmate-mismatch-subhome"
  data="$home/data"
  state="$home/state"
  config="$home/config"
  mkdir -p "$data" "$state" "$config" "$subhome/bin" "$subhome/data" "$subhome/state" "$subhome/config" "$subhome/projects"
  printf '%s\n' "$id" > "$subhome/.fm-secondmate-home"
  printf 'firstmate\n' > "$subhome/AGENTS.md"
  printf '# Charter\n\nSecondmate charter for %s.\n' "$id" > "$subhome/data/charter.md"
  printf 'projects/\nstate/\ndata/\nconfig/\n.no-mistakes/\n' > "$subhome/.gitignore"
  git -C "$subhome" init -q -b main
  touch "$state/.last-watcher-beat"
  orca_case secondmate-mismatch
  printf '{"ok":true,"result":{"repo":{"id":"repo-other"}}}\n' > "$RESP/1.out"
  printf '{"ok":true,"result":{"worktree":{"id":"repo-other::/elsewhere","path":"/elsewhere"}}}\n' > "$RESP/2.out"
  set +e
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$subhome" "sh -c 'exit 0'" --backend orca --secondmate 2>&1 )
  status=$?
  set +e
  [ "$status" -ne 0 ] || fail "a home Orca resolves to another path should refuse"
  assert_contains "$out" "refusing to open a seat there" "the mismatch refusal should name the seat"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''create' \
    "no terminal should open after the home entry mismatch"
  assert_absent "$state/$id.meta" "a refused seat spawn should publish no record"
  pass "fm-spawn.sh --backend orca --secondmate: refuses a home entry at another path before opening a terminal"
}

test_spawn_refuses_orca_when_runtime_not_ready() {
  local proj data state config id out status
  id="orcaruntimez6"
  proj="$TMP_ROOT/runtime-down-project"
  data="$TMP_ROOT/runtime-down-data"
  state="$TMP_ROOT/runtime-down-state"
  config="$TMP_ROOT/runtime-down-config"
  fm_git_init_commit "$proj"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case runtime-down-spawn
  printf '{"ok":true,"result":{"runtime":{"reachable":false,"state":"starting"}}}\n' > "$RESP/1.out"
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" FM_ORCA_STATUS_RESPONSE=sequence \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend orca 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "fm-spawn.sh --backend orca should refuse when Orca runtime is not ready"
  assert_contains "$out" "requires a ready Orca runtime" \
    "runtime readiness refusal should explain the Orca requirement"
  assert_absent "$state/$id.meta" "runtime refusal must not record metadata"
  assert_contains "$(cat "$LOG")" $'orca\x1f''status'$'\x1f''--json' \
    "spawn did not probe Orca runtime readiness"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''repo' \
    "spawn should fail before repo/worktree creation when runtime is not ready"
  pass "fm-spawn.sh --backend orca: refuses before mutation when Orca runtime is not ready"
}

test_spawn_refuses_orca_nonisolated_worktree() {
  local proj data state config id out status
  id="orcabadwtz4"
  proj="$TMP_ROOT/bad-spawn-project"
  data="$TMP_ROOT/bad-spawn-data"
  state="$TMP_ROOT/bad-spawn-state"
  config="$TMP_ROOT/bad-spawn-config"
  fm_git_init_commit "$proj"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case bad-spawn
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-bad"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-bad::/orca/wt-bad","path":"%s"},"terminal":{"handle":"term-bad","executionHostId":"local","processId":%s}}}\n' "$proj" "$$" > "$RESP/3.out"
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend orca 2>&1 )
  status=$?
  expect_code 1 "$status" "fm-spawn.sh --backend orca should refuse a primary checkout worktree"
  assert_contains "$out" "orca worktree create did not yield an isolated worktree" \
    "Orca spawn should reuse the isolated-worktree guard"
  assert_grep 'cleanup_recovery=orca' "$state/$id.meta" 'aborted spawn must preserve recovery identity for unproven resources'
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''create' \
    "Orca spawn should validate the worktree before creating a terminal"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "Orca spawn must not close an unproven implicit terminal after validation aborts"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    "Orca spawn must not remove a workspace containing an unproven terminal"
  pass "fm-spawn.sh --backend orca: refuses non-isolated worktrees and retains unproven implicit terminals"
}

test_spawn_removes_orca_worktree_when_terminal_create_fails() {
  local proj wt data state config id out status
  id="orcatermfailz8"
  proj="$TMP_ROOT/terminal-fail-project"
  wt="$TMP_ROOT/terminal-fail-wt"
  data="$TMP_ROOT/terminal-fail-data"
  state="$TMP_ROOT/terminal-fail-state"
  config="$TMP_ROOT/terminal-fail-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case terminal-fail
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-terminal-fail"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-terminal-fail::/orca/wt-terminal-fail","path":"%s"}}}\n' "$wt" > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminals":[]}}\n' > "$RESP/4.out"
  printf '1\n' > "$RESP/5.exit"
  printf '{"ok":true,"result":{"terminals":[],"totalCount":0,"truncated":false,"hostScope":{"hostIds":["local"],"omittedHostIds":[]}}}\n' > "$RESP/6.out"
  printf '{"ok":true}\n' > "$RESP/7.out"
  HOME="$SPAWN_HOME" python3 "$ROOT/tests/orca-state-fixture.py" \
    'wt-terminal-fail::/orca/wt-terminal-fail' no-terminal normal || fail 'prepare persisted-empty workspace'
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend orca 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "Orca spawn should fail when terminal creation fails"
  assert_absent "$state/$id.meta" "terminal-create abort should not record metadata after successful cleanup"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''create'$'\x1f''--worktree'$'\x1f''id:wt-terminal-fail::/orca/wt-terminal-fail'$'\x1f''--title'$'\x1f'"fm-$id"$'\x1f''--json' \
    "Orca spawn should attempt terminal creation before abort cleanup"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-terminal-fail::/orca/wt-terminal-fail'$'\x1f''--force'$'\x1f''--json' \
    "Orca spawn should remove the worktree when terminal creation fails"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "Orca spawn should not close a terminal when no handle was recorded"
  pass "fm-spawn.sh --backend orca: removes worktree when terminal creation fails"
}

test_spawn_preserves_orca_metadata_when_abort_cleanup_fails() {
  local proj wt data state config id out status variant=${1:-remove-failure}
  id="orcacleanupleakz0"
  proj="$TMP_ROOT/cleanup-fail-project-$variant"
  wt="$TMP_ROOT/cleanup-fail-wt-$variant"
  data="$TMP_ROOT/cleanup-fail-data-$variant"
  state="$TMP_ROOT/cleanup-fail-state-$variant"
  config="$TMP_ROOT/cleanup-fail-config-$variant"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  orca_case "cleanup-fail-$variant"
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-cleanup-fail"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-cleanup-fail::/orca/wt-cleanup-fail","path":"%s"}}}\n' "$wt" > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminals":[]}}\n' > "$RESP/4.out"
  printf '1\n' > "$RESP/5.exit"
  case "$variant" in
    remove-failure)
      printf '{"ok":true,"result":{"terminals":[],"totalCount":0,"truncated":false,"hostScope":{"hostIds":["local"],"omittedHostIds":[]}}}\n' > "$RESP/6.out"
      printf '1\n' > "$RESP/7.exit"
      HOME="$SPAWN_HOME" python3 "$ROOT/tests/orca-state-fixture.py" \
        'wt-cleanup-fail::/orca/wt-cleanup-fail' no-terminal normal || fail 'prepare persisted-empty remove-failure control' ;;
    disconnected)
      printf '{"ok":true,"result":{"terminals":[{"handle":"term-disconnected","connected":false}]}}\n' > "$RESP/6.out" ;;
    truncated)
      printf '{"ok":true,"result":{"terminals":[],"truncated":true}}\n' > "$RESP/6.out" ;;
    unreadable) printf '1\n' > "$RESP/6.exit" ;;
    persisted)
      printf '{"ok":true,"result":{"terminals":[],"totalCount":0,"truncated":false,"hostScope":{"hostIds":["local"],"omittedHostIds":[]}}}\n' > "$RESP/6.out"
      HOME="$SPAWN_HOME" python3 "$ROOT/tests/orca-state-fixture.py" \
        'wt-cleanup-fail::/orca/wt-cleanup-fail' cached-tab hidden-persisted || fail 'prepare saved-only tab control' ;;
  esac
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend orca 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "Orca spawn should fail when terminal creation and abort cleanup fail"
  if [ "$variant" = remove-failure ]; then
    assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-cleanup-fail::/orca/wt-cleanup-fail'$'\x1f''--force'$'\x1f''--json' \
      "Orca spawn should attempt helper cleanup for a proven-empty workspace"
  else
    assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
      "Orca spawn should retain the $variant workspace without removal"
  fi
  assert_present "$state/$id.meta" "failed Orca abort cleanup should preserve metadata"
  assert_grep "window=fm-$id" "$state/$id.meta" "preserved metadata missing stable window alias"
  assert_grep "backend=orca" "$state/$id.meta" "preserved metadata missing backend=orca"
  assert_grep "orca_worktree_id=wt-cleanup-fail::/orca/wt-cleanup-fail" "$state/$id.meta" "preserved metadata missing Orca worktree id"
  assert_no_grep "terminal=" "$state/$id.meta" "preserved metadata should not invent a terminal handle"
  pass "fm-spawn.sh --backend orca: preserves metadata after $variant abort"
}

test_spawn_retains_unproven_orca_resources_on_metadata_abort() {
  local proj wt data state config id out status
  id="orcametafailz9"
  proj="$TMP_ROOT/meta-fail-project"
  wt="$TMP_ROOT/meta-fail-wt"
  data="$TMP_ROOT/meta-fail-data"
  state="$TMP_ROOT/meta-fail-state"
  config="$TMP_ROOT/meta-fail-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state/$id.meta" "$config"
  write_spawn_brief "$data" "$id"
  orca_case meta-fail
  printf '1\n' > "$RESP/1.exit"
  printf '{"ok":true,"result":{"repo":{"id":"repo-meta-fail"}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-meta-fail::%s","path":"%s"}}}\n' "$wt" "$wt" > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminals":[]}}\n' > "$RESP/4.out"
  printf '{"ok":true,"result":{"terminal":{"handle":"term-meta-fail","executionHostId":"local","processId":%s}}}\n' "$$" > "$RESP/5.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["➜  %s git:(task)"]}}}\n' "${wt##*/}" | tee "$RESP/6.out" > "$RESP/7.out"
  printf '{"ok":true,"result":{"terminal":{"handle":"term-meta-fail","worktreeId":"wt-meta-fail::%s","tabId":"tab-1","leafId":"leaf-1"}}}\n' "$wt" > "$RESP/8.out"
  printf '{"ok":true,"result":{"agents":[]}}\n' > "$RESP/9.out"
  printf '{"ok":true,"result":{"terminals":[{"handle":"term-meta-fail","worktreeId":"wt-meta-fail::%s"}]}}\n' "$wt" > "$RESP/10.out"
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    FM_PROJECTS_OVERRIDE="$TMP_ROOT/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend orca 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "Orca spawn should fail when metadata cannot be written"
  assert_contains "$out" "task record for $id could not be published" \
    "spawn should report metadata publication failure without relying on platform-specific mv output"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "Orca spawn abort must retain a terminal whose emptiness cannot be proven"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    "Orca spawn abort must not remove a workspace containing an unproven terminal"
  [ ! -f "$state/$id.meta" ] || fail "metadata-write abort should not publish a regular metadata file"
  pass "fm-spawn.sh --backend orca: retains unproven terminal and workspace after metadata abort"
}

test_peek_send_and_crew_state_route_through_orca_meta() {
  local wt state id out neutral record body
  id="orcaiopathz2"
  wt="$TMP_ROOT/io-wt"
  fm_git_init_commit "$wt"
  state="$TMP_ROOT/io-state"; mkdir -p "$state"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-io" "worktree=$wt" "project=$wt" "harness=claude" "kind=scout" "backend=orca"
  touch "$state/.last-watcher-beat"
  orca_case io-path
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["ready"]}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-peek.sh" "fm-$id" 10 )
  [ "$out" = ready ] || fail "fm-peek should read through Orca metadata, got '$out'"
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
{ printf orca; for a in "$@"; do printf '\x1f%s' "$a"; done; printf '\n'; } >> "$FM_ORCA_LOG"
case "$1 $2" in
  'terminal read')
    if [[ " $* " = *' --screen '* ]]; then
      if [ -f "$FM_ORCA_RESPONSES/5.out" ]; then cat "$FM_ORCA_RESPONSES/5.out"; else
        printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["│ > │"]}}}\n'
      fi
    else printf '{"ok":true,"result":{"terminal":{"status":"running"}}}\n'; fi ;;
  'terminal show') printf '{"ok":true,"result":{"terminal":{"handle":"term-io","worktreeId":"wt","tabId":"tab","leafId":"leaf","executionHostId":"remote"}}}\n' ;;
  'agent list')
    if [ -f "$FM_ORCA_RESPONSES/5.out" ]; then printf '{"ok":true,"result":{"agents":[]}}\n'; else
      printf '{"ok":true,"result":{"agents":[{"kind":"terminal","paneKey":"tab:leaf","state":"working"}]}}\n'
    fi ;;
  'orchestration send')
    printf '{"ok":false,"error":{"code":"no_active_sender_terminal"}}\n'
    exit 1 ;;
  'terminal send') printf '{"ok":true,"result":{"accepted":true}}\n' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FB/orca"
  PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$neutral" FM_STATE_OVERRIDE="$state" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "fm-$id" "hello orca"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["idle prompt"]}}}\n' > "$RESP/5.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-crew-state.sh" "$id" )
  assert_contains "$out" "state: unknown" "crew-state should fall back cleanly for an idle Orca scout"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''read'$'\x1f''--terminal'$'\x1f''term-io' \
    "peek/crew-state did not read the recorded Orca terminal"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''read'$'\x1f''--terminal'$'\x1f'"fm-$id" \
    "crew-state should not read the stable Orca alias as a terminal handle"
  record="$state/$id.inbox/001.msg"
  [ -f "$record" ] || fail "send did not enqueue through the task inbox"
  body=$(bash -c '. "$1"; fm_task_inbox_body "$2"' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$record")
  [ "$body" = "hello orca" ] || fail "Orca task inbox did not preserve the send body, got '$body'"
  assert_not_contains "$(cat "$LOG")" $'--text\x1fhello orca\x1f' \
    "send typed the payload instead of recording it"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term-io' \
    "send did not type the doorbell into the recorded Orca terminal"
  assert_contains "$(cat "$LOG")" $'--enter' \
    "the Orca doorbell must be submitted in the same send"
  assert_contains "$(cat "$LOG")" ': Firstmate instruction waiting:' \
    "the doorbell must carry the constant inbox line"
  assert_not_contains "$(cat "$LOG")" $'orchestration'$'\x1f''send' \
    "an inbox doorbell must not use native mail that cannot wake a terminal TUI"
  pass "fm-peek/fm-send/fm-crew-state route through backend=orca metadata and its durable inbox"
}

# Main's own Orca terminal has no task meta, so its bare `term_` handle is the
# only name a firstmate has for it; fm-send must deliver there on the typed
# plane with the same submit verification as a recorded Orca seat.
test_send_explicit_orca_handle_without_meta() {
  local state neutral out status
  state="$TMP_ROOT/explicit-handle-state"; mkdir -p "$state"
  orca_case explicit-handle
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  printf '{"ok":true,"result":{"terminal":{"handle":"term_main","status":"running","tail":["❯"]}}}\n' > "$RESP/1.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["────────","❯","────────"]}}}\n' > "$RESP/2.out"
  printf '{"ok":true,"result":{"send":{"handle":"term_main","accepted":true}}}\n' > "$RESP/3.out"
  printf '{"ok":true,"result":{"send":{"handle":"term_main","accepted":true}}}\n' > "$RESP/4.out"
  printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["────────","❯","────────"]}}}\n' > "$RESP/5.out"
  status=0
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$neutral" FM_STATE_OVERRIDE="$state" FM_SEND_SETTLE=0 FM_SEND_SLEEP=0 \
    "$ROOT/bin/fm-send.sh" term_main "wake up main" 2>&1 ) || status=$?
  expect_code 0 "$status" "a live meta-less Orca handle should be a confirmed typed send: $out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term_main'$'\x1f''--text'$'\x1f''wake up main'$'\x1f''--json' \
    "the explicit Orca handle did not receive the text"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''send'$'\x1f''--terminal'$'\x1f''term_main'$'\x1f''--text'$'\x1f\r\x1f''--json' \
    "the explicit Orca handle send was not submitted through the verified Enter path"
  [ ! -d "$state/term_main.inbox" ] || fail "an explicit Orca handle must stay on the typed plane, not invent a task inbox"
  pass "fm-send.sh: a live Orca terminal handle with no task meta is a verified explicit typed target"
}

test_send_refuses_dead_explicit_orca_handle() {
  local state neutral out status
  state="$TMP_ROOT/dead-handle-state"; mkdir -p "$state"
  orca_case dead-handle
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/1.out"
  status=0
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$neutral" FM_STATE_OVERRIDE="$state" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" term_gone "wake up main" 2>&1 ) || status=$?
  [ "$status" -ne 0 ] || fail "a stale Orca handle must be refused"
  assert_contains "$out" "not a live orca endpoint" "the refusal should name the Orca backend it tried"
  assert_not_contains "$(cat "$LOG")" $'\x1f''send'$'\x1f' "a stale Orca handle still attempted a send"
  pass "fm-send.sh: a stale meta-less Orca handle is refused before anything is typed"
}

test_peek_and_crew_state_fail_closed_on_orca_error_json() {
  local wt state id out status neutral
  id="orcareaderrz7"
  wt="$TMP_ROOT/read-error-wt"
  fm_git_init_commit "$wt"
  state="$TMP_ROOT/read-error-state"; mkdir -p "$state"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-stale" "worktree=$wt" "project=$wt" "harness=claude" "kind=scout" "backend=orca"
  touch "$state/.last-watcher-beat"
  orca_case read-error-json
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-peek.sh" "fm-$id" 10 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "fm-peek should fail when Orca reports a stale terminal"
  assert_contains "$out" "terminal handle stale" "fm-peek should surface the Orca read error message"
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/2.out"
  cp "$RESP/2.out" "$RESP/3.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-crew-state.sh" "$id" )
  assert_contains "$out" "state: unknown" "crew-state should not treat an Orca read error as a live endpoint"
  assert_contains "$out" "backend target gone: term-stale" "crew-state should report the stale Orca terminal as gone"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''read'$'\x1f''--terminal'$'\x1f''term-stale' \
    "fm-peek/fm-crew-state did not read the recorded Orca terminal"
  pass "fm-peek/fm-crew-state: Orca read error JSON fails closed"
}

# A live terminal whose screen Orca cannot render is still a live endpoint:
# crew-state's liveness probe must not call it gone.
test_crew_state_keeps_live_orca_terminal_without_a_rendered_screen() {
  local wt state id out
  id="orcanoscreenz8"
  wt="$TMP_ROOT/no-screen-wt"
  fm_git_init_commit "$wt"
  state="$TMP_ROOT/no-screen-state"; mkdir -p "$state"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-live" "worktree=$wt" "project=$wt" "harness=claude" "kind=scout" "backend=orca"
  touch "$state/.last-watcher-beat"
  orca_case crew-state-no-screen
  printf '{"ok":true,"result":{"terminal":{"source":"screen-unavailable","status":"running","tail":["x"]}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-crew-state.sh" "$id" )
  assert_not_contains "$out" "backend target gone" "crew-state must not call a live Orca terminal gone because its screen is unavailable"
  pass "fm-crew-state: a live Orca terminal without a rendered screen is not reported gone"
}

# Orca answers a running terminal's read, its pane, and the agent listing in
# three calls; these write those answers as fake responses <n>, <n+1>, <n+2>.
orca_running_read() { printf '{"ok":true,"result":{"terminal":{"status":"running","tail":[]}}}\n'; }
orca_exited_read() { printf '{"ok":true,"result":{"terminal":{"status":"exited","tail":[]}}}\n'; }
orca_pane_show() { printf '{"ok":true,"result":{"terminal":{"worktreeId":"repo-a::/orca/wt-a","tabId":"tab-a","leafId":"leaf-a"}}}\n'; }
orca_agent_list() {  # <state-on-our-pane|none> -> list JSON
  local mine=''
  # An older entry on the same pane precedes the newest one.
  [ "$1" = none ] || mine=',{"kind":"terminal","agent":"claude","state":"working","paneKey":"tab-a:leaf-a","updatedAt":10},{"kind":"terminal","agent":"claude","state":"'"$1"'","paneKey":"tab-a:leaf-a","updatedAt":20}'
  printf '{"ok":true,"result":{"agents":[{"kind":"terminal","agent":"claude","state":"working","paneKey":"tab-b:leaf-b","updatedAt":30},{"kind":"chat","agent":"omp","state":"working","paneKey":"tab-a:leaf-a","updatedAt":40}%s]}}\n' "$mine"
}
orca_probe_responses() {  # <first-n> <state|none>
  orca_running_read > "$RESP/$1.out"
  orca_pane_show > "$RESP/$(($1 + 1)).out"
  orca_agent_list "$2" > "$RESP/$(($1 + 2)).out"
}

# Route B: busy and agent state come from Orca's agent listing for the
# terminal's own pane - the newest terminal entry there, never another pane's
# or a chat's - and from the terminal's own status for an ended endpoint.
test_busy_and_agent_state_read_orca_agent_listing() {
  local state busy agent want_busy want_agent out
  for state in working waiting blocked "done" none exited stale read-error show-error; do
    orca_case "agent-listing-$state"
    case "$state" in
      exited) orca_exited_read > "$RESP/1.out"; orca_exited_read > "$RESP/2.out" ;;
      stale)
        printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal_handle_stale"}}\n' > "$RESP/1.out"
        cp "$RESP/1.out" "$RESP/2.out"
        ;;
      read-error)
        printf '{"ok":false,"error":{"code":"runtime_unavailable","message":"no runtime"}}\n' > "$RESP/1.out"
        cp "$RESP/1.out" "$RESP/2.out"
        ;;
      show-error)
        orca_running_read > "$RESP/1.out"
        printf '{"ok":false,"error":{"code":"runtime_unavailable","message":"no runtime"}}\n' > "$RESP/2.out"
        orca_running_read > "$RESP/3.out"
        cp "$RESP/2.out" "$RESP/4.out"
        ;;
      *) orca_probe_responses 1 "$state"; orca_probe_responses 4 "$state" ;;
    esac
    out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
      bash -c '. "$0/bin/fm-backend.sh"; fm_backend_busy_state orca term-a; printf " "; fm_backend_agent_state orca term-a' "$ROOT" )
    busy=${out%% *}
    agent=${out#* }
    case "$state" in
      working) want_busy=busy want_agent=alive ;;
      waiting|blocked) want_busy=blocked want_agent=alive ;;
      done) want_busy=idle want_agent=alive ;;
      none) want_busy=unknown want_agent=unverified ;;
      exited|stale) want_busy=unknown want_agent=missing ;;
      *) want_busy=unknown want_agent=unreadable ;;
    esac
    assert_equals "$want_busy" "$busy" "Orca agent listing '$state' should read busy=$want_busy"
    assert_equals "$want_agent" "$agent" "Orca agent listing '$state' should read agent state $want_agent"
  done
  assert_contains "$(cat "$TMP_ROOT/agent-listing-working/log")" $'orca\x1f''agent'$'\x1f''list'$'\x1f''--worktree'$'\x1f''id:repo-a::/orca/wt-a'$'\x1f''--json' \
    "the agent listing was not scoped to the terminal's own Orca worktree"
  pass "fm_backend_busy_state/agent_state: Orca's listing for the terminal's own pane decides busy, waiting, idle, and presence"
}

# A running terminal Orca lists no agent on (an orphaned pane) is alive only
# when a harness process under an Orca terminal host on this machine works in
# the terminal's folder; a shell there, or a harness outside Orca, is not proof.
test_agent_state_unlisted_orca_agent_reads_local_process() {
  local case_name out want
  for case_name in seat-process no-seat-process; do
    orca_case "unlisted-$case_name"
    orca_probe_responses 1 none
    printf '{"ok":true,"result":{"terminal":{"worktreePath":"/orca/wt-a","executionHostId":"local"}}}\n' > "$RESP/4.out"
    {
      printf '50\t1\tOrca Agents\t/x/Orca Agents.app/Contents/MacOS/Orca Agents\n'
      printf '51\t50\tlogin\tlogin -fp me\n'
      printf '52\t51\tzsh\t-zsh\n'
      printf '60\t1\tomp\tomp --other-seat\n'
      [ "$case_name" = no-seat-process ] || printf '53\t52\tomp\tomp --profile sub2\n'
    } > "$CASE_DIR/ps"
    printf 'p52\nn/orca/wt-a\np53\nn/orca/wt-a\np60\nn/orca/wt-a\n' > "$CASE_DIR/lsof"
    cat > "$FB/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-axo pid=,ppid=,comm=") awk -F'\t' '{ print $1, $2, $3 }' "$FM_FAKE_PS" ;;
  "-o comm= -p "*) awk -F'\t' -v p="${4}" '$1 == p { print $3; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  "-ww -o args= -p "*) awk -F'\t' -v p="${5}" '$1 == p { print $4; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  *) exec /bin/ps "$@" ;;
esac
SH
    # Like lsof -p, answer only for the requested pids.
    cat > "$FB/lsof" <<'SH'
#!/usr/bin/env bash
awk -v ps=",${*: -1}," '/^p/ { on = index(ps, "," substr($0, 2) ",") } on' "$FM_FAKE_LSOF"
SH
    chmod +x "$FB/ps" "$FB/lsof"
    out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
      FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
      bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state orca term-a' "$ROOT" )
    want=unverified
    [ "$case_name" = no-seat-process ] && want=dead
    [ "$case_name" = seat-process ] && want=alive
    assert_equals "$want" "$out" "unlisted Orca agent with $case_name should read $want"
  done
  pass "fm_backend_agent_state: an Orca terminal with no listed agent is alive from a harness process, or dead when its Orca-host tree is only a login shell"
}

# A non-shell child in the terminal's Orca-host process tree is not agent-free.
test_agent_state_unlisted_orca_other_child_stays_unverified() {
  local out
  orca_case unlisted-other-child
  orca_probe_responses 1 none
  printf '{"ok":true,"result":{"terminal":{"worktreePath":"/orca/wt-a","executionHostId":"local"}}}\n' > "$RESP/4.out"
  {
    printf '50\t1\tOrca Agents\t/x/Orca Agents.app/Contents/MacOS/Orca Agents\n'
    printf '51\t50\tlogin\tlogin -fp me\n'
    printf '52\t51\tzsh\t-zsh\n'
    printf '53\t52\tsleep\tsleep 120\n'
  } > "$CASE_DIR/ps"
  printf 'p52\nn/orca/wt-a\np53\nn/orca/wt-a\n' > "$CASE_DIR/lsof"
  cat > "$FB/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-axo pid=,ppid=,comm=") awk -F'\t' '{ print $1, $2, $3 }' "$FM_FAKE_PS" ;;
  "-o comm= -p "*) awk -F'\t' -v p="${4}" '$1 == p { print $3; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  "-ww -o args= -p "*) awk -F'\t' -v p="${5}" '$1 == p { print $4; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  *) exec /bin/ps "$@" ;;
esac
SH
  cat > "$FB/lsof" <<'SH'
#!/usr/bin/env bash
awk -v ps=",${*: -1}," '/^p/ { on = index(ps, "," substr($0, 2) ",") } on' "$FM_FAKE_LSOF"
SH
  chmod +x "$FB/ps" "$FB/lsof"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state orca term-a' "$ROOT" )
  assert_equals unverified "$out" "a non-shell child must keep the endpoint unverified"
  pass "fm_backend_agent_state: any non-shell child in the Orca-host tree stays unverified"
}

# Linux names the Orca terminal host orca-agents; that tree must still prove idle.
test_agent_state_unlisted_linux_orca_agents_host_reads_dead() {
  local out
  orca_case unlisted-linux-host
  orca_probe_responses 1 none
  printf '{"ok":true,"result":{"terminal":{"worktreePath":"/orca/wt-a","executionHostId":"local"}}}\n' > "$RESP/4.out"
  {
    printf '50\t1\torca-agents\t/usr/lib/orca-agents\n'
    printf '51\t50\tlogin\tlogin -fp me\n'
    printf '52\t51\tzsh\t-zsh\n'
  } > "$CASE_DIR/ps"
  printf 'p51\nn/orca/wt-a\np52\nn/orca/wt-a\n' > "$CASE_DIR/lsof"
  cat > "$FB/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-axo pid=,ppid=,comm=") awk -F'\t' '{ print $1, $2, $3 }' "$FM_FAKE_PS" ;;
  "-o comm= -p "*) awk -F'\t' -v p="${4}" '$1 == p { print $3; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  "-ww -o args= -p "*) awk -F'\t' -v p="${5}" '$1 == p { print $4; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  *) exec /bin/ps "$@" ;;
esac
SH
  cat > "$FB/lsof" <<'SH'
#!/usr/bin/env bash
awk -v ps=",${*: -1}," '/^p/ { on = index(ps, "," substr($0, 2) ",") } on' "$FM_FAKE_LSOF"
SH
  chmod +x "$FB/ps" "$FB/lsof"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state orca term-a' "$ROOT" )
  assert_equals dead "$out" "a login shell under orca-agents must read dead"
  pass "fm_backend_agent_state: Linux orca-agents host with only a login shell is agent-free"
}

# A non-login shell in the folder tree is not the idle login shell the policy names.
test_agent_state_unlisted_non_login_shell_stays_unverified() {
  local out
  orca_case unlisted-non-login
  orca_probe_responses 1 none
  printf '{"ok":true,"result":{"terminal":{"worktreePath":"/orca/wt-a","executionHostId":"local"}}}\n' > "$RESP/4.out"
  {
    printf '50\t1\tOrca Agents\t/x/Orca Agents.app/Contents/MacOS/Orca Agents\n'
    printf '52\t50\tzsh\tzsh -c sleep 120\n'
  } > "$CASE_DIR/ps"
  printf 'p52\nn/orca/wt-a\n' > "$CASE_DIR/lsof"
  cat > "$FB/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-axo pid=,ppid=,comm=") awk -F'\t' '{ print $1, $2, $3 }' "$FM_FAKE_PS" ;;
  "-o comm= -p "*) awk -F'\t' -v p="${4}" '$1 == p { print $3; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  "-ww -o args= -p "*) awk -F'\t' -v p="${5}" '$1 == p { print $4; f = 1 } END { exit !f }' "$FM_FAKE_PS" ;;
  *) exec /bin/ps "$@" ;;
esac
SH
  cat > "$FB/lsof" <<'SH'
#!/usr/bin/env bash
awk -v ps=",${*: -1}," '/^p/ { on = index(ps, "," substr($0, 2) ",") } on' "$FM_FAKE_LSOF"
SH
  chmod +x "$FB/ps" "$FB/lsof"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_agent_state orca term-a' "$ROOT" )
  assert_equals unverified "$out" "a non-login zsh must not count as an idle login shell"
  pass "fm_backend_agent_state: a non-login shell in the Orca-host tree stays unverified"
}

# Disconnected leftovers cannot prove agent presence.
test_absence_recheck_treats_disconnected_only_listing_as_gone() {
  local out
  orca_case absence-disconnected
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal_handle_stale"}}\n' > "$RESP/1.out"
  cp "$RESP/1.out" "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-a","path":"/orca/wt-a"}}}\n' > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminals":[{"handle":"term_27583cb0-restored","connected":false,"worktreeId":"wt-a"}]}}\n' > "$RESP/4.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_endpoint_absence_recheck term-old wt-a' "$ROOT" )
  assert_equals gone "$out" "a stale handle beside only a disconnected leftover must be gone"
  orca_case absence-connected-unproven
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal_handle_stale"}}\n' > "$RESP/1.out"
  cp "$RESP/1.out" "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-a","path":"/orca/wt-a"}}}\n' > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminals":[{"handle":"term_connected_unproven","connected":true,"worktreeId":"wt-a"}]}}\n' > "$RESP/4.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_endpoint_absence_recheck term-old wt-a' "$ROOT" )
  assert_equals unproven "$out" "a connected unproven pane must keep absence unproven"
  # #7081: the only connected pane is another seat's, whose live agent names a
  # different valid session id. Given the recorded harness and session, that
  # pane cannot hold the seat, so its endpoint is gone; without them it is not.
  local pid
  orca_case absence-other-session
  make_native_resume_agent
  ORCA_TERMINAL_HANDLE=term-other "$CASE_DIR/claude" --resume 33333333-3333-4333-8333-333333333333 &
  pid=$!
  sleep 0.2
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal_handle_stale"}}\n' > "$RESP/1.out"
  cp "$RESP/1.out" "$RESP/2.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-a","path":"%s"}}}\n' "$CASE_DIR" > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminals":[{"handle":"term-other","connected":true,"orphaned":false,"worktreeId":"wt-a","worktreePath":"%s","executionHostId":"local"}]}}\n' "$CASE_DIR" > "$RESP/4.out"
  for n in 1 2 3 4; do cp "$RESP/$n.out" "$RESP/$((n + 4)).out"; done
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_endpoint_absence_recheck term-old wt-a claude 22222222-2222-4222-8222-222222222222' "$ROOT" )
  assert_equals gone "$out" "another seat's pane running a different session must not keep absence unproven"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_endpoint_absence_recheck term-old wt-a' "$ROOT" )
  kill "$pid"; wait "$pid" 2>/dev/null || true
  assert_equals unproven "$out" "without the recorded session a connected pane stays unproven"
  pass "fm_backend_orca_endpoint_absence_recheck: disconnected leftovers and other seats' sessions are not live terminals"
}

# An Orca terminal that has exited is no longer a live endpoint.
test_target_exists_rejects_exited_orca_terminal() {
  local status
  orca_case target-exists-exited
  orca_exited_read > "$RESP/1.out"
  set +e
  PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_target_exists orca term-exited fm-task' "$ROOT"
  status=$?
  set -e
  [ "$status" -ne 0 ] || fail "fm_backend_target_exists should reject an exited Orca terminal"
  orca_case target-exists-running
  orca_running_read > "$RESP/1.out"
  PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_target_exists orca term-live fm-task' "$ROOT" \
    || fail "fm_backend_target_exists should accept a running Orca terminal"
  pass "fm_backend_target_exists: an exited Orca terminal is gone, a running one exists"
}

# fm-crew-state reports a worker Orca sees busy, waiting for input, or gone.
test_crew_state_reports_orca_agent_state() {
  local wt state id out case_name
  for case_name in waiting working exited; do
    id="orcastate${case_name}z9"
    wt="$TMP_ROOT/agent-state-$case_name-wt"
    fm_git_init_commit "$wt"
    state="$TMP_ROOT/agent-state-$case_name-state"; mkdir -p "$state"
    fm_write_meta "$state/$id.meta" \
      "window=fm-$id" "endpoint_task_id=$id" "terminal=term-$case_name" "worktree=$wt" "project=$wt" "harness=claude" "kind=scout" "backend=orca"
    touch "$state/.last-watcher-beat"
    orca_case "crew-state-$case_name"
    case "$case_name" in
      waiting)
        orca_running_read > "$RESP/1.out"
        orca_probe_responses 2 waiting
        ;;
      working)
        orca_running_read > "$RESP/1.out"
        orca_probe_responses 2 working
        printf '{"ok":true,"result":{"terminal":{"source":"screen","tail":["working"]}}}\n' > "$RESP/5.out"
        orca_probe_responses 6 working
        ;;
      exited) orca_exited_read > "$RESP/1.out"; orca_exited_read > "$RESP/2.out" ;;
    esac
    out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
      FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-crew-state.sh" "$id" )
    case "$case_name" in
      waiting) assert_contains "$out" "state: parked · source: pane · waiting for input (orca-native)" "crew-state should report an Orca agent waiting for input" ;;
      working) assert_contains "$out" "state: working · source: pane · harness busy (orca-native)" "crew-state should report an Orca agent Orca lists as working" ;;
      exited) assert_contains "$out" "backend target gone: term-exited" "crew-state should report an exited Orca terminal as gone" ;;
    esac
  done
  pass "fm-crew-state: an Orca worker reads busy, waiting for input, or gone from Orca's own state"
}

test_target_exists_rejects_orca_error_json() {
  local status
  orca_case target-exists-error-json
  printf '{"ok":false,"error":{"code":"terminal_handle_stale","message":"terminal handle stale"}}\n' > "$RESP/1.out"
  set +e
  PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_target_exists orca term-stale fm-task' "$ROOT"
  status=$?
  set -e
  [ "$status" -ne 0 ] || fail "fm_backend_target_exists should reject Orca ok:false read JSON"
  pass "fm_backend_target_exists: Orca ok:false read JSON is not live"
}

test_scout_teardown_removes_orca_worktree_via_helper() {
  local proj wt data state config id out rc neutral
  id="orcateardownz3"
  proj="$TMP_ROOT/teardown-project"
  wt="$TMP_ROOT/teardown-wt"
  data="$TMP_ROOT/teardown-data"
  state="$TMP_ROOT/teardown-state"
  config="$TMP_ROOT/teardown-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  printf 'report\n' > "$data/$id/report.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-teardown" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-teardown::/orca/wt-teardown" \
    "decisions_reviewed=1" "decision_keys="
  orca_case teardown
  printf '{"ok":true,"result":{"worktree":{"id":"wt-teardown::/orca/wt-teardown","path":"%s"}}}\n' "$wt" > "$RESP/1.out"
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/3.out"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  expect_code 0 "$rc" "Orca scout teardown should succeed once report exists"$'\n'"$out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-teardown'$'\x1f''--json' \
    "teardown did not close the recorded Orca terminal"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-teardown::/orca/wt-teardown'$'\x1f''--force'$'\x1f''--json' \
    "teardown did not remove the Orca worktree through orca worktree rm"
  assert_not_contains "$(cat "$LOG")" "--delete-branch" "a scout has no landed-work test, so its branch must stay"
  assert_absent "$state/$id.meta" "teardown should remove task metadata"
  pass "fm-teardown.sh backend=orca: scout report gate then helper-backed worktree removal, branch kept"
}

test_scout_teardown_refuses_orca_id_path_mismatch() {
  local proj wt other_wt data state config id out rc neutral
  id="orcascoutmismatchz5"
  proj="$TMP_ROOT/scout-mismatch-project"
  wt="$TMP_ROOT/scout-mismatch-wt"
  other_wt="$TMP_ROOT/scout-mismatch-other-wt"
  data="$TMP_ROOT/scout-mismatch-data"
  state="$TMP_ROOT/scout-mismatch-state"
  config="$TMP_ROOT/scout-mismatch-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  git -C "$proj" worktree add --quiet -b "fm/$id-other" "$other_wt"
  mkdir -p "$data/$id" "$state" "$config"
  printf 'report\n' > "$data/$id/report.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-scout-mismatch" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-scout-mismatch::/orca/wt-scout-mismatch" \
    "decisions_reviewed=1" "decision_keys="
  orca_case scout-mismatch
  printf '{"ok":true,"result":{"worktree":{"id":"wt-scout-mismatch::/orca/wt-scout-mismatch","path":"%s"}}}\n' "$other_wt" > "$RESP/1.out"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca scout teardown should refuse when id path differs from worktree="
  assert_contains "$out" "not inspected worktree" \
    "mismatched Orca scout worktree path refusal should name the mismatch"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "refused mismatched Orca scout teardown should not close terminals"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    "refused mismatched Orca scout teardown should not remove worktrees"
  assert_present "$state/$id.meta" "refused mismatched scout teardown should preserve metadata"
  pass "fm-teardown.sh backend=orca: scout teardown refuses id/path mismatches"
}

test_teardown_removes_orca_worktree_when_path_missing() {
  local proj wt data state config id out rc neutral
  id="orcamissingpathz7"
  proj="$TMP_ROOT/missing-path-project"
  wt="$TMP_ROOT/missing-path-wt"
  data="$TMP_ROOT/missing-path-data"
  state="$TMP_ROOT/missing-path-state"
  config="$TMP_ROOT/missing-path-config"
  mkdir -p "$data/$id" "$state" "$config"
  printf 'report\n' > "$data/$id/report.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-missing-path" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-missing-path::/orca/wt-missing-path" \
    "decisions_reviewed=1" "decision_keys="
  orca_case missing-path
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  expect_code 0 "$rc" "Orca teardown should release helpers even when the path is absent"$'\n'"$out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-missing-path'$'\x1f''--json' \
    "teardown did not close the recorded Orca terminal when the path was absent"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-missing-path::/orca/wt-missing-path'$'\x1f''--force'$'\x1f''--json' \
    "teardown did not remove the recorded Orca worktree when the path was absent"
  assert_absent "$state/$id.meta" "successful helper cleanup should remove task metadata"
  pass "fm-teardown.sh backend=orca: releases terminal/worktree when path is absent"
}

test_teardown_retires_orca_secondmate_closing_only_its_terminal() {
  local home mate state id out rc
  id="orcasmretirez1"
  home="$TMP_ROOT/retire-home"
  mate="$TMP_ROOT/retire-mate"
  state="$home/state"
  mkdir -p "$state" "$home/data" "$home/config" "$mate/state" "$mate/data" "$mate/config"
  printf '%s\n' "$id" > "$mate/.fm-secondmate-home"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-seat" "worktree=$mate" "project=$mate" "home=$mate" \
    "harness=claude" "kind=secondmate" "mode=secondmate" "yolo=off" "projects=" \
    "backend=orca" "orca_worktree_id=repo-home::$mate"
  orca_case retire-secondmate
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    "$ROOT/bin/fm-teardown.sh" "$id" --force 2>&1 )
  rc=$?
  set -e
  expect_code 0 "$rc" "retiring an Orca secondmate should succeed"$'\n'"$out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-seat'$'\x1f''--json' \
    "retirement did not close the seat's Orca terminal"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    "retirement must never ask Orca to remove the home's project root"
  pass "fm-teardown.sh backend=orca: retiring a secondmate closes its terminal and leaves its home's Orca entry"
}

test_teardown_preserves_metadata_when_orca_remove_error_json() {
  local proj wt data state config id out rc neutral
  id="orcaremoveerrz2"
  proj="$TMP_ROOT/remove-error-project"
  wt="$TMP_ROOT/remove-error-wt"
  data="$TMP_ROOT/remove-error-data"
  state="$TMP_ROOT/remove-error-state"
  config="$TMP_ROOT/remove-error-config"
  mkdir -p "$data/$id" "$state" "$config"
  printf 'report\n' > "$data/$id/report.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-remove-error" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-remove-error::/orca/wt-remove-error" \
    "decisions_reviewed=1" "decision_keys="
  orca_case remove-error-teardown
  printf '{"ok":true,"result":{}}\n' > "$RESP/1.out"
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/2.out"
  printf '{"ok":false,"error":{"code":"worktree_not_removed","message":"worktree not removed"}}\n' > "$RESP/3.out"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca teardown should fail when worktree removal returns ok:false JSON"
  assert_contains "$out" "worktree not removed" "teardown should surface the Orca removal error"
  assert_present "$state/$id.meta" "failed Orca removal should preserve task metadata"
  pass "fm-teardown.sh backend=orca: preserves metadata on remove ok:false JSON"
}

test_scout_teardown_refuses_orca_missing_report_when_path_missing() {
  local proj wt data state config id out rc neutral
  id="orcanoreportz4"
  proj="$TMP_ROOT/missing-report-project"
  wt="$TMP_ROOT/missing-report-wt"
  data="$TMP_ROOT/missing-report-data"
  state="$TMP_ROOT/missing-report-state"
  config="$TMP_ROOT/missing-report-config"
  mkdir -p "$data/$id" "$state" "$config"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-missing-report" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-missing-report::/orca/wt-missing-report"
  orca_case missing-report
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca scout teardown should refuse without a report even when the path is absent"
  assert_contains "$out" "has no report" "Orca scout teardown should explain the missing report"
  [ ! -s "$LOG" ] || fail "refused Orca scout teardown should not close terminals or remove worktrees"
  assert_present "$state/$id.meta" "refused Orca scout teardown should preserve metadata"
  pass "fm-teardown.sh backend=orca: scout report gate precedes pathless helper cleanup"
}

test_ship_teardown_refuses_orca_missing_worktree_path() {
  local proj wt data state config id out rc neutral
  id="orcashipmissingz8"
  proj="$TMP_ROOT/missing-ship-project"
  wt="$TMP_ROOT/missing-ship-wt"
  data="$TMP_ROOT/missing-ship-data"
  state="$TMP_ROOT/missing-ship-state"
  config="$TMP_ROOT/missing-ship-config"
  fm_git_init_commit "$proj"
  mkdir -p "$data/$id" "$state" "$config"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-missing-ship" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=ship" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-missing-ship::/orca/wt-missing-ship"
  orca_case missing-ship-path
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca ship teardown should refuse a missing worktree path"
  assert_contains "$out" "no inspectable git worktree" \
    "Orca ship teardown should explain the fail-closed worktree requirement"
  [ ! -s "$LOG" ] || fail "refused Orca ship teardown should not close terminals or remove worktrees"
  assert_present "$state/$id.meta" "refused Orca ship teardown should preserve metadata"
  pass "fm-teardown.sh backend=orca: ship teardown fails closed when worktree path is missing"
}

test_ship_teardown_removes_orca_worktree_when_id_path_matches() {
  local proj wt data state config id out rc neutral
  id="orcashipmatchz2"
  proj="$TMP_ROOT/ship-match-project"
  wt="$TMP_ROOT/ship-match-wt"
  data="$TMP_ROOT/ship-match-data"
  state="$TMP_ROOT/ship-match-state"
  config="$TMP_ROOT/ship-match-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-ship-match" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-ship-match::/orca/wt-ship-match"
  orca_case ship-match
  printf '{"ok":true,"result":{"worktree":{"id":"wt-ship-match::/orca/wt-ship-match","path":"%s"}}}\n' "$wt" > "$RESP/1.out"
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/3.out"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  expect_code 0 "$rc" "Orca ship teardown should succeed when the id path matches the inspected worktree"$'\n'"$out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''show'$'\x1f''--worktree'$'\x1f''id:wt-ship-match::/orca/wt-ship-match'$'\x1f''--json' \
    "teardown did not resolve the Orca worktree id before removal"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-ship-match'$'\x1f''--json' \
    "teardown did not close the matched Orca terminal"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-ship-match::/orca/wt-ship-match'$'\x1f''--force'$'\x1f''--delete-branch'$'\x1f''--json' \
    "teardown did not remove the matched Orca worktree and its landed branch"
  assert_absent "$state/$id.meta" "successful matched teardown should remove task metadata"
  pass "fm-teardown.sh backend=orca: ship teardown requires a matching Orca id path and deletes a landed branch"
}

# A handle forgotten by Orca is not a surviving endpoint when the complete
# terminal inventory no longer lists it. Exercise the normal landed ship path,
# without --force, so the endpoint proof cannot stand in for landed-work proof.
test_ship_teardown_accepts_orca_terminal_absent_from_inventory() {
  local proj wt data state config id out rc neutral
  id=orcashipgone
  proj="$TMP_ROOT/ship-gone-project"
  wt="$TMP_ROOT/ship-gone-wt"
  data="$TMP_ROOT/ship-gone-data"
  state="$TMP_ROOT/ship-gone-state"
  config="$TMP_ROOT/ship-gone-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-ship-gone" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-ship-gone::$wt"
  orca_case ship-gone
  # Route at the external CLI boundary, rather than coupling the fixture to
  # the number of close confirmation retries.
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf 'orca' >> "$FM_ORCA_LOG"
printf '\x1f%s' "$@" >> "$FM_ORCA_LOG"
printf '\n' >> "$FM_ORCA_LOG"
case "$1 $2" in
  'worktree show') printf '{"ok":true,"result":{"worktree":{"path":"%s"}}}\n' "$FM_ORCA_TEST_WT" ;;
  'terminal close'|'terminal read')
    printf '{"ok":false,"error":{"code":"terminal_handle_stale"}}\n'
    exit 1 ;;
  # A client with paired servers lists its local host in full and omits the
  # paired runtimes; that is still complete for this home's local handle.
  'terminal list') printf '{"ok":true,"result":{"terminals":[{"handle":"term-other"}],"hostScope":{"hostIds":["local"],"omittedHostIds":["runtime:paired-a","runtime:paired-b"]},"totalCount":1,"truncated":false}}\n' ;;
  'worktree rm') printf '{"ok":true,"result":{"removed":true}}\n' ;;
  *) exit 2 ;;
esac
SH
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  printf 'do not discard\n' > "$wt/dirty.txt"
  rc=0
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_TEST_WT="$wt" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 ) || rc=$?
  [ "$rc" -ne 0 ] || fail "gone-terminal evidence must not override dirty-work refusal"
  assert_present "$state/$id.meta" "dirty gone-terminal teardown lost metadata"
  assert_present "$wt/dirty.txt" "dirty gone-terminal teardown discarded work"
  assert_not_contains "$(cat "$LOG")" $'orca\x1fworktree\x1frm' "dirty gone-terminal teardown released the worktree"
  rm "$wt/dirty.txt"
  : > "$LOG"
  rc=0
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_TEST_WT="$wt" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 ) || rc=$?
  expect_code 0 "$rc" "a terminal absent from Orca's inventory should not strand a landed ship"$'\n'"$out"
  assert_contains "$(cat "$LOG")" $'orca\x1fworktree\x1frm' "gone-terminal teardown did not release its worktree"
  assert_contains "$(cat "$LOG")" "--delete-branch" "gone-terminal teardown lost the landed branch decision"
  assert_absent "$state/$id.meta" "gone-terminal teardown kept its metadata"
  pass "fm-teardown.sh backend=orca: a terminal absent from the complete local inventory permits landed cleanup, even with paired servers omitted"
}

# The landed-work test is the only authority on the branch: with work that has
# not landed, a forced teardown discards the worktree but keeps the branch.
test_ship_force_teardown_keeps_an_unlanded_orca_branch() {
  local proj wt data state config id out rc neutral
  id="orcashipforcez4"
  proj="$TMP_ROOT/ship-force-project"
  wt="$TMP_ROOT/ship-force-wt"
  data="$TMP_ROOT/ship-force-data"
  state="$TMP_ROOT/ship-force-state"
  config="$TMP_ROOT/ship-force-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  printf 'unlanded\n' > "$wt/unlanded.txt"
  git -C "$wt" add unlanded.txt
  git -C "$wt" -c user.name=fm-test -c user.email=fm-test@example.invalid commit -q -m unlanded
  mkdir -p "$data/$id" "$state" "$config"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-ship-force" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-ship-force::/orca/wt-ship-force"
  neutral=$(neutral_fm_root "$TMP_ROOT/ship-force-neutral")
  orca_case ship-force-unforced
  printf '{"ok":true,"result":{"worktree":{"id":"wt-ship-force::/orca/wt-ship-force","path":"%s"}}}\n' "$wt" > "$RESP/1.out"
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca ship teardown should refuse unlanded work without --force"
  assert_contains "$out" "has work not yet merged" "unforced teardown should refuse on the landed-work test"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' "refused unlanded teardown removed the worktree"
  orca_case ship-force
  printf '{"ok":true,"result":{"worktree":{"id":"wt-ship-force::/orca/wt-ship-force","path":"%s"}}}\n' "$wt" > "$RESP/1.out"
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/3.out"
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" --force 2>&1 )
  rc=$?
  set -e
  expect_code 0 "$rc" "forced Orca ship teardown should succeed"$'\n'"$out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-ship-force::/orca/wt-ship-force'$'\x1f''--force'$'\x1f''--json' \
    "forced teardown did not remove the Orca worktree"
  assert_not_contains "$(cat "$LOG")" "--delete-branch" "forced teardown asked Orca to delete an unlanded branch"
  git -C "$proj" rev-parse --verify -q "refs/heads/fm/$id" >/dev/null \
    || fail "forced teardown deleted the unlanded task branch itself"
  assert_absent "$state/$id.meta" "forced teardown should remove task metadata"
  pass "fm-teardown.sh --force backend=orca: discards the worktree but keeps a branch whose work has not landed"
}

# A close the re-read cannot confirm stops cleanup before the worktree goes,
# keeping the record that names the terminal.
test_ship_teardown_stops_when_the_orca_close_fails() {
  local proj wt data state config id out rc neutral n
  id="orcashipclosefailz3"
  proj="$TMP_ROOT/ship-close-fail-project"
  wt="$TMP_ROOT/ship-close-fail-wt"
  data="$TMP_ROOT/ship-close-fail-data"
  state="$TMP_ROOT/ship-close-fail-state"
  config="$TMP_ROOT/ship-close-fail-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-ship-close-fail" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-ship-close-fail::/orca/wt-ship-close-fail"
  orca_case ship-close-fail
  printf '{"ok":true,"result":{"worktree":{"id":"wt-ship-close-fail::/orca/wt-ship-close-fail","path":"%s"}}}\n' "$wt" > "$RESP/1.out"
  for n in 3 4 5 6 7 8 9 10 11 12; do
    printf '{"ok":true,"result":{"terminal":{"status":"running"}}}\n' > "$RESP/$n.out"
  done
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca teardown completed although the terminal was still running after its close"
  assert_contains "$out" "Orca terminal term-ship-close-fail did not close" "teardown did not report the failed close"
  assert_contains "$out" "could not be closed" "teardown did not stop through the endpoint close refusal"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' "teardown removed the worktree after a failed close"
  assert_present "$state/$id.meta" "a failed close must keep the record naming the terminal"
  pass "fm-teardown.sh backend=orca: stops and reports when the terminal close does not take"
}

test_ship_teardown_refuses_orca_unresolvable_worktree_id() {
  local proj wt data state config id out rc neutral
  id="orcashipunresolvedz1"
  proj="$TMP_ROOT/ship-unresolved-project"
  wt="$TMP_ROOT/ship-unresolved-wt"
  data="$TMP_ROOT/ship-unresolved-data"
  state="$TMP_ROOT/ship-unresolved-state"
  config="$TMP_ROOT/ship-unresolved-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-ship-unresolved" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-ship-unresolved::/orca/wt-ship-unresolved"
  orca_case ship-unresolved
  printf '1\n' > "$RESP/1.exit"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca ship teardown should refuse when the worktree id cannot be resolved"
  assert_contains "$out" "cannot resolve Orca worktree id wt-ship-unresolved::/orca/wt-ship-unresolved" \
    "unresolvable Orca worktree id refusal should explain the fail-closed check"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''show'$'\x1f''--worktree'$'\x1f''id:wt-ship-unresolved::/orca/wt-ship-unresolved'$'\x1f''--json' \
    "teardown did not attempt to resolve the Orca worktree id"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "refused unresolved Orca ship teardown should not close terminals"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    "refused unresolved Orca ship teardown should not remove worktrees"
  assert_present "$state/$id.meta" "refused unresolved Orca ship teardown should preserve metadata"
  pass "fm-teardown.sh backend=orca: ship teardown fails closed when id resolution fails"
}

test_ship_teardown_refuses_orca_id_path_mismatch() {
  local proj wt other_wt data state config id out rc neutral
  id="orcashipmismatchz9"
  proj="$TMP_ROOT/ship-mismatch-project"
  wt="$TMP_ROOT/ship-mismatch-wt"
  other_wt="$TMP_ROOT/ship-mismatch-other-wt"
  data="$TMP_ROOT/ship-mismatch-data"
  state="$TMP_ROOT/ship-mismatch-state"
  config="$TMP_ROOT/ship-mismatch-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  git -C "$proj" worktree add --quiet -b "fm/$id-other" "$other_wt"
  mkdir -p "$data/$id" "$state" "$config"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-ship-mismatch" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-ship-mismatch::/orca/wt-ship-mismatch"
  orca_case ship-mismatch
  printf '{"ok":true,"result":{"worktree":{"id":"wt-ship-mismatch::/orca/wt-ship-mismatch","path":"%s"}}}\n' "$other_wt" > "$RESP/1.out"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca ship teardown should refuse when the id path differs from worktree="
  assert_contains "$out" "not inspected worktree" \
    "mismatched Orca worktree path refusal should name the mismatch"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''show'$'\x1f''--worktree'$'\x1f''id:wt-ship-mismatch::/orca/wt-ship-mismatch'$'\x1f''--json' \
    "teardown did not resolve the mismatched Orca worktree id"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "refused mismatched Orca ship teardown should not close terminals"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    "refused mismatched Orca ship teardown should not remove worktrees"
  assert_present "$state/$id.meta" "refused mismatched Orca ship teardown should preserve metadata"
  pass "fm-teardown.sh backend=orca: ship teardown refuses id/path mismatches"
}

test_teardown_refuses_orca_missing_worktree_id() {
  local proj wt data state config id out rc neutral
  id="orcamissingidz5"
  proj="$TMP_ROOT/missing-id-project"
  wt="$TMP_ROOT/missing-id-wt"
  data="$TMP_ROOT/missing-id-data"
  state="$TMP_ROOT/missing-id-state"
  config="$TMP_ROOT/missing-id-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  printf 'report\n' > "$data/$id/report.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "terminal=term-missing-id" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" "backend=orca" \
    "decisions_reviewed=1" "decision_keys="
  orca_case missing-id
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca teardown should refuse missing orca_worktree_id"
  assert_contains "$out" "missing orca_worktree_id" "teardown did not explain the missing Orca worktree id"
  assert_present "$state/$id.meta" "failed teardown must preserve task metadata"
  [ ! -s "$LOG" ] || fail "teardown should fail before closing terminals or removing worktrees without an Orca worktree id"
  pass "fm-teardown.sh backend=orca: refuses missing worktree ids before cleanup"
}

test_teardown_refuses_orca_worktree_without_terminal_handle() {
  local proj wt data state config id out rc neutral
  id="orcanotermz0"
  proj="$TMP_ROOT/no-terminal-project"
  wt="$TMP_ROOT/no-terminal-wt"
  data="$TMP_ROOT/no-terminal-data"
  state="$TMP_ROOT/no-terminal-state"
  config="$TMP_ROOT/no-terminal-config"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$config"
  printf 'report\n' > "$data/$id/report.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-no-terminal::/orca/wt-no-terminal" \
    "decisions_reviewed=1" "decision_keys="
  orca_case no-terminal
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "Orca teardown accepted metadata without a terminal handle"
  assert_contains "$out" "missing terminal" "teardown did not explain the incomplete Orca endpoint"
  [ ! -s "$LOG" ] || fail "teardown dispatched to Orca before rejecting the incomplete endpoint"
  assert_present "$state/$id.meta" "missing-terminal refusal removed task metadata"
  pass "fm-teardown.sh backend=orca: refuses incomplete worktree-only endpoint metadata before runtime dispatch"
}

test_secondmate_force_teardown_removes_orca_child_via_orca() {
  local home subhome childproj childwt child_id neutral out rc
  home="$TMP_ROOT/orca-child-parent"
  subhome="$TMP_ROOT/orca-child-secondmate"
  childproj="$subhome/projects/alpha"
  childwt="$TMP_ROOT/orca-child-worktree"
  child_id="orcachildz6"
  mkdir -p "$home/state" "$home/data" "$subhome/state" "$subhome/projects"
  printf 'domain\n' > "$subhome/.fm-secondmate-home"
  fm_git_worktree "$childproj" "$childwt" "fm/$child_id"
  fm_write_meta "$home/state/domain.meta" \
    "window=firstmate:fm-domain" "worktree=$subhome" "project=$subhome" \
    "harness=echo" "kind=secondmate" "mode=secondmate" "yolo=off" \
    "home=$subhome" "projects=alpha"
  printf '%s\n' "- domain - Orca child cleanup (home: $subhome; scope: orca cleanup; projects: alpha; added 2026-07-03)" \
    > "$home/data/secondmates.md"
  fm_write_meta "$subhome/state/$child_id.meta" \
    "window=fm-$child_id" "endpoint_task_id=$child_id" \
    "terminal=term-child-cleanup" "worktree=$childwt" "project=$childproj" \
    "harness=claude" "kind=ship" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-child-cleanup::/orca/wt-child-cleanup"
  orca_case secondmate-child-cleanup
  printf '{"ok":true,"result":{"worktree":{"id":"wt-child-cleanup::/orca/wt-child-cleanup","path":"%s"}}}\n' "$childwt" > "$RESP/1.out"
  printf '{"ok":true,"result":{"worktree":{"id":"wt-child-cleanup::/orca/wt-child-cleanup","path":"%s"}}}\n' "$childwt" > "$RESP/2.out"
  printf '{"ok":true,"result":{}}\n' > "$RESP/3.out"
  printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n' > "$RESP/4.out"
  printf '{"ok":true,"result":{}}\n' > "$RESP/5.out"
  add_tmux_fake "$FB"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$home" "$ROOT/bin/fm-teardown.sh" domain --force 2>&1 )
  rc=$?
  set -e
  expect_code 0 "$rc" "forced secondmate teardown should remove Orca child work through Orca"$'\n'"$out"
  assert_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f''term-child-cleanup'$'\x1f''--json' \
    "child cleanup did not close the recorded Orca terminal"
  assert_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm'$'\x1f''--worktree'$'\x1f''id:wt-child-cleanup::/orca/wt-child-cleanup'$'\x1f''--force'$'\x1f''--json' \
    "child cleanup did not remove the Orca worktree through orca worktree rm"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close'$'\x1f''--terminal'$'\x1f'"fm-$child_id" \
    "child cleanup closed the stable alias instead of the Orca terminal"
  assert_absent "$home/state/domain.meta" "parent metadata should be removed after forced teardown"
  pass "fm-teardown.sh --force: removes Orca secondmate children through Orca"
}

test_secondmate_force_teardown_refuses_orca_child_id_path_mismatch() {
  local home subhome childproj childwt other_wt child_id neutral out rc
  home="$TMP_ROOT/orca-child-mismatch-parent"
  subhome="$TMP_ROOT/orca-child-mismatch-secondmate"
  childproj="$subhome/projects/alpha"
  childwt="$TMP_ROOT/orca-child-mismatch-worktree"
  other_wt="$TMP_ROOT/orca-child-mismatch-other-worktree"
  child_id="orcachildmismatchz1"
  mkdir -p "$home/state" "$home/data" "$subhome/state" "$subhome/projects"
  printf 'domain\n' > "$subhome/.fm-secondmate-home"
  fm_git_worktree "$childproj" "$childwt" "fm/$child_id"
  git -C "$childproj" worktree add --quiet -b "fm/$child_id-other" "$other_wt"
  fm_write_meta "$home/state/domain.meta" \
    "window=firstmate:fm-domain" "worktree=$subhome" "project=$subhome" \
    "harness=echo" "kind=secondmate" "mode=secondmate" "yolo=off" \
    "home=$subhome" "projects=alpha"
  printf '%s\n' "- domain - Orca child cleanup (home: $subhome; scope: orca cleanup; projects: alpha; added 2026-07-03)" \
    > "$home/data/secondmates.md"
  fm_write_meta "$subhome/state/$child_id.meta" \
    "window=fm-$child_id" "endpoint_task_id=$child_id" \
    "terminal=term-child-mismatch" "worktree=$childwt" "project=$childproj" \
    "harness=claude" "kind=ship" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-child-mismatch::/orca/wt-child-mismatch"
  orca_case secondmate-child-mismatch
  printf '{"ok":true,"result":{"worktree":{"id":"wt-child-mismatch::/orca/wt-child-mismatch","path":"%s"}}}\n' "$other_wt" > "$RESP/1.out"
  add_tmux_fake "$FB"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$home" "$ROOT/bin/fm-teardown.sh" domain --force 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "forced secondmate teardown should refuse mismatched Orca child id/path"
  assert_contains "$out" "not inspected worktree" \
    "mismatched Orca child worktree path refusal should name the mismatch"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''terminal'$'\x1f''close' \
    "refused mismatched Orca child cleanup should not close terminals"
  assert_not_contains "$(cat "$LOG")" $'orca\x1f''worktree'$'\x1f''rm' \
    "refused mismatched Orca child cleanup should not remove worktrees"
  assert_present "$home/state/domain.meta" "refused forced secondmate teardown should preserve parent metadata"
  pass "fm-teardown.sh --force: refuses Orca child id/path mismatches"
}

test_secondmate_force_teardown_refuses_partial_orca_child() {
  local home subhome childproj childwt child_id neutral out rc
  home="$TMP_ROOT/orca-partial-child-parent"
  subhome="$TMP_ROOT/orca-partial-child-secondmate"
  childproj="$subhome/projects/alpha"
  childwt="$TMP_ROOT/orca-partial-child-worktree"
  child_id="orcapartialz9"
  mkdir -p "$home/state" "$home/data" "$subhome/state" "$subhome/projects"
  printf 'domain\n' > "$subhome/.fm-secondmate-home"
  fm_git_worktree "$childproj" "$childwt" "fm/$child_id"
  fm_write_meta "$home/state/domain.meta" \
    "window=firstmate:fm-domain" "worktree=$subhome" "project=$subhome" \
    "harness=echo" "kind=secondmate" "mode=secondmate" "yolo=off" \
    "home=$subhome" "projects=alpha"
  printf '%s\n' "- domain - Orca partial child cleanup (home: $subhome; scope: orca cleanup; projects: alpha; added 2026-07-03)" \
    > "$home/data/secondmates.md"
  fm_write_meta "$subhome/state/$child_id.meta" \
    "window=fm-$child_id" "endpoint_task_id=$child_id" \
    "worktree=$childwt" "project=$childproj" \
    "harness=claude" "kind=ship" "mode=no-mistakes" "yolo=off" \
    "backend=orca" "orca_worktree_id=wt-partial-child::/orca/wt-partial-child"
  orca_case secondmate-partial-child-cleanup
  add_tmux_fake "$FB"
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  set +e
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$home" "$ROOT/bin/fm-teardown.sh" domain --force 2>&1 )
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "forced secondmate teardown accepted a child with no terminal identity"
  assert_contains "$out" "missing terminal" "partial child refusal did not explain the incomplete endpoint"
  [ ! -s "$LOG" ] || fail "partial child refusal dispatched to Orca or tmux"
  assert_present "$home/state/domain.meta" "partial child refusal removed parent metadata"
  assert_present "$subhome/state/$child_id.meta" "partial child refusal removed child metadata"
  pass "fm-teardown.sh --force: refuses partial Orca secondmate children before runtime dispatch"
}

test_dispatcher_sources_orca_and_routes_primitives() {
  local out
  orca_case dispatch
  printf '{"result":{"terminal":{"source":"screen","tail":["via dispatch"]}}}\n' > "$RESP/1.out"
  out=$( PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_validate orca; fm_backend_capture orca term-123 9' "$ROOT" )
  [ "$out" = "via dispatch" ] || fail "dispatcher should route capture to the Orca adapter, got '$out'"
  pass "fm-backend dispatcher: accepts orca and routes capture through bin/backends/orca.sh"
}

test_restore_target_selects_the_recorded_pane_in_the_exact_workspace() {
  local out rc mode rows mounted log home trap_home saved_home saved_state found_note note
  orca_case restore-target
  home="$CASE_DIR/home"
  trap_home="$CASE_DIR/trap-home"
  mkdir -p "$home/state" "$home/data" "$home/config" "$trap_home/state"
  saved_home=${FM_HOME-}
  saved_state=${FM_STATE_OVERRIDE-}
  # Inherited FM_HOME is the trap. If the restore subprocess omits its
  # scratch home, the retained-terminal notice lands here instead of a live
  # fleet inbox.
  export FM_HOME="$trap_home"
  export FM_STATE_OVERRIDE="$trap_home/state"
  mounted='{"handle":"term-restored","worktreeId":"wt-exact","worktreePath":"/seat","executionHostId":"local","connected":true,"orphaned":false}'
  for mode in unique unique-orphan own-with-foreign foreign-only duplicate remote truncated wrong-workspace disconnected; do
    rows=$mounted
    case "$mode" in
      unique-orphan) rows=${mounted/\"orphaned\":false/\"orphaned\":true} ;;
      own-with-foreign) rows="${mounted/term-restored/term-audit},$mounted" ;;
      foreign-only) rows=${mounted/term-restored/term-audit} ;;
      duplicate) rows="$mounted,$mounted" ;;
      remote) rows=${mounted/local/remote} ;;
      wrong-workspace) rows=${mounted/wt-exact/wt-other} ;;
      disconnected) rows=${mounted/\"connected\":true/\"connected\":false} ;;
    esac
    rm -f "$RESP/.count" "$RESP/"*.out
    printf '{"ok":true,"result":{"truncated":%s,"terminals":[%s]}}\n' "$([ "$mode" = truncated ] && echo true || echo false)" "$rows" > "$RESP/1.out"
    if [ "$mode" = unique-orphan ]; then
      printf '{"ok":true,"result":{"focus":{"handle":"term-restored","navigated":true}}}\n' > "$RESP/2.out"
      printf '{"ok":true,"result":{"truncated":false,"terminals":[%s]}}\n' "$mounted" > "$RESP/3.out"
    fi
    : > "$LOG"
    out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_ORCA_RESPONSES="$RESP" \
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
      FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
      bash -c '. "$0/bin/backends/orca.sh"; fm_backend_orca_restore_target wt-exact /seat term-restored' "$ROOT" 2>/dev/null); rc=$?
    log=$(cat "$LOG")
    case "$mode" in
      unique|unique-orphan|own-with-foreign)
        expect_code 0 "$rc" "one restored $mode pane should be reclaimed: $out"
        [ "$out" = term-restored ] || fail "wrong restored handle for $mode: $out"
        ;;
      disconnected)
        expect_code 3 "$rc" "a disconnected recorded pane is gone for restore, not ambiguous: $out"
        ;;
      *)
        [ "$rc" -ne 0 ] || fail "must refuse $mode, got $out"
        ;;
    esac
    if [ "$mode" = unique-orphan ]; then
      assert_contains "$log" $'orca\x1f''terminal'$'\x1f''switch'$'\x1f''--terminal'$'\x1f''term-restored'$'\x1f''--json' \
        "an orphaned connected pane must be remounted through terminal switch"
    else
      assert_not_contains "$log" $'orca\x1f''terminal'$'\x1f''switch' \
        "$mode must not remount a pane"
    fi
  done
  if [ -n "$saved_home" ]; then export FM_HOME="$saved_home"; else unset FM_HOME; fi
  if [ -n "$saved_state" ]; then export FM_STATE_OVERRIDE="$saved_state"; else unset FM_STATE_OVERRIDE; fi
  if find "$trap_home" \( -name '*.note' -o -name '*.msg' \) 2>/dev/null | grep -q .; then
    fail 'retained-terminal notice reached the inherited FM_HOME instead of the scratch home'
  fi
  found_note=0
  for note in "$home"/state/inbox/*.note; do
    [ -f "$note" ] || continue
    grep -q 'Orca seat term-audit in workspace wt-exact retained terminal term-audit' "$note" && found_note=1
  done
  [ "$found_note" -eq 1 ] || fail 'own-with-foreign must record the retained-terminal notice in the scratch home'
  pass 'restore target matches recorded identity and exact local placement despite foreign panes; only its connected orphan is remounted'
}

# A real native process supplies kernel handle/harness/session identity; Orca
# remains the external boundary fixture. No vendor banner proves adoption.
test_secondmate_respawn_finds_its_native_session_beside_a_foreign_pane() {
  local mode home seat state config id sid out rc pid harness session handle recorded
  sid=0a88f8a7-cae5-4d49-b81d-eb86b5c55b8b
  orca_case native-seat-identity
  make_native_resume_agent
  cp "$CASE_DIR/claude" "$CASE_DIR/codex"
  cp "$CASE_DIR/claude" "$CASE_DIR/omp"
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
case "$1 $2" in
  'status --json') printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n' ;;
  'terminal list') printf '{"ok":true,"result":{"terminals":[{"handle":"term-audit","worktreeId":"repo-seat::%s","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false},{"handle":"term-seat","worktreeId":"repo-seat::%s","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}]}}\n' "$RESTORE_WORKSPACE" "$RESTORE_WORKSPACE" "$RESTORE_WORKSPACE" "$RESTORE_WORKSPACE" ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FB/orca"
  for mode in recorded changed wrong-session wrong-harness omp; do
    home="$CASE_DIR/case-$mode/home"; seat="$CASE_DIR/case-$mode/seat"
    state="$home/state"; config="$home/config"; id="seat-$mode"
    mkdir -p "$state" "$config" "$home/data" "$seat/state" "$seat/data"
    printf '%s\n' "$id" > "$seat/.fm-secondmate-home"
    printf 'claude\n' > "$config/secondmate-harness"
    touch "$state/.last-watcher-beat"
    recorded='term-old'; harness=claude; session=$sid; handle='term-seat'
    case "$mode" in
      recorded) recorded='term-seat' ;;
      wrong-session) session=11111111-1111-4111-8111-111111111111 ;;
      wrong-harness) harness=codex ;;
      omp) harness=omp ;;
    esac
    printf '%s\n' "window=fm-$id" "endpoint_task_id=$id" 'backend=orca' 'kind=secondmate' \
      'harness=claude' "home=$seat" "worktree=$seat" "project=$seat" \
      "orca_worktree_id=repo-seat::$seat" "terminal=$recorded" "agent_session_id=$sid" > "$state/$id.meta"
    ORCA_TERMINAL_HANDLE="$handle" "$CASE_DIR/$harness" --resume "$session" >/dev/null 2>&1 &
    pid=$!
    : > "$LOG"
    out=$(HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$FB:$PATH" \
      RESTORE_WORKSPACE="$seat" FM_ORCA_LOG="$LOG" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" \
      FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$config" FM_DATA_OVERRIDE="$home/data" \
      FM_PROJECTS_OVERRIDE="$home/projects" FM_SPAWN_NO_GUARD=1 \
      bash "$ROOT/bin/fm-spawn.sh" "$id" "$seat" --backend orca --secondmate 2>&1); rc=$?
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    case "$mode" in
      recorded|changed)
        expect_code 0 "$rc" "must find the seat by recorded handle or native session ($mode): $out"
        assert_contains "$out" "already-resumed $id" 'must preserve the existing conversation'
        assert_grep 'terminal=term-seat' "$state/$id.meta" 'must bind only the seat pane'
        ;;
      *)
        expect_code 1 "$rc" "foreign $mode must not become the seat: $out"
        if [ "$mode" = wrong-session ]; then
          # Another valid session id places term-seat elsewhere (#7081); the
          # idle term-audit pane still leaves the restore ambiguous.
          assert_contains "$out" 'term-audit' 'refusal must name the remaining unproven pane'
          assert_not_contains "$out" 'unverified agent process' 'another seat is not an unverified agent'
        else
          assert_contains "$out" 'term-seat' 'refusal must name unverified panes'
        fi
        assert_grep 'terminal=term-old' "$state/$id.meta" 'must preserve identity after failed proof'
        ;;
    esac
    if grep -Eq 'terminal (send|switch|create|close)' "$LOG"; then
      fail "native identity reconciliation must not type, replace or close a pane ($mode)"
    fi
  done
  pass 'secondmate respawn finds its exact native session among foreign panes and refuses other harnesses/sessions'
}

if [ -z "${FM_TEST_ONLY:-}" ]; then
  test_secondmate_respawn_finds_its_native_session_beside_a_foreign_pane
  test_spawn_orca_secondmate_opens_terminal_in_home foreign-shell
fi
test_pin_loss_alerts_once_without_changing_orca_placement() {
  local home out rc count store
  orca_case pin-loss
  home="$CASE_DIR/home"
  mkdir -p "$home/state"
  HOME="$home" XDG_CONFIG_HOME="$home/.config" python3 "$ROOT/tests/orca-state-fixture.py" wt-seat pin-tab pin-preserved || fail 'seed pinned profile-store fixture'
  store=$(find "$home" -name profile-state.db -print)
  [ -f "$store" ] || fail 'must seed one isolated profile store'
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
case "$1 $2" in
  'worktree show') python3 - "$FM_PIN_STORE" "${4#id:}" <<'PY'
import json,sqlite3,sys
from pathlib import Path
c=sqlite3.connect(Path(sys.argv[1]).as_uri()+'?mode=ro',uri=True)
row=c.execute('SELECT payload FROM profile_state_document_parts WHERE domain=? AND part_key=?',
              ('worktreeMeta',json.dumps([sys.argv[2]]))).fetchone()
assert row is not None
print(json.dumps({'ok':True,'result':{'worktree':{'id':sys.argv[2],**json.loads(row[0])}}}))
c.close()
PY
    ;;
  'orchestration send') printf '{"ok":true,"result":{"message":{"id":"pin-alert"}}}\n' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FB/orca"
  out=$(PATH="$FB:$PATH" FM_HOME="$home" FM_PIN_STORE="$store" FM_ORCA_LOG="$LOG" \
    HOME="$home" XDG_CONFIG_HOME="$home/.config" bash -c '
      . "$1/bin/backends/orca.sh"
      fm_backend_orca_pin_begin wt-seat seat
      [ "$FM_ORCA_PIN_BEFORE" = true ] || exit 1
      fm_backend_orca_pin_end
      fm_backend_orca_pin_end
      [ ! -d "$FM_HOME/state/inbox" ] || exit 1
      fm_backend_orca_cli worktree show --worktree id:wt-seat --json > "$2/preserved.json" || exit 1
      python3 "$1/tests/orca-state-fixture.py" wt-seat pin-tab pin-lost || exit 1
      fm_backend_orca_pin_end
      fm_backend_orca_pin_end
      fm_backend_orca_cli worktree show --worktree id:wt-seat --json > "$2/lost.json" || exit 1
      fm_backend_orca_cli worktree show --worktree id:wt-john-first --json > "$2/john-first.json"
    ' _ "$ROOT" "$CASE_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "pin loss should raise alerts without mutation: $out"
  python3 - "$CASE_DIR" <<'PY' || fail 'profile-store pin/order snapshots must match the declared states'
import json,sys
from pathlib import Path
p=Path(sys.argv[1])
def worktree(name):
    return json.loads((p/name).read_text())['result']['worktree']
assert worktree('preserved.json') == {'id':'wt-seat','isPinned':True,'sortOrder':20}
assert worktree('lost.json') == {'id':'wt-seat','isPinned':False,'sortOrder':20}
assert worktree('john-first.json') == {'id':'wt-john-first','isPinned':True,'sortOrder':10}
PY
  count=$(find "$home/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')
  [ "$count" = 1 ] || fail "one loss must yield exactly one durable alert, got $count: $out; calls=$(cat "$LOG")"
  [ "$(grep -c 'orchestration send --to bot:firstmate' "$LOG")" = 0 ] || fail "pin loss must not send to bot:firstmate: $(cat "$LOG")"
  assert_not_contains "$(cat "$LOG")" 'worktree set' 'pin checks must not mutate pin/order metadata'
  assert_not_contains "$(cat "$LOG")" 'terminal switch' 'pin checks must not switch focus'
  pass 'profile-store pinned=true snapshots preserve placement/order and alert the supervising home once on loss'
}

test_pin_loss_unusable_parent_leaves_a_retry() {
  local home out
  orca_case pin-loss-unusable-parent
  home="$CASE_DIR/home"
  mkdir -p "$home/state"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s/gone-parent\n' "$home" \
    > "$home/.fm-secondmate-parent"
  out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" bash -c '
    . "$1/bin/backends/orca.sh"
    fm_backend_orca_seat_alert pin wt-seat "TEST lost pin with unusable parent" || true
  ' _ "$ROOT" 2>&1) || fail "unusable-parent pin alert aborted: $out"
  [ "$(find "$home/state/inbox" -maxdepth 1 -name '*.note' 2>/dev/null | wc -l | tr -d ' ')" = 0 ] \
    || fail "unusable parent must not save a child inbox note"
  assert_contains "$(cat "$home/state/.wake-queue")" 'supervising-home inbox note failed' \
    'unusable parent pin loss must leave a durable retry notice'
  pass 'pin loss with an unusable parent leaves a retry notice instead of a silent miss'
}

test_orca_doorbell_requires_a_listed_agent() {
  local out rc mode state rec
  orca_case doorbell-agent-proof
  state="$CASE_DIR/state"
  mkdir -p "$state/t1.inbox/handled"
  rec="$state/t1.inbox/001.msg"
  printf 'please continue\n' > "$rec"
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
case "$1 $2" in
  'terminal read')
    if [ "${FM_RING_COMPOSER:-}" = pending ]; then
      printf '{"ok":true,"result":{"terminal":{"status":"running","source":"screen","tail":["╭─────────────────╮","│ > hello captain │","╰─────────────────╯"]}}}\n'
    else
      printf '{"ok":true,"result":{"terminal":{"status":"running","source":"screen","tail":["shell$"]}}}\n'
    fi ;;
  'terminal show') printf '{"ok":true,"result":{"terminal":{"handle":"term-shell","worktreeId":"wt","executionHostId":"remote","worktreePath":"/seat","tabId":"tab","leafId":"leaf"}}}\n' ;;
  'agent list')
    case "$FM_RING_AGENT" in
      none) printf '{"ok":true,"result":{"agents":[]}}\n' ;;
      unreadable) exit 1 ;;
      *) printf '{"ok":true,"result":{"agents":[{"kind":"terminal","paneKey":"tab:leaf","state":"working"}]}}\n' ;;
    esac ;;
  'orchestration send')
    # Live Orca 1.4.305 from a host-local job worker (no ORCA_TERMINAL_HANDLE):
    # mail fails with no_active_sender_terminal. The doorbell must not depend
    # on that path.
    printf '{"ok":false,"error":{"code":"no_active_sender_terminal","message":"Could not determine the calling terminal"}}\n'
    exit 1 ;;
  'terminal send') printf '{"ok":true,"result":{"accepted":true}}\n' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FB/orca"
  for mode in none unreadable working; do
    : > "$LOG"
    out=$(PATH="$FB:$PATH" FM_RING_AGENT="$mode" FM_ORCA_LOG="$LOG" \
      bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
        . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-shell "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
    if [ "$mode" = working ]; then
      expect_code 0 "$rc" "a listed live agent should receive its doorbell: $out"
      assert_contains "$(cat "$LOG")" 'terminal send --terminal term-shell' 'the live agent must receive the doorbell in its terminal'
      assert_contains "$(cat "$LOG")" '--enter' 'the doorbell must be submitted, not left untyped'
      assert_contains "$(cat "$LOG")" 'Firstmate instruction waiting' 'the doorbell must carry the constant inbox line'
      assert_not_contains "$(cat "$LOG")" 'orchestration send' 'native mail cannot wake a terminal TUI from a job worker'
    else
      expect_code 3 "$rc" "an unproven Orca shell must receive no doorbell ($mode): $out"
      assert_not_contains "$(cat "$LOG")" 'terminal send' 'no input without positive agent presence'
      [ -f "$rec" ] || fail 'a held ring must preserve the durable instruction'
    fi
  done
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_RING_AGENT=working FM_RING_COMPOSER=pending FM_ORCA_LOG="$LOG" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-shell "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  expect_code 1 "$rc" "a pending composer must skip the doorbell: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal send' 'pending composer must not receive a typed doorbell'
  [ -f "$rec" ] || fail 'a composer-blocked ring must preserve the durable instruction'
  pass 'Orca doorbell refuses unlisted or unreadable agents without typing, skips a pending composer, and rings a listed agent through terminal send'
}

test_orca_doorbell_unlisted_local_live_agent_fallback() {
  local out rc state rec seat_dir agy_pid
  orca_case doorbell-unlisted-local
  state="$CASE_DIR/state"
  seat_dir="$CASE_DIR/seat-home"
  mkdir -p "$state/t1.inbox/handled" "$seat_dir"
  rec="$state/t1.inbox/001.msg"
  printf 'please continue\n' > "$rec"

  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
case "$1 $2" in
  'terminal read')
    printf '{"ok":true,"result":{"terminal":{"status":"running","source":"screen","tail":["──────────",">","──────────","? for shortcuts"]}}}\n'
    ;;
  'terminal show')
    local_handle=${4:-term-seat}
    printf '{"ok":true,"result":{"terminal":{"handle":"%s","worktreeId":"wt-seat","executionHostId":"local","worktreePath":"%s","tabId":"tab1","leafId":"leaf1","connected":%s,"writable":%s}}}\n' \
      "$local_handle" "$FM_RING_SEAT" "${FM_RING_CONNECTED:-true}" "${FM_RING_WRITABLE:-true}"
    ;;
  'agent list')
    printf '{"ok":true,"result":{"agents":[]}}\n'
    ;;
  'terminal list')
    if [ "${FM_RING_TWO_TERMS:-0}" = 1 ]; then
      printf '{"ok":true,"result":{"truncated":false,"terminals":[{"handle":"term-seat","worktreeId":"wt-seat","connected":true},{"handle":"term-shell","worktreeId":"wt-seat","connected":true}]}}\n'
    else
      printf '{"ok":true,"result":{"truncated":false,"terminals":[{"handle":"term-seat","worktreeId":"wt-seat","connected":true}]}}\n'
    fi
    ;;
  'terminal send')
    printf '{"ok":true,"result":{"accepted":true}}\n'
    ;;
  *) exit 1 ;;
esac
SH
  cat > "$FB/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-axo pid=,ppid=,comm=") awk -F'\t' '{ print $1, $2, $3 }' "$FM_FAKE_PS" ;;
  "-o stat= -p "*)
    if awk -F'\t' -v p="${4}" '$1 == p { print ($5 != "" ? $5 : "S+"); f = 1 } END { exit !f }' "$FM_FAKE_PS"; then
      exit 0
    fi
    exec /bin/ps "$@"
    ;;
  "-o comm= -p "*)
    if awk -F'\t' -v p="${4}" '$1 == p { print $3; f = 1 } END { exit !f }' "$FM_FAKE_PS"; then
      exit 0
    fi
    exec /bin/ps "$@"
    ;;
  "-ww -o args= -p "*)
    if awk -F'\t' -v p="${5}" '$1 == p { print $4; f = 1 } END { exit !f }' "$FM_FAKE_PS"; then
      exit 0
    fi
    exec /bin/ps "$@"
    ;;
  *) exec /bin/ps "$@" ;;
esac
SH
  cat > "$FB/lsof" <<'SH'
#!/usr/bin/env bash
awk -v ps=",${*: -1}," '/^p/ { on = index(ps, "," substr($0, 2) ",") } on' "$FM_FAKE_LSOF"
SH
  chmod +x "$FB/orca" "$FB/ps" "$FB/lsof"

  # 1. Sole live connected writable local terminal + live Orca-host agy process -> rings.
  {
    printf '50\t1\tOrca Agents\t/x/Orca Agents\tSs\n'
    printf '51\t50\tzsh\t-zsh\tS+\n'
    printf '52\t51\tagy\tagy --model gemini-4-neon-high\tSl+\n'
  } > "$CASE_DIR/ps"
  printf 'p51\nn%s\np52\nn%s\n' "$seat_dir" "$seat_dir" > "$CASE_DIR/lsof"
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  expect_code 0 "$rc" "unlisted sole local Orca terminal with live agy should ring: $out"
  assert_contains "$(cat "$LOG")" 'terminal send --terminal term-seat' 'unlisted live agy must receive doorbell'

  # 1b. Sole local terminal with non-interactive helpers/print invocations -> refuses (rc=3).
  local helper_case helper_comm helper_args
  for helper_case in \
    $'agy\tagy --bg-updater' \
    $'agy\tagy --prompt-interactive=hello --bg-updater' \
    $'agy\tagy --prompt-interactive hello --bg-updater' \
    $'agy\tagy --prompt hello' \
    $'agy\tagy --prompt=hello' \
    $'agy\tagy --print=hello' \
    $'agy\tagy -p hello' \
    $'agy\tagy acp' \
    $'claude\tclaude --print=hello' \
    $'codex\tcodex exec hello' \
    $'codex\tcodex e hello' \
    $'codex\tcodex review' \
    $'codex\tcodex app-server'; do
    helper_comm=${helper_case%%$'\t'*}
    helper_args=${helper_case#*$'\t'}
    {
      printf '50\t1\tOrca Agents\t/x/Orca Agents\tSs\n'
      printf '51\t50\tzsh\t-zsh\tS+\n'
      printf '52\t51\t%s\t%s\tSl\n' "$helper_comm" "$helper_args"
    } > "$CASE_DIR/ps"
    printf 'p51\nn%s\np52\nn%s\n' "$seat_dir" "$seat_dir" > "$CASE_DIR/lsof"
    : > "$LOG"
    out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" \
      FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
      bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
        . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
    expect_code 3 "$rc" "unlisted sole terminal with non-interactive '$helper_args' must refuse: $out"
    assert_not_contains "$(cat "$LOG")" 'terminal send' "non-interactive '$helper_args' must receive no doorbell"
  done

  # 1b2. Interactive agy --prompt-interactive still rings (rc=0), including on
  # non-/proc platforms (macOS) where flattened ps args contain words like "--print".
  for helper_args in 'agy --prompt-interactive hi' 'agy --prompt-interactive mention --print'; do
    {
      printf '50\t1\tOrca Agents\t/x/Orca Agents\tSs\n'
      printf '51\t50\tzsh\t-zsh\tS+\n'
      printf '52\t51\tagy\t%s\tSl+\n' "$helper_args"
    } > "$CASE_DIR/ps"
    printf 'p51\nn%s\np52\nn%s\n' "$seat_dir" "$seat_dir" > "$CASE_DIR/lsof"
    : > "$LOG"
    out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" \
      FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
      bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
        . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
    expect_code 0 "$rc" "interactive '$helper_args' (non-/proc fallback) must still ring: $out"
    assert_contains "$(cat "$LOG")" 'terminal send --terminal term-seat' "interactive '$helper_args' must receive doorbell"
  done

  # 1b3. Bare interactive codex still rings (rc=0) while non-interactive subcommands refused above.
  {
    printf '50\t1\tOrca Agents\t/x/Orca Agents\tSs\n'
    printf '51\t50\tzsh\t-zsh\tS+\n'
    printf '52\t51\tcodex\tcodex --model o3\tSl+\n'
  } > "$CASE_DIR/ps"
  printf 'p51\nn%s\np52\nn%s\n' "$seat_dir" "$seat_dir" > "$CASE_DIR/lsof"
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  expect_code 0 "$rc" "interactive codex must still ring: $out"
  assert_contains "$(cat "$LOG")" 'terminal send --terminal term-seat' 'interactive codex must receive doorbell'

  # 1c. Sole local terminal with a stopped (T) interactive agy -> refuses (rc=3).
  {
    printf '50\t1\tOrca Agents\t/x/Orca Agents\tSs\n'
    printf '51\t50\tzsh\t-zsh\tS+\n'
    printf '52\t51\tagy\tagy --model gemini-4-neon-high\tTl+\n'
  } > "$CASE_DIR/ps"
  printf 'p51\nn%s\np52\nn%s\n' "$seat_dir" "$seat_dir" > "$CASE_DIR/lsof"
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  expect_code 3 "$rc" "unlisted sole terminal with a stopped agy must refuse: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal send' 'stopped agy must receive no doorbell'

  # 2. Sole local terminal with ONLY an idle login shell (no agent) -> refuses (rc=3).
  {
    printf '50\t1\tOrca Agents\t/x/Orca Agents\tSs\n'
    printf '51\t50\tzsh\t-zsh\tS+\n'
  } > "$CASE_DIR/ps"
  printf 'p51\nn%s\n' "$seat_dir" > "$CASE_DIR/lsof"
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  expect_code 3 "$rc" "unlisted agent-less local shell must refuse: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal send' 'agent-less shell must receive no doorbell'

  # 3. Two live terminals in the worktree (ambiguous folder fallback) with no exact handle env -> refuses (rc=3).
  {
    printf '50\t1\tOrca Agents\t/x/Orca Agents\tSs\n'
    printf '51\t50\tzsh\t-zsh\tS+\n'
    printf '52\t51\tagy\tagy --model gemini-4-neon-high\tSl+\n'
  } > "$CASE_DIR/ps"
  printf 'p51\nn%s\np52\nn%s\n' "$seat_dir" "$seat_dir" > "$CASE_DIR/lsof"
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" FM_RING_TWO_TERMS=1 \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-shell "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  expect_code 3 "$rc" "ambiguous multi-terminal worktree without handle match must refuse: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal send' 'sibling shell must receive no doorbell'

  # 4. Disconnected or unwritable terminal refuses even with a live agent in folder.
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" FM_RING_WRITABLE=false \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  expect_code 3 "$rc" "unwritable unlisted terminal must refuse: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal send' 'unwritable terminal must receive no doorbell'

  # 5. Exact ORCA_TERMINAL_HANDLE process proof works even with two live terminals,
  #    ringing the exact handle while refusing a SIGSTOP'd copy of the same process.
  ORCA_TERMINAL_HANDLE=term-seat bash -c 'exec -a agy python3 -c "import time; time.sleep(120)"' &
  agy_pid=$!
  sleep 0.1
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" FM_RING_TWO_TERMS=1 \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  expect_code 0 "$rc" "exact ORCA_TERMINAL_HANDLE live agy must ring even with a sibling terminal: $out"
  assert_contains "$(cat "$LOG")" 'terminal send --terminal term-seat' 'exact-handle live agy must receive doorbell'

  kill -STOP "$agy_pid" 2>/dev/null || true
  sleep 0.1
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" FM_RING_TWO_TERMS=1 \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  kill -CONT "$agy_pid" 2>/dev/null || true
  kill "$agy_pid" 2>/dev/null || true
  wait "$agy_pid" 2>/dev/null || true
  expect_code 3 "$rc" "stopped exact-handle agy must refuse: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal send' 'stopped exact-handle agy must receive no doorbell'

  # 6. Real-process exact-handle check for non-interactive print/prompt/codex
  #    flags and interactive prompt text containing a literal "--print" token.
  for helper_args in '--prompt=hello' '--print=hello' '--prompt hello' '--prompt-interactive=hello --bg-updater'; do
    # shellcheck disable=SC2086 # helper_args splits intentionally into CLI args.
    ORCA_TERMINAL_HANDLE=term-seat bash -c 'exec -a agy python3 -c "import time; time.sleep(120)" "$@"' _ $helper_args &
    agy_pid=$!
    sleep 0.1
    : > "$LOG"
    out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" FM_RING_TWO_TERMS=1 \
      FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
      bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
        . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
    kill "$agy_pid" 2>/dev/null || true
    wait "$agy_pid" 2>/dev/null || true
    expect_code 3 "$rc" "exact-handle non-interactive agy $helper_args must refuse: $out"
    assert_not_contains "$(cat "$LOG")" 'terminal send' "exact-handle agy $helper_args must receive no doorbell"
  done

  for helper_args in 'e hello' 'review' 'app-server'; do
    # shellcheck disable=SC2086 # helper_args splits intentionally into CLI args.
    ORCA_TERMINAL_HANDLE=term-seat bash -c 'exec -a codex python3 -c "import time; time.sleep(120)" "$@"' _ $helper_args &
    agy_pid=$!
    sleep 0.1
    : > "$LOG"
    out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" FM_RING_TWO_TERMS=1 \
      FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
      bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
        . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
    kill "$agy_pid" 2>/dev/null || true
    wait "$agy_pid" 2>/dev/null || true
    expect_code 3 "$rc" "exact-handle non-interactive codex $helper_args must refuse: $out"
    assert_not_contains "$(cat "$LOG")" 'terminal send' "exact-handle codex $helper_args must receive no doorbell"
  done

  ORCA_TERMINAL_HANDLE=term-seat bash -c 'exec -a agy python3 -c "import time; time.sleep(120)" --prompt-interactive "mention --print"' &
  agy_pid=$!
  sleep 0.1
  : > "$LOG"
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_RING_SEAT="$seat_dir" FM_RING_TWO_TERMS=1 \
    FM_FAKE_PS="$CASE_DIR/ps" FM_FAKE_LSOF="$CASE_DIR/lsof" \
    bash -c 'unset ORCA_TERMINAL_HANDLE ORCA_ENVIRONMENT
      . "$1/bin/fm-backend.sh"; . "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring orca term-seat "$2"' _ "$ROOT" "$rec" 2>&1); rc=$?
  kill "$agy_pid" 2>/dev/null || true
  wait "$agy_pid" 2>/dev/null || true
  expect_code 0 "$rc" "exact-handle agy --prompt-interactive with literal --print in prompt must still ring: $out"
  assert_contains "$(cat "$LOG")" 'terminal send --terminal term-seat' 'exact-handle interactive agy must receive doorbell'

  pass 'Orca doorbell rings unlisted local live interactive agents via exact handle or sole-terminal proof while refusing shells, helpers, stopped agents, ambiguity, and unwritable terminals'
}

test_close_replaced_terminal_safety_and_exact_handle_state() {
  local ws out rc
  orca_case close-replaced-safety
  ws="$CASE_DIR/seat-ws"
  mkdir -p "$ws"
  cat > "$FB/orca" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_ORCA_LOG"
case "$1 $2" in
  'status --json')
    printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n'
    ;;
  'terminal read')
    if [ "${FM_CR_CLOSED:-0}" = 1 ] || [ -f "$FM_CR_DIR/closed" ]; then
      printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n'
    elif [ "${FM_CR_STATUS:-running}" = exited ]; then
      printf '{"ok":true,"result":{"terminal":{"status":"exited"}}}\n'
    else
      printf '{"ok":true,"result":{"terminal":{"status":"running"}}}\n'
    fi
    ;;
  'terminal show')
    printf '{"ok":true,"result":{"terminal":{"handle":"term_old","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab1","leafId":"leaf1"}}}\n' "$FM_CR_WS" "$FM_CR_WS"
    ;;
  'agent list')
    if [ "${FM_CR_AGENT:-none}" = idle ]; then
      printf '{"ok":true,"result":{"agents":[{"kind":"terminal","paneKey":"tab1:leaf1","state":"done"}]}}\n'
    else
      printf '{"ok":true,"result":{"agents":[]}}\n'
    fi
    ;;
  'terminal list')
    if [ -f "$FM_CR_DIR/closed" ] || [ "${FM_CR_LIST:-sole}" = absent ]; then
      printf '{"ok":true,"result":{"terminals":[{"handle":"term_screens","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab2","leafId":"leaf2"}],"totalCount":1,"truncated":false,"hostScope":{"hostIds":["local"],"omittedHostIds":[]},"visualLayouts":[{"worktreeId":"wt::%s","worktreePath":"%s","root":{"tabs":[{"tabId":"tab2","panes":{"type":"terminal","handle":"term_screens","tabId":"tab2","leafId":"leaf2"}}]}} ]}}\n' "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS"
    elif [ "${FM_CR_LIST:-sole}" = split ]; then
      printf '{"ok":true,"result":{"terminals":[{"handle":"term_old","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab1","leafId":"leaf1"},{"handle":"term_screens","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab1","leafId":"leaf2"}],"totalCount":2,"truncated":false,"hostScope":{"hostIds":["local"],"omittedHostIds":[]},"visualLayouts":[{"worktreeId":"wt::%s","worktreePath":"%s","root":{"tabs":[{"tabId":"tab1","panes":{"type":"split","children":[{"type":"terminal","handle":"term_old","tabId":"tab1","leafId":"leaf1"},{"type":"terminal","handle":"term_screens","tabId":"tab1","leafId":"leaf2"}]}}]}}]}}\n' "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS"
    else
      printf '{"ok":true,"result":{"terminals":[{"handle":"term_old","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab1","leafId":"leaf1"},{"handle":"term_screens","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab2","leafId":"leaf2"}],"totalCount":2,"truncated":false,"hostScope":{"hostIds":["local"],"omittedHostIds":[]},"visualLayouts":[{"worktreeId":"wt::%s","worktreePath":"%s","root":{"tabs":[{"tabId":"tab1","panes":{"type":"terminal","handle":"term_old","tabId":"tab1","leafId":"leaf1"}},{"tabId":"tab2","panes":{"type":"terminal","handle":"term_screens","tabId":"tab2","leafId":"leaf2"}}]}} ]}}\n' "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS" "$FM_CR_WS"
    fi
    ;;
  'terminal close')
    : > "$FM_CR_DIR/closed"
    printf '{"ok":true,"result":{"close":{"handle":"term_old"}}}\n'
    ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FB/orca"
  ln -sf orca "$FB/orca-ide"

  # 1. Refuses if old == new.
  : > "$LOG"
  rc=0
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_CR_DIR="$CASE_DIR" FM_CR_WS="$ws" FM_CR_STATUS=exited \
    bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_close_replaced_terminal term_old "wt::$2" "$2" term_old' _ "$ROOT" "$ws" 2>&1) || rc=$?
  expect_code 1 "$rc" "refuses when old matches replacement: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal close' 'matching handle must not call close'

  # 2. Refuses if old agent is still alive.
  : > "$LOG"
  rc=0
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_CR_DIR="$CASE_DIR" FM_CR_WS="$ws" FM_CR_AGENT=idle \
    bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_close_replaced_terminal term_old "wt::$2" "$2" term_new' _ "$ROOT" "$ws" 2>&1) || rc=$?
  expect_code 1 "$rc" "refuses while old agent is alive: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal close' 'live agent must not be closed'

  # 3. Refuses foreign worktree id.
  : > "$LOG"
  rc=0
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_CR_DIR="$CASE_DIR" FM_CR_WS="$ws" FM_CR_STATUS=exited \
    bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_close_replaced_terminal term_old "wt::foreign" "$2" term_new' _ "$ROOT" "$ws" 2>&1) || rc=$?
  expect_code 1 "$rc" "refuses foreign worktree: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal close' 'foreign worktree must not be closed'

  # 4. Sole tab uses --tab and leaves companion tab untouched.
  : > "$LOG"
  rm -f "$CASE_DIR/closed"
  rc=0
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_CR_DIR="$CASE_DIR" FM_CR_WS="$ws" FM_CR_STATUS=exited FM_CR_LIST=sole \
    bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_close_replaced_terminal term_old "wt::$2" "$2" term_new' _ "$ROOT" "$ws" 2>&1) || rc=$?
  expect_code 0 "$rc" "sole tab closes with --tab: $out"
  assert_contains "$(cat "$LOG")" 'terminal close --terminal term_old --tab --json' 'sole tab close must pass --tab'

  # 5. Split tab closes pane-only (NO --tab).
  : > "$LOG"
  rm -f "$CASE_DIR/closed"
  rc=0
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_CR_DIR="$CASE_DIR" FM_CR_WS="$ws" FM_CR_STATUS=exited FM_CR_LIST=split \
    bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_close_replaced_terminal term_old "wt::$2" "$2" term_new' _ "$ROOT" "$ws" 2>&1) || rc=$?
  expect_code 0 "$rc" "split tab closes pane-only: $out"
  assert_contains "$(cat "$LOG")" 'terminal close --terminal term_old --json' 'split tab close must omit --tab'
  assert_not_contains "$(cat "$LOG")" '--tab' 'split tab close must never pass --tab'

  # 6. Already absent + exited succeeds idempotently without calling close.
  : > "$LOG"
  rm -f "$CASE_DIR/closed"
  rc=0
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_CR_DIR="$CASE_DIR" FM_CR_WS="$ws" FM_CR_STATUS=exited FM_CR_LIST=absent \
    bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_close_replaced_terminal term_old "wt::$2" "$2" term_new' _ "$ROOT" "$ws" 2>&1) || rc=$?
  expect_code 0 "$rc" "already absent exited terminal succeeds idempotently: $out"
  assert_not_contains "$(cat "$LOG")" 'terminal close' 'absent terminal needs no close call'

  # 7. Exact-handle mode never falls back to folder-wide agent attribution.
  rc=0
  out=$(PATH="$FB:$PATH" FM_ORCA_LOG="$LOG" FM_CR_DIR="$CASE_DIR" FM_CR_WS="$ws" FM_CR_STATUS=running FM_CR_AGENT=none \
    bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_local_agent_in() { return 0; }; FM_BACKEND_ORCA_EXACT_HANDLE_ONLY=1 fm_backend_orca_agent_state term_old' _ "$ROOT" 2>&1) || rc=$?
  expect_code 0 "$rc" "exact-handle state probe succeeds: $out"
  [ "$out" = unverified ] || fail "exact-handle mode must ignore folder-wide local_agent_in, got '$out'"

  pass 'fm_backend_orca_close_replaced_terminal enforces provenance, split-tab safety, and exact-handle isolation'
}

if [ -n "${FM_TEST_ONLY:-}" ]; then
  "$FM_TEST_ONLY"
  exit 0
fi
test_pin_loss_alerts_once_without_changing_orca_placement
test_pin_loss_unusable_parent_leaves_a_retry
test_orca_doorbell_requires_a_listed_agent
test_orca_doorbell_unlisted_local_live_agent_fallback
test_restore_target_selects_the_recorded_pane_in_the_exact_workspace
test_capture_reads_terminal_tail_json
test_capture_adds_recorded_history_above_the_screen
test_capture_returns_cleared_screen_rows_with_spaces
test_capture_refuses_reads_not_from_the_drawn_screen
test_visible_capture_reads_the_whole_drawn_screen
test_target_exists_accepts_live_terminal_without_a_rendered_screen
test_composer_state_empty_box_with_elided_footer_gap
test_task_inbox_reads_held_text_above_elided_footer_gap
test_capture_fails_on_orca_error_json
test_runtime_check_accepts_ready_orca_status
test_runtime_check_refuses_unready_orca_status
test_send_text_submit_verifies_empty_composer_after_enter
test_send_text_submit_borderless_claude_confirms
test_composer_state_stale_banner_never_wins
test_composer_state_notes_a_picker_taller_than_the_read
test_send_text_submit_retries_when_composer_stays_pending
test_composer_state_popup_placeholder_fill_is_pending
test_composer_state_bare_shell_prompt_is_unknown
test_send_text_submit_popup_autocomplete_requires_second_enter
test_send_literal_constructs_non_enter_send
test_send_text_submit_reports_send_failed
test_send_helpers_reject_orca_error_json
test_send_key_enter_and_interrupt
test_send_key_refuses_unknown_key
test_composer_honors_native_draft_without_trusting_unrendered_reads
test_send_key_escape_and_composer_keys_are_raw_bytes
test_kill_succeeds_when_the_reread_reports_exited
test_kill_refuses_when_the_close_did_not_take
test_kill_refuses_when_the_orca_cli_is_absent
test_terminal_closed_checks_complete_inventory_for_stale_handles
test_cli_wraps_darwin_bash_launcher
test_cli_wraps_darwin_env_bash_launcher
test_cli_wraps_darwin_shebang_without_final_newline
test_cli_keeps_other_platforms_and_interpreters_direct
test_cli_keeps_darwin_native_executable_direct
test_cli_resolves_orca_ide_and_paired_server_install
test_paired_server_install_beats_a_non_orca_orca_on_path
test_remove_worktree_refuses_empty_id
test_remove_worktree_rejects_orca_error_json
test_remove_worktree_deletes_the_branch_only_when_asked
test_worktree_path_resolves_id
test_dispatcher_sources_orca_and_routes_primitives
test_json_get_ignores_undocumented_terminal_id_shapes
test_worktree_and_terminal_helpers_parse_json
test_new_worktree_terminal_inventory
test_worktree_create_retains_identity_when_path_missing
test_close_foreign_terminals_closes_only_extras_in_that_worktree
test_close_foreign_terminals_refuses_unreadable_list_without_closing
test_spawn_preserves_orca_metadata_when_pathless_worktree_cleanup_fails
test_spawn_writes_orca_metadata_and_launches_harness
test_spawn_writes_orca_metadata_and_launches_harness codex
test_spawn_refuses_implicit_terminal_without_create_identity
test_resume_retains_tabs_without_primary_input_proof
test_failed_resume_preserves_meta_when_the_only_pane_has_no_seat_identity
test_failed_resume_preserves_meta_when_the_only_pane_has_no_seat_identity recorded
test_spawn_retains_an_unproven_companion_in_the_new_worktree
test_spawn_orca_secondmate_opens_terminal_in_home
test_spawn_orca_remote_control_is_seat_only
test_spawn_orca_secondmate_opens_terminal_in_home ambiguous
test_spawn_orca_secondmate_opens_terminal_in_home no-terminals
test_orca_home_entry_matches_the_home_by_identity
test_spawn_orca_secondmate_refuses_a_mismatched_home_entry
test_spawn_refuses_orca_when_runtime_not_ready
test_spawn_refuses_orca_nonisolated_worktree
test_spawn_removes_orca_worktree_when_terminal_create_fails
test_spawn_preserves_orca_metadata_when_abort_cleanup_fails
test_spawn_preserves_orca_metadata_when_abort_cleanup_fails disconnected
test_spawn_preserves_orca_metadata_when_abort_cleanup_fails truncated
test_spawn_preserves_orca_metadata_when_abort_cleanup_fails unreadable
test_spawn_preserves_orca_metadata_when_abort_cleanup_fails persisted
test_spawn_retains_unproven_orca_resources_on_metadata_abort
test_peek_send_and_crew_state_route_through_orca_meta
test_send_explicit_orca_handle_without_meta
test_send_refuses_dead_explicit_orca_handle
test_peek_and_crew_state_fail_closed_on_orca_error_json
test_target_exists_rejects_orca_error_json
test_target_exists_rejects_exited_orca_terminal
test_busy_and_agent_state_read_orca_agent_listing
test_crew_state_reports_orca_agent_state
test_crew_state_keeps_live_orca_terminal_without_a_rendered_screen
test_scout_teardown_removes_orca_worktree_via_helper
test_scout_teardown_refuses_orca_id_path_mismatch
test_teardown_removes_orca_worktree_when_path_missing
test_teardown_retires_orca_secondmate_closing_only_its_terminal
test_teardown_preserves_metadata_when_orca_remove_error_json
test_scout_teardown_refuses_orca_missing_report_when_path_missing
test_ship_teardown_refuses_orca_missing_worktree_path
test_ship_teardown_removes_orca_worktree_when_id_path_matches
test_ship_teardown_accepts_orca_terminal_absent_from_inventory
test_ship_teardown_refuses_orca_unresolvable_worktree_id
test_ship_teardown_refuses_orca_id_path_mismatch
test_teardown_refuses_orca_missing_worktree_id
test_ship_force_teardown_keeps_an_unlanded_orca_branch
test_ship_teardown_stops_when_the_orca_close_fails
test_teardown_refuses_orca_worktree_without_terminal_handle
test_secondmate_force_teardown_removes_orca_child_via_orca
test_secondmate_force_teardown_refuses_orca_child_id_path_mismatch
test_agent_state_unlisted_orca_agent_reads_local_process
test_agent_state_unlisted_orca_other_child_stays_unverified
test_agent_state_unlisted_linux_orca_agents_host_reads_dead
test_agent_state_unlisted_non_login_shell_stays_unverified
test_absence_recheck_treats_disconnected_only_listing_as_gone
test_vacant_restore_reuses_only_a_sole_agentless_seat_pane
test_secondmate_force_teardown_refuses_partial_orca_child
test_close_replaced_terminal_safety_and_exact_handle_state
