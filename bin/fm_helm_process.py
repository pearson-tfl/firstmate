"""Kernel process identity for coordinator admission (Linux and macOS only).

Never use display titles or second-resolution ps start times to authorize a
signal. Birth identity survives exec; it changes on PID reuse and across boot.
The arguments/environment are OS data, not text parsed out of a ps command line.
"""
import ctypes
import os
from pathlib import Path
import signal
import struct
import subprocess
import sys
import time

sys.dont_write_bytecode = True
from fm_path_identity import same_folder  # noqa: E402

_BOOT = None
OBSERVATION_ATTEMPTS = 7
OBSERVATION_INTERVAL = .2


class BsdInfo(ctypes.Structure):
    _fields_ = ([(name, ctypes.c_uint32) for name in (
        'flags', 'status', 'xstatus', 'pid', 'ppid', 'uid', 'gid', 'ruid',
        'rgid', 'svuid', 'svgid', 'reserved')]
        + [('comm', ctypes.c_char * 16), ('name', ctypes.c_char * 32)]
        + [(name, ctypes.c_uint32) for name in (
            'nfiles', 'pgid', 'pjobc', 'tdev', 'tpgid')]
        + [('nice', ctypes.c_int32), ('seconds', ctypes.c_uint64),
           ('microseconds', ctypes.c_uint64)])


def boot():
    global _BOOT
    if _BOOT is None:
        if sys.platform == 'linux':
            _BOOT = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        elif sys.platform == 'darwin':
            _BOOT = subprocess.check_output(
                ['/usr/sbin/sysctl', '-n', 'kern.bootsessionuuid'],
                text=True, timeout=5).strip()
        else:
            raise OSError('coordinator admission supports Linux and macOS only')
        if not _BOOT:
            raise OSError('kernel boot identity unavailable')
    return _BOOT


def pairs(values):
    result = {}
    for raw in values:
        if not raw:
            break
        key, sep, value = os.fsdecode(raw).partition('=')
        if not sep:
            raise OSError('unreadable process environment')
        result[key] = value
    return result


def mac_args(pid):
    libc = ctypes.CDLL(None, use_errno=True)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0):
        raise OSError(ctypes.get_errno(), 'kernel process arguments unavailable')
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0):
        raise OSError(ctypes.get_errno(), 'kernel process arguments unavailable')
    raw = buf.raw[:size.value]
    if len(raw) < 4:
        raise OSError('short kernel process arguments')
    argc = struct.unpack('=i', raw[:4])[0]
    _, sep, rest = raw[4:].partition(b'\0')
    values = rest.lstrip(b'\0').split(b'\0')
    if not sep or argc < 1 or len(values) <= argc:
        raise OSError('invalid kernel argument count')
    return [os.fsdecode(v) for v in values[:argc]], pairs(values[argc:])


def mac_kinfo(pid):
    """Kernel process-table record (as ps reads it), readable for any owner.

    None when the sysctl fails, is short or names another PID, so callers keep
    refusing. Offsets: 64-bit struct kinfo_proc, checked against ps.
    """
    libc = ctypes.CDLL(None, use_errno=True)
    mib = (ctypes.c_int * 4)(1, 14, 1, pid)  # CTL_KERN, KERN_PROC, KERN_PROC_PID
    buf = ctypes.create_string_buffer(648)  # sizeof(struct kinfo_proc)
    size = ctypes.c_size_t(ctypes.sizeof(buf))
    if libc.sysctl(mib, 4, buf, ctypes.byref(size), None, 0) or size.value != ctypes.sizeof(buf):
        return None
    seconds, microseconds = struct.unpack_from('=qi', buf.raw, 0)  # p_starttime
    flag, status, recorded = struct.unpack_from('=iBxxxi', buf.raw, 32)  # p_flag, p_stat, p_pid
    if recorded != pid:
        return None
    ppid, pgid = struct.unpack_from('=ii', buf.raw, 560)  # e_ppid, e_pgid
    return {'pid': pid, 'ppid': ppid, 'uid': struct.unpack_from('=I', buf.raw, 420)[0],  # cr_uid
            'birth': [seconds, microseconds], 'stopped': status == 4, 'pgid': pgid,
            'exiting': bool(flag & 0x2000)}  # P_WEXIT


