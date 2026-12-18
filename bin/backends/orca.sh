#!/usr/bin/env bash
# bin/backends/orca.sh - the Orca terminal session-provider adapter.
#
# Orca owns both the task worktree and the terminal endpoint. Enter, Escape,
# Ctrl+U, and Ctrl+G go as raw control bytes (fm_backend_orca_send_key). Agent state and busy come
# from Orca's own agent listing (fm_backend_orca_agent_probe).
#
# Target string shape: the Orca terminal id accepted by `orca terminal ...`.

# Shared composer-content classifier (empty|pending|unknown, and the fleet-wide
# dead-shell-vs-agent-composer rule). Owned by bin/fm-composer-lib.sh, reused by
# every backend so the decision cannot drift.
# shellcheck source=bin/fm-composer-lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../fm-composer-lib.sh"
# shellcheck source=bin/fm-credential-source-lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../fm-credential-source-lib.sh"
# shellcheck source=bin/fm-agent-process-lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../fm-agent-process-lib.sh"

# fm_backend_orca_bin: resolve the Orca CLI. macOS names it `orca`; Linux names
# it `orca-ide` because GNOME's screen reader owns `orca`. Lookup order:
# `orca-ide` on PATH, then the CLI a paired Orca server's install leaves in
# ~/.orca/cli/bin off PATH, then a bare `orca` on PATH last, so a GNOME `orca`
# never masks either Orca install. A test stub
# shadows any real install only when it sits ahead on PATH as `orca-ide` too.
FM_BACKEND_ORCA_BUNDLE_BIN="${FM_BACKEND_ORCA_BUNDLE_BIN:-${HOME:-}/.orca/cli/bin/orca-ide}"
fm_backend_orca_bin() {
  command -v orca-ide && return 0
  if [ -x "$FM_BACKEND_ORCA_BUNDLE_BIN" ]; then
    printf '%s' "$FM_BACKEND_ORCA_BUNDLE_BIN"
    return 0
  fi
  command -v orca
}

fm_backend_orca_cli() {  # <orca args...>
  local bin
  bin=$(fm_backend_orca_bin) || return 127
  "$bin" "$@"
}

fm_backend_orca_tool_check() {
  fm_backend_orca_bin >/dev/null 2>&1 || { echo "error: backend=orca selected but the Orca CLI was not found: neither 'orca' nor 'orca-ide' is on PATH and $FM_BACKEND_ORCA_BUNDLE_BIN is absent" >&2; return 1; }
}

fm_backend_orca_runtime_check() {
  fm_backend_orca_tool_check || return 1
  local out
  out=$(fm_backend_orca_cli status --json 2>/dev/null) || {
    echo "error: backend=orca selected but 'orca status --json' failed; start Orca and wait for the runtime to be ready" >&2
    return 1
  }
  # shellcheck disable=SC2016  # Single quotes are deliberate: ${...} belongs to the Node snippet.
  printf '%s' "$out" | node -e '
const fs = require("fs");
let data;
try {
  data = JSON.parse(fs.readFileSync(0, "utf8"));
} catch (err) {
  console.error("error: invalid Orca status JSON: " + err.message);
  process.exit(1);
}
if (data.ok === false) {
  const msg = data.error && (data.error.message || data.error.code);
  console.error("error: Orca runtime is not ready" + (msg ? ": " + msg : ""));
  process.exit(1);
}
const r = data.result || {};
const runtime = r.runtime || {};
const reachable = runtime.reachable ?? r.runtimeReachable;
const state = runtime.state || r.runtimeState || "";
if (reachable === true && state === "ready") process.exit(0);
console.error(`error: backend=orca requires a ready Orca runtime (reachable=${String(reachable)}, state=${state || "unknown"})`);
process.exit(1);
'
}

# Snapshot only the explicitly selected tmux session's local environment, never
# its server-global environment or the invoking process. The caller places these
# quoted assignments in its private staged launch file, never terminal input.
# Every allowlisted name must exist in the session; an explicit -NAME record is
# a deliberate unset, and a missing name refuses rather than falling back.
fm_backend_orca_launch_env_args() {  # <tmux-session> <newline-separated names>
  node - "$1" "$2" <<'JS'
const { spawnSync } = require("child_process");
const [session, names] = process.argv.slice(2);
function refuse(name) {
  // Do not echo tmux output or errors: they may contain credential values.
  const required = name === undefined ? "" : ` (required name ${name})`;
  console.error(`error: cannot snapshot configured tmux launch environment${required}; refusing Orca launch`);
  process.exit(1);
}
function read(name) {
  // Without -u, tmux sanitizes values when the client lacks a UTF-8 locale.
  const args = ["-u", "show-environment", "-t", `=${session}`];
  if (name !== undefined) args.push(name);
  // latin1 maps each byte to one code unit, so values that are not valid UTF-8
  // reach the launch file byte for byte instead of as replacement characters.
  const result = spawnSync("tmux", args, {
    encoding: "latin1", timeout: 10000, maxBuffer: 4 * 1024 * 1024,
  });
  if (result.error || result.status !== 0) refuse(name);
  return result.stdout;
}
// Verify the session even for an empty allowlist. Never derive names from raw
// multiline values or tmux's automatically populated update-environment.
read();
const assignments = [];
for (const name of new Set(names.split("\n").filter(Boolean))) {
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) refuse();
  // Read each name separately so embedded/trailing newlines are preserved and
  // a value resembling another NAME=value line cannot supply another variable.
  const output = read(name);
  if (!output.endsWith("\n")) refuse(name);
  const record = output.slice(0, -1);
  if (record === `-${name}`) continue;
  if (!record.startsWith(`${name}=`)) refuse(name);
  const value = record.slice(name.length + 1);
  if (value.includes("\0")) refuse(name);
  assignments.push(`${name}='${value.replace(/'/g, "'\\''")}'`);
}
process.stdout.write(assignments.join(" "), "latin1");
JS
}

# The vault alternative to the tmux snapshot above, with no tmux involved: each
# allowlisted name is read through its declared source in <file>, which
# bin/fm-credential-source-lib.sh owns (schema, adapters, containment). Every
# name must be declared and yield a non-empty value; a refusal names the name,
# never a value. Output has the same shape as the tmux snapshot's.
fm_backend_orca_launch_env_vault_args() {  # <file> <newline-separated names>
  local file=$1 name value problem src
  local -a names=() assignments=()
  while IFS= read -r name; do
    [ -n "$name" ] && names+=("$name")
  done <<<"$2"
  problem=$(fm_credsrc_check "$file" ${names[@]+"${names[@]}"}) || {
    echo "error: config/launch-env-vault: ${problem:-unreadable}; refusing Orca launch" >&2
    return 1
  }
  for name in ${names[@]+"${names[@]}"}; do
    if ! fm_credsrc_declares "$file" "$name"; then
      echo "error: config/launch-env-vault declares no source for allowlisted name $name; refusing Orca launch" >&2
      return 1
    fi
    src=$(fm_credsrc_field "$file" "$name" source)
    if ! fm_credsrc_supported "$src"; then
      echo "error: config/launch-env-vault source $src for $name cannot run on this host; refusing Orca launch" >&2
      return 1
    fi
    if ! value=$(fm_credsrc_read "$file" "$name") || [ -z "$value" ]; then
      echo "error: cannot read $name from its config/launch-env-vault source; refusing Orca launch" >&2
      return 1
    fi
    assignments+=("$name='${value//\'/\'\\\'\'}'")
  done
  local IFS=' '
  printf '%s' "${assignments[*]-}"
}

fm_backend_orca_json_get() {  # <field> ; fields: worktree-id worktree-path terminal-handle worktree-terminal-handle repo-id
  # Terminal handles are accepted only from verified terminal result shapes:
  # result.terminal or a root terminal object with .handle. Undocumented
  # result.id and result.worktree.terminal shapes are ignored until a real Orca
  # smoke run proves them.
  local field=$1
  node -e '
const fs = require("fs");
const field = process.argv[1];
const data = JSON.parse(fs.readFileSync(0, "utf8"));
if (data.ok === false) {
  const msg = data.error && (data.error.message || data.error.code);
  if (msg) console.error(msg);
  process.exit(2);
}
const r = data.result || {};
const wt = r.worktree || r.item || r;
const explicitTerm = r.terminal || null;
const repo = r.repo || r.repository || r;
function scalar(v) {
  return (typeof v === "string" || typeof v === "number") ? String(v) : "";
}
function handle(obj) {
  if (!obj) return "";
  if (typeof obj === "string" || typeof obj === "number") return String(obj);
  return scalar(obj.handle) || "";
}
let v = "";
if (field === "worktree-id") v = wt.id || wt.worktreeId || r.worktreeId || "";
if (field === "worktree-path") v = wt.path || (wt.git && wt.git.path) || r.path || "";
if (field === "terminal-handle") v = handle(explicitTerm || r) || "";
if (field === "worktree-terminal-handle") v = handle(explicitTerm) || "";
if (field === "repo-id") v = repo.id || repo.repoId || r.repoId || "";
if (!v) process.exit(1);
process.stdout.write(String(v));
' "$field"
}

fm_backend_orca_json_ok() {
  node -e '
const fs = require("fs");
const input = fs.readFileSync(0, "utf8").trim();
if (!input) process.exit(0);
let data;
try {
  data = JSON.parse(input);
} catch (err) {
  console.error("invalid Orca JSON: " + err.message);
  process.exit(2);
}
if (data.ok === false) {
  const msg = data.error && (data.error.message || data.error.code);
  if (msg) console.error(msg);
  process.exit(2);
}
'
}

fm_backend_orca_run_json() {
  local out
  out=$("$@") || {
    # Orca also returns error JSON on stdout with a nonzero exit; preserve its
    # diagnostic before callers such as fm-spawn abort the failed send.
    [ -z "$out" ] || printf '%s' "$out" | fm_backend_orca_json_ok >&2
    return 1
  }
  printf '%s' "$out" | fm_backend_orca_json_ok
}

fm_backend_orca_repo_ensure() {  # <project-path> [folder]
  local project=$1 out repo_id
  local -a repo_kind=()
  [ "${2:-}" != folder ] || repo_kind=(--kind folder)
  fm_backend_orca_tool_check || return 1
  out=$(fm_backend_orca_cli repo show --repo "path:$project" --json 2>/dev/null || true)
  if repo_id=$(printf '%s' "$out" | fm_backend_orca_json_get repo-id 2>/dev/null); then
    printf '%s' "$repo_id"
    return 0
  fi
  out=$(fm_backend_orca_cli repo add --path "$project" ${repo_kind[@]+"${repo_kind[@]}"} --json) || return 1
  repo_id=$(printf '%s' "$out" | fm_backend_orca_json_get repo-id) || {
    echo "error: orca repo add did not return a repo id for $project" >&2
    return 1
  }
  printf '%s' "$repo_id"
}

