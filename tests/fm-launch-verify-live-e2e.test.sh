#!/usr/bin/env bash
# Native launch-readback drift guard, exercising the actual generated wiring.
# Default: token-free real Claude /clear guard when its tools are installed.
# FM_CLAUDE_SESSION_ROTATION_LIVE=0 disables that default-only mode.
# FM_LAUNCH_VERIFY_LIVE=1 bash tests/fm-launch-verify-live-e2e.test.sh
# opts into one tiny Claude prompt plus Pi/pi-signed/omp RPC get_state.
# FM_CLAUDE_SESSION_ROTATION_LIVE=1 explicitly forces rotation-only coverage.
# Every installed covered harness must produce evidence; missing tools are
# explicit capability skips and a run that checks no harness refuses to pass.
set -u
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
if [ "${FM_CLAUDE_SESSION_ROTATION_LIVE:-}" != 1 ] \
   && [ "${FM_LAUNCH_VERIFY_LIVE:-${FM_LIVE:-0}}" = 1 ]; then
  fm_live_gate opt-in FM_LAUNCH_VERIFY_LIVE python3
else
  fm_live_gate default-on FM_CLAUDE_SESSION_ROTATION_LIVE python3 tmux claude
  export FM_CLAUDE_SESSION_ROTATION_LIVE=1
fi
TMP_ROOT=$(fm_test_tmproot fm-launch-verify-live)
CHECKED=0
for HARNESS in claude pi pi-signed omp; do
  if [ "${FM_CLAUDE_SESSION_ROTATION_LIVE:-0}" = 1 ] && [ "$HARNESS" != claude ]; then
    printf 'not applicable: %s does not use Claude SessionStart rotation\n' "$HARNESS"
    continue
  fi
  if ! command -v "$HARNESS" >/dev/null 2>&1; then
    printf 'skip: %s not installed (native launch readback)\n' "$HARNESS"
    continue
  fi
  VERSION=$("$HARNESS" --version 2>/dev/null | head -1)
  CASE="$TMP_ROOT/$HARNESS"
  HOME_DIR="$CASE/home"
  PROJ="$CASE/project"
  WT="$CASE/wt"
  fm_git_worktree "$PROJ" "$WT" "live-$HARNESS"
  fm_test_spawn_home "$HOME_DIR" "$HARNESS"
  fm_test_spawn_brief "$HOME_DIR" live-readback
  FB=$(fm_test_make_spawn_fakebin "$CASE/fake" claude pi pi-signed omp)
  out=$(fm_test_run_spawn "$HOME_DIR" "$WT" "$FB" live-readback "$PROJ" --mode no-mistakes --yolo off 2>&1) \
    || fail "$HARNESS $VERSION: could not generate native wiring: $out"
  # From here PATH and HOME are real, not the synthetic launcher's settings.
  python3 - "$ROOT" "$HARNESS" "$WT" "$HOME_DIR/state" "$VERSION" <<'PY' || exit 1
import json, os, pathlib, signal, subprocess, sys
root, harness, wt, state, version = sys.argv[1:]
state = pathlib.Path(state)
meta = dict(line.split('=', 1) for line in (state / 'live-readback.meta').read_text().splitlines() if '=' in line)
receipt = state / 'live-readback.launch-readback.json'
rotation_only = os.environ.get('FM_CLAUDE_SESSION_ROTATION_LIVE') == '1'
if harness == 'claude':
    argv = [harness, '-p', '--model', 'opus', '--effort', 'high', '--session-id', meta['agent_session_id'],
            '--tools', '', '--', 'Reply only OK. Do not use tools.']
    expected = 'opus'
else:
    extension = state / ('live-readback.omp-ext.ts' if harness == 'omp' else 'live-readback.pi-ext.ts')
    argv = [harness, '--mode', 'rpc', '--no-extensions', '-e', str(extension), '--session-dir', str(state / 'sessions')]
    expected = None
if not rotation_only:
    process = subprocess.Popen(argv, cwd=wt, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
    try:
        try:
            stdout, stderr = process.communicate('' if harness == 'claude' else '{"id":"readback","type":"get_state"}\n', timeout=90 if harness == 'claude' else 20)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGTERM)
            stdout, stderr = process.communicate(timeout=5)
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
    (state / 'native.stdout').write_text(stdout)
    (state / 'native.stderr').write_text(stderr)
    if not receipt.exists():
        raise SystemExit(f'{harness} {version}: generated native hook produced no receipt; stderr={stderr[-2000:]}')
    r = json.loads(receipt.read_text())
    if harness != 'claude':
        replies = []
        for line in stdout.splitlines():
            try: replies.append(json.loads(line))
            except ValueError: pass
        response = next((x for x in replies if x.get('type') == 'response' and x.get('command') == 'get_state' and x.get('success')), {})
        model = (response.get('data') or {}).get('model') or {}
        expected = model.get('provider', '') + '/' + model.get('id', '')
        if expected == '/' or r.get('model') != expected:
            raise SystemExit(f'{harness} {version}: extension receipt must equal native RPC model, got {r.get("model")} vs {expected}; stderr={stderr[-2000:]}')
    args = [sys.executable, str(pathlib.Path(root) / 'bin/fm-launch-verify.py'), 'verify', '--receipt', str(receipt),
            '--generation', meta['busy_gen'], '--harness', harness, '--worktree', wt, '--task', 'live-readback', '--model', expected, '--timeout', '0']
    if harness == 'claude':
        args += ['--session', meta['agent_session_id'], '--expect-root', os.environ.get('CLAUDE_CONFIG_DIR') or str(pathlib.Path.home() / '.claude'), '--effort', 'high']
    verdict = subprocess.run(args, capture_output=True, text=True)
    if verdict.returncode != 0:
        raise SystemExit(f'{harness} {version}: native evidence no longer verifies: {verdict.stdout}{verdict.stderr}; native exit={process.returncode}; stdout={stdout[-2000:]}; stderr={stderr[-2000:]}')
    print(verdict.stdout.strip())
    print(f'ok - {harness} {version}: generated native readback verifies model={expected}')
    # Contradict the native model; the same live evidence must not become a pass.
    args[args.index('--model') + 1] = 'deliberately-wrong-model'
    verdict = subprocess.run(args, capture_output=True, text=True)
    if verdict.returncode != 1 or 'LAUNCH MISMATCH' not in verdict.stdout + verdict.stderr:
        raise SystemExit(f'{harness} {version}: contradictory live evidence did not report LAUNCH MISMATCH')
    print(f'ok - {harness} {version}: contradictory model reports LAUNCH MISMATCH')