def mac_exiting(pid):
    """True only when the kernel sets P_WEXIT; any other state stays unreadable."""
    record = mac_kinfo(pid)
    return bool(record and record['exiting'])

def kernel(pid):
    """Immutable identity plus observed parent/stop state; None for dead PIDs."""
    pid = int(pid)
    if pid < 1:
        return None
    if sys.platform == 'linux':
        try:
            proc = Path('/proc') / str(pid)
            row = (proc / 'stat').read_bytes()
            fields = row[row.rfind(b')') + 1:].split()
            if fields[0] in (b'Z', b'X', b'x'):
                return None
            # proc inode ownership changes for nondumpable processes; it is
            # not the task's effective credential. Uid lists real/effective/
            # saved/filesystem IDs in that order, from the kernel status API.
            credentials = [line.split()[1:] for line in (proc / 'status').read_bytes().splitlines()
                           if line.startswith(b'Uid:')]
            if len(credentials) != 1 or len(credentials[0]) != 4:
                raise OSError('kernel effective UID unavailable: ' + str(pid))
            return {'pid': pid, 'ppid': int(fields[1]), 'uid': int(credentials[0][1]),
                    'birth': [boot(), int(fields[19])], 'stopped': fields[0] in (b'T', b't'),
                    'pgid': int(fields[2]), 'sid': int(fields[3])}
        except (FileNotFoundError, ProcessLookupError):
            return None
    if sys.platform == 'darwin':
        info = BsdInfo()
        libc = ctypes.CDLL(None)
        size = libc.proc_pidinfo(pid, 3, ctypes.c_uint64(0),
                                ctypes.byref(info), ctypes.sizeof(info))
        if size != ctypes.sizeof(info):
            # ESRCH is absence; unreadable extant processes are never dead proof.
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return None
            except PermissionError:
                pass  # extant, owned by another user (login, launchd)
            record = mac_kinfo(pid)
            if record is None:
                raise OSError('unreadable kernel process identity: ' + str(pid))
            if record['exiting']:
                return None  # kernel-flagged exiting, like a zombie: it cannot act
            try:
                sid = os.getsid(pid)
            except ProcessLookupError:
                return None
            except PermissionError:
                sid = None  # session of another user's process is not ours to read
            return dict({k: v for k, v in record.items() if k != 'exiting'},
                        birth=[boot(), *record['birth']], sid=sid)
        if info.status == 5:  # SZOMB
            return None
        try:
            sid = os.getsid(pid)
        except ProcessLookupError:
            return None
        return {'pid': pid, 'ppid': info.ppid, 'uid': info.uid,
                'birth': [boot(), info.seconds, info.microseconds], 'stopped': info.status == 4,
                'pgid': info.pgid, 'sid': sid}
    raise OSError('coordinator admission supports Linux and macOS only')


def same(left, right):
    return bool(left and right and all(left[k] == right[k]
                                      for k in ('pid', 'uid', 'birth')))


def process(pid):
    """Re-read transient OS observations without following a reused PID."""
    expected = None
    failure = 'kernel identity unavailable'
    for attempt in range(OBSERVATION_ATTEMPTS):
        try:
            before = kernel(pid)
            if not before or (expected and not same(expected, before)):
                return None
            expected = before
            if sys.platform == 'darwin':
                argv, env = mac_args(pid)
            else:
                root = Path('/proc') / str(pid)
                argv = [os.fsdecode(v) for v in (root / 'cmdline').read_bytes().split(b'\0')[:-1]]
                env = pairs((root / 'environ').read_bytes().split(b'\0'))
            if not same(expected, kernel(pid)):
                return None
            if not argv:
                raise OSError('live process has no readable kernel argv')
            return dict(before, argv=argv, env=env)
        except OSError as error:
            failure = str(error)
            try:
                after = kernel(pid)
                if not after or (expected and not same(expected, after)):
                    return None
            except OSError:
                pass
        if attempt + 1 < OBSERVATION_ATTEMPTS:
            time.sleep(OBSERVATION_INTERVAL)
    raise OSError('process ' + str(pid) + ' remains unreadable after '
                  + str(OBSERVATION_ATTEMPTS) + ' observations: ' + failure)


