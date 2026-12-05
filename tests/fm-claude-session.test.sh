#!/usr/bin/env bash
# Public native-record verifier, with a real live process and process generation.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP_ROOT=$(fm_test_tmproot fm-claude-session)
python3 - "$ROOT" "$TMP_ROOT" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
root, tmp = map(Path, sys.argv[1:])
(tmp / 'sessions').mkdir(parents=True)
(tmp / 'claude').symlink_to('/bin/sleep')
process = subprocess.Popen([str(tmp / 'claude'), '60'])
try:
    env = dict(os.environ, LC_ALL='C')
    stat = Path('/proc') / str(process.pid) / 'stat'
    start = (stat.read_text().rsplit(')', 1)[1].split()[19] if stat.exists() else
             subprocess.check_output(['ps','-p',str(process.pid),'-o','lstart='],env=env,text=True).strip())
    sid = 'b8113c88-1111-4222-8333-444455558888'
    record = dict(pid=process.pid, sessionId=sid, cwd=str(tmp), status='idle', procStart=start)
    path = tmp / 'sessions' / (str(process.pid) + '.json')
    command = [sys.executable,str(root / 'bin/fm-claude-session.py'),str(tmp),sid,str(tmp),'idle']
    def check(ok):
        path.write_text(json.dumps(record))
        result = subprocess.run(command,capture_output=True,text=True)
        assert (result.returncode == 0) == ok, result.stderr
        if ok:
            assert result.stdout.strip() == str(process.pid)
    check(True)
    record['status']='busy'; check(False)
    record['status']='idle'; record['sessionId']='different'; check(False)
    record['sessionId']=sid; record['cwd']='/wrong'; check(False)
    record['cwd']=str(tmp); record['procStart']='wrong-generation'; check(False)
    record['procStart']=start; check(True)
    # One local copy under a second name - a symlink, or a bind mount such as
    # /Users/<user> over /home/<user> - is the same local copy.
    (tmp / 'link').symlink_to(tmp, target_is_directory=True)
    record['cwd']=str(tmp / 'link'); check(True)
    bound = [sys.executable, str(root / 'tests/bind-alias-fixture.py'), str(tmp), str(tmp / 'bind-alias')] + command[1:]
    record['cwd']=str(tmp / 'bind-alias'); path.write_text(json.dumps(record))
    result = subprocess.run(bound, capture_output=True, text=True)
    assert result.returncode == 0 and result.stdout.strip() == str(process.pid), result.stderr
    record['cwd']=str(tmp); path.write_text(json.dumps(record))
    # Locale must not change the generation check on macOS.
    localized = dict(os.environ, LC_ALL='en_GB.UTF-8')
    assert subprocess.run(command,env=localized,capture_output=True).returncode == 0
    process.terminate();process.wait()
    check(False)
    print('PASS: real process, session/cwd/status/generation refusal, second folder names, locale, stopped process')
finally:
    if process.poll() is None:
        process.terminate();process.wait()
PY
rc=$?
[ "$rc" -eq 0 ] || fail "native Claude session public CLI tests failed"
pass "native session verification binds the exact live process generation"

python3 - "$ROOT" "$TMP_ROOT" <<'PY'
from pathlib import Path
import subprocess
import sys

root, tmp = map(Path, sys.argv[1:])
sid = '0a88f8a7-cae5-4d49-b81d-eb86b5c55b8b'
ordinary = tmp / 'ordinary'
recorded = tmp / 'recorded'
cmd = [sys.executable, str(root / 'bin/fm-claude-session.py'), 'transcript-root', sid]


def plant(store):
    dest = store / 'projects' / 'proj'
    dest.mkdir(parents=True)
    (dest / f'{sid}.jsonl').write_text('{}\n')


def run(*roots):
    return subprocess.run(cmd + [str(p) for p in roots], capture_output=True, text=True)


plant(ordinary)
none = run(recorded, ordinary)
assert none.returncode == 0, none.stderr
assert none.stdout.strip() == str(ordinary.resolve()), none.stdout

# Distinct config roots can still be one physical transcript store.
recorded.mkdir()
(recorded / 'projects').symlink_to(ordinary / 'projects', target_is_directory=True)
shared = run(recorded, ordinary)
assert shared.returncode == 0, shared.stderr
assert shared.stdout.strip() == str(recorded.resolve()), shared.stdout
reverse = run(ordinary, recorded)
assert reverse.returncode == 0, reverse.stderr
assert reverse.stdout.strip() == str(ordinary.resolve()), reverse.stdout
(recorded / 'projects').unlink()

# One config root reached under a bind-mounted second name is one store.
alias = tmp / 'ordinary-alias'
bound = subprocess.run([sys.executable, str(root / 'tests/bind-alias-fixture.py'), str(ordinary), str(alias)]
                       + cmd[1:] + [str(ordinary), str(alias)], capture_output=True, text=True)
assert bound.returncode == 0, bound.stderr
assert bound.stdout.strip() == str(ordinary.resolve()), bound.stdout

plant(recorded)
both = run(recorded, ordinary)
assert both.returncode == 2, both.stdout
assert str(recorded.resolve()) in both.stderr and str(ordinary.resolve()) in both.stderr, both.stderr

empty = tmp / 'empty-a'
other = tmp / 'empty-b'
empty.mkdir()
other.mkdir()
missing = run(empty, other)
assert missing.returncode == 1, missing.stdout
assert str(empty.resolve()) in missing.stderr and str(other.resolve()) in missing.stderr, missing.stderr
wild = subprocess.run(cmd[:-1] + ['0a88*', str(ordinary)], capture_output=True, text=True)
assert wild.returncode != 0, wild.stdout
print('PASS: transcript-root unique ordinary, both, and neither')
PY
rc=$?
[ "$rc" -eq 0 ] || fail "transcript-root public CLI tests failed"
pass "transcript-root names the unique config dir that holds the session jsonl, or names both paths"
