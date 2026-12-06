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
if args == ['restore-mail']:
    (root / 'mail.json').write_text((root / 'original-mail.json').read_text())
    raise SystemExit(0)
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
chats = json.loads(path.read_text()) if path.exists() else [
    {'id': 'portable-home', 'title': 'Home', 'home': True, 'closed': False}]
mail_path = root / 'mail.json'
messages = json.loads(mail_path.read_text()) if mail_path.exists() else []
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
    title = args[args.index('--subject') + 1]
    if '--chat' in args:
        assert args[args.index('--chat') + 1] == 'new'
        sid = str(uuid.uuid4())
        chats.append({'id': sid, 'title': title, 'home': False, 'closed': False})
    else:
        sid = next(row['id'] for row in chats if row.get('home'))
    path.write_text(json.dumps(chats))
    body = Path(args[args.index('--body-file') + 1]).read_text() if '--body-file' in args else ''
    message_id = 'portable-mail-' + str(uuid.uuid4())
    messages.append({'id': message_id, 'to_handle': 'orca_session_id:' + sid,
                     'subject': title, 'body': body, 'type': 'handoff'})
    (root / 'original-mail.json').write_text(json.dumps(messages))
    fault = os.environ.get('HELM_FIXTURE_MAIL_FAULT')
    if fault == 'wrong-generation':
        messages[-1]['body'] = 'Helm transfer generation: unrelated\n' + body
    elif fault == 'duplicate-mail':
        messages.append(dict(messages[-1], id='duplicate-message'))
    mail_path.write_text(json.dumps(messages))
    env = dict(os.environ, FM_HOME=os.environ['HELM_FIXTURE_HOME'],
               FM_LOCK_HOLDER='claude', ORCA_STRUCTURED_SESSION='1',
               ORCA_AGENT_SESSION_ID=sid)
    registry = Path.home() / '.orca/bots/firstmate/.helm-chat-bindings.json'
    bindings = json.loads(registry.read_text())['chats']
    if sid in bindings:
        env['FM_HELM_REQUEST_SUBJECT'] = bindings[sid]['subject']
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
        if fault == 'error-message-id':
            print(json.dumps({'ok': False, 'error': {'code': 'delivery_uncertain'},
                              'result': {'messageId': message_id}}))
            raise SystemExit(1)
        raise SystemExit('external RPC reply lost after server accepted the Chat')
    if fault == 'wrong-receipt':
        message_id = 'unrelated-message'
    print(json.dumps({'ok': True, 'result': {'messageId': message_id}}))
elif args[:2] == ['orchestration', 'inbox']:
    target = args[args.index('--terminal') + 1]
    rows = [row for row in messages if row['to_handle'] == target]
    print(json.dumps({'ok': True, 'result': {'messages': rows, 'count': len(rows)}}))
elif args[:2] == ['agent', 'show']:
    print(json.dumps({'ok': True, 'result': {'kind': 'chat'}}))
else:
    raise SystemExit('unsupported fixture Orca call: ' + repr(args))