# Both Orca create forms expose the same terminal result. Keep its PID/birth
# capture in one owner rather than losing identity on implicit terminal creation.
fm_backend_orca_record_create_root() {  # <create-record> <handle> <path>; create JSON on stdin
  local record=$1 terminal=$2 path=$3 pid
  pid=$(node -e '
const t = JSON.parse(require("fs").readFileSync(0, "utf8")).result?.terminal;
if (t?.executionHostId !== "local" || !Number.isSafeInteger(t.processId) || t.processId < 1) process.exit(1);
process.stdout.write(String(t.processId));
') || {
    echo "error: Orca create has no verifiable local process identity for $terminal; refusing launch" >&2
    return 1
  }
  python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" record-root "$record" "$terminal" "$pid" "$path" || {
    echo "error: cannot save Orca create process identity for $terminal" >&2
    return 1
  }
}

fm_backend_orca_worktree_create() {  # <project-path> <name> [create-record]
  local project=$1 name=$2 record=${3:-} precreate='' repo_id out wt_id wt_path terminal
  repo_id=$(fm_backend_orca_repo_ensure "$project") || return 1
  if [ -n "$record" ]; then
    precreate="$record.precreate"
    python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" host-snapshot "$precreate" 2>/dev/null || rm -f -- "$precreate"
  fi
  out=$(fm_backend_orca_cli worktree create --repo "id:$repo_id" --name "$name" --no-parent --setup skip --json) || {
    [ -z "$precreate" ] || rm -f -- "$precreate"
    return 1
  }
  wt_id=$(printf '%s' "$out" | fm_backend_orca_json_get worktree-id) || {
    [ -z "$precreate" ] || rm -f -- "$precreate"
    echo "error: orca worktree create did not return a worktree id for $name" >&2
    return 1
  }
  terminal=$(printf '%s' "$out" | fm_backend_orca_json_get worktree-terminal-handle 2>/dev/null || true)
  wt_path=$(printf '%s' "$out" | fm_backend_orca_json_get worktree-path) || {
    [ -z "$precreate" ] || rm -f -- "$precreate"
    echo "error: orca worktree create did not return a path for $name" >&2
    # Missing placement cannot authorize closing the returned terminal. Pass
    # identity back so the caller can preserve recovery or prove safe cleanup.
    if [ -n "$terminal" ]; then
      printf '%s\t\t%s' "$wt_id" "$terminal"
    else
      printf '%s\t' "$wt_id"
    fi
    return 2
  }
  if [ -n "$terminal" ]; then
    [ -z "$precreate" ] || rm -f -- "$precreate"
  fi
  if [ -n "$record" ] && [ -n "$terminal" ] &&
     ! printf '%s' "$out" | fm_backend_orca_record_create_root "$record" "$terminal" "$wt_path"; then
    # Keep the complete recovery identity on a failed save, just as for an
    # unavailable worktree path; only the caller owns proof-gated abort cleanup.
    printf '%s\t%s\t%s' "$wt_id" "$wt_path" "$terminal"
    return 2
  fi
  printf '%s\t%s' "$wt_id" "$wt_path"
  [ -z "$terminal" ] || printf '\t%s' "$terminal"
}

# Reclaim the recorded terminal, or a pane with its exact live native session.
# Placement and a sole shell are never identity. The kernel picker owns proof.
# Orca lists a live PTY as orphaned when its renderer tab/leaf is not
# mounted (typical after an app restart). connected still means the PTY
# accepts input; terminal switch remounts that unique pane, then the
# listing must show orphaned false. Exit 3 means no live candidate is left
# (none listed, or only other seats' panes running another session);
# every ambiguous/incomplete answer refuses (1), never authorizing a
# fresh terminal beside a restored one.
fm_backend_orca_restore_pick() {  # <worktree-id> <path> <recorded-handle> [harness session] -> handle<TAB>true|false
  python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" restore-pick "$@"
}

fm_backend_orca_restore_target() {  # <worktree-id> <path> <recorded-handle> [harness session]
  local out pick handle orphaned rc=0
  out=$(fm_backend_orca_cli terminal list --worktree "id:$1" --json) || return 1
  pick=$(printf '%s' "$out" | fm_backend_orca_restore_pick "$@" 2>/dev/null) || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -ne 3 ] && fm_backend_orca_prune_empty "$1" "$2" "$3" "$out"; then
      out=$(fm_backend_orca_cli terminal list --worktree "id:$1" --json) || return 1
      pick=$(printf '%s' "$out" | fm_backend_orca_restore_pick "$@") || return
    else
      [ "$rc" -eq 3 ] || printf '%s' "$out" | fm_backend_orca_restore_pick "$@" >/dev/null
      return "$rc"
    fi
  fi
  handle=${pick%%$'\t'*}
  orphaned=${pick#*$'\t'}
  if [ "$orphaned" = true ]; then
    out=$(fm_backend_orca_cli terminal switch --terminal "$handle" --json) || return 1
    printf '%s' "$out" | fm_backend_orca_json_ok || return 1
    out=$(fm_backend_orca_cli terminal list --worktree "id:$1" --json) || return 1
    pick=$(printf '%s' "$out" | fm_backend_orca_restore_pick "$@") || return 1
    [ "${pick%%$'\t'*}" = "$handle" ] || return 1
    [ "${pick#*$'\t'}" = false ] || return 1
  fi
  fm_backend_orca_prune_empty "$1" "$2" "$handle" "$out" || true
  printf '%s' "$handle"
}

# Agent proof uses exact kernel environment/session. Restored-shell proof is
# read-only: a create PID/birth or exact handle binds its kernel process tree.
fm_backend_orca_exact_agent_state() {  # <handle> <claude|codex> [session-id], or shell <pid> <tty> <path>
  python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" "$@"
}

# A shell-only process tree and bare frame cannot distinguish PS1 from PS2:
# readline can clear an unfinished command to the identical prompt. Current
# read-only evidence supplies no positive parser/input-state witness. Retain
# and alert rather than guess from output/history or type a probe. This gate
# covers both destructive cleanup and writing a launch into a restored shell.
fm_backend_orca_empty_shell() {  # <handle> <worktree-id> <path> [create-record]
  fm_backend_orca_seat_alert empty "$1" \
    "Orca seat ${ID:-$1} in workspace $2 retained terminal $1: primary-prompt and empty input state are unproven; no probe, launch or close was sent." >&2 || true
  return 1
}

# A seat whose recorded terminal is gone can reuse the pane Orca restored for
# it under a new handle, keeping its sidebar slot, only when every fact is read
# live: the sole connected pane in the seat's workspace carries the seat's
# title and no other live terminal does, the recorded handle (when different)
# reads stale or exited, no agent is listed for it, its process tree is shell
# only, and no agent process works in the workspace. Prints the handle.
# Unfinished shell input is not proven here; spawn interrupts the shell
# before its first launch input (spawn_orca_adoption_check).
fm_backend_orca_vacant_restore() {  # <worktree-id> <path> <recorded-handle> <title>
  local out handle
  [ -n "${4:-}" ] || return 1
  out=$(fm_backend_orca_cli terminal list --json) || return 1
  handle=$(printf '%s' "$out" | python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" vacant-pick "$1" "$2" "$4") || return 1
  if [ "$handle" != "$3" ]; then
    case "$(fm_backend_orca_terminal_status "$3")" in stale|exited) ;; *) return 1 ;; esac
  fi
  [ "$(fm_backend_orca_agent_state "$handle")" = dead ] || return 1
  ! fm_backend_orca_local_agent_in "$2" || return 1
  printf '%s' "$handle"
}

fm_backend_orca_restore_shell() {  # <handle> <worktree-id> <path> <harness> [seat-title]
  [ "$(fm_backend_orca_vacant_restore "$2" "$3" "$1" "${5:-}" 2>/dev/null)" = "$1" ] && return 0
  fm_backend_orca_empty_shell "$1" "$2" "$3"
}

# No supported primary-input witness currently permits whole-tab removal.
# Keep the shared admission gate, not an unreachable destructive close path.
fm_backend_orca_close_empty() {  # <handle> <worktree-id> <path> [create-record]
  fm_backend_orca_empty_shell "$@"
}

# Close ONLY a superseded terminal that Firstmate itself just replaced and
# proved agent-free (or already exited). Never touches another handle, refuses
# when the old handle still shows a live/unverified agent or matches the
# replacement handle, uses `--tab` only when replace-close-mode proves the old
# handle is the sole pane in its tab (falling back to pane-only close on a
# split/mixed tab so sibling panes such as companion tabs stay open), and
# proves removal before returning.
fm_backend_orca_close_replaced_terminal() {  # <old-handle> <worktree-id> <path> <new-handle>
  local old=${1:-} worktree_id=${2:-} path=${3:-} new=${4:-}
  local checker state out mode_line tab_id='' close_out close_rc=0 i reason='' list_out dir
  local -a close_args=(terminal close --terminal "$old")
  local -a absent_args=("$old")
  checker="${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py"
  if [[ ! "$old" =~ ^term[_-][A-Za-z0-9_-]+$ ]] || [ -z "$worktree_id" ] || [ -z "$path" ]; then
    echo "error: refusing to close unverified Orca terminal handle '${old:-none}'" >&2
    return 1
  fi
  if [ -n "$new" ] && [ "$old" = "$new" ]; then
    echo "error: refusing to close Orca terminal $old because it matches the replacement handle" >&2
    return 1
  fi
  fm_backend_orca_tool_check || return 1
  state=$(FM_BACKEND_ORCA_EXACT_HANDLE_ONLY=1 fm_backend_orca_agent_state "$old")
  case "$state" in
    dead|missing) ;;
    *)
      echo "error: refusing to close superseded Orca terminal $old while its agent state reads '$state'" >&2
      return 1
      ;;
  esac
  out=$(fm_backend_orca_cli terminal list --worktree "id:$worktree_id" --include-visual-layouts --json 2>/dev/null) || {
    echo "error: could not list Orca terminals in workspace $worktree_id before closing $old" >&2
    return 1
  }
  mode_line=$(printf '%s' "$out" | python3 "$checker" replace-close-mode "$old" "$worktree_id" "$path" 2>/dev/null) || {
    echo "error: refusing to close Orca terminal $old: placement in workspace $worktree_id could not be proven" >&2
    return 1
  }
  case "$mode_line" in
    absent)
      if reason=$(fm_backend_orca_terminal_closed "$old"); then
        dir=$(fm_backend_orca_scrollback_dir "$old") && rm -rf -- "$dir"
        fm_backend_orca_alert_clear empty "$old" || true
        return 0
      fi
      echo "error: Orca terminal $old is absent from workspace listing but closure was not proven: $reason" >&2
      return 1
      ;;
    tab$'\t'*)
      tab_id=${mode_line#*$'\t'}
      close_args+=(--tab)
      absent_args+=("$tab_id")
      ;;
    pane)
      ;;
    *)
      echo "error: unrecognized Orca close mode for $old" >&2
      return 1
      ;;
  esac
  close_out=$(fm_backend_orca_cli "${close_args[@]}" --json 2>/dev/null) || close_rc=$?
  if ! printf '%s' "$close_out" | node -e '
