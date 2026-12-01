#!/usr/bin/env bash
# Behavior tests for Hetzner, Dell, then Mac placement, through fm-spawn.sh.
# A stand-in AHR checkout under the throwaway HOME provides placement.py and the
# lane-tools list; a fake ssh answers each host's capacity probe and lane-tools --check.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
TMP_ROOT=$(fm_test_tmproot fm-spawn-dell-first)
export FM_BACKEND=tmux
# Resolve before faking uname: version-manager shims may themselves inspect it.
PYTHON=$(python3 -c 'import os, sys; print(os.path.realpath(sys.executable))')
ROOM='{"mem_available_kb":134217728,"cpu_idle_percent":90,"cores":32,"disc_free_mb":1000000,"repo_error":"not cloned on Dell"}'
LOW='{"mem_available_kb":524288,"cpu_idle_percent":90,"cores":32,"disc_free_mb":1000000}'

make_case() {
  ID=$1
  CASE_DIR="$TMP_ROOT/$1"
  HOME_DIR="$CASE_DIR/home"
  PROJ_DIR="$CASE_DIR/project"
  WT_DIR="$CASE_DIR/wt"
  LAUNCH_LOG="$CASE_DIR/launch.log"
  PROBE_LOG="$CASE_DIR/probe.log"
  READING="$CASE_DIR/dell.json"
  TOOLS_LINE="$CASE_DIR/tools.line"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE_DIR/fake")
  ln -s "$PYTHON" "$FAKEBIN/python3"
  fm_test_spawn_home "$HOME_DIR" codex
  fm_git_worktree "$PROJ_DIR" "$WT_DIR" "wt-$1"
  fm_test_spawn_brief "$HOME_DIR" "$1"
  printf '%s\n' '- dellmate - Dell partner. (host: dell; root: /r; home: /h; scope: all; projects: p; added 2026-11-27)' \
    > "$HOME_DIR/data/secondmates.md"
  cat > "$FAKEBIN/uname" <<'SH'
#!/bin/sh
printf '%s\n' "${FM_TEST_KERNEL:-Darwin}"
SH
  cat > "$FAKEBIN/ssh" <<'SH'
#!/bin/sh
cat >/dev/null
[ "${FM_TEST_SSH_FAILURE:-0}" = 0 ] || exit 255
host=dell reading=$FM_TEST_DELL_READING tools=$FM_TEST_TOOLS_LINE
for a in "$@"; do
  case "$a" in
  hetzner-ax102|buildbox) host=$a reading=$FM_TEST_HETZ_READING tools=$FM_TEST_HETZ_TOOLS ;;
  esac
done
for a in "$@"; do
  case "$a" in
  *lane-tools.py*) printf 'tools\n' >> "$FM_TEST_PROBE_LOG"; cat "$tools"; exit 0 ;;
  esac
done
[ "$host" != hetzner-ax102 ] || [ "${FM_TEST_HETZ_FAILURE:-0}" = 0 ] || exit 255
printf 'probed\n' >> "$FM_TEST_PROBE_LOG"
printf '%s\n' "$host" >> "$FM_TEST_PROBE_LOG.hosts"
cat "$reading"
SH
  chmod +x "$FAKEBIN/uname" "$FAKEBIN/ssh"
  printf '%s\n' "$ROOM" > "$READING"
  printf '%s\n' 'dell-v100 arch: missing none; gaps plaud (reasons in /x/tools.json)' > "$TOOLS_LINE"
  AHR_DIR="$HOME_DIR/user-home/Code/Agent-Harness-Reconfig"
  mkdir -p "$AHR_DIR/ops/claude-lane" "$AHR_DIR/ops/lane-tools"
  printf '%s\n' '{"tools":[{"name":"plaud"},{"name":"jq"}]}' > "$AHR_DIR/ops/lane-tools/tools.json"
  cat > "$AHR_DIR/ops/claude-lane/placement.py" <<'PY'
# Contract stand-in for the external AHR module; no production thresholds copied.
import json
import subprocess

DELL = "dell"
DELL_CHECKOUT = "/dell/ahr"
WORKER_HOSTS = (DELL,)


def settings():
    return {}


