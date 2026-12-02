#!/usr/bin/env python3
"""Presentation-only dual-post receipts; never closes a task or status decision.

Usage: python3 bin/fm-hold-posted.py record TASK CARD_URL CHANNEL MESSAGE_TS
       python3 bin/fm-hold-posted.py record-message TEXT_FILE CHANNEL MESSAGE_TS
       python3 bin/fm-hold-posted.py proven
       python3 bin/fm-hold-posted.py filter-open < open-decisions.tsv

After a successful Slack chat.postMessage, record the returned channel/ts and
its exact linked card. record-message selects current captain-held tasks whose
card URLs appear verbatim in TEXT_FILE (also accepts Slack <url|label> links).
No API writes or credential handling occur here. Recording an old Slack message
before the current hold-set timestamp is refused. A receipt is evidence of that
post, not permission to post. Call only after successful delivery.

One atomic, mode-0600 JSON file per held task lives in
$FM_DATA_OVERRIDE/captain-hold-posted, else $FM_HOME/data/captain-hold-posted.
FM_HOLD_POSTED_DIR overrides only this receipt directory, for staged backfill or
read-only proof. Records bind task id, hold-set stamp and reason digest, exact
card URL, Slack channel/ts, and fingerprints of the existing linked decisions.
Re-holding or changing the question invalidates the receipt. Newly raised or
changed decisions remain visible. No receipts or malformed/unreadable evidence
means no omission. Missing tools/failed reads retain all affected holds.

proven emits held ids only after fm-captain-board.sh proves the RECEIPTED card
is currently open on this home's configured board. filter-open applies that
same proof to TSV from fm-classify-lib.sh and drops only receipted decisions.
Neither command writes home state or advances status cursors. Python 3 and
compatible tasks-axi are required; board proof retains its existing ntn contract.
"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
HOME = Path(os.environ.get('FM_HOME') or os.environ.get('FM_ROOT_OVERRIDE') or ROOT.parent)
DATA = Path(os.environ.get('FM_DATA_OVERRIDE') or HOME / 'data')
STATE = Path(os.environ.get('FM_STATE_OVERRIDE') or HOME / 'state')
CONFIG = Path(os.environ.get('FM_CONFIG_OVERRIDE') or HOME / 'config')
STORE = Path(os.environ.get('FM_HOLD_POSTED_DIR') or DATA / 'captain-hold-posted')
SCHEMA = 'fm-hold-posted.v1'
SLUG = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]*$')
CHANNEL = re.compile(r'^[CGD][A-Z0-9]+$')
TS = re.compile(r'^\d+\.\d{6}$')
URL = re.compile(r'https://[^\s<>"|()]+')
CARD = re.compile(r'^https://(?:[a-z0-9-]+\.)?notion\.(?:so|site|com)/', re.I)


def run(args, **kwargs):
    return subprocess.run(args, check=True, text=True, capture_output=True,
                          timeout=120, **kwargs).stdout


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def fields(line):
    return [json.loads(s) if s.startswith('"') else s
            for s in re.findall(r'"(?:[^"\\]|\\.)*"|[^,]+', line)]


def inventory():
    """Use the configured backend via its existing public addressing owner."""
    text = run(['bash', str(ROOT / 'fm-tasks-axi.sh'), 'list', '--state', 'held',
                '--fields', 'hold_kind,hold_reason,body'])
    columns, rows = [], {}
    for line in text.splitlines():
        header = re.match(r'^tasks\[\d+\]\{([^}]+)\}:', line)
        if header:
            columns = header[1].split(',')
        elif columns and line.startswith('  '):
            row = dict(zip(columns, fields(line[2:])))
            if row.get('hold_kind') != 'captain' or row.get('state') == 'done':
                continue
            stamp = re.match(r'^Captain hold set: (\d{4}-\d\d-\d\d(?:T\d\d:\d\d:\d\dZ)?)(?:\n|$)', row.get('body', ''))
            if not stamp or not SLUG.fullmatch(row.get('id', '')):
                continue
            row['hold_instance'] = stamp[1] + '#' + digest(row.get('hold_reason', ''))
            row['hold_set'] = stamp[1]
            row['urls'] = set(URL.findall(row.get('title', '') + ' ' + row.get('hold_reason', '')))
            rows[row['id']] = row
    return rows


def open_decisions():
    return run(['bash', '-c', '. "$1/fm-classify-lib.sh"; scan_open_decisions "$2"',
                '_', str(ROOT), str(STATE)]).splitlines()


def valid_delivery(row, card, channel, ts):
    if not CARD.match(card) or card not in row['urls']:
        raise ValueError('card URL must occur exactly in the current held question')
    if not CHANNEL.fullmatch(channel) or not TS.fullmatch(ts):
        raise ValueError('invalid Slack channel or message timestamp')
    start = datetime.datetime.fromisoformat(row['hold_set'].replace('Z', '+00:00'))
    if start.tzinfo is None:
        start = start.replace(tzinfo=datetime.timezone.utc)
    if float(ts) < start.timestamp():
        raise ValueError('Slack message predates this hold instance')


def record(row, card, channel, ts, decisions):
    valid_delivery(row, card, channel, ts)
    linked = []
    for line in decisions:
        task, key, _verb, note = line.split('\t', 3)
        if (task == row['id'] or re.fullmatch(r'captain-hold-' + re.escape(row['id']) + r'-\d+', key)
                or card in URL.findall(note)):
            linked.append(digest(line))
    receipt = dict(schema=SCHEMA, task=row['id'], hold_instance=row['hold_instance'],
                   card_url=card, slack_channel=channel, slack_ts=ts, decisions=linked)
    STORE.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix='.receipt-', dir=STORE)
    try:
        with os.fdopen(fd, 'w') as out:
            json.dump(receipt, out, sort_keys=True)
            out.write('\n')
        os.replace(name, STORE / (row['id'] + '.json'))
    finally:
        if os.path.exists(name):
            os.unlink(name)
    print(row['id'])


def proven_receipts():
    if not (CONFIG / 'captain-board').is_file() or not STORE.is_dir():
        return {}
    paths = list(STORE.glob('*.json'))
    if not paths:
        return {}
    rows, receipts = inventory(), {}
    for path in paths:
        try:
            if path.is_symlink():
                continue
            receipt = json.loads(path.read_text())
            task = receipt['task']
            row = rows[task]
            if (path.name != task + '.json' or receipt['schema'] != SCHEMA
                    or receipt['hold_instance'] != row['hold_instance']
                    or not isinstance(receipt['decisions'], list)
                    or not all(isinstance(d, str) and re.fullmatch('[0-9a-f]{64}', d)
                               for d in receipt['decisions'])):
                continue
            valid_delivery(row, receipt['card_url'], receipt['slack_channel'], receipt['slack_ts'])
            receipts[task] = receipt
        except (OSError, ValueError, KeyError, TypeError):
            continue
    if not receipts:
        return {}
    pairs = ''.join(task + '\t' + r['card_url'] + '\n' for task, r in receipts.items())
    ids = run(['bash', str(ROOT / 'fm-captain-board.sh'), str(CONFIG / 'captain-board')], input=pairs)
    return {task: receipts[task] for task in ids.splitlines() if task in receipts}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    for cmd, arg in [('record', 'task'), ('record-message', 'text_file')]:
        p = sub.add_parser(cmd)
        p.add_argument(arg)
        if cmd == 'record':
            p.add_argument('card_url')
        p.add_argument('channel')
        p.add_argument('ts')
    sub.add_parser('proven')
    sub.add_parser('filter-open')
    args = parser.parse_args()
    original = sys.stdin.read() if args.command == 'filter-open' else ''
    try:
        if args.command in ('proven', 'filter-open'):
            receipts = proven_receipts()
            if args.command == 'proven':
                for task in sorted(receipts):
                    print(task)
            else:
                covered = {d for r in receipts.values() for d in r['decisions']}
                for line in original.splitlines(keepends=True):
                    if digest(line.rstrip('\n')) not in covered:
                        sys.stdout.write(line)
        else:
            if args.command == 'record-message':
                links = {u for u in URL.findall(Path(args.text_file).read_text()) if CARD.match(u)}
                # Ordinary Slack posts cannot receipt a held card. Avoid reading
                # the backlog, and especially folding every task's status history.
                if not links:
                    return 0
                matches = [(row, sorted(row['urls'] & links)) for row in inventory().values()
                           if row['urls'] & links]
                if not matches:
                    return 0
                decisions = open_decisions()
                for row, cards in matches:
                    record(row, cards[0], args.channel, args.ts, decisions)
            else:
                rows = inventory()
                decisions = open_decisions()
                record(rows[args.task], args.card_url, args.channel, args.ts, decisions)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        print('fm-hold-posted: keeping holds visible: ' + str(exc), file=sys.stderr)
        if args.command == 'filter-open':
            sys.stdout.write(original)
        if args.command not in ('proven', 'filter-open'):
            return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
