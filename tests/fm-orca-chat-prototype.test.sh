#!/usr/bin/env bash
# Portable executable-boundary tests for the opt-in Chat startup prototype.
# No live Orca, agent credentials, model calls, or shared worktrees are used.
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=tests/git-config-helpers.sh
. "$ROOT/tests/git-config-helpers.sh"
python3 - "$ROOT" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(sys.argv.pop())


class ChatLaunch(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='fm-chat-test-')
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.home = self.base / 'home'
        (self.home / 'config').mkdir(parents=True)
        self.workspace = self.base / 'seat'
        self.workspace.mkdir()
        self.brief = self.base / 'brief.md'
        self.brief.write_text('Read the assigned task.\n')
        self.fake = self.base / 'orca'
        self.fake.write_text('''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with open(os.environ['CALLS'], 'a') as f: f.write(json.dumps(args) + '\\n')
if args[:2] == ['account', 'list']:
 print(json.dumps({'ok': True, 'result': {'claude': {'activeAccountId': 'host-login', 'accounts': [{'id': 'host-login'}]}}}))
elif args[:2] == ['worktree', 'show']:
 print(json.dumps({'ok': True, 'result': {'worktree': {'id': 'repo::' + os.environ['WORKSPACE'], 'path': os.environ['WORKSPACE']}}}))
elif args[:2] == ['agent', 'launch']:
 mode = os.environ.get('MODE', '')
 if mode == 'lost':
  print('{"ok":false,"error":{"code":"launch_reply_lost","operationId":"op-1"}}')
  sys.exit(1)
 if mode == 'malformed':
  print('unparseable reply')
  sys.exit(0)
 outcome = {'kind': 'structured', 'handle': 'orca_session_id:chat-1', 'sessionId': 'chat-1'}
 if mode == 'terminal': outcome = {'kind': 'terminal', 'handle': 'term-1'}
 if mode == 'wrong-handle': outcome['handle'] = 'orca_session_id:other'
 if mode == 'unknown': outcome['kind'] = 'future-chat'
 print(json.dumps({'ok': True, 'result': {'worktreeId': 'repo::' + os.environ['WORKSPACE'], 'outcome': outcome, 'receipt': {'detail': 'Opened chat'}}}))
else:
 print(json.dumps({'ok': True, 'result': {}}))
''')
        self.fake.chmod(0o700)
        self.calls = self.base / 'calls'
        self.env = dict(os.environ, CALLS=str(self.calls), WORKSPACE=str(self.workspace))
        self.record = self.base / 'launch'

    def recorded_calls(self):
        return [json.loads(line) for line in self.calls.read_text().splitlines()]

    def launch(self, *args):
        return subprocess.run(['bash', str(ROOT / 'bin/fm-orca-chat-prototype.sh'),
                               '--home', str(self.home), '--workspace', str(self.workspace),
                               '--kind', 'secondmate', '--id', 'test-seat', '--agent', 'claude',
                               '--brief', str(self.brief), '--record', str(self.record), *args],
                              env=dict(self.env, FM_ORCA_CHAT_CLI=str(self.fake)),
                              text=True, capture_output=True)

    def test_scoped_environment_is_named_and_refused_before_launch(self):
        (self.home / 'config/launch-env-vault').write_text('not a credential\n')
        result = self.launch()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('config/launch-env-vault', result.stderr)
        self.assertIn('--backend tmux', result.stderr)
        self.assertFalse(self.calls.exists(), 'refusal must precede every Orca call')

    def test_chat_launch_separates_requested_pin_from_login_evidence(self):
        (self.home / 'config/claude-account').write_text('/requested-lane\n')
        result = self.launch('--model', 'test-model', '--effort', 'high')
        self.assertEqual(result.returncode, 0, result.stderr)
        meta = json.loads((self.record / 'metadata.json').read_text())
        self.assertEqual(meta['surface'], 'chat')
        self.assertEqual(meta['orca_session_id'], 'orca_session_id:chat-1')
        self.assertEqual(meta['requested_account'], '/requested-lane')
        self.assertEqual(meta['account_owner'], 'orca')
        self.assertEqual(meta['account'], 'unverified')
        self.assertEqual(meta['host_selection_before'], 'host-login')
        self.assertEqual(meta['host_selection_after'], 'host-login')
        launch = next(c for c in self.recorded_calls() if c[:2] == ['agent', 'launch'])
        self.assertEqual(launch[launch.index('--surface') + 1], 'chat')
        self.assertEqual(launch[launch.index('--model') + 1], 'test-model')
        self.assertNotIn('--prompt', launch, 'do not give work to a possible terminal fallback')
        self.assertEqual((self.home / 'config/claude-account').read_text(), '/requested-lane\n')

    def test_terminal_fallback_gets_no_task_and_preserves_receipt(self):
        self.env['MODE'] = 'terminal'
        result = self.launch()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('no task sent', result.stderr)
        receipt = json.loads((self.record / 'receipt.json').read_text())
        self.assertEqual(receipt['result']['outcome']['handle'], 'term-1')
        self.assertFalse(any(c[:2] == ['orchestration', 'send'] for c in self.recorded_calls()))
        self.assertFalse((self.record / 'metadata.json').exists())

    def test_lost_launch_keeps_recovery_id_and_cannot_launch_twice(self):
        self.env['MODE'] = 'lost'
        result = self.launch()
        self.assertNotEqual(result.returncode, 0)
        raw = json.loads((self.record / 'launch-response.json').read_text())
        self.assertIn('op-1', raw['stdout'])
        again = self.launch()
        self.assertNotEqual(again.returncode, 0)
        self.assertEqual(sum(c[:2] == ['agent', 'launch'] for c in self.recorded_calls()), 1)

    def test_permission_tool_and_extension_declarations_are_refused(self):
        for name in ('claude-permission-mode', 'codex-permission-mode', 'codex-approval-mode',
                     'crew-exclude-tools', 'crew-workflows', 'loadout-command',
                     'launch-env-allowlist', 'launch-env-tmux-session', 'worker-tmux-dir'):
            with self.subTest(setting=name):
                path = self.home / 'config' / name
                path.write_text('configured\n')
                result = self.launch()
                path.unlink()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('config/' + name, result.stderr)
                self.assertFalse(self.calls.exists())

    def test_unrecognised_receipt_never_mails_work(self):
        for mode in ('malformed', 'wrong-handle', 'unknown'):
            with self.subTest(mode=mode):
                self.env['MODE'] = mode
                self.record = self.base / ('record-' + mode)
                result = self.launch()
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue((self.record / 'request.json').exists())
                self.assertTrue((self.record / 'launch-response.json').exists())
                self.assertFalse((self.record / 'metadata.json').exists())
        self.assertFalse(any(c[:2] == ['orchestration', 'send'] for c in self.recorded_calls()))

    def test_unknown_cli_setting_is_not_silently_discarded(self):
        result = self.launch('--extension', 'some-extension')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('--extension', result.stderr)
        self.assertFalse(self.calls.exists())

    def test_primary_copy_is_not_accepted_as_worker_workspace(self):
        subprocess.run(['git', 'init', '-q', str(self.workspace)], check=True)
        project = self.base / 'other'
        project.mkdir()
        result = self.launch('--kind', 'ship', '--project', str(project))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('primary checkout', result.stderr)
        self.assertFalse(self.calls.exists())

    def test_record_is_private_and_existing_record_refuses_a_second_launch(self):
        self.assertEqual(self.launch().returncode, 0)
        self.assertEqual(self.record.stat().st_mode & 0o777, 0o700)
        self.assertEqual((self.record / 'metadata.json').stat().st_mode & 0o777, 0o600)
        self.assertNotEqual(self.launch().returncode, 0)
        self.assertEqual(sum(c[:2] == ['agent', 'launch'] for c in self.recorded_calls()), 1)

    def test_secondmate_override_is_recorded_instead_of_home_pin(self):
        (self.home / 'config/claude-account').write_text('/home-pin\n')
        override = self.home / 'config/secondmate-accounts/test-seat/claude-account'
        override.parent.mkdir(parents=True)
        override.write_text('/seat-pin\n')
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stderr)
        meta = json.loads((self.record / 'metadata.json').read_text())
        self.assertEqual(meta['requested_account'], '/seat-pin')
        self.assertEqual(meta['account'], 'unverified')

    def test_pi_provider_restriction_is_refused_before_any_orca_call(self):
        for scoped in (False, True):
            with self.subTest(scoped=scoped):
                pin = self.home / 'config/pi-account'
                if scoped:
                    pin = self.home / 'config/secondmate-accounts/test-seat/pi-account'
                    pin.parent.mkdir(parents=True)
                pin.write_text('/pi-login\nallowed-provider\n')
                result = self.launch('--agent', 'pi', '--model', 'forbidden/model')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('pi-account provider allowlist', result.stderr)
                self.assertIn('--backend tmux', result.stderr)
                self.assertFalse(self.calls.exists())


unittest.main()
PY