def read_dell(args, cfg):
    assert args.account is None and args.codex is True and args.glm is None
    proc = subprocess.run(['ssh', 'dell', 'probe'], input='probe', text=True,
                          capture_output=True)
    if proc.returncode:
        return None, 'the Dell did not answer'
    return json.loads(proc.stdout), None


def usable_cpu(dell):
    return isinstance(dell.get('cpu_idle_percent'), (int, float))


def dell_fault(dell, why, cfg, anthropic=True):
    assert anthropic is False
    assert 'repo_error' not in dell and 'account_error' not in dell
    if dell['mem_available_kb'] == 524288:
        return 'memory', 'low memory'
    return None, 'room available'


def dell_readings(dell, why, cfg, name='the Dell'):
    return '%s: %d kB available' % (name, dell['mem_available_kb'])
PY
}

spawn() {
  FM_TEST_PROBE_LOG="$PROBE_LOG" FM_TEST_DELL_READING="$READING" \
    FM_TEST_TOOLS_LINE="$TOOLS_LINE" FM_FAKE_LAUNCH_LOG="$LAUNCH_LOG" \
    FM_TEST_HETZ_READING="$CASE_DIR/hetz.json" FM_TEST_HETZ_TOOLS="$CASE_DIR/hetz-tools.line" \
    fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN" "$@"
}

ship() {
  spawn "$ID" "$PROJ_DIR" --mode no-mistakes --yolo off "$@"
}

refused() {
  [ "$STATUS" -ne 0 ] || fail "spawn should refuse: $OUT"
  assert_contains "$OUT" "$1" "refusal explains why"
  [ ! -s "$LAUNCH_LOG" ] || fail "refused worker received a launch"
  [ ! -e "$HOME_DIR/state/$ID.meta" ] || fail "refused worker has a task record"
}

# One placement line per spawn decision: <UTC time> <task> <outcome>.
logged() {
  grep -qE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z $ID $1" "$HOME_DIR/state/mac-placement.log" ||
    fail "mac-placement.log lacks '$ID $1': $(cat "$HOME_DIR/state/mac-placement.log" 2>&1)"
}

launched_with() {
  expect_code 0 "$STATUS" "spawn should launch: $OUT"
  [ -s "$LAUNCH_LOG" ] || fail "admitted worker received no launch"
  grep -qxF "mac_reason=$1" "$HOME_DIR/state/$ID.meta" ||
    fail "meta lacks mac_reason=$1: $(cat "$HOME_DIR/state/$ID.meta")"
}

# An older AHR list puts Dell first; Firstmate owns its routing preference.
two_hosts() {
  printf '%s\n' "$ROOM" > "$CASE_DIR/hetz.json"
  printf '%s\n' 'hetzner-ax102 arch: missing none; gaps none' > "$CASE_DIR/hetz-tools.line"
  printf '%s\n' '- hetzmate - Hetzner partner. (host: hetzner-ax102; root: /r; home: /h; scope: all; projects: p; added 2026-11-30)' \
    >> "$HOME_DIR/data/secondmates.md"
  cat >> "$HOME_DIR/user-home/Code/Agent-Harness-Reconfig/ops/claude-lane/placement.py" <<'PY2'

WORKER_HOSTS = ("dell", "hetzner-ax102")


def read_host(host, args, cfg):
    proc = subprocess.run(['ssh', host, 'probe'], input='probe', text=True,
                          capture_output=True)
    if proc.returncode:
        return None, 'the host did not answer'
    return json.loads(proc.stdout), None


def host_settings(host, cfg):
    return cfg
PY2
}

hosts_probed() {
  [ "$(tr '\n' ' ' < "$PROBE_LOG.hosts" 2>/dev/null)" = "$1" ] ||
    fail "hosts probed: '$(tr '\n' ' ' < "$PROBE_LOG.hosts" 2>/dev/null)', wanted '$1'"
}

make_case fallback-order
two_hosts
# Simulate an older AHR module exposing the host probes but no host list.
printf '\ndel WORKER_HOSTS\n' >> "$AHR_DIR/ops/claude-lane/placement.py"
OUT=$(ship)
STATUS=$?
refused 'hetzner-ax102 has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh hetzmate fallback-order' 'fallback names the Hetzner partner'
hosts_probed 'hetzner-ax102 '
pass 'without WORKER_HOSTS the fallback still prefers Hetzner over the Dell'

