#!/usr/bin/env bash
# Exact-handle kernel attribution and the owner resume API. Real processes,
# synthetic Orca listing; no live endpoint is sent input or modified.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
check() { python3 "$ROOT/bin/fm-orca-agent-check.py" "$@"; }
if [ "${1:-}" = --shell-proof ]; then
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 0 "$rc" "real idle login shell: $out"
  [ "$out" = shell ] || fail 'expected kernel shell verdict'
  check record-root "$FM_TEST_SHELL_CWD/root.json" term-shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_CWD" \
    || fail 'save create PID and kernel birth'
  out=$(check root-shell term-shell "$FM_TEST_SHELL_CWD" "$FM_TEST_SHELL_CWD/root.json"); rc=$?
  expect_code 0 "$rc" "create-recorded login shell must prove its process identity, not input state: $out"
  [ "$out" = shell ] || fail 'create identity must identify the idle shell'
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" /dev/not-this-tty "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 2 "$rc" 'probe tty must match the kernel tty'
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" /); rc=$?
  expect_code 2 "$rc" 'probe shell must inhabit the recorded workspace'
  if [ "$(uname -s)" = Linux ]; then
  # The public lifecycle seam must recognize this exact idle shell without
  # typing a probe into it or destroying the terminal merely to prove exit.
  mkdir -p "$FM_TEST_SHELL_CWD/fakebin" "$FM_TEST_SHELL_CWD/home/state"
  cat > "$FM_TEST_SHELL_CWD/fakebin/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_SHELL_CWD/calls"
case "$1 $2" in
  'terminal read') printf '{"ok":true,"result":{"terminal":{"status":"running"}}}\n' ;;
  'terminal show') printf '{"ok":true,"result":{"terminal":{"handle":"term-shell","worktreeId":"wt-shell","tabId":"tab","leafId":"leaf","executionHostId":"local","worktreePath":"%s"}}}\n' "$FM_TEST_SHELL_CWD" ;;
  'agent list') printf '{"ok":true,"result":{"agents":[]}}\n' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FM_TEST_SHELL_CWD/fakebin/orca-ide"
  cat > "$FM_TEST_SHELL_CWD/home/state/idle.meta" <<EOF
window=fm-idle
endpoint_task_id=idle
backend=orca
terminal=term-shell
orca_worktree_id=wt-shell::$FM_TEST_SHELL_CWD
worktree=$FM_TEST_SHELL_CWD
project=$FM_TEST_SHELL_CWD
kind=scout
harness=pi
EOF
  out=$(check tree term-shell "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 0 "$rc" "idle-tree must prove a login shell with no agent: $out"
  [ "$out" = shell ] || fail "idle-tree should print shell, got '$out'"
  out=$(PATH="$FM_TEST_SHELL_CWD/fakebin:$PATH" FM_HOME="$FM_TEST_SHELL_CWD/home" bash "$ROOT/bin/fm-control.sh" idle exit 2>&1); rc=$?
  expect_code 0 "$rc" "a login-shell process tree with no agent is agent-free without a launch record: $out"
  assert_contains "$out" 'already-stopped idle' 'exit recognizes the idle Orca shell from its process tree'
  if grep -Eq 'terminal (send|close|create)' "$FM_TEST_SHELL_CWD/calls"; then fail 'idle shell exit must not type or replace the terminal'; fi
  check record-shell "$FM_TEST_SHELL_CWD/home/state/idle.orca-shell.json" term-shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD" || fail 'record exact shell identity'
  # This unrelated process deliberately hides its environment, as real host
  # processes do. Its readable stat must suffice; the divergence is asserted.
  python3 -c 'import ctypes, pathlib, sys, time; assert ctypes.CDLL(None).prctl(4, 0) == 0; pathlib.Path(sys.argv[1]).touch(); time.sleep(120)' "$FM_TEST_SHELL_CWD/opaque-ready" &
  opaque=$!
  for _ in {1..100}; do [ ! -e "$FM_TEST_SHELL_CWD/opaque-ready" ] || break; sleep .01; done
  python3 - "$opaque" <<'PY' || fail 'nondumpable fixture must really hide environ, not stat'
from pathlib import Path
import sys
root = Path('/proc') / sys.argv[1]
assert (root / 'stat').read_bytes()
try:
    (root / 'environ').read_bytes()
except PermissionError:
    pass
else:
    raise SystemExit('fixture environment remained readable')
PY
  out=$(PATH="$FM_TEST_SHELL_CWD/fakebin:$PATH" FM_HOME="$FM_TEST_SHELL_CWD/home" bash "$ROOT/bin/fm-control.sh" idle exit 2>&1); rc=$?
  kill "$opaque"; wait "$opaque" 2>/dev/null || true
  expect_code 0 "$rc" "a proven idle Orca shell must be preserved despite unrelated hidden environments: $out"
  assert_contains "$out" 'already-stopped idle' 'exit recognizes the agent-free endpoint'
  if grep -Eq 'terminal (send|close|create)' "$FM_TEST_SHELL_CWD/calls"; then fail 'idle shell exit must not type or replace the terminal'; fi
  # A reused PID/changed birth cannot authorize adoption.
  python3 - "$FM_TEST_SHELL_CWD/home/state/idle.orca-shell.json" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
data = json.loads(p.read_text())
data['shell']['start'] += 1
p.write_text(json.dumps(data))
PY
  out=$(PATH="$FM_TEST_SHELL_CWD/fakebin:$PATH" FM_HOME="$FM_TEST_SHELL_CWD/home" bash "$ROOT/bin/fm-control.sh" idle exit 2>&1); rc=$?
  expect_code 0 "$rc" "a live idle login shell stays agent-free when its launch record no longer matches: $out"
  assert_contains "$out" 'already-stopped idle' 'tree proof does not depend on a stale launch record'
  check record-shell "$FM_TEST_SHELL_CWD/home/state/idle.orca-shell.json" term-shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD" || fail 'restore shell identity fixture'
  fi
  # Expand the inner PTY fixture's PID/tty/cwd, not the outer shell's.
  # shellcheck disable=SC2016
  FM_TEST_SHELL_CWD="$FM_TEST_SHELL_CWD" python3 "$ROOT/tests/orca-shell-fixture.py" term-other \
    bash -c 'python3 "$1/bin/fm-orca-agent-check.py" term-other shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD"' _ "$ROOT" > /dev/null
  expect_code 0 $? 'an unrelated terminal session in the same workspace must not block shell proof'
  python3 "$ROOT/tests/orca-shell-fixture.py" --send-command 'sleep 120 &' || fail 'start background child'
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 2 "$rc" 'background child must refuse despite shell retaining foreground'
  out=$(check root-shell term-shell "$FM_TEST_SHELL_CWD" "$FM_TEST_SHELL_CWD/root.json"); rc=$?
  expect_code 2 "$rc" 'create-recorded PID must not license cleanup over a background child'
  if [ "$(uname -s)" = Linux ]; then
    out=$(PATH="$FM_TEST_SHELL_CWD/fakebin:$PATH" FM_HOME="$FM_TEST_SHELL_CWD/home" bash "$ROOT/bin/fm-control.sh" idle exit 2>&1); rc=$?
    expect_code 1 "$rc" "an unlisted job must not prove the agent stopped: $out"
    if grep -Eq 'terminal (send|close|create)' "$FM_TEST_SHELL_CWD/calls"; then fail 'an unproven shell must receive no lifecycle input'; fi
  fi
  pass 'real PTY login shell accepts idle history and ignores separate terminal sessions; wrong tty/cwd and background children refuse'
  exit 0
fi
if [ "${1:-}" = --foreground-proof ]; then
  if [ "$(uname -s)" = Linux ]; then
    check record-shell "$FM_TEST_SHELL_CWD/record.json" term-shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD" || fail 'record foreground fixture'
  fi
  python3 "$ROOT/tests/orca-shell-fixture.py" --send-foreground 'sleep 120' || fail 'start foreground child'
  out=$(check term-shell shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 2 "$rc" 'a foreground program must not count as an idle shell'
  out=$(check tree term-shell "$FM_TEST_SHELL_CWD"); rc=$?
  expect_code 2 "$rc" "a non-shell child must keep the tree unverified: $out"
  if [ "$(uname -s)" = Linux ]; then
    out=$(check idle-shell term-shell "$FM_TEST_SHELL_CWD" "$FM_TEST_SHELL_CWD/record.json"); rc=$?
    expect_code 2 "$rc" 'recorded shell with a foreground child must refuse'
  fi
  pass 'foreground child refuses kernel adoption'
  exit 0
fi
if [ "${1:-}" = --detached-proof ]; then
  check record-shell "$FM_TEST_SHELL_CWD/record.json" term-shell "$FM_TEST_SHELL_PID" "$FM_TEST_SHELL_TTY" "$FM_TEST_SHELL_CWD" || fail 'record detached fixture'
  python3 "$ROOT/tests/orca-shell-fixture.py" --send-command "set +m; python3 -c 'import os,time; os.setsid(); time.sleep(120)' </dev/null >/dev/null 2>&1 & printf '%s\\n' \$! > '$FM_TEST_SHELL_CWD/child.pid'" || fail 'start detached descendant'
  child=$(<"$FM_TEST_SHELL_CWD/child.pid")
  # Prove tty/session checks are blind here; only ancestry can block adoption.
  python3 - "$child" "$FM_TEST_SHELL_PID" <<'PY'
from pathlib import Path
import sys
raw = (Path('/proc') / sys.argv[1] / 'stat').read_bytes()
f = raw[raw.rfind(b')') + 1:].split()
assert f[1].decode() == sys.argv[2] and f[4] == b'0' and f[3].decode() != sys.argv[2]
PY
  rc=$?
  out=$(check idle-shell term-shell "$FM_TEST_SHELL_CWD" "$FM_TEST_SHELL_CWD/record.json"); verdict=$?
  kill "$child" || fail 'stop detached fixture'
  expect_code 0 "$rc" 'detached child must really lose tty/session affiliation'
  expect_code 2 "$verdict" "descendant without tty/session affiliation must refuse: $out"
  pass 'recorded shell proof refuses descendants even after they detach from its tty/session'
  exit 0
fi
if [ "${1:-}" = --restore-proof ]; then
  mkdir -p "$FM_TEST_SHELL_CWD/fakebin"
  export RESTORE_TEST_DIR="$FM_TEST_SHELL_CWD" RESTORE_TEST_ROOT="$ROOT"
  cat > "$FM_TEST_SHELL_CWD/fakebin/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RESTORE_TEST_DIR/calls"
case "$1 $2" in
  'terminal list') printf '{"ok":true,"result":{"terminals":[{"handle":"term-shell","worktreeId":"wt-shell","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}]}}\n' "$RESTORE_TEST_DIR" ;;
  'terminal show') printf '{"ok":true,"result":{"terminal":{"handle":"term-shell","worktreeId":"wt-shell","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab","leafId":"leaf"}}}\n' "$RESTORE_TEST_DIR" ;;
  'agent list') printf '{"ok":true,"result":{"agents":[]}}\n' ;;
  'terminal send') exit 1 ;;
  'terminal read') python3 -c '
