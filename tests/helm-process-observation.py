"""OS-read seam from the empty-argv counterexample; never an admission grant."""
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, sys.argv.pop(1))
import fm_helm_process as processes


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


unittest.main()
