"""One negative resource fault during the real public reverse command.

The caller must first obtain its source seat and bot claim through the shipped
commands. This wrapper creates no Home/Transfer objects or authority state. It
runs the public parser/controller and injects one observation, journal or syscall
refusal after real stopping publication, then observes the actual identities.
"""
import json
import os
from pathlib import Path
import signal
import sys

code, evidence = map(Path, sys.argv[1:3])
mode = sys.argv[3]
if mode not in ('read', 'identity', 'journal', 'signal'):
    raise SystemExit('unknown negative fault mode')
sys.path.insert(0, str(code / 'bin'))
import fm_helm
import fm_helm_process as processes
import fm_helm_transfer as transfer

actual_put = transfer.put
actual_kernel = processes.kernel
actual_signal = os.kill
observed = {'mode': mode, 'armed': False, 'injected': False, 'actors': []}


def consume_fault():
    observed['armed'] = False
    observed['injected'] = True


def publish_then_arm(path, value):
    result = actual_put(path, value)
    if path.name == 'incoming-stopping.json':
        observed['actors'] = value['tree']
        observed['armed'] = True
        if mode == 'journal':
            consume_fault()
            raise OSError('injected stopping-journal acknowledgement loss')
    return result


def negative_observation(pid):
    if (mode in ('read', 'identity') and observed['armed']
            and any(item['pid'] == pid for item in observed['actors'])):
        consume_fault()
        if mode == 'read':
            raise OSError('injected pre-signal observation loss')
        actual = actual_kernel(pid)
        if actual is None:
            raise AssertionError('negative identity probe lost its real target')
        # A deliberately contradictory observation can only require refusal;
        # the real birth is preserved for cleanup, never used as a fake grant.
        return dict(actual, birth=[*actual['birth'], 'negative-reuse-observation'])
    return actual_kernel(pid)


def negative_signal(pid, number):
    if (mode == 'signal' and observed['armed'] and number == signal.SIGKILL
            and any(item['pid'] == pid for item in observed['actors'])):
        consume_fault()
        raise PermissionError('injected pre-signal syscall refusal')
    return actual_signal(pid, number)


transfer.put = publish_then_arm
processes.kernel = negative_observation
os.kill = negative_signal
sys.argv = [sys.argv[0], *sys.argv[4:]]
try:
    result = fm_helm.main()
finally:
    transfer.put = actual_put
    processes.kernel = actual_kernel
    os.kill = actual_signal
    observed['after'] = [{'before': actor, 'after': actual_kernel(actor['pid'])}
                         for actor in observed['actors']]
    evidence.write_text(json.dumps(observed, indent=2) + '\n')
sys.exit(result)
