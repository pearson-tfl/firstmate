"""OS-read seam from the empty-argv counterexample; never an admission grant."""
import os
from pathlib import Path
import shutil
import signal
import struct
import subprocess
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

    def test_inventory_skips_a_negative_uid_row_from_macos_ps(self):
        # macOS ps prints nobody (uid 4294967294) as -2, e.g. distnoted.
        real = shutil.which('ps')
        with tempfile.TemporaryDirectory() as shim:
            Path(shim, 'ps').write_text(
                '#!/bin/sh\n' + real + ' "$@" || exit\necho "  384     1    -2"\n')
            os.chmod(Path(shim, 'ps'), 0o755)
            with patch.dict(os.environ, {'PATH': shim + os.pathsep + os.environ['PATH']}):
                rows = processes.inventory()
        pids = [pid for pid, _ in rows]
        self.assertIn(os.getpid(), pids)
        self.assertNotIn(384, pids)

def identity(pid, ppid, uid, born, sid=None):
    return {'pid': pid, 'ppid': ppid, 'uid': uid, 'birth': ['boot', born],
            'stopped': False, 'pgid': sid or pid, 'sid': sid or pid}


class UnreadableSameOwner(unittest.TestCase):
    """Dell shape: kernel-refused environ reads of root-created same-owner processes."""
    ME = os.geteuid()
    TABLE = {
        1: identity(1, 0, 0, 1),
        987: identity(987, 1, ME, 1029),           # user manager PID 1 names
        1031: identity(1031, 987, ME, 1032, 987),  # its PAM helper, manager session
        1500: identity(1500, 987, ME, 2000),       # a user service: own session
        88520: identity(88520, 1, 0, 3000),        # root sshd-session
        88528: identity(88528, 88520, ME, 3001),   # privilege-dropped child
        3511039: identity(3511039, 1, ME, 4000),   # op daemon, reparented to PID 1
        5000: identity(5000, 5001, ME, 6000),
        5001: identity(5001, 1, 0, 7000),          # root PID born after its "child"
    }

    def census(self, unreadable, manager=987):
        def process(pid):
            if pid in unreadable:
                raise OSError('process ' + str(pid) + ' remains unreadable: Permission denied')
            return dict(self.TABLE[pid], argv=['x'], env={})
        with tempfile.TemporaryDirectory() as home, \
                patch.object(processes.sys, 'platform', 'linux'), \
                patch.object(processes, 'inventory', return_value=[(p, 0) for p in unreadable]), \
                patch.object(processes, 'process', side_effect=process), \
                patch.object(processes, 'kernel', side_effect=self.TABLE.get), \
                patch.object(processes, 'user_manager', return_value=(
                    manager if isinstance(manager, dict) else self.TABLE.get(manager))):
            return processes.census(Path(home).resolve())

    def test_root_created_unreadable_processes_do_not_block_the_census(self):
        observed = self.census([987, 1031, 88528])
        self.assertEqual((observed['inspected'], observed['consumers']), (0, []))

    def test_unreadable_processes_that_could_carry_the_seat_still_refuse(self):
        cases = {'reparented user daemon': 3511039, 'user service of the manager': 1500,
                 'root parent born after the child': 5000}
        for name, pid in cases.items():
            with self.subTest(name), self.assertRaisesRegex(OSError, str(pid)):
                self.census([pid])
        with self.assertRaisesRegex(OSError, '987'):
            self.census([987], manager=None)  # no system-manager attestation
        stale = dict(self.TABLE[987], birth=['boot', 1])  # attested manager since replaced
        with self.assertRaisesRegex(OSError, '1031'):
            self.census([1031], manager=stale)

    def test_user_manager_is_the_birth_stable_pid_the_system_manager_names(self):
        def run(answer, kernel):
            with tempfile.TemporaryDirectory() as shim:
                Path(shim, 'systemctl').write_text('#!/bin/sh\n' + answer + '\n')
                os.chmod(Path(shim, 'systemctl'), 0o755)
                with patch.dict(os.environ, {'PATH': shim + os.pathsep + os.environ['PATH']}), \
                        patch.object(processes, 'kernel', side_effect=kernel):
                    return processes.user_manager(self.ME)
        manager = self.TABLE[987]
        self.assertEqual(run('echo 987', lambda pid: manager), manager)
        self.assertIsNone(run('echo 0', lambda pid: manager))
        self.assertIsNone(run('exit 1', lambda pid: manager))
        self.assertIsNone(run('echo 987', lambda pid: dict(manager, uid=0)))
        reads = iter([manager, dict(manager, birth=['boot', 9999])])
        self.assertIsNone(run('echo 987', lambda pid: next(reads)))


