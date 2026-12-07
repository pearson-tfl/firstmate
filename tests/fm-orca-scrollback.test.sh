#!/usr/bin/env bash
# bin/fm-orca-scrollback.py: the Orca launch recorder and its rendered history.
# Real pseudo-terminals and a private tmux replay; no Orca runtime.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-orca-scrollback)
REC="$ROOT/bin/fm-orca-scrollback.py"

# on_pty <cols> <rows> <command...>: run the command on a real terminal of that
# size, as an Orca terminal runs the recorder; print its output, exit with its status.
on_pty() {
  python3 - "$@" <<'PY'
import fcntl, os, pty, struct, sys, termios
cols, rows, argv = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3:]
pid, fd = pty.fork()
if pid == 0:
    fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))
    os.execvp(argv[0], argv)
out = b''
while True:
    try:
        data = os.read(fd, 65536)
    except OSError:
        break
    if not data:
        break
    out += data
sys.stdout.buffer.write(out)
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
}

# Rows repainted with a carriage return, erase-line and cursor-up moves, as an
# agent's interface draws them: the accumulated output would hold the
# fragments, the rendered terminal only the final rows.
# shellcheck disable=SC2016 # The recorded shell expands its own script.
PAINT='for i in $(seq 1 60); do printf "\033[1mdraft %02d\033[0m\r\033[Kline-%02d\n" "$i" "$i"; done
printf "stale-a\nstale-b\n\033[2A\033[2Kfixed-a\n\033[2Kfixed-b\n"
printf "a\033[10Cspaced\n"'

test_history_renders_rows_scrolled_above_the_screen() {
  local dir="$TMP_ROOT/render" out rc expected
  command -v tmux >/dev/null 2>&1 || { pass "skipped rendered history (tmux is not installed)"; return 0; }
  out=$(on_pty 80 10 python3 "$REC" record "$dir" /bin/sh -c "$PAINT"); rc=$?
  expect_code 0 "$rc" "the recorded command should succeed: $out"
  assert_contains "$out" 'line-60' "the recorder must relay the command's output to its terminal"
  assert_equals '80 10' "$(cat "$dir/size")" "the recorder must keep the terminal size"
  out=$(python3 "$REC" history "$dir" 30); rc=$?
  expect_code 0 "$rc" "history should replay the recording: $out"
  # 63 output rows plus the cursor row on a 10-row screen: rows 1-54 scrolled above it.
  expected=$(for i in $(seq 25 54); do printf 'line-%02d\n' "$i"; done)
  assert_equals "$expected" "$out" "history must be the rendered rows above the screen, without repaint fragments"
  assert_not_contains "$(python3 "$REC" history "$dir" 200)" draft "repainted fragments must not survive into history"
  out=$(python3 "$REC" history "$dir" 10); rc=$?
  expect_code 0 "$rc" "a request the screen already covers should succeed"
  assert_equals '' "$out" "a request no taller than the screen needs no history"
  pass "fm-orca-scrollback.py: history replays the recording into rendered rows above the screen"
}

# A program on the alternate screen, as Claude Code's fullscreen interface
# draws, leaves no history in any terminal, tmux included, so none is invented.
test_alternate_screen_has_no_history() {
  local dir="$TMP_ROOT/alt" out rc
  command -v tmux >/dev/null 2>&1 || { pass "skipped alternate-screen history (tmux is not installed)"; return 0; }
  # shellcheck disable=SC2016 # The recorded shell expands its own script.
  on_pty 80 10 python3 "$REC" record "$dir" /bin/sh -c 'printf "\033[?1049h\033[H"; for i in $(seq 1 30); do printf "\033[%d;1Halt-%02d" $(( (i - 1) % 10 + 1 )) "$i"; done' >/dev/null
  out=$(python3 "$REC" history "$dir" 50); rc=$?
  expect_code 0 "$rc" "an alternate-screen recording should replay"
  assert_equals '' "$out" "an alternate screen must yield no history rows"
  # Rotation must not lose the switch: later segments replay on the alternate screen too.
  # shellcheck disable=SC2016 # The recorded shell expands its own script.
  FM_ORCA_SCROLLBACK_SEGMENT=2048 on_pty 80 10 python3 "$REC" record "$TMP_ROOT/alt-rotated" /bin/sh -c 'printf "\033[?1049h"; for i in $(seq 1 400); do printf "\033[%d;1Halt-%03d\n" $(( i % 10 + 1 )) "$i"; done' >/dev/null
  [ -f "$TMP_ROOT/alt-rotated/out.1" ] || fail "the alternate-screen recording should have rotated"
  assert_equals '' "$(python3 "$REC" history "$TMP_ROOT/alt-rotated" 50)" "a rotated alternate-screen recording must still yield no history"
  pass "fm-orca-scrollback.py: an alternate-screen program yields no history, as in tmux, across rotation"
}

test_recorder_keeps_the_agent_running_and_bounded() {
  local dir="$TMP_ROOT/bounded" out rc total
  out=$(FM_ORCA_SCROLLBACK_SEGMENT=4096 on_pty 80 24 python3 "$REC" record "$dir" /bin/sh -c 'seq 1 5000; exit 7'); rc=$?
  expect_code 7 "$rc" "the recorder must exit with the command's status"
  assert_contains "$out" 5000 "the whole output must still reach the terminal"
  on_pty 80 24 python3 "$REC" record "$TMP_ROOT/signalled" /bin/sh -c 'kill -TERM $$' >/dev/null; rc=$?
  expect_code 143 "$rc" "a signalled command must exit as a shell reports it"
  # A background process that keeps the terminal open must not keep the recorder.
  out=$(timeout 20 python3 "$REC" record "$TMP_ROOT/lingering" /bin/sh -c 'sleep 60 & echo started' </dev/null); rc=$?
  expect_code 0 "$rc" "the recorder must return once its command ends, even with the terminal still held"
  [ -f "$dir/out.1" ] || fail "a full segment must rotate to out.1"
  total=$(( $(wc -c < "$dir/out.0") + $(wc -c < "$dir/out.1") ))
  [ "$total" -le 8192 ] || fail "the recording must keep at most two segments, holds $total bytes"
  [ "$(stat -c '%a' "$dir" 2>/dev/null || stat -f '%Lp' "$dir")" = 700 ] || fail "the recording folder must be private"
  printf 'x\n' > "$TMP_ROOT/not-a-dir"
  out=$(on_pty 80 24 python3 "$REC" record "$TMP_ROOT/not-a-dir/rec" /bin/sh -c 'echo still-ran'); rc=$?
  expect_code 0 "$rc" "an unwritable recording must not stop the command"
  assert_contains "$out" still-ran "an unwritable recording must still relay the command"
  out=$(python3 "$REC" history "$TMP_ROOT/not-a-dir/rec" 50); rc=$?
  expect_code 1 "$rc" "history without a recording must refuse"
  pass "fm-orca-scrollback.py: the agent outlives a failed log, keeps its status, and the log stays bounded"
}

test_history_renders_rows_scrolled_above_the_screen
test_alternate_screen_has_no_history
test_recorder_keeps_the_agent_running_and_bounded
