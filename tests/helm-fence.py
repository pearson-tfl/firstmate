#!/usr/bin/env python3
"""Real common-fence contention; no coordinator or grant state is seeded."""
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

sys.path.insert(0, sys.argv.pop(1))
from fm_helm import Home, Refused

HOLDER = '''import sys
sys.path.insert(0,sys.argv[1])
from fm_helm import Home
with Home(sys.argv[2]).fence(blocking=True):
    print('RESOURCE_FENCE_HELD',flush=True)
    sys.stdin.readline()
'''


class FenceContention(unittest.TestCase):
    def test_operator_waits_for_actual_holder_while_cold_admission_stays_nonblocking(self):
        self.exercise(release_after=.2, timeout=2)

    def test_persistent_contention_is_bounded_without_changing_claim_or_journal(self):
        self.exercise(release_after=None, timeout=.12)

    def exercise(self, *, release_after, timeout):
        with tempfile.TemporaryDirectory(prefix='helm-fence.') as temporary:
            home = Home(temporary)
            holder = subprocess.Popen([sys.executable, '-c', HOLDER, sys.path[0], temporary],
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
            timer = None
            try:
                self.assertEqual(holder.stdout.readline().strip(), 'RESOURCE_FENCE_HELD')
                started = time.monotonic()
                with self.assertRaisesRegex(Refused, 'admission/transfer busy'):
                    with home.fence():
                        self.fail('cold admission replaced an actual resource holder')
                self.assertLess(time.monotonic() - started, .1)
                if release_after is not None:
                    def release():
                        holder.stdin.write('\n')
                        holder.stdin.flush()
                    timer = threading.Timer(release_after, release)
                    timer.start()
                started = time.monotonic()
                if release_after is None:
                    with self.assertRaisesRegex(Refused, 'admission/transfer busy'):
                        with home.fence(timeout=timeout):
                            self.fail('persistent holder was displaced')
                    self.assertGreaterEqual(time.monotonic() - started, timeout)
                    self.assertLess(time.monotonic() - started, 1)
                else:
                    with home.fence(timeout=timeout):
                        self.assertGreaterEqual(time.monotonic() - started, release_after - .05)
                self.assertFalse((home.state / '.lock').exists())
                self.assertFalse(home.private.exists(), 'resource serialization is not coordinator admission')
            finally:
                if timer:
                    timer.join(timeout=3)
                holder.stdin.close()
                holder.wait(timeout=3)
                holder.stdout.close()


if __name__ == '__main__':
    unittest.main()
