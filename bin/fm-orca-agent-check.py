#!/usr/bin/env python3
"""Read-only restore proof.

Agent: <handle> <claude|codex> [session-id]; kernel environment plus native
resume identity. Shell: <handle> shell <pid> <tty> <workspace>; PID/tty returned
by a nonce probe through that exact terminal, never inferred from its screen.
Picker: restore-pick <worktree-id> <path> <recorded-handle> [harness session];
read terminal-list JSON on stdin and print handle<TAB>orphaned, or exit 3 for
an empty list. <path> matches the listed folder by identity, not spelling. A pane carrying the exact live native session is picked over
the recorded handle, and any pane with an unverified agent process refuses;
a changed handle requires that identity.
Census: session-census <claude|codex> <session-id> <seat-home>; print the PID
of every live process of that harness running the session on any endpoint, one
per line (nothing when none), exit 0. An unreadable process, a process in
<seat-home> that names no session id, or another harness exits 2.
Shell proof requires ps, lsof (cwd), and the existing kernel reader. Missing
or unreadable process facts refuse. Print alive or shell (exit 0), empty (1),
or unverified (2). Never print environments.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.dont_write_bytecode = True
from fm_helm_process import kernel, process, same  # noqa: E402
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
        # The nonce fixes this PID/tty. Reject its jobs/session peers, not an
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
    unreadable = False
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
            return 'unverified'
        matches.append(item['pid'])
    if len(matches) == 1 and not unreadable:
        return 'alive'
    return 'unverified' if matches or unreadable else 'empty'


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


def restore_pick(worktree, workspace, recorded, harness='', session=''):
    data = json.load(sys.stdin)
    result = data.get('result', {})
    terminals = result.get('terminals')
    if data.get('ok') is not True or result.get('truncated') or not isinstance(terminals, list):
        raise ValueError('incomplete Orca terminal listing')
    if not terminals:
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
        verdicts = [(t, check(t['handle'], harness, session)) for t in terminals if placed(t)]
        unproven = [t['handle'] for t, verdict in verdicts if verdict == 'unverified']
        if unproven:
            raise ValueError('unverified agent process in Orca terminal(s) ' + ', '.join(unproven)
                             + f'; cannot prove session {session} is not live elsewhere')
        matches = [t for t, verdict in verdicts if verdict == 'alive']
    matches = matches or [t for t in terminals if t.get('handle') == recorded]
    if len(matches) != 1 or not placed(matches[0]):
        names = ', '.join(str(t.get('handle', '<unknown>')) for t in terminals)
        raise ValueError(f'no unique proven Orca terminal for {recorded}; refusing unverified panes: {names}')
    terminal = matches[0]
    print(terminal['handle'] + '\t' + str(terminal['orphaned']).lower())
    return 0


if __name__ == '__main__':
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
    raise SystemExit({'alive': 0, 'shell': 0, 'empty': 1, 'unverified': 2}[verdict])