make_case unsafe-host
printf '%s\n' '- badmate - Partner. (host: -V; root: /r; home: /h; scope: all; projects: p; added 2026-11-30)' \
  > "$HOME_DIR/data/secondmates.md"
OUT=$(ship)
STATUS=$?
refused 'unsafe SSH host alias'
[ ! -e "$PROBE_LOG" ] || fail 'unsafe host must refuse before SSH'
pass 'registry host aliases cannot be SSH options'

make_case hetz-dell-room
two_hosts
OUT=$(ship)
STATUS=$?
refused 'hetzner-ax102 has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh hetzmate hetz-dell-room' 'Hetzner is chosen before Dell'
hosts_probed 'hetzner-ax102 '
pass 'Hetzner with room takes the worker even when AHR lists Dell first'

make_case host-preference
two_hosts
printf '# Remote aliases, highest priority first\n\ndell\nhetzner-ax102\n' > "$HOME_DIR/config/worker-host-preference"
OUT=$(ship)
STATUS=$?
refused 'the Dell has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh dellmate host-preference' 'configured order overrides default'
hosts_probed 'dell '
pass 'a home can declare its remote host preference'

make_case registry-host
two_hosts
printf '%s\n' '- buildmate - Build partner. (host: buildbox; root: /r; home: /h; scope: all; projects: p; added 2026-11-30)' \
  > "$HOME_DIR/data/secondmates.md"
OUT=$(ship)
STATUS=$?
refused 'buildbox has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh buildmate registry-host' 'registry host absent from AHR list is usable'
hosts_probed 'buildbox '
pass 'placement discovers remote hosts from the registry, not the AHR host list'

make_case malformed-preference
two_hosts
printf 'dell hetzner-ax102\n' > "$HOME_DIR/config/worker-host-preference"
OUT=$(ship)
STATUS=$?
refused 'expected one unique SSH host alias per line'
[ ! -e "$PROBE_LOG" ] || fail 'invalid preference must refuse before probing'
pass 'malformed preference refuses rather than silently changing order'

make_case duplicate-preference
two_hosts
printf 'dell\ndell\n' > "$HOME_DIR/config/worker-host-preference"
OUT=$(ship)
STATUS=$?
refused 'expected one unique SSH host alias per line'
pass 'duplicate preference refuses'

make_case empty-preference
two_hosts
printf '# no hosts\n' > "$HOME_DIR/config/worker-host-preference"
OUT=$(ship)
STATUS=$?
refused 'expected at least one SSH host alias'
pass 'empty preference refuses'

make_case dangling-preference
two_hosts
ln -s "$CASE_DIR/missing-preference" "$HOME_DIR/config/worker-host-preference"
OUT=$(ship)
STATUS=$?
refused 'cannot read'
[ ! -e "$PROBE_LOG" ] || fail 'unreadable preference must refuse before probing'
pass 'a dangling preference link is unreadable configuration, not an absent declaration'

make_case hetz-full
two_hosts
printf '%s\n' "$LOW" > "$CASE_DIR/hetz.json"
OUT=$(ship)
STATUS=$?
refused 'the Dell has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh dellmate hetz-full' 'refusal names the Dell partner route'
case "$OUT" in *'hetzmate hetz-full'*) fail "refusal named the full Hetzner partner: $OUT" ;; esac
hosts_probed 'hetzner-ax102 dell '
pass 'a full Hetzner falls back to the Dell partner'

make_case hetz-both-full
two_hosts
printf '%s\n' "$LOW" > "$READING"
printf '%s\n' "$LOW" > "$CASE_DIR/hetz.json"
OUT=$(ship)
STATUS=$?
launched_with 'hetzner-ax102 has no room: memory: low memory; Dell has no room: memory: low memory'
hosts_probed 'hetzner-ax102 dell '
pass 'the Mac starts only when every listed host has no room, naming each'