let d;
try { d = JSON.parse(require("fs").readFileSync(0, "utf8")); } catch (err) { process.exit(1); }
if (d && d.ok === true) process.exit(0);
if (d && d.ok === false && d.error && d.error.code === "terminal_handle_stale") process.exit(0);
process.exit(1);
' 2>/dev/null; then
    echo "error: orca terminal close failed for superseded terminal $old (rc=$close_rc)" >&2
    return 1
  fi
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if reason=$(fm_backend_orca_terminal_closed "$old") \
      && list_out=$(fm_backend_orca_cli terminal list --worktree "id:$worktree_id" --include-visual-layouts --json 2>/dev/null) \
      && printf '%s' "$list_out" | python3 "$checker" replace-tab-absent "${absent_args[@]}" >/dev/null 2>&1; then
      dir=$(fm_backend_orca_scrollback_dir "$old") && rm -rf -- "$dir"
      fm_backend_orca_alert_clear empty "$old" || true
      return 0
    fi
    [ "$i" = 10 ] || sleep 0.2
  done
  echo "error: superseded Orca terminal $old did not close cleanly: ${reason:-still listed in Orca}" >&2
  return 1
}

# Namespace removal can close terminals too. Only a complete, empty inventory
# permits it; even a disconnected terminal prevents abort-time removal.
fm_backend_orca_workspace_empty() {  # <worktree-id>
  local out checker
  checker="${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py"
  out=$(fm_backend_orca_cli terminal list --worktree "id:$1" --include-visual-layouts --json) || return 1
  printf '%s' "$out" | python3 "$checker" workspace-empty "$1"
}

# Retain any unprovable pane and send a single durable alert for the episode.
# A successful later proof clears the episode marker so another loss can alert.
fm_backend_orca_seat_alert() (  # <kind> <identity> <message> [bot]
  local state=${FM_STATE_OVERRIDE:-${FM_HOME:-}/state} key marker home=${FM_HOME:-} parent i episode
  # shellcheck source=bin/fm-wake-lib.sh
  . "${BASH_SOURCE[0]%/*}/../fm-wake-lib.sh"
  [ -n "$home" ] && [ -d "$state" ] || { echo "warning: $3" >&2; return 0; }
  key=$(printf '%s\n%s' "$1" "$2" | shasum -a 256 | awk '{print $1}') || return 1
  marker="$state/.orca-alert-$key"
  fm_lock_try_acquire "$marker.lock" || return 0
  trap 'fm_lock_release "$marker.lock" || true' EXIT
  [ ! -e "$marker" ] || return 0
  if [ ! -f "$marker.episode" ]; then
    printf '%s.%s.%s\n' "$(date +%s)" "$$" "$RANDOM" > "$marker.episode" || return 1
  fi
  IFS= read -r episode < "$marker.episode" || return 1
  # Follow only explicit local parent bindings; no personal home is hardcoded.
  # shellcheck source=bin/fm-secondmate-parent-lib.sh
  . "${BASH_SOURCE[0]%/*}/../fm-secondmate-parent-lib.sh"
  for ((i = 0; i < 16; i++)); do
    fm_secondmate_parent_record_parse "$home/.fm-secondmate-parent" || break
    [ "$FM_SECONDMATE_PARENT_ROUTE" = local ] || break
    parent=$FM_SECONDMATE_PARENT_HOME
    [ "$parent" != "$home" ] || break
    home=$parent
  done
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    bash "${BASH_SOURCE[0]%/*}/../fm-inbox.sh" note --request-id "orca-$key-$episode" "$3" >/dev/null || return 1
  if [ "${4:-}" = bot ] && [ ! -e "$marker.bot" ]; then
    # Mail cannot be replayed safely after an ambiguous transport failure.
    # Record the attempt first; main's durable alert owns any failed delivery.
    : > "$marker.bot" || return 1
    fm_backend_orca_run_json fm_backend_orca_cli orchestration send --to bot:firstmate --type status \
      --subject 'Orca seat lost its pin' --body "$3" --json >/dev/null || return 1
  fi
  : > "$marker"
)

# shellcheck disable=SC2031 # seat_alert's subshell deliberately keeps its FM_HOME default local
fm_backend_orca_alert_clear() {  # <kind> <identity>
  local state=${FM_STATE_OVERRIDE:-${FM_HOME:-}/state} key
  [ -n "${FM_STATE_OVERRIDE:-${FM_HOME:-}}" ] && [ -d "$state" ] || return 0
  key=$(printf '%s\n%s' "$1" "$2" | shasum -a 256 | awk '{print $1}') || return 1
  rm -f "$state/.orca-alert-$key" "$state/.orca-alert-$key.episode" "$state/.orca-alert-$key.bot"
}

# Orca exposes isPinned but no ordering or pinned-group mutation. Snapshot
# before and after lifecycle work; never change the user's pin/tab order.
fm_backend_orca_pin_read() {  # <worktree-id> -> true|false
  local out
  out=$(fm_backend_orca_cli worktree show --worktree "id:$1" --json) || return 1
  printf '%s' "$out" | node -e '
const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
const w = d.result?.worktree;
if (d.ok !== true || w?.id !== process.argv[1] || typeof w.isPinned !== "boolean") process.exit(1);
process.stdout.write(String(w.isPinned));
' "$1"
}

fm_backend_orca_pin_begin() {  # <worktree-id> <seat>
  FM_ORCA_PIN_WORKTREE=$1 FM_ORCA_PIN_SEAT=$2
  FM_ORCA_PIN_BEFORE=$(fm_backend_orca_pin_read "$1") || FM_ORCA_PIN_BEFORE=unknown
}

fm_backend_orca_pin_end() {
  [ -n "${FM_ORCA_PIN_WORKTREE:-}" ] || return 0
  local after
  after=$(fm_backend_orca_pin_read "$FM_ORCA_PIN_WORKTREE") || after=unknown
  if [ "$after" = true ]; then
    fm_backend_orca_alert_clear pin "$FM_ORCA_PIN_WORKTREE" || true
  elif [ "${FM_ORCA_PIN_BEFORE:-unknown}" = true ] && [ "$after" = false ]; then
    fm_backend_orca_seat_alert pin "$FM_ORCA_PIN_WORKTREE" \
      "Orca seat $FM_ORCA_PIN_SEAT workspace $FM_ORCA_PIN_WORKTREE lost its pin during relaunch/restore. John must restore it to its original pinned group (the CLI exposes isPinned, not the group name); Firstmate did not change pin order." bot || true
  elif [ "$after" = unknown ]; then
    echo "warning: could not verify Orca pin state for seat $FM_ORCA_PIN_SEAT workspace $FM_ORCA_PIN_WORKTREE" >&2
  fi
}

