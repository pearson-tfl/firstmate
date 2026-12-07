#!/usr/bin/env python3
"""Rendered history for an Orca terminal, which Orca's own reads cannot give.

Orca's screen read has no scrollback, and its accumulated-output read strips
escape sequences, so neither can rebuild the lines that scrolled off the
screen. A standard Orca worker launch therefore runs the agent under
`record`, which relays the terminal through its own pseudo-terminal and keeps
the raw bytes; `history` replays them through a private tmux server, the
terminal emulator Firstmate already uses, to rebuild the rendered lines.

record <dir> <command> [args...]
    Run <command> on a new pseudo-terminal sized like stdin's terminal, relay
    input and output, and append the output to <dir>/out.0. At SEGMENT bytes
    out.0 becomes out.1, so the log never exceeds two segments. <dir>/size
    holds the current "<cols> <rows>". A failed log write stops logging, never
    the agent. Exits with the command's status.
history <dir> <lines>
    Print up to <lines> rendered rows that scrolled above the recorded screen,
    oldest first. Prints nothing when the recorded screen already has <lines>
    rows, or when the program draws on the alternate screen, which keeps no
    history in any terminal (Claude Code's fullscreen interface does).
    Exit 1 without a recording or tmux; history then stays unavailable.
    Replay starts at the oldest kept byte, so after a rotation the first rows
    may carry a cut escape sequence; the rendering is at the current size.
    A replay is cached until the recording grows.

FM_ORCA_SCROLLBACK_SEGMENT overrides SEGMENT (bytes, default 2 MiB).
"""
import fcntl
import os
from pathlib import Path
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import tty

ALT_SCREEN = re.compile(rb'\x1b\[\?(?:1049|1047|47)[hl]')
SEGMENT = int(os.environ.get('FM_ORCA_SCROLLBACK_SEGMENT') or 2 * 1024 * 1024)


def winsize(fd):
    return fcntl.ioctl(fd, termios.TIOCGWINSZ, b'\0' * 8)


def write_all(fd, data):
    while data:
        data = data[os.write(fd, data):]


class Log:
    def __init__(self, root):
        self.root = root
        self.out = None
        self.alt = False
        try:
            root.mkdir(mode=0o700, parents=True, exist_ok=True)
            self.open()
        except OSError:
            self.out = None

    def open(self):
        self.out = open(self.root / 'out.0', 'ab', buffering=0)
        os.chmod(self.root / 'out.0', 0o600)
        # A segment replays on its own after a rotation, so it restates the
        # alternate-screen state that an earlier segment switched on.
        if self.alt:
            self.out.write(b'\x1b[?1049h')

    def write(self, data):
        if not self.out:
            return
        try:
            if self.out.tell() + len(data) > SEGMENT:
                self.out.close()
                os.replace(self.root / 'out.0', self.root / 'out.1')
                self.open()
            self.out.write(data)
            switch = ALT_SCREEN.findall(data)
            if switch:
                self.alt = switch[-1].endswith(b'h')
        except OSError:
            self.out = None

    def size(self, raw):
        rows, cols = struct.unpack('HHHH', raw)[:2]
        try:
            tmp = self.root / 'size.tmp'
            tmp.write_text(f'{cols} {rows}\n')
            os.replace(tmp, self.root / 'size')
        except OSError:
            pass


