#!/usr/bin/env python3
"""Read-only restore proof.

Agent: <handle> <claude|codex> [session-id]; kernel environment plus native
resume identity. Shell: <handle> shell <pid> <tty> <workspace>; PID/tty returned
by a nonce probe through that exact terminal, never inferred from its screen.
Shell proof requires ps, lsof (cwd), and the existing kernel reader. Missing
or unreadable process facts refuse. Print alive or shell (exit 0), empty (1),
or unverified (2). Never print environments.
"""
import os
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
from fm_helm_process import kernel, process, same  # noqa: E402


def cwd(pid):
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
    for other, (parent, uid, command) in table.items():
        if other in allowed:
            continue
        if parent in allowed:
            return 'unverified'
        try:
            if os.getsid(other) == shell['sid']:
                return 'unverified'
        except ProcessLookupError:
            continue
        if uid == str(os.geteuid()) and Path(command.lstrip('-')).name in shells:
            # A second shell in the workspace makes a cwd-based account
            # ambiguous, even though the nonce already names a concrete PID.
            try:
                if os.path.samefile(cwd(other), workspace):
                    return 'unverified'
            except subprocess.CalledProcessError:
                if kernel(other):
                    return 'unverified'
    for before in allowed.values():
        after = kernel(before['pid'])
        if (not same(before, after) or after['stopped'] or after['ppid'] != before['ppid']
                or after['sid'] != before['sid'] or after['pgid'] != before['pgid']):
            return 'unverified'
    after = process(shell['pid'])
    if not same(shell, after) or after['argv'] != argv:
        return 'unverified'
    return 'shell'


def check(handle, harness, session=''):
    if not handle or harness not in ('claude', 'codex'):
        return 'unverified'
    rows = subprocess.check_output(['ps', '-axo', 'pid=,uid=,comm='], text=True, timeout=5)
    matches = []
    unreadable = False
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
            unreadable = True
            continue
        if not item or item['env'].get('ORCA_TERMINAL_HANDLE') != handle:
            continue
        argv = item['argv']
        executable = Path(argv[0]).name
        if executable in ('node', 'bun'):
            executable = Path(argv[1]).name if len(argv) > 1 else ''
        if name not in ('claude', 'codex') and executable not in ('claude', 'codex', 'claude.js', 'codex.js'):
            # A stranger on this handle is not an agent-free shell.
            return 'unverified'
        actual = 'claude' if 'claude' in (name, executable.removesuffix('.js')) else 'codex'
        if actual != harness or item['stopped']:
            return 'unverified'
        if session:
            flags = ('--resume', '--session-id') if harness == 'claude' else ('resume',)
            if not any(arg in flags and i + 1 < len(argv) and argv[i + 1] == session
                       for i, arg in enumerate(argv)):
                return 'unverified'
        matches.append(item['pid'])
    if len(matches) == 1 and not unreadable:
        return 'alive'
    return 'unverified' if matches or unreadable else 'empty'


if __name__ == '__main__':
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