fm_backend_orca_prune_empty() {  # <worktree-id> <path> <keep-handle> [listing]
  local out=${4:-} handles handle closed=0
  [ -n "$out" ] || out=$(fm_backend_orca_cli terminal list --worktree "id:$1" --json) || return 1
  handles=$(printf '%s' "$out" | python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" cleanup-candidates "$1" "$2" "$3") || return 1
  while IFS= read -r handle; do
    [ -n "$handle" ] || continue
    if fm_backend_orca_close_empty "$handle" "$1" "$2"; then
      fm_backend_orca_alert_clear empty "$handle" || true
      closed=1
    else
      fm_backend_orca_seat_alert empty "$handle" "Orca seat ${ID:-$3} in workspace $1 retained terminal $handle: its empty shell could not be proven; no probe or close was sent." >&2 || true
    fi
  done <<< "$handles"
  [ "$closed" -eq 1 ]
}

# Resolve the first terminal of a just-created task worktree when create
# omitted its handle (Orca 1.4.282). Reuse it only with its kernel identity
# saved to the create record (preferring exact ORCA_TERMINAL_HANDLE attribution,
# falling back when a pre-create kernel snapshot is present to the sole newly
# born env-hidden PTY login-shell session working in the new worktree with no
# other user process there, and waiting briefly for shell startup); empty or
# unbindable falls back to explicit creation, while an unreadable, truncated,
# ambiguous, or misplaced inventory refuses.
# Never use this discovery for a secondmate home or an existing task relaunch.
FM_BACKEND_ORCA_FIRST_TERMINAL_WAIT_S=${FM_BACKEND_ORCA_FIRST_TERMINAL_WAIT_S:-3}
fm_backend_orca_worktree_terminal() {  # <new-worktree-id> <path> <create-record> -> handle or empty
  local worktree_id=$1 path=$2 record=$3 precreate="$3.precreate" out handle
  local -a extra=()
  out=$(fm_backend_orca_cli terminal list --worktree "id:$worktree_id" --json) || {
    rm -f -- "$precreate"
    echo "error: cannot list the new Orca worktree's terminals; refusing another terminal" >&2
    return 1
  }
  handle=$(printf '%s' "$out" | node -e '
function refuse() {
  console.error("error: cannot identify a sole terminal in the new Orca worktree; refusing another terminal");
  process.exit(1);
}
let d;
try { d = JSON.parse(require("fs").readFileSync(0, "utf8")); } catch (err) { refuse(); }
const terminals = d && d.result && d.result.terminals;
if (!d || d.ok !== true || d.result.truncated === true || !Array.isArray(terminals) || terminals.length > 1) refuse();
if (terminals.length === 0) process.exit(0);
const t = terminals[0];
if (!t || t.worktreeId !== process.argv[1] || typeof t.handle !== "string" ||
    !t.handle || /[\s\x00-\x1f\x7f]/.test(t.handle)) refuse();
process.stdout.write(t.handle);
' "$worktree_id") || {
    rm -f -- "$precreate"
    return 1
  }
  if [ -z "$handle" ]; then
    rm -f -- "$precreate"
    return 0
  fi
  [ ! -f "$precreate" ] || extra=("$precreate")
  if ! FM_BACKEND_ORCA_FIRST_TERMINAL_WAIT_S="$FM_BACKEND_ORCA_FIRST_TERMINAL_WAIT_S" \
    python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" handle-root "$record" "$handle" "$path" ${extra[@]+"${extra[@]}"}; then
    rm -f -- "$precreate"
    echo "warning: no process identity binds Orca terminal $handle; opening a terminal explicitly" >&2
    return 0
  fi
  rm -f -- "$precreate"
  printf '%s' "$handle"
}

fm_backend_orca_terminal_create() {  # <worktree-id> <title> [create-record]
  local worktree_id=$1 title=$2 record=${3:-} out terminal
  fm_backend_orca_tool_check || return 1
  out=$(fm_backend_orca_cli terminal create --worktree "id:$worktree_id" --title "$title" --json) || return 1
  terminal=$(printf '%s' "$out" | fm_backend_orca_json_get terminal-handle) || {
    echo "error: orca terminal create did not return a terminal handle for $title" >&2
    return 1
  }
  if [ -n "$record" ] &&
     ! printf '%s' "$out" | fm_backend_orca_record_create_root "$record" "$terminal" "${worktree_id#*::}"; then
    # The allocation exists even though it cannot be launched. Preserve its
    # handle for the caller's proof-gated abort and retained-terminal alert.
    printf '%s' "$terminal"
    return 2
  fi
  printf '%s' "$terminal"
}

# Close only proven-empty extras, even in a newly created worktree: configured
# default tabs can hold live work. Unprovable terminals stay open and alert.
fm_backend_orca_close_foreign_terminals() {  # <worktree-id> <keep-handle> [path]
  local worktree_id=$1 keep=$2 path=${3:-} out
  [ -n "$worktree_id" ] && [ -n "$keep" ] || return 1
  if [ -z "$path" ]; then
    out=$(fm_backend_orca_cli worktree show --worktree "id:$worktree_id" --json) || return 1
    path=$(printf '%s' "$out" | fm_backend_orca_json_get worktree-path) || return 1
  fi
  out=$(fm_backend_orca_cli terminal list --worktree "id:$worktree_id" --json) || return 1
  printf '%s' "$out" | fm_backend_orca_json_ok || return 1
  # Parse completeness before ignoring the no-shell-closed return code.
  printf '%s' "$out" | python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" cleanup-candidates "$worktree_id" "$path" "$keep" >/dev/null || return 1
  fm_backend_orca_prune_empty "$worktree_id" "$path" "$keep" "$out" || true
}

# fm_backend_orca_fresh_shell_verdict: classify one drawn screen of a terminal
# spawn has just created and not yet typed into. Prints one word:
#   shell    a candidate shell screen: one or two nonblank rows,
#            none of the shapes below
#   empty    nothing drawn yet
#   tmux     a tmux status row (`[session] 0:win`, ` 1:win `, first or last
#            row) or a tmux session-picker row (`(0) + session: 1 windows`)
#   foreign  box-drawing chrome, an agent composer the shared classifier
#            recognizes (`❯`, `›` ...), or more rows than a bare prompt draws
# The screen alone never proves ownership: fm_backend_orca_fresh_shell pairs
# it with Orca's own account of the terminal.
fm_backend_orca_fresh_shell_verdict() {  # <screen>
  local row first='' last='' rows=0
  local status_re='^ *(\[[^]]*\] +)?[0-9]+:[^ ]' picker_re='^\([0-9]+\) +[-+] '
  while IFS= read -r row; do
    case "$row" in *[![:space:]]*) ;; *) continue ;; esac
    rows=$((rows + 1))
    [ -n "$first" ] || first=$row
    last=$row
    if [[ $row =~ $picker_re ]]; then printf 'tmux'; return 0; fi
    # Whole UTF-8 sequences, never a bracket set, which would match single bytes.
    case "$row" in
      *─* | *━* | *│* | *┃* | *┌* | *┐* | *└* | *┘* | *╭* | *╮* | *╰* | *╯* | *├* | *┤* | *═* | *║*)
        printf 'foreign'; return 0 ;;
    esac
  done <<<"$1"
  [ "$rows" -gt 0 ] || { printf 'empty'; return 0; }
  if [[ $first =~ $status_re ]] || [[ $last =~ $status_re ]]; then printf 'tmux'; return 0; fi
  [ "$rows" -le 2 ] || { printf 'foreign'; return 0; }
  case "$(fm_composer_classify_screen "$(fm_backend_orca_composer_caps)" "$1")" in
    empty | pending | pending-unproven) printf 'foreign'; return 0 ;;
  esac
  printf 'shell'
}

# fm_backend_orca_owner: Orca's own account of a new terminal. Prints `owned`
# when `orca terminal show` places it in <worktree-id> and `orca agent list`
# names no agent on its pane; otherwise a short reason.
fm_backend_orca_owner() {  # <terminal-id> <worktree-id>
  local terminal=$1 expected=$2 out pane worktree state
  out=$(fm_backend_orca_cli terminal show --terminal "$terminal" --json 2>/dev/null) || { printf 'show-failed'; return 0; }
  pane=$(printf '%s' "$out" | fm_backend_orca_agent_json pane 2>/dev/null) || { printf 'show-unreadable'; return 0; }
  worktree=${pane%%$'\t'*}
  pane=${pane#*$'\t'}
  [ "$worktree" = "$expected" ] || { printf 'other-worktree'; return 0; }
  out=$(fm_backend_orca_cli agent list --worktree "id:$worktree" --json 2>/dev/null) || { printf 'agent-list-failed'; return 0; }
  state=$(printf '%s' "$out" | fm_backend_orca_agent_json state "$pane" 2>/dev/null) || { printf 'agent-list-unreadable'; return 0; }
  [ "$state" = none ] || { printf 'agent-%s' "$state"; return 0; }
  printf 'owned'
}

# fm_backend_orca_fresh_shell: before spawn types its first key into a new
# terminal, require Orca to vouch for it and its screen to be a bare prompt.
# A login profile can exec something else first - an ssh-keyed `tmux attach`
# once turned a new Orca terminal into a client of a live tmux session, and
# every key typed went to that session's pane. Spawn sets no prompt; the
# freshness guard is Orca's placement and agent listing (fm_backend_orca_owner)
# plus the same
# `shell` screen read twice in a row. Refuses at once on tmux, a foreign
# screen, or an Orca account that is not `owned`, and after
# FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S on an empty, unreadable or unsettled
# screen. Sends nothing in every case.
FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S=${FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S:-20}
fm_backend_orca_fresh_shell() {  # <terminal-id> <orca-worktree-id>
  local terminal=$1 expected=$2 screen='' prev='' verdict=unreadable i tries owner=unchecked
  tries=$((FM_BACKEND_ORCA_FRESH_SHELL_WAIT_S * 2))
  for ((i = 0; i <= tries; i++)); do
    [ "$i" -eq 0 ] || sleep 0.5
    if ! screen=$(fm_backend_orca_screen_read "$terminal" --logical 2>/dev/null); then
      verdict=unreadable prev=''
      continue
    fi
    verdict=$(fm_backend_orca_fresh_shell_verdict "$screen")
    case "$verdict" in
      tmux | foreign) break ;;
      shell)
        if [ "$screen" = "$prev" ]; then
          owner=$(fm_backend_orca_owner "$terminal" "$expected")
          [ "$owner" != owned ] || return 0
          break
        fi
        prev=$screen
        ;;
      *) prev='' ;;
    esac
  done
  [ "$verdict" != shell ] || [ "$owner" != unchecked ] || verdict='shell, never settled'
  local row=${screen:-}
  row=${row##*$'\n'}
  echo "error: refusing to send to Orca terminal $terminal: it is not proven to be the plain shell spawn just created (screen: $verdict; orca: $owner; last row: '${row:0:80}'); nothing was typed" >&2
  return 1
}

fm_backend_orca_send_text_line() {  # <terminal-id> <text>
  local terminal=$1 text=$2
  fm_backend_orca_tool_check || return 1
  fm_backend_orca_run_json fm_backend_orca_cli terminal send --terminal "$terminal" --text "$text" --enter --json
}

fm_backend_orca_send_literal() {  # <terminal-id> <text>
  local terminal=$1 text=$2
  fm_backend_orca_tool_check || return 1
  fm_backend_orca_run_json fm_backend_orca_cli terminal send --terminal "$terminal" --text "$text" --json
}

# fm_backend_orca_remove_worktree: release the worktree. Orca keeps its branch
# unless asked; the caller passes delete-branch only when its own landed-work
# test has passed, and Orca then still keeps a branch it cannot prove merged,
# answering with result.preservedBranch, which is named on stderr.
fm_backend_orca_remove_worktree() {  # <worktree-id> [delete-branch]
  local worktree_id=${1:-} out
  local -a args=(--force)
  [ -n "$worktree_id" ] || { echo "error: missing Orca worktree id; cannot remove worktree" >&2; return 1; }
  [ "${2:-}" != delete-branch ] || args+=(--delete-branch)
  fm_backend_orca_tool_check || return 1
  out=$(fm_backend_orca_cli worktree rm --worktree "id:$worktree_id" "${args[@]}" --json) || return 1
  printf '%s' "$out" | fm_backend_orca_json_ok || return 1
  # shellcheck disable=SC2016  # Single quotes are deliberate: ${...} belongs to the Node snippet.
  printf '%s' "$out" | node -e '
const r = JSON.parse(require("fs").readFileSync(0, "utf8")).result || {};
const b = r.preservedBranch;
if (b && b.branchName) console.error(`note: Orca kept branch ${b.branchName} because it cannot prove that branch merged`);
' || true
}

fm_backend_orca_worktree_path() {
  local worktree_id=${1:-} out path
  [ -n "$worktree_id" ] || { echo "error: missing Orca worktree id; cannot resolve worktree path" >&2; return 1; }
  fm_backend_orca_tool_check || return 1
  out=$(fm_backend_orca_cli worktree show --worktree "id:$worktree_id" --json) || return 1
  path=$(printf '%s' "$out" | fm_backend_orca_json_get worktree-path) || {
    echo "error: orca worktree show did not return a path for $worktree_id" >&2
    return 1
  }
  printf '%s' "$path"
}

