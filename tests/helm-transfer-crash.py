"""External-boundary fault drill through the shipped commands, no vendor proof."""
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import sys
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

    def test_managed_identity_survives_a_descendant_inheriting_the_process_name(self):
        self.exercise('inherited-argv')

    def test_presignal_refusal_resumes_only_initially_running_admitted_bot_actors(self):
        for mode in ('read', 'identity', 'journal', 'signal'):
            with self.subTest(mode=mode):
                self.exercise('resume-refusal', refusal_mode=mode)

    def test_foreign_home_in_original_session_refuses_before_signalling(self):
        self.exercise('foreign')

    def test_setsid_escapee_refuses_without_chasing_it_or_releasing_claim(self):
        self.exercise('escape')

    def test_unknown_home_consumer_refuses_without_killing_it_or_releasing_claim(self):
        for worker_marker in (False, True):
            with self.subTest(worker_marker=worker_marker):
                self.exercise('unknown', worker_marker=worker_marker)

    def test_missing_sender_terminal_refuses_before_stopping_original(self):
        self.exercise('no-sender')

    def test_dispatched_worker_refuses_before_stopping_original(self):
        self.exercise('worker-sender')

    def test_definite_send_rejection_restores_original_with_one_rollback(self):
        self.exercise('reject-send')

    def test_lost_reply_cannot_resolve_unrelated_or_duplicate_generation_mail(self):
        for fault in ('wrong-generation', 'duplicate-mail'):
            with self.subTest(fault=fault):
                self.exercise(fault)

    def test_forward_requires_the_returned_message_id_to_match_durable_mail(self):
        self.exercise('wrong-receipt')

    def test_error_with_message_id_is_not_a_definite_rejection(self):
        self.exercise('error-message-id')

    def exercise(self, fault, *, worker_marker=False, refusal_mode='read'):
        code = Path(__file__).resolve().parent.parent
        sys.path.insert(0, str(code / 'bin'))
        import fm_helm_process as processes
        escaped = None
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
            keep = ('PATH', 'HOME', 'USER', 'LOGNAME', 'TMPDIR', 'TMP', 'TEMP',
                    'LANG', 'LC_ALL', 'LC_CTYPE', 'TERM', 'SHELL', 'TZ')
            env = {key: os.environ[key] for key in keep if key in os.environ}
            env.update(FM_HOME=str(home), FM_LOCK_HOLDER='claude',
                       HELM_FIXTURE_CODE=str(code), HELM_FIXTURE_ROOT=str(root),
                       HELM_FIXTURE_HOME=str(home))
            if fault == 'escape':
                env['HELM_FIXTURE_START_ESCAPE'] = '1'
            if fault == 'foreign':
                env['HELM_FIXTURE_FOREIGN_HOME'] = str(saved)
            if fault == 'inherited-argv':
                env['HELM_FIXTURE_DUPLICATE_PROCESS'] = '1'

            def run(*args, check=True, environment=env):
                return subprocess.run(args, env=environment, capture_output=True,
                                      text=True, check=check, timeout=150)

            def status():
                observer = {key: value for key, value in env.items()
                            if key not in ('FM_HOME', 'FM_LOCK_HOLDER', 'FM_LOCK_RECEIPT')}
                return json.loads(run('bash', entry, 'status', '--home', str(home),
                                      environment=observer).stdout)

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
                            ORCA_TERMINAL_HANDLE='portable-operator',
                            HELM_FIXTURE_DROP_SEND_REPLY='1')
            if fault == 'no-sender':
                operator.pop('ORCA_TERMINAL_HANDLE', None)
            if fault == 'worker-sender':
                operator['HELM_FIXTURE_WORKER_SENDER'] = '1'
            if fault == 'reject-send':
                operator['HELM_FIXTURE_REJECT_SEND'] = 'no_active_sender_terminal'
            if fault in ('wrong-generation', 'duplicate-mail', 'wrong-receipt', 'error-message-id'):
                operator['HELM_FIXTURE_MAIL_FAULT'] = fault
            if fault in ('receipt', 'session'):
                operator.update(HELM_FIXTURE_STALL_FILE=fault,
                                PATH=str(root / 'bin') + os.pathsep + env['PATH'])
            if fault in ('session', 'unknown', 'escape', 'foreign', 'inherited-argv',
                         'resume-refusal', 'no-sender', 'worker-sender', 'reject-send', 'wrong-receipt'):
                operator.pop('HELM_FIXTURE_DROP_SEND_REPLY')
            if fault == 'resume-refusal':
                operator['HELM_FIXTURE_PRESTOPPED_CHILD'] = '1'
            forwarding = None
            stray = None
            try:
                deadline = time.monotonic() + 30
                while time.monotonic() < deadline:
                    original = status()
                    ready = home / 'fixture-hooks-ready'
                    expected = (f"portable-original-crash|{original.get('generation')}|"
                                f"{original.get('kernel', {}).get('pid')}")
                    # The fixture's public adoption is followed by guard tests.
                    # Wait for that actual producer to finish, not merely SID
                    # publication while its short-lived fork is still starting.
                    if (original.get('session') == 'portable-original-crash'
                            and ready.exists() and ready.read_text().strip() == expected
                            and (fault != 'escape' or (home / 'fixture-escape.json').exists())
                            and (fault != 'foreign' or (home / 'fixture-foreign.json').exists())
                            and (fault != 'inherited-argv' or (home / 'fixture-duplicate-pid').exists())):
                        break
                    time.sleep(.1)
                else:
                    captured = run('tmux', '-S', socket, 'capture-pane', '-p', '-t', pane, check=False)
                    self.fail('original fixture did not adopt: ' + repr(original) + '\n' + captured.stdout + captured.stderr)
                output = root / 'forward.out'
                if fault == 'inherited-argv':
                    child_pid = int((home / 'fixture-duplicate-pid').read_text())
                    child = processes.process(child_pid)
                    actual_owner = processes.process(original['kernel']['pid'])
                    self.assertEqual(child['argv'][0], actual_owner['argv'][0])
                    self.assertTrue(processes.ancestor(actual_owner['pid'], child_pid))
                    self.assertFalse(processes.same(child, actual_owner))
                if fault in ('escape', 'foreign'):
                    artifact = 'fixture-escape.json' if fault == 'escape' else 'fixture-foreign.json'
                    escaped = json.loads((home / artifact).read_text())
                    self.assertTrue(processes.same(escaped, processes.kernel(escaped['pid'])))
                if fault == 'unknown':
                    stray_env = dict(os.environ, FM_HOME=str(home))
                    for key in ('FM_LOCK_HOLDER', 'FM_LOCK_RECEIPT', 'FM_TASK_ID'):
                        stray_env.pop(key, None)
                    if worker_marker:
                        stray_env['FM_TASK_ID'] = 'negative-worker-marker'
                    # Actual owned process, outside the seat tree. FM_HOME is
                    # census data only, never a coordinator admission grant.
                    stray = subprocess.Popen(
                        [sys.executable, '-c', 'import time; time.sleep(90)'],
                        env=stray_env)
                with output.open('w') as log:
                    forwarding = subprocess.Popen(
                        ['bash', entry, 'forward', '--socket', socket, '--pane', pane,
                         '--bot', 'firstmate', '--prompt-file', str(root / 'request.md')],
                        env=operator, stdout=log, stderr=subprocess.STDOUT)
                if fault == 'resume-refusal':
                    self.assertEqual(forwarding.wait(timeout=30), 0, output.read_text())
                    incoming = status()
                    self.assertEqual(incoming['transport'], 'bot')
                    self.assertTrue(incoming['adopted'])
                    ready = home / 'fixture-prestopped-pid'
                    deadline = time.monotonic() + 5
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(.02)
                    prestopped = processes.kernel(int(ready.read_text()))
                    self.assertTrue(prestopped['stopped'])
                    self.assertTrue(processes.ancestor(incoming['kernel']['pid'], prestopped['pid']))
                    evidence = root / 'refusal-observation.json'
                    refusal = run('python3', str(code / 'tests/helm-stop-refusal.py'),
                                  str(code), str(evidence), refusal_mode,
                                  'rollback', '--home', str(home), environment=operator, check=False)
                    self.assertEqual(refusal.returncode, 74, refusal.stderr)
                    expected_error = {'read': 'injected pre-signal observation loss',
                                      'identity': 'PID reused before signal',
                                      'journal': 'injected stopping-journal acknowledgement loss',
                                      'signal': 'injected pre-signal syscall refusal'}[refusal_mode]
                    self.assertIn(expected_error, refusal.stderr)
                    observed = json.loads(evidence.read_text())
                    self.assertTrue(observed['injected'])
                    self.assertTrue(observed['actors'])
                    self.assertEqual(status()['receipt'], incoming['receipt'])
                    running = []
                    for row in observed['after']:
                        # A resumed short-lived sleep may exit before capture;
                        # only surviving identical actors have a stop contract.
                        if not processes.same(row['before'], row['after']):
                            continue
                        if row['before']['stopped']:
                            self.assertTrue(row['after']['stopped'], 'pre-stopped actor was resumed')
                        else:
                            running.append(row)
                            self.assertFalse(row['after']['stopped'], 'initially running actor left frozen')
                    self.assertTrue(running)
                    current_root = processes.kernel(incoming['kernel']['pid'])
                    self.assertTrue(processes.same(incoming['kernel'], current_root))
                    self.assertFalse(current_root['stopped'])
                    current_prestopped = processes.kernel(prestopped['pid'])
                    self.assertTrue(processes.same(prestopped, current_prestopped))
                    self.assertTrue(current_prestopped['stopped'])
                    back = run('bash', entry, 'rollback', environment=operator, check=False)
                    self.assertEqual(back.returncode, 0, back.stderr)
                    self.assertEqual(status()['session'], 'portable-original-crash')
                    return
                if fault == 'inherited-argv':
                    self.assertEqual(forwarding.wait(timeout=30), 0, output.read_text())
                    self.assertEqual(status()['transport'], 'bot')
                    back = run('bash', entry, 'rollback', environment=operator, check=False)
                    self.assertEqual(back.returncode, 0, back.stderr)
                    self.assertEqual(status()['session'], 'portable-original-crash')
                    return
                if fault == 'foreign':
                    self.assertNotEqual(forwarding.wait(timeout=30), 0)
                    self.assertIn('foreign home', output.read_text())
                    self.assertTrue(status()['alive'], 'foreign scope must refuse before TERM')
                    self.assertEqual(status()['receipt'], original['receipt'])
                    self.assertTrue(processes.same(escaped, processes.kernel(escaped['pid'])),
                                    'foreign-home actor was signalled')
                    return
                if fault == 'escape':
                    self.assertNotEqual(forwarding.wait(timeout=30), 0)
                    self.assertIn('unknown home consumer', output.read_text())
                    self.assertEqual(status()['receipt'], original['receipt'])
                    self.assertFalse(status()['alive'], 'outgoing session must end, not freeze')
                    self.assertTrue(processes.same(escaped, processes.kernel(escaped['pid'])),
                                    'product chased an escaped setsid actor')
                    os.kill(escaped['pid'], signal.SIGKILL)  # Owned fixture cleanup, not product policy.
                    deadline = time.monotonic() + 5
                    while processes.kernel(escaped['pid']) and time.monotonic() < deadline:
                        time.sleep(.02)
                    back = run('bash', entry, 'rollback', environment=operator, check=False)
                    self.assertEqual(back.returncode, 0, back.stderr)
                    self.assertEqual(status()['session'], 'portable-original-crash')
                    return
                if fault == 'unknown':
                    self.assertNotEqual(forwarding.wait(timeout=30), 0)
                    self.assertIn('unknown home consumer', output.read_text())
                    self.assertEqual(status()['kernel'], original['kernel'])
                    self.assertEqual(status()['receipt'], original['receipt'])
                    self.assertIsNone(stray.poll(), 'unknown process must not be killed')
                    stray.terminate()
                    stray.wait(timeout=5)
                    back = run('bash', entry, 'rollback', environment=operator, check=False)
                    self.assertEqual(back.returncode, 0, back.stderr)
                    self.assertEqual(status()['session'], 'portable-original-crash')
                    return
                if fault == 'no-sender':
                    self.assertNotEqual(forwarding.wait(timeout=30), 0)
                    self.assertIn('sender terminal', output.read_text())
                    self.assertTrue(status()['alive'])
                    self.assertEqual(status()['receipt'], original['receipt'])
                    self.assertEqual(status()['session'], 'portable-original-crash')
                    self.assertEqual((bot / 'firstmate-pin').read_text(), str(saved) + '\n')
                    return
                if fault == 'worker-sender':
                    self.assertNotEqual(forwarding.wait(timeout=30), 0)
                    self.assertIn('handoff', output.read_text())
                    self.assertTrue(status()['alive'])
                    self.assertEqual(status()['receipt'], original['receipt'])
                    self.assertEqual(status()['session'], 'portable-original-crash')
                    self.assertEqual((bot / 'firstmate-pin').read_text(), str(saved) + '\n')
                    return
                if fault == 'wrong-receipt':
                    self.assertNotEqual(forwarding.wait(timeout=30), 0, output.read_text())
                    self.assertIn('Home Chat generation/message', output.read_text())
                    back = run('bash', entry, 'rollback', environment=operator, check=False)
                    self.assertEqual(back.returncode, 0, back.stderr)
                    self.assertEqual(status()['session'], 'portable-original-crash')
                    return
                if fault == 'reject-send':
                    self.assertNotEqual(forwarding.wait(timeout=30), 0, output.read_text())
                    self.assertFalse(status().get('alive'), output.read_text())
                    back = run('bash', entry, 'rollback', environment=operator, check=False)
                    self.assertEqual(back.returncode, 0, back.stderr + back.stdout)
                    restored = status()
                    self.assertEqual(restored['transport'], 'tmux')
                    self.assertEqual(restored['session'], 'portable-original-crash')
                    self.assertTrue(restored['alive'])
                    self.assertNotEqual(restored['kernel']['pid'], original['kernel']['pid'])
                    self.assertEqual((bot / 'firstmate-pin').read_text(), str(saved) + '\n')
                    return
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
                    if fault in ('owner', 'wrong-generation', 'duplicate-mail', 'error-message-id'):
                        self.assertIsNone(incoming['session'], 'bootstrap has not been granted native SessionStart adoption')
                    else:
                        self.assertEqual(incoming['session'], 'portable-bot')
                    self.assertTrue(incoming['alive'])
                incoming_receipt = (home / 'state/.lock-receipt').read_text().rstrip('\n')
                # Kill only the fixture's recorded kernel generation, never a
                # generic name or a PID scraped from display output.
                run('python3', str(code / 'tests/fixtures/helm-orca.py'), 'crash')
                self.assertNotEqual(forwarding.wait(timeout=15), 0)
                if fault in ('wrong-generation', 'duplicate-mail'):
                    refused = run('bash', entry, 'rollback', environment=operator, check=False)
                    self.assertNotEqual(refused.returncode, 0)
                    self.assertIn('send outcome unknown', refused.stderr)
                    self.assertEqual((home / 'config/helm').read_text(), 'none\n')
                    self.assertEqual((bot / 'firstmate-pin').read_text(), str(home) + '\n')
                    self.assertEqual((home / 'state/.lock-receipt').read_text().strip(), incoming_receipt)
                    run('python3', str(code / 'tests/fixtures/helm-orca.py'), 'restore-mail')
                back = run('bash', entry, 'rollback', environment=operator, check=False)
                self.assertEqual(back.returncode, 0, back.stderr)
                if fault == 'error-message-id':
                    journal = json.loads((home / 'state/.helm/transfer.json').read_text())
                    self.assertTrue(journal['send_error']['message_id'])
                    self.assertEqual(journal['send_resolved']['message_id'], journal['send_error']['message_id'])
                    self.assertNotIn('not_sent', journal['send_resolved'])
                restored = status()
                self.assertEqual(restored['transport'], 'tmux')
                self.assertEqual(restored['session'], 'portable-original-crash')
                self.assertNotEqual(restored['kernel']['pid'], original['kernel']['pid'])
                self.assertNotEqual(restored['receipt'], original['receipt'])
                self.assertNotEqual(restored['receipt'], incoming_receipt)
                self.assertEqual((bot / 'firstmate-pin').read_text(), str(saved) + '\n')
            finally:
                if escaped and processes.same(escaped, processes.kernel(escaped['pid'])):
                    os.kill(escaped['pid'], signal.SIGKILL)
                if stray and stray.poll() is None:
                    stray.terminate()
                    stray.wait(timeout=5)
                if forwarding and forwarding.poll() is None:
                    forwarding.terminate()
                    forwarding.wait(timeout=10)
                run('tmux', '-S', socket, 'kill-server', check=False)
                run('python3', str(code / 'tests/fixtures/helm-orca.py'), 'cleanup', check=False)


if __name__ == '__main__':
    unittest.main()