make_case hetz-unreadable
two_hosts
OUT=$(FM_TEST_HETZ_FAILURE=1 ship)
STATUS=$?
refused 'the Dell has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh dellmate hetz-unreadable' 'unreachable Hetzner falls back to Dell'
assert_contains "$OUT" 'warning' 'an unreadable host warns'
pass 'an unreachable Hetzner warns and the Dell takes the worker'

make_case hetz-tool
two_hosts
printf '%s\n' 'dell arch: missing none; gaps none' > "$TOOLS_LINE"
printf '%s\n' 'hetzner-ax102 arch: missing plaud; gaps none' > "$CASE_DIR/hetz-tools.line"
OUT=$(ship --needs-tool plaud)
STATUS=$?
refused 'the Dell has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh dellmate hetz-tool' 'tool gap falls back to Dell'
pass 'a tool Hetzner lacks sends the worker to Dell when it has it'

make_case hetz-partnerless-dell
two_hosts
grep -v dellmate "$HOME_DIR/data/secondmates.md" > "$CASE_DIR/reg" && mv "$CASE_DIR/reg" "$HOME_DIR/data/secondmates.md"
OUT=$(ship)
STATUS=$?
refused 'hetzner-ax102 has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh hetzmate' 'a host with room and a partner is named'
hosts_probed 'hetzner-ax102 '
pass 'only registered partners are candidates'

make_case room-ship
OUT=$(ship)
STATUS=$?
refused 'the Dell has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh dellmate room-ship' 'refusal names the Dell partner route'
assert_contains "$OUT" '--mac-reason' 'refusal names the way through'
[ -s "$PROBE_LOG" ] || fail 'Mac spawn must read the sole listed host'
logged 'refused: the Dell has room'
pass 'Mac ship with Dell room and no reason is refused toward the Dell partner, and the refusal is logged'

for kind in ship scout; do
  make_case "no-partners-$kind"
  rm "$HOME_DIR/data/secondmates.md"
  if [ "$kind" = scout ]; then
    OUT=$(spawn "$ID" "$PROJ_DIR" --scout)
  else
    OUT=$(ship)
  fi
  STATUS=$?
  launched_with 'no remote partner registered'
  [ ! -e "$PROBE_LOG" ] || fail 'no partner should need no host probes'
  logged 'mac: no remote partner registered$'
done
pass 'Mac ship and scout start locally when no remote partner is registered'

make_case malformed-registry
printf '%s\n' '- broken - Partner. (host: hetzner-ax102; root: /r; home: /h; scope: all; projects: p)' \
  > "$HOME_DIR/data/secondmates.md"
OUT=$(ship)
STATUS=$?
refused 'malformed secondmate registry entry'
[ ! -e "$PROBE_LOG" ] || fail 'malformed registry must refuse before probing'
pass 'a malformed registry is not mistaken for no registered partners'

make_case unreadable-registry
rm "$HOME_DIR/data/secondmates.md"
mkdir "$HOME_DIR/data/secondmates.md"
OUT=$(ship)
STATUS=$?
refused 'cannot read secondmate registry'
[ ! -e "$PROBE_LOG" ] || fail 'unreadable registry must refuse before probing'
pass 'an unreadable registry is not mistaken for no registered partners'

make_case empty-registry
printf '# No secondmates\n' > "$HOME_DIR/data/secondmates.md"
OUT=$(ship)
STATUS=$?
launched_with 'no remote partner registered'
[ ! -e "$PROBE_LOG" ] || fail 'empty registry needs no host probes'
pass 'a valid empty registry allows local placement'

make_case room-child
PARENT="$CASE_DIR/parent"
mkdir -p "$PARENT/data"
mv "$HOME_DIR/data/secondmates.md" "$PARENT/data/secondmates.md"
printf '%s\n' '- otherdell - Dell lanes for other. (host: dell; root: /r; home: /h; scope: other; projects: q; added 2026-11-27)' \
  '- childdell - Dell lanes. (host: dell; root: /r; home: /h; scope: child work; projects: p; added 2026-11-27)' \
  >> "$PARENT/data/secondmates.md"