# fm_backend_orca_home_worktree: the Orca workspace a secondmate seat's terminal
# opens in. A seat has no task worktree, so its home folder is registered as an
# Orca folder project (git or not) and the project's root entry, whose id is
# `<repo id>::<home>`, is used. Orca refuses to delete a project root, and
# Firstmate never asks it to. Prints the entry id; refuses when Orca resolves the
# home to an entry at another path.
fm_backend_orca_home_worktree() {  # <home-path>
  local home=$1 out wt_id wt_path
  fm_backend_orca_repo_ensure "$home" folder >/dev/null || return 1
  out=$(fm_backend_orca_cli worktree show --worktree "path:$home" --json) || return 1
  if ! wt_id=$(printf '%s' "$out" | fm_backend_orca_json_get worktree-id) \
    || ! wt_path=$(printf '%s' "$out" | fm_backend_orca_json_get worktree-path); then
    echo "error: orca worktree show did not return an id and path for home $home" >&2
    return 1
  fi
  if ! python3 "${BASH_SOURCE[0]%/*}/../fm_path_identity.py" same "$wt_path" "$home" \
    || ! python3 "${BASH_SOURCE[0]%/*}/../fm_path_identity.py" same "${wt_id#*::}" "$home"; then
    echo "error: Orca resolved home $home to workspace $wt_id at $wt_path; refusing to open a seat there" >&2
    return 1
  fi
  printf '%s' "$wt_id"
}

# fm_backend_orca_screen_read: the terminal as Orca draws it now, never the
# accumulated output stream. `orca terminal read` without --screen replays
# everything printed - repainted lines stack as fragments, cursor-drawn spaces
# vanish, and a cleared startup banner comes back - so every adapter read asks
# for the drawn screen. A read whose reported source is not `screen` (a stream
# read, `screen-unavailable` falling back to the stream, or a host predating the
# field) is refused rather than passed off as the screen. The drawn screen has
# no scrollback, and Orca omits its blank rows. --logical joins each row Orca
# marks wrapped onto the row above, so a long line counts once at any width.
fm_backend_orca_screen_read() {  # <terminal-id> [--logical] [orca read args...]
  local terminal=$1 out fold=''
  shift
  [ "${1:-}" != --logical ] || { fold=logical; shift; }
  fm_backend_orca_tool_check || return 1
  out=$(fm_backend_orca_cli terminal read --terminal "$terminal" --screen "$@" --json) || return 1
  fm_backend_orca_json_text "$out" "$fold"
}

# fm_backend_orca_scrollback_dir: where a standard launch in <terminal-id>
# records its output (bin/fm-orca-scrollback.py owns the recording). Keyed by
# the handle so a capture needs nothing but the terminal; refuses a handle that
# is not a plain path atom.
fm_backend_orca_scrollback_dir() {  # <terminal-id>
  case "$1" in ''|.*|*[!A-Za-z0-9._-]*) return 1 ;; esac
  printf '%s/.local/state/firstmate/orca-scrollback/%s' "$HOME" "$1"
}

# fm_backend_orca_capture: the bottom <lines> rows of the drawn screen; with
# --screen, Orca's --limit keeps the last rows. When <lines> exceeds the
# recorded screen height, the rendered rows that scrolled above it are rebuilt
# from the launch recording and placed above the drawn screen, as tmux's
# capture returns history; without a recording the screen is all there is.
fm_backend_orca_capture() {  # <terminal-id> <lines>
  local lines=${2:-40} dir rows history screen
  # The height test stays in shell so frequent screen-sized polls start no python.
  if dir=$(fm_backend_orca_scrollback_dir "$1") && read -r _ rows 2>/dev/null < "$dir/size" \
    && [ "$lines" -gt "${rows:-0}" ] 2>/dev/null \
    && history=$(python3 "${BASH_SOURCE[0]%/*}/../fm-orca-scrollback.py" history "$dir" "$lines" 2>/dev/null) \
    && [ -n "$history" ]; then
    screen=$(fm_backend_orca_screen_read "$1" --limit "$lines") || return 1
    printf '%s\n%s\n' "$history" "$screen" | tail -n "$lines"
    return 0
  fi
  fm_backend_orca_screen_read "$1" --limit "$lines"
}

# fm_backend_orca_visible_capture: the whole drawn screen (no --limit), which
# is the viewport by construction. Listed in FM_BACKEND_VISIBLE_CAPTURE.
fm_backend_orca_visible_capture() {  # <terminal-id> [expected-label]
  fm_backend_orca_screen_read "$1"
}

# fm_backend_orca_target_ready: existence only, through a plain read, so a live
# terminal whose screen Orca cannot render is not reported gone. A terminal
# Orca reads as exited has ended, so it no longer exists as an endpoint.
fm_backend_orca_target_ready() {  # <terminal-id>
  local out
  fm_backend_orca_tool_check || return 1
  out=$(fm_backend_orca_cli terminal read --terminal "$1" --limit 1 --json) || return 1
  printf '%s' "$out" | fm_backend_orca_json_ok || return 1
  [ "$(printf '%s' "$out" | fm_backend_orca_agent_json terminal-status 2>/dev/null)" != exited ]
}

# fm_backend_orca_terminal_status: running|exited from Orca's plain read, stale
# when Orca refuses the handle as terminal_handle_stale (the handle names no
# terminal on this Orca), or unreadable for any other answer or failure.
fm_backend_orca_terminal_status() {  # <terminal-id>
  local out
  out=$(fm_backend_orca_cli terminal read --terminal "$1" --limit 1 --json 2>/dev/null) || true
  printf '%s' "$out" | fm_backend_orca_agent_json terminal-status 2>/dev/null || printf 'unreadable'
}

# fm_backend_orca_agent_json: the JSON reads behind the agent probe.
#   terminal-status  read JSON  -> running|exited|stale (fails otherwise)
#   pane             show JSON  -> "<worktree-id>\t<tab-id>:<leaf-id>"
#   local-path       show JSON  -> the terminal's worktree folder, only when it
#                                  runs on this machine (fails otherwise)
#   local-live <h>   show JSON  -> "<worktree-id>\t<worktree-path>", only when
#                                  handle <h> is local, connected, and writable
#   sole-live <h>    terminal list JSON -> "ok" only when the non-truncated
#                                  listing has <h> as its sole live connected terminal
#   state <pane-key> list JSON  -> the newest terminal agent's state on that
#                                  pane, or none when Orca lists no agent there
#   live-terminals  terminal list JSON -> how many live-agent candidates
#                    Orca lists (connected other than false; a leftover
#                    connected=false restored tab is not a live endpoint)
#   listed-terminals terminal list JSON -> "<handle>\t<worktreeId>" per live
#                    terminal that carries both fields; malformed rows skipped
fm_backend_orca_agent_json() {  # <mode> [pane-key]
  node -e '
const fs = require("fs");
const [mode, pane] = process.argv.slice(1);
let data;
try { data = JSON.parse(fs.readFileSync(0, "utf8")); } catch (err) { process.exit(1); }
if (!data || typeof data !== "object") process.exit(1);
const r = data.result || {};
if (mode === "terminal-status") {
  if (data.ok === false) {
    if (data.error && data.error.code === "terminal_handle_stale") { process.stdout.write("stale"); process.exit(0); }
    process.exit(1);
  }
  const s = r.terminal && r.terminal.status;
  if (s === "running" || s === "exited") { process.stdout.write(s); process.exit(0); }
  process.exit(1);
}
if (data.ok === false) process.exit(1);
if (mode === "pane") {
  const t = r.terminal || {};
  const ok = (v) => typeof v === "string" && v !== "" && !/[\t\n]/.test(v);
  if (!ok(t.worktreeId) || !ok(t.tabId) || !ok(t.leafId)) process.exit(1);
  process.stdout.write(t.worktreeId + "\t" + t.tabId + ":" + t.leafId);
  process.exit(0);
}
if (mode === "local-path") {
  const t = r.terminal || {};
  const p = t.worktreePath;
  if (t.executionHostId !== "local" || typeof p !== "string" || !p.startsWith("/") || /[\t\n]/.test(p)) process.exit(1);
  process.stdout.write(p);
  process.exit(0);
}
if (mode === "local-live") {
  const t = r.terminal || {};
  const ok = (v) => typeof v === "string" && v !== "" && !/[\t\n]/.test(v);
  const p = t.worktreePath;
  if (t.executionHostId !== "local" || t.connected !== true || t.writable !== true
      || !ok(t.worktreeId) || typeof p !== "string" || !p.startsWith("/") || /[\t\n]/.test(p)) process.exit(1);
  if (pane && t.handle !== pane) process.exit(1);
  process.stdout.write(t.worktreeId + "\t" + p);
  process.exit(0);
}
if (mode === "sole-live") {
  if (!Array.isArray(r.terminals) || r.truncated === true || !pane) process.exit(1);
  const live = r.terminals.filter((t) => t && typeof t === "object" && t.connected !== false);
  if (live.length !== 1 || live[0].handle !== pane || live[0].connected !== true) process.exit(1);
  process.stdout.write("ok");
  process.exit(0);
}
if (mode === "live-terminals") {
  if (!Array.isArray(r.terminals)) process.exit(1);
  const live = r.terminals.filter((t) => t && typeof t === "object" && t.connected !== false);
  process.stdout.write(String(live.length));
  process.exit(0);
}
if (mode === "listed-terminals") {
  if (!Array.isArray(r.terminals)) process.exit(1);
  const ok = (v) => typeof v === "string" && v !== "" && !/[\t\n]/.test(v);
  for (const t of r.terminals) {
    if (!t || typeof t !== "object") continue;
    const h = t.handle;
    const w = t.worktreeId;
    if (!ok(h) || !ok(w)) continue;
    process.stdout.write(h + "\t" + w + "\n");
  }
  process.exit(0);
}
if (mode === "state") {
  if (!Array.isArray(r.agents)) process.exit(1);
  const mine = r.agents.filter((a) => a && a.kind === "terminal" && a.paneKey === pane);
  if (mine.length === 0) { process.stdout.write("none"); process.exit(0); }
  mine.sort((a, b) => (Number(b.updatedAt) || 0) - (Number(a.updatedAt) || 0));
  const s = mine[0].state;
  process.stdout.write(typeof s === "string" && /^[a-z_]+$/.test(s) ? s : "unknown");
  process.exit(0);
}
process.exit(1);
' "$@"
}