def ancestor(root, child):
    seen = set()
    while child and child not in seen and len(seen) < 128:
        if child == root:
            return True
        seen.add(child)
        item = kernel(child)
        child = item['ppid'] if item else None
    return False


def inventory(owner_uid=None):
    if owner_uid is None:
        owner_uid = os.geteuid()
    # `uid` is the effective UID in both BSD ps and procps; `euid` is procps-only.
    out = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,uid='],
                                  text=True, timeout=5)
    rows = []
    for line in out.splitlines():
        values = line.split()
        # macOS ps prints uid 4294967294 (nobody) as -2; it never matches owner_uid.
        if len(values) != 3 or not all(v.isdigit() for v in values[:2]) \
                or not values[2].removeprefix('-').isdigit():
            raise OSError('process inventory unreadable')
        pid, parent, uid = map(int, values)
        if uid == owner_uid:
            rows.append((pid, parent))
    if not rows:
        raise OSError('empty process inventory')
    return rows


def tree(root):
    rows = inventory()
    found = {int(root)}
    while True:
        more = {pid for pid, parent in rows if parent in found}
        if more <= found:
            break
        found |= more
    return [item for pid in sorted(found) if (item := kernel(pid))]


def session_members(sid, owner_uid):
    """Observe the whole kernel session, refusing foreign effective owners.

    Unlike the home census, this must examine all effective UIDs: an owned
    terminal session containing a setuid child is not a signalable grant.
    Environment and executable names play no part in session membership.
    """
    out = subprocess.check_output(['ps', '-axo', 'pid='], text=True, timeout=5)
    members = []
    for raw in out.split():
        if not raw.isdigit():
            raise OSError('session process inventory unreadable')
        pid = int(raw)
        try:
            if os.getsid(pid) != sid:
                continue
            item = kernel(pid)
        except ProcessLookupError:
            continue
        except OSError as error:
            raise OSError('cannot verify kernel session for PID ' + str(pid)) from error
        if not item or item['sid'] != sid:
            continue
        if item['uid'] != owner_uid:
            raise OSError('foreign effective owner in terminal session: ' + str(pid))
        if item['pgid'] <= 1:
            raise OSError('unsafe terminal process group: ' + str(item['pgid']))
        members.append(item)
    return members


def end_session(leader, *, witnesses=(), grace=2, timeout=12, record=None):
    """End a receipt/pane-bound caller's exact kernel session, never chase it.

    Caller owns endpoint/receipt authorization. This primitive accepts only
    an observed session leader generation outside the operator's session.
    Birth witnesses allow recovery after TERM has already reaped the leader.
    A setsid escapee is outside this scope and remains for the strict census.
    """
    sid = leader['sid']
    if (sid <= 1 or sid != leader['pid'] or leader['pgid'] != sid
            or leader['uid'] != os.geteuid() or os.getsid(0) == sid):
        raise OSError('terminal session is not a distinct owned pane generation')
    report = {'leader': leader, 'sid': sid, 'members': list(witnesses),
              'signals': [], 'remaining': []}
    deadline = time.monotonic() + timeout

    def observe():
        current = kernel(leader['pid'])
        if current and not same(leader, current):
            raise OSError('pane leader PID reused; refusing session signals')
        if current and (current['sid'] != sid or current['pgid'] != sid):
            raise OSError('pane leader session/group changed')
        rows = session_members(sid, leader['uid'])
        if rows and not current and not any(same(old, now)
                                              for old in report['members'] for now in rows):
            raise OSError('terminal session epoch has no surviving birth witness')
        for item in rows:
            if not any(same(item, old) for old in report['members']):
                report['members'].append(item)
        report['remaining'] = rows
        if record:
            record(report)
        return rows

    def signal_group(pgid, signum):
        # Re-observe immediately before each syscall: PGID integers alone
        # never authorize a signal after the original group has disappeared.
        rows = [item for item in observe() if item['pgid'] == pgid]
        if not rows:
            return
        witness = None
        for item in rows:
            try:
                if (same(item, kernel(item['pid'])) and os.getsid(item['pid']) == sid
                        and os.getpgid(item['pid']) == pgid):
                    witness = item
                    break
            except ProcessLookupError:
                continue
        if not witness:
            if not any(item['pgid'] == pgid for item in observe()):
                return
            raise OSError('process group lost its kernel witness before signal')
        intent = {'pgid': pgid, 'signal': signum, 'witness': witness, 'sent': False}
        report['signals'].append(intent)
        if record:
            record(report)
        try:
            os.killpg(pgid, signum)
            intent['sent'] = True
        except ProcessLookupError:
            pass
        if record:
            record(report)

    while time.monotonic() < deadline:
        rows = observe()
        if not rows:
            return report
        groups = sorted({item['pgid'] for item in rows})
        for pgid in groups:
            signal_group(pgid, signal.SIGTERM)
        until = min(time.monotonic() + grace, deadline)
        while time.monotonic() < until:
            if not observe():
                return report
            time.sleep(.05)
        for pgid in groups:
            signal_group(pgid, signal.SIGKILL)
        # New groups born during the grace get their own TERM/grace pass.
        time.sleep(.02)
    if not observe():
        return report
    raise OSError('terminal session did not end; exact claim retained')


