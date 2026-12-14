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
  printf 'mate\n' > "$MATE/.fm-secondmate-home"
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
  pass 'event and recipient deduplicate through producer retries and acknowledgement'
}

test_offline_remote_recipient() {
  make_world
  local remote="$WORLD/remote" result
  mkdir -p "$remote/state" "$remote/config" "$remote/data"
  printf 'other\n' > "$remote/.fm-secondmate-home"
  printf -- '- other - scratch (host: scratch-host; root: %s; home: %s; scope: test; projects: ; added 2026-12-14)\n' "$ROOT" "$remote" > "$PARENT/data/secondmates.md"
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
  deliver || fail 'host return did not deliver'
  result=$(env FM_HOME="$remote" FM_STATE_OVERRIDE= FM_DATA_OVERRIDE= FM_CONFIG_OVERRIDE= \
    bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending --all-handled) || fail 'remote receipts failed'
  printf '%s' "$result" | grep -q 'report-fedcba9876543210-other' || fail 'remote delivery lost event or recipient identity'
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

fm_test_run test_report_reaches_sleeping_main test_duplicate_and_acknowledgement test_offline_remote_recipient test_unsolicited_report_and_retired_source
