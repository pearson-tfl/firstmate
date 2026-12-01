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
  cat > "$FAKEBIN/hostname" <<'SH'
#!/bin/sh
printf '%s\n' "${FM_TEST_HOSTNAME:-mac-fixture}"
SH
  chmod +x "$FAKEBIN/uname" "$FAKEBIN/hostname" "$FAKEBIN/ssh"
  mkdir -p "$CASE_DIR/pysite"
  cat > "$CASE_DIR/pysite/sitecustomize.py" <<'PY'
import os
from pathlib import Path

def getloadavg():
    seen = Path(os.environ['FM_TEST_PROBE_LOG'] + '.load')
    value = os.environ.get('FM_TEST_LOAD', '1')
    if seen.exists():
        value = os.environ.get('FM_TEST_LATE_LOAD', value)
    with seen.open('a') as log:
        log.write(value + '\n')
    if value == 'unreadable':
        raise OSError('fixture load read failed')
    return float(value), 0.0, 0.0

os.getloadavg = getloadavg
PY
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
  PYTHONPATH="$CASE_DIR/pysite" \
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

make_case dell-hetz-room
two_hosts
OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 ship)
STATUS=$?
refused 'hetzner-ax102 has room'
assert_contains "$OUT" 'fm-backlog-handoff.sh hetzmate dell-hetz-room' 'Dell launch names the Hetzner helper'
hosts_probed 'hetzner-ax102 '
pass 'a Dell home sends work to its Hetzner helper before launching locally'

make_case dell-no-hetz
rm -r "$HOME_DIR/user-home/Code"
OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 FM_TEST_LOAD=11.99 ship)
STATUS=$?
expect_code 0 "$STATUS" "Dell launch without a Hetzner helper should work: $OUT"
[ "$(tr '\n' ' ' < "$PROBE_LOG.load")" = '11.99 11.99 ' ] || fail 'local load was not freshly checked at admission and launch'
[ -s "$LAUNCH_LOG" ] || fail 'Dell fallback did not launch'
[ ! -e "$PROBE_LOG" ] || fail 'Dell fallback probed itself'
! grep -q '^mac_reason=' "$HOME_DIR/state/$ID.meta" || fail 'Dell fallback wrote mac_reason'
pass 'a Dell home without a Hetzner helper launches locally without the AHR checkout'

for load in 12 26; do
  make_case "dell-load-$load"
  OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 FM_TEST_LOAD=$load ship --mac-reason 'Mac-only files ~/Documents/x')
  STATUS=$?
  refused 'Dell 1-minute load'
  logged 'refused:'
done
pass 'Dell load at or above 12 refuses even with a Mac reason'

make_case dell-late-load
OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 FM_TEST_LOAD=1 FM_TEST_LATE_LOAD=12 ship)
STATUS=$?
refused 'Dell 1-minute load 12'
pass 'a Dell load rise after admission refuses before launch and rolls back the task record'

for load in nan inf unreadable; do
  make_case "dell-load-$load"
  OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 FM_TEST_LOAD=$load ship)
  STATUS=$?
  refused 'Dell 1-minute load'
done
pass 'unusable Dell load readings fail closed'

for fault in full unreachable; do
  make_case "dell-hetz-$fault"
  two_hosts
  printf '%s\n' "$LOW" > "$CASE_DIR/hetz.json"
  failure=0
  [ "$fault" != unreachable ] || failure=1
  OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 FM_TEST_HETZ_FAILURE=$failure ship)
  STATUS=$?
  expect_code 0 "$STATUS" "unusable Hetzner allows the Dell when its load is low: $OUT"
  [ -s "$LAUNCH_LOG" ] || fail 'Dell fallback did not launch'
  if [ "$fault" = full ]; then
    hosts_probed 'hetzner-ax102 '
  else
    assert_contains "$OUT" 'warning' 'unreadable Hetzner warns before local fallback'
    [ ! -e "$PROBE_LOG" ] || fail 'Dell fallback probed itself'
  fi
