#!/usr/bin/env python3
"""Read-only local restore postcondition: <handle> <claude|codex> [session-id].

Print alive (exit 0), empty (1), or unverified (2). Kernel environment binds a
process to the exact Orca handle, never merely its cwd or a historical hook.
An optional session must occur as --resume/--session-id (Claude) or resume
(Codex). Uses the shared kernel reader; never prints process environments.
"""
import os
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
from fm_helm_process import process  # noqa: E402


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
    if not 3 <= len(sys.argv) <= 4:
        raise SystemExit('usage: fm-orca-agent-check.py <handle> <claude|codex> [session-id]')
    try:
        verdict = check(*sys.argv[1:])
    except (OSError, subprocess.SubprocessError):
        verdict = 'unverified'
    print(verdict)
    raise SystemExit({'alive': 0, 'empty': 1, 'unverified': 2}[verdict])