if harness == 'claude':
    # /clear changes the conversation, not the process incarnation. Exercise
    # the generated SessionStart wiring in a real, isolated interactive seat.
    import shlex, shutil, time
    if not shutil.which('tmux'):
        raise SystemExit(f'claude {version}: tmux is required for the /clear guard')
    socket = f'fm-rotation-live-{os.getpid()}'
    tmux = ['tmux', '-f', '/dev/null', '-L', socket]
    started = time.time()
    clean = ['env', '-u', 'TMUX', '-u', 'CLAUDECODE', '-u', 'CLAUDE_CODE_SESSION_ID', '-u', 'CLAUDE_PID',
             '-u', 'CLAUDE_CODE_ENTRYPOINT', '-u', 'CLAUDE_CODE_CHILD_SESSION', '-u', 'AI_AGENT',
             shutil.which(harness), '--dangerously-skip-permissions', '--session-id' if rotation_only else '--resume', meta['agent_session_id']]
    try:
        subprocess.run(tmux + ['new-session', '-d', '-s', 'rotation', '-c', wt, '-x', '160', '-y', '45', '/bin/sh'], check=True)
        subprocess.run(tmux + ['set-window-option', '-t', 'rotation', 'remain-on-exit', 'on'], check=True)
        subprocess.run(tmux + ['send-keys', '-t', 'rotation', '-l', shlex.join(clean)], check=True)
        subprocess.run(tmux + ['send-keys', '-t', 'rotation', 'Enter'], check=True)
        trusted = False
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            screen = subprocess.run(tmux + ['capture-pane', '-p', '-t', 'rotation'], capture_output=True, text=True).stdout
            if not trusted and 'enter to confirm' in screen.lower() and 'trust this folder' in screen.lower():
                # Do not send navigation and confirmation together: the dialog
                # can render its text before installing its input handler.
                # Observe the affirmative selection before confirming it.
                if '❯ Yes, I trust' in screen:
                    subprocess.run(tmux + ['send-keys', '-t', 'rotation', 'Enter'], check=True)
                    trusted = True
                elif '❯ No, exit' in screen:
                    subprocess.run(tmux + ['send-keys', '-t', 'rotation', 'Down'], check=True)
            try:
                current = json.loads(receipt.read_text())
                if current['at'] >= started:
                    break
            except (OSError, ValueError, KeyError):
                pass
            time.sleep(0.2)
        else:
            raise SystemExit(f'claude {version}: interactive resume did not emit SessionStart; screen={screen}')
        time.sleep(1)
        subprocess.run(tmux + ['send-keys', '-t', 'rotation', '-l', '/clear'], check=True)
        subprocess.run(tmux + ['send-keys', '-t', 'rotation', 'Enter'], check=True)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            current_meta = dict(line.split('=', 1) for line in (state / 'live-readback.meta').read_text().splitlines() if '=' in line)
            current = json.loads(receipt.read_text())
            rotated = current_meta.get('agent_session_id')
            if rotated and rotated != meta['agent_session_id'] and rotated == current.get('session'):
                native = subprocess.run([sys.executable, str(pathlib.Path(root) / 'bin/fm-claude-session.py'),
                                         current['root'], rotated, wt], capture_output=True, text=True)
                if native.returncode == 0:
                    break
            time.sleep(0.2)
        else:
            screen = subprocess.run(tmux + ['capture-pane', '-p', '-t', 'rotation'], capture_output=True, text=True).stdout
            raise SystemExit(f'claude {version}: /clear did not refresh the task to its live native identity; meta={current_meta}; receipt={current}; screen={screen}')
        print(f'ok - claude {version}: real /clear refreshed agent_session_id to match the live native session')
    finally:
        subprocess.run(tmux + ['kill-server'], capture_output=True)
PY
  CHECKED=$((CHECKED + 1))
done
[ "$CHECKED" -gt 0 ] || fail 'native launch-readback guard checked no installed harness'
pass "native launch-readback guard checked $CHECKED harnesses"