done
pass 'full or unreadable Hetzner helpers allow a low-load Dell fallback'

make_case dell-unknown-tool
OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 ship --needs-tool nosuchtool)
STATUS=$?
refused 'correct or omit --needs-tool'
pass 'unknown-tool advice on Dell does not suggest an ignored Mac reason'

make_case non-resource-reason
OUT=$(ship --mac-reason 'account: no Hetzner partner home')
STATUS=$?
refused 'identify a Mac-only resource'
logged 'refused:'
[ ! -e "$PROBE_LOG" ] || fail 'an invalid reason must refuse before remote probes'
pass 'missing partner text cannot authorize a Mac worker'

for reason in \
  'vcse charter rule 4: workers launch on the Mac' \
  'Hetzner refuses AHR changes (C8)' \
  'no Dell partner' \
  'no remote partner for this live Mac home' \
  'AHR C8 requires local Mac config changes' \
  'kbhetzner has no kb-collector clone' \
  'launch-day critical path: the handoff moves it to another queue' \
  'follow-up of the Mac-run task; remote partner did not pick up the handoff' \
  'Neon via agy runs only on the Mac' \
  'Mac-only work'; do
  OUT=$(ship --mac-reason "mac-config: $reason")
  STATUS=$?
  refused 'identify a Mac-only resource'
done
pass 'categorized charters, C8, clone gaps, urgency and worker CLI preference are not Mac resources'

make_case implicit-no-partner
rm "$HOME_DIR/data/secondmates.md"
OUT=$(ship)
STATUS=$?
refused 'no remote partner registered'
[ ! -e "$PROBE_LOG" ] || fail 'no partner should need no host probes'
pass 'a missing partner does not silently authorize a Mac worker'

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
refused 'hetzner-ax102 has no room: memory: low memory; Dell has no room: memory: low memory'
hosts_probed 'hetzner-ax102 dell '
pass 'full worker hosts defer ordinary work rather than silently starting on the Mac'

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
  refused 'no remote partner registered'
  assert_contains "$OUT" "$HOME_DIR" 'missing partner identifies the exact home'
  [ ! -e "$PROBE_LOG" ] || fail 'no partner should need no host probes'
  logged 'refused: no remote partner registered'
done
pass 'Mac ship and scout without partners both refuse before launch'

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
refused 'no remote partner registered'
[ ! -e "$PROBE_LOG" ] || fail 'empty registry needs no host probes'
pass 'a valid empty registry does not authorize a Mac fallback'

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
OUT=$(ship --mac-reason $'macos-tools:\nGUI proof needs /Applications/Xcode.app on this Mac')
STATUS=$?
launched_with 'macos-tools: GUI proof needs /Applications/Xcode.app on this Mac'
[ ! -e "$PROBE_LOG" ] || fail 'a written reason needs no Dell read'
logged 'mac: macos-tools: GUI proof needs /Applications/Xcode.app on this Mac$'
pass 'a categorized reason starts on the Mac, lands in meta as one line, and is logged'

for category in account mac-config route john; do
  make_case "reason-$category"
  OUT=$(ship --mac-reason "$category: needs the Outlook mailbox login on this Mac")
  STATUS=$?
  launched_with "$category: needs the Outlook mailbox login on this Mac"
done
pass 'the category vocabulary matches the overlapping placement change'

resource_case=0
for reason in \
  'the proof drives the Mac launchd job com.example.demo' \
  'Orca browser screenshots from the signed-in GUI' \
  'GUI proof needs /Applications/Obsidian.app on this Mac' \
  'Mac-only config: ~/Library/Application Support/example' \
  'reads the live Mac home files ~/Documents/private-input.json' \
  'needs the Outlook mailbox login on this Mac' \
  'samples this Mac own processes, CPU and swap' \
  'C8 refuses AHR commits; the proof drives this Mac launchd job'; do
  resource_case=$((resource_case + 1))
  make_case "resource-$resource_case"
  OUT=$(ship --mac-reason "mac-config: $reason")
  STATUS=$?
  launched_with "mac-config: $reason"
  [ ! -e "$PROBE_LOG" ] || fail 'a Mac-only resource needs no remote probe'