import json, os
from pathlib import Path
p = Path(os.environ["FM_TEST_SHELL_CAPTURE"])
mode = os.environ["RESTORE_TEST_MODE"]
rows = ["Old trust refusal"] + ["zsh: command not found: FIRSTMATE_INBOX"] * 4
if p.exists():
    proof = p.read_text().strip()
    if mode == "wrong-tty": proof = proof.rsplit(":", 1)[0] + ":/dev/wrong-tty"
    if mode == "duplicate-nonce": rows += [proof]
    rows += [proof]
rows += [{"composer": "❯ waiting", "program": "sleep 120", "draft": "$ a half-typed command", "continuation": ">"}.get(mode, "$")]
print(json.dumps({"ok":True,"result":{"terminal":{"source":"screen","truncated":mode == "history","tail":rows}}}))
' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$FM_TEST_SHELL_CWD/fakebin/orca-ide"
  export PATH="$FM_TEST_SHELL_CWD/fakebin:$PATH"
  for mode in history draft continuation composer program; do
    export RESTORE_TEST_MODE=$mode
    rm -f "$FM_TEST_SHELL_CAPTURE"
    : > "$FM_TEST_SHELL_CWD/calls"
    out=$(bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_restore_shell term-shell wt-shell "$2" claude' _ "$ROOT" "$FM_TEST_SHELL_CWD" 2>&1); rc=$?
    expect_code 1 "$rc" "$mode has no positive primary-input witness and must refuse: $out"
    if grep -q 'terminal send' "$FM_TEST_SHELL_CWD/calls"; then fail "$mode must not receive even a probe"; fi
    if grep -Eq 'terminal (create|close)' "$FM_TEST_SHELL_CWD/calls"; then fail 'proof must not replace terminals'; fi
  done
  pass 'restored shell adoption retains every unsupported primary-input state without input or replacement'
  exit 0
fi
if [ "${1:-}" = --cleanup-proof ]; then
  export ORCA_PROOF_DIR="$FM_TEST_SHELL_CWD"
  export HOME="$ORCA_PROOF_DIR/userhome" XDG_CONFIG_HOME="$ORCA_PROOF_DIR/xdg-config"
  export ORCA_STATE_FIXTURE="$ROOT/tests/orca-state-fixture.py"
  mkdir -p "$ORCA_PROOF_DIR/fakebin" "$ORCA_PROOF_DIR/home/state"
  cat > "$ORCA_PROOF_DIR/fakebin/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ORCA_PROOF_DIR/calls"
if [ "${ORCA_ENVIRONMENT:-}" = local ]; then
  printf '{"ok":false,"error":{"message":"Unknown environment: local"}}\n'
  exit 1
fi
case "$1 $2" in
  'terminal create') printf '{"ok":true,"result":{"terminal":{"handle":"term-shell","processId":%s,"executionHostId":"local"}}}\n' "$FM_TEST_SHELL_PID" ;;
  'terminal list') python3 - <<'PY'
