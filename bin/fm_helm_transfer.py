"""Journaled operator transitions, using the same admission/claim owners.

No arbitrary startup command is invented on reverse: the exact original
Claude argv/cwd and the RESUME_ENV subset of its environment are retained
privately, with only conversation selection and admission variables refreshed.
No global tmux shutdown, name only unlock, unconfirmed launch retry, or
ordinary Chat-close claim exists.
"""
import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import signal
import subprocess
import time

from fm_helm import Refused, ROOT, put, read
import fm_helm_process as processes

OPERATOR_FENCE_WAIT_SECONDS = 5
HANDOFF_SUBJECT = 'Firstmate helm transfer'
HANDOFF_MAIL_LIMIT = 1000
# The only seat variables journaled for reverse: command lookup and the Claude
# account/transcript store that --resume needs. Never the inherited environment.
RESUME_ENV = ('PATH', 'HOME', 'CLAUDE_CONFIG_DIR')


def resume_env(env):
    return {key: env[key] for key in RESUME_ENV if key in env}


COORDINATORS = {
    'fm-watch.sh', 'fm-watch-arm.sh', 'fm-supervise-daemon.sh',
    'fm-supervision-host.sh', 'fm-supervision-handoff.sh',
    'fm-wake-forwarder.sh', 'fm-forwarder-detector.sh', 'fm-lock.sh',
}