# fm_backend_orca_agent_probe: Orca's own report of the agent in one terminal
# (route B). Orca's status hooks list a terminal agent by the pane it runs in,
# from its first report until it ends, with its state: working, blocked,
# waiting, or done. Prints:
#   missing     Orca refused the handle as stale, or the terminal has exited
#   unreadable  a read failed or answered in an unrecognized shape
#   none        the terminal runs but Orca lists no agent on its pane
#   <state>     Orca's word for the agent listed on the terminal's pane
# Orca keeps a terminal's agentIdentity after the agent exits (Pi and Oh My Pi,
# Orca 1.4.271), so only the agent listing is read as presence.
fm_backend_orca_agent_probe() {  # <terminal-id>
  local terminal=$1 status out pane worktree
  fm_backend_orca_tool_check >/dev/null 2>&1 || { printf 'unreadable'; return 0; }
  status=$(fm_backend_orca_terminal_status "$terminal")
  case "$status" in
    stale|exited) printf 'missing'; return 0 ;;
    running) ;;
    *) printf 'unreadable'; return 0 ;;
  esac
  out=$(fm_backend_orca_cli terminal show --terminal "$terminal" --json 2>/dev/null) || { printf 'unreadable'; return 0; }
  pane=$(printf '%s' "$out" | fm_backend_orca_agent_json pane 2>/dev/null) || { printf 'unreadable'; return 0; }
  worktree=${pane%%$'\t'*}
  pane=${pane#*$'\t'}
  out=$(fm_backend_orca_cli agent list --worktree "id:$worktree" --json 2>/dev/null) || { printf 'unreadable'; return 0; }
  printf '%s' "$out" | fm_backend_orca_agent_json state "$pane" 2>/dev/null || printf 'unreadable'
}

# fm_backend_orca_busy_state: the dispatcher's busy vocabulary from Orca's
# agent state: working is busy, done is idle, and waiting or blocked - an agent
# held on a question such as a permission or trust prompt - is blocked, the
# same word Tern uses. Everything else, including no listed agent, is unknown.
fm_backend_orca_busy_state() {  # <terminal-id> -> busy|idle|blocked|unknown
  case "$(fm_backend_orca_agent_probe "$1")" in
    working) printf 'busy' ;;
    done) printf 'idle' ;;
    waiting|blocked) printf 'blocked' ;;
    *) printf 'unknown' ;;
  esac
}

# fm_backend_orca_host_descendant_pids: comma-separated PIDs whose ancestor is
# an Orca terminal host on this machine. macOS names that host `Orca Agents`
# (Orca 1.4); Linux names it `orca-agents`.
fm_backend_orca_host_descendant_pids() {
  ps -axo pid=,ppid=,comm= 2>/dev/null | awk '
    { p = $1; pp[p] = $2; $1 = ""; $2 = ""; sub(/^ +/, ""); host[p] = ($0 ~ /(^|\/)(Orca Agents|orca-agents)$/) }
    END { for (p in pp) { q = pp[p]; for (n = 0; q > 1 && n < 64; n++) { if (host[q]) { printf "%s%s", sep, p; sep = ","; break } q = pp[q] } } }'
}

# PIDs under an Orca terminal host whose working folder is <dir>.
fm_backend_orca_folder_pids() {  # <dir>
  local dir=$1 phys pids
  pids=$(fm_backend_orca_host_descendant_pids)
  [ -n "$pids" ] || return 1
  phys=$(cd "$dir" 2>/dev/null && pwd -P) || phys=$dir
  lsof -a -d cwd -Fpn -p "$pids" 2>/dev/null \
    | awk -v d="$dir" -v p="$phys" '/^p/ { pid = substr($0, 2) } /^n/ && (substr($0, 2) == d || substr($0, 2) == p) { print pid }'
}

# fm_backend_orca_local_agent_in: whether a harness process whose working
# folder is <dir> runs under an Orca terminal host on this machine.
fm_backend_orca_local_agent_in() {  # <dir>
  local dir=$1 pid comm args
  for pid in $(fm_backend_orca_folder_pids "$dir"); do
    comm=$(ps -o comm= -p "$pid" 2>/dev/null) || continue
    args=$(ps -ww -o args= -p "$pid" 2>/dev/null) || continue
    [ "$(fm_agent_process_classify "$comm" "${args%% *}" "$args" "$pid")" = agent ] && return 0
  done
  return 1
}

# fm_backend_orca_is_noninteractive_agent: 0 when <comm> <args> [<pid>] is a
# non-interactive print/batch/subcommand/helper invocation rather than an
# interactive seat TUI eligible to receive a terminal doorbell.
# Prefers exact NUL-delimited /proc/<pid>/cmdline argv tokens when readable so
# quoted prompt text cannot look like a flag; on non-/proc platforms (macOS),
# flattened ps args stop scanning once an interactive prompt flag (-i /
# --prompt-interactive) is reached so prompt words like "--print" are never
# misread as non-interactive flags.
fm_backend_orca_is_noninteractive_agent() {  # <comm> <args> [pid]
  local comm=${1##*/} args=$2 pid=${3:-} argv0 base kind='' tok
  local -a argv=()
  local i=1 argc=0 from_proc=0 skip_next=0 seen_pos=0 prev_mode=0 in_interactive_prompt=0
  comm=${comm#-}
  if [ -n "$pid" ] && [ -r "/proc/$pid/cmdline" ]; then
    while IFS= read -r -d '' tok || [ -n "$tok" ]; do
      argv+=("$tok")
    done < "/proc/$pid/cmdline" 2>/dev/null || argv=()
    [ "${#argv[@]}" -eq 0 ] || from_proc=1
  fi
  if [ "$from_proc" -eq 1 ]; then
    argv0=${argv[0]}
  else
    argv0=${args%%[[:space:]]*}
    local rest=${args#"$argv0"}
    argv=("$argv0")
    for tok in $rest; do
      argv+=("$tok")
    done
  fi
  base=${argv0##*/}
  base=${base#-}
  case "$comm:$base" in
    agy:*|*:agy|agy.vendor:*|*:agy.vendor) kind=agy ;;
    *claude*:*|*:*claude*) kind=claude ;;
    pi:*|*:pi|pi-signed:*|*:pi-signed|pi-launcher:*|*:pi-launcher) kind=pi ;;
    *codex*:*|*:*codex*) kind=codex ;;
    *) return 1 ;;
  esac
  argc=${#argv[@]}
  while [ "$i" -lt "$argc" ]; do
    tok=${argv[$i]}
    i=$((i + 1))
    if [ "$skip_next" -eq 1 ]; then
      skip_next=0
      if [ "$prev_mode" -eq 1 ]; then
        prev_mode=0
        case "$tok" in
          json|rpc) return 0 ;;
        esac
      fi
      continue
    fi
    case "$tok" in
      --) break ;;
    esac
    case "$kind" in
      agy)
        if [ "$in_interactive_prompt" -eq 1 ]; then
          # In flattened non-/proc args after -i/--prompt-interactive, still
          # scan every remaining token for non-interactive helper/server flags
          # (e.g. `agy --prompt-interactive=hello --bg-updater` runs the updater),
          # while tolerating bare print words inside prompt text.
          case "$tok" in
            --bg-updater|--bg-updater=*|--hub|-h|--help|--version)
              return 0
              ;;
          esac
          continue
        fi
        case "$tok" in
          -p|-p=*|--print|--print=*|--prompt|--prompt=*|--bg-updater|--bg-updater=*|--hub|-h|--help|--version)
            return 0
            ;;
          -i|--prompt-interactive)
            if [ "$from_proc" -eq 1 ]; then
              skip_next=1
            else
              in_interactive_prompt=1
            fi
            ;;
          -i=*|--prompt-interactive=*)
            [ "$from_proc" -eq 1 ] || in_interactive_prompt=1
            ;;
          --model|--effort|--mode|--conversation|-r|--resume|--project|--add-dir|--agent|--log-file|--settings|--hub-port|--input-format|--output-format|--json-schema|--print-timeout)
            skip_next=1
            ;;
          -*) ;;
          *)
            if [ "$seen_pos" -eq 0 ]; then
              seen_pos=1
              case "$tok" in
                acp|agent|agents|changelog|conversations|help|install|login|logout|mcp|mic-serve|models|plugin|plugins|remote-control|server|update|usage)
                  return 0
                  ;;
              esac
            fi
            ;;
        esac
        ;;
      claude)
        case "$tok" in
          -p|-p=*|--print|--print=*|--bg|--background|-h|--help|-v|--version)
            return 0
            ;;
          --model|--effort|--permission-mode|--settings|--add-dir|--append-system-prompt|--system-prompt|--resume|-r|--session-id|--output-format|--input-format|--max-turns|--mcp-config)
            skip_next=1
            ;;
          -*) ;;
          *)
            if [ "$seen_pos" -eq 0 ]; then
              seen_pos=1
              case "$tok" in
                auth|doctor|mcp|update|install|setup-token|config|migrate-installer)
                  return 0
                  ;;
              esac
            fi
            ;;
        esac
        ;;
      pi)
        case "$tok" in
          -p|-p=*|--print|--print=*|--mode=json|--mode=rpc|--list-models|-h|--help|-v|--version)
            return 0
            ;;
          --mode)
            skip_next=1
            prev_mode=1
            ;;
          --provider|--model|--models|--system-prompt|--append-system-prompt|--prompt-template|--tui-mode|--session-dir|--session-id|-e|--extension)
            skip_next=1
            ;;
          -*) ;;
          *)
            if [ "$seen_pos" -eq 0 ]; then
              seen_pos=1
              case "$tok" in
                auth|update|install|remove|uninstall|list|config|mcp)
                  return 0
                  ;;
              esac
            fi
            ;;
        esac
        ;;
      codex)
        case "$tok" in
          -h|--help|-V|--version)
            return 0
            ;;
          -c|--config|--enable|--disable|--remote|--remote-auth-token-env|--env|-i|--image|-m|--model|--local-provider|-p|--profile|-s|--sandbox|-C|--cd|--add-dir|-a|--ask-for-approval)
            skip_next=1
            ;;
          -*) ;;
          *)
            if [ "$seen_pos" -eq 0 ]; then
              seen_pos=1
              case "$tok" in
                e|exec|review|login|logout|mcp|plugin|app-server|remote-control|completion|update|doctor|sandbox|debug|queue|archive|delete|migrate-rollouts|migrate-nfs-db|unarchive|exec-server|features|help)
                  return 0
                  ;;
              esac
            fi
            ;;
        esac
        ;;
    esac
  done
  return 1
}

