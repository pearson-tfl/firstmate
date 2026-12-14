#!/usr/bin/env bash
# Mechanical addressed-report delivery, entirely inside scratch homes.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TMP_ROOT=$(fm_test_tmproot fm-report-delivery)

make_world() {
  WORLD="$TMP_ROOT/world-$RANDOM"
  PARENT="$WORLD/main"
  MATE="$WORLD/mate"
  mkdir -p "$PARENT/state" "$PARENT/config" "$PARENT/data" "$MATE/state"
  printf '%s\n' "${1:-mate}" > "$MATE/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$PARENT" > "$MATE/.fm-secondmate-parent"
}
report() {
  env FM_HOME="$MATE" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-secondmate-report.sh" "$@"
}
deliver() {
  env FM_HOME="$PARENT" FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    FM_REPORT_RETRY_SECS=0 bash "$ROOT/bin/fm-secondmate-report.sh" --deliver
}
receipts() {
  env FM_HOME="$PARENT" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending --all-handled
}

test_report_reaches_sleeping_main() {
  make_world
  # No endpoint, agent, or main process exists in this scratch home.
  report --to main --event-id 0123456789abcdef working corr=1111111111111111 'merged change' || fail 'report rejected'
  deliver || fail 'delivery failed'
  local result
  result=$(receipts) || fail 'receipts failed'
  printf '%s' "$result" | grep -q 'merged change' || fail 'report never reached sleeping main inbox'
  printf '%s' "$result" | grep -q 'report-0123456789abcdef-main' || fail 'event and recipient identity missing'
  pass 'addressed report reaches main with no main process or model turn'
}

