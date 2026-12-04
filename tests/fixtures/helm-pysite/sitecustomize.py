"""Admitted fixture coordinator. Loaded only when helm-claude.sh sets PYTHONPATH."""
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import sys
import time

def _args(argv):
    session = None
    settings = None
    rest = list(argv[1:])
    if rest and rest[0].endswith('helm-coordinator.sh'):
        rest = rest[1:]
    while rest:
        if rest[0] in ('--session-id', '--resume') and len(rest) > 1:
            session = rest[1]
            rest = rest[2:]
        elif rest[0] == '--settings' and len(rest) > 1:
            settings = rest[1]
            rest = rest[2:]
        elif rest[0] == '--version':
            sys.stdout.write('2.1.333 (Claude Code)\n')
            raise SystemExit(0)
        elif rest[0].endswith('.py') or rest[0] in ('-c', '-I', '-S', '-P'):
            rest = rest[1:]
        else:
            sys.stderr.write('fixture argv: ' + repr(argv) + '\n')
            raise SystemExit(30)
    return session, settings


def emit_start(session, settings, home, code):
    payload = json.dumps({
        'hook_event_name': 'SessionStart', 'session_id': session, 'source': 'resume',
    }) + '\n'
    subprocess.run(['bash', str(code / 'bin/fm-sessionstart-run.sh')],
                   input=payload, text=True, check=True, env=os.environ)
    if not settings:
        return
    hooks = json.loads(Path(settings).read_text())['hooks']['PreToolUse']
    words = shlex.split(hooks[-1]['hooks'][0]['command'])
    generation = words[words.index('--generation') + 1]
    tool = json.dumps({'hook_event_name': 'PreToolUse', 'session_id': session}) + '\n'
    transfer = str(code / 'bin/fm-helm-transfer.sh')
    subprocess.run(['bash', transfer, 'hook-owned', '--generation', generation],
                   input=tool, text=True, check=True, env=os.environ)
    retired = subprocess.run(
        ['bash', transfer, 'hook-owned', '--generation', 'retired-fixture-epoch'],
        input=tool, text=True, capture_output=True, env=os.environ)
    Path(home / 'retired-guard.out').write_text(retired.stdout + retired.stderr)
    if retired.returncode == 0:
        raise SystemExit(32)
    if 'retired admission generation' not in Path(home / 'retired-guard.out').read_text():
        raise SystemExit(33)
    Path(home / 'fixture-hooks-ready').write_text(
        f'{session}|{generation}|{os.getpid()}\n')


def main():
    os.environ.pop('CLAUDE_PID', None)
    os.environ.pop('CLAUDE_CODE_SESSION_ID', None)
    session, settings = _args(sys.argv)
    if not session:
        raise SystemExit(31)
    home = Path(os.environ['FM_HOME'])
    code = Path(os.environ['HELM_FIXTURE_CODE'])
    emit_start(session, settings, home, code)
    if os.environ.get('HELM_FIXTURE_PRESTOPPED_CHILD') == '1':
        actor = subprocess.Popen(['sleep', '90'])
        os.kill(actor.pid, signal.SIGSTOP)
        Path(home / 'fixture-prestopped-pid').write_text(str(actor.pid) + '\n')
    if os.environ.get('HELM_FIXTURE_DUPLICATE_PROCESS') == '1':
        marker = home / 'fixture-duplicate-pid'
        if not marker.exists():
            pid = os.fork()
            if pid == 0:
                while True:
                    time.sleep(1)
            marker.write_text(str(pid) + '\n')
    if os.environ.get('HELM_FIXTURE_START_ESCAPE') == '1':
        marker = home / 'fixture-escape.json'
        if not marker.exists():
            sys.path.insert(0, str(code / 'bin'))
            import fm_helm_process as processes
            # exec -a makes sys.executable the synthetic Claude shell wrapper,
            # not a Python interpreter. Use a real inert external actor.
            child = subprocess.Popen(['sleep', '90'], start_new_session=True)
            marker.write_text(json.dumps(processes.kernel(child.pid)))
    foreign = os.environ.get('HELM_FIXTURE_FOREIGN_HOME')
    if foreign:
        marker = home / 'fixture-foreign.json'
        if not marker.exists():
            sys.path.insert(0, str(code / 'bin'))
            import fm_helm_process as processes
            child = subprocess.Popen(['sleep', '90'], env=dict(os.environ, FM_HOME=foreign))
            marker.write_text(json.dumps(processes.kernel(child.pid)))
    while True:
        wanted_path = home / 'new-context'
        if wanted_path.exists():
            wanted = wanted_path.read_text().strip()
            if wanted != session:
                session = wanted
                emit_start(session, settings, home, code)
        time.sleep(0.1)


if os.environ.get('HELM_FIXTURE_CODE') and os.environ.get('FM_HOME') and (
        '--session-id' in sys.argv or '--resume' in sys.argv
        or any(arg.endswith('helm-coordinator.sh') for arg in sys.argv)):
    main()
    raise SystemExit(0)