done
pass 'genuine Mac resources remain usable and the exact stated reason is recorded'

make_case low
printf '%s\n' "$LOW" > "$READING"
OUT=$(ship)
STATUS=$?
refused 'Dell has no room: memory: low memory'
pass 'a Dell without room is a blocker, not a Mac resource'

make_case unreadable
OUT=$(FM_TEST_SSH_FAILURE=1 ship)
STATUS=$?
refused 'Dell not readable: the Dell did not answer'
assert_contains "$OUT" 'warning' 'an unreadable Dell warns'
assert_contains "$OUT" 'repair the worker-host connection or AHR placement probe' 'refusal names what to repair'
logged 'refused: worker placement not readable:'
pass 'an unreadable Dell warns, refuses a Mac start and names the repair'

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
refused 'tool missing on Dell: plaud'
pass 'a remote tool gap alone does not authorize a Mac worker'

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
refused 'no remote partner registered'
[ ! -e "$PROBE_LOG" ] || fail 'known tool with no partners needs no remote probes'
pass 'a known tool does not authorize the no-partner Mac fallback'

agent_free_endpoint() {
  # The relaunch preflight needs a positively agent-free endpoint.
  mv "$FAKEBIN/tmux" "$FAKEBIN/tmux-inner"
  cat > "$FAKEBIN/tmux" <<'SH'
#!/bin/sh
case "$*" in *'#{pane_current_command}'*) printf 'bash\n'; exit 0 ;; esac
exec "$(dirname "$0")/tmux-inner" "$@"
SH
  chmod +x "$FAKEBIN/tmux"
}

make_case dell-relaunch
OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 ship)
STATUS=$?
expect_code 0 "$STATUS" "initial Dell launch: $OUT"
: > "$LAUNCH_LOG"
rm "$PROBE_LOG.load"
agent_free_endpoint
OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=dell-v100 FM_TEST_LOAD=26 spawn "$ID" --relaunch)
STATUS=$?
[ "$STATUS" -ne 0 ] || fail "high-load Dell relaunch should refuse: $OUT"
assert_contains "$OUT" 'Dell 1-minute load 26' 'Dell relaunch rechecks load'
[ ! -s "$LAUNCH_LOG" ] || fail 'high-load Dell relaunch received a launch'
[ -e "$HOME_DIR/state/$ID.meta" ] || fail 'refused relaunch lost its existing task record'
[ "$(tr '\n' ' ' < "$PROBE_LOG.load")" = '26 ' ] || fail 'relaunch did not read fresh local load'
pass 'Dell relaunch retains placement but refuses a fresh high load before delivery'

for action in relaunch harness-switch; do
  make_case "$action-unplaced"
  OUT=$(FM_TEST_KERNEL=Linux ship)
  STATUS=$?
  expect_code 0 "$STATUS" "initial worker-host launch: $OUT"
  agent_free_endpoint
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

