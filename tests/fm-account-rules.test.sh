#!/usr/bin/env bash
# Behavior tests for rules-based Claude account selection through cswap
# (config/account-rules, bin/fm-account-rules.sh, bin/fm-worker-account-lib.sh).
#
# Each case drives the real fm-spawn.sh through the shared fake tmux, which
# records the launch command, then runs that command in a synthetic pane. The
# fake cswap answers `list --json` from a per-case account list and, like the
# real `cswap run`, execs the `claude` on PATH under that account's own profile
# root, or with the environment unchanged when the account is the active
# default login. The fake claude answers `auth status` from the root's stored
# login and records the root a launched worker receives.
# tests/fm-account-rules-live-e2e.test.sh proves those answers against the real
# cswap and claude.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-account-rules)
unset LAVISH_AXI_HOST ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN UM_DIR

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# new_case <name> -> sets CASE HOME_DIR PROJ WT FAKEBIN
new_case() {
  unset UM_DIR
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  PROJ="$CASE/projects/${2:-demo}"
  WT="$CASE/wt"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  fm_test_cswap_fakes "$FAKEBIN" "$CASE"
  printf '#!/usr/bin/env bash\nexit 255\n' > "$FAKEBIN/ssh"
  chmod +x "$FAKEBIN/ssh"
  fm_test_spawn_home "$HOME_DIR" claude
  mkdir -p "$CASE/projects"
  fm_git_worktree "$PROJ" "$WT" "wt-$1"
  mkdir -p "$HOME_DIR/user-home/.claude"
  printf '{}\n' > "$HOME_DIR/user-home/.claude/.credentials.json"
  : > "$CASE/launch.log"
}

# Valid rules apply immediately, including from a process without a terminal.
write_rules() {
  printf '%s\n' "$@" > "$HOME_DIR/config/account-rules"
}

spawn_ship() {
  local id=$1
  shift
  fm_test_spawn_brief "$HOME_DIR" "$id"
  : > "$CASE/launch.log"
  HOME="$HOME_DIR/user-home" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$id" "$PROJ" --mode no-mistakes --yolo off --mac-reason 'account: macOS Keychain credential fixture' "$@"
}

run_pane() {
  env -i HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" TERM=xterm \
    bash -c "$(cat "$CASE/launch.log")" || fail "the recorded launch failed in the synthetic pane"
}

assert_refused_before_launch() {
  local id=$1 out=$2 needle=$3
  assert_contains "$out" "$needle" "the refusal should say: $needle"
  assert_absent "$HOME_DIR/state/$id.meta" "a refused spawn must not publish a task record"
  [ ! -s "$CASE/launch.log" ] || fail "a refused spawn must not launch a worker: $(cat "$CASE/launch.log")"
}

# A relaunch's switch line is covered in tests/fm-control-relaunch.test.sh,
# whose fake tmux models stopping the running agent.
switch_lines() {
  if [ -f "$HOME_DIR/data/account-switches.log" ]; then
    wc -l < "$HOME_DIR/data/account-switches.log" | tr -d ' '
  else
    echo 0
  fi
}

# Model the explicit cswap preparation API. Like estate b0530c5, the modern
# launcher must not execute a shell stand-in from PATH for root discovery.
modern_cswap() {
  mv "$FAKEBIN/cswap" "$FAKEBIN/cswap-legacy"
  cat > "$FAKEBIN/cswap" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = run ] && [ "\${2:-}" = --help ]; then
  [ ! -e '$CASE/help-failed' ] || exit 19
  [ ! -e '$CASE/help-empty' ] || exit 0
  [ ! -e '$CASE/help-invalid' ] || { echo 'unrelated output'; exit 0; }
  if [ -e '$CASE/help-stderr' ]; then exec 1>&2; fi
  printf 'usage: cswap run account\n  --prepare-only --json\n'
  exit 0
fi
if [ "\${1:-}" = run ]; then
  num=\$2
  if [ "\${4:-}" != --prepare-only ] || [ "\${5:-}" != --json ]; then
    echo 'Error: Input must be provided either through stdin or as a prompt argument when using --print' >&2
    echo legacy >> '$CASE/legacy-attempts'
    exit 1
  fi
  [ ! -e '$CASE/api-refused' ] || { echo 'preparation refused' >&2; exit 1; }
  [ ! -e '$CASE/api-malformed' ] || { echo '{}'; exit 0; }
  printf '%s\n' "\$num" >> '$CASE/cswap-runs'
  root='$CASE/sessions/'"\$num"
  if [ -f '$CASE/cswap-profiles.json' ]; then
    root=\$(jq -er --arg n "\$num" '.[\$n]' '$CASE/cswap-profiles.json') || exit 1
  fi
  if [ "\$num" = "\$(cat '$CASE/cswap-active')" ] && [ -z "\${CLAUDE_CONFIG_DIR:-}" ]; then root='';
  else
    mkdir -p "\$root"
    [ -e '$CASE/signed-out-'"\$num" ] || printf '{}\n' > "\$root/.credentials.json"
  fi
  jq -cn --arg root "\$root" --argjson num "\$num" '{schemaVersion:1,accountNumber:\$num,configDir:\$root}'
  exit
fi
exec '$FAKEBIN/cswap-legacy' "\$@"
SH
  chmod +x "$FAKEBIN/cswap"
}

# Legacy fallback cases explicitly model macOS; other spawn machinery keeps
# the actual platform. No fixture may contact this machine's real monitor.
mac_usage() {
  printf '#!/usr/bin/env bash\necho Darwin\n' > "$FAKEBIN/uname"
  chmod +x "$FAKEBIN/uname"
}

# Dell's source and identity boundaries are commands, not this host's state.
monitor_case() {
  new_case "$1"
  printf '#!/usr/bin/env bash\necho Linux\n' > "$FAKEBIN/uname"
  chmod +x "$FAKEBIN/uname"
  fm_test_cswap_accounts "$CASE" 1 1:error 8:error 9:error 10:error
  write_rules 'forbid 1' 'pool 9 8 10' 'limit 9 20'
  local store=${2:-.claude-swap-backup}
  mkdir -p "$HOME_DIR/user-home/$store/sessions"/{8-eight,9-nine,10-ten}
  modern_cswap
  mv "$FAKEBIN/cswap" "$FAKEBIN/cswap-base"
  cat > "$FAKEBIN/cswap" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = whoami ]; then
  python3 - "\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}" '$CASE/identities.json' <<'PY'
import json, sys
root = sys.argv[1]
data = json.load(open(sys.argv[2]))[root]
print(json.dumps(data))
sys.exit(1 if data.get('verdict') == 'disagree' else 0)
PY
  exit
fi
exec '$FAKEBIN/cswap-base' "\$@"
SH
  cat > "$FAKEBIN/ssh" <<SH
#!/usr/bin/env bash
[ ! -e '$CASE/missing-source' ] || exit 3
cat '$CASE/monitor.json'
SH
  chmod +x "$FAKEBIN/cswap" "$FAKEBIN/ssh"
  python3 - "$CASE" "$HOME_DIR/user-home" "$store" <<'PY'
import json, pathlib, sys, time
case, home, store = map(pathlib.Path, sys.argv[1:])
identities, profiles = {}, {}
for n, name in [(8, 'eight'), (9, 'nine'), (10, 'ten')]:
    root = str(home / store / 'sessions' / f'{n}-{name}')
    profiles[str(n)] = root
    identities[root] = dict(schemaVersion=1, configDir=root, credentialPresent=True,
                            credentialSlot=str(n), credentialEmail=f'a{n}@example.test', verdict='agree')
(case / 'identities.json').write_text(json.dumps(identities))
(case / 'cswap-profiles.json').write_text(json.dumps(profiles))
# Numbers intentionally differ from the Dell. Account 9 exceeds its local cap;
# account 8 is blocked, and only local slot 10 is healthy and allowed.
(case / 'monitor.json').write_text(json.dumps(dict(epoch=time.time(), logins=[
    dict(number=10, email='a8@example.test', five=1, seven=100, note='0s old'),
    dict(number=8, email='a9@example.test', five=2, seven=25, note='0s old'),
    dict(number=9, email='a10@example.test', five=3, seven=40, note='0s old')])) )
PY
}

monitor_pick() {
  HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_account_rules_pick "$2/config" "$3"
  ' _ "$ROOT_DIR" "$HOME_DIR" "$1"
}

monitor_query() {
  HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" \
    python3 "$ROOT_DIR/bin/fm-account-monitor.py"
}

set_monitor_ages() {
  python3 - "$CASE/monitor.json" "$1" "$2" <<'PY'
import json, pathlib, sys, time
path, table_age, source_age = pathlib.Path(sys.argv[1]), float(sys.argv[2]), int(sys.argv[3])
doc = json.loads(path.read_text())
doc['epoch'] = time.time() - table_age
for row in doc['logins']:
    row['note'] = f'{source_age}s old'
path.write_text(json.dumps(doc))
PY
}

test_dell_picks_healthy_verified_identity_for_both_andrew_projects() {
  local project out rc
  monitor_case dell-healthy
  for project in andrew-pain-workspace andrew-new-website; do
    out=$(monitor_pick "$project" 2>&1); rc=$?
    expect_code 0 "$rc" "fresh Dell monitor source should choose for $project: $out"
    assert_equals 10 "$out" 'choose the healthy local credential, not the Mac number or capped account'
  done
  pass 'Dell picks by verified identity and local rules for both Andrew projects'
}

test_linux_picks_from_cswap_xdg_store_without_legacy_backup() {
  local out rc
  monitor_case linux-xdg .local/share/claude-swap
  assert_absent "$HOME_DIR/user-home/.claude-swap-backup" 'the XDG fixture must not have a legacy store'
  out=$(monitor_pick andrew-new-website 2>&1); rc=$?
  expect_code 0 "$rc" "cswap-reported XDG profiles should be eligible: $out"
  assert_equals 10 "$out" 'select the healthy verified identity from the XDG store'
  pass 'Linux account selection uses cswap profiles without a legacy backup store'
}

test_monitor_default_login_ignores_ambient_profile() {
  local out rc
  monitor_case monitor-default .local/share/claude-swap
  printf '10\n' > "$CASE/cswap-active"
  python3 - "$CASE/identities.json" "$HOME_DIR/user-home/.claude" <<'PY'
import json, sys
p, root = sys.argv[1:]
d = json.load(open(p))
stored = next(k for k, r in d.items() if r['credentialSlot'] == '10')
row = d.pop(stored)
row['configDir'] = root
d[root] = row
json.dump(d, open(p, 'w'))
PY
  out=$(CLAUDE_CONFIG_DIR=/ambient-profile monitor_pick andrew-new-website 2>&1); rc=$?
  expect_code 0 "$rc" "the prepared default login should ignore an ambient profile: $out"
  assert_equals 10 "$out" 'the default login retains its verified healthy identity'
  pass 'monitor follows the prepared default login rather than an ambient profile'
}

test_xdg_stale_stored_login_refuses_before_preparation() {
  local out rc
  new_case xdg-stale
  modern_cswap
  fm_test_cswap_accounts "$CASE" 1 4:error
  python3 - "$CASE/cswap-list.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d['accounts'][0]['usageStatus'] = 'stored_credential_stale'
json.dump(d, open(p, 'w'))
PY
  mkdir -p "$HOME_DIR/user-home/.local/share/claude-swap/sessions/4-a4_example.test"
  : > "$HOME_DIR/user-home/.local/share/claude-swap/sessions/.4-a4_example.test.cswap-stale-credentials"
  assert_absent "$HOME_DIR/user-home/.claude-swap-backup" 'stale XDG login must not need a legacy store'
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_account_rules_allowed_profile "$2/config" 4 claude
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "an XDG stale stored login must refuse: $out"
  assert_contains "$out" 'stored login is refused' 'name the stored-login refusal'
  assert_absent "$CASE/cswap-runs" 'a stale stored login must refuse before preparation even if a live profile could be reused'
  pass 'XDG stale stored login refuses before profile preparation'
}

test_dell_follows_swapped_credential_identity_not_slot_metadata() {
  local out rc
  monitor_case dell-swapped
  python3 - "$CASE/identities.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
for root, row in d.items():
    n = row['credentialSlot']
    if n in ('8', '10'):
        other = '10' if n == '8' else '8'
        row.update(credentialSlot=other, credentialEmail=f'a{other}@example.test',
                   configEmail=f'a{n}@example.test', verdict='disagree')
json.dump(d, open(p, 'w'))
PY
  out=$(monitor_pick andrew-new-website 2>&1); rc=$?
  expect_code 0 "$rc" "a proven identity disagreement must follow the actual credential: $out"
  assert_equals 8 "$out" 'the healthy credential is now local slot 8, not cached slot 10'
  pass 'Dell follows swapped credential identity rather than cached slot or email'
}

test_dell_refuses_unknown_or_stale_monitor_even_with_cached_room() {
  local fault out rc project want
  for fault in identity source-age table-age missing duplicate future percentage note reset schema path credential; do
    monitor_case "dell-$fault"
    # Neither a healthy copied table nor healthy lastGood may rescue Dell.
    mkdir -p "$CASE/copied"
    cp "$CASE/monitor.json" "$CASE/copied/logins.json"
    python3 - "$CASE" "$fault" <<'PY'
import json, pathlib, sys, time
case, fault = pathlib.Path(sys.argv[1]), sys.argv[2]
p = case / 'monitor.json'
d = json.loads(p.read_text())
if fault == 'source-age':
    for r in d['logins']: r['note'] = '1501s old'
if fault == 'table-age': d['epoch'] = time.time() - 901
if fault == 'future':
    d['epoch'] = time.time() + 800
    for r in d['logins']: r['note'] = '1000s old'
if fault == 'duplicate': d['logins'].append(dict(d['logins'][-1]))
if fault == 'percentage': d['logins'][-1]['seven'] = None
if fault == 'note': d['logins'][-1]['note'] = 'unavailable'
if fault == 'reset': d['logins'][-1]['sevenResetsAt'] = '2000-01-01T00:00:00+00:00'
p.write_text(json.dumps(d))
if fault == 'missing': (case / 'missing-source').touch()
p = case / 'identities.json'
d = json.loads(p.read_text())
for r in d.values():
    if fault == 'identity': r['verdict'] = 'ambiguous'
    if fault == 'schema': r['schemaVersion'] = True
    if fault == 'path': r['configDir'] = '/different-profile'
    if fault == 'credential': r['credentialPresent'] = False
p.write_text(json.dumps(d))
p = case / 'cswap-list.json'
d = json.loads(p.read_text())
for a in d['accounts']:
    a['usageStatus'] = 'unavailable'
    a['lastGoodUsage'] = dict(fiveHour=dict(pct=0), sevenDay=dict(pct=0))
p.write_text(json.dumps(d))
PY
    case "$fault" in
      source-age) want='stale usage monitor source measurement (1500s bound)' ;;
      table-age|future) want='stale or future usage monitor table (900s bound)' ;;
      reset) want=stale ;;
      missing) want=missing ;;
      *) want=unknown ;;
    esac
    for project in andrew-pain-workspace andrew-new-website; do
      out=$(UM_DIR="$CASE/copied" monitor_pick "$project" 2>&1); rc=$?
      expect_code 1 "$rc" "$fault must refuse rather than use cached room for $project: $out"
      assert_contains "$out" "$want" "$fault refusal must say what cannot be read"
    done
  done
  # A project preference is not authority to invent usage on the Dell.
  write_rules 'project andrew-new-website 10'
  out=$(monitor_pick andrew-new-website 2>&1); rc=$?
  expect_code 1 "$rc" "unknown assigned login must also refuse: $out"
  pass 'Dell refuses unknown identity, source/table age, missing source and invalid readings without cache rescue'
}