# fm_backend_orca_pid_is_live_doorbell_agent: 0 when <pid> is a live,
# non-stopped, interactive harness agent eligible to receive a terminal
# doorbell (excludes stopped/zombie processes and non-interactive helpers).
fm_backend_orca_pid_is_live_doorbell_agent() {  # <pid>
  local pid=$1 stat comm args
  stat=$(ps -o stat= -p "$pid" 2>/dev/null) || return 1
  stat=${stat#"${stat%%[![:space:]]*}"}
  case "$stat" in
    ''|T*|t*|Z*|X*|x*) return 1 ;;
  esac
  comm=$(ps -o comm= -p "$pid" 2>/dev/null) || return 1
  args=$(ps -ww -o args= -p "$pid" 2>/dev/null) || return 1
  [ "$(fm_agent_process_classify "$comm" "${args%% *}" "$args" "$pid")" = agent ] || return 1
  ! fm_backend_orca_is_noninteractive_agent "$comm" "$args" "$pid"
}

# fm_backend_orca_local_doorbell_agent_in: whether a live, non-stopped,
# interactive harness agent working in <dir> runs under an Orca terminal host.
fm_backend_orca_local_doorbell_agent_in() {  # <dir>
  local dir=$1 pid
  for pid in $(fm_backend_orca_folder_pids "$dir"); do
    fm_backend_orca_pid_is_live_doorbell_agent "$pid" && return 0
  done
  return 1
}

# fm_backend_orca_handle_agent_live: whether a live, non-stopped interactive
# harness process on this machine explicitly carries ORCA_TERMINAL_HANDLE=<terminal>.
fm_backend_orca_handle_agent_live() {  # <terminal-id>
  local pid
  for pid in $(python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" handle-pids "$1" 2>/dev/null); do
    fm_backend_orca_pid_is_live_doorbell_agent "$pid" && return 0
  done
  return 1
}

# fm_backend_orca_doorbell_agent_live: whether an Orca terminal is proven to
# hold a live agent safe for a steering-inbox doorbell. Prefers Orca's own
# agent listing; when a reopened/slept or orphaned terminal drops out of
# `orca agent list` (probe=none), accepts only a local, connected, writable
# terminal with a live interactive harness process bound to that exact handle,
# or the sole live connected terminal in its worktree when a live interactive
# Orca-host harness process runs in that folder. Agent-less shells, stopped
# agents, non-interactive agy helpers, multi-terminal ambiguity,
# remote/disconnected/unwritable terminals, and unreadable probes still refuse.
fm_backend_orca_doorbell_agent_live() {  # <terminal-id>
  local terminal=$1 out info worktree dir list
  case "$(fm_backend_orca_agent_probe "$terminal" 2>/dev/null)" in
    working|done|waiting|blocked|idle) return 0 ;;
    none) ;;
    *) return 1 ;;
  esac
  out=$(fm_backend_orca_cli terminal show --terminal "$terminal" --json 2>/dev/null) || return 1
  info=$(printf '%s' "$out" | fm_backend_orca_agent_json local-live "$terminal" 2>/dev/null) || return 1
  worktree=${info%%$'\t'*}
  dir=${info#*$'\t'}
  if fm_backend_orca_handle_agent_live "$terminal"; then
    return 0
  fi
  list=$(fm_backend_orca_cli terminal list --worktree "id:$worktree" --json 2>/dev/null) || return 1
  printf '%s' "$list" | fm_backend_orca_agent_json sole-live "$terminal" >/dev/null 2>&1 || return 1
  fm_backend_orca_local_doorbell_agent_in "$dir"
}

# fm_backend_orca_local_shell_only_in: whether every Orca-host process working
# in <dir> is a login shell (or the /usr/bin/login wrapper). A non-shell child
# or an empty/unreadable tree is not agent-free.
fm_backend_orca_local_shell_only_in() {  # <dir>
  local dir=$1 pid comm args kind saw_shell=0 saw_pid=0
  for pid in $(fm_backend_orca_folder_pids "$dir"); do
    saw_pid=1
    comm=$(ps -o comm= -p "$pid" 2>/dev/null) || return 1
    args=$(ps -ww -o args= -p "$pid" 2>/dev/null) || return 1
    kind=$(fm_agent_process_classify "$comm" "${args%% *}" "$args" "$pid")
    case "$kind" in
      agent) return 1 ;;
      shell)
        case "${args%% *}" in
          -*) saw_shell=1 ;;
          *) return 1 ;;
        esac
        ;;
      *)
        case "${comm##*/}" in
          login) ;;
          *) return 1 ;;
        esac
        ;;
    esac
  done
  [ "$saw_pid" -eq 1 ] && [ "$saw_shell" -eq 1 ]
}

# fm_backend_orca_agent_state: the recovery-grade contract in bin/fm-backend.sh.
# alive rests on Orca's listing, which Orca clears when the agent ends. A
# running terminal with no listed agent - a harness Orca does not hook, one
# that has not reported yet, one whose pane Orca orphaned, or one that ended and
# left its shell - is alive only when the terminal runs on this machine and a
# harness process under an Orca terminal host works in the terminal's folder
# (fm_backend_orca_local_agent_in). A local terminal reads dead when its process
# tree is a login shell with no non-shell child (handle-named kernel tree, or
# the Orca-host folder tree when no process names the handle), or when the
# kernel revalidates the launch-recorded shell. Any non-shell child or
# unreadable tree stays unverified; absence from the agent listing alone is no
# proof.
fm_backend_orca_agent_state() {  # <terminal-id>
  local out dir tree=''
  case "$(fm_backend_orca_agent_probe "$1")" in
    missing) printf 'missing' ;;
    unreadable) printf 'unreadable' ;;
    none)
      out=$(fm_backend_orca_cli terminal show --terminal "$1" --json 2>/dev/null) || out=
      dir=$(printf '%s' "$out" | fm_backend_orca_agent_json local-path 2>/dev/null) || dir=
      if [ -n "$dir" ] && [ -n "${FM_BACKEND_ORCA_PROCESS_RECORD:-}" ] \
        && python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" root-shell "$1" "$dir" "$FM_BACKEND_ORCA_PROCESS_RECORD" >/dev/null 2>&1; then
        printf 'dead'
      elif [ -n "${dir:-}" ] && [ -n "${FM_BACKEND_ORCA_SHELL_RECORD:-}" ] \
        && python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" idle-shell "$1" "$dir" "$FM_BACKEND_ORCA_SHELL_RECORD" >/dev/null 2>&1; then
        printf 'dead'
      elif [ -n "${dir:-}" ] && fm_backend_orca_handle_agent_live "$1"; then
        printf 'alive'
      elif [ -n "${dir:-}" ] \
        && tree=$(python3 "${BASH_SOURCE[0]%/*}/../fm-orca-agent-check.py" tree "$1" "$dir" 2>/dev/null); then
        printf 'dead'
      elif [ "${FM_BACKEND_ORCA_EXACT_HANDLE_ONLY:-0}" = 1 ]; then
        printf 'unverified'
      elif [ -n "$dir" ] && fm_backend_orca_local_agent_in "$dir"; then
        printf 'alive'
      elif [ -n "${dir:-}" ] && [ "${tree:-}" = empty ] \
        && fm_backend_orca_local_shell_only_in "$dir"; then
        printf 'dead'
      else
        printf 'unverified'
      fi
      ;;
    *) printf 'alive' ;;
  esac
}

# fm_backend_orca_wait_exit: `orca terminal wait --for exit` on <terminal> for
# up to <seconds>, then succeed only when a fresh read says the terminal
# exited; a timeout, a stale handle, or any other answer fails.
fm_backend_orca_wait_exit() {  # <terminal-id> <seconds>
  local ms
  ms=$(awk -v s="$2" 'BEGIN{printf "%d", s * 1000}')
  fm_backend_orca_cli terminal wait --terminal "$1" --for exit --timeout-ms "$ms" --json >/dev/null 2>&1 || true
  [ "$(fm_backend_orca_terminal_status "$1")" = exited ]
}

# fm_backend_orca_endpoint_absence_recheck: whether a task terminal whose probe
# read missing is gone (bin/fm-control-lib.sh's fm_control_endpoint_absence_verdict
# owns the contract). Orca reporting the terminal exited is its own answer
# about that terminal. A stale handle is not: an Orca restart refuses every
# old handle, while the desktop app re-attaches its terminals under new ones,
# so the terminal is gone only when this Orca still knows the recorded worktree
# and lists no live-agent candidate in it (connected=false leftovers do not
# count). Given the recorded harness and session, a pane whose agents all run
# another valid session id is another seat's and does not count either: the
# restore picker owns that proof and exits 3 when no candidate remains.
# Prints gone, alive, or unproven.
fm_backend_orca_endpoint_absence_recheck() {  # <terminal-id> <worktree-id> [harness session]
  local terminal=$1 worktree=${2:-} out path
  case "$(fm_backend_orca_agent_probe "$terminal")" in
    missing) ;;
    none|unreadable) printf 'unproven'; return 0 ;;
    *) printf 'alive'; return 0 ;;
  esac
  case "$(fm_backend_orca_terminal_status "$terminal")" in
    exited) printf 'gone'; return 0 ;;
    stale) ;;
    *) printf 'unproven'; return 0 ;;
  esac
  [ -n "$worktree" ] || { printf 'unproven'; return 0; }
  if ! out=$(fm_backend_orca_cli worktree show --worktree "id:$worktree" --json 2>/dev/null) \
    || ! path=$(printf '%s' "$out" | fm_backend_orca_json_get worktree-path 2>/dev/null) \
    || ! out=$(fm_backend_orca_cli terminal list --worktree "id:$worktree" --json 2>/dev/null); then
    printf 'unproven'
    return 0
  fi
  printf '%s' "$out" | fm_backend_orca_restore_pick "$worktree" "$path" "$terminal" "${3:-}" "${4:-}" >/dev/null 2>&1
  if [ $? = 3 ]; then printf 'gone'; else printf 'unproven'; fi
}

