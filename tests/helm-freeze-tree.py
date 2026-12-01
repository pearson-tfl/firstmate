"""Fork at a real tree-inventory boundary; never fabricate process identity."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, sys.argv.pop(1))
import fm_helm_process as processes

CHILD = '''import os,sys,time
from pathlib import Path
root=Path(sys.argv[1])
(root/'child-ready').write_text(str(os.getpid()))
while not (root/'fork').exists(): time.sleep(.01)
pid=os.fork()
if pid:
    (root/'grandchild').write_text(str(pid))
while True: time.sleep(1)
'''
ROOT = '''import subprocess,sys,time
subprocess.Popen([sys.executable,'-c',sys.argv[1],sys.argv[2]])
while True: time.sleep(1)
'''


def await_file(path):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if path.exists():
            return int(path.read_text())
        time.sleep(.01)
    raise AssertionError('actual fixture child did not publish ' + str(path))


class FreezeTree(unittest.TestCase):
    def test_fork_between_inventory_and_freeze_is_frozen_without_touching_outsider(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            actor = subprocess.Popen([sys.executable, '-c', ROOT, CHILD, str(root)])
            outsider = subprocess.Popen(['sleep', '30'])
            try:
                await_file(root / 'child-ready')
                identity = processes.kernel(actor.pid)
                outsider_identity = processes.kernel(outsider.pid)
                real_tree = processes.tree
                observed = []

                def fork_after_real_inventory(pid):
                    rows = real_tree(pid)
                    if not observed:
                        (root / 'fork').touch()
                        observed.append(await_file(root / 'grandchild'))
                    return rows  # Unchanged actual kernel records, not forged grants.

                with patch.object(processes, 'tree', side_effect=fork_after_real_inventory):
                    frozen = processes.freeze_trees([identity])
                self.assertIn(observed[0], frozen,
                              'forked descendant escaped the original snapshot')
                for item in frozen.values():
                    self.assertTrue(processes.same(item, processes.kernel(item['pid'])))
                    state = subprocess.run(['ps', '-o', 'stat=', '-p', str(item['pid'])],
                                           capture_output=True, text=True).stdout.strip()
                    self.assertTrue(state.startswith('T'), state)
                self.assertTrue(processes.same(outsider_identity, processes.kernel(outsider.pid)))
                state = subprocess.run(['ps', '-o', 'stat=', '-p', str(outsider.pid)],
                                       capture_output=True, text=True).stdout.strip()
                self.assertFalse(state.startswith('T'), 'outside ancestry was frozen')
            finally:
                for item in reversed(processes.tree(actor.pid)):
                    if processes.same(item, processes.kernel(item['pid'])):
                        os.kill(item['pid'], signal.SIGKILL)
                if actor.poll() is None:
                    actor.kill()
                actor.wait()
                outsider.terminate()
                outsider.wait()

    def test_unfinished_freeze_resumes_only_previously_running_actors(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            actor = subprocess.Popen([sys.executable, '-c', ROOT, CHILD, str(root)])
            paused = subprocess.Popen(['sleep', '30'])
            try:
                await_file(root / 'child-ready')
                os.kill(paused.pid, signal.SIGSTOP)
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    if processes.kernel(paused.pid)['stopped']:
                        break
                    time.sleep(.01)
                else:
                    self.fail('actual second actor did not stop')
                identities = [processes.kernel(actor.pid), processes.kernel(paused.pid)]
                real_tree = processes.tree

                def slow_actual_inventory(pid):
                    rows = real_tree(pid)
                    time.sleep(.05)
                    return rows

                with patch.object(processes, 'tree', side_effect=slow_actual_inventory):
                    with self.assertRaisesRegex(OSError, 'quiescent'):
                        processes.freeze_trees(identities, timeout=.001)
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    if not processes.kernel(actor.pid)['stopped']:
                        break
                    time.sleep(.01)
                else:
                    self.fail('running actor remained frozen after refusal')
                self.assertTrue(processes.kernel(paused.pid)['stopped'],
                                'refusal resumed an actor already stopped before transfer')
            finally:
                for item in reversed(processes.tree(actor.pid)):
                    if processes.same(item, processes.kernel(item['pid'])):
                        os.kill(item['pid'], signal.SIGKILL)
                if actor.poll() is None:
                    actor.kill()
                actor.wait()
                paused.kill()
                paused.wait()


unittest.main()
