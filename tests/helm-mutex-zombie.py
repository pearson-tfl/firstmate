"""Actual stopped/live and zombie mutex owners; no admission grants are seeded."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

BIN = Path(sys.argv.pop(1)).resolve()


class ManagedMutex(unittest.TestCase):
    def test_zombie_owner_retires_but_stopped_live_owner_keeps_managed_mutex(self):
        with tempfile.TemporaryDirectory() as temporary:
            state = Path(temporary) / 'state'
            (state / '.helm').mkdir(parents=True, mode=0o700)
            lock = state / '.lock.acquire'
            env = dict(os.environ, FM_STATE_OVERRIDE=str(state))
            child = os.fork()
            if child == 0:
                os.execvpe('bash', ['bash', '-c',
                    '. "$1"; fm_lock_try_acquire "$2" || exit 1; kill -STOP "$BASHPID"',
                    '_', str(BIN / 'fm-wake-lib.sh'), str(lock)], env)
            try:
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    status = subprocess.run(['ps', '-o', 'stat=', '-p', str(child)],
                                            capture_output=True, text=True).stdout.strip()
                    if status.startswith('T') and (lock / 'pid').exists():
                        break
                    time.sleep(.02)
                else:
                    self.fail('actual mutex owner did not stop')
                command = ['bash', '-c', '. "$1"; fm_lock_try_acquire "$2" || exit 1; '
                           'fm_lock_release "$2"', '_', str(BIN / 'fm-wake-lib.sh'), str(lock)]
                self.assertNotEqual(subprocess.run(command, env=env).returncode, 0,
                                    'stopped, resumable owner is not dead')
                os.kill(child, signal.SIGKILL)
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    status = subprocess.run(['ps', '-o', 'stat=', '-p', str(child)],
                                            capture_output=True, text=True).stdout.strip()
                    if status.startswith('Z'):
                        break
                    time.sleep(.02)
                else:
                    self.fail('actual child did not become a zombie')
                os.kill(child, 0)  # Demonstrates why kill-zero alone is insufficient.
                (state / '.helm').rmdir()
                self.assertNotEqual(subprocess.run(command, env=env).returncode, 0,
                                    'legacy mutex behavior changed outside managed scope')
                (state / '.helm').mkdir(mode=0o700)
                self.assertEqual(subprocess.run(command, env=env).returncode, 0,
                                 'a proven zombie cannot retain the managed claim mutex')
                self.assertFalse((state / '.lock').exists(), 'mutex is not coordinator admission')
            finally:
                try:
                    os.kill(child, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                os.waitpid(child, 0)


unittest.main()