fm_backend_orca_json_text() {  # <json> [logical|draft-state]
  printf '%s' "$1" | node -e '
const fs = require("fs");
const data = JSON.parse(fs.readFileSync(0, "utf8"));
if (data.ok === false) {
  const msg = data.error && (data.error.message || data.error.code);
  if (msg) console.error(msg);
  process.exit(2);
}
const r = data.result || {};
const t = r.terminal || r;
if (t.source !== "screen" || !Array.isArray(t.tail)) {
  console.error("error: orca terminal read returned source " + (t.source || "(none)") + ", not the drawn screen");
  process.exit(3);
}
if (process.argv[1] === "draft-state") {
  // Native Claude drafts can be held outside the drawn-screen rows. This
  // field is presence evidence only; the external editor owns exact bytes.
  const draft = t.draft;
  process.stdout.write(draft == null ? "empty" :
    typeof draft === "string" ? (draft.length ? "pending" : "empty") : "unknown");
  process.exit(0);
}
let rows = t.tail;
const wraps = t.tailRows;
if (process.argv[1] === "logical" && Array.isArray(wraps) && wraps.length === rows.length) {
  rows = [];
  t.tail.forEach((row, i) => {
    if (i > 0 && wraps[i] && wraps[i].wrapped === true) rows[rows.length - 1] += row;
    else rows.push(row);
  });
}
process.stdout.write(rows.join("\n"));
' "${2:-}"
}

# fm_backend_orca_composer_capture: the orca composer screen - the bottom
# rows of the drawn screen. Deliberately NOT the old 200-line
# backward-paged read: the composer is bottom-anchored, and paging back into
# scrollback is what let a stale startup banner (codex's bordered
# "permissions" box) compete with - and once outrank - the live composer.
fm_backend_orca_composer_capture() {  # <terminal-id> [expected-label]
  fm_backend_orca_capture "$1" "$FM_COMPOSER_CAPTURE_LINES"
}

# fm_backend_orca_composer_caps: static capability facts, not logic (see the
# capability model in bin/fm-composer-lib.sh). Orca's `terminal read` returns
# plain text; whether it can emit ANSI is unverified (orca is not installed
# on the verification machine), so styled stays 0 - the conservative
# degradation - until a live capture proves otherwise. The drawn-screen read
# omits blank rows, which blanks=elided declares.
fm_backend_orca_composer_caps() {
  printf 'styled=0\ncursor=0\nidentity=0\nblanks=elided\nrows=%s\n' "$FM_COMPOSER_CAPTURE_LINES"
}

# fm_backend_orca_composer_state: thin adapter - capture plus capabilities in,
# shared verdict out. Every shape (bordered boxes AND the borderless bare-glyph
# row this adapter never learned, which left every claude/codex/pi/muse steer
# unconfirmed) lives in bin/fm-composer-lib.sh.
fm_backend_orca_composer_state() {  # <terminal-id> [expected-label] -> empty|pending|pending-unproven|unknown
  local out cap verdict draft
  out=$(fm_backend_orca_cli terminal read --terminal "$1" --screen --limit "$FM_COMPOSER_CAPTURE_LINES" --json) \
    || { printf 'unknown'; return 0; }
  cap=$(fm_backend_orca_json_text "$out") || { printf 'unknown'; return 0; }
  draft=$(fm_backend_orca_json_text "$out" draft-state) || { printf 'unknown'; return 0; }
  verdict=$(fm_composer_classify_screen "$(fm_backend_orca_composer_caps)" "$cap")
  [ "$verdict" != need-identity ] || verdict=unknown
  # A native draft can disprove an empty screen, never prove an unknown one
  # safe. In particular malformed draft metadata must not permit an exit.
  case "$draft:$verdict" in
    unknown:*) verdict=unknown ;;
    pending:empty) verdict=pending ;;
  esac
  printf '%s' "$verdict"
}

fm_backend_orca_send_key() {  # <terminal-id> <key>
  local terminal=$1 key=$2
  fm_backend_orca_tool_check || return 1
  case "$key" in
    C-c|ctrl+c|Ctrl-c|Ctrl-C)
      fm_backend_orca_run_json fm_backend_orca_cli terminal send --terminal "$terminal" --interrupt --json
      ;;
    # Without --enter Orca writes --text to the PTY verbatim, so a control byte
    # is the key itself (orca terminal send --help, Orca 1.4.271).
    Enter|enter)
      fm_backend_orca_run_json fm_backend_orca_cli terminal send --terminal "$terminal" --text $'\r' --json
      ;;
    Escape|escape)
      fm_backend_orca_run_json fm_backend_orca_cli terminal send --terminal "$terminal" --text $'\x1b' --json
      ;;
    C-u|ctrl+u|Ctrl-u|Ctrl-U)
      fm_backend_orca_run_json fm_backend_orca_cli terminal send --terminal "$terminal" --text $'\x15' --json
      ;;
    C-g|ctrl+g|Ctrl-g|Ctrl-G)
      fm_backend_orca_run_json fm_backend_orca_cli terminal send --terminal "$terminal" --text $'\x07' --json
      ;;
    *)
      echo "error: unsupported Orca key '$key'" >&2
      return 1
      ;;
  esac
}

# fm_backend_orca_send_text_submit: type <text> once, then drive the shared
# verify-and-retry-Enter loop (bin/fm-composer-lib.sh:
# fm_composer_submit_retry_core) against the shared composer verdict, so a
# slash-command popup placeholder fill gets the required second Enter without
# duplicating text.
fm_backend_orca_send_text_submit() {  # <terminal-id> <text> <retries> <enter-sleep> <settle>
  local terminal=$1 text=$2 retries=$3 sleep_s=$4 settle=$5
  fm_backend_orca_tool_check || { printf 'send-failed'; return 0; }
  fm_backend_orca_send_literal "$terminal" "$text" || { printf 'send-failed'; return 0; }
  sleep "$settle"
  fm_composer_submit_retry_core fm_backend_orca_send_key fm_backend_orca_composer_state \
    "$terminal" "$retries" "$sleep_s"
}

# fm_backend_orca_terminal_closed: read <terminal> after its close. An exited
# read proves closure. A stale handle needs a successful, complete, unfiltered
# terminal inventory proving that exact handle absent; stale alone proves
# nothing; complete means complete for the local host (docs/orca-backend.md).
# Running terminals and unreadable/partial inventories refuse.
# Prints the reason when closure cannot be proven. This probe is read-only.
fm_backend_orca_terminal_closed() {  # <terminal-id>
  local terminal=$1 out reason read_rc=0 verdict
  out=$(fm_backend_orca_cli terminal read --terminal "$terminal" --limit 1 --json 2>/dev/null) || read_rc=$?
  if reason=$(printf '%s' "$out" | node -e '
let d;
try { d = JSON.parse(require("fs").readFileSync(0, "utf8")); } catch (err) {
  console.log("Orca gave no readable answer to a read of the terminal"); process.exit(1);
}
if (d && d.ok === false) {
  console.log("a read of the terminal answered " + ((d.error && (d.error.code || d.error.message)) || "an error"));
  process.exit(d.error && d.error.code === "terminal_handle_stale" ? 2 : 1);
}
if (process.argv[1] !== "0" || !d || d.ok !== true) {
  console.log("Orca terminal read failed"); process.exit(1);
}
const status = ((d.result || {}).terminal || {}).status;
if (status === "exited") process.exit(0);
console.log("Orca still reports the terminal " + (status || "with no status"));
process.exit(1);
' "$read_rc"); then
    return 0
  else
    verdict=$?
  fi
  if [ "$verdict" != 2 ]; then
    printf '%s\n' "$reason"
    return 1
  fi
  if ! out=$(fm_backend_orca_cli terminal list --json 2>/dev/null); then
    printf '%s; Orca terminal inventory could not be queried\n' "$reason"
    return 1
  fi
  printf '%s' "$out" | node -e '
function refuse(reason) {
  console.log("Orca terminal inventory " + reason + "; terminal_handle_stale alone does not prove closure");
  process.exit(1);
}
let d;
try { d = JSON.parse(require("fs").readFileSync(0, "utf8")); } catch (err) { refuse("is unreadable"); }
const r = d && d.result;
if (!d || d.ok !== true || !r || !Array.isArray(r.terminals)) refuse("query failed or has no terminals array");
// This home only drives its local Orca runtime (docs/orca-backend.md "Active
// limits"), so every recorded handle belongs to the local host: omitted paired-server
// hosts cannot hide it, but an omitted or unlisted local host can.
const scope = r.hostScope;
const omitted = scope && Array.isArray(scope.omittedHostIds) ? scope.omittedHostIds : null;
// With no host list, only an empty omitted list proves every host, local included, was listed.
const localListed = omitted && !omitted.includes("local") &&
  (Array.isArray(scope.hostIds) ? scope.hostIds.includes("local") : omitted.length === 0);
const localIncomplete = scope && !localListed;
if (r.truncated !== false || (d._meta || {}).truncated === true || d.truncated === true ||
    (r.totalCount !== undefined && r.totalCount !== r.terminals.length) || localIncomplete) {
  refuse("is incomplete");
}
if (r.terminals.some(t => !t || typeof t.handle !== "string" || !t.handle)) refuse("has an invalid terminal entry");
if (r.terminals.some(t => t.handle === process.argv[1])) refuse("still lists the terminal " + process.argv[1]);
' "$terminal"
}

# fm_backend_orca_kill: close one recorded task terminal, then prove it closed
# with fm_backend_orca_terminal_closed (bin/fm-backend.sh fm_backend_kill owns
# the contract). A re-close of an already-closed terminal normally still reads
# `exited`, so a re-run of cleanup stays quiet. A missing CLI is a close that
# was never attempted and reports its tool check's failure. The re-read is
# repeated briefly before giving up; real Orca reported `exited` on the first
# read (docs/verification/runtime-backends.md "Endpoint close").
fm_backend_orca_kill() {  # <terminal-id>
  local terminal=$1 reason='' i dir
  fm_backend_orca_tool_check || return 1
  fm_backend_orca_cli terminal close --terminal "$terminal" --json >/dev/null 2>&1 || true
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if reason=$(fm_backend_orca_terminal_closed "$terminal"); then
      # The closed terminal's recorded output has no reader left.
      dir=$(fm_backend_orca_scrollback_dir "$terminal") && rm -rf -- "$dir"
      return 0
    fi
    [ "$i" = 10 ] || sleep 0.2
  done
  echo "error: Orca terminal $terminal did not close: $reason" >&2
  return 1
}
