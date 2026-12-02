#!/usr/bin/env python3
"""Run a test command beside a real idle PTY login shell on an exact handle.

Usage: python3 tests/orca-shell-fixture.py <handle> <command> [args...]
The command inherits FM_TEST_SHELL_PID and FM_TEST_SHELL_FD (PTY master).
No user profiles, external endpoint or model tokens are involved.
"""
import os
from pathlib import Path
import pty
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time


def send_command(text, probe=False, foreground=False):
    fd = int(os.environ['FM_TEST_SHELL_FD'])
    os.write(fd, (text + '\n').encode())
    output = b''
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if select.select([fd], [], [], .05)[0]:
            output += os.read(fd, 65536)
        if foreground:
            group = subprocess.check_output(
                ['ps', '-p', os.environ['FM_TEST_SHELL_PID'], '-o', 'tpgid='], text=True).strip()
            if group != os.environ['FM_TEST_SHELL_PID']:
                return 0
        elif probe:
            lines = re.findall(rb'(?:\r?\n)(FMPROBE:[a-f0-9]+:[0-9]+:/dev/[^\r\n]+)\r?\n', output)
            if lines and b'FM_TEST_SHELL_READY> ' in output[output.rfind(lines[-1]):]:
                Path(os.environ['FM_TEST_SHELL_CAPTURE']).write_bytes(lines[-1] + b'\n')
                return 0
        elif b'\n' in output and b'FM_TEST_SHELL_READY> ' in output:
            return 0
    raise RuntimeError('shell did not complete command: ' + repr(output))


def main():
    if sys.argv[1] in ('--send-probe', '--send-command', '--send-foreground'):
        return send_command(sys.argv[2], probe=sys.argv[1] == '--send-probe',
                            foreground=sys.argv[1] == '--send-foreground')
    handle, *command = sys.argv[1:]
    shell = os.environ.get('FM_TEST_SHELL') or shutil.which('zsh') or shutil.which('bash')
    if not shell or not command:
        raise SystemExit('requires zsh or bash and a test command')
    with tempfile.TemporaryDirectory(prefix='fm-orca-shell-') as home:
        pid, fd = pty.fork()
        if pid == 0:
            os.chdir(os.environ.get('FM_TEST_SHELL_CWD', home))
            env = dict(os.environ, ORCA_TERMINAL_HANDLE=handle, HOME=home,
                       ZDOTDIR=home, PS1='FM_TEST_SHELL_READY> ', PROMPT='FM_TEST_SHELL_READY> ')
            env.pop('BASH_ENV', None)
            env.pop('ENV', None)
            args = ['-zsh', '-dfil'] if Path(shell).name == 'zsh' else [
                '-bash', '--noprofile', '--norc', '-il']
            os.execve(shell, args, env)
        try:
            output = b''
            deadline = time.monotonic() + 10
            while b'FM_TEST_SHELL_READY> ' not in output:
                if time.monotonic() > deadline:
                    raise RuntimeError('login shell did not draw its prompt: ' + repr(output))
                if select.select([fd], [], [], .1)[0]:
                    output += os.read(fd, 65536)
            env = dict(os.environ, FM_TEST_SHELL_PID=str(pid), FM_TEST_SHELL_FD=str(fd),
                       FM_TEST_SHELL_CAPTURE=str(Path(home) / 'probe.txt'))
            # ps names the slave, whereas ttyname(master) is /dev/ptmx on Linux.
            tty = subprocess.check_output(['ps', '-p', str(pid), '-o', 'tty='], text=True).strip()
            env['FM_TEST_SHELL_TTY'] = '/dev/' + tty
            env['FM_TEST_SHELL_CWD'] = os.environ.get('FM_TEST_SHELL_CWD', home)
            return subprocess.call(command, env=env, pass_fds=(fd,))
        finally:
            os.kill(pid, signal.SIGHUP)
            os.close(fd)
            os.waitpid(pid, 0)


if __name__ == '__main__':
    raise SystemExit(main())