# pearson-tfl/Agent-Harness-Reconfig#7277: the Mac table writes every 600s with
# rows already up to ~600s old, so healthy rows reach ~1200s total age before
# the next write. Keep the 900s table-age bound for a stalled writer and raise
# the table-plus-source total bound to 1500s.
test_dell_monitor_enforces_table_and_total_age_bounds() {
  local out rc five seven reason
  monitor_case dell-cadence-accept
  set_monitor_ages 600 600 || fail 'could not write cadence monitor ages'
  out=$(printf '{"accounts":[{"number":10,"usageStatus":"unavailable"}]}\n' | monitor_query 2>&1); rc=$?
  expect_code 0 "$rc" "monitor CLI should accept a 600s table with 600s source age: $out"
  five=$(printf '%s\n' "$out" | jq -r '."10".five // empty')
  seven=$(printf '%s\n' "$out" | jq -r '."10".seven // empty')
  assert_equals 3 "$five" "monitor CLI should return five-hour usage at ~1200s total age: $out"
  assert_equals 40 "$seven" "monitor CLI should return seven-day usage at ~1200s total age: $out"
  out=$(monitor_pick andrew-new-website 2>&1); rc=$?
  expect_code 0 "$rc" "account selection should accept a 600s table with 600s source age: $out"
  assert_equals 10 "$out" 'pick should choose healthy account 10 at ~1200s total age'

  # A table older than 900s is refused as a stale table even when total age is under 1500s.
  monitor_case dell-table-over-900
  set_monitor_ages 905 0 || fail 'could not write stale-table monitor ages'
  out=$(printf '{"accounts":[{"number":10,"usageStatus":"unavailable"}]}\n' | monitor_query 2>&1); rc=$?
  expect_code 0 "$rc" "monitor CLI should return a refusal reason for a >900s table: $out"
  reason=$(printf '%s\n' "$out" | jq -r '."10".reason // empty')
  assert_equals 'stale or future usage monitor table (900s bound)' "$reason" \
    "table age over 900s must be refused with the 900s table bound: $out"
  out=$(monitor_pick andrew-new-website 2>&1); rc=$?
  expect_code 1 "$rc" "account selection must refuse a table over 900s old: $out"
  assert_contains "$out" 'stale or future usage monitor table (900s bound)' \
    'pick refusal must report the 900s stale-table bound'

  # A fresh table whose source age pushes total age over 1500s is refused as a stale source measurement.
  monitor_case dell-total-over-1500
  set_monitor_ages 600 905 || fail 'could not write stale-source monitor ages'
  out=$(printf '{"accounts":[{"number":10,"usageStatus":"unavailable"}]}\n' | monitor_query 2>&1); rc=$?
  expect_code 0 "$rc" "monitor CLI should return a refusal reason for >1500s total age: $out"
  reason=$(printf '%s\n' "$out" | jq -r '."10".reason // empty')
  assert_equals 'stale usage monitor source measurement (1500s bound)' "$reason" \
    "total age over 1500s must be refused with the 1500s source-measurement bound: $out"
  out=$(monitor_pick andrew-new-website 2>&1); rc=$?
  expect_code 1 "$rc" "account selection must refuse total age over 1500s: $out"
  assert_contains "$out" 'stale usage monitor source measurement (1500s bound)' \
    'pick refusal must report the 1500s stale source-measurement bound'
  pass 'Dell monitor accepts ~1200s normal cadence age and enforces separate 900s table and 1500s total bounds'
}

test_dell_monitor_preserves_a_known_live_spend_block() {
  local out rc
  monitor_case dell-live-spend
  python3 - "$CASE" <<'PY'
import json, pathlib, sys
case = pathlib.Path(sys.argv[1])
p = case / 'cswap-list.json'
d = json.loads(p.read_text())
for a in d['accounts']:
    if a['number'] == 8:
        a.update(usageStatus='ok', usage=dict(fiveHour=dict(pct=1), spend=dict(pct=100)))
p.write_text(json.dumps(d))
p = case / 'monitor.json'
d = json.loads(p.read_text())
for r in d['logins']:
    if r['email'] == 'a8@example.test': r['seven'] = 1
    if r['email'] == 'a10@example.test': r['seven'] = 100
p.write_text(json.dumps(d))
PY
  out=$(monitor_pick andrew-new-website 2>&1); rc=$?
  expect_code 1 "$rc" "fresh monitor windows must not discard a live spend block: $out"
  assert_contains "$out" 'allows no cswap account with headroom' 'the known spend block must still refuse'
  pass 'Dell monitor fallback preserves a live cswap spend block'
}

test_dell_live_cswap_usage_does_not_need_the_monitor() {
  local out rc
  monitor_case dell-cswap-live
  fm_test_cswap_accounts "$CASE" 1 1:0:0 8:100:100 9:0:25 10:-:40
  : > "$CASE/missing-source"
  out=$(monitor_pick andrew-pain-workspace 2>&1); rc=$?
  expect_code 0 "$rc" "available cswap usage keeps its existing behavior: $out"
  assert_equals 10 "$out" 'idle five-hour window and local rules remain unchanged'
  pass 'live cswap usage needs neither a monitor nor an identity fallback'
}

test_explicit_forbidden_account_refuses_before_profile_preparation() {
  local out rc
  new_case explicit-forbidden
  fm_test_cswap_accounts "$CASE" 1 1:10:10 3:0:0
  write_rules 'forbid 13' 'forbid 2 3' 'project demo 3 1'
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "" demo cswap:3
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" 'an explicit forbidden account must refuse'
  assert_equals 'error: config/account-rules forbids cswap account 3' "$out" \
    'the account resolver refusal must name the forbidden account'
  assert_absent "$CASE/cswap-runs" 'a forbidden account must not reach profile preparation'
  assert_absent "$CASE/claude-checks" 'a forbidden account must not reach the sign-in check'
  pass 'an explicit forbidden account refuses before profile preparation'
}

test_explicit_allowed_account_keeps_its_choice_despite_preferences() {
  local out rc mode
  new_case explicit-allowed
  fm_test_cswap_accounts "$CASE" 1 1:0:0 3:90:90
  # Account 13 must not forbid 3; ordering and headroom are not explicit pins.
  write_rules 'forbid 13' 'project demo 1' 'pool 1' 'limit 3 20'
  for mode in rules absent; do
    if [ "$mode" = absent ]; then rm "$HOME_DIR/config/account-rules"; fi
    out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "" demo cswap:3
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    expect_code 0 "$rc" "an allowed explicit account must succeed ($mode): $out"
    assert_equals "$(printf 'cswap:3\t%s\t' "$CASE/sessions/3")" "$out" \
      'an explicit allowed account must not be replaced by a preferred one'
  done
  pass 'an allowed explicit account ignores preferences and still works without rules'
}

test_explicit_account_refuses_when_seat_is_pinned() {
  local out rc mode pin
  new_case explicit-pinned
  fm_test_cswap_accounts "$CASE" 1 2:100:100 8:0:0
  mkdir -p "$CASE/login2" "$HOME_DIR/config/secondmate-accounts/andrew-pm"
  pin="$HOME_DIR/config/secondmate-accounts/andrew-pm/claude-account"
  printf '%s\n' "$CASE/login2" > "$pin"
  write_rules 'forbid 3' 'pool 8 2'
  for mode in rules absent; do
    if [ "$mode" = absent ]; then rm -f "$HOME_DIR/config/account-rules"; fi
    out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:8
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    expect_code 1 "$rc" "an explicit account must refuse a per-secondmate pinned seat ($mode): $out"
    assert_contains "$out" "$pin" "the refusal must name the per-secondmate pin ($mode)"
    assert_absent "$CASE/cswap-runs" "a pinned seat refusal must not prepare a cswap profile ($mode)"
    assert_absent "$CASE/claude-checks" "a pinned seat refusal must not run a sign-in check ($mode)"
  done

  # An unpinned secondmate and an ordinary ship still accept explicit accounts.
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "other-pm" "other-pm" cswap:8
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "an unpinned secondmate must still accept an explicit account: $out"
  assert_equals "$(printf 'cswap:8\t%s\t' "$CASE/sessions/8")" "$out" \
    'an unpinned secondmate keeps today'\''s explicit account selection'

  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "" "andrew-pm" cswap:8
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "an ordinary worker must ignore a per-secondmate pin: $out"
  assert_equals "$(printf 'cswap:8\t%s\t' "$CASE/sessions/8")" "$out" \
    'a per-secondmate pin must not block an ordinary worker'\''s explicit account'

  # A malformed or broken per-secondmate pin still fails closed.
  rm -f "$CASE/cswap-runs" "$CASE/claude-checks"
  printf 'relative/bad\n' > "$pin"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:8
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "a malformed per-secondmate pin must still refuse an explicit account: $out"
  assert_contains "$out" "$pin" 'the malformed-pin refusal must name the pin file'
  assert_absent "$CASE/cswap-runs" 'a malformed pin must refuse before cswap preparation'

  rm -f "$pin"
  ln -s "$CASE/does-not-exist" "$pin"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:8
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "a broken-symlink per-secondmate pin must still refuse an explicit account: $out"
  assert_contains "$out" "$pin" 'the broken-symlink refusal must name the pin file'
  assert_absent "$CASE/cswap-runs" 'a broken symlink pin must refuse before cswap preparation'
  rm -f "$pin"

  # A home-wide config/claude-account pin refuses explicit accounts for ships and secondmates.
  printf '%s\n' "$CASE/login2" > "$HOME_DIR/config/claude-account"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "" demo cswap:8
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "a home-wide pin must refuse an explicit account for a worker: $out"
  assert_contains "$out" "$HOME_DIR/config/claude-account" 'the worker refusal must name config/claude-account'
  assert_absent "$CASE/cswap-runs" 'a home-wide pin must refuse before cswap preparation'

  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "other-pm" "other-pm" cswap:8
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "a home-wide pin must refuse an explicit account for a secondmate without its own pin: $out"
  assert_contains "$out" "$HOME_DIR/config/claude-account" 'the secondmate refusal must name config/claude-account'
  assert_absent "$CASE/cswap-runs" 'a home-wide pin must refuse before cswap preparation for secondmates'

  if [ "$(id -u)" -ne 0 ]; then
    rm -f "$HOME_DIR/config/claude-account"
    mkdir -p "$HOME_DIR/config/secondmate-accounts/locked"
    chmod 000 "$HOME_DIR/config/secondmate-accounts/locked"
    out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "locked" "locked" cswap:8
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    chmod 700 "$HOME_DIR/config/secondmate-accounts/locked"
    expect_code 1 "$rc" "an uninspectable pin directory must fail closed for an explicit account: $out"
    assert_absent "$CASE/cswap-runs" 'an uninspectable pin directory must refuse before cswap preparation'
  fi

  # A pin created during the cswap/sign-in wait must be caught on post-wait re-read.
  rm -f "$HOME_DIR/config/claude-account"
  local race_bin="$CASE/race-bin" race_pin="$HOME_DIR/config/secondmate-accounts/auth-race/claude-account"
  mkdir -p "$race_bin"
  cat > "$race_bin/claude" <<SH
#!/usr/bin/env bash
mkdir -p '$(dirname "$race_pin")'
printf '%s\n' '$CASE/login2' > '$race_pin'
exec '$FAKEBIN/claude' "\$@"
SH
  chmod +x "$race_bin/claude"
  out=$(HOME="$HOME_DIR/user-home" PATH="$race_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "auth-race" "auth-race" cswap:8
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "a pin created during explicit-account sign-in check must refuse on re-read: $out"
  assert_contains "$out" "$race_pin" 'the post-wait refusal must name the newly created pin'

  pass 'an explicit account refuses a per-secondmate or home-wide pinned seat while keeping unpinned seats working'
}

test_explicit_account_allows_agreeing_pin_and_refuses_mismatch() {
  local out rc mode pin link_pin copy_dir no_whoami_bin race_bin race_pin sm
  new_case explicit-agreeing-pin
  fm_test_cswap_accounts "$CASE" 1 1:10:10 2:100:100 8:0:0
  mkdir -p "$CASE/sessions/2" "$CASE/sessions/8" "$HOME_DIR/config/secondmate-accounts/andrew-pm" \
    "$HOME_DIR/user-home/.claude"
  printf '{}\n' > "$CASE/sessions/2/.credentials.json"
  printf '{}\n' > "$CASE/sessions/8/.credentials.json"
  printf '{}\n' > "$HOME_DIR/user-home/.claude/.credentials.json"
  pin="$HOME_DIR/config/secondmate-accounts/andrew-pm/claude-account"
  printf '%s\n' "$CASE/sessions/2" > "$pin"
  write_rules 'forbid 3' 'pool 8 2'

  # Per-secondmate pin matching cswap:2 must succeed with or without account-rules.
  for mode in rules absent; do
    if [ "$mode" = absent ]; then rm -f "$HOME_DIR/config/account-rules"; fi
    : > "$CASE/cswap-runs"
    out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    expect_code 0 "$rc" "an agreeing per-secondmate pin must allow cswap:2 ($mode): $out"
    assert_equals "$(printf 'cswap:2\t%s\t' "$CASE/sessions/2")" "$out" \
      "agreeing pin should select cswap:2 with its session root ($mode)"
    assert_equals "2" "$(cat "$CASE/cswap-runs")" \
      "agreeing pin should prepare cswap:2 once, not twice ($mode)"

    # A different explicit account on the same pinned seat still refuses without preparing cswap:8.
    rm -f "$CASE/cswap-runs"
    out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:8
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    expect_code 1 "$rc" "a disagreeing explicit account must refuse ($mode): $out"
    assert_contains "$out" "$pin" "the disagreeing refusal must name the pin ($mode)"
    assert_absent "$CASE/cswap-runs" "a disagreeing pin refusal must not prepare cswap:8 ($mode)"
  done

  # A symlink to the same session folder still agrees by folder identity.
  link_pin="$CASE/login2-link"
  ln -s "$CASE/sessions/2" "$link_pin"
  printf '%s\n' "$link_pin" > "$pin"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "a symlinked agreeing pin must allow cswap:2: $out"
  assert_equals "$(printf 'cswap:2\t%s\t' "$CASE/sessions/2")" "$out" \
    'a symlinked agreeing pin should select cswap:2'

  # A different folder carrying the same credential slot must still refuse (folder identity differs).
  copy_dir="$CASE/copy-of-2"
  mkdir -p "$copy_dir"
  printf '{}\n' > "$copy_dir/.credentials.json"
  printf '%s\n' "$copy_dir" > "$pin"
  local spoof_bin="$CASE/spoof-bin"
  mkdir -p "$spoof_bin"
  cat > "$spoof_bin/cswap" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = whoami ]; then
  printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":"2","verdict":"agree"}\n' "\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}"
  exit 0