# Automatic outcomes were recorded as mac_reason= before Mac fallback was refused.
for fallback in no-partner full-host tool-gap; do
  make_case "relaunch-$fallback"
  ARGS=()
  if [ "$fallback" = no-partner ]; then
    rm "$HOME_DIR/data/secondmates.md"
    recorded='no remote partner registered'
  elif [ "$fallback" = full-host ]; then
    printf '%s\n' "$LOW" > "$READING"
    recorded='Dell has no room: memory: low memory'
  else
    ARGS=(--needs-tool plaud)
    recorded='tool missing on Dell: plaud'
  fi
  OUT=$(ship --mac-reason 'account: Outlook mailbox session on this Mac' ${ARGS[@]+"${ARGS[@]}"})
  STATUS=$?
  launched_with 'account: Outlook mailbox session on this Mac'
  agent_free_endpoint
  awk '!/^mac_reason=/' "$HOME_DIR/state/$ID.meta" > "$CASE_DIR/legacy.meta"
  printf 'mac_reason=%s\n' "$recorded" >> "$CASE_DIR/legacy.meta"
  cp "$CASE_DIR/legacy.meta" "$HOME_DIR/state/$ID.meta"
  for action in relaunch harness-switch; do
    : > "$LAUNCH_LOG"
    ARGS=(--relaunch)
    [ "$action" != harness-switch ] || ARGS+=(--harness pi)
    OUT=$(spawn "$ID" "${ARGS[@]}")
    STATUS=$?
    [ "$STATUS" -ne 0 ] || fail "$action trusted a recorded automatic outcome: $OUT"
    assert_contains "$OUT" "$recorded" 'replacement re-reads the current hosts and declared tools'
    [ ! -s "$LAUNCH_LOG" ] || fail 'refused fallback replacement received a launch'
    cmp -s "$CASE_DIR/legacy.meta" "$HOME_DIR/state/$ID.meta" || fail 'refused fallback changed its record'
  done
  # A previous automatic outcome grants no standing permission when room returns.
  printf '%s\n' '- dellmate - Dell partner. (host: dell; root: /r; home: /h; scope: all; projects: p; added 2026-11-27)' \
    > "$HOME_DIR/data/secondmates.md"
  printf '%s\n' "$ROOM" > "$READING"
  printf '%s\n' 'dell arch: missing none; gaps none' > "$TOOLS_LINE"
  : > "$LAUNCH_LOG"
  OUT=$(spawn "$ID" --relaunch)
  STATUS=$?
  [ "$STATUS" -ne 0 ] || fail 'recorded fallback bypassed the current host capacity'
  assert_contains "$OUT" 'the Dell has room' 'automatic reason is re-evaluated, not trusted'
  [ ! -s "$LAUNCH_LOG" ] || fail 'refused fallback replacement received a launch'
  cmp -s "$CASE_DIR/legacy.meta" "$HOME_DIR/state/$ID.meta" || fail 'refused fallback changed its record'
done
pass 'replacement paths re-evaluate automatic outcomes rather than validating them as declarations'

make_case relaunch
OUT=$(ship --mac-reason 'account: Outlook mailbox session on this Mac')
STATUS=$?
launched_with 'account: Outlook mailbox session on this Mac'
: > "$LAUNCH_LOG"
agent_free_endpoint
OUT=$(spawn "$ID" --relaunch)
STATUS=$?
expect_code 0 "$STATUS" "relaunch with a valid recorded reason: $OUT"
[ ! -e "$PROBE_LOG" ] || fail 'explicit Mac need should not read the Dell'
grep -qxF 'mac_reason=account: Outlook mailbox session on this Mac' "$HOME_DIR/state/$ID.meta" || fail 'relaunch dropped mac_reason'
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
  make_case "other-linux-$kind"
  rm -r "$HOME_DIR/user-home/Code"
  ARGS=(--scout)
  [ "$kind" = scout ] || ARGS=(--mode no-mistakes --yolo off)
  OUT=$(FM_TEST_KERNEL=Linux FM_TEST_HOSTNAME=hetzner-ax102 FM_TEST_LOAD=26 spawn "$ID" "$PROJ_DIR" "${ARGS[@]}")
  STATUS=$?
  expect_code 0 "$STATUS" "other Linux $kind is unaffected: $OUT"
  [ ! -e "$PROBE_LOG" ] && [ ! -e "$PROBE_LOG.load" ] || fail 'other Linux spawn ran placement'
  ! grep -q '^mac_reason=' "$HOME_DIR/state/$ID.meta" || fail 'other Linux spawn wrote mac_reason'
done
pass 'non-Dell Linux ship and scout remain untouched, even at high load'

make_case batch
OUT=$(spawn "$ID=$PROJ_DIR" --mode no-mistakes --yolo off --mac-reason='route: Mac launchd job com.example.demo needs live proof')
STATUS=$?
launched_with 'route: Mac launchd job com.example.demo needs live proof'
pass 'batch shares the Mac reason'