printf 'child\n' > "$HOME_DIR/.fm-secondmate-home"
printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$PARENT" > "$HOME_DIR/.fm-secondmate-parent"
OUT=$(ship)
STATUS=$?
refused 'the Dell has room'
assert_contains "$OUT" "FM_HOME=$PARENT bin/fm-backlog-handoff.sh childdell room-child" 'refusal names the partner the parent registers for this home'
case "$OUT" in *otherdell*) fail "refusal named another home's partner: $OUT" ;; esac
pass "a secondmate home is pointed at its Dell partner in the parent's registry"

reason_case=0
for reason in 'charter rule 4' 'no partner home' 'macos-tools:' 'macos-tools:   ' ': Xcode' 'unknown: example'; do
  reason_case=$((reason_case + 1))
  make_case "invalid-reason-$reason_case"
  OUT=$(ship --mac-reason "$reason")
  STATUS=$?
  refused '--mac-reason requires'
  logged 'refused:'
done
pass 'bare boilerplate, unknown categories and empty explanations refuse'

make_case reason
OUT=$(ship --mac-reason $'macos-tools:\nXcode iOS simulator')
STATUS=$?
launched_with 'macos-tools: Xcode iOS simulator'
[ ! -e "$PROBE_LOG" ] || fail 'a written reason needs no Dell read'
logged 'mac: macos-tools: Xcode iOS simulator$'
pass 'a categorized reason starts on the Mac, lands in meta as one line, and is logged'

for category in account mac-config route john; do
  make_case "reason-$category"
  OUT=$(ship --mac-reason "$category: explicit Mac-only requirement")
  STATUS=$?
  launched_with "$category: explicit Mac-only requirement"
done
pass 'the category vocabulary matches the overlapping placement change'

make_case low
printf '%s\n' "$LOW" > "$READING"
OUT=$(ship)
STATUS=$?
launched_with 'Dell has no room: memory: low memory'
pass 'a Dell without room writes its own reason'

make_case unreadable
OUT=$(FM_TEST_SSH_FAILURE=1 ship)
STATUS=$?
refused 'Dell not readable: the Dell did not answer'
assert_contains "$OUT" 'repair the worker-host connection or AHR placement probe' 'refusal names what to repair'
logged 'refused: worker placement not readable:'
pass 'an unreadable Dell refuses a Mac start and names the repair'

make_case no-placement
rm "$HOME_DIR/user-home/Code/Agent-Harness-Reconfig/ops/claude-lane/placement.py"
OUT=$(ship)
STATUS=$?
refused 'worker placement not readable: no AHR placement probe'
assert_contains "$OUT" 'repair the worker-host connection or AHR placement probe' 'missing probe names repair'
logged 'refused: worker placement not readable:'
pass 'a missing AHR placement probe refuses a Mac start'

make_case broken-placement
printf 'raise RuntimeError("broken settings")\n' > "$AHR_DIR/ops/claude-lane/placement.py"
OUT=$(ship)
STATUS=$?
refused 'AHR placement probe failed to load: broken settings'
logged 'refused: worker placement not readable:'
pass 'a broken AHR module refuses instead of falling back'

make_case unreadable-and-full
two_hosts
printf '%s\n' "$LOW" > "$READING"
OUT=$(FM_TEST_HETZ_FAILURE=1 ship)
STATUS=$?
refused 'hetzner-ax102 not readable:'
assert_contains "$OUT" 'Dell has no room:' 'refusal retains the readable capacity result'
pass 'a full host does not turn an unreadable host into Mac permission'

make_case tool-gap
OUT=$(ship --needs-tool plaud)
STATUS=$?
launched_with 'tool missing on Dell: plaud'
pass 'a tool the Dell lacks is written as the reason'

make_case tool-present
OUT=$(ship --needs-tool jq)
STATUS=$?
refused 'the Dell has room'
pass 'a tool the Dell has is no reason'

make_case tool-unknown
OUT=$(ship --needs-tool nosuchtool)
STATUS=$?
refused 'not in the lane-tools list'
pass 'an unknown tool name is refused'

make_case no-partners-unknown-tool
rm "$HOME_DIR/data/secondmates.md"
OUT=$(ship --needs-tool nosuchtool)
STATUS=$?
refused 'not in the lane-tools list'
[ ! -e "$PROBE_LOG" ] || fail 'unknown tool must refuse without remote probes'
pass 'no partners does not bypass invalid tool-name rejection'

