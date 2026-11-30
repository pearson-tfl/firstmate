#!/usr/bin/env python3
"""Read-only restore proof.

Agent: <handle> <claude|codex> [session-id]; kernel environment plus native
resume identity. Shell: <handle> shell <pid> <tty> <workspace>; PID/tty must
already be attributed to the exact terminal, never inferred from its screen.
Create root: record-root <file> <handle> <processId> <workspace> atomically saves
Orca's local create PID and kernel birth. root-fields <file> <handle> prints
orca_process_id/orca_process_birth metadata. handle-root <file> <handle>
<workspace> saves the same record from the sole kernel root whose environment
names that exact handle, for a terminal Orca opened without a create PID.
root-shell <handle> <workspace> <file> identifies the same root's childless login shell without typing a probe;
it does not prove that the shell parser has no unfinished input.
Screen: empty-prompt <workspace> classifies a candidate bare rendered prompt;
truncated history is allowed. It cannot distinguish primary from continuation
input and is not authority to adopt or close a shell.
Picker: restore-pick <worktree-id> <path> <recorded-handle> [harness session];
read terminal-list JSON on stdin and print handle<TAB>orphaned, or exit 3 for
an empty list. Disconnected panes (`connected` false) are not live-agent
candidates and do not make proof ambiguous; a listing that is empty after
dropping them is the same as an empty list. A pane that omits connected still
refuses. <path> matches the listed folder by identity, not spelling. A pane carrying the exact live native session is picked over
the recorded handle, and any pane with an unverified agent process refuses;
a changed handle requires that identity. A pane other than the recorded one
whose agents all run a different valid session id (verdict elsewhere, exit 2)
is another seat's and is no candidate; exit 3 when no candidate remains.
Tree: tree <handle> <workspace>; print shell (exit 0) when that handle's process
tree is a login shell with no non-shell child, empty (exit 1) when no process
names the handle, or unverified (exit 2).
Census: session-census <claude|codex> <session-id> <seat-home>; print the PID
of every live process of that harness running the session on any endpoint, one
per line (nothing when none), exit 0. An unreadable process, a process in
<seat-home> that names no session id, or another harness exits 2.
Recorded shell: record-shell <file> <handle> <pid> <tty> <workspace> saves
Linux birth/tty identity from a fresh terminal's sourcing shell. Read-only
idle-shell <handle> <workspace> <file> refuses tty/session peers and descendants.
It reads stat/cmdline/cwd/fd facts, never process environments or terminal input.
Shell proof requires ps, lsof (cwd), and the existing kernel reader. Missing
or unreadable process facts refuse. Print alive or shell (exit 0), empty (1),
or unverified (2). Never print environments.
Post-removal tab verification reads the active local Orca profile's version-1
workspaceSession SQLite receipt; it is not pre-close input-state authority. Its profile index is under the standard Orca
app-support directory (macOS Library/Application Support, Linux XDG_CONFIG_HOME).
Read-only transactions check the exact close tombstone and remaining tab/resume
references; a renderer inventory alone cannot expose sleeping saved tabs.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.dont_write_bytecode = True
from fm_helm_process import inventory, kernel, process, same  # noqa: E402
from fm_path_identity import same_folder  # noqa: E402


def cwd(pid):
    if Path('/proc/self/cwd').exists():
        return os.readlink(f'/proc/{pid}/cwd')
    out = subprocess.check_output(['lsof', '-a', '-p', str(pid), '-d', 'cwd', '-F0n'], timeout=5)
    # lsof separates process/file sets with a newline even in NUL mode.
    fields = [part.removeprefix(b'\n') for part in out.split(b'\0')]
    names = [os.fsdecode(part[1:]) for part in fields if part.startswith(b'n')]
    if len(names) != 1:
        raise OSError('unreadable process cwd')
    return names[0]


def check_shell(handle, pid, tty, workspace):
    shell = process(int(pid))
    if not shell or shell['uid'] != os.geteuid():
        return 'unverified'
    argv = shell['argv']
    shells = ('zsh', 'bash', 'sh', 'dash', 'ksh', 'fish')
    if Path(argv[0].lstrip('-')).name not in shells:
        return 'unverified'
    login = argv[0].startswith('-')
    # A script, -c command, or stdin-script mode is not a prompt to adopt.
    for arg in argv[1:]:
        if arg in ('--login', '--interactive', '--noprofile', '--norc', '--no-config'):
            login = login or arg == '--login'
        elif arg.startswith('-') and len(arg) > 1 and set(arg[1:]) <= set('dfil'):
            login = login or 'l' in arg
        else:
            return 'unverified'
    if (not login or shell['stopped'] or shell['pgid'] != shell['pid']
            or shell['env'].get('ORCA_TERMINAL_HANDLE', handle) != handle
            or not os.path.samefile(cwd(shell['pid']), workspace)):
        return 'unverified'
    facts = subprocess.check_output(
        ['ps', '-p', str(shell['pid']), '-o', 'tpgid=,tty=,state='], text=True, timeout=5).split()
    if (len(facts) != 3 or facts[0] != str(shell['pgid'])
            or not tty.startswith('/dev/') or facts[1] != tty.removeprefix('/dev/')
            or not facts[2].startswith('S')):
        return 'unverified'
    rows = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,uid=,comm='], text=True, timeout=5)
    table = {}
    for line in rows.splitlines():
        fields = line.strip().split(None, 3)
        if len(fields) != 4 or not all(v.isdigit() for v in fields[:2]):
            raise OSError('unreadable process census')
        table[int(fields[0])] = (int(fields[1]), fields[2], fields[3])
    allowed = {shell['pid']: shell}
    if shell['sid'] != shell['pid']:
        # macOS Orca uses a root-owned /usr/bin/login session leader with one
        # user shell. Only that exact parent is allowed, not another child job.
        parent = kernel(shell['ppid'])
        if (not parent or parent['pid'] != shell['sid'] or parent['sid'] != parent['pid']
                or table.get(parent['pid'], (None, None, None))[2] != '/usr/bin/login'):
            return 'unverified'
        allowed[parent['pid']] = parent
    for other, (parent, _uid, _command) in table.items():
        if other in allowed:
            continue
        # Exact attribution fixes this PID/tty. Reject its jobs/session peers, not an
        # unrelated terminal session that happens to share the workspace cwd.
        if parent in allowed:
            return 'unverified'
        try:
            if os.getsid(other) == shell['sid']:
                return 'unverified'
        except ProcessLookupError:
            continue
    for before in allowed.values():
        after = kernel(before['pid'])
        if (not same(before, after) or after['stopped'] or after['ppid'] != before['ppid']
                or after['sid'] != before['sid'] or after['pgid'] != before['pgid']):
            return 'unverified'
    after = process(shell['pid'])
    if not same(shell, after) or after['argv'] != argv:
        return 'unverified'
    return 'shell'


def proc_stat(pid):
    """Linux kernel facts, including for nondumpable/other-user processes."""
    root = Path('/proc') / str(int(pid))
    try:
        raw = (root / 'stat').read_bytes()
    except (FileNotFoundError, ProcessLookupError):
        return None
    fields = raw[raw.rfind(b')') + 1:].split()
    if len(fields) < 20:
        raise OSError('incomplete process stat')
    if fields[0] in (b'Z', b'X', b'x'):
        return None
    return dict(pid=int(pid), state=fields[0].decode(), ppid=int(fields[1]),
                pgid=int(fields[2]), sid=int(fields[3]), tty_nr=int(fields[4]),
                tpgid=int(fields[5]), start=int(fields[19]))


def shell_identity(pid, tty, workspace):
    if sys.platform != 'linux' or not tty.startswith('/dev/'):
        raise ValueError('recorded idle-shell proof requires local Linux kernel facts')
    shell = proc_stat(pid)
    if not shell or shell['tty_nr'] == 0 or shell['pgid'] != shell['pid']:
        raise ValueError('not an interactive shell')
    root = Path('/proc') / str(int(pid))
    if root.stat().st_uid != os.geteuid() or not same_folder(cwd(pid), workspace):
        raise ValueError('shell owner or workspace changed')
    if (os.stat(root / 'fd/0').st_rdev != os.stat(tty).st_rdev
            or os.stat(tty).st_rdev != shell['tty_nr']):
        raise ValueError('shell tty changed')
    argv = [os.fsdecode(arg) for arg in (root / 'cmdline').read_bytes().split(b'\0')[:-1]]
    if not argv or Path(argv[0].lstrip('-')).name not in ('zsh', 'bash', 'sh', 'dash', 'ksh', 'fish'):
        raise ValueError('not a shell executable')
    login = argv[0].startswith('-')
    for arg in argv[1:]:
        if arg in ('--login', '--interactive', '--noprofile', '--norc', '--no-config'):
            login = login or arg == '--login'
        elif arg.startswith('-') and len(arg) > 1 and set(arg[1:]) <= set('dfil'):
            login = login or 'l' in arg
        else:
            raise ValueError('not a login prompt')
    if not login:
        raise ValueError('not a login shell')
    shell['boot'] = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
    if not shell['boot'] or shell['start'] != proc_stat(pid)['start']:
        raise ValueError('shell identity changed')
    return shell


def record_shell(record, handle, pid, tty, workspace):
    """Called by the freshly created terminal's own sourcing shell, before launch."""
    import tempfile
    shell = shell_identity(int(pid), tty, workspace)
    data = dict(handle=handle, workspace=workspace, tty=tty, shell=shell)
    path = Path(record)
    fd, temp = tempfile.mkstemp(prefix=path.name + '.', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(data, stream)
            stream.write('\n')
        os.replace(temp, path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def record_root(record, handle, pid, workspace):
    """Bind Orca create's local PTY root to its kernel birth, before launch."""
    import tempfile
    root = kernel(int(pid))
    if not root or not Path(workspace).is_dir():
        raise ValueError('create process identity unavailable')
    data = dict(handle=handle, workspace=workspace, root=root)
    path = Path(record)
    fd, temp = tempfile.mkstemp(prefix=path.name + '.', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(data, stream)
            stream.write('\n')
        os.replace(temp, path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def root_shell(handle, workspace, record):
    """Read-only proof from a create-recorded shell or macOS login parent.

    check_shell reads all owners' children/session peers, not just readable
    environments. Never substitute a same-cwd shell for the recorded PID.
    """
    data = json.loads(Path(record).read_text())
    if data['handle'] != handle or not same_folder(data['workspace'], workspace):
        return 'unverified'
    before = kernel(data['root']['pid'])
    if not same(data['root'], before) or before['stopped']:
        return 'unverified'
    rows = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,comm='], text=True, timeout=5)
    table = {}
    for row in rows.splitlines():
        fields = row.strip().split(None, 2)
        if len(fields) != 3 or not all(v.isdigit() for v in fields[:2]):
            raise OSError('unreadable process census')
        table[int(fields[0])] = (int(fields[1]), fields[2])
    pid = before['pid']
    if table.get(pid, (None, None))[1] == '/usr/bin/login':
        children = [child for child, (parent, _comm) in table.items() if parent == pid]
        if len(children) != 1:
            return 'unverified'
        pid = children[0]
    tty = subprocess.check_output(['ps', '-p', str(pid), '-o', 'tty='], text=True, timeout=5).strip()
    verdict = check_shell(handle, pid, '/dev/' + tty, workspace)
    return verdict if same(before, kernel(before['pid'])) else 'unverified'


def empty_prompt(workspace):
    """Classify candidate bare-prompt frames, not primary-prompt or empty-input
    state. A continuation prompt can render the same frame.
    """
    data = json.load(sys.stdin)
    terminal = data.get('result', {}).get('terminal', {})
    if (data.get('ok') is not True or terminal.get('source') != 'screen'
            or terminal.get('limited')):
        return False
    rows = terminal.get('tail')
    if not isinstance(rows, list) or not all(isinstance(row, str) for row in rows):
        return False
    lines = [row.rstrip() for row in rows if row.strip()]
    if not lines:
        return False
    last = lines[-1]
    if last in ('$', '%', '#') or re.fullmatch(r'bash-[0-9.]+[$#]', last):
        return True
    # The stock oh-my-zsh theme on Orca's macOS login shells. The complete
    # folder/branch prompt must match; text following it is an unsaved draft.
    folder = Path(workspace).resolve().name
    branch = subprocess.run(['git', '-C', workspace, 'symbolic-ref', '--short', 'HEAD'],
                            capture_output=True, text=True, timeout=5)
    suffix = ' git:(' + branch.stdout.strip() + ')' if branch.returncode == 0 else ''
    return last in ('➜  ' + folder + suffix, '➜  ' + folder + suffix + ' ✗')


def idle_shell(handle, workspace, record):
    """Accept only the launch-recorded shell with no tty/session peers or jobs.

    No environments, screen probes or inputs are read. Missing/changed identity
    and unreadable process stats refuse. The entire kernel table is considered,
    including other owners and nondumpable processes.
    """
    data = json.loads(Path(record).read_text())
    if data['handle'] != handle or not same_folder(data['workspace'], workspace):
        return 'unverified'
    before = shell_identity(data['shell']['pid'], data['tty'], workspace)
    keys = ('pid', 'ppid', 'pgid', 'sid', 'tty_nr', 'start', 'boot')
    if any(before[key] != data['shell'][key] for key in keys):
        return 'unverified'
    if before['state'] != 'S' or before['tpgid'] != before['pgid']:
        return 'unverified'
    table = {}
    for entry in Path('/proc').iterdir():
        if entry.name.isdigit():
            item = proc_stat(int(entry.name))
            if item:
                table[item['pid']] = item
    for item in table.values():
        if item['pid'] == before['pid']:
            continue
        if item['tty_nr'] == before['tty_nr'] or item['sid'] == before['sid']:
            return 'unverified'
        parent, seen = item['ppid'], set()
        while parent in table and parent not in seen:
            if parent == before['pid']:
                return 'unverified'
            seen.add(parent)
            parent = table[parent]['ppid']
    after = shell_identity(before['pid'], data['tty'], workspace)
    if (any(before[key] != after[key] for key in keys)
            or after['state'] != 'S' or after['tpgid'] != after['pgid']):
        return 'unverified'
    return 'shell'


def agents(harness):
    """Yield (item, actual-harness) for this user's live claude/codex processes.

    item is None for a process whose facts could not be read.
    """
    rows = subprocess.check_output(['ps', '-axo', 'pid=,uid=,comm='], text=True, timeout=5)
    for line in rows.splitlines():
        fields = line.strip().split(None, 2)
        if len(fields) != 3 or fields[1] != str(os.geteuid()):
            continue
        pid, _, command = fields
        name = Path(command).name
        # Native binaries plus the documented npm launchers. Inspect the
        # executable script position only, never a prompt mentioning an agent.
        if name not in ('claude', 'codex', 'node', 'bun'):
            continue
        try:
            item = process(int(pid))
        except OSError:
            yield None, None
            continue
        if not item:
            continue
        argv = item['argv']
        executable = Path(argv[0]).name
        if executable in ('node', 'bun'):
            executable = Path(argv[1]).name if len(argv) > 1 else ''
        if name not in ('claude', 'codex') and executable not in ('claude', 'codex', 'claude.js', 'codex.js'):
            yield item, ''
            continue
        yield item, 'claude' if 'claude' in (name, executable.removesuffix('.js')) else 'codex'


def named_session(item, harness):
    """The session id the process argv names, or None when it names none."""
    flags = ('--resume', '-r', '--session-id') if harness == 'claude' else ('resume',)
    argv = item['argv']
    for i, arg in enumerate(argv[:-1]):
        if arg in flags and not argv[i + 1].startswith('-'):
            return argv[i + 1]
    return None


def carries(item, harness, session):
    return named_session(item, harness) == session


def check(handle, harness, session=''):
    if not handle or harness not in ('claude', 'codex'):
        return 'unverified'
    matches = []
    unreadable = elsewhere = False
    for item, actual in agents(harness):
        if item is None:
            unreadable = True
            continue
        if item['env'].get('ORCA_TERMINAL_HANDLE') != handle:
            continue
        # A stranger on this handle is not an agent-free shell.
        if actual != harness or item['stopped']:
            return 'unverified'
        if session and not carries(item, harness, session):
            # Only a valid session id positively places it elsewhere; a name
            # or picker query could still select <session>.
            if not SESSION_ID.fullmatch(named_session(item, harness) or ''):
                return 'unverified'
            elsewhere = True
            continue
        matches.append(item['pid'])
    if unreadable or (matches and elsewhere):
        return 'unverified'
    if elsewhere:
        return 'elsewhere'
    return 'alive' if len(matches) == 1 else 'unverified' if matches else 'empty'


# A resume argument that is not a session id is a conversation name or picker
# query, which can select any conversation of its working folder.
SESSION_ID = re.compile(r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')


def in_workspace(pid, workspace):
    try:
        return os.path.samefile(cwd(pid), workspace)
    except (OSError, subprocess.SubprocessError):
        if process(pid) is None:
            return False  # exited since the listing: it runs nothing
        raise


def session_census(harness, session, workspace):
    """PIDs of this user's live <harness> processes running <session>, on any endpoint.

    A process naming no session id (a bare resume picker, a conversation name,
    or --continue) can only reopen a conversation of its working folder, so one
    working in <workspace> could be running this session and refuses.
    """
    if harness not in ('claude', 'codex') or not session:
        raise ValueError(f'session census cannot attribute {harness} processes')
    pids = []
    for item, actual in agents(harness):
        if item is None:
            raise OSError('unreadable agent process; cannot prove where the session runs')
        if actual != harness:
            continue
        named = named_session(item, harness)
        if named == session:
            pids.append(item['pid'])
        elif not SESSION_ID.fullmatch(named or '') and in_workspace(item['pid'], workspace):
            raise OSError(f'{harness} process {item["pid"]} in {workspace} names no session and could be running it')
    return pids


def handle_pids(handle):
    """PIDs of this user's processes whose environment names the exact handle."""
    marker = f'ORCA_TERMINAL_HANDLE={handle}'.encode()
    pids = []
    if sys.platform == 'linux':
        uid = os.geteuid()
        for entry in Path('/proc').iterdir():
            if not entry.name.isdigit():
                continue
            try:
                if entry.stat().st_uid != uid:
                    continue
                env = (entry / 'environ').read_bytes()
            except (PermissionError, FileNotFoundError, ProcessLookupError, OSError):
                continue
            if marker not in env.split(b'\0'):
                continue
            pids.append(int(entry.name))
    else:
        for pid, _parent in inventory():
            try:
                item = process(pid)
            except OSError:
                continue
            if item and item['env'].get('ORCA_TERMINAL_HANDLE') == handle:
                pids.append(pid)
    return pids


def handle_root(record, handle, workspace):
    """Bind a new worktree's first terminal to the sole root naming its handle.

    Orca omits the create PID when worktree creation opens the terminal, but
    the terminal's shell carries ORCA_TERMINAL_HANDLE. Zero or several roots,
    or a root outside the workspace, leave the identity unproven.
    """
    pids = handle_pids(handle)
    roots = [pid for pid in pids if (item := kernel(pid)) and item['ppid'] not in pids]
    if len(roots) != 1 or not same_folder(cwd(roots[0]), workspace):
        raise ValueError('no unique process root names the terminal handle')
    record_root(record, handle, roots[0], workspace)


def handle_tree(handle, workspace):
    """Classify one Orca terminal from processes that name its handle.

    empty: no process names this handle (caller may fall back).
    shell: the handle's tree is a login shell with no non-shell child.
    unverified: a non-shell child, several shells, or unreadable facts.
    """
    pids = handle_pids(handle)
    if not pids:
        return 'empty'
    shells = []
    for pid in pids:
        try:
            item = process(pid)
        except OSError:
            return 'unverified'
        if not item:
            continue
        try:
            if not same_folder(cwd(pid), workspace):
                continue
        except OSError:
            return 'unverified'
        argv = item['argv']
        name = Path(argv[0].lstrip('-')).name if argv else ''
        if name in ('zsh', 'bash', 'sh', 'dash', 'ksh', 'fish'):
            shells.append(item)
        elif name == 'login':
            continue
        else:
            return 'unverified'
    if len(shells) != 1:
        return 'unverified'
    tty = subprocess.check_output(
        ['ps', '-p', str(shells[0]['pid']), '-o', 'tty='], text=True, timeout=5).strip()
    if not tty or tty == '?':
        return 'unverified'
    return check_shell(handle, shells[0]['pid'], '/dev/' + tty, workspace)


def restore_pick(worktree, workspace, recorded, harness='', session=''):
    data = json.load(sys.stdin)
    result = data.get('result', {})
    terminals = result.get('terminals')
    if data.get('ok') is not True or result.get('truncated') or not isinstance(terminals, list):
        raise ValueError('incomplete Orca terminal listing')
    # A disconnected listing is not a live agent. Drop connected=false before
    # uniqueness so a leftover restored tab cannot make proof ambiguous; a
    # workspace that is empty after that drop is the same as an empty list.
    # Omit-or-unknown connected stays a candidate: placed() still requires
    # connected is True, so an unproven pane refuses rather than looking gone.
    live = [t for t in terminals if t.get('connected') is not False]
    if not live:
        return 3

    def placed(terminal):
        return (terminal.get('worktreeId') == worktree and same_folder(terminal.get('worktreePath'), workspace)
                and terminal.get('executionHostId') == 'local' and terminal.get('connected') is True
                and isinstance(terminal.get('orphaned'), bool)
                and isinstance(terminal.get('handle'), str)
                and re.fullmatch(r'term[_-][A-Za-z0-9_-]+', terminal['handle']))

    matches = []
    if session and harness in ('claude', 'codex'):
        # An idle shell proves placement, not seat identity. Only a live native
        # process can carry the recorded session across a changed Orca handle,
        # and it outranks a still-listed recorded pane, so no restore resumes a
        # second copy there. An inconclusive pane could hold it, so it refuses.
        verdicts = [(t, check(t['handle'], harness, session)) for t in live if placed(t)]
        unproven = [t['handle'] for t, verdict in verdicts if verdict == 'unverified']
        if unproven:
            raise ValueError('unverified agent process in Orca terminal(s) ' + ', '.join(unproven)
                             + f'; cannot prove session {session} is not live elsewhere')
        matches = [t for t, verdict in verdicts if verdict == 'alive']
        # Another seat's pane, provably running a different session, is no
        # restore candidate. The recorded pane stays for the caller to refuse.
        elsewhere = {t['handle'] for t, verdict in verdicts if verdict == 'elsewhere'} - {recorded}
        live = [t for t in live if t.get('handle') not in elsewhere]
        if not live:
            return 3
    matches = matches or [t for t in live if t.get('handle') == recorded]
    if len(matches) != 1 or not placed(matches[0]):
        names = ', '.join(str(t.get('handle', '<unknown>')) for t in live)
        raise ValueError(f'no unique proven Orca terminal for {recorded}; refusing unverified panes: {names}')
    terminal = matches[0]
    print(terminal['handle'] + '\t' + str(terminal['orphaned']).lower())
    return 0


def tab_listing(require_layouts=True):
    """Complete local terminal inventory; renderer layouts are observations."""
    data = json.load(sys.stdin)
    r = data['result']
    rows = r['terminals']
    scope = r['hostScope']
    if (data.get('ok') is not True or not isinstance(rows, list)
            or r.get('truncated') is not False or data.get('truncated') or data.get('limited')
            or r.get('limited') or data.get('_meta', {}).get('truncated')
            or ('totalCount' in r and (type(r['totalCount']) is not int or r['totalCount'] != len(rows)))
            or not isinstance(scope['hostIds'], list) or not isinstance(scope['omittedHostIds'], list)
            or 'local' not in scope['hostIds'] or 'local' in scope['omittedHostIds']
            or (require_layouts and 'visualLayouts' not in r)
            or ('visualLayouts' in r and not isinstance(r['visualLayouts'], list))
            or any(not isinstance(v, dict) or not isinstance(v.get('worktreeId'), str)
                   or not isinstance(v.get('worktreePath'), str) or 'root' not in v
                   or (v['root'] is not None and not isinstance(v['root'], dict)) for v in r.get('visualLayouts', []))
            or any(not isinstance(t, dict) or not isinstance(t.get('handle'), str) or not t['handle'] for t in rows)):
        raise ValueError('incomplete local tab listing')
    return r


def objects(value):
    if isinstance(value, dict):
        yield value
        for child in value.values():
            yield from objects(child)
    elif isinstance(value, list):
        for child in value:
            yield from objects(child)


def sole_tab(handle, workspace, path):
    """Refuse split/mixed tabs: a whole-tab close must not close another pane."""
    r = tab_listing()
    rows = [t for t in r['terminals'] if t['handle'] == handle]
    if len(rows) != 1:
        raise ValueError('terminal is not uniquely listed')
    t = rows[0]
    tab, leaf = t['tabId'], t['leafId']
    if (not all(isinstance(x, str) and re.fullmatch(r'[A-Za-z0-9_-]+', x) for x in (tab, leaf))
            or t.get('worktreeId') != workspace or not same_folder(t.get('worktreePath'), path)
            or t.get('executionHostId') != 'local' or t.get('connected') is not True
            or any(other is not t and other.get('tabId') == tab for other in r['terminals'])):
        raise ValueError('unverified terminal placement')
    layouts = [v for v in r['visualLayouts'] if v['worktreeId'] == workspace
               and same_folder(v['worktreePath'], path)]
    tabs = [v for layout in layouts for v in objects(layout['root'])
            if v.get('tabId') == tab and 'panes' in v]
    if len(layouts) != 1 or len(tabs) != 1:
        raise ValueError('tab topology is not unique')
    pane = tabs[0]['panes']
    if (not isinstance(pane, dict) or pane.get('type') != 'terminal'
            or pane.get('handle') != handle or pane.get('tabId') != tab or pane.get('leafId') != leaf
            or any(isinstance(v, (dict, list)) for v in pane.values())):
        raise ValueError('tab has another pane or unsupported content')
    print(tab + '\t' + leaf)


def orca_state_parts(workspace, tab=None):
    """Read one authoritative profile snapshot, never change Orca state."""
    import sqlite3

    if sys.platform == 'darwin':
        base = Path.home() / 'Library/Application Support/orca'
    elif sys.platform.startswith('linux'):
        base = Path(os.environ.get('XDG_CONFIG_HOME', str(Path.home() / '.config'))) / 'orca'
    else:
        raise ValueError('unsupported Orca state location')
    if not base.is_absolute():
        raise ValueError('relative Orca state location')
    index = base / 'orca-profile-index.json'
    profile = json.loads(index.read_text())
    active = profile['activeProfileId']
    if (profile.get('schemaVersion') != 1 or not isinstance(active, str)
            or not re.fullmatch(r'[A-Za-z0-9_-]+', active)
            or not any(p.get('id') == active for p in profile['profiles'])
            or index.stat().st_uid != os.geteuid()):
        raise ValueError('unverified active Orca profile')
    directory = base / 'profiles' / active
    db = directory / 'profile-state.db'
    if db.resolve().parent != directory.resolve() or db.stat().st_uid != os.geteuid():
        raise ValueError('unverified Orca profile store')
    connection = None
    try:
        connection = sqlite3.connect(db.as_uri() + '?mode=ro', uri=True, timeout=2)
        connection.execute('BEGIN')
        version = connection.execute(
            'SELECT domain_version FROM profile_state_document_parts_meta WHERE domain=?',
            ('workspaceSession',)).fetchone()
        if version != (1,):
            raise ValueError('unsupported Orca workspaceSession storage schema')
        if tab is None:
            rows = connection.execute(
                'SELECT part_key,payload FROM profile_state_document_parts '
                'WHERE domain=? AND (instr(part_key,?)>0 OR instr(payload,?)>0)',
                ('workspaceSession', workspace, workspace)).fetchall()
        else:
            rows = connection.execute(
                'SELECT part_key,payload FROM profile_state_document_parts '
                'WHERE domain=? AND (instr(part_key,?)>0 OR instr(part_key,?)>0)',
                ('workspaceSession', workspace, tab)).fetchall()
        parts = {}
        for key, payload in rows:
            key = json.loads(key)
            if key in (['activeWorktreeId'], ['activeWorkspaceKey'],
                       ['activeWorktreeIdsOnShutdown'], ['activeConnectionIdsAtShutdown']):
                continue  # Global navigation history is not a persisted tab.
            if not isinstance(key, list) or len(key) != 2 or not all(isinstance(x, str) for x in key):
                raise ValueError('malformed Orca state part')
            if tuple(key) in parts:
                raise ValueError('ambiguous duplicate Orca state part')
            parts[tuple(key)] = json.loads(payload)
        if json.loads(index.read_text()).get('activeProfileId') != active:
            raise ValueError('active Orca profile changed during proof')
        return parts
    except sqlite3.Error as error:
        raise ValueError('unreadable Orca profile store') from error
    finally:
        if connection is not None:
            connection.close()


def persisted_tab_removed(tab, workspace):
    parts = orca_state_parts(workspace, tab)
    tombstone = parts.get(('closedTerminalTabTombstonesByTabId', tab))
    if (not isinstance(tombstone, dict) or tombstone.get('worktreeId') != workspace
            or type(tombstone.get('closedAt')) is not int or tombstone['closedAt'] <= 0):
        raise ValueError('missing durable tab close receipt')
    for category in ('tabsByWorktree', 'unifiedTabs', 'tabGroups'):
        if not isinstance(parts.get((category, workspace)), list):
            raise ValueError('incomplete persisted workspace inventory')
    def names_tab(value):
        if isinstance(value, str):
            return value == tab or value.startswith(tab + ':')
        if isinstance(value, dict):
            return any(names_tab(k) or names_tab(v) for k, v in value.items())
        if isinstance(value, list):
            return any(names_tab(v) for v in value)
        return False
    receipts = ('closedTerminalTabTombstonesByTabId', 'terminalSurfaceTombstonesByPaneKey')
    for (category, key), payload in parts.items():
        if category in receipts:
            continue
        if names_tab(key) or (key == workspace and names_tab(payload)):
            raise ValueError('persisted tab or resume reference remains')


def workspace_empty(workspace):
    r = tab_listing(require_layouts=False)
    if (r['terminals'] or any(v.get('tabId') for layout in r.get('visualLayouts', [])
                              for v in objects(layout))):
        raise ValueError('workspace still has a terminal or visible tab')
    parts = orca_state_parts(workspace)
    for category in ('tabsByWorktree', 'unifiedTabs', 'tabGroups'):
        if parts.get((category, workspace)) != []:
            raise ValueError('persisted workspace is not explicitly empty')
    receipts = ('closedTerminalTabTombstonesByTabId', 'terminalSurfaceTombstonesByPaneKey')
    for (category, key), payload in parts.items():
        if category in receipts:
            continue
        if key == workspace:
            if payload is None or payload == [] or payload == {}:
                continue
            if category == 'activeTabTypeByWorktree' and payload == 'terminal':
                continue
            if category == 'defaultTerminalTabsAppliedByWorktreeId' and type(payload) is bool:
                continue
        if category == 'lastVisitedAtByWorktreeId' and type(payload) is int:
            continue
        raise ValueError('persisted workspace context or resume reference remains')


def tab_removed(handle, tab, workspace):
    r = tab_listing(require_layouts=False)
    if (any(t['handle'] == handle or t.get('tabId') == tab for t in r['terminals'])
            or any(v.get('tabId') == tab for layout in r.get('visualLayouts', []) for v in objects(layout))):
        raise ValueError('old terminal tab is still present')
    persisted_tab_removed(tab, workspace)


if __name__ == '__main__':
    if sys.argv[1:2] in (['sole-tab'], ['tab-removed'], ['workspace-empty']):
        try:
            if sys.argv[1] == 'sole-tab' and len(sys.argv) == 5:
                sole_tab(*sys.argv[2:])
            elif sys.argv[1] == 'tab-removed' and len(sys.argv) == 5:
                tab_removed(*sys.argv[2:])
            elif sys.argv[1] == 'workspace-empty' and len(sys.argv) == 3:
                workspace_empty(sys.argv[2])
            else:
                raise ValueError('invalid tab proof arguments')
        except (OSError, ValueError, KeyError, TypeError, AttributeError, ImportError):
            raise SystemExit(2)
        raise SystemExit(0)
    if sys.argv[1:2] == ['placement'] and len(sys.argv) == 5:
        try:
            data = json.load(sys.stdin)
            t = data.get('result', {}).get('terminal', {})
            proven = (data.get('ok') is True and t.get('handle') == sys.argv[2]
                      and t.get('worktreeId') == sys.argv[3]
                      and t.get('executionHostId') == 'local'
                      and t.get('connected') is True
                      and same_folder(t.get('worktreePath'), sys.argv[4]))
        except (OSError, ValueError, KeyError, TypeError):
            proven = False
        raise SystemExit(0 if proven else 2)
    if sys.argv[1:2] == ['cleanup-candidates'] and len(sys.argv) == 5:
        try:
            data = json.load(sys.stdin)
            r = data.get('result', {})
            if data.get('ok') is not True or r.get('truncated') or not isinstance(r.get('terminals'), list):
                raise ValueError('incomplete terminal listing')
            handles = []
            for t in r['terminals']:
                if t.get('handle') == sys.argv[4]:
                    continue
                if (t.get('worktreeId') == sys.argv[2] and isinstance(t.get('handle'), str)
                        and re.fullmatch(r'term[_-][A-Za-z0-9_-]+', t['handle'])):
                    handles.append(t['handle'])
            print('\n'.join(handles))
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            raise SystemExit(2)
        raise SystemExit(0)
    if sys.argv[1:2] == ['record-root'] and len(sys.argv) == 6:
        try:
            record_root(*sys.argv[2:])
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            raise SystemExit(2)
        raise SystemExit(0)
    if sys.argv[1:2] == ['handle-root'] and len(sys.argv) == 5:
        try:
            handle_root(*sys.argv[2:])
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            raise SystemExit(2)
        raise SystemExit(0)
    if sys.argv[1:2] == ['root-fields'] and len(sys.argv) == 4:
        try:
            data = json.loads(Path(sys.argv[2]).read_text())
            if data['handle'] != sys.argv[3]:
                raise ValueError('different terminal')
            print('orca_process_id=' + str(data['root']['pid']))
            print('orca_process_birth=' + json.dumps(data['root']['birth'], separators=(',', ':')))
        except (OSError, ValueError, KeyError, TypeError):
            raise SystemExit(2)
        raise SystemExit(0)
    if sys.argv[1:2] == ['root-shell'] and len(sys.argv) == 5:
        try:
            verdict = root_shell(*sys.argv[2:])
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            verdict = 'unverified'
        print(verdict)
        raise SystemExit(0 if verdict == 'shell' else 2)
    if sys.argv[1:2] == ['empty-prompt'] and len(sys.argv) == 3:
        try:
            proven = empty_prompt(sys.argv[2])
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            proven = False
        raise SystemExit(0 if proven else 2)
    if sys.argv[1:2] == ['record-shell'] and len(sys.argv) == 7:
        try:
            record_shell(*sys.argv[2:])
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            raise SystemExit(2)
        raise SystemExit(0)
    if sys.argv[1:2] == ['tree'] and len(sys.argv) == 4:
        try:
            verdict = handle_tree(*sys.argv[2:])
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            verdict = 'unverified'
        print(verdict)
        raise SystemExit({'shell': 0, 'empty': 1, 'unverified': 2}[verdict])
    if sys.argv[1:2] == ['idle-shell'] and len(sys.argv) == 5:
        try:
            verdict = idle_shell(*sys.argv[2:])
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            verdict = 'unverified'
        print(verdict)
        raise SystemExit(0 if verdict == 'shell' else 2)
    if sys.argv[1:2] == ['session-census'] and len(sys.argv) == 5:
        try:
            print('\n'.join(str(pid) for pid in session_census(*sys.argv[2:])))
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
            print('error: ' + str(error), file=sys.stderr)
            raise SystemExit(2)
        raise SystemExit(0)
    if sys.argv[1:2] == ['restore-pick']:
        try:
            rc = restore_pick(*sys.argv[2:])
        except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError) as error:
            print('error: ' + str(error), file=sys.stderr)
            rc = 1
        raise SystemExit(rc)
    shell_mode = len(sys.argv) == 6 and sys.argv[2] == 'shell'
    if not shell_mode and not 3 <= len(sys.argv) <= 4:
        raise SystemExit('usage: fm-orca-agent-check.py <handle> <claude|codex> [session-id] '
                         'or <handle> shell <pid> <tty> <workspace>')
    try:
        verdict = check_shell(sys.argv[1], *sys.argv[3:]) if shell_mode else check(*sys.argv[1:])
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        verdict = 'unverified'
    print(verdict)
    raise SystemExit({'alive': 0, 'shell': 0, 'empty': 1, 'unverified': 2, 'elsewhere': 2}[verdict])
