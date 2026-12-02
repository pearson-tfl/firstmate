#!/usr/bin/env python3
"""Experimental Orca-owned Chat startup, deliberately separate from live dispatch.

The shell entry point owns usage. This module owns the prototype's exclusive
record directory: request.json before side effects, receipt.json for the raw
launch result, and metadata.json for the accepted Chat identity/login evidence.
An incomplete record is recovery evidence, never permission to launch again.
"""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from datetime import datetime, timezone


class Refused(Exception):
    """An unsupported or unproved startup contract."""


def requested_login(args):
    # Reuse the canonical pin precedence/parser, but never resolve credentials
    # or check a sign-in: the pin is evidence of a request, not applied startup.
    script = r'''
. "$1" || exit 1
config=$(fm_worker_account_config "$2" "$3" "$4") || exit 1
file=$(fm_worker_account_file "$2") || exit 3
token=$(fm_worker_account_read "$2" "$config/$file")
rc=$?
[ "$rc" != 3 ] || exit 3
[ "$rc" = 0 ] || { printf 'error: invalid account setting %s/%s\n' "$config" "$file" >&2; exit 1; }
printf '%s' "$token"
'''
    result = subprocess.run(['bash', '-c', script, 'pin-evidence',
                             str(Path(__file__).with_name('fm-worker-account-lib.sh')),
                             args.agent, str(args.home / 'config'),
                             args.id if args.kind == 'secondmate' else ''],
                            capture_output=True, text=True, timeout=15)
    if result.returncode == 3:
        return None
    if result.returncode:
        raise Refused(result.stderr.strip() or 'cannot read requested account setting')
    declared, _, providers = result.stdout.partition('\t')
    if providers:
        raise Refused('cannot honour config/pi-account provider allowlist in Orca-owned Chat startup; '
                      'use fm-spawn.sh with --backend tmux instead')
    return declared


def preflight(args):
    config = args.home / 'config'
    for name in ('launch-env-allowlist', 'launch-env-vault', 'launch-env-tmux-session',
                 'claude-permission-mode', 'codex-permission-mode', 'codex-approval-mode',
                 'worker-tmux-dir', 'compact-adviser', 'crew-loadout', 'crew-workflows',
                 'crew-exclude-tools', 'loadout-command', 'lavish-axi-host', 'trace-context',
                 'account-rules'):
        path = config / name
        if path.exists() or path.is_symlink():
            raise Refused(f'cannot honour config/{name} in Orca-owned Chat startup; '
                          'use fm-spawn.sh with --backend tmux instead')
    if args.effort and not args.model:
        raise Refused('--effort requires --model')
    if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9_-]*', args.id):
        raise Refused('--id must be a bare task slug')
    if os.environ.get('ORCA_PAIRING_CODE') or os.environ.get('ORCA_ENVIRONMENT', 'local') != 'local':
        raise Refused('ORCA_PAIRING_CODE/ORCA_ENVIRONMENT: only this host is supported')
    args.home = args.home.resolve(strict=True)
    args.workspace = args.workspace.resolve(strict=True)
    if not args.workspace.is_dir():
        raise Refused('--workspace must be a directory')
    if args.kind != 'secondmate':
        if not args.project:
            raise Refused('--project is required for an isolated worker')
        project = args.project.resolve(strict=True)
        top = subprocess.run(['git', '-C', str(args.workspace), 'rev-parse', '--show-toplevel'],
                             text=True, capture_output=True, check=True).stdout.strip()
        if Path(top).resolve() != args.workspace or args.workspace == project:
            raise Refused('worker --workspace must be an isolated git top-level, not --project')
        trees = subprocess.run(['git', '-C', str(args.workspace), 'worktree', 'list', '--porcelain'],
                               text=True, capture_output=True, check=True).stdout
        primary = trees.splitlines()[0].removeprefix('worktree ')
        if Path(primary).resolve() == args.workspace:
            raise Refused('worker --workspace is a primary checkout, not a linked worktree')
    args.prompt = args.brief.read_text()
    if not args.prompt.strip():
        raise Refused('--brief must not be empty')
    args.requested_account = requested_login(args)


def write_json(path, value):
    # The record directory is exclusive and private; replacement is atomic.
    temp = path.with_suffix('.tmp')
    with temp.open('x') as stream:
        json.dump(value, stream, indent=2)
        stream.write('\n')
    temp.replace(path)