make_case no-partners-known-tool
rm "$HOME_DIR/data/secondmates.md"
OUT=$(ship --needs-tool jq)
STATUS=$?
launched_with 'no remote partner registered'
[ ! -e "$PROBE_LOG" ] || fail 'known tool with no partners needs no remote probes'
pass 'a known tool still permits the no-partner Mac fallback'

# A relaunch preflight needs a positively agent-free endpoint.
endpoint_shell() {
  mv "$FAKEBIN/tmux" "$FAKEBIN/tmux-inner"
  cat > "$FAKEBIN/tmux" <<'SH'
#!/bin/sh
case "$*" in *'#{pane_current_command}'*) printf 'bash\n'; exit 0 ;; esac
exec "$(dirname "$0")/tmux-inner" "$@"
SH
  chmod +x "$FAKEBIN/tmux"
}

for action in relaunch harness-switch; do
  make_case "$action-unplaced"
  OUT=$(FM_TEST_KERNEL=Linux ship)
  STATUS=$?
  expect_code 0 "$STATUS" "initial worker-host launch: $OUT"
  endpoint_shell
  cp "$HOME_DIR/state/$ID.meta" "$CASE_DIR/prior.meta"
  : > "$LAUNCH_LOG"
  ARGS=(--relaunch)
  [ "$action" != harness-switch ] || ARGS+=(--harness pi)
  OUT=$(spawn "$ID" "${ARGS[@]}")
  STATUS=$?
  [ "$STATUS" -ne 0 ] || fail "$action bypassed placement: $OUT"
  assert_contains "$OUT" 'the Dell has room' 'replacement names the remote route'
  [ ! -s "$LAUNCH_LOG" ] || fail 'refused replacement received a launch'
  cmp -s "$CASE_DIR/prior.meta" "$HOME_DIR/state/$ID.meta" || fail 'refused replacement changed its record'
  logged 'refused: the Dell has room'
done
pass 'relaunch and harness switch gate an unplaced worker before launch or record mutation'

for fallback in no-partner full-host tool-gap; do
  make_case "relaunch-$fallback"
  ARGS=()
  if [ "$fallback" = no-partner ]; then
    rm "$HOME_DIR/data/secondmates.md"
    expected_reason='no remote partner registered'
  elif [ "$fallback" = full-host ]; then
    printf '%s\n' "$LOW" > "$READING"
    expected_reason='Dell has no room: memory: low memory'
  else
    ARGS=(--needs-tool plaud)
    expected_reason='tool missing on Dell: plaud'
  fi
  OUT=$(ship ${ARGS[@]+"${ARGS[@]}"})
  STATUS=$?
  launched_with "$expected_reason"
  endpoint_shell
  for action in relaunch harness-switch; do
    ARGS=(--relaunch)
    [ "$action" != harness-switch ] || ARGS+=(--harness pi)
    OUT=$(spawn "$ID" "${ARGS[@]}")
    STATUS=$?
    launched_with "$expected_reason"
  done
  # A previous automatic outcome grants no standing permission when room returns.
  printf '%s\n' '- dellmate - Dell partner. (host: dell; root: /r; home: /h; scope: all; projects: p; added 2026-11-27)' \
    > "$HOME_DIR/data/secondmates.md"
  printf '%s\n' "$ROOM" > "$READING"
  printf '%s\n' 'dell arch: missing none; gaps none' > "$TOOLS_LINE"
  cp "$HOME_DIR/state/$ID.meta" "$CASE_DIR/prior.meta"
  : > "$LAUNCH_LOG"
  OUT=$(spawn "$ID" --relaunch)
  STATUS=$?
  [ "$STATUS" -ne 0 ] || fail 'recorded fallback bypassed the current host capacity'
  assert_contains "$OUT" 'the Dell has room' 'automatic reason is re-evaluated, not trusted'
  [ ! -s "$LAUNCH_LOG" ] || fail 'refused fallback replacement received a launch'
  cmp -s "$CASE_DIR/prior.meta" "$HOME_DIR/state/$ID.meta" || fail 'refused fallback changed its record'