class HiddenEnvironment(unittest.TestCase):
    """macOS 27 shape: Apple binaries (zsh, bash, sleep) read with an empty environment."""
    ME = os.geteuid()

    def census(self, home, table, envs, **seat):
        def process(pid):
            return dict(table[pid], argv=['x'], env=envs.get(pid, {}))
        with patch.object(processes, 'inventory', return_value=[(p, 0) for p in table if p > 1]), \
                patch.object(processes, 'process', side_effect=process), \
                patch.object(processes, 'kernel', side_effect=table.get):
            return sorted(row['pid'] for row in processes.census(home, **seat)['consumers'])

    def test_empty_environment_is_placed_by_descent_or_session_else_outside(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary).resolve()
            table = {1: identity(1, 0, 0, 1),
                     10: identity(10, 1, self.ME, 10),        # seat python, FM_HOME readable
                     11: identity(11, 10, self.ME, 11, 11),   # its setsid Apple sleep
                     20: identity(20, 1, self.ME, 20),        # recorded root: Apple zsh
                     21: identity(21, 20, self.ME, 21),       # zsh's Apple child
                     30: identity(30, 1, self.ME, 30, 77),    # Apple binary in seat session
                     40: identity(40, 1, self.ME, 40),        # unrelated Terminal zsh
                     41: identity(41, 40, self.ME, 41)}       # its child
            envs = {10: {'FM_HOME': str(home)}}
            self.assertEqual(self.census(home, table, envs), [10, 11])
            self.assertEqual(self.census(home, table, envs, roots=[table[20]], session=77),
                             [10, 11, 20, 21, 30])
            reused = dict(table[20], birth=['boot', 999])  # recorded birth no longer live
            self.assertEqual(self.census(home, table, envs, roots=[reused]), [10, 11])
            readable = {**envs, 21: {'PATH': '/bin'}}  # readable env stays env-decided
            self.assertEqual(self.census(home, table, readable, roots=[table[20]]), [10, 11, 20])

    def test_a_home_named_through_a_second_folder_name_is_this_home(self):
        # A symlink, or a bind mount such as /Users/<user> over /home/<user>
        # (same device and inode, different realpath), names the same home.
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary).resolve() / 'home'
            home.mkdir()
            (home.parent / 'link').symlink_to(home)
            alias, other = str(home.parent / 'bind'), home.parent / 'other'
            other.mkdir()
            table = {1: identity(1, 0, 0, 1), 10: identity(10, 1, self.ME, 10),
                     20: identity(20, 1, self.ME, 20), 30: identity(30, 1, self.ME, 30)}
            envs = {10: {'FM_HOME': str(home.parent / 'link')}, 20: {'FM_HOME': alias},
                    30: {'FM_HOME': str(other)}}
            probe = os.stat

            def stat(path, *rest, **named):
                text = os.fspath(path)
                return probe(str(home) if text == alias else path, *rest, **named)
            with patch.object(os, 'stat', side_effect=stat):
                self.assertEqual(self.census(home, table, envs), [10, 20])


@unittest.skipUnless(sys.platform == 'darwin', "macOS hides Apple binaries' environments")
class LaunchdAdoptedAppleEscapee(unittest.TestCase):
    def test_residual_an_apple_escapee_adopted_by_launchd_counts_outside(self):
        # Accepted residual, pinned on the real kernel: nothing can place it.
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary).resolve()
            seat = subprocess.Popen(
                [sys.executable, '-c', 'import subprocess; print(subprocess.Popen('
                 '["/bin/sleep", "30"], start_new_session=True).pid, flush=True)'],
                env=dict(os.environ, FM_HOME=str(home)), stdout=subprocess.PIPE, text=True)
            escaped = int(seat.stdout.readline())
            seat.stdout.close()
            seat.wait()
            try:
                self.assertEqual(processes.process(escaped)['env'], {})
                self.assertEqual(processes.kernel(escaped)['ppid'], 1)
                self.assertNotIn(escaped, [row['pid'] for row in processes.home_processes(home)])
            finally:
                os.kill(escaped, signal.SIGKILL)


class FakeDarwinLibc:
    """Negative kernel-read data only: an exiting flag can never grant anything."""

    def __init__(self, flag=0, status=0, size=648, table=None):
        self.flag, self.status, self.size, self.table = flag, status, size, table

    def proc_pidinfo(self, *unused):
        return 0  # the kernel refuses to describe the process

    def sysctl(self, mib, count, buf, size, *unused):
        if self.status:
            return self.status
        pid = mib[3]
        if self.table is not None and pid not in self.table:
            size._obj.value = 0
            return 0
        size._obj.value = self.size
        if self.size:
            struct.pack_into('=qi', buf, 0, 1000 + pid, 7)  # p_starttime
            struct.pack_into('=iBxxxi', buf, 32, self.flag, 2, pid)  # p_flag, p_stat, p_pid
            if self.table is not None:
                ppid, uid = self.table[pid]
                struct.pack_into('=I', buf, 420, uid)  # e_ucred.cr_uid
                struct.pack_into('=ii', buf, 560, ppid, pid)  # e_ppid, e_pgid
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
        exiting = self.darwin(FakeDarwinLibc(flag=0x2000))
        both_refused = self.darwin(FakeDarwinLibc(status=-1))
        with exiting[0], exiting[1], exiting[2]:
            self.assertIsNone(processes.kernel(os.getpid()))
        with both_refused[0], both_refused[1], both_refused[2]:
            with self.assertRaisesRegex(OSError, 'unreadable kernel process identity'):
                processes.kernel(os.getpid())

    def test_ancestry_walk_reads_a_root_owned_ancestor_from_the_process_table(self):
        # Real chain: this test <- its parent <- grandparent. proc_pidinfo is
        # refused for all three; the parent is recorded as root-owned, as macOS
        # login and launchd are. The walk must still reach the grandparent.
        me, parent = os.getpid(), os.getppid()
        grand = int(subprocess.check_output(['ps', '-o', 'ppid=', '-p', str(parent)]).split()[0])
        table = {me: (parent, os.getuid()), parent: (grand, 0), grand: (1, os.getuid()), 1: (0, 0)}
        libc = FakeDarwinLibc(table=table)
        with self.darwin(libc)[0], self.darwin(libc)[1], self.darwin(libc)[2]:
            middle = processes.kernel(parent)
            self.assertEqual((middle['pid'], middle['ppid'], middle['uid']), (parent, grand, 0))
            self.assertTrue(processes.ancestor(grand, me))
            self.assertFalse(processes.ancestor(me, grand))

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