def text(path, value):
    """Atomic private config publication, preserving absence on rollback."""
    if path.is_symlink():
        raise Refused('config publication symlink: ' + path.name)
    if value is None:
        path.unlink(missing_ok=True)
        return
    temporary = path.parent / ('.' + path.name + '.' + secrets.token_hex(8))
    fd = os.open(temporary, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(fd, 'w') as out:
            out.write(value)
            out.flush()
            os.fsync(out.fileno())
        os.replace(temporary, path)
        fd = os.open(path.parent, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)
    finally:
        temporary.unlink(missing_ok=True)


class Transfer:
    def __init__(self, home, args):
        self.h = home
        self.args = args
        self.token = secrets.token_hex(16)
        self.tx = None
        # Refuse before the bot slot, journal, helm, pane or lock can change.
        # This is observation only; it grants no coordinator permission.
        self.initial_visibility = (processes.visibility(home.home)
                                   if args.action in ('forward', 'rollback') else None)

    @contextlib.contextmanager
    def bot_fence(self):
        tx = self.h.transaction()
        folder = (Path(tx['bot_folder']) if self.args.action != 'forward' and tx
                  else Path.home() / '.orca/bots' / self.args.bot)
        if not folder.is_dir() or folder.is_symlink():
            raise Refused('local bot folder unavailable')
        fd = os.open(folder / '.helm-transfer.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        deadline = time.monotonic() + 45
        try:
            while True:
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise Refused('another operator still owns this bot launch slot')
                    time.sleep(.1)
            yield
        finally:
            os.close(fd)

    def bind_chat(self, chat_id, *, publish=True):
        # Retained on reverse: a late/manual retry of an old Chat must never
        # follow a subsequently restored pin into an unrelated Firstmate home.
        path = Path(self.tx['bot_folder']) / '.helm-chat-bindings.json'
        raw = read(path, optional=True)
        bindings = json.loads(raw) if raw else {'schema': 'fm-helm-chat-bindings.v1', 'chats': {}}
        if bindings.get('schema') != 'fm-helm-chat-bindings.v1':
            raise Refused('unknown chat-binding registry')
        binding = {'home': str(self.h.home), 'code_root': str(ROOT.parent),
                   'subject': self.tx['subject']}
        previous = bindings['chats'].get(chat_id)
        if previous is not None:
            retired = previous.get('retired_subjects', [])
            if not isinstance(retired, list) or binding['subject'] in retired:
                raise Refused('retired Chat generation cannot be rebound')
            if any(previous.get(key) != binding[key] for key in binding):
                # Only a completed reverse of this SAME home/code may recycle
                # Home. A stale provider still carries its retired subject and
                # fails the launch owner's generation check, not a mutable pin.
                if (chat_id != self.tx.get('home_chat_id')
                        or previous.get('home') != binding['home']
                        or previous.get('code_root') != binding['code_root']
                        or previous.get('subject') != self.tx.get('previous_subject')):
                    raise Refused('Chat already belongs to a different home/generation')
                retired = [*retired, previous['subject']]
            if retired:
                binding['retired_subjects'] = retired
        bindings['chats'][chat_id] = binding
        if publish:
            put(path, bindings)

    def handoff_messages(self):
        """Observe durable mail, never consume the recipient's inbox or resend.

        The complete request contains the journaled generation. A title/activity
        match or the mere existence of Home is not a delivery receipt.
        """
        chat = self.tx['home_chat_id']
        rows = self.orca('orchestration', 'inbox', '--terminal', 'orca_session_id:' + chat,
                         '--limit', str(HANDOFF_MAIL_LIMIT), '--full')['messages']
        request = read(self.h.private / 'request.md')
        matches = [row for row in rows if row.get('to_handle') == 'orca_session_id:' + chat
                   and row.get('type') == 'handoff' and row.get('subject') == HANDOFF_SUBJECT
                   and row.get('body') == request and isinstance(row.get('id'), str)
                   and row['id']]
        return matches, len(rows) < HANDOFF_MAIL_LIMIT

    def resolve_send(self):
        if not self.tx.get('send_intent') or self.tx.get('send_receipt') or self.tx.get('send_resolved'):
            return
        if self.tx.get('home_chat_id'):
            matches, complete = self.handoff_messages()
            error = self.tx.get('send_error') or {}
            owner = self.h.owner() or self.h.pending()
            if (not matches and complete and error.get('code') and not error.get('message_id')
                    and not owner):
                self.tx['send_resolved'] = {
                    'not_sent': True, 'code': error['code'],
                    'evidence': 'orca error code with no message id, generation mail or bootstrap',
                }
            else:
                if (len(matches) != 1 or not owner
                        or owner.get('orca_session') != self.tx['home_chat_id']
                        or (error.get('message_id') and error['message_id'] != matches[0]['id'])):
                    raise Refused('send outcome unknown; keep target fenced, never issue a fresh send')
                self.tx['send_resolved'] = {
                    'chat_id': self.tx['home_chat_id'], 'message_id': matches[0]['id'],
                    'evidence': 'durable generation mail + exact Home bootstrap session',
                }
            self.save()
            return
        # Old journals still need their original nonce-Chat recovery protocol.
        chats = self.orca('bot', 'chats', '--all', '--bot', self.tx['bot'])['chats']
        matches = [row for row in chats if row['id'] not in self.tx['chat_ids_before']
                   and self.tx['subject'] in row['title'] and not row.get('home')]
        error = self.tx.get('send_error') if isinstance(self.tx.get('send_error'), dict) else {}
        code = error.get('code') if isinstance(error.get('code'), str) else None
        if not matches and code and not error.get('message_id'):
            self.tx['send_resolved'] = {
                'not_sent': True,
                'code': code,
                'evidence': 'orca error code with no message id and no Chat for this subject',
            }
            self.save()
            return
        owner = self.h.owner() or self.h.pending()
        if len(matches) != 1 or (owner and owner.get('orca_session') != matches[0]['id']):
            raise Refused('send outcome unknown; keep target fenced, never issue a fresh send')
        chat = matches[0]['id']
        if self.orca('agent', 'show', chat).get('kind') != 'chat':
            raise Refused('unresolved launch is not native Chat')
        self.bind_chat(chat)
        # This is durable server/Chat correlation, NOT an invented message
        # receipt. Preserve that distinction for diagnosis and audit.
        self.tx['send_resolved'] = {'chat_id': chat, 'evidence': 'new Chat nonce + exact bootstrap session'}
        self.save()

    def check(self):
        current = self.h.transaction()
        if not current or current['operator'] != self.token:
            raise Refused('operator superseded; inspect status/rollback, never relaunch blindly')
        self.tx = current

    def save(self):
        put(self.h.private / 'transfer.json', self.tx)

    def tm(self, *args):
        socket = self.tx['original']['socket'] if self.tx else self.args.socket
        option = '-S' if socket.startswith('/') else '-L'
        result = subprocess.run(['tmux', option, socket, *args], capture_output=True,
                                text=True, timeout=10)
        if result.returncode:
            raise Refused('tmux probe/operation failed: ' + result.stderr.strip())
        return result.stdout.strip()

    def pane(self, name):
        fields = self.tm('display-message', '-p', '-t', name,
                         '#{pane_id}\t#{pane_pid}\t#{pane_dead}\t#{pid}').split('\t')
        if len(fields) != 4 or any(not x.isdigit() for x in fields[1:]):
            raise Refused('tmux endpoint identity unreadable')
        return {'pane': fields[0], 'pid': int(fields[1]), 'dead': fields[2] == '1',
                'server': processes.kernel(int(fields[3]))}

    def snapshot(self):
        pane = self.pane(self.args.pane)
        if pane['dead']:
            raise Refused('original tmux coordinator is not live')
        recorded = self.h.owner()
        if recorded:
            if recorded['transport'] != 'tmux' or not recorded.get('hook_adopted'):
                raise Refused('original managed coordinator is not an adopted tmux seat')
            self.h.claim(recorded)
        choices = []
        for identity in processes.tree(pane['pid']):
            item = processes.process(identity['pid'])
            if not item:
                continue
            # Descendants may inherit argv[0] before exec. Their name is not a
            # second coordinator identity, nor can a record alone authorize one:
            # require the recorded birth-bound actor inside this actual pane,
            # its exact claim and the home/environment/session checks below.
            if (processes.same(recorded['kernel'], item) if recorded else
                    'claude' in Path(item['argv'][0]).name.lower()):
                choices.append(item)
        if len(choices) != 1 or 'claude' not in Path(choices[0]['argv'][0]).name.lower():
            raise Refused('tmux pane must contain exactly one identifiable Claude coordinator')
        item = choices[0]
        env = item['env']
        if (item['uid'] != os.getuid() or env.get('FM_HOME') != str(self.h.home)
                or env.get('FM_LOCK_HOLDER') != 'claude' or env.get('FM_TASK_ID')):
            raise Refused('tmux candidate does not own the target home')
        if processes.ancestor(pane['pid'], os.getpid()):
            raise Refused('run transfer from an external operator, not inside the outgoing coordinator')
        session = read(self.h.state / '.lock-session', optional=True)
        if not session or not session.strip() or '\n' in session.rstrip('\n'):
            raise Refused('original trusted conversation is absent/malformed')
        session = session.rstrip('\n')
        if recorded and recorded.get('session') != session:
            raise Refused('managed original trusted conversation changed')
        path = self.h.state / '.lock'
        info = path.lstat()
        raw_receipt = read(self.h.state / '.lock-receipt', optional=True)
        owner = recorded or {
            'schema': 'fm-helm-owner.v1', 'home': str(self.h.home),
            'transport': 'tmux', 'kernel': {k: item[k] for k in ('pid', 'ppid', 'uid', 'birth')},
            'generation': 'legacy-' + secrets.token_hex(16),
            'claim': [info.st_dev, info.st_ino],
            'receipt': raw_receipt.rstrip('\n') if raw_receipt else None,
        }
        owner['session'] = session
        if not processes.same(owner['kernel'], item):
            raise Refused('recorded coordinator differs from the original tmux process')
        self.h.claim(owner)
        leader = processes.kernel(pane['pid'])
        if (not leader or leader['uid'] != item['uid'] or leader['sid'] != leader['pid']
                or leader['pgid'] != leader['sid'] or item['sid'] != leader['sid']
                or not pane['server'] or pane['server']['sid'] == leader['sid']):
            raise Refused('original pane kernel session is unprovable or foreign')
        members = processes.session_members(leader['sid'], leader['uid'])
        return {'owner': owner, 'session': session, 'argv': item['argv'],
                'env': resume_env(env), 'cwd': processes.cwd(item['pid']),
                'stop_root': leader, 'session_members': members,
                'pgids': sorted({member['pgid'] for member in members}),
                'socket': self.args.socket, 'pane': pane['pane'], 'server': pane['server'],
                'pane_option': self.tm('show-options', '-p', '-v', '-t', pane['pane'], 'remain-on-exit')}

    def orca_call(self, *args, timeout=35):
        command = self.tx['orca'] if self.tx else self.orca_command()
        env = self.h.env()
        # Local operation only. Never route a home/pin on this host to a paired
        # server where its paths and process identities mean something else.
        for key in ('ORCA_ENVIRONMENT', 'ORCA_PAIRING_CODE', 'FM_HOME', 'FM_LOCK_HOLDER',
                    'FM_LOCK_RECEIPT', 'FM_HELM_REQUEST_SUBJECT'):
            env.pop(key, None)
        result = subprocess.run([command, *args, '--json'], env=env, capture_output=True,
                                text=True, timeout=timeout)
        response = {}
        if result.stdout.strip():
            with contextlib.suppress(json.JSONDecodeError):
                parsed = json.loads(result.stdout)
                if isinstance(parsed, dict):
                    response = parsed
        error = response.get('error') if isinstance(response.get('error'), dict) else {}
        code = error.get('code') if isinstance(error.get('code'), str) else None
        if not code:
            match = re.match(r'error:\s*([A-Za-z0-9_-]+):', result.stderr.strip())
            if match:
                code = match.group(1)
        return result, response, code

    def orca(self, *args, timeout=35):
        result, response, _code = self.orca_call(*args, timeout=timeout)
        if result.returncode:
            raise Refused('Orca operation failed; inspect journal, do not resend: ' + result.stderr.strip())
        if not response.get('ok') or 'result' not in response:
            raise Refused('Orca response is not an accepted receipt')
        return response['result']

    def assert_handoff_sendable(self):
        handle = os.environ.get('ORCA_TERMINAL_HANDLE')
        if not handle:
            raise Refused('no live sender terminal; run forward from a plain Orca terminal')
        result, response, _code = self.orca_call('terminal', 'show', '--terminal', handle)
        terminal = ((response.get('result') or {}).get('terminal')
                    if isinstance(response.get('result'), dict) else None)
        if result.returncode or not response.get('ok') or not isinstance(terminal, dict):
            raise Refused('no live sender terminal; run forward from a plain Orca terminal')
        if terminal.get('agentIdentity'):
            raise Refused('dispatched worker may not send handoff; run forward from a plain Orca terminal')

    def send_handoff(self):
        result, response, code = self.orca_call(
            'orchestration', 'send', '--type', 'handoff', '--to', 'bot:' + self.tx['bot'],
            '--subject', HANDOFF_SUBJECT,
            '--body-file', str(self.h.private / 'request.md'))
        payload = response.get('result') if isinstance(response.get('result'), dict) else None
        message_id = None
        if payload:
            message_id = payload.get('messageId') or payload.get('message_id')
        if result.returncode or not response.get('ok') or payload is None:
            with self.h.fence(timeout=OPERATOR_FENCE_WAIT_SECONDS):
                self.check()
                self.tx['send_error'] = {'code': code, 'message_id': message_id}
                self.save()
            detail = result.stderr.strip() or json.dumps(response.get('error') or {})
            raise Refused('Orca operation failed; inspect journal, do not resend: ' + detail)
        return payload

    @staticmethod
    def orca_command():
        import shutil
        import sys
        configured = os.environ.get('ORCA_CLI_COMMAND')
        command = configured or ('orca' if sys.platform == 'darwin' else 'orca-ide')
        found = shutil.which(command)
        if not found:
            raise Refused('selected Orca CLI unavailable: ' + command)
        return found

    def excluded(self, item):
        if processes.ancestor(os.getpid(), item['pid']):
            return True
        if processes.same(self.tx['original']['server'], item):
            return True
        # A worker marker is not kernel proof that a home consumer is inert.
        # Preserve outside workers by refusing, never by killing or hiding them.
        return False

    def stop_tmux(self, owner, label):
        """End only the exact receipt-bound pane session; never freeze tmux."""
        self.check()
        published = os.path.lexists(self.h.state / '.lock')
        bound_owner = owner
        if published:
            if 'claim' not in bound_owner:
                bound_owner = self.h.materialize(owner)
            self.h.claim(bound_owner)
            allowed = {owner.get('session') + '\n' if owner.get('session') else None}
            if owner.get('adopting'):
                allowed.add(owner['adopting']['session'] + '\n')
            if read(self.h.state / '.lock-session', optional=True) not in allowed:
                raise Refused('trusted conversation changed before terminal stop')
        else:
            pending = self.h.pending()
            if (not pending or pending['generation'] != owner['generation']
                    or pending['receipt'] != owner['receipt']
                    or not processes.same(pending['kernel'], owner['kernel'])):
                raise Refused('terminal bootstrap has no exact pending admission')
        original = self.tx['original']
        pane = self.pane(original['pane'])
        if not processes.same(original['server'], pane['server']):
            raise Refused('original tmux server generation changed')
        scopes = self.tx.setdefault('tmux_stop_scopes', {})
        scope = scopes.get(owner['generation'])
        if scope:
            if (scope['pane'] != pane['pane'] or scope['receipt'] != owner.get('receipt')
                    or not processes.same(scope['owner'], owner['kernel'])):
                raise Refused('terminal stop binding differs from exact admission')
        else:
            if owner['generation'] == original['owner']['generation']:
                leader = original['stop_root']
                witnesses = original.get('session_members', [])
            else:
                leader = processes.kernel(pane['pid']) or owner['kernel']
                if pane['pid'] != owner['kernel']['pid']:
                    raise Refused('reverse bootstrap differs from original pane endpoint')
                witnesses = processes.session_members(leader['sid'], leader['uid'])
            if (leader.get('sid') != leader['pid'] or leader.get('pgid') != leader['sid']
                    or leader['uid'] != os.geteuid() or pane['server']['sid'] == leader['sid']):
                raise Refused('terminal kernel session binding unavailable')
            scope = {'pane': pane['pane'], 'owner': owner['kernel'],
                     'receipt': owner.get('receipt'), 'claim': bound_owner.get('claim'),
                     'leader': leader, 'members': witnesses,
                     'pgids': sorted({member['pgid'] for member in witnesses})}
            scopes[owner['generation']] = scope
            self.save()  # Exact endpoint/claim and kernel scope before any signal.
        if pane['pid'] != scope['leader']['pid']:
            raise Refused('original pane leader changed before session stop')
        report_path = self.h.private / (label + '-session-stopping.json')

        def record(report):
            # Session membership is kernel provenance, not permission to stop
            # an explicitly foreign home or an unreadable in-scope actor.
            for member in report['remaining']:
                actor = processes.process(member['pid'])
                if not actor:
                    continue
                if not processes.same(member, actor):
                    raise Refused('session member changed during stop validation')
                if actor['env'].get('FM_HOME') not in (None, '', str(self.h.home)):
                    raise Refused('foreign home inside original terminal session: ' + str(actor['pid']))
            scope['members'] = report['members']
            self.save()
            put(report_path, {'scope': scope, 'observation': report})

        report = processes.end_session(scope['leader'], witnesses=scope['members'], record=record)
        # Includes anything outside the session or escaped by setsid. No chase,
        # name filter, worker exemption, or release while a consumer remains.
        remaining = self.homes()
        if remaining:
            raise Refused('unknown home consumer remains after terminal stop: '
                          + ','.join(str(item['pid']) for item in remaining))
        put(self.h.private / (label + '-session-stopped.json'), {'scope': scope, 'observation': report})

    def stop(self, owner, label, extra_root=None):
        if owner.get('transport') == 'tmux':
            return self.stop_tmux(owner, label)
        roots = [owner['kernel']]
        if extra_root and not processes.same(extra_root, owner['kernel']):
            roots.append(extra_root)
        actors = self.homes()
        for item in actors:
            argv = item['argv'][:2]
            if any(Path(word).name in COORDINATORS and Path(word).parent.name == 'bin' for word in argv):
                if item['env'].get('FM_LOCK_HOLDER') != 'claude':
                    raise Refused('unattributed detached home consumer')
                if any(Path(word).name == 'fm-lock.sh' for word in argv):
                    env = item['env']
                    if not ((owner.get('token') and env.get('FM_HELM_RUN_TOKEN') == owner['token'])
                            or (owner.get('receipt') and env.get('FM_LOCK_RECEIPT') == owner['receipt'])
                            or processes.ancestor(owner['kernel']['pid'], item['pid'])
                            or (not owner.get('receipt') and env.get('CLAUDE_PID') == str(owner['kernel']['pid']))):
                        raise Refused('unattributed detached claim writer')
                roots.append(item)
        expected = processes.freeze_trees(roots)
        # Only the quiescent verified ancestry enters this set. Unexpected
        # detached actors still refuse release; no name/home-wide kill.
        permitted = set(expected)
        try:
            unknown = [x for x in self.homes() if x['pid'] not in permitted]
            if unknown:
                raise Refused('unknown home consumer remains: ' + ','.join(str(x['pid']) for x in unknown))
            put(self.h.private / (label + '-stopping.json'), {'owner': owner, 'tree': list(expected.values())})
            for actor in sorted(expected.values(), key=lambda x: x['pid'] == owner['kernel']['pid']):
                current = processes.kernel(actor['pid'])
                if current:
                    if not processes.same(actor, current):
                        raise Refused('PID reused before signal')
                    os.kill(actor['pid'], signal.SIGKILL)
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                remaining = [x for x in expected.values() if processes.same(x, processes.kernel(x['pid']))]
                if not remaining:
                    break
                time.sleep(.1)
            if remaining or self.homes():
                raise Refused('home consumer stop not proved; claim retained')
            put(self.h.private / (label + '-stopped.json'), {'tree': list(expected.values()), 'remaining': []})
        except BaseException as error:
            # Every incomplete retirement owns the same cleanup obligation,
            # including journal/read/signal failures after the first census.
            # Never resume a replacement, an initially-stopped actor or anyone
            # outside the actual frozen ancestry. The claim remains retained.
            try:
                processes.resume_frozen(expected.values())
            except OSError as cleanup_error:
                raise Refused(str(error) + '; ' + str(cleanup_error)) from error
            raise

    def homes(self):
        return [item for item in processes.home_processes(self.h.home) if not self.excluded(item)]

    def release(self, owner):
        pending = self.h.pending()
        if pending and pending['generation'] != owner['generation']:
            raise Refused('a different pending admission exists; nothing released')
        self.h.claim(owner)
        # The existing fm-lock mutex also checks the exact claim and trusted
        # sidecar through lock-check. Legacy adoption has inode+session but no
        # launch receipt; it is never a holder-only unlock.
        self.h.lock('release', receipt=owner.get('receipt'), operator=self.token)
        (self.h.private / 'owner.json').unlink(missing_ok=True)
        if pending:
            (self.h.private / 'run-pending.json').unlink()
        path = self.h.state / 'helm-pid'
        value = read(path, optional=True)
        if value:
            if value.strip() != str(owner['kernel']['pid']):
                raise Refused('helm PID changed; refusing stale cleanup')
            path.unlink()

    def wait_owner(self, transport, timeout=120):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.check()
            owner = self.h.owner()
            if owner and owner['transport'] == transport:
                self.h.claim(owner)
                if not processes.same(owner['kernel'], processes.kernel(owner['kernel']['pid'])):
                    raise Refused('incoming bootstrap exited; use one-command rollback')
                return owner
            time.sleep(.1)
        raise Refused('incoming bootstrap not observed; use one-command rollback, never relaunch blindly')

    def grant(self, owner, transport):
        # Discovery can observe the real owner's atomic publication before its
        # producer finishes the fenced launch transaction. Serialize, then
        # revalidate the actual generation, kernel and claim before granting.
        with self.h.fence(timeout=OPERATOR_FENCE_WAIT_SECONDS):
            self.check()
            current = self.h.owner()
            if (not current or current['generation'] != owner['generation']
                    or not processes.same(current['kernel'], owner['kernel'])
                    or not processes.same(current['kernel'], processes.kernel(current['kernel']['pid']))):
                raise Refused('incoming bootstrap changed')
            self.h.claim(current)
            current['permitted'] = True
            self.tx['phase'] = 'admitting-' + transport
            self.save()
            put(self.h.private / 'owner.json', current)
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            self.check()
            current = self.h.owner()
            if not processes.same(current['kernel'], processes.kernel(current['kernel']['pid'])):
                raise Refused('incoming Claude stopped during startup; use rollback')
            if current.get('hook_adopted'):
                self.h.claim(current)
                return current
            time.sleep(.1)
        raise Refused('native SessionStart adoption not proved; use rollback')

    def forward(self):
        if not self.args.socket or not self.args.pane or not self.args.prompt_file:
            raise Refused('forward requires --socket, --pane and --prompt-file')
        if not re.fullmatch(r'[A-Za-z0-9_-]+', self.args.bot):
            raise Refused('invalid local bot name')
        folder = Path.home() / '.orca/bots' / self.args.bot
        if not folder.is_dir() or folder.is_symlink():
            raise Refused('local bot folder unavailable')
        pin = folder / 'firstmate-pin'
        original_pin = read(pin)
        prompt = read(Path(self.args.prompt_file))
        self.assert_handoff_sendable()
        before = self.orca('bot', 'chats', '--bot', self.args.bot)['chats']
        homes = [row for row in before if row.get('home') and not row.get('closed')]
        if len(homes) != 1:
            raise Refused('exactly one existing open Home Chat required; no new Chat will be created')
        home_chat = homes[0]['id']
        with self.h.fence(timeout=OPERATOR_FENCE_WAIT_SECONDS):
            old = self.h.transaction()
            if old and old['phase'] != 'rolled-back':
                raise Refused('transfer already exists; inspect or roll it back')
            snapshot = self.snapshot()
            self.h.private.mkdir(mode=0o700, exist_ok=True)
            self.tx = {'schema': 'fm-helm-transfer.v1', 'home': str(self.h.home),
                       'operator': self.token, 'controller': processes.kernel(os.getpid()),
                       'phase': 'fenced', 'original': snapshot, 'code_root': str(ROOT.parent),
                       'visibility_before': self.initial_visibility,
                       'helm_before': read(self.h.home / 'config/helm', optional=True),
                       'pin_before': original_pin, 'bot_folder': str(folder),
                       'bot': self.args.bot, 'orca': self.orca_command(),
                       'home_chat_id': home_chat,
                       'previous_subject': old.get('home_subject', old.get('subject')) if old else None,
                       'subject': 'firstmate-transfer-' + secrets.token_hex(16)}
            # Publish the generation before sending: the AHR bridge resolves a
            # retained Home binding ahead of the mutable pin. Refuse a foreign
            # binding before stopping the original or changing its claim/pin.
            self.tx['home_subject'] = self.tx['subject']
            self.bind_chat(home_chat, publish=False)
            self.save()  # durable reverse facts BEFORE any outgoing mutation
            stamp = time.strftime('%Y%m%dT%H%M%SZ', time.gmtime()) + '-' + secrets.token_hex(4)
            put(self.h.private / ('before-' + stamp + '.json'), {
                'pin': original_pin, 'helm': self.tx['helm_before'],
                'bindings': read(folder / '.helm-chat-bindings.json', optional=True),
                'original': snapshot})
            self.bind_chat(home_chat)
            if read(pin) != original_pin:
                raise Refused('bot pin changed before publication')
            text(self.h.home / 'config/helm', 'none\n')
            self.tm('set-option', '-p', '-t', snapshot['pane'], 'remain-on-exit', 'on')
            self.stop(snapshot['owner'], 'outgoing', snapshot['stop_root'])
            self.release(snapshot['owner'])
            self.tx['phase'] = 'starting-bot'
            self.save()
            text(pin, str(self.h.home) + '\n')
            text(self.h.home / 'config/helm', 'claude\n')
            request = ('Helm transfer generation: ' + self.tx['subject'] + '\n'
                       + 'Primary admission request for exactly ' + str(self.h.home)
                       + '. If your FM_HOME or FM_HELM_REQUEST_SUBJECT differs from this request, '
                       + 'stop without any Firstmate command.\n' + prompt)
            text(self.h.private / 'request.md', request)
            self.tx['send_intent'] = True
            self.save()
        accepted = self.send_handoff()
        with self.h.fence(timeout=OPERATOR_FENCE_WAIT_SECONDS):
            self.check()
            self.tx['send_receipt'] = accepted
            self.save()
        owner = self.wait_owner('bot')
        chats = self.orca('bot', 'chats', '--bot', self.tx['bot'])['chats']
        matches = [row for row in chats if row['id'] == self.tx['home_chat_id']
                   and row.get('home') and not row.get('closed')]
        mail, _complete = self.handoff_messages()
        message_id = accepted.get('messageId') or accepted.get('message_id')
        if (len(matches) != 1 or owner['orca_session'] != self.tx['home_chat_id']
                or len(mail) != 1 or not message_id or mail[0]['id'] != message_id):
            raise Refused('bootstrap is not the requested Home Chat generation/message; use rollback')
        shown = self.orca('agent', 'show', matches[0]['id'])
        if shown.get('kind') != 'chat':
            raise Refused('native Chat required; terminal fallback refused')
        with self.h.fence(timeout=OPERATOR_FENCE_WAIT_SECONDS):
            self.check()
            self.bind_chat(matches[0]['id'])
        self.grant(owner, 'bot')
        with self.h.fence(timeout=OPERATOR_FENCE_WAIT_SECONDS):
            self.check()
            self.tx['phase'] = 'active-bot'
            self.save()
        return self.h.status()

    def rotate_bot(self):
        """A new real SDK Chat may retire only a completely dead bot epoch.

        This observes Chat metadata; it does not invent a handoff/mail receipt.
        The original tmux snapshot remains the reverse endpoint across rotations.
        """
        self.tx = self.h.transaction()
        owner = self.h.owner()
        chat = os.environ.get('ORCA_AGENT_SESSION_ID')
        if (not owner or owner['transport'] != 'bot' or not owner.get('hook_adopted')
                or os.environ.get('ORCA_STRUCTURED_SESSION') != '1'
                or not chat or chat == self.tx.get('chat')):
            raise Refused('cold rotation requires a distinct new native SDK Chat')
        current = processes.kernel(owner['kernel']['pid'])
        remaining = self.homes()
        if current or remaining:
            pids = sorted({item['pid'] for item in remaining} | ({current['pid']} if current else set()))
            details = [{'pid': item['pid'], 'ppid': item['ppid'], 'uid': item['uid'],
                        'birth': item['birth'], 'executable': Path(item['argv'][0]).name}
                       for item in remaining]
            raise Refused('outgoing bot/consumer still exists; no cold reacquisition; pids='
                          + str(pids) + '; consumers=' + json.dumps(details))
        self.h.claim(owner)
        if read(self.h.state / '.lock-session') != owner['session'] + '\n':
            raise Refused('outgoing bot conversation changed')
        if self.orca('agent', 'show', chat).get('kind') != 'chat':
            raise Refused('cold successor is not native Chat')
        self.tx.update(operator=self.token, controller=processes.kernel(os.getpid()),
                       phase='rotating-bot', chat=chat,
                       subject='firstmate-rotation-' + secrets.token_hex(16),
                       rotation={'owner': owner, 'bootstrap': processes.kernel(os.getpid()),
                                 'evidence': 'distinct native SDK Chat after exact old root disappeared'})
        self.save()
        self.release(owner)
        self.bind_chat(chat)
        self.tx['phase'] = 'admitting-bot'
        self.save()

    def recover_pending(self):
        rotation = self.tx.get('rotation')
        owner = self.h.owner()
        if (rotation and owner and owner['generation'] == rotation['owner']['generation']
                and not os.path.lexists(self.h.state / '.lock')):
            if (read(self.h.state / '.lock-receipt', optional=True) is not None
                    or read(self.h.state / '.lock-session', optional=True) is not None):
                raise Refused('ambiguous retired bot sidecars; nothing guessed')
            self.stop(owner, 'retired-bot', rotation['bootstrap'])
            (self.h.private / 'owner.json').unlink()
        pending = self.h.pending()
        if self.h.owner() or not pending:
            return
        self.stop(pending, 'pending')
        if os.path.lexists(self.h.state / '.lock'):
            owner = self.h.materialize(pending)
            put(self.h.private / 'owner.json', owner)
            return
        # No named claim was published. Only an absent or known unowned
        # receipt may be replaced by fm-lock's next absent-only reservation;
        # the helm code never directly writes/removes operational sidecars.
        actual = read(self.h.state / '.lock-receipt', optional=True)
        known = self.tx.get('retired_unpublished_receipts', [])
        if actual not in [None, pending['receipt'] + '\n', *known]:
            raise Refused('unattributed unpublished receipt; nothing guessed')
        if read(self.h.state / '.lock-session', optional=True) is not None:
            raise Refused('unattributed trusted sidecar without a named claim')
        if actual and actual not in known:
            known.append(actual)
        self.tx['retired_unpublished_receipts'] = known
        self.tx['retired_pending'] = pending
        self.save()
        (self.h.private / 'run-pending.json').unlink()

    def rollback(self):
        with self.h.fence(timeout=OPERATOR_FENCE_WAIT_SECONDS):
            self.tx = self.h.transaction()
            if not self.tx:
                raise Refused('no original conversation recorded; nothing to roll back')
            if self.tx['phase'] == 'rolled-back':
                owner = self.h.owner()
                if owner and self.h.status()['alive'] and owner['transport'] == 'tmux':
                    self.h.claim(owner)
                    if read(self.h.state / '.lock-session') != owner.get('session', '') + '\n':
                        raise Refused('completed reverse has a changed trusted claim')
                    # The restored seat may legitimately have advanced context.
                    # Repeating a completed migration must not kill it and
                    # resurrect the pre-handover conversation.
                    return self.h.status()
            # A reverse explicitly revokes a still-waiting forward controller.
            # That controller checks its nonce before every later mutation.
            self.tx.update(operator=self.token, controller=processes.kernel(os.getpid()),
                           phase='fenced', reverse_visibility_before=self.initial_visibility)
            self.save()
            text(self.h.home / 'config/helm', 'none\n')
            self.resolve_send()
            self.recover_pending()
            owner = self.h.owner()
            if owner:
                self.stop(owner, 'incoming')
                self.release(owner)
            elif (self.h.state / '.lock').exists():
                owner = self.tx['original']['owner']
                self.stop(owner, 'outgoing-rollback', self.tx['original']['stop_root'])
                self.release(owner)
            elif self.homes():
                raise Refused('unrecorded bootstrap/home consumer remains; no claim guessed')
            pin = Path(self.tx['bot_folder']) / 'firstmate-pin'
            current = read(pin)
            if current not in (self.tx['pin_before'], str(self.h.home) + '\n'):
                raise Refused('bot pin changed independently; refusing overwrite')
            # A lost send reply can still produce a late provider. Keep its pin
            # on the fenced home rather than bind it to some unrelated home.
            if (self.tx.get('send_intent') and not self.tx.get('send_receipt')
                    and not self.tx.get('send_resolved')):
                raise Refused('send outcome unknown; target remains fenced, resolve accepted launch before restoring')
            text(pin, self.tx['pin_before'])
            text(self.h.home / 'config/helm', self.tx['helm_before'])
            pane = self.pane(self.tx['original']['pane'])
            if not pane['dead']:
                raise Refused('original pane unexpectedly live; refusing respawn')
            self.tx['phase'] = 'starting-tmux'
            self.save()
            command = shlex.join(['bash', str(ROOT / 'fm-helm-transfer.sh'), 'resume-exec', '--home', str(self.h.home)])
            self.tm('respawn-pane', '-t', pane['pane'], '-c', self.tx['original']['cwd'], 'exec ' + command)
        owner = self.wait_owner('tmux')
        pane = self.pane(self.tx['original']['pane'])
        if pane['pid'] != owner['kernel']['pid']:
            raise Refused('resume bootstrap is outside the original pane')
        admitted = self.grant(owner, 'tmux')
        if admitted.get('session') != self.tx['original']['session']:
            raise Refused('original trusted conversation was not restored')
        with self.h.fence(timeout=OPERATOR_FENCE_WAIT_SECONDS):
            self.check()
            self.tx['phase'] = 'rolled-back'
            self.save()
            if self.tx['original']['pane_option']:
                self.tm('set-option', '-p', '-t', pane['pane'], 'remain-on-exit', self.tx['original']['pane_option'])
            else:
                self.tm('set-option', '-p', '-u', '-t', pane['pane'], 'remain-on-exit')
        return self.h.status()

    def resume_exec(self):
        self.tx = self.h.transaction()
        if not self.tx or self.tx['phase'] != 'starting-tmux':
            raise Refused('no current tmux reverse bootstrap')
        pane = self.pane(self.tx['original']['pane'])
        if pane['pid'] != os.getpid():
            raise Refused('reverse bootstrap must run in the retained original pane')
        original = self.tx['original']
        command = []
        skip = False
        for word in original['argv']:
            if skip:
                skip = False
                continue
            if word in ('--session-id', '--resume', '-r'):
                skip = True
                continue
            if word in ('--continue', '-c') or word.startswith(('--session-id=', '--resume=')):
                continue
            command.append(word)
        command += ['--resume', original['session']]
        # The respawned pane supplies the base environment. Allow-listed keys
        # are restored exactly: one the seat lacked is not taken from tmux.
        # A pre-allow-list journal still restores only these keys.
        env = {k: v for k, v in os.environ.items() if k not in RESUME_ENV}
        env.update(resume_env(original['env']))
        for key in ('CLAUDE_PID', 'CLAUDE_CODE_SESSION_ID', 'FM_LOCK_RECEIPT',
                    'FM_MAIN_RESERVATION', 'FM_HELM_OPERATOR', 'FM_HELM_RUN_TOKEN',
                    'FM_TASK_ID', 'FM_TASK_INBOX'):
            env.pop(key, None)
        env.update(FM_HOME=str(self.h.home), FM_LOCK_HOLDER='claude')
        os.environ.clear()
        os.environ.update(env)
        self.h.launch('tmux', command)
