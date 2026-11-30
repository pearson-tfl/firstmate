"""Kernel process identity for coordinator admission (Linux and macOS only).

Never use display titles or second-resolution ps start times to authorize a
signal. Birth identity survives exec; it changes on PID reuse and across boot.
The arguments/environment are OS data, not text parsed out of a ps command line.
"""
import ctypes
import os
from pathlib import Path
import struct
import subprocess
import sys
import time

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


def kernel(pid):
    """Small immutable identity + parent, or None for an exited/zombie PID."""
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
                    'birth': [boot(), int(fields[19])]}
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
            raise OSError('unreadable kernel process identity: ' + str(pid))
        if info.status == 5:  # SZOMB
            return None
        return {'pid': pid, 'ppid': info.ppid, 'uid': info.uid,
                'birth': [boot(), info.seconds, info.microseconds]}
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
    out = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,euid='],
                                  text=True, timeout=5)
    rows = []
    for line in out.splitlines():
        values = line.split()
        if len(values) != 3 or not all(v.isdigit() for v in values):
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


def census(home):
    """Every live effective-owner process, without executable/name filters.

    Persistent unreadability is an incomplete census, never evidence that an
    actor is outside this home. process() bounds transient re-observations.
    """
    owner_uid = home.stat().st_uid
    rows = []
    inspected = 0
    for pid, _ in inventory(owner_uid):
        item = process(pid)
        if not item or item['uid'] != owner_uid:
            continue
        inspected += 1
        if item['env'].get('FM_HOME') and Path(item['env']['FM_HOME']).resolve() == home:
            rows.append(item)
    return {'owner_uid': owner_uid, 'inspected': inspected, 'consumers': rows}


def home_processes(home):
    return census(home)['consumers']


def visibility(home):
    observed = census(home)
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