done
pass 'replacement paths re-evaluate automatic outcomes rather than validating them as declarations'

make_case relaunch
OUT=$(ship --mac-reason 'macos-tools: Outlook automation through AppleScript')
STATUS=$?
launched_with 'macos-tools: Outlook automation through AppleScript'
: > "$LAUNCH_LOG"
endpoint_shell
OUT=$(spawn "$ID" --relaunch)
STATUS=$?
expect_code 0 "$STATUS" "relaunch with a valid recorded reason: $OUT"
[ ! -e "$PROBE_LOG" ] || fail 'explicit Mac need should not read the Dell'
grep -qxF 'mac_reason=macos-tools: Outlook automation through AppleScript' "$HOME_DIR/state/$ID.meta" || fail 'relaunch dropped mac_reason'
[ "$(grep -c '^mac_reason=' "$HOME_DIR/state/$ID.meta")" = 1 ] || fail 'relaunch duplicated mac_reason'
[ "$(wc -l < "$HOME_DIR/state/mac-placement.log" | tr -d ' ')" = 2 ] || fail 'relaunch did not log its admission'
OUT=$(spawn "$ID" --relaunch --harness pi)
STATUS=$?
expect_code 0 "$STATUS" "harness switch with a valid recorded reason: $OUT"
grep -qxF 'harness=pi' "$HOME_DIR/state/$ID.meta" || fail 'harness switch did not switch'
[ "$(wc -l < "$HOME_DIR/state/mac-placement.log" | tr -d ' ')" = 3 ] || fail 'harness switch did not log its admission'
OUT=$(spawn "$ID" --relaunch --mac-reason x)
STATUS=$?
[ "$STATUS" -ne 0 ] || fail "relaunch must refuse a new placement flag: $OUT"
pass 'relaunch and harness switch revalidate and log a valid recorded Mac reason'

# Legacy free text is not grandfathered by either replacement path.
awk '!/^mac_reason=/' "$HOME_DIR/state/$ID.meta" > "$CASE_DIR/legacy.meta"
printf 'mac_reason=charter rule 4\n' >> "$CASE_DIR/legacy.meta"
cp "$CASE_DIR/legacy.meta" "$HOME_DIR/state/$ID.meta"
for action in relaunch harness-switch; do
  : > "$LAUNCH_LOG"
  ARGS=(--relaunch)
  [ "$action" != harness-switch ] || ARGS+=(--harness codex)
  OUT=$(spawn "$ID" "${ARGS[@]}")
  STATUS=$?
  [ "$STATUS" -ne 0 ] || fail "$action admitted a legacy boilerplate reason: $OUT"
  assert_contains "$OUT" '--mac-reason requires' 'legacy reason must meet current syntax'
  [ ! -s "$LAUNCH_LOG" ] || fail 'legacy reason replacement received a launch'
  cmp -s "$CASE_DIR/legacy.meta" "$HOME_DIR/state/$ID.meta" || fail 'refusal changed legacy record'
done
pass 'neither replacement path trusts a bare boilerplate recorded reason'

for kind in ship scout; do
  make_case "dell-$kind"
  rm -r "$HOME_DIR/user-home/Code"
  ARGS=(--scout)
  [ "$kind" = scout ] || ARGS=(--mode no-mistakes --yolo off)
  OUT=$(FM_TEST_KERNEL=Linux spawn "$ID" "$PROJ_DIR" "${ARGS[@]}")
  STATUS=$?
  expect_code 0 "$STATUS" "Dell-hosted $kind is unaffected: $OUT"
  [ ! -e "$PROBE_LOG" ] || fail 'Dell-hosted spawn ran placement'
  ! grep -q '^mac_reason=' "$HOME_DIR/state/$ID.meta" || fail 'Dell-hosted spawn wrote mac_reason'
done
pass 'Dell-hosted ship and scout need no placement and write no mac_reason'

make_case batch
OUT=$(spawn "$ID=$PROJ_DIR" --mode no-mistakes --yolo off --mac-reason='macos-tools: Xcode iOS simulator')
STATUS=$?
launched_with 'macos-tools: Xcode iOS simulator'
pass 'batch shares the Mac reason'
