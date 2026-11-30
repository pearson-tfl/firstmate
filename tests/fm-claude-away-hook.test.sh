#!/usr/bin/env bash
# Pane-free Claude Stop-hook ownership and durable escalation delivery.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# Reuse the bounded hand-back wait and its timeout diagnostic dump.
# shellcheck source=tests/supervision-host-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/supervision-host-helpers.sh"
wait_for_hook() {
  local home=$1 file
  wait_until_deadline 60 hook_exited "$home" && return 0
  for file in "$home/output" "$home/first-output" "$home/state/.claude-away-daemon.log"; do
    printf '\n--- %s ---\n' "$file" >&2
    if [ -f "$file" ]; then cat "$file" >&2; else printf '(missing)\n' >&2; fi
  done
  return 1
}
export -f wait_until_deadline dump_host_handback_diagnostics hook_exited wait_for_hook
TMP_ROOT=$(fm_test_tmproot fm-claude-away-hook)

fixture() {
  local home=$1
  mkdir -p "$home/state" "$home/config" "$home/bin"
  cp "$ROOT"/bin/*.sh "$home/bin/"
  printf 'claude\n' > "$home/config/helm"
  printf 'holder:claude\n' > "$home/state/.lock"
  printf 'away\n0\n' > "$home/state/.afk"
  # A controlled foreground daemon at the actual executable boundary: its
  # parent must own, terminate and reap it before the hook delivers feedback.
  cat > "$home/bin/fm-supervise-daemon.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" >> "$FM_HOME/state/daemon-started"
printf '%s\n' "$$" > "$FM_HOME/state/.supervise-daemon.pid"
printf '%s\n' "${FM_AFK_STATE_PREPARED:-}:${FM_DAEMON_PRIMARY_HARNESS:-}:${FM_SUPERVISOR_BACKEND:-}:${FM_SUPERVISOR_TARGET:-}" > "$FM_HOME/state/daemon-env"
trap 'if [ ! -e "$FM_HOME/keep-pid-on-exit" ]; then rm -f "$FM_HOME/state/.supervise-daemon.pid"; fi; touch "$FM_HOME/state/daemon-stopped"; exit 0' TERM INT
while :; do sleep 0.05; done
SH
  chmod +x "$home/bin/fm-supervise-daemon.sh"
}

run_hook() {
  local home=$1 mode=$2 rc=0
  FM_HOME="$home" FM_LOCK_HOLDER=claude ORCA_STRUCTURED_SESSION=1 ORCA_AGENT_SESSION_ID=fixture \
    bash -c '
      printf "%s\n" "$$" > "$FM_HOME/state/helm-pid"
      if [ "$1" = foreign ]; then printf "holder:other\n" > "$FM_HOME/state/.lock"; fi
      if [ "$1" = unrelated ]; then printf "1\n" > "$FM_HOME/state/helm-pid"; fi
      printf "{}" | "$FM_HOME/bin/fm-claude-stop-autoarm.sh"
    ' _ "$mode" || rc=$?
  printf '%s\n' "$rc" > "$home/hook.rc"
  return "$rc"
}

test_delivery() {
  local home="$TMP_ROOT/delivery" out rc=0
  fixture "$home"
  mkdir -p "$home/state/extensions/claude-primary-watch/deliveries"
  FM_HOME="$home" bash "$ROOT/bin/fm-operational-input.sh" encode away-supervisor \
    <<< 'check: captain inbox pending proof-note; retain away posture' \
    > "$home/state/extensions/claude-primary-watch/deliveries/001.msg"
  out=$(run_hook "$home" owner 2>&1) || rc=$?
  [ "$rc" = 2 ] || fail "pane-free hook did not request a new turn: rc=$rc $out"
  assert_contains "$out" 'operational-inbox/' 'Claude must receive a durable record doorbell'
  assert_contains "$out" 'not the captain returning' 'feedback must preserve away posture'
  [ -e "$home/state/.afk" ] || fail 'delivery cleared the away record'
  [ -e "$home/state/extensions/claude-primary-watch/deliveries/handled/001.msg" ] || fail 'delivery was not acknowledged'
  # A queued delivery can be consumed without starting another daemon.
  [ ! -e "$home/state/daemon-started" ] || [ -e "$home/state/daemon-stopped" ] || fail 'hook orphaned its child'
  pass 'pane-free Claude delivers record-backed feedback without returning from away mode'
}

test_foreign() {
  local mode=$1 home="$TMP_ROOT/$1" rc=0
  fixture "$home"
  run_hook "$home" "$mode" > "$home/output" 2>&1 || rc=$?
  [ "$rc" = 0 ] || fail "$mode hook unexpectedly rewoke: $rc"
  [ ! -e "$home/state/daemon-started" ] || fail "$mode hook started supervision"
  [ ! -s "$home/output" ] || fail "$mode hook printed feedback"
  pass "$mode hook cannot start pane-free supervision"
}

wait_for_file() {
  local file=$1 attempt=0
  while [ "$attempt" -lt 200 ]; do
    [ ! -s "$file" ] || return 0
    sleep 0.05
    attempt=$((attempt + 1))
  done
  return 1
}

test_daemon_lifecycle() {
  local mode=${1:-away} home="$TMP_ROOT/lifecycle-${1:-away}" runner child rc=0
  fixture "$home"
  rm "$home/state/.afk"
  FM_HOME="$home" FM_AFK_MODE="$mode" bash "$home/bin/fm-afk-contract.sh" enter --words 'startup proof' > "$home/entry"
  printf 'pending escalation survives hook restart\n' > "$home/state/.subsuper-escalations"
  run_hook "$home" owner > "$home/output" 2>&1 &
  runner=$!
  if ! wait_for_file "$home/state/daemon-started"; then
    kill "$runner" 2>/dev/null || true
    wait "$runner" 2>/dev/null || true
    fail 'away hook did not start its owned daemon'
  fi
  child=$(head -n 1 "$home/state/daemon-started")
  mkdir -p "$home/state/extensions/claude-primary-watch/deliveries"
  FM_HOME="$home" bash "$ROOT/bin/fm-operational-input.sh" encode away-supervisor \
    <<< 'check: captain inbox pending lifecycle-proof' \
    > "$home/state/extensions/claude-primary-watch/deliveries/001.msg"
  wait_for_hook "$home" || fail 'hook hand-back timed out'
  wait "$runner" || rc=$?
  [ "$rc" = 2 ] || fail "owned daemon delivery returned $rc"
  [ -e "$home/state/daemon-stopped" ] || fail 'feedback left its daemon running'
  ! kill -0 "$child" 2>/dev/null || fail 'daemon was not reaped'
  [ ! -e "$home/state/.claude-away-hook-loaded" ] || fail 'hook left its ownership marker'
  assert_contains "$(cat "$home/state/daemon-env")" '1:claude:claude:' 'daemon must preserve prepared state and use Claude identity'
  [ "$(head -n 1 "$home/state/.afk")" = "$mode" ] || fail 'startup lost the posture mode'
  assert_contains "$(cat "$home/state/.subsuper-escalations")" 'pending escalation survives hook restart' 'hook restart discarded its pending buffer'
  pass "Claude async hook owns and reaps the daemon after $mode-record startup without losing its buffer"
}

test_return_cleanup() {
  local home="$TMP_ROOT/return" runner child rc=0
  fixture "$home"
  run_hook "$home" owner > "$home/output" 2>&1 &
  runner=$!
  wait_for_file "$home/state/daemon-started" || fail 'return fixture did not start'
  child=$(head -n 1 "$home/state/daemon-started")
  # fm-afk-return writes its catch-up record before daemon shutdown and keeps
  # the flag until the shutdown flush ends. Exercise that deliberate race.
  touch "$home/state/.afk-return-catchup"
  kill "$child"
  wait_for_hook "$home" || fail 'return hand-back timed out'
  wait "$runner" || rc=$?
  [ "$rc" = 0 ] || fail "return hook emitted a spurious continuation: $rc"
  [ -e "$home/state/.afk" ] || fail 'hook, rather than return owner, removed the posture flag'
  [ -e "$home/state/daemon-stopped" ] || fail 'return did not terminate the owned daemon'
  ! kill -0 "$child" 2>/dev/null || fail 'return orphaned its daemon'
  [ ! -e "$home/state/.supervise-daemon.pid" ] || fail 'return left its reaped daemon pid record'
  pass 'return stops and reaps the hook-owned daemon without feedback'
}

test_single_flight() {
  local home="$TMP_ROOT/single-flight" rc=0
  fixture "$home"
  FM_HOME="$home" FM_LOCK_HOLDER=claude ORCA_STRUCTURED_SESSION=1 ORCA_AGENT_SESSION_ID=fixture \
    bash -c '
      printf "%s\\n" "$$" > "$FM_HOME/state/helm-pid"
      ( "$FM_HOME/bin/fm-claude-stop-autoarm.sh" <<< "{}" > "$FM_HOME/first-output" 2>&1; printf "%s\\n" "$?" > "$FM_HOME/hook.rc" ) &
      first=$!
      attempt=0
      while [ ! -s "$FM_HOME/state/daemon-started" ] && [ "$attempt" -lt 200 ]; do
        sleep 0.05; attempt=$((attempt + 1))
      done
      "$FM_HOME/bin/fm-claude-stop-autoarm.sh" <<< "{}" > "$FM_HOME/second-output" 2>&1
      second_rc=$?
      rm "$FM_HOME/state/.afk"
      wait_for_hook "$FM_HOME" || exit 1
      wait "$first"; first_rc=$(head -n 1 "$FM_HOME/hook.rc")
      [ "$second_rc" = 0 ] && [ "$first_rc" = 0 ]
    ' || rc=$?
  [ "$rc" = 0 ] || fail "overlapping hook returned $rc"
  [ "$(wc -l < "$home/state/daemon-started" | tr -d ' ')" = 1 ] || fail 'overlapping hooks started multiple daemons'
  [ ! -s "$home/second-output" ] || fail 'duplicate hook emitted feedback'
  pass 'overlapping Stop hooks start exactly one owned daemon'
}

test_return_serializes_publication() {
  local home="$TMP_ROOT/publication-race" runner stopper
  fixture "$home"
  FM_HOME="$home" bash "$home/bin/fm-afk-contract.sh" enter --words 'publication race' > "$home/entry"
  mkdir -p "$home/fakebin"
  cat > "$home/fakebin/mv" <<'SH'
#!/usr/bin/env bash
for last; do :; done
if [ "$last" = "$FM_HOME/state/.afk" ]; then
  touch "$FM_HOME/publication-paused"
  count=0
  while [ ! -e "$FM_HOME/release-publication" ] && [ "$count" -lt 600 ]; do
    sleep 0.1; count=$((count + 1))
  done
  [ -e "$FM_HOME/release-publication" ] || exit 99
fi
exec /bin/mv "$@"
SH
  chmod +x "$home/fakebin/mv"
  PATH="$home/fakebin:$PATH" run_hook "$home" owner > "$home/output" 2>&1 &
  runner=$!
  wait_until_deadline 60 test -e "$home/publication-paused" || fail 'publication never paused'
  touch "$home/state/.afk-return-catchup"
  (
    FM_HOME="$home" bash "$home/bin/fm-afk-launch.sh" stop > "$home/stop.out" 2>&1
    printf '%s\n' "$?" > "$home/stop.rc"
  ) &
  stopper=$!
  # Give an unlocked return a chance to complete before allowing publication.
  sleep 0.5
  touch "$home/release-publication"
  wait_for_hook "$home" || fail 'publication hand-back timed out'
  wait_until_deadline 60 test -s "$home/stop.rc" || fail 'serialized return timed out'
  wait "$runner" || fail 'hook rejected an intentional return'
  wait "$stopper" || fail 'return runner failed'
  [ "$(cat "$home/stop.rc")" = 0 ] || fail 'return failed'
  [ ! -e "$home/state/.afk" ] || fail 'late hook publication resurrected away mode'
  [ ! -e "$home/state/.afk-contract" ] || fail 'return did not archive the contract'
  pass 'return and hook flag publication share one lifecycle lock'
}

successor_cleanup_ready() {
  [ -e "$1/pid-read-paused" ] || [ -e "$1/cleanup-ready" ]
}

test_preserve_successor_record() {
  local home="$TMP_ROOT/successor" runner successor record rc=0
  fixture "$home"
  touch "$home/keep-pid-on-exit"
  mkdir -p "$home/fakebin"
  cat > "$home/fakebin/head" <<'SH'
#!/usr/bin/env bash
/usr/bin/head "$@"
rc=$?
for last; do :; done
if [ "$last" = "$FM_HOME/state/.supervise-daemon.pid" ]; then
  touch "$FM_HOME/pid-read-paused"
  count=0
  while [ ! -e "$FM_HOME/release-cleanup" ] && [ "$count" -lt 600 ]; do
    sleep 0.1; count=$((count + 1))
  done
fi
exit "$rc"
SH
  cat > "$home/fakebin/rm" <<'SH'
#!/usr/bin/env bash
for last; do :; done
if [ "$last" = "$FM_HOME/state/.claude-away-hook-loaded" ]; then
  touch "$FM_HOME/cleanup-ready"
  count=0
  while [ ! -e "$FM_HOME/release-cleanup" ] && [ "$count" -lt 600 ]; do
    sleep 0.1; count=$((count + 1))
  done
fi
exec /bin/rm "$@"
SH
  chmod +x "$home/fakebin/head" "$home/fakebin/rm"
  PATH="$home/fakebin:$PATH" run_hook "$home" owner > "$home/output" 2>&1 &
  runner=$!
  wait_for_file "$home/state/daemon-started" || fail 'successor fixture did not start'
  mkdir -p "$home/state/extensions/claude-primary-watch/deliveries"
  FM_HOME="$home" bash "$ROOT/bin/fm-operational-input.sh" encode away-supervisor \
    <<< 'check: scratch successor preservation' \
    > "$home/state/extensions/claude-primary-watch/deliveries/001.msg"
  wait_until_deadline 60 successor_cleanup_ready "$home" || fail 'cleanup did not reach replacement boundary'
  FM_HOME="$home" bash -c '
    . "$FM_HOME/bin/fm-wake-lib.sh"
    lock="$FM_HOME/state/.supervise-daemon.lock"
    fm_lock_try_acquire "$lock" || exit 1
    printf "%s\\n" "$$" > "$FM_HOME/state/.supervise-daemon.pid"
    trap '\''fm_lock_release "$lock"; exit 0'\'' TERM INT
    touch "$FM_HOME/successor-ready"
    while :; do sleep 0.05; done
  ' > "$home/successor.out" 2>&1 &
  successor=$!
  wait_until_deadline 60 test -e "$home/successor-ready" || fail 'successor could not acquire daemon ownership'
  touch "$home/release-cleanup"
  wait_for_hook "$home" || fail 'successor hand-back timed out'
  wait "$runner" || rc=$?
  record=$(cat "$home/state/.supervise-daemon.pid" 2>/dev/null) || record=missing
  kill "$successor"
  wait "$successor" || true
  [ "$rc" = 2 ] || fail "successor hand-back returned $rc"
  [ "$record" = "$successor" ] || fail 'hook cleanup deleted the successor daemon record'
  pass 'hook cleanup preserves a replacement record published by the next daemon owner'
}

test_external_code_root_startup() {
  local home="$TMP_ROOT/startup" out rc=0
  fixture "$home"
  printf '#!/usr/bin/env bash\nprintf "SCRATCH_STARTUP_DIGEST\\n"\n' > "$home/bin/fm-session-start.sh"
  chmod +x "$home/bin/fm-session-start.sh"
  out=$(FM_HOME="$home" FM_LOCK_HOLDER=claude ORCA_STRUCTURED_SESSION=1 ORCA_AGENT_SESSION_ID=fixture \
    bash -c 'printf "%s\\n" "$$" > "$FM_HOME/state/helm-pid"; "$FM_HOME/bin/fm-sessionstart-run.sh" --source startup' 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "pinned startup hook returned $rc"
  assert_contains "$out" SCRATCH_STARTUP_DIGEST 'pinned Claude startup lost its digest through a separate code root'
  pass 'pinned Claude startup runs the digest through a separate code root'
}

test_delivery
test_foreign foreign
test_foreign unrelated
test_daemon_lifecycle away
test_daemon_lifecycle quiet
test_return_cleanup
test_external_code_root_startup
test_single_flight
test_return_serializes_publication
test_preserve_successor_record
