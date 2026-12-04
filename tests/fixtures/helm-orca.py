#!/usr/bin/env python3
"""Orca protocol adapter at the external CLI seam; no vendor proof claimed."""
import json
import os
from pathlib import Path
import subprocess
import sys
import signal
import time
import uuid

args = sys.argv[1:]
root = Path(os.environ['HELM_FIXTURE_ROOT'])
code = Path(os.environ['HELM_FIXTURE_CODE'])
sys.dont_write_bytecode = True
sys.path.insert(0, str(code / 'bin'))
import fm_helm_process as processes
if args in (['cleanup'], ['crash']):
    saved = root / 'bot-kernel.json'
    if saved.exists():
        original = json.loads(saved.read_text())
        if processes.same(original, processes.kernel(original['pid'])):
            # The external endpoint dies with its actual provider tree. Freeze
            # before inventory/kill so a newly forked callback cannot escape
            # the fixture snapshot and accidentally turn this into a different
            # (detached-consumer refusal) scenario. Never waive the product gate.
            frozen = {}
            for _ in range(10):
                actors = processes.tree(original['pid'])
                for actor in actors:
                    if processes.same(actor, processes.kernel(actor['pid'])):
                        os.kill(actor['pid'], signal.SIGSTOP)
                        frozen[actor['pid']] = actor
                time.sleep(.03)
                if all(actor['pid'] in frozen for actor in processes.tree(original['pid'])):
                    break
            else:
                raise RuntimeError('fixture provider tree did not quiesce')
            for actor in reversed(list(frozen.values())):
                if processes.same(actor, processes.kernel(actor['pid'])):
                    os.kill(actor['pid'], signal.SIGKILL)
    raise SystemExit(0)
path = root / 'chats.json'
chats = json.loads(path.read_text()) if path.exists() else []
if args[:2] == ['bot', 'chats']:
    print(json.dumps({'ok': True, 'result': {'chats': chats}}))
elif args[:2] == ['terminal', 'show']:
    handle = args[args.index('--terminal') + 1]
    if os.environ.get('HELM_FIXTURE_NO_SENDER') == '1':
        print(json.dumps({'ok': False, 'error': {
            'code': 'no_active_sender_terminal',
            'message': 'fixture: no live sender terminal'}}))
        raise SystemExit(1)
    row = {'handle': handle, 'connected': True}
    worker = os.environ.get('HELM_FIXTURE_WORKER_SENDER')
    if worker:
        row['agentIdentity'] = 'cursor' if worker in ('1', 'true') else worker
    print(json.dumps({'ok': True, 'result': {'terminal': row}}))
elif args[:2] == ['orchestration', 'send']:
    if os.environ.get('HELM_FIXTURE_REJECT_SEND'):
        code = os.environ['HELM_FIXTURE_REJECT_SEND']
        print(json.dumps({'ok': False, 'error': {
            'code': code, 'message': 'fixture refused handoff send'}}))
        raise SystemExit(1)
    assert '--chat' in args and args[args.index('--chat') + 1] == 'new'
    sid = str(uuid.uuid4())
    title = args[args.index('--subject') + 1]
    row = {'id': sid, 'title': title, 'home': False, 'closed': False}
    chats.append(row)
    path.write_text(json.dumps(chats))
    env = dict(os.environ, FM_HOME=os.environ['HELM_FIXTURE_HOME'],
               FM_LOCK_HOLDER='claude', ORCA_STRUCTURED_SESSION='1',
               ORCA_AGENT_SESSION_ID=sid)
    for key in ('FM_LOCK_RECEIPT', 'FM_HELM_OPERATOR', 'FM_HELM_RUN_TOKEN',
                'FM_TASK_ID', 'FM_TASK_INBOX', 'CLAUDE_PID', 'CLAUDE_CODE_SESSION_ID'):
        env.pop(key, None)
    with (root / 'bot.out').open('a') as out:
        child = subprocess.Popen(
            ['bash', str(code / 'bin/fm-helm-transfer.sh'), 'run', '--transport', 'bot', '--',
             str(root / 'claude'), str(code / 'tests/fixtures/helm-coordinator.sh'),
             '--session-id', 'portable-bot'], env=env,
            stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
    (root / 'bot-pid').write_text(str(child.pid))
    (root / 'bot-kernel.json').write_text(json.dumps(processes.kernel(child.pid)))
    if os.environ.get('HELM_FIXTURE_DROP_SEND_REPLY') == '1':
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            observer = {key: value for key, value in env.items()
                        if key not in ('FM_HOME', 'FM_LOCK_HOLDER', 'FM_LOCK_RECEIPT')}
            observed = subprocess.run(['bash', str(code / 'bin/fm-helm-transfer.sh'),
                                       'status', '--home', env['FM_HOME']],
                                      env=observer, capture_output=True, text=True, check=True)
            status = json.loads(observed.stdout)
            if status.get('kernel', {}).get('pid') == child.pid or (root / 'published-receipt').exists():
                break
            time.sleep(.1)
        else:
            raise SystemExit('fixture bootstrap did not publish its real admission')
        raise SystemExit('external RPC reply lost after server accepted the Chat')
    print(json.dumps({'ok': True, 'result': {'messageId': 'portable-mail-' + sid}}))
elif args[:2] == ['agent', 'show']:
    print(json.dumps({'ok': True, 'result': {'kind': 'chat'}}))
else:
    raise SystemExit('unsupported fixture Orca call: ' + repr(args))
