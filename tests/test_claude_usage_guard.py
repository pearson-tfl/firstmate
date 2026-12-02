"""Firstmate's selection and Orca-reopen seams, without a real Claude launch.

Run: FM_CLAUDE_LOGIN_GUARD=/path/to/AHR/ops/account-swap/best-login.py
     python3 -m unittest discover -s tests -p test_claude_usage_guard.py
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ClaudeUsageGuard(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'account-rules').write_text('forbid 3\n')
        self.env = dict(os.environ, HOME=str(self.root), PATH=str(self.root) + ':' + os.environ['PATH'])
        self.guard = os.environ.get('FM_CLAUDE_LOGIN_GUARD')
        self.assertTrue(self.guard and Path(self.guard).is_file(), 'name the deployed AHR guard with FM_CLAUDE_LOGIN_GUARD')
        cswap = self.root / 'cswap'
        cswap.write_text('#!/usr/bin/env python3\nimport os,pathlib,sys\nassert sys.argv[1:] == ["list","--json"]\nprint((pathlib.Path(os.environ["HOME"])/"list.json").read_text())\n')
        cswap.chmod(0o755)
        child = self.root / 'claude'
        child.write_text('#!/bin/sh\necho unsafe-launch\n')
        child.chmod(0o755)

    def list(self, pct=None, number=1):
        usage = None if pct is None else {'fiveHour': {'pct': 10}, 'sevenDay': {'pct': pct}}
        row = {'number': number, 'usageStatus': 'unavailable' if usage is None else 'ok', 'usage': usage}
        (self.root / 'list.json').write_text(json.dumps({'schemaVersion': 1, 'accounts': [row]}))

    def pick(self):
        return subprocess.run(['bash', '-c', '. "$1" || exit; fm_account_rules_pick "$2" example', 'test', str(ROOT/'bin/fm-worker-account-lib.sh'), str(self.root)], env=self.env, text=True, capture_output=True, timeout=5)

    def test_unknown_and_95_are_not_room(self):
        for pct in (None, 95, 100):
            with self.subTest(pct=pct):
                self.list(pct)
                p = self.pick()
                self.assertNotEqual(p.returncode, 0, p.stdout)
                self.assertEqual(p.stdout, '')

    def test_room_is_accepted_and_three_is_never_selected(self):
        self.list(94.9)
        p = self.pick()
        self.assertEqual((p.returncode, p.stdout), (0, '1\n'), p.stderr)
        self.list(0, number=3)
        self.assertNotEqual(self.pick().returncode, 0)

    def test_raw_claude_selection_refuses_but_canonical_unpinned_selection_passes(self):
        config = self.root / 'empty-config'
        config.mkdir()
        for raw, code in (('', 0), ('claude -p fixture', 1)):
            with self.subTest(raw=raw):
                p = subprocess.run(['bash', '-c',
                                    '. "$1" || exit; fm_worker_account_select claude "$2" "" "$3" "$4"',
                                    'test', str(ROOT/'bin/fm-worker-account-lib.sh'),
                                    str(config), str(self.root/'claude'), raw],
                                   env=self.env, cwd=self.root, text=True,
                                   capture_output=True, timeout=5)
                self.assertEqual(p.returncode, code, p.stderr)
                self.assertEqual(p.stdout, '')
                if raw:
                    self.assertIn('raw Claude launches cannot enforce the login guard', p.stderr)

    def test_metadata_calls_bypass_usage_without_losing_args_or_exit_status(self):
        self.list(None)  # Sessions must refuse this same unreadable usage.
        receipt = self.root / 'metadata-argv.json'
        queried = self.root / 'usage-queried'
        self.env['METADATA_RECEIPT'] = str(receipt)
        (self.root/'claude').write_text('#!/usr/bin/env python3\nimport json,os,pathlib,sys\n'
                                      'pathlib.Path(os.environ["METADATA_RECEIPT"]).write_text(json.dumps(sys.argv[1:]))\n'
                                      'print("fixture metadata")\nsys.exit(17)\n')
        (self.root/'cswap').write_text('#!/usr/bin/env python3\nimport pathlib,sys\n'
                                     f'pathlib.Path({str(queried)!r}).touch()\nsys.exit(1)\n')
        env = dict(self.env, ORCA_TERMINAL_HANDLE='fixture')
        for args in (['--version'], ['auth', 'status']):
            with self.subTest(args=args):
                if receipt.exists():
                    receipt.unlink()
                p = subprocess.run(['bash', '-c', '. "$1"; shift; claude "$@"',
                                    'test', str(ROOT/'bin/fm-orca-claude-pin.sh'), *args],
                                   cwd=self.root, env=env, text=True,
                                   capture_output=True, timeout=5)
                self.assertEqual(p.returncode, 17, p.stderr)
                self.assertEqual(p.stdout, 'fixture metadata\n')
                self.assertEqual(json.loads(receipt.read_text()), args)
                self.assertFalse(queried.exists(), 'metadata must not query usage')

    def test_orca_reopen_does_not_start_unknown_claude(self):
        self.list(None)
        env = dict(self.env, ORCA_TERMINAL_HANDLE='fixture')
        env.pop('CLAUDE_CONFIG_DIR', None)
        p = subprocess.run(['bash', '-c', '. "$1"; claude --resume fixture', 'test', str(ROOT/'bin/fm-orca-claude-pin.sh')], cwd=self.root, env=env, text=True, capture_output=True, timeout=5)
        self.assertNotEqual(p.returncode, 0)
        self.assertNotIn('unsafe-launch', p.stdout)
