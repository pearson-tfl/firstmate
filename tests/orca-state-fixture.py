#!/usr/bin/env python3
"""External Orca profile-store fixture, isolated by the calling test's HOME."""
import json
import os
from pathlib import Path
import sqlite3
import sys
import time

workspace, tab, mode, *siblings = sys.argv[1:]
if sys.platform == 'darwin':
    base = Path.home() / 'Library/Application Support/orca'
else:
    base = Path(os.environ.get('XDG_CONFIG_HOME', str(Path.home() / '.config'))) / 'orca'
profile = base / 'profiles/local-default'
profile.mkdir(parents=True, exist_ok=True)
(base / 'orca-profile-index.json').write_text(json.dumps({
    'schemaVersion': 1, 'activeProfileId': 'local-default',
    'profiles': [{'id': 'local-default'}],
}))
c = sqlite3.connect(profile / 'profile-state.db')
c.execute('CREATE TABLE IF NOT EXISTS profile_state_document_parts_meta (domain TEXT PRIMARY KEY, domain_version INTEGER)')
c.execute('CREATE TABLE IF NOT EXISTS profile_state_document_parts (domain TEXT, part_key TEXT, payload TEXT, PRIMARY KEY(domain,part_key))')
c.execute('INSERT OR REPLACE INTO profile_state_document_parts_meta VALUES (?,?)', ('workspaceSession', 1))
c.execute('DELETE FROM profile_state_document_parts WHERE domain=?', ('workspaceSession',))
remaining = siblings + ([tab] if mode == 'hidden-persisted' else [])
rows = {
    ('tabsByWorktree', workspace): [{'id': value} for value in remaining],
    ('unifiedTabs', workspace): [{'id': value, 'type': 'terminal'} for value in remaining],
    ('tabGroups', workspace): [],
    ('closedTerminalTabTombstonesByTabId', tab): {'worktreeId': workspace, 'reason': 'user', 'closedAt': int(time.time() * 1000)},
}
if mode == 'hidden-persisted':
    rows[('terminalLayoutsByTabId', tab)] = {'type': 'terminal', 'id': 'leaf'}
    rows[('sleepingAgentSessionsByPaneKey', tab + ':leaf')] = {'worktreeId': workspace, 'resumeCommand': 'claude --resume fixture'}
if mode == 'missing-receipt':
    del rows[('closedTerminalTabTombstonesByTabId', tab)]
if mode == 'ambiguous-part':
    rows[('tabsByWorktree', workspace)] = [{'id': tab}]
for key, value in rows.items():
    c.execute('INSERT INTO profile_state_document_parts VALUES (?,?,?)', ('workspaceSession', json.dumps(key), json.dumps(value)))
if mode == 'ambiguous-part':
    # Two encodings of one logical part: a decoder must not overwrite the
    # retained-tab witness just because the empty encoding sorts last.
    c.execute('INSERT INTO profile_state_document_parts VALUES (?,?,?)',
              ('workspaceSession', json.dumps(('tabsByWorktree', workspace), separators=(',', ':')), '[]'))
if mode == 'unknown-version':
    c.execute('UPDATE profile_state_document_parts_meta SET domain_version=42')
if mode in ('pin-preserved', 'pin-lost'):
    c.execute('INSERT OR REPLACE INTO profile_state_document_parts_meta VALUES (?,?)', ('worktreeMeta', 1))
    for identity, metadata in {
        'wt-john-first': {'isPinned': True, 'sortOrder': 10},
        workspace: {'isPinned': mode == 'pin-preserved', 'sortOrder': 20},
    }.items():
        c.execute('INSERT OR REPLACE INTO profile_state_document_parts VALUES (?,?,?)',
                  ('worktreeMeta', json.dumps([identity]), json.dumps(metadata)))
c.commit()
c.close()