fi
exec '$FAKEBIN/cswap' "\$@"
SH
  chmod +x "$spoof_bin/cswap"
  out=$(HOME="$HOME_DIR/user-home" PATH="$spoof_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "a non-cswap folder with copied slot-2 credentials must still refuse cswap:2: $out"
  assert_contains "$out" "$pin" 'different folder identity must name the pin on refusal'

  # Ordinary pin agrees with active login cswap:1 and refuses non-active cswap:2 without preparing it.
  printf 'ordinary\n' > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:1
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "an ordinary pin must agree with active default login cswap:1: $out"
  assert_equals "$(printf 'cswap:1\t\t')" "$out" 'ordinary pin matching active cswap:1 should return empty root'

  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "an ordinary pin must refuse non-active cswap:2: $out"
  assert_contains "$out" "$pin" 'ordinary mismatch must name the pin'
  assert_absent "$CASE/cswap-runs" 'ordinary mismatch must not prepare cswap:2'

  # Explicit session-dir pin agrees with active login cswap:1 via isolated session
  # profile resolution, while an explicit path pin to ~/.claude still refuses
  # without preparing cswap:1 (ordinary is the only valid default-login pin).
  mkdir -p "$CASE/sessions/1"
  printf '{}\n' > "$CASE/sessions/1/.credentials.json"
  printf '%s\n' "$CASE/sessions/1" > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:1
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "an agreeing session-dir pin must allow active login cswap:1: $out"
  assert_equals "$(printf 'cswap:1\t%s\t' "$CASE/sessions/1")" "$out" \
    'agreeing session-dir pin for active cswap:1 must stay on its isolated session root'

  printf '%s\n' "$HOME_DIR/user-home/.claude" > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:1
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "an explicit ~/.claude path pin must still refuse active default login cswap:1: $out"
  assert_contains "$out" "$pin" 'explicit default-dir refusal must name the pin'
  assert_absent "$CASE/cswap-runs" 'explicit default-dir refusal must not prepare cswap:1'

  # Home-wide config/claude-account pin behaves identically for workers.
  rm -f "$pin"
  printf '%s\n' "$CASE/sessions/2" > "$HOME_DIR/config/claude-account"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "" demo cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "an agreeing home-wide pin must allow cswap:2: $out"
  assert_equals "$(printf 'cswap:2\t%s\t' "$CASE/sessions/2")" "$out" \
    'agreeing home-wide pin should select cswap:2'
  rm -f "$HOME_DIR/config/claude-account"

  # Older cswap without whoami fails closed without preparing any profile, even
  # when .claude.json contains a matching email (guard refuses what it cannot prove).
  no_whoami_bin="$CASE/no-whoami-bin"
  mkdir -p "$no_whoami_bin"
  cat > "$no_whoami_bin/cswap" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = whoami ]; then exit 2; fi
exec '$FAKEBIN/cswap' "\$@"
SH
  chmod +x "$no_whoami_bin/cswap"
  printf '%s\n' "$CASE/sessions/2" > "$pin"
  printf '{"oauthAccount":{"emailAddress":"a2@example.test"}}\n' > "$CASE/sessions/2/.claude.json"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$no_whoami_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "unverified pin without whoami must refuse cswap:2 closed: $out"
  assert_contains "$out" "$pin" 'unverified refusal must name the pin'
  assert_absent "$CASE/cswap-runs" 'unverified refusal without whoami must not prepare cswap:2'

  # A different pinned directory carrying .claude.json with slot 2's email and
  # missing organization identity must refuse BEFORE any cswap run preparation.
  local other_email_dir="$CASE/other-email-dir"
  mkdir -p "$other_email_dir"
  printf '{}\n' > "$other_email_dir/.credentials.json"
  printf '{"oauthAccount":{"emailAddress":"a2@example.test"}}\n' > "$other_email_dir/.claude.json"
  printf '%s\n' "$other_email_dir" > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "a different directory with matching email in .claude.json must refuse cswap:2: $out"
  assert_contains "$out" "$pin" 'different-dir email mismatch must name the pin'
  assert_absent "$CASE/cswap-runs" 'different-dir refusal must not prepare cswap:2'

  # activeAccountNumber: null in cswap list --json must not collapse tab fields:
  # - ordinary pin + cswap:1 must refuse with ZERO cswap run preparation;
  # - agreeing directory pin ($CASE/sessions/1) + cswap:1 must still succeed.
  local null_active_bin="$CASE/null-active-bin"
  mkdir -p "$null_active_bin" "$CASE/sessions/1"
  printf '{}\n' > "$CASE/sessions/1/.credentials.json"
  cat > "$null_active_bin/cswap" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = list ] && [ "\${2:-}" = --json ]; then
  printf '{"schemaVersion":1,"activeAccountNumber":null,"accounts":[{"number":1,"email":"a1@example.test","organizationUuid":"org-1","isOrganization":true,"active":false,"usageStatus":"ok"},{"number":2,"email":"a2@example.test","organizationUuid":"org-2","isOrganization":true,"active":false,"usageStatus":"ok"}]}\n'
  exit 0
fi
if [ "\${1:-}" = run ] && [ "\${2:-}" = 1 ]; then
  printf '1\n' >> '$CASE/cswap-runs'
  shift 2
  while [ "\$#" -gt 0 ]; do
    case "\$1" in
      --share-history) shift ;;
      --) shift; break ;;
      *) break ;;
    esac
  done
  CLAUDE_CONFIG_DIR='$CASE/sessions/1' exec claude "\$@"
fi
exec '$FAKEBIN/cswap' "\$@"
SH
  chmod +x "$null_active_bin/cswap"
  printf 'ordinary\n' > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$null_active_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:1
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "activeAccountNumber:null with ordinary pin must refuse cswap:1: $out"
  assert_contains "$out" "$pin" 'null-active ordinary refusal must name the pin'
  assert_absent "$CASE/cswap-runs" 'null-active ordinary refusal must not prepare cswap:1'

  printf '%s\n' "$CASE/sessions/1" > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$null_active_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:1
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "activeAccountNumber:null with agreeing directory pin must allow cswap:1: $out"
  assert_equals "$(printf 'cswap:1\t%s\t' "$CASE/sessions/1")" "$out" \
    'null-active agreeing directory pin should keep cswap:1'

  # whoami with credentialSlot:null must not shift fields:
  # - agreeing org UUID + email accepts;
  # - missing org UUID when target slot carries organizationUuid refuses without preparation.
  local null_slot_bin="$CASE/null-slot-bin"
  mkdir -p "$null_slot_bin"
  cat > "$null_slot_bin/cswap" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = list ] && [ "\${2:-}" = --json ]; then
  printf '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"email":"a1@example.test","active":true,"usageStatus":"ok"},{"number":2,"email":"a2@example.test","organizationUuid":"org-2","isOrganization":true,"active":false,"usageStatus":"ok"}]}\n'
  exit 0
fi
if [ "\${1:-}" = whoami ] && [ "\${2:-}" = --json ]; then
  if [ -f '$CASE/whoami-missing-org' ]; then
    printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":null,"configEmail":"a2@example.test","configOrgUuid":null,"verdict":"agree"}\n' "\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}"
  else
    printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":null,"configEmail":"a2@example.test","configOrgUuid":"org-2","verdict":"agree"}\n' "\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}"
  fi
  exit 0
fi
exec '$FAKEBIN/cswap' "\$@"
SH
  chmod +x "$null_slot_bin/cswap"
  printf '%s\n' "$CASE/sessions/2" > "$pin"
  rm -f "$CASE/whoami-missing-org" "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$null_slot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "whoami with empty credentialSlot and matching email+org must allow agreeing pin: $out"

  : > "$CASE/whoami-missing-org"
  printf '%s\n' "$other_email_dir" > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$null_slot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "whoami with matching email but missing org UUID must refuse cswap:2: $out"
  assert_contains "$out" "$pin" 'missing-org refusal must name the pin'
  assert_absent "$CASE/cswap-runs" 'missing-org refusal must not prepare cswap:2'
  rm -f "$CASE/whoami-missing-org"

  # Control characters in valid JSON identity/verdict fields (e.g. "org-\n2",
  # "a\ngree", "a2@example.test\r") must refuse closed without preparing any
  # cswap profile, never strip control characters into a valid match.
  local ctrl_bin="$CASE/ctrl-char-bin"
  mkdir -p "$ctrl_bin"
  cat > "$ctrl_bin/cswap" <<SH
#!/usr/bin/env bash
case "\${1:-}" in
  list)
    if [ -f '$CASE/ctrl-list-org' ]; then
      printf '%s\n' '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"email":"a1@example.test","active":true,"usageStatus":"ok"},{"number":2,"email":"a2@example.test","organizationUuid":"org-\\n2","isOrganization":true,"active":false,"usageStatus":"ok"}]}'
    elif [ -f '$CASE/ctrl-list-email' ]; then
      printf '%s\n' '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"email":"a1@example.test","active":true,"usageStatus":"ok"},{"number":2,"email":"a2@example.test\\r","active":false,"usageStatus":"ok"}]}'
    else
      printf '%s\n' '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"email":"a1@example.test","active":true,"usageStatus":"ok"},{"number":2,"email":"a2@example.test","organizationUuid":"org-2","isOrganization":true,"active":false,"usageStatus":"ok"}]}'
    fi
    exit 0
    ;;
  whoami)
    dir="\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}"
    if [ -f '$CASE/ctrl-whoami-verdict' ]; then
      printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":"2","verdict":"%s"}\n' "\$dir" 'a\\ngree'
    elif [ -f '$CASE/ctrl-whoami-org' ]; then
      printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":null,"configEmail":"a2@example.test","configOrgUuid":"%s","verdict":"agree"}\n' "\$dir" 'org-\\n2'
    else
      printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":null,"configEmail":"a2@example.test","configOrgUuid":"org-2","verdict":"agree"}\n' "\$dir"
    fi
    exit 0
    ;;