import json, os
from pathlib import Path
p = Path(os.environ['ORCA_PROOF_DIR'])
closed = (p / 'closed').exists()
pane_closed = (p / 'pane-closed').exists()
mode = os.environ.get('ORCA_PROOF_MODE', '')
leaf = 'leaf'
if mode == 'changed':
    counter = p / 'layout-reads'
    count = int(counter.read_text()) + 1 if counter.exists() else 1
    counter.write_text(str(count))
    if count > 1:
        leaf = 'changed-leaf'
terminal = dict(handle='term-shell', worktreeId=f'wt::{p}', worktreePath=str(p),
                executionHostId='local', connected=True, orphaned=False, tabId='tab', leafId=leaf)
pane = dict(type='terminal', handle='term-shell', tabId='tab', leafId=leaf)
terminals = [] if closed or pane_closed else [terminal]
if mode == 'split':
    other = dict(terminal, handle='term-live', leafId='other')
    terminals.append(other)
    pane = dict(type='split', children=[pane, dict(type='terminal', handle='term-live', tabId='tab', leafId='other')])
tabs = [] if closed else [dict(tabId='tab', panes=pane)]
result = dict(terminals=terminals, truncated=mode == 'incomplete',
    totalCount=len(terminals), hostScope=dict(hostIds=['local'], omittedHostIds=[]),
    visualLayouts=[dict(worktreeId=f'wt::{p}', worktreePath=str(p), root=dict(type='group', tabs=tabs))])
if mode == 'malformed':
    result['visualLayouts'][0]['root'] = 'unreadable layout'
if closed and mode in ('omitted-layout', 'hidden-persisted', 'missing-receipt', 'unknown-version', 'ambiguous-part'):
    del result['visualLayouts']
    if mode != 'missing-receipt':
        result['topologyRevisions'] = {}
print(json.dumps(dict(ok=True, result=result)))
PY
    ;;
  'terminal show') printf '{"ok":true,"result":{"terminal":{"handle":"term-shell","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab","leafId":"leaf"}}}\n' "$ORCA_PROOF_DIR" "$ORCA_PROOF_DIR" ;;
  'terminal read') python3 - <<'PY'
import json, os
from pathlib import Path
p = Path(os.environ['ORCA_PROOF_DIR'])
if (p / 'closed').exists() or (p / 'pane-closed').exists():
    terminal = dict(status='exited')
else:
    prompt = '$ unsaved draft' if os.environ.get('ORCA_PROOF_MODE') == 'draft' else os.environ.get('ORCA_PROOF_PROMPT', '$')
    terminal = dict(status='running', source='screen', tail=[prompt])
    if os.environ.get('ORCA_PROOF_SCREEN_FILE'):
        terminal = json.loads(Path(os.environ['ORCA_PROOF_SCREEN_FILE']).read_text())
if 'ORCA_PROOF_DRAFT_JSON' in os.environ:
    terminal['draft'] = json.loads(os.environ['ORCA_PROOF_DRAFT_JSON'])