test_routine_resumed_conversation_does_not_own_delivery() {
  make_world
  local peer="$WORLD/peer" key seq result home
  mkdir -p "$peer/state" "$peer/config" "$peer/data"
  printf 'peer\n' > "$peer/.fm-secondmate-home"
  printf -- '- peer - scratch (home: %s; scope: test; projects: ; added 2026-12-14)\n' "$peer" > "$PARENT/data/secondmates.md"
  # Retained conversation state predates routing instructions. No engine runs:
  # transport must work even when its resumed conversation never relays.
  printf 'holder:claude\n' > "$PARENT/state/.lock"
  printf 'pre-relay-session\n' > "$PARENT/state/.lock-session"
  printf 'claude sonnet\n' > "$PARENT/config/supervision-host"
  printf 'Classify fleet events; this cached prompt contains no relay instruction.\n' > "$PARENT/state/.supervision-host-prompt"
  # shellcheck disable=SC2016 # Expansion belongs to the child bash.
  key=$(env FM_HOME="$PARENT" FM_STATE_OVERRIDE= bash -c '
    . "$1/bin/fm-wake-lib.sh"
    . "$1/bin/fm-supervision-engine-lib.sh"
    fm_supervision_host_main_key "$FM_HOME/state"
  ' _ "$ROOT") || fail 'retained conversation has no valid main-session key'
  printf 'engine=claude\nmodel=sonnet\nsession=00000000-0000-4000-8000-000000000001\nkey=%s\nturns=19\nconversation_cost=0\nended=1\n' "$key" > "$PARENT/state/.supervision-host-engine"
  # Explicit fields, not the prose address, are authoritative for transport.
  printf 'resolved [key=route-preview] [to=peer,main] [event=abcdef0123456789]: for peer and main: https://github.com/acme/example/pull/76 merged\n' > "$PARENT/state/mate.status"
  seq=$(env FM_HOME="$PARENT" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-branch-outcome.sh" append --task mate --verdict routine \
    --summary 'routine; no relay performed' --wake 'signal: mate.status') || fail 'routine outcome was not recorded'
  env FM_HOME="$PARENT" FM_STATE_OVERRIDE= bash "$ROOT/bin/fm-branch-outcome.sh" mark-read --through "$seq" \
    || fail 'routine outcome could not be consumed'
  for home in "$PARENT" "$peer"; do
    env FM_HOME="$home" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
      bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending --all-handled \
      | python3 -c 'import json,sys; assert not json.load(sys.stdin)["pending"]' \
      || fail 'fixture already relayed the report'
  done
  deliver || fail 'routine outcome suppressed mechanical delivery'
  deliver || fail 'routine-outcome retry failed'
  for home in "$PARENT" "$peer"; do
    result=$(env FM_HOME="$home" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
      bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending --all-handled) || fail 'routine-context receipt failed'
    printf '%s' "$result" | python3 -c '
import json,sys
pending=json.load(sys.stdin)["pending"]
assert len(pending)==1 and "for peer and main" in pending[0]["body"], pending
assert "abcdef0123456789" in pending[0]["request_id"], pending
' || fail 'routine resumed context lost or duplicated addressed delivery'
  done
  env FM_HOME="$PARENT" FM_STATE_OVERRIDE= bash "$ROOT/bin/fm-branch-outcome.sh" lookup --seqs "$seq" \
    | python3 -c 'import json,sys; assert json.load(sys.stdin)["verdict"]=="routine"' \
    || fail 'delivery depended on reclassifying the routine outcome'
  pass 'old resumed-conversation prompt and consumed routine outcome cannot suppress addressed delivery to peer and main'
}

test_duplicate_and_acknowledgement() {
  make_world
  report --to main --event-id 0123456789abcdef working corr=1111111111111111 'first payload' || fail 'report rejected'
  deliver || fail 'first delivery failed'
  report --to main --event-id 0123456789abcdef working corr=1111111111111111 'producer retry changed text' || fail 'retry rejected'
  deliver || fail 'retry delivery failed'
  local result id
  result=$(receipts) || fail 'receipts failed'
  printf '%s' "$result" | python3 -c '
import json,sys
r=json.load(sys.stdin)
assert len(r["pending"]) == 1, r
assert "first payload" in str(r["pending"]), r
' || fail 'event/recipient dedup did not retain the first report'
  id=$(printf '%s' "$result" | python3 -c 'import json,sys; print(json.load(sys.stdin)["pending"][0]["id"])') || fail 'missing note id'
  env FM_HOME="$PARENT" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-inbox.sh" drain --ack "$id" || fail 'ack failed'
  deliver || fail 'ack reconciliation failed'
  deliver || fail 'post-ack retry failed'
  result=$(receipts) || fail 'post-ack receipts failed'
  printf '%s' "$result" | python3 -c '
import json,sys
r=json.load(sys.stdin)
assert len(r["pending"]) == 0 and len(r["handled"]) == 1, r
' || fail 'acknowledged report was redelivered'
  [ -z "$(find "$PARENT/state/report-delivery/main.inbox" -maxdepth 1 -name '*.msg' -print)" ] || fail 'acknowledged report remains in retry outbox'
  [ "$(find "$PARENT/state/report-delivery/main.inbox/handled" -name '*.msg' | wc -l)" -eq 1 ] || fail 'outbox acknowledgement was not recorded'
  pass 'event and recipient deduplicate through producer retries and acknowledgement'
}

test_offline_remote_recipient() {
  make_world
  local remote="$WORLD/remote" result
  mkdir -p "$remote/state" "$remote/config" "$remote/data"
  printf 'other\n' > "$remote/.fm-secondmate-home"
  printf -- '- other - scratch (host: other; root: %s; home: %s; scope: test; projects: ; added 2026-12-14)\n' "$ROOT" "$remote" > "$PARENT/data/secondmates.md"
  # SSH is the only substituted boundary. The receiver runs the real command
  # and inbox in a second scratch home; no fleet endpoint can be selected.
  cat > "$WORLD/ssh" <<'PY'
#!/usr/bin/env python3
import base64, os, sys
if os.path.exists(os.environ['FM_TEST_OFFLINE']):
    sys.exit(255)
root = base64.b64decode(sys.argv[-3]).decode()
home = base64.b64decode(sys.argv[-2]).decode()
args = base64.b64decode(sys.argv[-1]).decode().split('\0')[:-1]
os.environ.update(FM_HOME=home, FM_ROOT_OVERRIDE=root, FM_STATE_OVERRIDE='', FM_DATA_OVERRIDE='', FM_CONFIG_OVERRIDE='')
os.execv(root + '/bin/' + args[0], args)
PY
  chmod +x "$WORLD/ssh"
  export FM_SSH_BIN="$WORLD/ssh" FM_TEST_OFFLINE="$WORLD/offline"
  : > "$FM_TEST_OFFLINE"
  report --to main,other --event-id fedcba9876543210 working corr=1111111111111111 'remote outcome' || fail 'remote report rejected'
  if deliver; then fail 'offline host was incorrectly considered delivered'; fi
  result=$(receipts) || fail 'local receipts failed'
  printf '%s' "$result" | grep -q 'remote outcome' || fail 'offline recipient prevented delivery to main'
  rm "$FM_TEST_OFFLINE"
  printf -- '- extra - scratch (host: other; root: %s; home: %s; scope: test; projects: ; added 2026-12-14)\n' "$ROOT" "$WORLD/extra" >> "$PARENT/data/secondmates.md"
  deliver || fail 'host return with colliding SSH alias did not deliver exact recipient' 
  result=$(env FM_HOME="$remote" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending --all-handled) || fail 'remote receipts failed'
  printf '%s' "$result" | grep -q 'report-fedcba9876543210-other' || fail 'remote delivery lost event or recipient identity'
  printf '%s' "$result" | grep -q 'remote outcome' || fail 'bounded transport lost the report body'
  printf '%s' "$result" | python3 -c 'import json,sys; r=json.load(sys.stdin); assert len(r["pending"]) == 1' || fail 'remote report duplicated'
  unset FM_SSH_BIN FM_TEST_OFFLINE
  pass 'offline host retains pending report and delivers on an existing retry after return'
}

test_unsolicited_report_and_retired_source() {
  make_world
  report --to main --event-id aaaa1111bbbb2222 working 'spontaneous outcome' || fail 'addressed unsolicited report refused'
  # The reporting process returned only after durable spooling.
  rm "$PARENT/state/mate.status"
  deliver || fail 'source retirement lost pending delivery'
  receipts | grep -q 'spontaneous outcome' || fail 'report not durable independently of source log'
  pass 'unsolicited addressed report survives source retirement before first retry'
}

test_local_parent_replies_name() {
  make_world parent-replies
  report --to main --event-id 0123456789abcdef working 'local reserved-looking name' || fail 'report rejected'
  rm "$PARENT/state/parent-replies.status"
  deliver || fail 'local source retirement lost delivery'
  receipts | grep -q 'local reserved-looking name' || fail 'basename was mistaken for a remote route'
  pass 'local parent-replies mate is spooled by route rather than basename'
}

test_unreadable_main_identity() {
  make_world
  ln -s "$WORLD/absent-identity" "$PARENT/.fm-secondmate-home"
  if printf 'outcome' | env FM_HOME="$PARENT" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-send.sh" --report main 0123456789abcdef; then
    fail 'unreadable seat identity accepted as main'
  fi
  pass 'unreadable main identity fails closed'
}

test_underscore_recipient() {
  make_world
  local peer="$WORLD/underscore-peer" result
  mkdir -p "$peer/state" "$peer/config" "$peer/data"
  printf '_peer\n' > "$peer/.fm-secondmate-home"
  printf -- '- _peer - scratch (home: %s; scope: test; projects: ; added 2026-12-14)\n' "$peer" > "$PARENT/data/secondmates.md"
  printf 'working [to=_peer] [event=1111111111111111]: handwritten underscore report\n' > "$PARENT/state/manual.status"
  deliver || fail 'handwritten underscore delivery failed'
  result=$(env FM_HOME="$peer" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending --all-handled) || fail 'underscore receipts failed'
  printf '%s' "$result" | grep -q 'handwritten underscore report' || fail 'valid underscore recipient was silently skipped'
  report --to _peer --event-id 2222222222222222 working 'producer underscore report' || fail 'valid underscore producer destination rejected'
  deliver || fail 'producer underscore delivery failed'
  result=$(env FM_HOME="$peer" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending --all-handled) || fail 'producer underscore receipts failed'
  printf '%s' "$result" | python3 -c '
import json,sys
pending=json.load(sys.stdin)["pending"]
assert len(pending)==2, pending
assert "report-1111111111111111-_peer" in str(pending), pending
assert "report-2222222222222222-_peer" in str(pending) and "producer underscore report" in str(pending), pending
' || fail 'underscore destination lost event identity or payload'
  pass 'valid underscore seat receives both handwritten and producer addressed reports'
}

test_recipient_identity_after_stdin() {
  make_world
  python3 - "$ROOT" "$WORLD" <<'PY'
import json, os, pathlib, shutil, subprocess, sys, time
root, world = map(pathlib.Path, sys.argv[1:])
# Adapt the retained paused-stdin probe using a portable I/O barrier. The shim
# only signals entry into stdin consumption, then execs the real cat unchanged.
shim = world/'stdin-barrier'
shim.mkdir()
(shim/'cat').write_text('#!/usr/bin/env bash\nif [ "$#" -eq 0 ]; then : > "$FM_REPORT_STDIN_READY"; fi\nexec "$FM_REPORT_REAL_CAT" "$@"\n')
(shim/'cat').chmod(0o755)
for seat in ('recipient', 'main'):
    for swap in (False, True):
        home = world/(seat+str(swap))
        for directory in ('state', 'data', 'config'):
            (home/directory).mkdir(parents=True)
        marker = home/'.fm-secondmate-home'
        if seat != 'main':
            marker.write_text(seat+'\n')
        ready = home/'reading-stdin'
        env = os.environ.copy()
        env.update(FM_HOME=str(home), FM_STATE_OVERRIDE='', FM_DATA_OVERRIDE='', FM_CONFIG_OVERRIDE='',
                   FM_ROOT_OVERRIDE=str(root), FM_REPORT_REAL_CAT=shutil.which('cat'),
                   FM_REPORT_STDIN_READY=str(ready), PATH=str(shim)+os.pathsep+env['PATH'])
        proc = subprocess.Popen(['bash', str(root/'bin/fm-send.sh'), '--report-receive', seat, '1234567890abcdef'],
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, text=True)
        try:
            deadline = time.monotonic()+3
            while not ready.exists() and proc.poll() is None and time.monotonic()<deadline:
                time.sleep(.01)
            assert ready.exists(), 'did not reach real stdin consumption'
            if swap:
                marker.write_text('replacement\n')
            out, err = proc.communicate('report for original recipient', timeout=7)
            view = subprocess.run(['bash', str(root/'bin/fm-inbox.sh'), 'receipts', '--all-pending', '--all-handled'],
                                  env=env, text=True, capture_output=True, check=True)
            pending = json.loads(view.stdout)['pending']
            if swap:
                assert proc.returncode != 0 and not pending, (seat, proc.returncode, out, err, pending)
            else:
                assert proc.returncode == 0 and out.strip() == 'queued' and len(pending) == 1, (seat, out, err)
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.communicate(timeout=7)
PY
  local rc=$?
  [ "$rc" -eq 0 ] || fail 'changed recipient accepted after stdin wait'
  pass 'recipient identity is revalidated after stdin wait; unchanged main and mate still receive'
}

test_incomplete_source_line() {
  make_world
  printf 'working [to=main] [event=0123456789abcdef]: incomplete' > "$PARENT/state/mate.status"
  deliver || fail 'incomplete-source pass failed'
  receipts | python3 -c 'import json,sys; assert not json.load(sys.stdin)["pending"]' || fail 'partial source line was delivered'
  printf ' now complete\n' >> "$PARENT/state/mate.status"
  deliver || fail 'completed-source pass failed'
  receipts | grep -q 'incomplete now complete' || fail 'completed report did not replace partial source'
  pass 'source scanning waits for a complete line before claiming event identity'
}

test_scanner_failure_is_not_success() {
  make_world
  local fakebin="$WORLD/scanner-shim" real_python
  real_python=$(command -v python3)
  mkdir -p "$fakebin"
  printf 'working [to=main] [event=0123456789abcdef]: source race\n' > "$PARENT/state/mate.status"
  cat > "$fakebin/python3" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = - ]; then
  case "${2:-}" in *.status) mv "$2" "$2.retired" ;; esac
fi
exec "$FM_REPORT_REAL_PYTHON" "$@"
SH
  chmod +x "$fakebin/python3"
  if PATH="$fakebin:$PATH" FM_REPORT_REAL_PYTHON="$real_python" deliver; then
    fail 'scanner failure was silently treated as success'
  fi
  mv "$PARENT/state/mate.status.retired" "$PARENT/state/mate.status"
  deliver || fail 'recovered scanner did not deliver'
  pass 'scanner failure propagates and next existing retry can recover'
}

