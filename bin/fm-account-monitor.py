#!/usr/bin/env python3
"""Linux account-rules fallback for cswap's unavailable usage.

Usage: fm-account-monitor.py < eligible-cswap-list.json
Print a number-keyed map of {five, seven} or {reason}; never credentials.
Linux reads the Mac's live monitor over SSH, not UM_DIR or a local copy.
FM_ACCOUNT_RULES_MONITOR_HOST selects the SSH destination (default: mac).
The monitor wire fields follow Agent-Harness-Reconfig
ops/usage-reading/usage_reading.py:classify_monitor; freshness bounds are
900s table age and 1500s table-plus-source total age.
Identity follows its placement.py:current_account_email public offline API.
Profile roots come from fm_account_rules_profile, including cswap preparation.
All subprocesses are bounded; no global switch, login or Claude launch occurs.
"""

import datetime
import json
import math
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

MAX_TABLE_AGE = 900
MAX_TOTAL_AGE = 1500
# Filter on the writer host, just as placement does. No credential material
# crosses SSH, and neither the remote filename nor code comes from input.
REMOTE_READ = """
import json, os, sys
try:
    with open(os.path.expanduser('~/.orca/bots/usage-monitor/logins.json')) as f:
        d = json.load(f)
    print(json.dumps({'epoch': d['epoch'], 'logins': [
        {k: row.get(k) for k in ('email', 'five', 'seven', 'note',
                                'fiveResetsAt', 'sevenResetsAt')}
        for row in d['logins']]}))
except FileNotFoundError:
    sys.exit(3)
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    sys.exit(4)
"""


def monitor_document():
    host = os.environ.get('FM_ACCOUNT_RULES_MONITOR_HOST', 'mac')
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._@:-]*', host):
        return None, 'unknown usage monitor SSH host'
    try:
        result = subprocess.run(
            ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', host,
             'python3 -c ' + shlex.quote(REMOTE_READ)],
            capture_output=True, text=True, timeout=10)
        if result.returncode == 3:
            return None, 'missing usage monitor source on Mac'
        if result.returncode == 4:
            return None, 'unknown usage monitor source (unreadable JSON)'
        if result.returncode != 0:
            return None, 'unavailable usage monitor source over SSH'
        return json.loads(result.stdout), None
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None, 'unavailable or unknown usage monitor source over SSH'


def credential_email(number):
    """Resolve the root cswap will use, then ask its offline identity API.

    A proven disagree result identifies the credential, not the cached email.
    Failed profile preparation and every unproven verdict fail closed.
    """
    try:
        result = subprocess.run(
            ['bash', '-c', '. "$1"; fm_account_rules_profile "$2" claude',
             'fm-account-monitor', str(Path(__file__).resolve().with_name(
                 'fm-worker-account-lib.sh')), str(number)],
            capture_output=True, text=True, timeout=60)
        if result.returncode != 0:
            return None
        root = result.stdout
        profile = root or str(Path.home() / '.claude')
        env = dict(os.environ)
        env.pop('CLAUDE_CONFIG_DIR', None)
        if root:
            env['CLAUDE_CONFIG_DIR'] = root
        result = subprocess.run(
            ['cswap', 'whoami', '--json'],
            env=env,
            capture_output=True, text=True, timeout=2.5)
        data = json.loads(result.stdout)
        if not isinstance(data, dict):
            return None
        expected = {'agree': 0, 'disagree': 1}.get(data.get('verdict'))
        config, slot = data.get('configDir'), data.get('credentialSlot')
        email = data.get('credentialEmail')
        if (expected is None or result.returncode != expected
                or type(data.get('schemaVersion')) is not int
                or data['schemaVersion'] != 1
                or data.get('credentialPresent') is not True
                or not isinstance(config, str)
                or os.path.realpath(config) != os.path.realpath(profile)
                or not isinstance(slot, str) or not slot.isdigit()
                or int(slot) < 1
                or not isinstance(email, str) or not email.strip()):
            return None
        return email
    except (OSError, ValueError, TypeError, subprocess.TimeoutExpired):
        return None


def number_value(value):
    return (type(value) in (int, float) and math.isfinite(value))


def windows(document, email, now):
    """Return both fresh windows, or an explicit unknown reason."""
    if not isinstance(document, dict):
        return {'reason': 'unknown usage monitor document'}
    epoch, logins = document.get('epoch'), document.get('logins')
    if not number_value(epoch) or not isinstance(logins, list):
        return {'reason': 'unknown usage monitor table time or accounts'}
    if not 0 <= now - epoch <= MAX_TABLE_AGE:
        return {'reason': f'stale or future usage monitor table ({MAX_TABLE_AGE}s bound)'}
    matches = [r for r in logins if isinstance(r, dict)
               and r.get('email') == email]
    if len(matches) != 1:
        return {'reason': 'unknown account: no unique usage monitor reading'}
    row = matches[0]
    note = row.get('note')
    age = re.fullmatch(r'([0-9]+)s old', note) if isinstance(note, str) else None
    if age is None:
        return {'reason': 'unknown usage monitor source age'}
    if now - epoch + int(age[1]) > MAX_TOTAL_AGE:
        return {'reason': f'stale usage monitor source measurement ({MAX_TOTAL_AGE}s bound)'}
    for field in ('five', 'seven'):
        if not number_value(row.get(field)):
            return {'reason': 'unknown usage monitor percentage'}
        reset = row.get(field + 'ResetsAt')
        try:
            reset_at = (datetime.datetime.fromisoformat(reset).timestamp()
                        if reset is not None else None)
        except (ValueError, TypeError, OverflowError):
            return {'reason': 'unknown usage monitor reset time'}
        if reset_at is not None and reset_at <= now:
            return {'reason': 'stale usage monitor window has ended'}
    return {field: row[field] for field in ('five', 'seven')}


def main():
    data = json.load(sys.stdin)
    document, reason = monitor_document()
    readings = {}
    for account in data['accounts']:
        n = account['number']
        if account.get('usageStatus') == 'stored_credential_stale':
            readings[str(n)] = {'reason': 'stored login refused (stored_credential_stale)'}
            continue
        email = credential_email(n) if not reason else None
        readings[str(n)] = ({'reason': reason} if reason else
                            {'reason': 'unknown local credential identity (cswap whoami)'}
                            if email is None else windows(document, email, time.time()))
    print(json.dumps(readings, allow_nan=False))


if __name__ == '__main__':
    main()
