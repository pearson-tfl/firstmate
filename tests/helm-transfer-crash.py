"""External-boundary fault drill through the shipped commands, no vendor proof."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import time
import unittest


class InterruptedTransfer(unittest.TestCase):
    def test_original_restored_after_accepted_reply_loss_and_half_start_kill(self):
        self.exercise('owner')

    def test_original_restored_if_killed_after_receipt_publish_before_owner_record(self):
        self.exercise('receipt')

    def test_original_restored_if_killed_after_native_sid_publish_before_hook_ack(self):
        self.exercise('session')

    def exercise(self, fault):
        code = Path(__file__).resolve().parent.parent
        with tempfile.TemporaryDirectory(prefix='fm-helm-crash.') as temporary:
            root = Path(temporary)
            home = root / 'home'
            bot = root / 'user/.orca/bots/firstmate'
            saved = root / 'saved-home'
            for path in (home / 'state', home / 'config', bot, saved):
                path.mkdir(parents=True, exist_ok=True)
            (root / 'claude').symlink_to(code / 'tests/fixtures/helm-claude.sh')
            (bot / 'firstmate-pin').write_text(str(saved) + '\n')
            (root / 'request.md').write_text('portable external-transport fixture only\n')
            (root / 'bin').mkdir()
            for utility in ('cat', 'mv'):
                (root / 'bin' / utility).symlink_to(code / 'tests/fixtures/helm-publish-stall.sh')
            socket = str(root / 'tmux.sock')
            entry = str(code / 'bin/fm-helm-transfer.sh')
            env = dict(os.environ, FM_HOME=str(home), FM_LOCK_HOLDER='claude',
                       HELM_FIXTURE_CODE=str(code), HELM_FIXTURE_ROOT=str(root),
                       HELM_FIXTURE_HOME=str(home))
            for key in ('FM_STATE_OVERRIDE', 'FM_ROOT_OVERRIDE', 'FM_CONFIG_OVERRIDE',
                        'FM_LOCK_RECEIPT', 'FM_TASK_ID', 'FM_TASK_INBOX',
                        'CLAUDE_PID', 'CLAUDE_CODE_SESSION_ID'):
                env.pop(key, None)

            def run(*args, check=True, environment=env):
                return subprocess.run(args, env=environment, capture_output=True,
                                      text=True, check=check, timeout=150)

            def status():
                return json.loads(run('bash', entry, 'status').stdout)

            # The server is inert; only the pane receives coordinator admission.
            command = shlex.join(['bash', entry, 'run', '--transport', 'tmux', '--',
                                  str(root / 'claude'), str(code / 'tests/fixtures/helm-coordinator.sh'),
                                  '--session-id', 'portable-original-crash'])
            pane = run('tmux', '-S', socket, '-f', '/dev/null', 'new-session', '-d',
                       '-s', 'helm', '-P', '-F', '#{pane_id}', 'sleep 90').stdout.strip()
            run('tmux', '-S', socket, 'set-option', '-p', '-t', pane, 'remain-on-exit', 'on')
            run('tmux', '-S', socket, 'respawn-pane', '-k', '-t', pane, 'exec ' + command)
            operator = dict(env, HOME=str(root / 'user'),
                            ORCA_CLI_COMMAND=str(code / 'tests/fixtures/helm-orca.py'),
                            HELM_FIXTURE_DROP_SEND_REPLY='1')
            if fault != 'owner':
                operator.update(HELM_FIXTURE_STALL_FILE=fault,
                                PATH=str(root / 'bin') + os.pathsep + env['PATH'])
            if fault == 'session':
                operator.pop('HELM_FIXTURE_DROP_SEND_REPLY')
            forwarding = None
            try:
                deadline = time.monotonic() + 30
                while time.monotonic() < deadline:
                    original = status()
                    if original.get('session') == 'portable-original-crash':
                        break
                    time.sleep(.1)
                else:
                    captured = run('tmux', '-S', socket, 'capture-pane', '-p', '-t', pane, check=False)
                    self.fail('original fixture did not adopt: ' + repr(original) + '\n' + captured.stdout + captured.stderr)
                output = root / 'forward.out'
                with output.open('w') as log:
                    forwarding = subprocess.Popen(
                        ['bash', entry, 'forward', '--socket', socket, '--pane', pane,
                         '--bot', 'firstmate', '--prompt-file', str(root / 'request.md')],
                        env=operator, stdout=log, stderr=subprocess.STDOUT)
                deadline = time.monotonic() + 30
                while time.monotonic() < deadline:
                    if fault == 'session' and (root / 'published-session').exists():
                        break
                    if forwarding.poll() is not None:
                        self.assertNotEqual(fault, 'session', output.read_text())
                        self.assertNotEqual(forwarding.returncode, 0, 'lost RPC reply must not be called success')
                        break
                    time.sleep(.1)
                else:
                    self.fail('fault boundary not reached: ' + output.read_text())
                incoming = status()
                if fault == 'receipt':
                    self.assertNotIn('kernel', incoming, 'fault occurs before the owner journal publication')
                else:
                    self.assertEqual(incoming['transport'], 'bot')
                    if fault == 'owner':
                        self.assertIsNone(incoming['session'], 'fault occurs before native SessionStart adoption')
                    else:
                        self.assertEqual(incoming['session'], 'portable-bot')
                    self.assertTrue(incoming['alive'])
                incoming_receipt = (home / 'state/.lock-receipt').read_text().rstrip('\n')
                # Kill only the fixture's recorded kernel generation, never a
                # generic name or a PID scraped from display output.
                run('python3', str(code / 'tests/fixtures/helm-orca.py'), 'crash')
                self.assertNotEqual(forwarding.wait(timeout=15), 0)
                back = run('bash', entry, 'rollback', environment=operator, check=False)
                self.assertEqual(back.returncode, 0, back.stderr)
                restored = status()
                self.assertEqual(restored['transport'], 'tmux')
                self.assertEqual(restored['session'], 'portable-original-crash')
                self.assertNotEqual(restored['kernel']['pid'], original['kernel']['pid'])
                self.assertNotEqual(restored['receipt'], original['receipt'])
                self.assertNotEqual(restored['receipt'], incoming_receipt)
                self.assertEqual((bot / 'firstmate-pin').read_text(), str(saved) + '\n')
            finally:
                if forwarding and forwarding.poll() is None:
                    forwarding.terminate()
                    forwarding.wait(timeout=10)
                run('tmux', '-S', socket, 'kill-server', check=False)
                run('python3', str(code / 'tests/fixtures/helm-orca.py'), 'cleanup', check=False)


if __name__ == '__main__':
    unittest.main()
