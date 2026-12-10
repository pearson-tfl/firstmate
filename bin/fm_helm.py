#!/usr/bin/env python3
"""Receipt-bound Claude coordinator admission and recoverable helm transfer.

The explicit FM_HOME (or --home) is mandatory; there is no code-root fallback.
run --transport tmux|bot -- COMMAND... admits a coordinator before exec and
carries its receipt into native tools/hooks. status is read-only JSON.
lock-check / owned are internal calls from the existing lock command/library.
Only fm-lock.sh writes the session lock, trusted session sidecar and receipt.
Private .helm records are cooperative identity, never credentials/liveness.
"""
import argparse
from contextlib import contextmanager
import fcntl
import json
import math
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import sys
import tempfile
import time

sys.modules.setdefault('fm_helm', sys.modules[__name__])
sys.dont_write_bytecode = True
import fm_helm_process as processes

ROOT = Path(__file__).resolve().parent


class Refused(Exception):
    pass


def read(path, optional=False):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        if optional:
            return None
        raise
    with os.fdopen(fd, 'rb') as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > 8 * 1024 * 1024:
            raise Refused('unsafe journal/state file: ' + path.name)
        return stream.read().decode('utf-8')


def put(path, value):
    if path.is_symlink():
        raise Refused('journal symlink: ' + path.name)
    fd, tmp = tempfile.mkstemp(prefix='.' + path.name, dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as out:
            json.dump(value, out)
            out.write('\n')
            out.flush()
            os.fsync(out.fileno())
        os.replace(tmp, path)
        directory = os.open(path.parent, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


class Home:
    def __init__(self, supplied):
        if not supplied or not Path(supplied).is_absolute() or any(ord(c) < 32 for c in supplied):
            raise Refused('explicit absolute FM_HOME/--home required')
        path = Path(supplied)
        if path.is_symlink():
            raise Refused('home symlink refused')
        self.home = path.resolve(strict=True)
        self.state = self.home / 'state'
        self.private = self.state / '.helm'
        for item in (self.state, self.private):
            if item.is_symlink():
                raise Refused('state/journal directory symlink refused')
            if item.exists() and (not item.is_dir() or item.stat().st_uid != os.getuid()):
                raise Refused('state/journal directory is not owned')
        if self.private.exists() and self.private.stat().st_mode & 0o077:
            raise Refused('private helm journal must not be group/world accessible')
        override = os.environ.get('FM_STATE_OVERRIDE')
        if override and Path(override).resolve() != self.state:
            raise Refused('state override disagrees with explicit home')

    def owner(self):
        raw = read(self.private / 'owner.json', optional=True)
        if raw is None:
            return None
        owner = json.loads(raw)
        if owner.get('schema') != 'fm-helm-owner.v1' or owner.get('home') != str(self.home):
            raise Refused('owner record mismatch')
        return owner

    def pending(self):
        raw = read(self.private / 'run-pending.json', optional=True)
        if raw is None:
            return None
        pending = json.loads(raw)
        if pending.get('schema') != 'fm-helm-run.v1' or pending.get('home') != str(self.home):
            raise Refused('pending admission mismatch')
        return pending

    def materialize(self, pending):
        # The nonce was durable BEFORE fm-lock minted it. A dead bootstrap's
        # publication can therefore be recovered without guessing a claim.
        owner = {k: v for k, v in pending.items() if k != 'token'}
        owner['schema'] = 'fm-helm-owner.v1'
        info = (self.state / '.lock').lstat()
        owner['claim'] = [info.st_dev, info.st_ino]
        self.claim(owner)
        return owner

    @contextmanager
    def fence(self, blocking=False, timeout=None):
        if timeout is not None and (blocking or not math.isfinite(timeout) or timeout <= 0):
            raise ValueError('fence timeout must be positive/finite and not combined with blocking')
        self.state.mkdir(mode=0o755, exist_ok=True)
        path = self.state / '.main-launch-guard'
        fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, 'r+') as handle:
            if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                raise Refused('unsafe common admission fence')
            deadline = time.monotonic() + timeout if timeout is not None else None
            while True:
                try:
                    fcntl.flock(handle, fcntl.LOCK_EX | (0 if blocking else fcntl.LOCK_NB))
                    break
                except BlockingIOError:
                    if deadline is None or time.monotonic() >= deadline:
                        raise Refused('coordinator admission/transfer busy')
                    time.sleep(min(.02, max(0, deadline - time.monotonic())))
            yield

    def env(self, receipt=None):
        env = {k: v for k, v in os.environ.items() if k not in (
            'FM_STATE_OVERRIDE', 'FM_ROOT_OVERRIDE', 'FM_CONFIG_OVERRIDE',
            'FM_LOCK_RECEIPT', 'FM_MAIN_RESERVATION', 'CLAUDE_PID',
            'CLAUDE_CODE_SESSION_ID', 'FM_HELM_OPERATOR', 'FM_HELM_RUN_TOKEN',
            'FM_TASK_ID', 'FM_TASK_INBOX', 'FM_HELM_REQUEST_SUBJECT', 'FM_HELM_ADOPT_TOKEN')}
        env.update(FM_HOME=str(self.home), FM_LOCK_HOLDER='claude')
        if receipt:
            env['FM_LOCK_RECEIPT'] = receipt
        return env

    def lock(self, *args, receipt=None, operator=None, run_token=None):
        env = self.env(receipt)
        if operator:
            env['FM_HELM_OPERATOR'] = operator
        if run_token:
            env['FM_HELM_RUN_TOKEN'] = run_token
        result = subprocess.run(['bash', str(ROOT / 'fm-lock.sh'), *args],
                                env=env, capture_output=True,
                                text=True, timeout=15)
        if result.returncode:
            raise Refused('claim operation refused: ' + result.stderr.strip())
        return result.stdout.strip()

    def claim(self, owner):
        path = self.state / '.lock'
        info = path.lstat()
        if (not stat.S_ISREG(info.st_mode) or [info.st_dev, info.st_ino] != owner['claim']
                or read(path) != 'holder:claude\n'
                or read(self.state / '.lock-receipt', optional=True) != (owner['receipt'] + '\n' if owner.get('receipt') else None)):
            raise Refused('exact coordinator claim changed')

    def transaction(self):
        raw = read(self.private / 'transfer.json', optional=True)
        if raw is None:
            return None
        tx = json.loads(raw)
        if tx.get('schema') != 'fm-helm-transfer.v1' or tx.get('home') != str(self.home):
            raise Refused('transfer journal mismatch')
        return tx

    def operator(self, tx):
        return bool(tx and os.environ.get('FM_HELM_OPERATOR') == tx.get('operator')
                    and processes.same(tx['controller'], processes.kernel(tx['controller']['pid']))
                    and processes.ancestor(tx['controller']['pid'], os.getpid()))

    def lock_check(self, operation):
        tx = self.transaction()
        if self.operator(tx):
            if operation == 'release':
                owner = self.owner() or tx['original']['owner']
                self.claim(owner)
                expected = owner.get('session')
                allowed = {expected + '\n' if expected else None}
                if owner.get('adopting'):
                    allowed.add(owner['adopting']['session'] + '\n')
                if read(self.state / '.lock-session', optional=True) not in allowed:
                    raise Refused('trusted session changed before conditional release')
                if processes.same(owner['kernel'], processes.kernel(owner['kernel']['pid'])):
                    raise Refused('cannot release a live coordinator')
            return
        pending = self.pending()
        if pending:
            if (operation == 'reserve' and os.environ.get('FM_HELM_RUN_TOKEN') == pending['token']
                    and processes.same(pending['kernel'], processes.kernel(pending['kernel']['pid']))
                    and processes.ancestor(pending['kernel']['pid'], os.getpid())):
                return pending['receipt']
        owner = self.owner()
        adoption = owner.get('adopting') if owner else None
        if (operation == 'acquire' and adoption
                and os.environ.get('FM_HELM_ADOPT_TOKEN') == adoption['token']
                and processes.same(adoption['kernel'], processes.kernel(adoption['kernel']['pid']))
                and processes.ancestor(adoption['kernel']['pid'], os.getpid())):
            self.owned(adopting=True)
            return adoption['session']
        if operation == 'reserve':
            raise Refused('managed reservations require the pre-exec admission path')
        if self.owner() is None:
            raise Refused('managed coordinator is fenced or has no admitted owner')
        owner = self.owned()
        if operation in ('acquire', 'adopt') and owner.get('native'):
            # Preserve the already admitted native event's SID through the sole
            # writer; undocumented/inherited identity environment is not proof.
            return owner['session']

    def owned(self, adopting=False):
        owner = self.owner()
        if owner is None:
            raise Refused('managed owner absent')
        self.claim(owner)
        tx = self.transaction()
        if not owner.get('permitted', True) or (tx and tx['phase'] not in (
                'admitting-bot', 'active-bot', 'admitting-tmux', 'rolled-back')):
            raise Refused('coordinator admission revoked or not yet permitted')
        if (os.environ.get('FM_LOCK_RECEIPT') != owner['receipt']
                or not processes.same(owner['kernel'], processes.kernel(owner['kernel']['pid']))
                or not processes.ancestor(owner['kernel']['pid'], os.getpid())):
            raise Refused('not the admitted coordinator process/receipt')
        if owner.get('native') and not adopting:
            if not owner.get('hook_adopted'):
                raise Refused('native SessionStart has not completed admission')
            if read(self.state / '.lock-session', optional=True) != owner['session'] + '\n':
                raise Refused('not the admitted current native conversation')
        return owner

    def hook_owned(self, generation=None):
        payload = json.loads(sys.stdin.read(8 * 1024 * 1024))
        owner = self.owned()
        if generation is not None and generation != owner['generation']:
            raise Refused('native guard belongs to a retired admission generation')
        if (payload.get('hook_event_name') not in ('UserPromptSubmit', 'PreToolUse', 'PreSkillShellCommand')
                or payload.get('session_id') != owner.get('session')):
            raise Refused('native prompt/tool belongs to a different conversation')

    def native_command(self, transport, command):
        native = 'claude' in Path(command[0]).name.lower()
        if transport == 'bot' and not native:
            raise Refused('native bot admission requires the Claude executable')
        if native:
            # onFailure=block is required to fence missing/crashed/timed-out
            # prompt/tool guards. SessionStart exit 2 alone DOES NOT block.
            result = subprocess.run([command[0], '--version'], capture_output=True, text=True, timeout=10)
            match = re.fullmatch(r'(\d+)\.(\d+)\.(\d+) \(Claude Code\)\s*', result.stdout)
            if result.returncode or not match:
                raise Refused('cannot verify native Claude hook capability/version')
            version = tuple(map(int, match.groups()))
            if version[0] != 2 or version < (2, 1, 333):
                raise Refused('Claude 2.x >=2.1.333 required; rerun the native guard on upgrades')
        return native

    @contextmanager
    def launch_fence(self, transport):
        tx = self.transaction()
        if transport == 'bot' and tx and tx['phase'] == 'active-bot':
            from fm_helm_transfer import Transfer
            rotation = Transfer(self, argparse.Namespace(action='rotation'))
            with rotation.bot_fence(), self.fence():
                yield rotation
        else:
            with self.fence():
                yield None

    def launch(self, transport, command):
        if not command:
            raise Refused('coordinator command required')
        native = self.native_command(transport, command)
        with self.launch_fence(transport) as rotation:
            tx = self.transaction()
            if transport == 'bot' and not tx:
                raise Refused('SDK markers alone do not authorize bot admission; forward transaction required')
            expected = 'starting-bot' if transport == 'bot' else 'starting-tmux'
            bound = os.environ.get('FM_HELM_REQUEST_SUBJECT')
            if transport == 'bot' and bound and (not tx or bound != tx['subject']):
                raise Refused('retired Chat generation cannot follow the current pin')
            rotated = bool(rotation and tx['phase'] == 'active-bot')
            if rotated:
                rotation.rotate_bot()
                tx = self.transaction()
                expected = 'admitting-bot'
            if tx and tx['phase'] != expected:
                raise Refused('launch is not the requested transfer generation')
            if self.owner() is not None:
                raise Refused('managed coordinator already recorded')
            if os.path.lexists(self.state / '.lock'):
                raise Refused('existing claim requires explicit transfer, not cold admission')
            self.private.mkdir(mode=0o700, exist_ok=True)
            orca_session = os.environ.get('ORCA_AGENT_SESSION_ID')
            if (transport == 'bot' and not rotated and tx.get('home_chat_id')
                    and (orca_session != tx['home_chat_id'] or bound != tx['subject'])):
                raise Refused('Home bootstrap is not the requested transfer generation')
            if transport == 'bot' and (os.environ.get('ORCA_STRUCTURED_SESSION') != '1' or not orca_session):
                raise Refused('bot launch requires its real structured Orca session')
            pending = {'schema': 'fm-helm-run.v1', 'home': str(self.home),
                       'token': secrets.token_hex(16), 'receipt': 'v1:' + secrets.token_hex(16),
                       'kernel': processes.kernel(os.getpid()), 'transport': transport,
                       'generation': secrets.token_hex(16), 'permitted': tx is None or rotated,
                       'code_root': str(ROOT.parent), 'orca_session': orca_session, 'native': native}
            put(self.private / 'run-pending.json', pending)
            receipt = self.lock('reserve', '--absent-only', run_token=pending['token'])
            if receipt != pending['receipt']:
                raise Refused('fm-lock did not mint the durable planned receipt')
            owner = self.materialize(pending)
            put(self.private / 'owner.json', owner)
            self.claim(owner)
            self.publish_pid(owner['kernel']['pid'])
            (self.private / 'run-pending.json').unlink()
        # No vendor/model runs until the operator binds this exact bootstrap to
        # the requested Chat (or retained original pane) and grants its generation.
        deadline = time.monotonic() + 120
        while not owner['permitted']:
            current = self.owner()
            tx = self.transaction()
            if (not current or current['generation'] != owner['generation']
                    or tx['phase'] not in (expected, 'admitting-' + transport)):
                raise Refused('bootstrap superseded; no coordinator started')
            owner = current
            if owner['permitted']:
                break
            if time.monotonic() >= deadline:
                raise Refused('bootstrap admission permission timed out')
            time.sleep(.1)
        command = self.hook_command(command, owner['generation'])
        os.execvpe(command[0], command, self.env(receipt))

    def publish_pid(self, pid):
        path = self.state / 'helm-pid'
        if path.is_symlink():
            raise Refused('helm PID symlink refused')
        fd, tmp = tempfile.mkstemp(prefix='.helm-pid.', dir=self.state)
        with os.fdopen(fd, 'w') as out:
            out.write(str(pid) + '\n')
            out.flush()
            os.fsync(out.fileno())
        os.replace(tmp, path)

    def hook_command(self, command, generation):
        if 'claude' not in Path(command[0]).name.lower():
            return command
        import shlex
        command = list(command)
        settings = {}
        positions = [i for i, word in enumerate(command) if word == '--settings' or word.startswith('--settings=')]
        if len(positions) > 1:
            raise Refused('multiple CLI settings sources require explicit operator resolution')
        if positions:
            pos = positions[0]
            inline = command[pos].partition('=')[2]
            if not inline:
                if pos + 1 >= len(command):
                    raise Refused('missing CLI settings value')
                inline = command[pos + 1]
                del command[pos:pos + 2]
            else:
                del command[pos]
            settings = json.loads(inline if inline.lstrip().startswith('{') else Path(inline).read_text())
        if settings.get('disableAllHooks'):
            raise Refused('managed coordinator cannot disable its native admission hooks')
        hooks = settings.setdefault('hooks', {})
        entry_command = ['bash', str(ROOT / 'fm-helm-transfer.sh')]

        def install(event, action, **policy):
            # Caller matchers/background flags cannot weaken owned hooks. Keep
            # unrelated hooks, but regenerate our entries without their wrapper.
            entries = []
            for entry in hooks.get(event, []):
                retained = []
                for item in entry.get('hooks', []):
                    try:
                        words = shlex.split(item.get('command', ''))
                    except ValueError:
                        words = []
                    if words[:3] != entry_command + [action]:
                        retained.append(item)
                if retained or not entry.get('hooks'):
                    entries.append(dict(entry, hooks=retained))
            # Distinct generations have distinct handlers, avoiding vendor
            # cross-settings deduplication against an earlier weak handler.
            command = shlex.join(entry_command + [action, '--generation', generation])
            if action == 'hook-owned':
                command += ' || exit 2'
            entries.append({'hooks': [dict(type='command', command=command, **policy)]})
            hooks[event] = entries

        install('SessionStart', 'hook-adopt', timeout=120)
        for event in ('UserPromptSubmit', 'PreToolUse', 'PreSkillShellCommand'):
            install(event, 'hook-owned', timeout=15, onFailure='block')
        path = self.private / ('hooks-' + generation + '.json')
        put(path, settings)
        return command + ['--settings', str(path)]

    def hook_adopt(self, generation=None):
        # The vendor's command-hook interface emits JSON stdin. Do not invent
        # CLAUDE_PID/CLAUDE_CODE_SESSION_ID to simulate an undocumented channel.
        payload = json.loads(sys.stdin.read(8 * 1024 * 1024))
        if not isinstance(payload, dict) or payload.get('hook_event_name') != 'SessionStart':
            raise Refused('native SessionStart event required')
        session = payload.get('session_id')
        if (not isinstance(session, str) or not session or len(session) > 512
                or any(char in session for char in ('\n', '\r', '\0'))):
            raise Refused('native event session identity absent')
        with self.fence(blocking=True):
            owner = self.owned(adopting=True)
            if generation is not None and generation != owner['generation']:
                raise Refused('native startup belongs to a retired admission generation')
            if not owner.get('native'):
                raise Refused('native event has no admitted Claude executable')
            # Durable intent precedes the sole sidecar writer. Reverse can
            # distinguish an interrupted native publication from a stranger's
            # SID even when the hook dies before acknowledging it.
            owner['adopting'] = {'session': session, 'kernel': processes.kernel(os.getpid()),
                                 'token': secrets.token_hex(16)}
            put(self.private / 'owner.json', owner)
            env = dict(os.environ, FM_HOME=str(self.home), FM_LOCK_HOLDER='claude',
                       FM_HELM_ADOPT_TOKEN=owner['adopting']['token'])
            for key in ('FM_STATE_OVERRIDE', 'FM_ROOT_OVERRIDE', 'FM_CONFIG_OVERRIDE'):
                env.pop(key, None)
            result = subprocess.run(['bash', str(ROOT / 'fm-lock.sh')],
                                    env=env, capture_output=True, text=True, timeout=15)
            if result.returncode or read(self.state / '.lock-session', optional=True) != session + '\n':
                raise Refused('native trusted session adoption failed: ' + result.stderr.strip())
            self.claim(owner)
            owner['session'] = session
            owner.pop('adopting', None)
            owner['hook_adopted'] = True
            put(self.private / 'owner.json', owner)
            tx = self.transaction()
            rotation = tx.get('rotation') if tx else None
            if (rotation and tx['phase'] == 'admitting-bot'
                    and tx['chat'] == owner['orca_session']
                    and processes.same(rotation['bootstrap'], owner['kernel'])):
                tx['phase'] = 'active-bot'
                put(self.private / 'transfer.json', tx)

    def status(self):
        owner = self.owner()
        if owner is None:
            return {'managed': False}
        return {'managed': True, 'transport': owner['transport'],
                'kernel': owner['kernel'], 'receipt': owner['receipt'],
                'alive': processes.same(owner['kernel'], processes.kernel(owner['kernel']['pid'])),
                'session': (read(self.state / '.lock-session', optional=True) or '').rstrip('\n') or None,
                'adopted': bool(owner.get('hook_adopted')), 'generation': owner['generation']}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('action', choices=('run', 'status', 'lock-check', 'owned', 'hook-adopt',
                                          'forward', 'rollback', 'resume-exec', 'hook-owned', 'visibility'))
    parser.add_argument('--home')
    parser.add_argument('--transport', choices=('tmux', 'bot'))
    parser.add_argument('--operation', default='acquire')
    parser.add_argument('--generation')
    parser.add_argument('--socket')
    parser.add_argument('--pane')
    parser.add_argument('--bot', default='firstmate')
    parser.add_argument('--prompt-file')
    argv = sys.argv[1:]
    split = argv.index('--') if '--' in argv else len(argv)
    args = parser.parse_args(argv[:split])
    try:
        home = Home(args.home or os.environ.get('FM_HOME'))
        if args.action == 'run':
            if not args.transport:
                raise Refused('explicit coordinator transport required')
            home.launch(args.transport, argv[split + 1:])
        elif args.action == 'status':
            print(json.dumps(home.status()))
        elif args.action == 'visibility':
            print(json.dumps(processes.visibility(home.home)))
        elif args.action == 'owned':
            home.owned()
        elif args.action == 'hook-adopt':
            home.hook_adopt(args.generation)
        elif args.action == 'hook-owned':
            home.hook_owned(args.generation)
        elif args.action == 'lock-check':
            planned = home.lock_check(args.operation)
            if planned:
                print(planned)
        else:
            from fm_helm_transfer import Transfer
            transfer = Transfer(home, args)
            if args.action in ('forward', 'rollback'):
                if args.action == 'forward':
                    transfer.assert_handoff_sendable()
                with transfer.bot_fence():
                    result = transfer.forward() if args.action == 'forward' else transfer.rollback()
                print(json.dumps(result))
            else:
                transfer.resume_exec()
        return 0
    except (Refused, OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print('helm refused: ' + str(error), file=sys.stderr)
        return 74


if __name__ == '__main__':
    sys.exit(main())
