#!/usr/bin/env python3
"""Stateful Orca CLI boundary for fm-afk-launch tests; never contacts Orca."""
import json
import os
from pathlib import Path
import sys

args = sys.argv[1:]
root = Path(os.environ['FM_TEST_ORCA_AFK'])
mode = os.environ.get('FM_TEST_ORCA_AFK_MODE', '')
workspace = 'test-repo::/scratch/seat'
handle = 'term_afk-owned'


def option(name, default=''):
    return args[args.index(name) + 1] if name in args else default


def reply(result):
    print(json.dumps({'ok': True, 'result': result}))


def terminal(target):
    return {'handle': target, 'worktreeId': workspace, 'executionHostId': 'local',
            'tabId': target, 'leafId': 'leaf', 'connected': True,
            'surface': 'tab' if mode == 'visible' else 'background'}


# A local route is a CLI option, not ORCA_ENVIRONMENT=local (which the real
# 1.4.290 CLI rejects as an unknown saved environment).
if option('--environment') != 'local':
    print('{"ok":false,"error":{"code":"invalid_argument"}}')
    sys.exit(1)

command = tuple(args[:2])
if args[:1] == ['status']:
    reply({'runtime': {'reachable': True, 'state': 'ready', 'remoteUpdateSupport': {
        'installMode': 'desktop' if mode == 'desktop' else 'unsupported-headless-serve'}}})
elif command == ('terminal', 'create'):
    (root / 'created').write_text(handle)
    reply({'terminal': terminal(handle)})
elif command == ('terminal', 'show'):
    reply({'terminal': terminal(option('--terminal'))})
elif command == ('agent', 'list'):
    reply({'agents': []})
elif command == ('terminal', 'read'):
    closed = (root / 'closed').exists()
    if mode == 'unconfirmed' and closed:
        print('{"ok":false,"error":{"code":"transport_error"}}')
        sys.exit(1)
    reply({'terminal': {'status': 'exited' if closed else 'running',
                        'source': 'screen', 'tail': ['│ > foreign │'] if mode == 'foreign' else ['scratch$ ']}})
elif command == ('terminal', 'send'):
    (root / 'sent').write_text(option('--text'))
    if mode == 'send-failed':
        print('{"ok":false,"error":{"code":"send_failed"}}')
        sys.exit(1)
    reply({'accepted': True})
elif command == ('terminal', 'close'):
    (root / 'closed').write_text(option('--terminal'))
    reply({})
else:
    print('Unexpected fake Orca call: ' + repr(args), file=sys.stderr)
    sys.exit(2)