test_local_attempt_is_bounded() {
  make_world
  report --to main --event-id 0123456789abcdef working 'locked recipient' || fail 'report rejected'
  env FM_HOME="$PARENT" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    python3 - "$ROOT" <<'PY'
import os, subprocess, sys, time
root = sys.argv[1]
env = os.environ.copy()
env['FM_REPORT_RETRY_SECS'] = '0'
script = '. "$1/bin/fm-wake-lib.sh"; fm_lock_try_create "$FM_WAKE_QUEUE_LOCK" || exit 1; printf "ready\\n"; IFS= read -r line; fm_lock_release "$FM_WAKE_QUEUE_LOCK"'
holder = subprocess.Popen(['bash', '-c', script, '_', root], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
try:
    assert holder.stdout.readline().strip() == 'ready', 'scratch lock not acquired'
    start = time.monotonic()
    result = subprocess.run(['bash', root+'/bin/fm-secondmate-report.sh', '--deliver'], env=env, timeout=7)
    assert result.returncode != 0 and time.monotonic()-start < 7, 'local attempt not bounded'
finally:
    holder.communicate('release\n', timeout=10)
    assert holder.returncode == 0
PY
  local rc=$?
  [ "$rc" -eq 0 ] || fail 'local attempt exceeded its bounded transport window'
  deliver || fail 'released recipient did not receive retained report'
  receipts | grep -q 'locked recipient' || fail 'bounded local timeout lost report'
  pass 'local lock contention is bounded and retry remains durable'
}

test_recipient_identity_after_wake_lock() {
  make_world
  python3 - "$ROOT" "$WORLD" <<'PY'
import json, os, pathlib, select, shutil, subprocess, sys, time
root, world = map(pathlib.Path, sys.argv[1:])
for swap in (False, True):
    home = world/('wake-lock-'+str(swap))
    for directory in ('state', 'data', 'config', 'shim'):
        (home/directory).mkdir(parents=True)
    marker = home/'.fm-secondmate-home'
    marker.write_text('recipient\n')
    ready = home/'lock-wait-entered'
    # Signal the external sleep boundary, then run real sleep unchanged. The
    # held live lock ensures this sender cannot leave the wait before release.
    (home/'shim/sleep').write_text('#!/usr/bin/env bash\n: > "$FM_REPORT_WAIT_READY"\nexec "$FM_REPORT_REAL_SLEEP" "$@"\n')
    (home/'shim/sleep').chmod(0o755)
    env = os.environ.copy()
    env.update(FM_HOME=str(home), FM_ROOT_OVERRIDE=str(root), FM_STATE_OVERRIDE='', FM_DATA_OVERRIDE='', FM_CONFIG_OVERRIDE='',
               FM_REPORT_WAIT_READY=str(ready), FM_REPORT_REAL_SLEEP=shutil.which('sleep'),
               PATH=str(home/'shim')+os.pathsep+env['PATH'])
    script = '. "$1/bin/fm-wake-lib.sh"; fm_lock_try_create "$FM_WAKE_QUEUE_LOCK" || exit 1; printf "ready\\n"; IFS= read -r line; fm_lock_release "$FM_WAKE_QUEUE_LOCK"'
    holder = subprocess.Popen(['bash', '-c', script, '_', str(root)], env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    sender = None
    try:
        assert select.select([holder.stdout], [], [], 3)[0], 'lock holder did not start'
        assert holder.stdout.readline().strip() == 'ready', 'scratch wake lock not acquired'
        sender = subprocess.Popen(['bash', str(root/'bin/fm-send.sh'), '--report-receive', 'recipient', '1234567890abcdef'],
                                  env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        sender.stdin.write('original recipient report\n')
        sender.stdin.close()
        sender.stdin = None
        deadline = time.monotonic()+3
        while not ready.exists() and sender.poll() is None and time.monotonic()<deadline:
            time.sleep(.01)
        assert ready.exists() and sender.poll() is None, 'sender did not enter the held wake-lock wait'
        if swap:
            marker.write_text('replacement\n')
        holder.communicate('release\n', timeout=4)
        assert holder.returncode == 0, 'lock holder did not release cleanly'
        out, err = sender.communicate(timeout=7)
        view = subprocess.run(['bash', str(root/'bin/fm-inbox.sh'), 'receipts', '--all-pending', '--all-handled'],
                              env=env, text=True, capture_output=True, check=True)
        pending = json.loads(view.stdout)['pending']
        assert len(pending) == 1, pending
        print(json.dumps(dict(marker_swapped=swap, delivery_exit=sender.returncode, result=out.strip(), announced=pending[0]['announced'])), flush=True)
        if swap:
            assert sender.returncode != 0 and out.strip() != 'queued' and pending[0]['announced'] is False, (out, err, pending)
        else:
            assert sender.returncode == 0 and out.strip() == 'queued' and pending[0]['announced'] is True, (out, err, pending)
    finally:
        if holder.poll() is None:
            holder.communicate('release\n', timeout=4)
        if sender is not None and sender.poll() is None:
            sender.terminate()
            sender.communicate(timeout=7)
PY
  local rc=$?
  [ "$rc" -eq 0 ] || fail 'changed recipient accepted after wake-lock wait'
  pass 'wake-lock wait revalidates recipient; unchanged seat still queues and announces'
}

test_watcher_drives_delivery() {
  make_world
  local fakebin="$WORLD/model-tripwire" tool rc=0
  mkdir -p "$fakebin"
  for tool in claude codex gemini grok agy opencode pi; do
    cat > "$fakebin/$tool" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$0" >> "$FM_REPORT_MODEL_ATTEMPTS"
exit 125
SH
    chmod +x "$fakebin/$tool"
  done
  report --to main --event-id 0123456789abcdef working 'watcher-driven outcome' || fail 'report rejected'
  env PATH="$fakebin:$PATH" FM_REPORT_MODEL_ATTEMPTS="$WORLD/model-attempts" \
    FM_HOME="$PARENT" FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 \
    bash "$ROOT/bin/fm-watch-checkpoint.sh" --seconds 10 > "$WORLD/watcher.log" 2>&1 || rc=$?
  case "$rc" in 0|124) ;; *) fail "watcher checkpoint failed: $rc" ;; esac
  receipts | grep -q 'watcher-driven outcome' || fail 'existing watcher did not deliver the queued report'
  [ ! -e "$WORLD/model-attempts" ] || fail 'mechanical delivery invoked a model executable'
  pass 'existing watcher delivers addressed report with model executables forbidden'
}

fm_test_run test_report_reaches_sleeping_main test_routine_resumed_conversation_does_not_own_delivery test_duplicate_and_acknowledgement test_offline_remote_recipient test_unsolicited_report_and_retired_source test_local_parent_replies_name test_unreadable_main_identity test_underscore_recipient test_recipient_identity_after_stdin test_incomplete_source_line test_scanner_failure_is_not_success test_local_attempt_is_bounded test_recipient_identity_after_wake_lock test_watcher_drives_delivery