def freeze_trees(roots, timeout=3):
    """Reach a stopped, birth-verified ancestry closure or resume and refuse.

    Home/receipt policy belongs to the caller. No executable or environment
    label can add an outside process to this set. Preserve first-observed
    stop state so failure does not resume an already-stopped actor.
    """
    expected = {}
    deadline = time.monotonic() + timeout

    def remember(item):
        previous = expected.get(item['pid'])
        if previous and not same(previous, item):
            raise OSError('PID reused while freezing coordinator tree')
        if item['uid'] != os.getuid() or ancestor(item['pid'], os.getpid()):
            raise OSError('stop target is not a distinct owned process')
        expected.setdefault(item['pid'], item)

    try:
        while time.monotonic() < deadline:
            for root in roots:
                current = kernel(root['pid'])
                if current and not same(root, current):
                    raise OSError('PID reused; refusing signal to replacement process')
                if current:
                    remember(current)
            # Freeze roots first, then repeatedly discover/freeze descendants.
            # A single inventory can miss a child forked before SIGSTOP takes.
            for actor in list(expected.values()):
                current = kernel(actor['pid'])
                if current and not same(actor, current):
                    raise OSError('PID reused before coordinator freeze')
                if current and not current['stopped']:
                    try:
                        os.kill(actor['pid'], signal.SIGSTOP)
                    except ProcessLookupError:
                        pass
            stopped = True
            for actor in expected.values():
                current = kernel(actor['pid'])
                if current and not same(actor, current):
                    raise OSError('PID reused during coordinator freeze')
                if current and not current['stopped']:
                    stopped = False
            before = len(expected)
            for root in roots:
                current = kernel(root['pid'])
                if current and not same(root, current):
                    raise OSError('PID reused during coordinator discovery')
                if current:
                    for actor in tree(root['pid']):
                        remember(actor)
            if stopped and len(expected) == before:
                return expected
            time.sleep(.02)
        raise OSError('coordinator tree did not become quiescent; claim retained')
    except BaseException:
        resume_frozen(expected.values())
        raise


def resume_frozen(actors):
    """Resume only first-observed running identities, trying every known actor."""
    unreadable = []
    for actor in actors:
        if actor['stopped']:
            continue
        try:
            if same(actor, kernel(actor['pid'])):
                os.kill(actor['pid'], signal.SIGCONT)
        except ProcessLookupError:
            pass
        except OSError:
            unreadable.append(str(actor['pid']))
    if unreadable:
        raise OSError('cannot verify/resume frozen PIDs: ' + ','.join(unreadable))


def user_manager(uid):
    """The systemd user manager PID 1 names for user@UID.service, or None.

    Birth-checked: the same kernel generation is read on both sides of the
    second query, so the PID it named was this process throughout.
    """
    def named():
        result = subprocess.run(['systemctl', 'show', 'user@%d.service' % uid,
                                 '-p', 'MainPID', '--value'],
                                capture_output=True, text=True, timeout=5)
        value = result.stdout.strip()
        return int(value) if result.returncode == 0 and value.isdigit() else 0
    try:
        pid = named()
        before = kernel(pid) if pid > 1 else None
        if not before or before['uid'] != uid or named() != pid:
            return None
        return before if same(before, kernel(pid)) else None
    except (OSError, subprocess.SubprocessError):
        return None


