#!/usr/bin/env bash
# Pane-free Claude Stop-hook ownership and durable escalation delivery.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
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
  cat > "$home/bin/fm-afk-start.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" >> "$FM_HOME/state/daemon-started"
trap 'touch "$FM_HOME/state/daemon-stopped"; exit 0' TERM INT
while :; do sleep 0.05; done
SH
  chmod +x "$home/bin/fm-afk-start.sh"
}

run_hook() {
  local home=$1 mode=$2
  FM_HOME="$home" FM_LOCK_HOLDER=claude ORCA_STRUCTURED_SESSION=1 ORCA_AGENT_SESSION_ID=fixture \
    bash -c '
      printf "%s\n" "$$" > "$FM_HOME/state/helm-pid"
      if [ "$1" = foreign ]; then printf "holder:other\n" > "$FM_HOME/state/.lock"; fi
      if [ "$1" = unrelated ]; then printf "1\n" > "$FM_HOME/state/helm-pid"; fi
      printf "{}" | "$FM_HOME/bin/fm-claude-stop-autoarm.sh"
    ' _ "$mode"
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

test_delivery
test_foreign foreign
test_foreign unrelated
