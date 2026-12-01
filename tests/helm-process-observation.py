"""OS-read seam from the empty-argv counterexample; never an admission grant."""
import os
from pathlib import Path
import shutil
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, sys.argv.pop(1))
import fm_helm_process as processes
import fm_helm_transfer as transfer


class KernelObservation(unittest.TestCase):
    def observation_patch(self, persistent):
        """Inject a short OS observation, not a fabricated runtime identity."""
        reads = 0
        if sys.platform == 'linux':
            original = Path.read_bytes
            cmdline = Path('/proc', str(os.getpid()), 'cmdline')

            def observe(path):
                nonlocal reads
                if path == cmdline and (persistent or reads == 0):
                    reads += 1
                    return b''
                return original(path)

            return patch.object(Path, 'read_bytes', observe)
        original = processes.mac_args

        def observe(pid):
            nonlocal reads
            if pid == os.getpid() and (persistent or reads == 0):
                reads += 1
                return [], {}
            return original(pid)

        return patch.object(processes, 'mac_args', observe)

    def test_one_empty_read_resolves_with_the_actual_same_kernel_generation(self):
        expected = processes.process(os.getpid())
        with self.observation_patch(persistent=False):
            observed = processes.process(os.getpid())
        self.assertEqual(observed['argv'], expected['argv'])
        self.assertTrue(processes.same(observed, expected))
        self.assertEqual(observed['uid'], os.geteuid())

    def test_persistent_empty_read_refuses_and_names_the_unreadable_pid(self):
        with self.observation_patch(persistent=True):
            with self.assertRaisesRegex(OSError, 'process ' + str(os.getpid())
                                        + ' remains unreadable'):
                processes.process(os.getpid())


    def test_inventory_uses_a_column_bsd_ps_also_accepts(self):
        # macOS ps rejects procps-only keywords; mimic that at the real ps seam.
        real = shutil.which('ps')
        with tempfile.TemporaryDirectory() as shim:
            Path(shim, 'ps').write_text(
                '#!/bin/sh\ncase "$*" in *euid*) echo "ps: euid: keyword not found" >&2; exit 1;; esac\n'
                'exec ' + real + ' "$@"\n')
            os.chmod(Path(shim, 'ps'), 0o755)
            with patch.dict(os.environ, {'PATH': shim + os.pathsep + os.environ['PATH']}):
                rows = processes.inventory()
        self.assertIn(os.getpid(), [pid for pid, _ in rows])

class FakeDarwinLibc:
    """Negative kernel-read data only: an exiting flag can never grant anything."""

    def __init__(self, flag=0, status=0, size=648):
        self.flag, self.status, self.size = flag, status, size

    def proc_pidinfo(self, *unused):
        return 0  # the kernel refuses to describe the process

    def sysctl(self, mib, count, buf, size, *unused):
        if self.status:
            return self.status
        size._obj.value = self.size
        if self.size:
            struct.pack_into('=i', buf, 32, self.flag)
        return 0


class ExitingProcess(unittest.TestCase):
    def darwin(self, libc):
        return (patch.object(processes.ctypes, 'CDLL', lambda *a, **k: libc),
                patch.object(processes.sys, 'platform', 'darwin'),
                patch.object(processes, '_BOOT', 'test-boot'))

    def test_only_the_kernel_exiting_flag_counts_as_exiting(self):
        cases = {'P_WEXIT set': (FakeDarwinLibc(flag=0x6004), True),
                 'flag clear': (FakeDarwinLibc(flag=0x4004), False),
                 'short read': (FakeDarwinLibc(flag=0x2000, size=0), False),
                 'failed read': (FakeDarwinLibc(flag=0x2000, status=-1), False)}
        for name, (libc, expected) in cases.items():
            with self.subTest(name), patch.object(processes.ctypes, 'CDLL', lambda *a, **k: libc):
                self.assertIs(processes.mac_exiting(os.getpid()), expected)

    def test_unreadable_process_is_gone_only_when_flagged_exiting(self):
        exiting, other = self.darwin(FakeDarwinLibc(flag=0x2000)), self.darwin(FakeDarwinLibc())
        with exiting[0], exiting[1], exiting[2]:
            self.assertIsNone(processes.kernel(os.getpid()))
        with other[0], other[1], other[2]:
            with self.assertRaisesRegex(OSError, 'unreadable kernel process identity'):
                processes.kernel(os.getpid())


class PaneServerGone(unittest.TestCase):
    def test_snapshot_refuses_cleanly_when_the_tmux_server_reads_as_gone(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary, 'home')
            state = home / 'state'
            state.mkdir(parents=True)
            (state / '.lock').write_text('lock')
            (state / '.lock-session').write_text('session\n')
            leader = {'pid': 111, 'ppid': 1, 'uid': os.getuid(), 'birth': ['boot', 1],
                      'sid': 111, 'pgid': 111, 'stopped': False}
            item = dict(leader, argv=['/usr/local/bin/claude'],
                        env={'FM_HOME': str(home), 'FM_LOCK_HOLDER': 'claude'})
            owner = {'transport': 'tmux', 'hook_adopted': True, 'kernel': dict(leader),
                     'session': 'session'}
            subject = object.__new__(transfer.Transfer)
            subject.h = SimpleNamespace(home=home, state=state, owner=lambda: owner,
                                        claim=lambda unused: None)
            subject.args = SimpleNamespace(pane='%0', socket='private')
            # kernel() returns None for a server that exited or is flagged exiting.
            subject.pane = lambda unused: {'dead': False, 'pid': 111, 'pane': '%0', 'server': None}
            with patch.object(transfer.processes, 'tree', return_value=[leader]), \
                    patch.object(transfer.processes, 'process', return_value=item), \
                    patch.object(transfer.processes, 'ancestor', return_value=False), \
                    patch.object(transfer.processes, 'kernel', return_value=leader):
                with self.assertRaisesRegex(transfer.Refused, 'unprovable or foreign'):
                    subject.snapshot()


unittest.main()