def root_created(pid, manager):
    """True only on root-authored proof that root code created this process.

    Linux only. Proof is the user manager PID 1 names (manager, birth-checked),
    its PAM helper (a manager child still in the manager's session; services get
    their own), or a live root-owned parent other than PID 1 born before it.
    Residual risk: a root subreaper other than PID 1 (e.g. a container shim)
    can adopt a user orphan, and a root launcher (sudo, su) can exec a
    user-chosen program; the kernel exposes neither, so a non-dumpable process
    reached that way is skipped too.
    """
    item = kernel(pid)
    if sys.platform != 'linux' or not item:
        return False
    if manager and same(manager, kernel(manager['pid'])) and (
            same(item, manager) or (item['ppid'] == manager['pid']
                                    and item['sid'] == manager['sid'])):
        return True  # manager re-read live: a reused PID/SID grants nothing
    parent = kernel(item['ppid']) if item['ppid'] > 1 else None
    return bool(parent and parent['uid'] == 0 and parent['birth'][-1] <= item['birth'][-1]
                and same(item, after := kernel(pid)) and after['ppid'] == parent['pid'])


def census(home, roots=(), session=None):
    """Every live effective-owner process, without executable/name filters.

    Persistent unreadability is an incomplete census, never evidence that an
    actor is outside this home, unless root_created() proves root code made it.
    process() bounds transient re-observations.

    An empty environment (macOS 27 hides Apple binaries' environments: zsh,
    bash, sleep) counts inside when its live parent chain reaches a seat
    anchor - a caller's recorded root still at its recorded birth, or a process
    the environment places - or it sits in the caller's seat session (sid).
    One that neither places counts outside. Residual risk: an Apple binary that
    left the seat's descent and session (setsid, then its seat parent died and
    launchd adopted it) counts outside.
    """
    owner_uid = home.stat().st_uid
    rows = []
    hidden = []
    inspected = 0
    manager = False  # looked up once, only when an unreadable process needs it
    for pid, _ in inventory(owner_uid):
        try:
            item = process(pid)
        except OSError:
            if manager is False:
                manager = user_manager(owner_uid) if sys.platform == 'linux' else None
            if root_created(pid, manager):
                continue
            raise
        if not item or item['uid'] != owner_uid:
            continue
        inspected += 1
        if not item['env']:
            hidden.append(item)
        elif same_folder(item['env'].get('FM_HOME'), home):
            rows.append(item)
    anchors = [root['pid'] for root in roots if same(root, kernel(root['pid']))]
    anchors += [row['pid'] for row in rows]
    rows += [item for item in hidden
             if (session is not None and item['sid'] == session)
             or any(ancestor(anchor, item['pid']) for anchor in anchors)]
    return {'owner_uid': owner_uid, 'inspected': inspected, 'consumers': rows}


def home_processes(home, roots=(), session=None):
    return census(home, roots, session)['consumers']


def visibility(home, roots=(), session=None):
    observed = census(home, roots, session)
    return {'effective_uid': observed['owner_uid'], 'inspected': observed['inspected'],
            'home_consumers': len(observed['consumers']), 'complete': True,
            'platform': sys.platform, 'boot': boot(),
            'pid_namespace': (os.readlink('/proc/self/ns/pid')
                              if sys.platform == 'linux' else None)}


def cwd(pid):
    if sys.platform == 'linux':
        return str(Path('/proc', str(pid), 'cwd').resolve(strict=True))
    out = subprocess.check_output(['lsof', '-a', '-p', str(pid), '-d', 'cwd', '-Fn'],
                                  text=True, timeout=5)
    paths = [line[1:] for line in out.splitlines() if line.startswith('n')]
    if len(paths) != 1 or not Path(paths[0]).is_absolute():
        raise OSError('process working directory unavailable')
    return paths[0]