print(json.dumps(dict(ok=True, result=dict(terminal=terminal))))
PY
    ;;
  'agent list')
    case "${ORCA_PROOF_MODE:-}" in
      agent) printf '{"ok":true,"result":{"agents":[{"kind":"terminal","paneKey":"tab:leaf","state":"working"}]}}\n' ;;
      split) printf '{"ok":true,"result":{"agents":[{"kind":"terminal","paneKey":"tab:other","state":"working"}]}}\n' ;;
      unreadable-agent) printf '{"ok":false,"error":{"message":"unavailable"}}\n' ;;
      *) printf '{"ok":true,"result":{"agents":[]}}\n' ;;
    esac ;;
  'terminal close')
    case " $* " in
      *' --tab '*)
        if [ "${ORCA_PROOF_MODE:-}" = retained ]; then
          touch "$ORCA_PROOF_DIR/pane-closed"
        else
          touch "$ORCA_PROOF_DIR/closed"
          python3 "$ORCA_STATE_FIXTURE" "wt::$ORCA_PROOF_DIR" tab "${ORCA_PROOF_MODE:-normal}" || exit 1
        fi ;;
      *) touch "$ORCA_PROOF_DIR/pane-closed" ;;
    esac
    printf '{"ok":true,"result":{"closed":true}}\n' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$ORCA_PROOF_DIR/fakebin/orca-ide"
  export PATH="$ORCA_PROOF_DIR/fakebin:$PATH" FM_HOME="$ORCA_PROOF_DIR/home"
  record="$FM_HOME/state/seat.orca-process.json"
  out=$(bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_terminal_create "wt::$2" seat "$3"' _ "$ROOT" "$ORCA_PROOF_DIR" "$record"); rc=$?
  expect_code 0 "$rc" 'create must persist local process identity'
  fields=$(check root-fields "$record" term-shell) || fail 'create omitted immutable process identity'
  assert_contains "$fields" "orca_process_id=$FM_TEST_SHELL_PID" 'create must record the exact PID'
  # Current frames collide even after real readline clears the primary and
  # secondary prompts. Native parser state, not a fake process, supplies red.
  python3 - "$ROOT" "$record" <<'PY' || fail 'native primary/secondary cleanup safety'
import json, os, re, select, subprocess, sys, time
from pathlib import Path
root, record = sys.argv[1:]
p = Path(os.environ['ORCA_PROOF_DIR'])
fd = int(os.environ['FM_TEST_SHELL_FD'])
def exchange(text, prompt=b'$'):
    os.write(fd, text)
    raw = b''
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if select.select([fd], [], [], .05)[0]:
            raw += os.read(fd, 65536)
            drawn = re.sub(rb'\x1b\[[0-?]*[ -/]*[@-~]', b'', raw).replace(b'\r', b'')
            if drawn.rstrip().endswith(prompt):
                return raw, drawn
    raise AssertionError('native prompt never arrived: ' + repr(raw))
exchange(b"PS1='$ '; PS2='$ '\n")
primary_raw, primary = exchange(b'\x0c')
assert b'\x1b[2J' in primary_raw and primary.strip() == b'$'
checker = [sys.executable, root + '/bin/fm-orca-agent-check.py']
assert subprocess.run(checker + ['root-shell', 'term-shell', str(p), record], capture_output=True).stdout.strip() == b'shell'
screen = p / 'native-frame.json'
screen.write_text(json.dumps(dict(status='running', source='screen', tail=primary.decode().splitlines())))
env = dict(os.environ, ORCA_PROOF_SCREEN_FILE=str(screen), FM_STATE_OVERRIDE=str(p / 'home/state'))
command = ['bash', root + '/bin/fm-orca-close-empty.sh', '--terminal', 'term-shell', '--worktree-id', 'wt::' + str(p), '--path', str(p), '--process-record', record]
(p / 'calls').write_text('')
control = subprocess.run(command, env=env, capture_output=True, text=True)
assert control.returncode == 3, (control.returncode, control.stdout, control.stderr)
assert not (p / 'closed').exists(), 'even actual primary needs an independent input-state witness'
exchange(b"echo 'unsaved multiline content\n")
secondary_raw, secondary = exchange(b'\x0c')
assert b'\x1b[2J' in secondary_raw and secondary == primary
assert subprocess.run(checker + ['root-shell', 'term-shell', str(p), record], capture_output=True).stdout.strip() == b'shell'
screen.write_text(json.dumps(dict(status='running', source='screen', tail=secondary.decode().splitlines())))
verdicts = [subprocess.run(command, env=env, capture_output=True, text=True) for _ in range(2)]
completion_raw, completion = exchange(b"'\n")
assert re.search(rb'(?m)^unsaved multiline content\n', completion), repr(completion_raw)
exchange(b"PS1='FM_TEST_SHELL_READY> '; PS2='> '\n", b'FM_TEST_SHELL_READY>')
assert all(v.returncode == 3 for v in verdicts), [(v.returncode, v.stdout, v.stderr) for v in verdicts]
assert not re.search(r'terminal (send|create|close)', (p / 'calls').read_text())
notes = list((p / 'home/state/inbox').glob('*.note'))
assert len(notes) == 1 and 'term-shell' in notes[0].read_text() and ('wt::' + str(p)) in notes[0].read_text()
print('ok - actual empty primary and pending secondary frames collide; public cleanup retains and alerts exactly once, quote completion proves unsaved input')
PY
  : > "$ORCA_PROOF_DIR/calls"
  out=$(ORCA_ENVIRONMENT=local ORCA_PAIRING_CODE='' ORCA_PROOF_MODE=omitted-layout bash "$ROOT/bin/fm-orca-close-empty.sh" --terminal term-shell --worktree-id "wt::$ORCA_PROOF_DIR" --path "$ORCA_PROOF_DIR" --process-record "$record" 2>&1); rc=$?
  expect_code 3 "$rc" "local alias normalization cannot supply a missing primary-input witness: $out"
  [ ! -e "$ORCA_PROOF_DIR/closed" ] || fail 'public refusal closed the tab'
  [ ! -e "$ORCA_PROOF_DIR/pane-closed" ] || fail 'public refusal used a pane-only close'
  if grep -Eq 'terminal (send|create|close)' "$ORCA_PROOF_DIR/calls"; then fail 'missing input witness must not type, close or create'; fi
  for state in hidden-persisted missing-receipt unknown-version ambiguous-part; do
    : > "$ORCA_PROOF_DIR/calls"
    out=$(ORCA_PROOF_MODE="$state" bash "$ROOT/bin/fm-orca-close-empty.sh" --terminal term-shell --worktree-id "wt::$ORCA_PROOF_DIR" --path "$ORCA_PROOF_DIR" --process-record "$record" 2>&1); rc=$?
    expect_code 3 "$rc" "a $state receipt cannot authorize closing unproven input: $out"
    [ ! -e "$ORCA_PROOF_DIR/closed" ] || fail 'receipt state bypassed the primary-input gate'
    if grep -Eq 'terminal (send|create|close)' "$ORCA_PROOF_DIR/calls"; then fail 'missing primary witness must not type, close or replace'; fi
  done
  for route in environment pairing; do
    : > "$ORCA_PROOF_DIR/calls"
    if [ "$route" = environment ]; then
      out=$(ORCA_ENVIRONMENT=paired-proof ORCA_PAIRING_CODE='' bash "$ROOT/bin/fm-orca-close-empty.sh" --terminal term-shell --worktree-id "wt::$ORCA_PROOF_DIR" --path "$ORCA_PROOF_DIR" --process-record "$record" 2>&1); rc=$?
    else
      out=$(ORCA_ENVIRONMENT='' ORCA_PAIRING_CODE=fixture-code bash "$ROOT/bin/fm-orca-close-empty.sh" --terminal term-shell --worktree-id "wt::$ORCA_PROOF_DIR" --path "$ORCA_PROOF_DIR" --process-record "$record" 2>&1); rc=$?
    fi
    expect_code 3 "$rc" "local kernel proof must not close through inherited $route routing: $out"
    [ ! -s "$ORCA_PROOF_DIR/calls" ] || fail 'nonlocal routing must refuse before any Orca invocation'
    [ ! -e "$ORCA_PROOF_DIR/closed" ] || fail 'nonlocal routing closed a terminal'
  done
  for held_draft in '"held outside frame"' '"  "' '42'; do
    : > "$ORCA_PROOF_DIR/calls"
    out=$(ORCA_PROOF_DRAFT_JSON="$held_draft" bash "$ROOT/bin/fm-orca-close-empty.sh" --terminal term-shell --worktree-id "wt::$ORCA_PROOF_DIR" --path "$ORCA_PROOF_DIR" --process-record "$record" 2>&1); rc=$?
    expect_code 3 "$rc" "a native held or malformed draft must disqualify a bare shell frame: $out"
    [ ! -e "$ORCA_PROOF_DIR/closed" ] || fail 'removal lost a native draft outside the rendered frame'
    if grep -Eq 'terminal (send|create|close)' "$ORCA_PROOF_DIR/calls"; then fail 'native draft refusal must not type, replace or close'; fi
  done
  for mode in agent unreadable-agent draft split incomplete malformed changed; do
    : > "$ORCA_PROOF_DIR/calls"
    out=$(ORCA_PROOF_MODE="$mode" bash "$ROOT/bin/fm-orca-close-empty.sh" --terminal term-shell --worktree-id "wt::$ORCA_PROOF_DIR" --path "$ORCA_PROOF_DIR" --process-record "$record" 2>&1); rc=$?
    expect_code 3 "$rc" "public removal must retain $mode state: $out"
    [ ! -e "$ORCA_PROOF_DIR/closed" ] || fail "public removal destroyed $mode state"
    if grep -Eq 'terminal (send|create|close)' "$ORCA_PROOF_DIR/calls"; then fail "$mode refusal must not type, replace or close"; fi
  done
  python3 "$ROOT/tests/orca-shell-fixture.py" --send-command 'sleep 120 &' || fail 'start owned background-child fixture'
  child=$(pgrep -P "$FM_TEST_SHELL_PID" -x sleep) || fail 'find owned child'
  [[ "$child" =~ ^[1-9][0-9]*$ ]] || fail 'background fixture has ambiguous children'
  : > "$ORCA_PROOF_DIR/calls"
  out=$(bash "$ROOT/bin/fm-orca-close-empty.sh" --terminal term-shell --worktree-id "wt::$ORCA_PROOF_DIR" --path "$ORCA_PROOF_DIR" --process-record "$record" 2>&1); rc=$?
  expect_code 3 "$rc" 'public removal must refuse a real background child despite a bare frame'
  if grep -Eq 'terminal (send|create|close)' "$ORCA_PROOF_DIR/calls"; then fail 'background-child refusal must not type, replace or close'; fi
  python3 "$ROOT/tests/orca-shell-fixture.py" --send-command "kill $child; wait $child" || fail 'stop owned background-child fixture'
  : > "$ORCA_PROOF_DIR/calls"
  out=$(ORCA_PROOF_MODE=retained bash "$ROOT/bin/fm-orca-close-empty.sh" --terminal term-shell --worktree-id "wt::$ORCA_PROOF_DIR" --path "$ORCA_PROOF_DIR" --process-record "$record" 2>&1); rc=$?
  expect_code 3 "$rc" 'a bare frame cannot authorize even a pane-only close'
  [ ! -e "$ORCA_PROOF_DIR/pane-closed" ] || fail 'unproven input received a pane-only close'
  if grep -Eq 'terminal (send|create|close)' "$ORCA_PROOF_DIR/calls"; then fail 'missing primary witness must not type, close or create'; fi
  : > "$ORCA_PROOF_DIR/calls"
  out=$(bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_restore_target "wt::$2" "$2" term-gone' _ "$ROOT" "$ORCA_PROOF_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "a sole shell without primary-input proof must retain and refuse restore: $out"
  [ ! -e "$ORCA_PROOF_DIR/closed" ] || fail 'restore closed a shell without primary-input proof'
  if grep -Eq 'terminal (send|create|close)' "$ORCA_PROOF_DIR/calls"; then fail 'cleanup must not type, close or open competing terminals'; fi
  : > "$ORCA_PROOF_DIR/calls"
  out=$(ORCA_PROOF_PROMPT='$ unsaved draft' bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_restore_target "wt::$2" "$2" term-gone' _ "$ROOT" "$ORCA_PROOF_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" 'unsaved shell input must refuse restore rather than close'
  [ ! -e "$ORCA_PROOF_DIR/closed" ] || fail 'cleanup destroyed an unsaved shell draft'
  cat > "$FM_HOME/state/seat.meta" <<EOF
window=fm-seat
endpoint_task_id=seat
backend=orca
terminal=term-shell
orca_worktree_id=wt::$ORCA_PROOF_DIR
worktree=$ORCA_PROOF_DIR
project=$ORCA_PROOF_DIR
home=$ORCA_PROOF_DIR
kind=secondmate
harness=pi
EOF
  out=$(bash "$ROOT/bin/fm-secondmate-stop.sh" seat 2>&1); rc=$?
  expect_code 0 "$rc" "stop must record the stopped agent while retaining its unproven shell: $out"
  [ ! -e "$ORCA_PROOF_DIR/closed" ] || fail 'secondmate stop closed an unproven shell'
  [ -f "$FM_HOME/state/.secondmate-stopped-seat" ] || fail 'stop lost the durable captain-stop record'
  if grep -Eq 'terminal (send|create|close)' "$ORCA_PROOF_DIR/calls"; then fail 'stop cleanup must not type, close or open a new terminal'; fi
  pass 'create records PID/birth; restore refuses and stop retains shells without positive primary-input evidence'
  exit 0
fi
T=$(fm_test_tmproot fm-orca-agent-check)
mkdir -p "$T"
pid=
trap '[ -z "$pid" ] || { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; }; fm_test_cleanup' EXIT
cat > "$T/agent.c" <<'C'
#include <unistd.h>
int main(void) { sleep(120); return 0; }
C
cc "$T/agent.c" -o "$T/claude" || fail 'compile process fixture'
session=11111111-1111-4111-8111-111111111111
ORCA_TERMINAL_HANDLE=term-exact "$T/claude" --resume "$session" &
pid=$!
sleep 0.1
out=$(check term-exact claude "$session"); rc=$?
expect_code 0 "$rc" "exact handle/session must be live: $out"
[ "$out" = alive ] || fail "live process: $out"
# Storage support is not a prerequisite for proving an existing live agent.
mkdir -p "$T/no-sqlite"
printf '%s\n' 'raise ImportError("SQLite unavailable in this Python runtime")' > "$T/no-sqlite/sqlite3.py"
out=$(PYTHONPATH="$T/no-sqlite${PYTHONPATH:+:$PYTHONPATH}" check term-exact claude "$session" 2>&1); rc=$?
expect_code 0 "$rc" "missing optional storage support must not turn a live agent into an empty endpoint: $out"
[ "$out" = alive ] || fail "liveness must remain positive without SQLite: $out"
out=$(check term-other claude "$session"); rc=$?
expect_code 1 "$rc" "another pane cannot carry the agent: $out"
[ "$out" = empty ] || fail "other pane: $out"
out=$(check term-exact claude other-session); rc=$?
expect_code 2 "$rc" "a different session must refuse adoption: $out"
# A backend move asks where the session runs at all, on any endpoint or none.
mkdir -p "$T/seat-home"
out=$(check session-census claude "$session" "$T/seat-home"); rc=$?
expect_code 0 "$rc" "census must find the live session: $out"
[ "$out" = "$pid" ] || fail "census must print exactly the live session's pid, got '$out'"
out=$(check session-census claude 22222222-2222-4222-8222-222222222222 "$T/seat-home"); rc=$?
expect_code 0 "$rc" "census of an absent session must succeed empty: $out"
[ -z "$out" ] || fail "census of an absent session must print nothing, got '$out'"
out=$(check session-census pi "$session" "$T/seat-home" 2>&1); rc=$?
expect_code 2 "$rc" "census must refuse a harness whose processes it cannot attribute: $out"
# A bare `claude --resume` (Orca's own reopen) names no session, so working in
# the seat home it could be running this one; elsewhere it cannot.
( cd "$T/seat-home" && exec "$T/claude" --resume ) &
bare=$!
sleep 0.2
out=$(check session-census claude 22222222-2222-4222-8222-222222222222 "$T/seat-home" 2>&1); rc=$?
expect_code 2 "$rc" "an unidentified claude in the seat home must refuse the census: $out"
assert_contains "$out" "$bare" 'the refusal must name the unidentified process'
out=$(check session-census claude 22222222-2222-4222-8222-222222222222 "$T"); rc=$?
expect_code 0 "$rc" "an unidentified claude outside the seat home cannot hold its session: $out"
kill "$bare"; wait "$bare" 2>/dev/null
# Claude also resumes by conversation NAME, which could select this session.
( cd "$T/seat-home" && exec "$T/claude" --resume seat-conversation ) &
bare=$!
sleep 0.2
out=$(check session-census claude 22222222-2222-4222-8222-222222222222 "$T/seat-home" 2>&1); rc=$?
expect_code 2 "$rc" "a claude resuming by name in the seat home must refuse the census: $out"
kill "$bare"; wait "$bare" 2>/dev/null
# The recorded pane can still be listed (an idle shell left behind) while the
# recorded session runs in another pane of the same workspace. The live session
# wins, so no restore resumes a second copy into the recorded shell.
row() { printf '{"handle":"%s","worktreeId":"wt","worktreePath":"/ws","executionHostId":"local","connected":true,"orphaned":false}' "$1"; }
listing="{\"ok\":true,\"result\":{\"terminals\":[$(row term-stale),$(row term-exact)]}}"
out=$(printf '%s' "$listing" | check restore-pick wt /ws term-stale claude "$session"); rc=$?
expect_code 0 "$rc" "the pane running the recorded session must be picked: $out"
[ "$out" = $'term-exact\tfalse' ] || fail "a listed recorded shell must not outrank the live session: $out"
# An agent naming another valid session id cannot hold the recorded one, so
# the recorded pane stays the target rather than refusing.
out=$(printf '%s' "$listing" | check restore-pick wt /ws term-stale claude other-session 2>&1); rc=$?
expect_code 0 "$rc" "an agent running another named session must not block the recorded pane: $out"
[ "$out" = $'term-stale\tfalse' ] || fail "recorded pane expected beside another seat's session: $out"
out=$(check term-exact claude 22222222-2222-4222-8222-222222222222); rc=$?
expect_code 2 "$rc" "another session's pane is never adoptable: $out"
[ "$out" = elsewhere ] || fail "a pane running another valid session id reads elsewhere, got '$out'"
# Issue 7081: the recorded pane is gone and the only listed pane belongs to
# another seat whose live agent names a different, valid session id. That
# pane cannot hold the recorded session, so the seat gets a fresh terminal.
listing="{\"ok\":true,\"result\":{\"terminals\":[$(row term-exact)]}}"
out=$(printf '%s' "$listing" | check restore-pick wt /ws term-gone claude 22222222-2222-4222-8222-222222222222 2>&1); rc=$?
expect_code 3 "$rc" "a pane whose agent runs another named session must not block a restore: $out"
# Every agent the check cannot positively place elsewhere still refuses.
cp "$T/claude" "$T/codex"
other=33333333-3333-4333-8333-333333333333
refuses() {  # <handle> <why> <command...>: that pane alone must block a restore
  local handle=$1 why=$2 fixture
  shift 2
  ORCA_TERMINAL_HANDLE=$handle "$@" &
  fixture=$!
  sleep 0.2
  [ "$why" != stopped ] || kill -STOP "$fixture"
  out=$(printf '{"ok":true,"result":{"terminals":[%s]}}' "$(row "$handle")" \
    | check restore-pick wt /ws term-gone claude 22222222-2222-4222-8222-222222222222 2>&1); rc=$?
  kill -KILL "$fixture"; wait "$fixture" 2>/dev/null
  expect_code 1 "$rc" "a $why agent must refuse: $out"
  assert_contains "$out" "$handle" "the $why refusal must name its pane"
}
refuses term-stopped stopped "$T/claude" --resume "$other"
refuses term-unnamed unnamed "$T/claude" --resume
refuses term-by-name named-by-conversation "$T/claude" --resume seat-conversation
refuses term-codex wrong-harness "$T/codex" resume "$other"
# An agent whose facts cannot be read could be running the session anywhere.
# The OS-read boundary is replaced for that one process only.
cat > "$T/unreadable.py" <<'PY'
import os, runpy, sys
sys.path.insert(0, sys.argv[1])
import fm_helm_process
read = fm_helm_process.process
def process(pid):
    if int(pid) == int(os.environ['FIXTURE_PID']):
        raise OSError('unreadable fixture')
    return read(pid)
fm_helm_process.process = process
sys.argv = [sys.argv[1] + '/fm-orca-agent-check.py', 'restore-pick'] + sys.argv[2:]
runpy.run_path(sys.argv[0], run_name='__main__')
PY
ORCA_TERMINAL_HANDLE=term-unreadable "$T/claude" --resume "$other" &
fixture=$!
sleep 0.2
out=$(printf '{"ok":true,"result":{"terminals":[%s]}}' "$(row term-unreadable)" \
  | FIXTURE_PID=$fixture python3 "$T/unreadable.py" "$ROOT/bin" wt /ws term-gone claude 22222222-2222-4222-8222-222222222222 2>&1); rc=$?
kill -KILL "$fixture"; wait "$fixture" 2>/dev/null
expect_code 1 "$rc" "an unreadable agent must refuse: $out"
assert_contains "$out" 'term-unreadable' 'the unreadable refusal must name its pane'
listing="{\"ok\":true,\"result\":{\"terminals\":[$(row term-stale),$(row term-idle)]}}"
out=$(printf '%s' "$listing" | check restore-pick wt /ws term-stale claude "$session"); rc=$?
expect_code 0 "$rc" "with the session proven absent the recorded pane stays the target: $out"
[ "$out" = $'term-stale\tfalse' ] || fail "recorded pane expected without a live session: $out"
# Orca may list the recorded workspace under a second name: a symlink, or a
# bind mount such as /Users/<user> over /home/<user>. Placement compares the
# folder, not its spelling; a different folder still refuses.
ln -s "$T/seat-home" "$T/seat-link"
named() { printf '{"ok":true,"result":{"terminals":[{"handle":"term-stale","worktreeId":"wt","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}]}}' "$1"; }
out=$(named "$T/seat-link" | check restore-pick wt "$T/seat-home" term-stale); rc=$?
expect_code 0 "$rc" "a symlinked workspace name must place the recorded pane: $out"
[ "$out" = $'term-stale\tfalse' ] || fail "symlinked workspace name: $out"
out=$(named "$T/seat-bind" | fm_test_bind_alias_python "$T/seat-home" "$T/seat-bind" "$ROOT/bin/fm-orca-agent-check.py" restore-pick wt "$T/seat-home" term-stale); rc=$?
expect_code 0 "$rc" "a bind-mounted workspace name must place the recorded pane: $out"
[ "$out" = $'term-stale\tfalse' ] || fail "bind-mounted workspace name: $out"
out=$(named "$T" | check restore-pick wt "$T/seat-home" term-stale 2>&1); rc=$?
expect_code 1 "$rc" "a different workspace folder must refuse: $out"
# Symptom 1: a disconnected restored tab is never a live-agent candidate.
# Recorded-gone plus only that pane must be relaunchable (empty), not a refusal.
disconnected='{"ok":true,"result":{"truncated":false,"terminals":[{"handle":"term_27583cb0-restored","worktreeId":"wt","worktreePath":"/ws","executionHostId":"local","connected":false,"orphaned":false,"writable":false}]}}'
out=$(printf '%s' "$disconnected" | check restore-pick wt /ws term_ea825dfb-recorded 2>&1); rc=$?
expect_code 3 "$rc" "a disconnected leftover must not block creating a replacement: $out"
out=$(printf '%s' "$disconnected" | check restore-pick wt /ws term_27583cb0-restored 2>&1); rc=$?
expect_code 3 "$rc" "the disconnected recorded handle itself is not a live candidate: $out"
connected_unproven='{"ok":true,"result":{"truncated":false,"terminals":[{"handle":"term_connected_unproven","worktreeId":"wt","worktreePath":"/ws","executionHostId":"local","connected":true,"orphaned":false}]}}'
out=$(printf '%s' "$connected_unproven" | check restore-pick wt /ws term_ea825dfb-recorded 2>&1); rc=$?
expect_code 1 "$rc" "a connected unproven pane must still refuse: $out"
assert_contains "$out" 'term_connected_unproven' 'the refusal must name the connected unproven pane'
mixed='{"ok":true,"result":{"truncated":false,"terminals":[{"handle":"term_27583cb0-restored","worktreeId":"wt","worktreePath":"/ws","executionHostId":"local","connected":false,"orphaned":false},{"handle":"term_connected_unproven","worktreeId":"wt","worktreePath":"/ws","executionHostId":"local","connected":true,"orphaned":false}]}}'
out=$(printf '%s' "$mixed" | check restore-pick wt /ws term_ea825dfb-recorded 2>&1); rc=$?
expect_code 1 "$rc" "a connected unproven pane still refuses beside a disconnected leftover: $out"
assert_contains "$out" 'term_connected_unproven' 'the refusal must name the connected pane'
assert_not_contains "$out" 'term_27583cb0-restored' 'a disconnected leftover is not an unverified live-agent candidate'
omitted='{"ok":true,"result":{"truncated":false,"terminals":[{"handle":"term_omitted_connected","worktreeId":"wt","worktreePath":"/ws","executionHostId":"local","orphaned":false}]}}'
out=$(printf '%s' "$omitted" | check restore-pick wt /ws term_ea825dfb-recorded 2>&1); rc=$?
expect_code 1 "$rc" "a pane that omits connected must still refuse: $out"
assert_contains "$out" 'term_omitted_connected' 'the refusal must name the unproven pane'
# Vacant restored pane: Orca restored the seat's tab under a new handle. Only a
# sole live pane in the seat's workspace carrying the seat's title, with no
# other live terminal anywhere carrying that title, is a reuse candidate.
vrow() { printf '{"handle":"%s","worktreeId":"%s","worktreePath":"/ws","executionHostId":"local","connected":%s,"orphaned":false,"title":"%s"}' "$1" "$2" "${4:-true}" "$3"; }
vlist() { local IFS=,; printf '{"ok":true,"result":{"truncated":false,"terminals":[%s]}}' "$*"; }
out=$(vlist "$(vrow term_new wt fm-seat)" "$(vrow term_other wt2 fm-other)" | check vacant-pick wt /ws fm-seat 2>&1); rc=$?
expect_code 0 "$rc" "one restored pane with the seat's title is the reuse candidate: $out"
[ "$out" = term_new ] || fail "vacant pick printed $out"
out=$(vlist "$(vrow term_new wt fm-seat)" "$(vrow term_dup wt fm-seat)" | check vacant-pick wt /ws fm-seat 2>&1); rc=$?
expect_code 1 "$rc" "two candidate panes must refuse: $out"
out=$(vlist "$(vrow term_new wt fm-seat)" "$(vrow term_elsewhere wt2 fm-seat)" | check vacant-pick wt /ws fm-seat 2>&1); rc=$?
expect_code 1 "$rc" "another live terminal holding the seat's title must refuse: $out"
out=$(vlist "$(vrow term_new wt fm-seat)" "$(vrow term_gone wt fm-seat false)" | check vacant-pick wt /ws fm-seat 2>&1); rc=$?
expect_code 0 "$rc" "a disconnected leftover does not make the candidate ambiguous: $out"
out=$(vlist "$(vrow term_new wt fm-unrelated)" | check vacant-pick wt /ws fm-seat 2>&1); rc=$?
expect_code 1 "$rc" "a pane without the seat's title must refuse: $out"
out=$(vlist "$(vrow term_new wt fm-seat)" | sed 's/"truncated":false/"truncated":true/' | check vacant-pick wt /ws fm-seat 2>&1); rc=$?
expect_code 1 "$rc" "an incomplete listing must refuse: $out"
out=$(vlist "$(vrow term_new wt fm-seat)" | sed 's/"orphaned":false/"orphaned":true/' | check vacant-pick wt /ws fm-seat 2>&1); rc=$?
expect_code 1 "$rc" "an unmounted pane must refuse: $out"
# Drive the owner API, not an internal rebind helper: a stale address adopts
# the live restored pane without exit, input, or creating another terminal.
mkdir -p "$T/home/state" "$T/home/config" "$T/fakebin"
cat > "$T/home/state/seat.meta" <<EOF
window=fm-seat
endpoint_task_id=seat
backend=orca
terminal=term-stale
orca_worktree_id=wt::$T
worktree=$T
project=$T
kind=ship
harness=claude
mode=direct-main
yolo=on
model=default
effort=default
agent_session_id=$session
EOF
cat > "$T/fakebin/orca-ide" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RESTORE_TEST_DIR/calls"
[ "$1 $2" = 'terminal list' ] || exit 1
printf '{"ok":true,"result":{"terminals":[{"handle":"term-exact","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"orphaned":false}]}}\n' "$RESTORE_TEST_DIR" "$RESTORE_TEST_DIR"
SH
chmod +x "$T/fakebin/orca-ide"
out=$(RESTORE_TEST_DIR="$T" FM_HOME="$T/home" PATH="$T/fakebin:$PATH" bash "$ROOT/bin/fm-control.sh" seat resume 2>&1); rc=$?
expect_code 0 "$rc" "owner resume should adopt the restored live process: $out"
assert_contains "$out" 'already-resumed seat' 'live restore is idempotent'
assert_grep 'terminal=term-exact' "$T/home/state/seat.meta" 'owner rebinds stale handle'
if grep -Eq 'send|create|close' "$T/calls"; then fail 'adopting a live session must not send input or open another terminal'; fi
out=$(check handle-pids term-exact); rc=$?
expect_code 0 "$rc" "handle-pids should list live processes for term-exact: $out"
printf '%s\n' "$out" | grep -qx "$pid" || fail "handle-pids missed live pid $pid: $out"
cp "$T/claude" "$T/agy"
ORCA_TERMINAL_HANDLE=term-agy-helper "$T/agy" --bg-updater &
helper_pid=$!
sleep 0.1
out=$(check handle-pids term-agy-helper); rc=$?
kill "$helper_pid" 2>/dev/null || true
wait "$helper_pid" 2>/dev/null || true
expect_code 0 "$rc" "handle-pids on helper should exit 0: $out"
[ -z "$out" ] || fail "handle-pids must exclude agy --bg-updater helper, got: $out"
kill "$pid" || fail 'stop fixture'
wait "$pid" 2>/dev/null || true
pid=
out=$(check term-exact claude "$session"); rc=$?
expect_code 1 "$rc" "a dead process must not count: $out"
pass 'kernel liveness requires a live process on the exact handle/session; owner resume rebinds without starting a copy'
TERM=xterm-256color FM_TEST_SHELL=/bin/bash python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --cleanup-proof || fail 'read-only restore and stop proof'
python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --shell-proof || fail 'real PTY shell proof'
FM_TEST_SHELL=/bin/bash python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --shell-proof || fail 'real bash login shell proof'
python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --foreground-proof || fail 'foreground refusal proof'
if [ "$(uname -s)" = Linux ]; then
  python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --detached-proof || fail 'detached descendant refusal proof'
fi
python3 "$ROOT/tests/orca-shell-fixture.py" term-shell bash "$0" --restore-proof || fail 'read-only shell restore proof'

# replace-close-mode & replace-tab-absent: prove safe close scope for superseded tabs.
rcm_ws="$T/rcm-ws"
mkdir -p "$rcm_ws"
rcm_list() {
  local terms=$1 layouts=$2 trunc=${3:-false}
  printf '{"ok":true,"result":{"terminals":[%s],"truncated":%s,"hostScope":{"hostIds":["local"],"omittedHostIds":[]},"visualLayouts":[%s]}}\n' \
    "$terms" "$trunc" "$layouts"
}
t_old=$(printf '{"handle":"term_old","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab1","leafId":"leaf1"}' "$rcm_ws" "$rcm_ws")
t_sib=$(printf '{"handle":"term_sib","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab2","leafId":"leaf2"}' "$rcm_ws" "$rcm_ws")
t_split=$(printf '{"handle":"term_sib","worktreeId":"wt::%s","worktreePath":"%s","executionHostId":"local","connected":true,"tabId":"tab1","leafId":"leaf2"}' "$rcm_ws" "$rcm_ws")
l_sole=$(printf '{"worktreeId":"wt::%s","worktreePath":"%s","root":{"tabs":[{"tabId":"tab1","panes":{"type":"terminal","handle":"term_old","tabId":"tab1","leafId":"leaf1"}},{"tabId":"tab2","panes":{"type":"terminal","handle":"term_sib","tabId":"tab2","leafId":"leaf2"}}]}}' "$rcm_ws" "$rcm_ws")
l_split=$(printf '{"worktreeId":"wt::%s","worktreePath":"%s","root":{"tabs":[{"tabId":"tab1","panes":{"type":"split","children":[{"type":"terminal","handle":"term_old","tabId":"tab1","leafId":"leaf1"},{"type":"browser","tabId":"tab1","leafId":"leaf9"}]}}]}}' "$rcm_ws" "$rcm_ws")
# Real Orca 1.4.310 signal-pm layout: horizontal split of two tab groups (first: signalscreens + old seat, second: replacement seat).
l_groups=$(printf '{"worktreeId":"wt::%s","worktreePath":"%s","root":{"type":"split","direction":"horizontal","first":{"type":"group","groupId":"g1","activeTabId":"tab2","tabs":[{"tabId":"tab2","title":"signalscreens","activeLeafId":"leaf2","panes":{"type":"terminal","handle":"term_sib","tabId":"tab2","leafId":"leaf2","connected":true,"active":true}},{"tabId":"tab1","title":"signal-pm","activeLeafId":"leaf1","panes":{"type":"terminal","handle":"term_old","tabId":"tab1","leafId":"leaf1","connected":true,"active":true}}]},"second":{"type":"group","groupId":"g2","activeTabId":"tab3","tabs":[{"tabId":"tab3","title":"fm-signal-pm","activeLeafId":"leaf3","panes":{"type":"terminal","handle":"term_new","tabId":"tab3","leafId":"leaf3","connected":true,"active":true}}]}}}' "$rcm_ws" "$rcm_ws")

out=$(rcm_list "$t_old,$t_sib" "$l_sole" | check replace-close-mode term_old "wt::$rcm_ws" "$rcm_ws"); rc=$?
expect_code 0 "$rc" "sole tab with separate companion tab permits --tab: $out"
[ "$out" = $'tab\ttab1' ] || fail "expected tab\\ttab1, got '$out'"

out=$(rcm_list "$t_old,$t_sib" "$l_groups" | check replace-close-mode term_old "wt::$rcm_ws" "$rcm_ws"); rc=$?
expect_code 0 "$rc" "Orca 1.4.310 split-group sole tab permits --tab: $out"
[ "$out" = $'tab\ttab1' ] || fail "expected tab\\ttab1 for split-group layout, got '$out'"

out=$(rcm_list "$t_old,$t_sib" "" | check replace-close-mode term_old "wt::$rcm_ws" "$rcm_ws"); rc=$?
expect_code 0 "$rc" "missing visualLayouts must fail closed to pane-only: $out"
[ "$out" = pane ] || fail "expected pane when visualLayouts is absent, got '$out'"

out=$(rcm_list "$t_old,$t_split" "" | check replace-close-mode term_old "wt::$rcm_ws" "$rcm_ws"); rc=$?
expect_code 0 "$rc" "shared tabId in terminals must fall back to pane-only: $out"
[ "$out" = pane ] || fail "expected pane for shared tabId, got '$out'"

out=$(rcm_list "$t_old" "$l_split" | check replace-close-mode term_old "wt::$rcm_ws" "$rcm_ws"); rc=$?
expect_code 0 "$rc" "mixed visualLayout tab must fall back to pane-only: $out"
[ "$out" = pane ] || fail "expected pane for mixed visualLayout tab, got '$out'"

out=$(rcm_list "$t_sib" "$l_sole" | check replace-close-mode term_old "wt::$rcm_ws" "$rcm_ws"); rc=$?
expect_code 0 "$rc" "absent handle must report absent: $out"
[ "$out" = absent ] || fail "expected absent, got '$out'"

rcm_list "$t_old" "$l_sole" true | check replace-close-mode term_old "wt::$rcm_ws" "$rcm_ws" >/dev/null 2>&1; rc=$?
expect_code 2 "$rc" "truncated listing must refuse replace-close-mode"

rcm_list "$t_old" "$l_sole" | check replace-close-mode term_old "wt::other" "$rcm_ws" >/dev/null 2>&1; rc=$?
expect_code 2 "$rc" "foreign worktreeId must refuse replace-close-mode"

rcm_list "$t_sib" "" | check replace-tab-absent term_old tab1; rc=$?
expect_code 0 "$rc" "replace-tab-absent passes once handle and tabId are gone"

rcm_list "$t_old" "" | check replace-tab-absent term_old tab1 >/dev/null 2>&1; rc=$?
expect_code 2 "$rc" "replace-tab-absent refuses while handle remains listed"
pass 'replace-close-mode and replace-tab-absent separate sole-tab, split-tab pane-only, absent, and unverified listings'
