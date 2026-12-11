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
# A real named process, not a renamed multicall coreutils/sleep (which may
# reject an argv[0] named claude before it ever sleeps).
subprocess.run(['cc', '-x', 'c', '-', '-o', str(tmp / 'claude')],
               input='#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n',
               text=True, check=True)
process = subprocess.Popen([str(tmp / 'claude')])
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
    busy = subprocess.run(command, capture_output=True, text=True)
    assert 'busy' in busy.stderr and 'wait' in busy.stderr, busy.stderr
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

# SessionStart rotates the conversation without replacing the armed process.
# Only that incarnation's receipt may refresh the public task record.
mkdir -p "$TMP_ROOT/state" "$TMP_ROOT/wt"
gen=$(bash "$ROOT/bin/fm-busy-event.sh" arm "$TMP_ROOT/state" rotated) || fail 'arm rotation fixture'
printf 'harness=claude\nworktree=%s\nbusy_gen=%s\nagent_session_id=old\ncustom=keep\ncustom=also-keep\n' \
  "$TMP_ROOT/wt" "$gen" > "$TMP_ROOT/state/rotated.meta"
sid=2831da70-42a0-4dd1-bf45-2945f5415381
printf '{"session_id":"%s","cwd":"%s","transcript_path":"%s/%s.jsonl"}\n' \
  "$sid" "$TMP_ROOT/wt" "$TMP_ROOT" "$sid" \
  | python3 "$ROOT/bin/fm-launch-verify.py" record-claude "$TMP_ROOT/state/rotated.launch-readback.json" "$gen" \
  || fail 'record rotated SessionStart'
cp "$TMP_ROOT/state/rotated.meta" "$TMP_ROOT/pre-sync-meta"
bash "$ROOT/bin/fm-claude-session-sync.sh" "$TMP_ROOT/state" rotated --check-only || fail 'check rotated receipt'
cmp -s "$TMP_ROOT/pre-sync-meta" "$TMP_ROOT/state/rotated.meta" || fail 'receipt check overwrote the authoritative pointer'
bash "$ROOT/bin/fm-claude-session-sync.sh" "$TMP_ROOT/state" rotated || fail 'sync rotated session'
assert_grep "agent_session_id=$sid" "$TMP_ROOT/state/rotated.meta" 'record follows current SessionStart'
assert_grep 'custom=keep' "$TMP_ROOT/state/rotated.meta" 'sync preserves unrelated record fields'
assert_grep 'custom=also-keep' "$TMP_ROOT/state/rotated.meta" 'sync does not impose uniqueness on unrelated metadata'
cp "$TMP_ROOT/state/rotated.meta" "$TMP_ROOT/expected-meta"
# A hook may defer to a publisher; destructive control must not mistake that
# deferral for proof that the recorded conversation is current.
python3 - "$ROOT" "$TMP_ROOT" <<'PY'
from pathlib import Path
import subprocess
import sys
root, tmp = map(Path, sys.argv[1:])
meta = tmp / 'state/rotated.meta'
original = meta.read_bytes()
lock = tmp / 'state/.meta-rotated.lock'
holder = subprocess.Popen([str(tmp / 'claude')])
try:
    lock.mkdir()
    (lock / 'pid').write_text(str(holder.pid) + '\n')
    command = ['bash', str(root / 'bin/fm-claude-session-sync.sh'), str(tmp / 'state'), 'rotated']
    hook = subprocess.run(command, capture_output=True, text=True)
    assert hook.returncode == 0, hook.stderr
    for mode in ('--require-sync', '--check-only'):
        control = subprocess.run(command + [mode], capture_output=True, text=True)
        assert control.returncode == 75 and 'lock' in control.stderr, control.stderr
        assert meta.read_bytes() == original
finally:
    (lock / 'pid').unlink()
    lock.rmdir()
    holder.terminate()
    holder.wait()
# Only a well-formed retired generation earns the stopped-endpoint exception;
# a missing or malformed generation must remain an invalid receipt.
import json
receipt = tmp / 'state/rotated.launch-readback.json'
receipt_bytes = receipt.read_bytes()
try:
    for generation, expected in [(None, 1), ([], 1), ('retired-generation', 76)]:
        record = json.loads(receipt_bytes)
        record['generation'] = generation
        receipt.write_text(json.dumps(record))
        for mode in ('--require-sync', '--check-only'):
            result = subprocess.run(command + [mode], capture_output=True, text=True)
            assert result.returncode == expected, (generation, mode, result.returncode, result.stderr)
            assert meta.read_bytes() == original
finally:
    receipt.write_bytes(receipt_bytes)
PY
rc=$?
[ "$rc" -eq 0 ] || fail 'control preflight must refuse deferred or malformed session synchronization'
# A late old hook still knows its generation, but cannot rewrite a new task.
bash "$ROOT/bin/fm-busy-event.sh" arm "$TMP_ROOT/state" rotated >/dev/null || fail 'replace incarnation'
bash "$ROOT/bin/fm-claude-session-sync.sh" "$TMP_ROOT/state" rotated >/dev/null 2>&1
rc=$?
[ "$rc" -ne 0 ] || fail 'old-generation SessionStart must refuse'
cmp -s "$TMP_ROOT/expected-meta" "$TMP_ROOT/state/rotated.meta" || fail 'old hook rewrote current task'
pass 'SessionStart refreshes the task conversation without letting an old incarnation rewrite it'