esac
exec '$FAKEBIN/cswap' "\$@"
SH
  chmod +x "$ctrl_bin/cswap"
  printf '%s\n' "$CASE/sessions/2" > "$pin"
  local ctrl_case
  for ctrl_case in ctrl-list-org ctrl-list-email ctrl-whoami-verdict ctrl-whoami-org; do
    rm -f "$CASE/ctrl-list-org" "$CASE/ctrl-list-email" "$CASE/ctrl-whoami-verdict" "$CASE/ctrl-whoami-org" "$CASE/cswap-runs"
    : > "$CASE/$ctrl_case"
    # Verify the fixture itself emits syntactically valid JSON with escaped control chars.
    "$ctrl_bin/cswap" list --json | jq empty || fail "control character case $ctrl_case emitted invalid list JSON"
    CLAUDE_CONFIG_DIR="$CASE/sessions/2" "$ctrl_bin/cswap" whoami --json | jq empty || fail "control character case $ctrl_case emitted invalid whoami JSON"
    out=$(HOME="$HOME_DIR/user-home" PATH="$ctrl_bin:$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    expect_code 1 "$rc" "control character case $ctrl_case must refuse closed: $out"
    assert_contains "$out" "$pin" "control character case $ctrl_case must name the pin"
    assert_absent "$CASE/cswap-runs" "control character case $ctrl_case must not prepare cswap:2"
  done
  rm -f "$CASE/ctrl-list-org" "$CASE/ctrl-list-email" "$CASE/ctrl-whoami-verdict" "$CASE/ctrl-whoami-org"

  # Post-wait race: an agreeing pin created during sign-in check must succeed.
  rm -f "$pin"
  race_bin="$CASE/agree-race-bin"
  race_pin="$HOME_DIR/config/secondmate-accounts/agree-race/claude-account"
  mkdir -p "$race_bin"
  cat > "$race_bin/claude" <<SH
#!/usr/bin/env bash
mkdir -p '$(dirname "$race_pin")'
printf '%s\n' '$CASE/sessions/8' > '$race_pin'
exec '$FAKEBIN/claude' "\$@"
SH
  chmod +x "$race_bin/claude"
  out=$(HOME="$HOME_DIR/user-home" PATH="$race_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "agree-race" "agree-race" cswap:8
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "an agreeing pin created during sign-in wait must succeed: $out"
  assert_equals "$(printf 'cswap:8\t%s\t' "$CASE/sessions/8")" "$out" \
    'post-wait agreeing pin should keep cswap:8'

  # End-to-end fm-spawn.sh with stored account_override matching per-secondmate pin.
  printf '%s\n' "$CASE/sessions/2" > "$pin"
  sm="$CASE/homes/andrew-pm"
  make_rules_secondmate_home "$sm" andrew-pm
  printf 'account_override=cswap:2\n' > "$HOME_DIR/state/andrew-pm.meta"
  out=$(HOME="$HOME_DIR/user-home" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" andrew-pm "$sm" --secondmate 2>&1); rc=$?
  expect_code 0 "$rc" "fm-spawn with agreeing per-secondmate pin and stored account_override must succeed: $out"
  assert_contains "$out" "account=cswap:2" "fm-spawn should launch on cswap:2"

  # Real-shaped ~/.claude-swap-backup/sessions/2-andrew.a.pain_googlemail.com pin:
  # rotated OAuth token (offline whoami verdict=unverified, credentialSlot=null,
  # matching configEmail) AND activeAccountNumber=2 must succeed in both modern
  # (--prepare-only) and legacy cswap modes, while non-cswap folders, missing
  # org UUID, duplicate emails, bad verdicts, sentinel-echoing cswap, and forbid
  # rules all refuse closed before preparing any profile.
  local real_sess2="$CASE/.claude-swap-backup/sessions/2-andrew.a.pain_googlemail.com"
  local rot_bin="$CASE/rotated-cswap-bin" rot_mode
  mkdir -p "$real_sess2" "$rot_bin"
  printf '{}\n' > "$real_sess2/.credentials.json"
  cat > "$rot_bin/cswap" <<SH
#!/usr/bin/env bash
case "\${1:-}" in
  list)
    if [ -f '$CASE/rot-org' ]; then
      printf '{"schemaVersion":1,"activeAccountNumber":2,"accounts":[{"number":1,"email":"a1@example.test","active":false,"usageStatus":"ok"},{"number":2,"email":"andrew.a.pain@googlemail.com","organizationUuid":"org-2","isOrganization":true,"active":true,"usageStatus":"ok"}]}\n'
    elif [ -f '$CASE/rot-dup-email' ]; then
      printf '{"schemaVersion":1,"activeAccountNumber":2,"accounts":[{"number":1,"email":"andrew.a.pain@googlemail.com","active":false,"usageStatus":"ok"},{"number":2,"email":"andrew.a.pain@googlemail.com","active":true,"usageStatus":"ok"}]}\n'
    else
      printf '{"schemaVersion":1,"activeAccountNumber":2,"accounts":[{"number":1,"email":"a1@example.test","active":false,"usageStatus":"ok"},{"number":2,"email":"andrew.a.pain@googlemail.com","organizationUuid":"","isOrganization":false,"active":true,"usageStatus":"ok"}]}\n'
    fi
    exit 0
    ;;
  whoami)
    dir="\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}"
    verdict='unverified'
    slot='null'
    org='null'
    [ ! -f '$CASE/rot-whoami-verdict' ] || verdict=\$(cat '$CASE/rot-whoami-verdict')
    [ ! -f '$CASE/rot-whoami-slot' ] || slot=\$(cat '$CASE/rot-whoami-slot')
    [ ! -f '$CASE/rot-whoami-org' ] || org=\$(cat '$CASE/rot-whoami-org')
    printf '{"schemaVersion":1,"configDir":"%s","credentialPresent":true,"credentialSlot":%s,"configEmail":"andrew.a.pain@googlemail.com","configOrgUuid":%s,"verdict":"%s"}\n' \
      "\$dir" "\$slot" "\$org" "\$verdict"
    [ "\$verdict" = disagree ] && exit 1
    exit 0
    ;;
  run)
    if [ "\${2:-}" = --help ]; then
      if [ -f '$CASE/rot-modern' ]; then
        printf 'usage: cswap run account\n  --prepare-only --json\n'
      else
        echo 'usage: cswap run account --share-history'
      fi
      exit 0
    fi
    num=\$2
    printf '%s\n' "\$num" >> '$CASE/cswap-runs'
    if [ -f '$CASE/rot-echo-sentinel' ]; then
      if [ -f '$CASE/rot-modern' ]; then
        jq -cn --arg root "\${CLAUDE_CONFIG_DIR:-}" --argjson num "\$num" '{schemaVersion:1,accountNumber:\$num,configDir:\$root}'
        exit 0
      fi
      shift 2; [ "\${1:-}" = --share-history ] && shift; [ "\${1:-}" = -- ] && shift
      exec claude "\$@"
    fi
    if [ -f '$CASE/rot-modern' ]; then
      [ "\${4:-}" = --prepare-only ] && [ "\${5:-}" = --json ] || exit 2
      if [ "\$num" = 2 ] && [ -z "\${CLAUDE_CONFIG_DIR:-}" ]; then
        root=''
      else
        root='$real_sess2'
      fi
      jq -cn --arg root "\$root" --argjson num "\$num" '{schemaVersion:1,accountNumber:\$num,configDir:\$root}'
      exit 0
    fi
    shift 2; [ "\${1:-}" = --share-history ] && shift; [ "\${1:-}" = -- ] && shift
    if [ "\$num" = 2 ] && [ -z "\${CLAUDE_CONFIG_DIR:-}" ]; then
      exec claude "\$@"
    fi
    CLAUDE_CONFIG_DIR='$real_sess2' exec claude "\$@"
    ;;
esac
exit 2
SH
  chmod +x "$rot_bin/cswap"
  printf '%s\n' "$real_sess2" > "$pin"
  for rot_mode in modern legacy; do
    rm -f "$CASE/rot-modern" "$CASE/rot-org" "$CASE/rot-dup-email" \
      "$CASE/rot-whoami-verdict" "$CASE/rot-whoami-slot" "$CASE/rot-whoami-org" \
      "$CASE/rot-echo-sentinel" "$CASE/cswap-runs"
    [ "$rot_mode" != modern ] || : > "$CASE/rot-modern"
    out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    expect_code 0 "$rc" "active+rotated session pin must succeed ($rot_mode): $out"
    assert_equals "$(printf 'cswap:2\t%s\t' "$real_sess2")" "$out" \
      "active+rotated session pin must select the pinned session root ($rot_mode)"
    assert_equals "2" "$(cat "$CASE/cswap-runs")" \
      "active+rotated session pin should prepare cswap:2 once ($rot_mode)"

    # Echoing the sentinel CLAUDE_CONFIG_DIR must fail closed.
    : > "$CASE/rot-echo-sentinel"
    out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    expect_code 1 "$rc" "sentinel-echoing cswap must fail closed ($rot_mode): $out"
    assert_contains "$out" "sentinel CLAUDE_CONFIG_DIR" "sentinel refusal should explain the fault ($rot_mode)"
    rm -f "$CASE/rot-echo-sentinel"
  done

  # Non-cswap directory with matching email and unverified verdict refuses with ZERO cswap run.
  : > "$CASE/rot-modern"
  printf '%s\n' "$other_email_dir" > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "non-cswap folder with unverified matching email must refuse: $out"
  assert_contains "$out" "$pin" 'non-cswap unverified refusal must name the pin'
  assert_absent "$CASE/cswap-runs" 'non-cswap unverified refusal must not prepare cswap:2'

  # Symlink inside sessions/2-spoof pointing to non-cswap dir also refuses with ZERO cswap run.
  local spoof_sess="$CASE/.claude-swap-backup/sessions/2-spoof"
  ln -s "$other_email_dir" "$spoof_sess"
  printf '%s\n' "$spoof_sess" > "$pin"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "symlink in sessions/2-* targeting non-cswap dir must refuse: $out"
  assert_absent "$CASE/cswap-runs" 'spoofed symlink refusal must not prepare cswap:2'

  # Org account with missing org UUID under unverified refuses; matching org UUID succeeds.
  printf '%s\n' "$real_sess2" > "$pin"
  : > "$CASE/rot-org"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "org account with missing configOrgUuid under unverified must refuse: $out"
  assert_absent "$CASE/cswap-runs" 'missing org under unverified must not prepare cswap:2'
  printf '"org-2"\n' > "$CASE/rot-whoami-org"
  out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 0 "$rc" "org account with matching configOrgUuid under unverified must succeed: $out"
  rm -f "$CASE/rot-org" "$CASE/rot-whoami-org"

  # Duplicate-email non-org slots under unverified refuse with ZERO cswap run.
  : > "$CASE/rot-dup-email"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "duplicate-email non-org slot under unverified must refuse: $out"
  assert_absent "$CASE/cswap-runs" 'duplicate-email refusal must not prepare cswap:2'
  rm -f "$CASE/rot-dup-email"

  # Disagree, keychain_unreadable, and non-empty credentialSlot under unverified refuse closed.
  local bad_v
  for bad_v in disagree keychain_unreadable credential_missing api_key; do
    printf '%s\n' "$bad_v" > "$CASE/rot-whoami-verdict"
    rm -f "$CASE/cswap-runs"
    out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
      . "$1/bin/fm-worker-account-lib.sh"
      fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
    ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
    expect_code 1 "$rc" "whoami verdict $bad_v must refuse closed: $out"
    assert_absent "$CASE/cswap-runs" "verdict $bad_v must not prepare cswap:2"
  done
  rm -f "$CASE/rot-whoami-verdict"
  printf '"2"\n' > "$CASE/rot-whoami-slot"
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "unverified verdict with non-empty credentialSlot must refuse closed: $out"
  assert_absent "$CASE/cswap-runs" 'malformed unverified slot must not prepare cswap:2'
  rm -f "$CASE/rot-whoami-slot"

  # forbid 2 still refuses an agreeing active+rotated pin with ZERO cswap run.
  write_rules 'forbid 2'
  rm -f "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_select claude "$2/config" "" claude "" "andrew-pm" "andrew-pm" cswap:2
  ' _ "$ROOT_DIR" "$HOME_DIR" 2>&1); rc=$?
  expect_code 1 "$rc" "forbid 2 must still refuse an agreeing active+rotated pin: $out"
  assert_contains "$out" "config/account-rules forbids cswap account 2" 'forbid refusal should name account 2'
  assert_absent "$CASE/cswap-runs" 'forbid refusal must not prepare cswap:2'
  rm -f "$HOME_DIR/config/account-rules"

  # End-to-end fm-spawn.sh + synthetic pane execution for active=2 + rotated session pin:
  # the launched Claude worker must actually run under the pinned session store, not ~/.claude.
  rm -f "$CASE/rot-modern" "$CASE/claude-worker" "$HOME_DIR/state/andrew-pm.meta" "$FAKEBIN/.spawn-window"
  printf 'account_override=cswap:2\n' > "$HOME_DIR/state/andrew-pm.meta"
  out=$(HOME="$HOME_DIR/user-home" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$rot_bin:$FAKEBIN" andrew-pm "$sm" --secondmate 2>&1); rc=$?
  expect_code 0 "$rc" "fm-spawn with active+rotated session pin must succeed: $out"
  assert_contains "$out" "account=cswap:2" 'fm-spawn should report cswap:2'
  env -i HOME="$HOME_DIR/user-home" PATH="$rot_bin:$FAKEBIN:$PATH" TERM=xterm \
    bash -c "$(cat "$CASE/launch.log")" || fail "active+rotated recorded launch failed in synthetic pane"
  assert_grep "CLAUDE_CONFIG_DIR=$real_sess2" "$CASE/claude-worker" \
    "when activeAccountNumber=2, the launched worker must still run under the pinned session dir, not ~/.claude"

  pass 'an agreeing pin allows its matching explicit cswap account across all checks while mismatches still refuse'
}

test_modern_preparation_uses_selected_root_and_default() {
  local out rc id=modern-profile
  new_case modern-profile
  fm_test_cswap_accounts "$CASE" 1 1:90:90 4:0:0
  write_rules 'project demo 4'
  modern_cswap
  out=$(spawn_ship "$id" 2>&1); rc=$?
  expect_code 0 "$rc" "explicit profile preparation should spawn: $out"
  assert_contains "$out" 'account=cswap:4' 'modern API selects account 4'
  assert_absent "$CASE/legacy-attempts" 'advertised API must never use PATH interception'
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '. "$1/bin/fm-worker-account-lib.sh"; fm_account_rules_profile 1 claude' _ "$ROOT_DIR"); rc=$?
  expect_code 0 "$rc" 'default login preparation succeeds'
  [ -z "$out" ] || fail 'default login must return an empty root'
  : > "$CASE/help-stderr"
  out=$(HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" bash -c '. "$1/bin/fm-worker-account-lib.sh"; fm_account_rules_profile 4 claude' _ "$ROOT_DIR"); rc=$?
  expect_code 0 "$rc" 'readable help on stderr still advertises preparation'
  assert_equals "$CASE/sessions/4" "$out" 'stderr capability help selects the modern root'
  assert_absent "$CASE/legacy-attempts" 'stderr help must never trigger interception'
  pass 'modern preparation selects its explicit root and preserves the default login'
}

test_modern_failures_do_not_fall_back_or_launch() {
  local out rc mode id
  for mode in api-refused api-malformed signed-out-4 help-failed help-empty help-invalid; do
    id="modern-$mode"
    new_case "$id"
    fm_test_cswap_accounts "$CASE" 1 1:90:90 4:0:0
    write_rules 'project demo 4' 'pool 4'
    modern_cswap
    : > "$CASE/$mode"
    out=$(spawn_ship "$id" 2>&1); rc=$?
    [ "$rc" -ne 0 ] || fail "modern $mode must refuse"
    assert_absent "$CASE/legacy-attempts" 'a modern failure must not try the legacy probe'
    assert_absent "$HOME_DIR/state/$id.meta" 'a failed account must not publish a seat'
    [ ! -s "$CASE/launch.log" ] || fail 'failed login must not start a worker'
  done
  pass 'modern refusal, malformed response, signed-out profile and unreadable help fail closed without legacy fallback'
}