class Launch:
    def __init__(self, args):
        self.args = args

    def call(self, *command):
        evidence = {('agent', 'launch'): 'launch-response.json',
                    ('orchestration', 'send'): 'mail-response.json'}.get(command[:2])
        try:
            reply = subprocess.run([self.args.orca_cli, *command, '--json'],
                                   cwd=self.args.workspace, capture_output=True, text=True, timeout=60)
        except subprocess.TimeoutExpired as error:
            if evidence:
                def text(value):
                    return value.decode(errors='replace') if isinstance(value, bytes) else value
                write_json(self.args.record / evidence,
                           {'timeout': True, 'stdout': text(error.stdout), 'stderr': text(error.stderr)})
            raise Refused(f'Orca {command[0]} {command[1]} timed out; do not retry as a fresh launch') from error
        if evidence:
            write_json(self.args.record / evidence,
                       {'exit': reply.returncode, 'stdout': reply.stdout, 'stderr': reply.stderr})
        if reply.returncode:
            raise Refused(f'Orca {command[0]} {command[1]} failed; outcome may be unknown')
        data = json.loads(reply.stdout)
        if not isinstance(data, dict) or data.get('ok') is not True or not isinstance(data.get('result'), dict):
            raise Refused(f'Orca {command[0]} {command[1]} did not return an accepted result')
        return data

    def host_selection(self):
        # Host selection is NOT proof of a chat's authentication. Do not copy
        # email, tokens, config roots or a requested pin into the account field.
        try:
            reply = self.call('account', 'list')['result']
            provider = reply.get(self.args.agent)
            if not isinstance(provider, dict):
                return 'unknown'
            value = provider.get('activeAccountId')
            return value if isinstance(value, str) and value else 'unknown'
        except (Refused, OSError, ValueError, subprocess.SubprocessError):
            return 'unknown'

    def run(self):
        args = self.args
        workspace = self.call('worktree', 'show', '--worktree', 'path:' + str(args.workspace))
        worktree = workspace['result'].get('worktree', {})
        worktree_id = worktree.get('id')
        if worktree.get('path') != str(args.workspace) or not isinstance(worktree_id, str) or not worktree_id:
            raise Refused('Orca did not resolve the exact requested workspace; nothing launched')
        before = self.host_selection()
        # Reserve durable recovery evidence BEFORE any launch. An existing
        # directory, even an empty or failed one, refuses rather than duplicates.
        args.record.mkdir(mode=0o700)
        request = {'schema': 'fm-orca-chat-prototype.v1', 'id': args.id, 'kind': args.kind,
                   'workspace': str(args.workspace), 'orca_worktree_id': worktree_id,
                   'agent': args.agent, 'model_requested': args.model, 'effort_requested': args.effort,
                   'requested_account': args.requested_account, 'host_selection_before': before,
                   'created_at': datetime.now(timezone.utc).isoformat(), 'state': 'launch-intent'}
        write_json(args.record / 'request.json', request)
        command = ['agent', 'launch', '--agent', args.agent, '--worktree', 'id:' + worktree_id,
                   '--surface', 'chat']
        if args.model:
            command.extend(['--model', args.model])
        if args.effort:
            command.extend(['--effort', args.effort])
        # No prompt yet: Orca may fall back to a terminal despite --surface.
        # Preserve its receipt and never give that fallback any assigned work.
        receipt = self.call(*command)
        write_json(args.record / 'receipt.json', receipt)
        result = receipt['result']
        outcome = result.get('outcome', {})
        session = outcome.get('sessionId')
        handle = outcome.get('handle')
        if (result.get('worktreeId') != worktree_id or outcome.get('kind') != 'structured'
                or not isinstance(session, str) or not re.fullmatch(r'[a-zA-Z0-9_-]+', session)
                or handle != 'orca_session_id:' + session):
            raise Refused('Orca did not prove the requested Chat surface/identity; '
                          f'no task sent; inspect {args.record}/receipt.json; do not relaunch')
        after = self.host_selection()
        metadata = {**request, 'state': 'chat-created', 'surface': 'chat',
                    'startup_owner': 'orca', 'orca_session_id': handle,
                    'account_owner': 'orca', 'account': 'unverified',
                    'account_evidence': 'host selection only; no per-session login evidence',
                    'host_selection_after': after,
                    'host_selection_changed': before != after,
                    'applied_settings': ['surface=chat'],
                    'environment_bridge': 'none', 'permission_policy': 'orca-owned-unverified'}
        write_json(args.record / 'metadata.json', metadata)
        # Publish identity before the first task message; mail never types into
        # a composer. A lost send response remains uncertain, never auto-retried.
        delivery = self.call('orchestration', 'send', '--to', handle,
                             '--subject', 'Firstmate prototype ' + args.id, '--body', args.prompt)
        write_json(args.record / 'delivery.json', delivery)
        metadata['state'] = 'task-mail-accepted'
        write_json(args.record / 'metadata.json', metadata)
        print(json.dumps(metadata))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('home', 'workspace', 'brief', 'record'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--orca-cli', required=True)
    parser.add_argument('--kind', choices=('ship', 'scout', 'secondmate'), required=True)
    parser.add_argument('--id', required=True)
    parser.add_argument('--agent', choices=('claude', 'codex', 'pi', 'omp'), required=True)
    parser.add_argument('--project', type=Path)
    parser.add_argument('--model')
    parser.add_argument('--effort')
    args = parser.parse_args()
    try:
        preflight(args)
        old_umask = os.umask(0o077)
        try:
            Launch(args).run()
        finally:
            os.umask(old_umask)
        return 0
    except (Refused, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f'error: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
