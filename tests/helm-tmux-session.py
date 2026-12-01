"""Real private tmux/session signals; synthetic TERM-flush, not vendor proof."""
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

sys.path.insert(0, sys.argv.pop(1))
import fm_helm_process as processes

FORKER = '''import os,signal,subprocess,sys,time
from pathlib import Path
signal.signal(signal.SIGTERM,signal.SIG_IGN)
children=[]
deadline=time.monotonic()+20
while time.monotonic()<deadline:
    children=[p for p in children if p.poll() is None]
    if len(children)<20: children.append(subprocess.Popen(['sleep','30']))
    ready=Path(sys.argv[1])/'forker-ready'
    if not ready.exists():
        staging=ready.with_suffix('.tmp')
        staging.write_text(str(os.getpid()));staging.replace(ready)
    time.sleep(.02)
for child in children: child.terminate()
for child in children: child.wait()
'''
SEAT = '''import json,os,signal,subprocess,sys,time
from pathlib import Path
root=Path(sys.argv[1])
def flush(signum,frame):
    with (root/'session.json').open('w') as stream:
        json.dump({'conversation':'original-private-fixture','pid':os.getpid()},stream)
        stream.flush();os.fsync(stream.fileno())
    raise SystemExit(0)
signal.signal(signal.SIGTERM,flush)
child=subprocess.Popen([sys.executable,'-c',sys.argv[2],str(root)],preexec_fn=os.setpgrp)
if sys.argv[3]=='escape':
    # Non-Apple escapee: macOS 27 hides Apple binaries' environments (census residual).
    escaped=subprocess.Popen([sys.executable,'-c','import time;time.sleep(30)'],start_new_session=True)
    (root/'escape.pid').write_text(str(escaped.pid))
(root/'ready').write_text(str(child.pid))
while True: time.sleep(.02)
'''


def await_file(path):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        # The seat writes 'ready' non-atomically; an empty read is not yet published.
        if path.exists() and (text := path.read_text()):
            return int(text)
        time.sleep(.01)
    raise AssertionError('actual private actor did not publish ' + str(path))


class TmuxSession(unittest.TestCase):
    def exercise(self, escape):
        with tempfile.TemporaryDirectory(prefix='helm-session.') as temporary:
            root = Path(temporary).resolve()  # product compares resolved homes (/private/var on macOS)
            home = root / 'home'
            home.mkdir()
            socket = str(root / 'tmux.sock')
            escaped = None
            child_identity = None
            def tm(*args):
                return subprocess.check_output(['tmux', '-S', socket, '-f', '/dev/null',
                                                *args], text=True).strip()
            command = shlex.join(['env', 'FM_HOME=' + str(home), sys.executable,
                                  '-c', SEAT, str(root), FORKER,
                                  'escape' if escape else 'plain'])
            pane = tm('new-session', '-d', '-s', 'owned', '-P', '-F', '#{pane_id}', 'exec ' + command)
            try:
                tm('set-option', '-p', '-t', pane, 'remain-on-exit', 'on')
                other = tm('new-window', '-d', '-t', 'owned', '-P', '-F', '#{pane_id}', 'exec sleep 30')
                other_pid = int(tm('display-message', '-p', '-t', other, '#{pane_pid}'))
                server_pid = int(tm('display-message', '-p', '-t', pane, '#{pid}'))
                other_identity = processes.kernel(other_pid)
                server_identity = processes.kernel(server_pid)
                child = await_file(root / 'ready')
                self.assertEqual(await_file(root / 'forker-ready'), child)
                child_identity = processes.kernel(child)
                leader_pid = int(tm('display-message', '-p', '-t', pane, '#{pane_pid}'))
                leader = processes.kernel(leader_pid)
                self.assertEqual(leader['sid'], leader_pid)
                self.assertEqual(leader['pgid'], leader_pid)
                self.assertEqual(processes.kernel(child)['sid'], leader['sid'])
                self.assertNotEqual(processes.kernel(child)['pgid'], leader['pgid'])
                if escape:
                    escaped = processes.kernel(await_file(root / 'escape.pid'))
                    self.assertNotEqual(escaped['sid'], leader['sid'])
                result = processes.end_session(leader, grace=.3, timeout=5)
                self.assertEqual(result['remaining'], [])
                self.assertTrue(any(row['signal'] == signal.SIGKILL and row['sent']
                                    and row['pgid'] == child_identity['pgid']
                                    for row in result['signals']), 'stubborn forker missed KILL stage')
                self.assertGreater(len(result['members']), 2, 'no real forked descendant observed')
                self.assertIsNone(processes.kernel(leader_pid))
                flushed = json.loads((root / 'session.json').read_text())
                self.assertEqual(flushed['conversation'], 'original-private-fixture')
                self.assertEqual(flushed['pid'], leader_pid)
                self.assertTrue(processes.same(other_identity, processes.kernel(other_pid)))
                self.assertTrue(processes.same(server_identity, processes.kernel(server_pid)))
                consumers = processes.home_processes(home)  # Full strict 018 census.
                if escape:
                    self.assertTrue(processes.same(escaped, processes.kernel(escaped['pid'])))
                    self.assertEqual([row['pid'] for row in consumers], [escaped['pid']],
                                     'setsid actor must remain visible for controller refusal')
                else:
                    self.assertEqual(consumers, [])
            finally:
                # Fixture cleanup owns its escapee; product never chases it.
                if escaped and processes.same(escaped, processes.kernel(escaped['pid'])):
                    os.kill(escaped['pid'], signal.SIGKILL)
                if child_identity and processes.same(child_identity, processes.kernel(child_identity['pid'])):
                    os.killpg(child_identity['pgid'], signal.SIGKILL)
                tm('kill-server')

    def test_forking_session_ends_after_term_flush_without_touching_other_pane(self):
        self.exercise(False)

    def test_setsid_escapee_survives_and_strict_census_reports_it(self):
        self.exercise(True)


unittest.main()