def record(root, argv):
    log = Log(Path(root))
    stdin = sys.stdin.fileno()
    size = winsize(stdin) if os.isatty(stdin) else None
    pid, master = pty.fork()
    if pid == 0:
        if size:
            fcntl.ioctl(0, termios.TIOCSWINSZ, size)
        try:
            os.execvp(argv[0], argv)
        except OSError as err:
            print(f'error: cannot run {argv[0]}: {err}', file=sys.stderr)
        os._exit(127)
    if size:
        log.size(size)

    def resize(*_):
        try:
            raw = winsize(stdin)
            fcntl.ioctl(master, termios.TIOCSWINSZ, raw)
            log.size(raw)
        except OSError:
            pass

    saved = None
    if size:
        signal.signal(signal.SIGWINCH, resize)
        saved = termios.tcgetattr(stdin)
        tty.setraw(stdin)
    fds = [master, stdin]
    try:
        while True:
            try:
                ready = select.select(fds, [], [], 1)[0]
            except InterruptedError:
                continue
            # A leftover process holding the terminal must not keep the
            # recorder, and so the agent's shell, busy once the agent ended.
            if not ready:
                done, status = os.waitpid(pid, os.WNOHANG)
                if done:
                    return exit_code(status)
                continue
            if master in ready:
                try:
                    data = os.read(master, 65536)
                except OSError:
                    data = b''
                if not data:
                    break
                write_all(1, data)
                log.write(data)
            if stdin in ready:
                data = os.read(stdin, 65536)
                if data:
                    write_all(master, data)
                else:
                    fds.remove(stdin)
    finally:
        if saved:
            termios.tcsetattr(stdin, termios.TCSAFLUSH, saved)
    return exit_code(os.waitpid(pid, 0)[1])


def exit_code(status):
    code = os.waitstatus_to_exitcode(status)
    return 128 - code if code < 0 else code


def history(root, lines):
    root = Path(root)
    try:
        cols, rows = (int(v) for v in (root / 'size').read_text().split())
    except (OSError, ValueError):
        return 1
    files = [str(root / name) for name in ('out.1', 'out.0') if (root / name).is_file()]
    binary = shutil.which('tmux')
    if not files or not binary:
        return 1
    if lines <= rows:
        return 0
    # Busy polls ask again and again; replay only when the recording grew.
    key = ' '.join([f'{Path(f).stat().st_size}:{Path(f).stat().st_mtime_ns}' for f in files] + [str(cols), str(rows), str(lines)])
    cache = root / 'history.cache'
    try:
        cached = cache.read_bytes()
        if cached.startswith(key.encode() + b'\n'):
            sys.stdout.buffer.write(cached[len(key) + 1:])
            return 0
    except OSError:
        pass
    with tempfile.TemporaryDirectory(prefix='fm-orca-replay.') as tmp:
        conf = Path(tmp) / 'tmux.conf'
        conf.write_text(f'set -g history-limit {lines + 10}\nset -g status off\n')
        sock = str(Path(tmp) / 'sock')
        env = {k: v for k, v in os.environ.items() if not k.startswith('TMUX')}
        env.setdefault('LANG', 'C.UTF-8')
        base = [binary, '-u', '-S', sock, '-f', str(conf)]
        # The pane signals once the whole log is consumed, then idles.
        script = ('cat -- "$@"; "$0" -S "$FM_SOCK" wait-for -S fm-replayed; exec sleep 600')
        env['FM_SOCK'] = sock
        try:
            subprocess.run(base + ['new-session', '-d', '-x', str(cols), '-y', str(rows),
                                   '/bin/sh', '-c', script, binary] + files,
                           env=env, check=True, timeout=10, stdin=subprocess.DEVNULL)
            subprocess.run(base + ['wait-for', 'fm-replayed'], env=env, check=True, timeout=30)
            # An empty history (none yet, or an alternate screen, which keeps
            # none) would make -S/-E clamp onto the screen's first row.
            kept = int(subprocess.run(base + ['display-message', '-p', '#{history_size}'],
                                      env=env, check=True, timeout=10, capture_output=True,
                                      text=True).stdout.strip() or 0)
            out = b''
            if kept:
                out = subprocess.run(base + ['capture-pane', '-p', '-S', f'-{min(lines, kept)}', '-E', '-1'],
                                     env=env, check=True, timeout=10, capture_output=True).stdout
        except (OSError, subprocess.SubprocessError):
            return 1
        finally:
            subprocess.run(base + ['kill-server'], env=env, capture_output=True, timeout=10)
    try:
        cache.write_bytes(key.encode() + b'\n' + out)
    except OSError:
        pass
    sys.stdout.buffer.write(out)
    return 0


def main(argv):
    if len(argv) >= 4 and argv[1] == 'record':
        return record(argv[2], argv[3:])
    if len(argv) == 4 and argv[1] == 'history' and argv[3].isdigit():
        return history(argv[2], int(argv[3]))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
