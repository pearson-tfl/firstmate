"""Admission-hook serialization only; no owner/receipt or native grant fixture."""
import json
from pathlib import Path
import shlex
import sys
import tempfile
import unittest

sys.path.insert(0, sys.argv.pop(1))
import fm_helm


class NativeSettings(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = fm_helm.Home(self.temp.name)
        self.home.private.mkdir(parents=True, mode=0o700)
        self.entry = ['bash', str(fm_helm.ROOT / 'fm-helm-transfer.sh')]

    def merge(self, settings, generation):
        command = self.home.hook_command(
            ['claude', '--settings', json.dumps(settings)], generation)
        self.assertFalse((self.home.private / 'owner.json').exists())
        return json.loads(Path(command[-1]).read_text())

    def assert_canonical(self, settings, generation):
        for event, action in [('UserPromptSubmit', 'hook-owned'),
                              ('PreToolUse', 'hook-owned'),
                              ('PreSkillShellCommand', 'hook-owned'),
                              ('SessionStart', 'hook-adopt')]:
            entries = settings['hooks'][event]
            managed = [(entry, item) for entry in entries for item in entry['hooks']
                       if shlex.split(item.get('command', ''))[:3]
                       == self.entry + [action]]
            self.assertEqual(len(managed), 1, event)
            entry, item = managed[0]
            self.assertEqual(item['type'], 'command')
            if action == 'hook-owned':
                self.assertEqual(item.get('onFailure'), 'block')
                self.assertEqual(item['timeout'], 15)
            self.assertFalse(item.get('async'))
            self.assertFalse(item.get('asyncRewake'))
            self.assertEqual(set(entry), {'hooks'}, event)
            words = shlex.split(item['command'])
            self.assertEqual(words[:5], self.entry + [action, '--generation', generation])
            if action == 'hook-owned':
                self.assertEqual(words[-3:], ['||', 'exit', '2'])

    def test_caller_cannot_weaken_filter_or_background_an_owned_guard(self):
        for current_generation in (False, True):
            for policy in ({'onFailure': 'continue'}, {'async': True},
                           {'asyncRewake': True}, {'timeout': 0}):
                with self.subTest(current_generation=current_generation, policy=policy):
                    command = self.entry + ['hook-owned']
                    if current_generation:
                        command += ['--generation', 'current']
                    guard = shlex.join(command) + ' || exit 2'
                    unrelated = {'type': 'command', 'command': 'echo caller-hook'}
                    settings = {'permissions': {'allow': ['Read']}, 'hooks': {}}
                    for event in ('UserPromptSubmit', 'PreToolUse', 'PreSkillShellCommand'):
                        settings['hooks'][event] = [{'matcher': 'never-matches', 'hooks': [
                            dict(type='command', command=guard, **policy), unrelated]}]
                    result = self.merge(settings, 'current')
                    self.assert_canonical(result, 'current')
                    self.assertEqual(result['permissions'], settings['permissions'])
                    for event in settings['hooks']:
                        self.assertEqual(result['hooks'][event][0],
                                         {'matcher': 'never-matches', 'hooks': [unrelated]})

    def test_rebuild_retires_old_generated_hooks_without_growing_or_stale_guards(self):
        adopt = shlex.join(self.entry + ['hook-adopt'])
        supplied = {'hooks': {'SessionStart': [{'matcher': 'never-matches', 'hooks': [
            {'type': 'command', 'command': adopt, 'async': True}]}]}}
        first = self.merge(supplied, 'first')
        second = self.merge(first, 'second')
        self.assert_canonical(first, 'first')
        self.assert_canonical(second, 'second')
        self.assertEqual(self.merge(second, 'second'), second)
        first_guard = first['hooks']['PreToolUse'][-1]['hooks'][0]['command']
        second_guard = second['hooks']['PreToolUse'][-1]['hooks'][0]['command']
        self.assertNotEqual(first_guard, second_guard)


unittest.main()