test_a_stale_stored_login_is_not_treated_as_signed_in() {
  local out rc sm
  new_case stale-stored
  fm_test_cswap_accounts "$CASE" 1 4:0:0 5:10:20
  python3 - "$CASE/cswap-list.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
for a in data["accounts"]:
    if a["number"] == 4:
        a["usageStatus"] = "stored_credential_stale"
        a["lastGoodUsage"] = a.pop("usage")
json.dump(data, open(path, "w"))
PY
  mkdir -p "$HOME_DIR/user-home/.claude-swap-backup/sessions/4-a4_example.test"
  : > "$HOME_DIR/user-home/.claude-swap-backup/sessions/.4-a4_example.test.cswap-stale-credentials"
  write_rules 'project demo 4 5'
  sm="$CASE/homes/demo"
  make_rules_secondmate_home "$sm" demo
  out=$(spawn_rules_secondmate demo "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "a stale stored login should fall back without a shell: $out"
  assert_contains "$out" 'account=cswap:5' 'fallback must skip the login cswap would refuse after stop'
  assert_no_grep '^4$' "$CASE/cswap-runs" "a stale stored login must not be prepared through cswap"
  pass 'a stale stored login is not treated as signed in even when cswap run reuses a live session'
}

test_a_signin_refusal_tries_the_next_allowed_login_with_room() {
  local out rc id=rules-signin
  new_case signin
  fm_test_cswap_accounts "$CASE" 1 1:90:90 4:0:0 5:10:20 6:1:1 7:100:100
  write_rules 'forbid 6' 'project demo 4 5 6 7'
  # Model cswap refusing before it invokes the Claude profile probe.
  perl -0pi -e 's/num=\$2/num=\$2\n    [ "\$num" != 4 ] || { echo "sign-in refused" >\&2; exit 1; }/' "$FAKEBIN/cswap"
  out=$(spawn_ship "$id" 2>&1); rc=$?
  expect_code 0 "$rc" "a refused login should fall back without a shell: $out"
  assert_contains "$out" 'account=cswap:5' 'fallback must respect project and forbid rules plus room'
  run_pane
  assert_grep "CLAUDE_CONFIG_DIR=$CASE/sessions/5" "$CASE/claude-worker" 'fallback worker actually uses the selected login'
  # Orca's cold restore re-enters through the login-shell snippet, not spawn.
  HOME="$HOME_DIR/user-home" bash -c '. "$0/bin/fm-worker-account-lib.sh"; fm_worker_account_orca_pin_write "$1" "$2" "$3" "$4"' \
    "$ROOT_DIR" "$WT" "$CASE/sessions/4" "$HOME_DIR/config" "$PROJ" || fail 'write restore context'
  cat > "$CASE/editor with spaces.py" <<'PY'
import pathlib, sys
assert sys.argv[1] == '--proof'
pathlib.Path(sys.argv[2]).write_bytes(b'real editor delegated\n')
PY
  # shellcheck disable=SC2016 # The restored login shell expands its own args.
  ( cd "$WT" && env -i HOME="$HOME_DIR/user-home" PATH="$FAKEBIN:$PATH" \
    EDITOR="python3 '$CASE/editor with spaces.py' --proof" \
    ORCA_TERMINAL_HANDLE=term-restored ORCA_WORKTREE_ID="wt::$WT" \
    bash -c '. "$1/bin/fm-orca-claude-pin.sh"; claude --resume same-session' _ "$ROOT_DIR" ) \
    || fail 'cold restore should fall back before executing Claude'
  assert_grep "CLAUDE_CONFIG_DIR=$CASE/sessions/5" "$CASE/claude-worker" 'cold restore uses allowed login with room'
  local editor visual directory real_editor
  editor=$(awk -F= '$1 == "EDITOR" {print $2}' "$CASE/claude-worker")
  visual=$(awk -F= '$1 == "VISUAL" {print $2}' "$CASE/claude-worker")
  directory=$(awk -F= '$1 == "FM_CLAUDE_DRAFT_DIR" {print $2}' "$CASE/claude-worker")
  [ -x "$editor" ] || fail 'cold restore must install an executable editor bridge'
  assert_equals "$editor" "$visual" 'both Claude editor selectors must use the bridge'
  [ -d "$directory" ] || fail 'cold restore must create its draft request directory'
  real_editor=$(awk 'sub(/^FM_CLAUDE_REAL_EDITOR=/, "") {print}' "$CASE/claude-worker")
  FM_CLAUDE_DRAFT_DIR="$directory" FM_CLAUDE_REAL_EDITOR="$real_editor" \
    "$editor" "$CASE/editor text" || fail 'restored wrapper must delegate to the real editor'
  assert_equals 'real editor delegated' "$(< "$CASE/editor text")" 'real editor receives its flags and exact filename'
  local published nonce
  published=$(HOME="$HOME_DIR/user-home" bash -c '
    . "$1/bin/fm-worker-account-lib.sh"
    fm_worker_account_orca_pin_draft "$2"
  ' _ "$ROOT_DIR" "$WT") || fail 'restore must publish the bridge directory for owner control'
  assert_equals "$directory" "$published" 'controller discovery must follow the restored launch, not stale metadata'
  printf 'cold restore draft  \nsecond line' > "$CASE/editor text"
  cp "$CASE/editor text" "$CASE/editor-expected"
  nonce=$(python3 "$ROOT_DIR/bin/fm-claude-draft.py" prepare "$published" take "$CASE/restored-backup") || fail 'prepare restored controller request'
  FM_CLAUDE_DRAFT_DIR="$directory" FM_CLAUDE_REAL_EDITOR="$real_editor" \
    "$editor" "$CASE/editor text" || fail 'consume restored controller request'
  python3 "$ROOT_DIR/bin/fm-claude-draft.py" wait "$published" "$nonce" || fail 'acknowledge restored controller request'
  cmp -s "$CASE/editor-expected" "$CASE/restored-backup" || fail 'controller path must preserve the exact restored draft'
  [ ! -s "$CASE/editor text" ] || fail 'restored request must consume the draft rather than delegate'
  python3 - "$CASE/sessions/5/.claude.json" "$WT" <<'PY' || fail 'restore must trust only its own workspace'
import json, sys
projects = json.load(open(sys.argv[1]))['projects']
assert projects[sys.argv[2]]['hasTrustDialogAccepted'] is True
PY
  pass 'a sign-in refusal tries the next allowed login with room, including cold restore'
}

test_rules_pick_the_least_used_allowed_account_and_never_a_forbidden_one() {
  local out rc id=rules-pick
  new_case pick
  # Account 3 is the least used, so only the rule keeps it out.
  fm_test_cswap_accounts "$CASE" 1 1:10:40 2:5:30 3:0:0 4:2:16
  write_rules '# John owns this file' 'forbid 3'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a spawn under valid rules should succeed: $out"
  assert_contains "$out" "account=cswap:4" "the spawn should report the least-used allowed account"
  assert_grep "account=cswap:4" "$HOME_DIR/state/$id.meta" "the task record should carry the chosen account"
  assert_no_grep '^3$' "$CASE/cswap-runs" "a forbidden account must never be prepared through cswap"
  run_pane
  assert_grep "CLAUDE_CONFIG_DIR=$CASE/sessions/4" "$CASE/claude-worker" \
    "the worker should run in account 4's own cswap profile"
  assert_absent "$CASE/cswap-global-switches" "selection must never switch the global login"
  [ "$(switch_lines)" = 1 ] || fail "one pick should write exactly one report line: $(cat "$HOME_DIR/data/account-switches.log" 2>/dev/null)"
  assert_grep "task=$id from=none to=cswap:4" "$HOME_DIR/data/account-switches.log" \
    "the report line should name the task and both accounts"
  pass "rules pick the least-used allowed account, skip a forbidden one, and report the pick"
}

# Claude meets every --add-dir its profile has never trusted on an "Adding a new
# directory" dialog firstmate cannot answer, so each directory the launch grants
# must be trusted in the store of the profile that launch runs on - here the
# chosen account's cswap profile - and not in the default login's store.
test_a_cswap_launch_trusts_every_added_dir_on_its_own_profile() {
  local out rc id=rules-adddir dirs
  new_case adddir
  fm_test_cswap_accounts "$CASE" 1 1:50:50 4:0:0
  write_rules 'forbid 3'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a spawn under valid rules should succeed: $out"
  assert_contains "$out" "account=cswap:4" "the spawn should launch on account 4"
  dirs=$(python3 -c 'import shlex, sys
a = shlex.split(sys.stdin.read())
print("\n".join(a[i + 1] for i, x in enumerate(a) if x == "--add-dir"))' < "$CASE/launch.log")
  [ "$(printf '%s\n' "$dirs" | grep -c .)" = 4 ] || fail "the launch should grant four task-channel dirs: $dirs"
  python3 - "$CASE/sessions/4/.claude.json" "$HOME_DIR/user-home/.claude.json" "$dirs" <<'PY' || fail "the added dirs were not trusted on the launch's own profile"
import json, os, sys
store, default, dirs = sys.argv[1], sys.argv[2], sys.argv[3].split("\n")
projects = json.load(open(store)).get("projects", {})
missing = [d for d in dirs if projects.get(d, {}).get("hasTrustDialogAccepted") is not True]
assert not missing, f"untrusted in {store}: {missing}"
if os.path.exists(default):
    leaked = [d for d in dirs if d in json.load(open(default)).get("projects", {})]
    assert not leaked, f"leaked into the default store: {leaked}"
PY
  pass "a cswap launch trusts every --add-dir it grants on that account's own profile"
}

test_a_project_rule_puts_its_accounts_first() {
  local out rc
  new_case project bb-signal-prototype
  fm_test_cswap_accounts "$CASE" 1 1:0:1 2:0:2 4:3:30 5:1:20
  write_rules 'forbid 3' 'project bb-signal-prototype 5 4' 'project other 1'
  out=$(spawn_ship rules-project); rc=$?
  expect_code 0 "$rc" "a project-scoped spawn should succeed: $out"
  assert_contains "$out" "account=cswap:5" "the project's own accounts should win over less-used others"

  new_case project-case BB-Signal-Prototype
  fm_test_cswap_accounts "$CASE" 1 1:0:1 4:3:30 5:1:20
  write_rules 'project bb-signal-prototype 5 4'
  out=$(spawn_ship rules-project-case); rc=$?
  expect_code 0 "$rc" "a project whose directory differs in case should succeed: $out"
  assert_contains "$out" "account=cswap:5" "the project rule should match its directory without regard to case"
  pass "a project rule puts that project's accounts first"
}

test_the_per_home_claude_setting_is_refused_under_rules() {
  local out rc id=rules-pin
  new_case pin
  fm_test_cswap_accounts "$CASE" 1 1:0:0 2:0:0
  write_rules 'forbid 2'
  printf 'ordinary\n' > "$HOME_DIR/config/claude-account"
  out=$(spawn_ship "$id" 2>&1); rc=$?
  expect_code 1 "$rc" "rules plus a per-home Claude setting should refuse: $out"
  assert_refused_before_launch "$id" "$out" "config/account-rules replaces the per-home Claude account setting"
  pass "the per-home Claude account setting is refused, not used, when rules exist"
}

test_rules_apply_without_terminal_approval() {
  local out rc
  new_case no-approval
  fm_test_cswap_accounts "$CASE" 1 1:20:20 2:0:0 3:10:10
  write_rules 'forbid 3'
  # A stale artifact from the removed mechanism must have no authority.
  printf 'obsolete-fingerprint\n' > "$HOME_DIR/config/account-rules.approved"
  printf 'forbid 2\n' > "$HOME_DIR/config/account-rules"
  out=$(spawn_ship rules-edited 2>&1); rc=$?
  expect_code 0 "$rc" "edited valid rules apply without a terminal: $out"
  assert_contains "$out" "account=cswap:3" "the edited rules, not the artifact, choose the account"
  run_pane
  assert_grep "CLAUDE_CONFIG_DIR=$CASE/sessions/3" "$CASE/claude-worker" "the actual launch also traverses cswap with shared history"
  assert_grep 'EDITOR=/tmp/fm-rules-edited/claude-editor.' "$CASE/claude-worker" "the editor is inline on the executed launch, not only in the caller environment"
  local editor directory
  editor=$(awk -F= '$1 == "EDITOR" {print $2}' "$CASE/claude-worker")
  directory=$(awk -F= '$1 == "FM_CLAUDE_DRAFT_DIR" {print $2}' "$CASE/claude-worker")
  [ -x "$editor" ] || fail "the inline editor must be an absolute executable"
  # Model Claude's space-splitting editor parser: only argv[0] is executable.
  printf 'exact editor launch proof  \nsecond line' > "$CASE/editor-text"
  local nonce
  nonce=$(python3 "$ROOT_DIR/bin/fm-claude-draft.py" prepare "$directory" take "$CASE/editor-backup") || fail "prepare bridge request"
  FM_CLAUDE_DRAFT_DIR="$directory" "$editor" "$CASE/editor-text" || fail "Claude-style editor launch"
  python3 "$ROOT_DIR/bin/fm-claude-draft.py" wait "$directory" "$nonce" || fail "inline bridge acknowledgement"
  [ ! -s "$CASE/editor-text" ] || fail "inline bridge did not consume the request"
  assert_grep 'exact editor launch proof  ' "$CASE/editor-backup" "inline editor preserved whitespace"
  out=$(FM_HOME="$HOME_DIR" perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' \
    "$ROOT_DIR/bin/fm-account-rules.sh" status </dev/null 2>&1); rc=$?
  expect_code 0 "$rc" "status validates without a terminal: $out"
  assert_contains "$out" 'valid: applies' "status reports validation instead of approval"
  mv "$HOME_DIR/config/account-rules" "$CASE/retired-rules"
  out=$(spawn_ship rules-retired 2>&1); rc=$?
  expect_code 0 "$rc" "obsolete approval does not prevent retiring rules: $out"
  pass "valid edits apply immediately and obsolete approval artifacts are ignored"
}

test_malformed_rules_refuse() {
  local out rc id=rules-bad
  new_case malformed
  fm_test_cswap_accounts "$CASE" 1 1:0:0
  write_rules 'forbid 3'
  printf 'forbid three\n' > "$HOME_DIR/config/account-rules"
  out=$(FM_HOME="$HOME_DIR" "$ROOT_DIR/bin/fm-account-rules.sh" status 2>&1); rc=$?
  expect_code 1 "$rc" "status should refuse a malformed rules file: $out"
  assert_contains "$out" "line 1 is not" "the refusal should name the bad line"
  pass "a malformed rules file is refused with its line"
}

test_no_headroom_refuses_and_unmeasured_ranks_last() {
  local out rc id=rules-full
  new_case headroom
  fm_test_cswap_accounts "$CASE" 1 1:100:40 2:20:100 3:0:0
  write_rules 'forbid 3'
  out=$(spawn_ship "$id" 2>&1); rc=$?
  expect_code 1 "$rc" "every allowed account at its limit should refuse: $out"
  assert_refused_before_launch "$id" "$out" "allows no cswap account with headroom"

  fm_test_cswap_accounts "$CASE" 1 1:100:40 2:error 4:80:90
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a measured account with headroom should launch: $out"
  assert_contains "$out" "account=cswap:4" "a measured account should rank before an unmeasured one"
  pass "no headroom refuses, and an account cswap cannot measure ranks last"
}

# 2026-12-02 04:56Z: cswap 429s every usage read. Login 1's last-good weekly is
# 100% (and spend-stopped); login 7 still has last-good room. The picker must
# not fall through to account-number order and launch on 1.
test_a_429_usage_read_does_not_pick_a_last_good_full_login() {
  local out rc id=rules-429
  new_case four29
  mac_usage
  fm_test_cswap_accounts "$CASE" 1 1:0:0 7:0:0
  cat > "$CASE/cswap-list.json" <<'JSON'
{"schemaVersion":1,"activeAccountNumber":1,"accounts":[
  {"number":1,"email":"a1@example.test","active":true,"usageStatus":"unavailable","usage":null,
   "usageError":"http-429","lastGoodUsage":{"fiveHour":{"pct":10},"sevenDay":{"pct":100},"spend":{"pct":100,"used":20,"limit":20,"currency":"USD"}}},
  {"number":7,"email":"a7@example.test","active":false,"usageStatus":"unavailable","usage":null,
   "usageError":"http-429","lastGoodUsage":{"fiveHour":{"pct":5},"sevenDay":{"pct":40}}}
]}
JSON
  write_rules 'forbid 3'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a 429 usage read with another last-good account in room should launch: $out"
  assert_contains "$out" "account=cswap:7" "a last-good-full login 1 must not win the 429 tie-break"
  pass "a 429 usage read does not pick a last-good-full login when another has room"
}

test_over_95_percent_is_skipped_even_when_it_is_the_least_used() {
  local out rc id=rules-95
  new_case over95
  fm_test_cswap_accounts "$CASE" 1 1:10:96 2:10:99
  write_rules 'forbid 3'
  out=$(spawn_ship "$id" 2>&1); rc=$?
  expect_code 1 "$rc" "every allowed account over 95% should refuse: $out"
  assert_refused_before_launch "$id" "$out" "allows no cswap account with headroom"
  pass "a login over 95% is skipped even when it is the least used"
}

test_a_pool_prefers_login_8_even_when_login_2_is_less_used() {
  local out rc id=rules-pool
  new_case pool
  fm_test_cswap_accounts "$CASE" 1 2:1:5 8:40:40
  write_rules 'forbid 3' 'pool 8 2'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a pool-ordered spawn should succeed: $out"
  assert_contains "$out" 'account=cswap:8' 'pool order must beat lowest usage'
  pass "a pool prefers login 8 even when login 2 is less used"
}

test_login_2_below_its_20_percent_cap_is_eligible_in_pool_order() {
  local out rc id=rules-cap-under
  new_case cap-under
  fm_test_cswap_accounts "$CASE" 1 2:4:10 8:50:50
  write_rules 'limit 2 20' 'pool 2 8' 'forbid 3'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "login 2 under its cap should launch: $out"
  assert_contains "$out" 'account=cswap:2' 'login 2 below 20% is first in this pool'
  pass "login 2 below its 20% cap is eligible in pool order"
}

test_login_2_at_its_20_percent_cap_is_skipped() {
  local out rc id=rules-cap-over
  new_case cap-over
  fm_test_cswap_accounts "$CASE" 1 2:10:25 8:40:40
  write_rules 'limit 2 20' 'pool 2 8' 'forbid 3'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "login 2 at the cap should fall through: $out"
  assert_contains "$out" 'account=cswap:8' 'login 2 at or over 20% must not win even first in pool'
  pass "login 2 at its 20% cap is skipped"
}

test_comment_limit_and_pool_directives_steer_the_pick() {
  local out rc id=rules-comment
  new_case comment-dir
  fm_test_cswap_accounts "$CASE" 1 2:1:5 8:40:40
  write_rules '# limit 2 20' '# pool 8 2' 'forbid 3'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "comment directives should spawn: $out"
  assert_contains "$out" 'account=cswap:8' 'comment pool and limit must steer launch-time pick'
  pass "comment limit and pool directives steer the pick"
}

test_an_org_spend_limit_skips_that_login_even_when_its_windows_are_lower() {
  local out rc id=rules-spend
  new_case spend
  fm_test_cswap_accounts "$CASE" 1 1:0:0 7:0:0
  cat > "$CASE/cswap-list.json" <<'JSON'
{"schemaVersion":1,"activeAccountNumber":1,"accounts":[
  {"number":1,"email":"a1@example.test","active":true,"usageStatus":"ok",
   "usage":{"fiveHour":{"pct":5},"sevenDay":{"pct":10},"spend":{"pct":100,"used":20,"limit":20,"currency":"USD"}}},
  {"number":7,"email":"a7@example.test","active":false,"usageStatus":"ok",
   "usage":{"fiveHour":{"pct":20},"sevenDay":{"pct":40}}}
]}
JSON
  write_rules 'forbid 3'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a spend-stopped login with lower windows should not be chosen: $out"
  assert_contains "$out" "account=cswap:7" "the organisation spend limit must skip login 1"
  pass "an org spend limit skips that login even when its session and weekly windows are lower"
}

test_the_default_login_account_launches_on_the_default_login() {
  local out rc id=rules-default
  new_case default-login
  fm_test_cswap_accounts "$CASE" 2 1:50:50 2:0:1
  write_rules 'forbid 3'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "choosing the default login's account should succeed: $out"
  assert_contains "$out" "account=cswap:2" "the least-used account is the default login"
  run_pane
  assert_grep "CLAUDE_CONFIG_DIR=unset" "$CASE/claude-worker" \
    "cswap runs the default login's account on the default login, so the root must be unset"
  pass "the default login's account launches with the Claude root unset, as cswap runs it"
}

spawn_rules_secondmate() {
  local id=$1 sm=$2
  shift 2
  HOME="$HOME_DIR/user-home" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$id" "$sm" --secondmate "$@"
}

make_rules_secondmate_home() {
  local sm=$1 id=${2:-signal}
  mkdir -p "$sm/bin" "$sm/data" "$sm/config"
  git init -q -b main "$sm"
  printf '# Firstmate\n' > "$sm/AGENTS.md"
  printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
  printf 'charter\n' > "$sm/data/charter.md"
}

test_a_project_rule_binds_a_secondmate_by_its_home_folder_on_spawn_and_respawn() {
  local out rc sm
  new_case mate-project
  fm_test_cswap_accounts "$CASE" 1 1:1:5 2:2:6 3:0:0 4:30:40 5:10:20
  write_rules 'forbid 3' 'project signal 5 4' 'project secondmates 11'
  sm="$CASE/homes/signal"
  make_rules_secondmate_home "$sm" signal
  out=$(spawn_rules_secondmate signal "$sm"); rc=$?
  expect_code 0 "$rc" "a secondmate spawn under a project rule should succeed: $out"
  assert_contains "$out" "account=cswap:5" "the project rule should match the secondmate's home folder on a fresh spawn"
  # Liveness respawn: the endpoint is gone and no home is passed, so the home
  # comes from the task record.
  rm -f "$FAKEBIN/.spawn-window"
  : > "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" signal --secondmate); rc=$?
  expect_code 0 "$rc" "a secondmate respawn under a project rule should succeed: $out"
  assert_contains "$out" "account=cswap:5" "the project rule should match the secondmate's home folder on a respawn"
  [ "$(tr '\n' ' ' < "$CASE/cswap-runs")" = "5 " ] || fail "the respawn should prepare only account 5: $(cat "$CASE/cswap-runs")"
  pass "a project rule binds a secondmate by its home folder on spawn and respawn"
}

# pearson-tfl/Agent-Harness-Reconfig#7083: cswap 429 with no lastGoodUsage still
# counted, so pool order could send a secondmate to login 8 while login 11 was
# the pin and the project secondmates assignment.
test_a_missing_reading_does_not_override_a_project_secondmates_assignment() {
  local out rc sm
  new_case unread-assigned
  mac_usage
  fm_test_cswap_accounts "$CASE" 1 8:10:40 9:10:20 11:error
  write_rules 'forbid 3' 'project secondmates 11' 'pool 8 9 11'
  sm="$CASE/homes/signal"
  make_rules_secondmate_home "$sm" signal
  out=$(spawn_rules_secondmate signal "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "an assigned secondmate spawn should succeed when cswap cannot read the pin: $out"
  assert_contains "$out" "account=cswap:11" \
    "a missing reading must not move a secondmate off project secondmates 11 onto the pool"
  pass "a missing reading does not override a project secondmates assignment"
}

# John, 13 Dec 2026: a project line is order, never a cage. Spent preferred
# logins fall through to the pool. forbid 3 still excludes.
test_a_spent_project_line_falls_through_to_the_pool() {
  local out rc sm
  new_case spent-project
  fm_test_cswap_accounts "$CASE" 1 3:0:0 8:10:20 11:100:100
  write_rules 'forbid 3' 'project secondmates 11' 'pool 8 9 10 5 6 7 4 1 2 11'
  sm="$CASE/homes/signal"
  make_rules_secondmate_home "$sm" signal
  out=$(spawn_rules_secondmate signal "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "a spent project login should fall through to the pool: $out"
  assert_contains "$out" "account=cswap:8" \
    "login 11 spent must pick the next pool login with room"
  assert_not_contains "$out" "account=cswap:3" \
    "forbid 3 must still exclude login 3 even when it is least used"
  pass "a spent project line falls through to the pool and never to a forbidden login"
}

# No pool: every login except forbid is allowed, so a spent project login
# still falls through (John, 13 Dec 2026).
test_a_spent_project_line_without_a_pool_falls_through() {
  local out rc sm
  new_case spent-project-no-pool
  fm_test_cswap_accounts "$CASE" 1 3:0:0 8:10:20 11:100:100
  write_rules 'forbid 3' 'project secondmates 11'
  sm="$CASE/homes/signal"
  make_rules_secondmate_home "$sm" signal
  out=$(spawn_rules_secondmate signal "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "a spent project login with no pool should fall through: $out"
  assert_contains "$out" "account=cswap:8" \
    "login 11 spent and no pool must pick another allowed login with room"
  assert_not_contains "$out" "account=cswap:3" \
    "forbid 3 must still exclude login 3 even when it is least used"
  pass "a spent project line without a pool falls through and never to a forbidden login"
}

# A pool is the allowed set. A project line cannot admit a login the pool
# omitted, so Andrew's pool 2 keeps login 2 even if project secondmates names 11.
test_a_pool_does_not_admit_a_project_login_outside_it() {
  local out rc sm
  new_case pool-excludes-project
  fm_test_cswap_accounts "$CASE" 1 2:10:10 11:5:5
  write_rules 'forbid 3' 'project secondmates 11' 'pool 2'
  sm="$CASE/homes/signal"
  make_rules_secondmate_home "$sm" signal
  out=$(spawn_rules_secondmate signal "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "a pool-only home should launch: $out"
  assert_contains "$out" "account=cswap:2" \
    "pool 2 must keep a secondmate on login 2 even when project secondmates names 11"
  assert_not_contains "$out" "account=cswap:11" \
    "a project login outside the pool must not be admitted"
  pass "a pool does not admit a project login outside it"
}

# A home-folder project line beats project secondmates, so andrew-pm prefers 2.
test_andrew_pm_prefers_login_2_over_project_secondmates() {
  local out rc sm
  new_case andrew-pm-prefers-2
  fm_test_cswap_accounts "$CASE" 1 2:10:10 8:5:5 11:1:1
  write_rules 'forbid 3' 'project secondmates 11' 'project andrew-pm 2' \
    'pool 2 8 9 10 5 6 7 4 1 11'
  sm="$CASE/homes/andrew-pm"
  make_rules_secondmate_home "$sm" andrew-pm
  out=$(spawn_rules_secondmate andrew-pm "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "andrew-pm should launch on its home-folder project line: $out"
  assert_contains "$out" "account=cswap:2" \
    "andrew-pm must prefer login 2 over project secondmates 11"
  assert_not_contains "$out" "account=cswap:11" \
    "andrew-pm must not take project secondmates when a home-folder line exists"
  pass "andrew-pm prefers login 2 over project secondmates"
}

test_a_missing_reading_does_not_override_a_secondmate_pin_on_respawn() {
  local out rc sm
  new_case unread-pin
  mac_usage
  fm_test_cswap_accounts "$CASE" 1 8:10:40 11:10:20
  write_rules 'forbid 3' 'project signal 11' 'pool 8 9 11'
  sm="$CASE/homes/signal"
  make_rules_secondmate_home "$sm" signal
  out=$(spawn_rules_secondmate signal "$sm"); rc=$?
  expect_code 0 "$rc" "the first spawn should land on the project assignment: $out"
  assert_contains "$out" "account=cswap:11" "setup must pin the seat on login 11"
  printf 'account_override=cswap:11\n' >> "$HOME_DIR/state/signal.meta"
  fm_test_cswap_accounts "$CASE" 1 8:10:40 11:error
  write_rules 'forbid 3' 'pool 8 11'
  rm -f "$FAKEBIN/.spawn-window"
  : > "$CASE/cswap-runs"
  out=$(HOME="$HOME_DIR/user-home" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" signal --secondmate 2>&1); rc=$?
  expect_code 0 "$rc" "a pinned respawn should keep login 11 when its reading is missing: $out"
  assert_contains "$out" "account=cswap:11" \
    "account_override must outrank pool order when the pinned login has no usage reading"
  pass "a missing reading does not override a secondmate pin on respawn"
}

# pearson-tfl/Agent-Harness-Reconfig#7150: cswap omits fiveHour when no
# five-hour window is open, so an idle ok login with only seven-day was unread.
test_an_idle_ok_login_with_no_five_hour_window_counts_as_zero() {
  local out rc id=rules-idle-five
  new_case idle-five
  fm_test_cswap_accounts "$CASE" 1 1:90:90 4:-:6
  write_rules 'forbid 3'
  out=$(spawn_ship "$id" --mac-reason 'account: macOS Keychain credential fixture'); rc=$?
  expect_code 0 "$rc" "an idle ok login with weekly room and no five-hour window should launch: $out"
  assert_contains "$out" "account=cswap:4" \
    "missing fiveHour on an ok login must count as 0% session used, not as unread"
  pass "an idle ok login with no five-hour window counts as 0% session used"
}

# pearson-tfl/Agent-Harness-Reconfig#7150: when cswap has no reading, a
# usage-monitor logins.json younger than best-login.py's age limit supplies
# both windows; a stale file does not.
test_a_fresh_usage_monitor_reading_fills_a_cswap_unread_login() {
  local out rc id=rules-um-fallback
  new_case um-fallback
  mac_usage
  mkdir -p "$CASE/um"
  UM_DIR="$CASE/um"
  export UM_DIR
  fm_test_cswap_accounts "$CASE" 1 8:error 10:error
  write_rules 'forbid 3' 'pool 8 10'
  python3 - "$CASE/um/logins.json" 1560 <<'PY' || fail "could not write a stale usage-monitor reading"
import json, sys, time
path, age = sys.argv[1], float(sys.argv[2])
json.dump({"epoch": time.time() - age, "read": "t", "logins": [
    {"number": 8, "five": 1.0, "seven": 1.0},
    {"number": 10, "five": 2.0, "seven": 2.0},
]}, open(path, "w"))
PY
  out=$(spawn_ship "$id" --mac-reason 'account: macOS Keychain credential fixture' 2>&1); rc=$?
  expect_code 1 "$rc" "a stale usage-monitor reading must not count as room: $out"
  assert_refused_before_launch "$id" "$out" "allows no cswap account with headroom"

  python3 - "$CASE/um/logins.json" 0 <<'PY' || fail "could not write a fresh usage-monitor reading"
import json, sys, time
path, age = sys.argv[1], float(sys.argv[2])
json.dump({"epoch": time.time() - age, "read": "t", "logins": [
    {"number": 10, "five": 2.0, "seven": 2.0},
]}, open(path, "w"))
PY
  out=$(spawn_ship "$id" --mac-reason 'account: macOS Keychain credential fixture'); rc=$?
  expect_code 0 "$rc" "a fresh usage-monitor reading should launch when cswap has none: $out"
  assert_contains "$out" "account=cswap:10" \
    "cswap unread must use a fresh usage-monitor reading within best-login.py's age limit"
  pass "a fresh usage-monitor reading fills a cswap unread login; a stale one does not"
}

test_a_login_past_its_mark_is_not_chosen_when_cswap_has_no_reading() {
  local out rc id=rules-unread-over
  new_case unread-over
  # Login 8 is first in the pool with no numeric windows (the live cswap 429
  # shape). Login 9 is at 98% weekly. Neither has room.
  fm_test_cswap_accounts "$CASE" 1 8:error 9:10:98
  write_rules 'forbid 3' 'pool 8 9'
  out=$(spawn_ship "$id" 2>&1); rc=$?
  expect_code 1 "$rc" "a spawn with no login shown to have room should refuse: $out"
  assert_refused_before_launch "$id" "$out" "allows no cswap account with headroom"

  fm_test_cswap_accounts "$CASE" 1 8:error 9:10:40
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a measured login with room should launch: $out"
  assert_contains "$out" "account=cswap:9" \
    "an unreadable pool-first login must not win over a login shown to have room"
  pass "a login past its mark, or with no reading, is not chosen from the pool"
}

# Estate stock carries `# limit 2 20` binding all work on login 2, including
# Andrew's multi-login project worker lists (`project andrew-new-website 2 8 ...`),
# which move off login 2 at 20%. Only a direct single-login `project <name> <num>`
# pin (such as the exempt `andrew-pm` seat) keeps the ordinary 95% headroom mark
# instead of a lower `limit` cap. `project secondmates`, multi-login project
# preferences, `forbid`, `pool` omission, and the 95% ceiling all hold.
test_a_single_login_pin_keeps_95_while_multi_login_work_obeys_limit() {
  local out rc sm remote_bare
  new_case andrew-project-pin andrew-new-website
  # Match andrewhetzner's project path and remote name locally (no network).
  PROJ="$HOME_DIR/projects/andrew-new-website"
  WT="$CASE/fm-anw-800-trial-record"
  remote_bare="$CASE/remotes/pearson-tfl/andrew-new-website.git"
  mkdir -p "$HOME_DIR/projects" "$(dirname "$remote_bare")"
  fm_git_init_commit "$PROJ"
  fm_git_add_origin "$PROJ" "$remote_bare"
  git -C "$PROJ" worktree add --quiet -b wt-andrew-pin "$WT"
  cat > "$HOME_DIR/data/projects.md" <<'EOF'
- andrew-new-website [direct-PR +yolo] - Andrew's website build; tracker GitHub pearson-tfl/andrew-new-website with gh-axi
- andrew-pain-workspace [direct-PR +yolo] - Andrew's workspace repository; tracker GitHub pearson-tfl/andrew-pain-workspace with gh-axi
EOF
  write_rules \
    '# Estate stock limit/pool/forbid from AHR; stock project lines win; local extra project and forbid lines kept.' \
    '# limit 2 20' \
    '# pool 8 9 10 5 6 7 4 1 2 11' \
    'forbid 3' \
    'project secondmates 11 8 9 10 5 6 7 4 1' \
    'project andrew-pm 2' \
    'project andrew-assistant 2' \
    '# Andrew workers start on login 2 and move down their list at 20%; only the single-login seat pins are exempt.' \
    'project andrew-new-website 2 8 9 10 5 6 7 4 1' \
    'project andrew-pain-workspace 2 8 9 10 5 6 7 4 1'

  # Under 20% on login 2, an andrew-new-website worker starts on login 2.
  fm_test_cswap_accounts "$CASE" 6 \
    1:10:10 2:0:10 3:0:0 4:10:10 5:0:0 6:0:45 7:0:82 8:4:84 9:39:87 10:13:10 11:5:5
  fm_test_spawn_brief "$HOME_DIR" anw-under20 "Under 20 pct"
  cat >> "$HOME_DIR/data/anw-under20/brief.md" <<'EOF'

# Definition of done
Delivery contract: mode=direct-PR
EOF
  : > "$CASE/launch.log"
  out=$(HOME="$HOME_DIR/user-home" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" anw-under20 "$PROJ" \
    --mode direct-PR --yolo on --mac-reason 'account: macOS Keychain credential fixture' 2>&1); rc=$?
  expect_code 0 "$rc" "andrew-new-website ship spawn below 20% should succeed: $out"
  assert_contains "$out" 'account=cswap:2' \
    "project andrew-new-website multi-login list must start on login 2 below 20%"
  run_pane
  assert_grep "CLAUDE_CONFIG_DIR=$CASE/sessions/2" "$CASE/claude-worker" \
    "the launched worker below 20% must receive cswap login 2's profile root"

  # At 28% on login 2 (over the 20% cap, 72% weekly headroom left, login 3
  # forbidden at 0%), a multi-login worker moves off login 2 to login 8.
  fm_test_cswap_accounts "$CASE" 6 \
    1:10:10 2:0:28 3:0:0 4:10:10 5:0:0 6:0:45 7:0:82 8:4:84 9:39:87 10:13:10 11:5:5
  fm_test_spawn_brief "$HOME_DIR" anw-800-trial-record "Fix trial record"
  cat >> "$HOME_DIR/data/anw-800-trial-record/brief.md" <<'EOF'

# Definition of done
Delivery contract: mode=direct-PR
EOF
  : > "$CASE/launch.log"
  out=$(HOME="$HOME_DIR/user-home" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" anw-800-trial-record "$PROJ" \
    --mode direct-PR --yolo on --mac-reason 'account: macOS Keychain credential fixture' 2>&1); rc=$?
  expect_code 0 "$rc" "andrew-new-website ship spawn at 28% should succeed: $out"
  assert_contains "$out" 'account=cswap:8' \
    "a worker on a multi-login project list must move off login 2 at 20% onto login 8"
  run_pane
  assert_grep "CLAUDE_CONFIG_DIR=$CASE/sessions/8" "$CASE/claude-worker" \
    "the launched worker at 28% must receive cswap login 8's profile root"

  # project secondmates still governs a non-Andrew secondmate launch.
  sm="$CASE/homes/signal"
  make_rules_secondmate_home "$sm" signal
  out=$(spawn_rules_secondmate signal "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "a non-Andrew secondmate should follow project secondmates: $out"
  assert_contains "$out" 'account=cswap:11' \
    "project secondmates must still govern a non-Andrew secondmate launch"

  # The exempt single-login andrew-pm seat pin keeps login 2 past 20% until 95%.
  sm="$CASE/homes/andrew-pm"
  make_rules_secondmate_home "$sm" andrew-pm
  : > "$CASE/launch.log"
  out=$(spawn_rules_secondmate andrew-pm "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "andrew-pm secondmate should land on login 2 at 28%: $out"
  assert_contains "$out" 'account=cswap:2' \
    "project andrew-pm 2 must keep login 2 past the 20% cap until 95%"
  run_pane
  assert_grep "CLAUDE_CONFIG_DIR=$CASE/sessions/2" "$CASE/claude-worker" \
    "the launched andrew-pm seat must receive cswap login 2's profile root"

  # Non-exempt seats still leave login 2 at 20%: when every other pool login is
  # spent and only login 2 is at 28% (plus forbidden login 3 at 0%), a
  # non-Andrew secondmate must refuse rather than use login 2 or forbidden 3.
  fm_test_cswap_accounts "$CASE" 6 \
    1:100:100 2:0:28 3:0:0 4:100:100 5:100:100 6:100:100 7:100:100 8:100:100 9:100:100 10:100:100 11:100:100
  sm="$CASE/homes/other-mate"
  make_rules_secondmate_home "$sm" other-mate
  : > "$CASE/launch.log"
  out=$(spawn_rules_secondmate other-mate "$sm" 2>&1); rc=$?
  expect_code 1 "$rc" "non-exempt seats must still obey limit 2 20 and forbid 3: $out"
  assert_refused_before_launch other-mate "$out" "allows no cswap account with headroom"

  # Even a single-login `project secondmates` alias must still obey limit 2 20.
  write_rules '# limit 2 20' '# pool 8 2' 'forbid 3' 'project secondmates 2'
  fm_test_cswap_accounts "$CASE" 1 2:0:28 3:0:0 8:10:40
  sm="$CASE/homes/alias-mate"
  make_rules_secondmate_home "$sm" alias-mate
  out=$(spawn_rules_secondmate alias-mate "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "project secondmates 2 at 28% should fall through to pool 8: $out"
  assert_contains "$out" 'account=cswap:8' \
    "project secondmates is a fallback alias and must still obey limit 2 20"

  # The single-login andrew-pm seat pin still obeys the 95% ceiling, forbid, and pool.
  fm_test_cswap_accounts "$CASE" 1 2:0:95 3:0:0 8:10:40
  write_rules '# limit 2 20' '# pool 8 2' 'forbid 3' 'project andrew-pm 2'
  sm="$CASE/homes/andrew-pm"
  rm -f "$FAKEBIN/.spawn-window" "$HOME_DIR/state/andrew-pm.meta"
  out=$(spawn_rules_secondmate andrew-pm "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "a pinned seat at 95% should fall through to the pool: $out"
  assert_contains "$out" 'account=cswap:8' \
    "a single-login seat pin must still respect the 95% headroom ceiling"

  fm_test_cswap_accounts "$CASE" 1 2:0:28 3:0:0 8:10:40
  write_rules '# limit 2 20' '# pool 8 2' 'forbid 3' 'project andrew-pm 3'
  rm -f "$FAKEBIN/.spawn-window" "$HOME_DIR/state/andrew-pm.meta"
  out=$(spawn_rules_secondmate andrew-pm "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "forbid must still beat a single-login seat pin: $out"
  assert_contains "$out" 'account=cswap:8' \
    "forbid 3 must still exclude login 3 even when named on a project line"

  write_rules '# limit 2 20' '# pool 8' 'forbid 3' 'project andrew-pm 2'
  rm -f "$FAKEBIN/.spawn-window" "$HOME_DIR/state/andrew-pm.meta"
  out=$(spawn_rules_secondmate andrew-pm "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "pool omission must still exclude login 2: $out"
  assert_contains "$out" 'account=cswap:8' \
    "a single-login seat pin must not admit a login omitted from the pool"

  # A home isolated via `pool 2` alongside stock `# limit 2 20` keeps the
  # pinned seat on login 2 past 20% and refuses at 95%.
  write_rules '# limit 2 20' 'pool 2' 'forbid 3' 'project andrew-pm 2'
  fm_test_cswap_accounts "$CASE" 1 2:0:28 3:0:0 8:10:40
  rm -f "$FAKEBIN/.spawn-window" "$HOME_DIR/state/andrew-pm.meta"
  out=$(spawn_rules_secondmate andrew-pm "$sm" 2>&1); rc=$?
  expect_code 0 "$rc" "pool 2 with single-login seat pin should launch on login 2 at 28%: $out"
  assert_contains "$out" 'account=cswap:2' \
    "pool 2 with # limit 2 20 must still launch an exempt seat pin up to 95%"
  fm_test_cswap_accounts "$CASE" 1 2:0:95 3:0:0 8:10:40
  rm -f "$FAKEBIN/.spawn-window" "$HOME_DIR/state/andrew-pm.meta"
  : > "$CASE/launch.log"
  out=$(spawn_rules_secondmate andrew-pm "$sm" 2>&1); rc=$?
  expect_code 1 "$rc" "pool 2 must refuse at 95% rather than fall through to login 8: $out"
  assert_refused_before_launch andrew-pm "$out" "allows no cswap account with headroom"

  pass "a single-login seat pin keeps 95% past limit 2 20 while multi-login workers, secondmates, forbid, and pool rules hold"
}

test_launch_readback_rejects_the_served_root_not_the_requested_root() {
  local out rc receipt
  new_case launch-readback
  receipt="$CASE/readback.json"
  # A native hook runs in the worker's environment, not the launcher's.
  printf '{"session_id":"live-session","cwd":"%s","transcript_path":"%s"}\n' "$WT" "$CASE/transcript.jsonl" |
    CLAUDE_CONFIG_DIR="$CASE/orca-account-4" python3 "$ROOT_DIR/bin/fm-launch-verify.py" record-claude "$receipt" incarnation-1 || fail 'record the served root'
  out=$(python3 "$ROOT_DIR/bin/fm-launch-verify.py" verify --receipt "$receipt" --generation incarnation-1 \
    --harness claude --worktree "$WT" --session live-session --task wrong-root \
    --account cswap:2 --expect-root "$CASE/sessions/2" --model opus --effort high --timeout 0 2>&1); rc=$?
  expect_code 1 "$rc" "a wrong served root must be a mismatch even before the first model response: $out"
  assert_contains "$out" "LAUNCH MISMATCH wrong-root: asked account=2 model=opus; served account-root=$CASE/orca-account-4 model=unknown." 'show requested and served roots'
  pass 'launch readback rejects a wrong served root before any assistant response'
}

# One folder reached under two names - a symlink, or a bind mount such as
# /Users/<user> over /home/<user> - is the folder the launch asked for; a
# different folder is still a mismatch.
test_launch_readback_matches_one_folder_under_two_names() {
  local out rc name
  new_case readback-two-names
  mkdir -p "$CASE/sessions/2" "$CASE/sessions/4"
  ln -s "$CASE" "$CASE/link"
  for name in symlink bind wrong; do
    python3 - "$CASE" "$WT" "$name" <<'PY2'
import datetime, json, pathlib, sys, time
case, wt, name = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
at = time.time()
other = {'symlink': case / 'link', 'bind': case / 'bind-alias', 'wrong': case}[name]
served = other / 'sessions' / ('4' if name == 'wrong' else '2')
r = dict(generation='current', harness='claude', at=at, session='current-session',
         cwd=str(other / pathlib.Path(wt).relative_to(case)), root=str(served),
         transcript=str(case / 'native.jsonl'))
row = dict(type='assistant', sessionId='current-session', effort='high', message={'model': 'claude-opus-4-6'},
           timestamp=datetime.datetime.fromtimestamp(at + 1, datetime.timezone.utc).isoformat())
(case / 'readback.json').write_text(json.dumps(r))
(case / 'native.jsonl').write_text(json.dumps(row) + '\n')
PY2
    out=$(fm_test_bind_alias_python "$CASE" "$CASE/bind-alias" "$ROOT_DIR/bin/fm-launch-verify.py" verify \
      --receipt "$CASE/readback.json" --generation current --harness claude --worktree "$WT" \
      --session current-session --task "$name" --account cswap:2 --expect-root "$CASE/sessions/2" \
      --model opus --effort high --timeout 0 2>&1); rc=$?
    case "$name" in
      wrong)
        expect_code 1 "$rc" "a different served folder must still be a mismatch: $out"
        assert_contains "$out" "LAUNCH MISMATCH wrong:" 'a real mismatch is reported' ;;
      *)
        expect_code 0 "$rc" "the $name second name of the asked folder must verify: $out"
        assert_contains "$out" "LAUNCH VERIFIED $name:" "a $name second name is the same folder" ;;
    esac
  done
  pass 'launch readback compares folders by identity: symlinked and bind-mounted names verify, a different folder mismatches'
}

# A real PTY login shell executes the staged launch and records its kernel
# identity. The fake native Claude then emits SessionStart using its served
# environment, independently of argv.
# Orca's listing and terminal lifetime model the existing fm-control exit path.
test_orca_launch_readback_stops_a_mismatched_worker() {
  local out rc id=readback-orca
  new_case orca-readback
  fm_test_cswap_accounts "$CASE" 1 1:80:80 2:10:10 4:90:90
  write_rules 'project demo 2'
  fm_test_claude_launch_readback "$FAKEBIN"
  cat > "$FAKEBIN/orca" <<'PY'
#!/usr/bin/env python3
import json, os, pathlib, subprocess, sys
case = pathlib.Path(os.environ['FM_READBACK_CASE'])
wt = os.environ['FM_READBACK_WT']
a = sys.argv[1:]
cmd = ' '.join(a[:2])
result = {}
alive = (case / 'agent-alive').exists()
stopped = (case / 'agent-stopped').exists()
if a[0] == 'status':
    result = {'runtime': {'reachable': True, 'state': 'ready'}}
elif a[0] == 'repo':
    result = {'repo': {'id': 'repo-readback'}}
elif cmd == 'worktree create':
    result = {'worktree': {'id': 'wt-readback::' + wt, 'path': wt}, 'terminal': {
        'handle': 'term-readback', 'executionHostId': 'local',
        'processId': int(os.environ['FM_READBACK_PROCESS_ID'])}}
elif cmd == 'terminal show':
    result = {'terminal': {'handle': 'term-readback', 'worktreeId': 'wt-readback::' + wt, 'tabId': 'tab-1', 'leafId': 'leaf-1'}}
elif cmd == 'terminal list':
    result = {'terminals': [{'handle': 'term-readback', 'worktreeId': 'wt-readback::' + wt}]}
elif cmd == 'agent list':
    result = {'agents': [{'kind': 'terminal', 'agent': 'claude', 'state': 'done', 'paneKey': 'tab-1:leaf-1', 'updatedAt': 1}] if alive and not stopped else []}
elif cmd == 'terminal read':
    rows = ['❯ '] if alive else ['➜  wt git:(task)']
    result = {'terminal': {'status': 'exited' if stopped else 'running', 'source': 'screen', 'tail': rows}}
elif cmd == 'terminal send':
    text = a[a.index('--text') + 1] if '--text' in a else ''
    if text.startswith(". '"):
        fixture = pathlib.Path(os.environ['FM_READBACK_ROOT']) / 'tests/orca-shell-fixture.py'
        subprocess.run([sys.executable, str(fixture), 'term-readback', sys.executable,
                        str(fixture), '--send-command', text],
                       env=dict(os.environ, FM_TEST_SHELL_CWD=wt),
                       check=True, stdout=subprocess.DEVNULL)
    elif text == '/exit':
        (case / 'agent-stopped').touch()
elif cmd == 'terminal wait':
    if not stopped: sys.exit(1)
    result = {'terminal': {'status': 'exited'}}
else:
    print('unexpected fake Orca command ' + repr(a), file=sys.stderr)
    sys.exit(1)
print(json.dumps({'ok': True, 'result': result}))
PY
  chmod +x "$FAKEBIN/claude" "$FAKEBIN/orca"
  ln -s orca "$FAKEBIN/orca-ide"
  out=$(FM_READBACK_ROOT="$ROOT_DIR" FM_READBACK_CASE="$CASE" FM_READBACK_WT="$WT" FM_READBACK_PROCESS_ID="$$" FM_READBACK_SERVED_ROOT="$CASE/orca-account-4" \
    spawn_ship "$id" --backend orca --model opus --effort high 2>&1); rc=$?
  expect_code 1 "$rc" "a proven mismatch must refuse a successful spawn: $out"
  assert_contains "$out" "LAUNCH MISMATCH $id: asked account=2 model=opus; served account-root=$CASE/orca-account-4 model=unknown." 'the served root must come from the fake native hook'
  [ -f "$CASE/agent-alive" ] || fail 'case must actually launch its synthetic native agent'
  [ -f "$CASE/agent-stopped" ] || fail "mismatched worker must be stopped through fm-control: $out"
  assert_contains "$(tail -n 1 "$HOME_DIR/state/$id.status")" 'LAUNCH MISMATCH; the mismatched worker was stopped' \
    'the status record must say the mismatched worker was stopped'
  [ -f "$HOME_DIR/state/$id.meta" ] && [ -d "$WT" ] || fail 'mismatch must preserve the task and work'
  assert_not_contains "$out" "spawned $id" 'a mismatch must not report a successful spawn'
  pass 'Orca pane config-root mismatch is printed and its launched worker stops without deleting work'
}

test_readback_models_effort_and_incomplete_evidence() {
  local out rc harness model effort want case_name
  new_case readback-matrix
  # Public verifier inputs, including resumed-session history, no source-byte assertions.
  for case_name in match model effort synthetic old stale cwd session malformed pi omp unsupported; do
    python3 - "$CASE" "$WT" "$case_name" <<'PY'
import datetime, json, pathlib, sys, time
case, wt, name = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
at = time.time()
r = dict(generation='current', harness='claude', at=at, cwd=wt, session='current-session', root=str(case / 'root'), transcript=str(case / 'native.jsonl'))
row = dict(type='assistant', sessionId='current-session', timestamp=datetime.datetime.fromtimestamp(at + 1, datetime.timezone.utc).isoformat(), message={'model': 'claude-opus-4-6'}, effort='high')
if name == 'model': row['message']['model'] = 'claude-sonnet-4-6'
if name == 'effort': row['effort'] = 'low'
if name == 'synthetic': row['message']['model'] = '<synthetic>'
if name == 'old': row['timestamp'] = '2020-01-01T00:00:00Z'
if name == 'stale': r['generation'] = 'previous'
if name == 'cwd': r['cwd'] = '/different-task'
if name == 'session': r['session'] = 'different-session'
if name in ('pi', 'omp'): r.update(harness=name, model='openai/wrong-model')
(case / 'readback.json').write_text('{' if name == 'malformed' else json.dumps(r))
# First record in a resumed transcript is deliberately wrong and old.
old = dict(row, timestamp='2020-01-01T00:00:00Z', message={'model': 'claude-haiku-4-5'})
(case / 'native.jsonl').write_text(json.dumps(old) + '\n' + json.dumps(row) + '\n')
PY
    harness=claude model=opus effort=high want=2
    case "$case_name" in
      match) want=0 ;;
      model|effort) want=1 ;;
      pi|omp) harness=$case_name; model=openai/right-model; effort=; want=1 ;;
      unsupported) harness=codex ;;
    esac
    out=$(python3 "$ROOT_DIR/bin/fm-launch-verify.py" verify --receipt "$CASE/readback.json" --generation current \
      --harness "$harness" --worktree "$WT" --session current-session --task "$case_name" \
      --expect-root "$CASE/root" --model "$model" --effort "$effort" --timeout 0 2>&1); rc=$?
    expect_code "$want" "$rc" "native readback $case_name: $out"
    case "$want" in
      0) assert_contains "$out" 'LAUNCH VERIFIED' 'matching evidence verifies' ;;
      1) assert_contains "$out" 'LAUNCH MISMATCH' 'only contradictory evidence mismatches' ;;
      2) assert_contains "$out" 'LAUNCH UNVERIFIED' 'missing evidence is neither pass nor mismatch' ;;
    esac
  done
  pass 'readback verifies current native axes; mismatches model/effort; refuses stale, synthetic and unsupported evidence'
}

# A configured `claude default high` is served a concrete model. `default` is
# an unrequested axis, not a literal pin; a real family pin still mismatches.
test_readback_treats_default_model_and_effort_as_unrequested() {
  local out rc
  new_case readback-default-pin
  python3 - "$CASE" "$WT" <<'PY'
import datetime, json, pathlib, sys, time
case, wt = pathlib.Path(sys.argv[1]), sys.argv[2]
at = time.time()
r = dict(generation='current', harness='claude', at=at, cwd=wt, session='current-session',
         root=str(case / 'root'), transcript=str(case / 'native.jsonl'))
row = dict(type='assistant', sessionId='current-session',
           timestamp=datetime.datetime.fromtimestamp(at + 1, datetime.timezone.utc).isoformat(),
           message={'model': 'claude-opus-5-5'}, effort='high')
(case / 'readback.json').write_text(json.dumps(r))
(case / 'native.jsonl').write_text(json.dumps(row) + '\n')
PY
  out=$(python3 "$ROOT_DIR/bin/fm-launch-verify.py" verify --receipt "$CASE/readback.json" --generation current \
    --harness claude --worktree "$WT" --session current-session --task default-pin \
    --expect-root "$CASE/root" --model default --effort default --timeout 0 2>&1); rc=$?
  expect_code 0 "$rc" "a default model and effort pin must verify as unrequested: $out"
  assert_contains "$out" 'LAUNCH VERIFIED' 'default pins must not mismatch a served concrete model and effort'
  out=$(python3 "$ROOT_DIR/bin/fm-launch-verify.py" verify --receipt "$CASE/readback.json" --generation current \
    --harness claude --worktree "$WT" --session current-session --task concrete-mismatch \
    --expect-root "$CASE/root" --model sonnet --effort high --timeout 0 2>&1); rc=$?
  expect_code 1 "$rc" "a concrete mismatching model pin must still mismatch: $out"
  assert_contains "$out" 'LAUNCH MISMATCH' 'a real non-default pin still reports LAUNCH MISMATCH'
  pass 'default model and effort pins are unrequested; a concrete mismatch still reports LAUNCH MISMATCH'
}

if [ -n "${FM_TEST_ONLY:-}" ]; then
  "$FM_TEST_ONLY"
  exit 0
fi

test_dell_picks_healthy_verified_identity_for_both_andrew_projects
test_linux_picks_from_cswap_xdg_store_without_legacy_backup
test_monitor_default_login_ignores_ambient_profile
test_xdg_stale_stored_login_refuses_before_preparation
test_dell_follows_swapped_credential_identity_not_slot_metadata
test_dell_refuses_unknown_or_stale_monitor_even_with_cached_room
test_dell_monitor_enforces_table_and_total_age_bounds
test_dell_live_cswap_usage_does_not_need_the_monitor
test_dell_monitor_preserves_a_known_live_spend_block
test_explicit_forbidden_account_refuses_before_profile_preparation
test_explicit_allowed_account_keeps_its_choice_despite_preferences
test_explicit_account_refuses_when_seat_is_pinned
test_explicit_account_allows_agreeing_pin_and_refuses_mismatch
test_launch_readback_rejects_the_served_root_not_the_requested_root
test_readback_models_effort_and_incomplete_evidence
test_readback_treats_default_model_and_effort_as_unrequested
test_launch_readback_matches_one_folder_under_two_names
test_orca_launch_readback_stops_a_mismatched_worker

test_rules_pick_the_least_used_allowed_account_and_never_a_forbidden_one
test_a_cswap_launch_trusts_every_added_dir_on_its_own_profile
test_a_project_rule_puts_its_accounts_first
test_modern_preparation_uses_selected_root_and_default
test_modern_failures_do_not_fall_back_or_launch
test_a_stale_stored_login_is_not_treated_as_signed_in
test_a_signin_refusal_tries_the_next_allowed_login_with_room
test_the_per_home_claude_setting_is_refused_under_rules
test_rules_apply_without_terminal_approval
test_malformed_rules_refuse
test_no_headroom_refuses_and_unmeasured_ranks_last
test_a_429_usage_read_does_not_pick_a_last_good_full_login
test_over_95_percent_is_skipped_even_when_it_is_the_least_used
test_a_pool_prefers_login_8_even_when_login_2_is_less_used
test_login_2_below_its_20_percent_cap_is_eligible_in_pool_order
test_login_2_at_its_20_percent_cap_is_skipped
test_comment_limit_and_pool_directives_steer_the_pick
test_an_org_spend_limit_skips_that_login_even_when_its_windows_are_lower
test_the_default_login_account_launches_on_the_default_login
test_a_project_rule_binds_a_secondmate_by_its_home_folder_on_spawn_and_respawn
test_a_missing_reading_does_not_override_a_project_secondmates_assignment
test_a_spent_project_line_falls_through_to_the_pool
test_a_spent_project_line_without_a_pool_falls_through
test_a_pool_does_not_admit_a_project_login_outside_it
test_andrew_pm_prefers_login_2_over_project_secondmates
test_a_missing_reading_does_not_override_a_secondmate_pin_on_respawn
test_an_idle_ok_login_with_no_five_hour_window_counts_as_zero
test_a_fresh_usage_monitor_reading_fills_a_cswap_unread_login
test_a_login_past_its_mark_is_not_chosen_when_cswap_has_no_reading
test_a_single_login_pin_keeps_95_while_multi_login_work_obeys_limit

echo "# all fm-account-rules tests passed"
