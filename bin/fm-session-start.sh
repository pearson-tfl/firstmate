#!/usr/bin/env bash
# fm-session-start.sh - one command for the whole session start.
#
# Collapses .agents/firstmate-supervisor.md sections 3 (bootstrap) and 5 (recovery) into ONE script
# producing ONE ordered digest, so a session starts in one or two turns
# instead of the six-plus separate reads the old docs required: run
# fm-bootstrap.sh, then separately read data/projects.md, data/secondmates.md,
# data/captain.md, data/captain-shared.md, data/learnings.md, then run
# fm-lock.sh, fm-wake-drain.sh, then read data/backlog.md, every state/*.meta,
# and every state/*.status.
# Every one of those reads is UNCONDITIONAL at every session start, so they
# belong in a script, not in N agent turns.
#
# COMPOSITION, NOT DUPLICATION: this script calls fm-lock.sh, fm-bootstrap.sh,
# fm-wake-drain.sh, and fm-startup-network.sh as real subprocesses and prints
# their real output. It never re-implements their logic; all
# sequencing/formatting logic added here stays local to this file. Those four
# scripts remain fully working
# standalone with unchanged default behavior - other flows (fm-bootstrap.sh
# install <tools> after consent, /updatefirstmate, the afk daemon, existing
# tests) still call them directly. The one seam this script needed -
# bootstrap running its detect-only diagnostics without its six mutating
# sweeps - is an opt-in FM_BOOTSTRAP_DETECT_ONLY=1 flag on fm-bootstrap.sh
# itself (default unset/0 = unchanged behavior), not a fork.
#
# ORDERING, and why LOCK now runs before BOOTSTRAP (the old AGENTS.md order
# was bootstrap-then-lock):
#
#   1. lock          - acquire the per-home session lock FIRST, before any
#                       mutating step runs.
#   1b. home role    - the resolved firstmate-repository role line
#                      (bin/fm-role.sh report), purely local, no network.
#   2. bootstrap      - home-local stale Herdr projection cleanup runs only
#                       when this session actually holds the lock. Detect-only
#                       diagnostics always run. Bootstrap's six MUTATING sweeps
#                       (same-home backlog reconciliation,
#                       secondmate convergence, secondmate liveness, pending remote
#                       handoff retry, X-mode artifact writes, fleet sync) also run only when
#                       locked; the four network sweeps run in the deferred
#                       stage rather than this synchronous bootstrap section.
#   3. wake-drain     - presents durable wakes and advances recovery handling
#                       state, so it only runs when locked. The local bounded
#                       inactive-outcome startup scan runs in the deferred worker.
#                       First, on every harness and away posture, it seeds the
#                       outcome store's display tail copy when that is absent
#                       (bin/fm-branch-outcome.sh seed-tail).
#   4. supervision-instructions - the one emitted operating block for the
#                       detected primary harness.
#   5. read-once contract - which sources each digest section replaces, and
#                       when to go to a source directly.
#   6. fleet digest   - a compact data/backlog.md identity/metadata listing
#                       (tasks-axi omits hold reasons, deduplicates overlapping
#                       in-flight/held rows, and bounds held and ready queued
#                       groups), a one-line meta summary per state/*.meta, a
#                       compacted latest event for declared paused/held lanes
#                       or bounded state/*.status tail for active/orphan logs
#                       (each with its full log path), the away posture
#                       (state/.afk-contract and the legacy state/.afk daemon
#                       flag), and a cheap per-task endpoint-liveness read,
#                       each bounded and crash-isolated so one task's read can
#                       never abort the digest: read-only, always runs. The
#                       per-task reads run serially, so with a wedged backend
#                       the stage's ceiling is tasks x the per-read bound
#                       (FM_SESSION_START_ENDPOINT_TIMEOUT, default 10s; remote
#                       secondmate reads delegate that bound, or a tighter
#                       FM_BACKEND_REMOTE_STATE_TIMEOUT, to
#                       fm_backend_remote_endpoint_state inside a bound+3s
#                       crash-isolation backstop) and can itself reach the
#                       digest's runtime bound.
#   7. network checks - the result of the deferred network stage started back at
#                       step 1, harvested WITHOUT waiting for it.
#   8. context digest - data/projects.md, data/captain.md,
#                       data/captain-shared.md, and data/learnings.md in full,
#                       plus data/secondmates.md as its path and entry count
#                       (read directly when routing): read-only, always safe,
#                       always runs.
#   9. closing reminder - prints the context-specific watcher next step; this
#                       script points back to the emitted harness supervision
#                       block and deliberately never arms the watcher itself.
#
# Those ten names are also the runtime-bound stage list below, so a truncated
# startup can name exactly which of them never ran - and the parent banners
# EVERY nonzero child exit, not only the bound: a child that dies or is killed
# mid-stage must never truncate the digest silently.
#
# NO NETWORK ON THE BLOCKING PATH. This digest runs on a session-open hook that
# blocks session initialization, so anything it waits for is time the captain
# waits before the first turn - and every external-network call it used to make
# was individually unbounded. One unreachable remote secondmate could burn the
# entire FM_SESSION_START_TIMEOUT and truncate the digest, so a slow network
# could cost the work queue itself.
# So no step between here and the last line below makes an external-network
# call. The five that did - `gh auth status`, secondmate liveness, secondmate
# convergence, pending remote handoff delivery, and the fleet-sync fetch - are
# started as one detached bounded worker right after the lock (step 1) and
# harvested at step 7 without ever blocking on it. The bounded inactive-outcome
# startup scan joins that worker because its local current-state reads can also
# be slow. bin/fm-startup-network.sh owns that stage and its safety argument;
# bin/fm-bootstrap.sh and bin/fm-inactive-reconcile.sh remain the owners of the
# work itself and still run it.
# The digest is therefore composed from bounded local reads and local
# subprocesses only, while slow network or inactive-state reconciliation delays
# a reported check rather than startup.
# What this deliberately trades: on a slow network the digest prints "IN
# PROGRESS" and names exactly which checks are not yet confirmed, instead of
# waiting for them. It never reports an unconfirmed check as passed.
#
# ORDERING, and why FLEET STATE now runs before CONTEXT: a digest cut short by
# the runtime bound, or by a harness preview when it prints inline because the
# digest file or the parent-owned summary file is unavailable, loses its TAIL,
# so what a truncated tail drops must be the CHEAPEST thing to lose. Curated
# memory is stable session to session, is already governed by a captain-set
# budget (config/startup-memory-budget), and is recoverable with one targeted
# read; live fleet identity - which tasks exist, their windows, worktrees,
# backends, and endpoint liveness - changes every session and is exactly what
# recovery depends on. So fleet state goes first and the memory files absorb the
# truncation. The read-once contract moves ahead of both for the same reason: a
# contract that only arrives after the payload it governs is the first thing a
# truncated digest loses, and it carries the truncation caveat that keeps it
# honest when a stage below it never ran.
# The LOCK/BOOTSTRAP/WAKE-QUEUE safety preamble keeps its order: it establishes
# mutation authority and this turn's work queue before anything else is read.
#
# On a Pi primary, the supervision-block step also checks whether Pi's two
# tracked primary extensions are loaded and prints a PI_WATCH_EXTENSION
# reminder line when one is missing.
#
# Why lock first: the old documented order (bootstrap, THEN lock) let a
# SECOND concurrent session run bootstrap's mutating sweeps - converging
# secondmate homes, retrying pending handoff outboxes and receiver wakes, writing
# X-mode artifacts, and fetching or fast-forwarding every project clone - before
# ever discovering another session already holds the lock. Two sessions racing
# those sweeps is exactly the hazard the lock exists to prevent, so locking first closes the
# hole outright: only the session that actually wins the lock ever touches
# shared mutable state.
#
# The tradeoff this ordering accepts: a refused (read-only) session must not
# go dark. So on refusal, bootstrap still runs (in FM_BOOTSTRAP_DETECT_ONLY=1
# mode) for its local read-only detect lines - missing tools, the worktree-tangle
# check, the harness override, crew-dispatch validation, tasks-axi and quota-axi
# tool checks, and tasks-axi availability - none of which mutate shared state
# and all of which are safe to compute without verified lock ownership.
# It deliberately skips the network-only GitHub-auth probe because a read-only
# session has no dispatch, spawn, steer, or merge action for that verdict to gate.
# Only projection cleanup, the six bootstrap mutating sweeps, and wake-queue
# presentation are skipped.
# The context and fleet-state digests
# below are always read-only, so they run unconditionally in both modes.
#
# BACKLOG DIGEST: the startup listing is a RECOVERY input, not a reporting
# surface, so it carries what this turn can act on and nothing else.
#   - `done` rows are never listed. Retained completion history belongs to the
#     reporting surfaces (bin/fm-bearings-snapshot.sh, /ahoy), and at startup it
#     is pure weight - 10 done rows cost 3.3KB in an observed main-home digest.
#   - Every in-flight and non-card-held blocked row is listed, carrying
#     blocked_by, hold_kind, and hold_until on tasks-axi (hold_reason is
#     omitted and recoverable via bin/fm-tasks-axi.sh show <id> --full). Those
#     are the rows .agents/firstmate-supervisor.md sections 7 and 10 make actionable at startup.
#   - The held (captain- or time-gated) group is a standing one-line-per-item
#     listing that grew to hundreds of rows, so it is bounded by
#     FM_SESSION_START_HELD_LIMIT, default 20, with the same exact remainder
#     count and the command that lists every held item.
#   - The plain queued (dispatchable-now) listing is bounded, by
#     FM_SESSION_START_QUEUED_LIMIT, default 20. Anything it omits is disclosed
#     with an exact remainder count and the command that shows the rest, so a
#     deep queue costs a counter rather than kilobytes.
#     (This replaces FM_SESSION_START_BACKLOG_LIMIT, which bounded the whole
#     listing indiscriminately and so could drop a held or blocked row.)
# When compatible tasks-axi is selected and available, the shared tasks-axi
# backend probe remains the compatibility owner and this script asks
# `tasks-axi list` for the compact identity fields plus blocked_by, hold_kind,
# and hold_until, never hold_reason or body. The groups are the tool's own
# filters (`--state in_flight`, `--state held`, `--state queued --blocked`, and
# `tasks-axi ready`), so this script never reimplements task state; overlapping
# in-flight/held rows are deduplicated so an in-flight item that is also held
# prints once under `in flight:` while the tool's held count header stays
# labeled as pre-deduplication.
# When manual mode is selected, or tasks-axi is unavailable or incompatible,
# this script prints only backlog section headings and item title lines, so
# title-line hold and blocked-by metadata remain visible while indented bodies
# stay out of the startup digest; the same rules apply after card-held counting:
# blocked rows never bounded, held rows under the held cap, from the title
# line's own hold/blocked-by markers.
# Full bodies and hold reasons are targeted follow-up only:
# `bin/fm-tasks-axi.sh show <id> --full` when compatible tasks-axi is
# available, or `data/backlog.md` when the file body is truly needed.
#
# STATUS TAILS: declared paused/held lanes compact to their latest status event
# (capped) plus the full log path, while active lanes and orphan logs print up
# to FM_SESSION_START_STATUS_TAIL lines, each capped by bin/fm-line-cap-lib.sh.
# Non-card-held tasks retain their full status log path, and .agents/firstmate-supervisor.md section 8
# treats a status line as a wake EVENT rather
# than current state - bin/fm-crew-state.sh owns current state.
#
# RUNTIME BOUND: the digest is now executed through a native session-open
# adapter (see bin/fm-sessionstart-run.sh), which blocks either hook-driven
# session initialization or Pi's first provider preflight while it runs, so an
# unbounded digest is no longer merely slow - it can strand a whole session or
# first turn behind one hung subprocess. Every remaining step is local, but
# local is not the same as bounded: tool version probes and the backlog
# listing are unbounded subprocesses, while each per-task endpoint read runs
# in its own crash-isolated child under FM_SESSION_START_ENDPOINT_TIMEOUT
# (default 10s; remote secondmate reads delegate that bound, or a tighter
# FM_BACKEND_REMOTE_STATE_TIMEOUT, to fm_backend_remote_endpoint_state inside
# a bound+3s crash-isolation backstop). So the whole digest still runs as ONE
# bounded child of this
# script (FM_SESSION_START_TIMEOUT, default 120s). The deferred network stage
# deliberately sits OUTSIDE that bound,
# in its own process group under its own aggregate deadline, so a truncated
# digest neither waits for it nor orphans it unbounded. The
# child writes the digest to its file (inline when that file or the summary
# file cannot be created) and the summary to a parent-owned file, so everything it emitted
# before it stopped is kept; the parent then prints the summary and a
# loud STARTUP TRUNCATED banner on ANY nonzero child exit - the runtime bound
# or an unexpected child death, named with its exit status - naming the stage
# that did not finish and the sections that were therefore never emitted, and
# still exits 0. The child
# records its progress in FM_SESSION_START_STAGE_FILE, which is also the flag
# that tells a child it is the child - the parent never recurses.
# Hosts without timeout, gtimeout, or perl use the shared pure-Bash watchdog, so
# the digest never runs without the same hard bound and process-group cleanup.
#
# Usage: fm-session-start.sh [--reemit] [--source <source>]
#   Writes the full ordered digest to state/.session-start-digest (a read-only
#   session writes state/.session-start-digest.read-only, so it never replaces
#   the lock holder's) and prints a compact summary to stdout, sized for a
#   harness's 2,000-byte hook preview: identity, lock, role, wake-queue
#   count, in-flight ids, held count, and one line per section naming the
#   digest line where that section starts. The bounded child appends the
#   summary to a parent-owned temporary file that the parent prints when the
#   child ends, so no detached grandchild holds the hook's output pipe; if that
#   file or the digest file cannot be written, the full digest prints inline.
#   Claude startup and context rebuilds carry a short mandatory read pointer
#   for the split supervisor contract, before any competing launch courier:
#   inline contract bytes exceed its native hook cap and become a persisted-
#   output preview, not complete model instructions.
#   Before variable-sized content, both surfaces expose the placement bullet
#   from data/captain-shared.md identified by its existing full-rule pointer
#   captain-shared.d/dell-first.md (not its changeable label or policy text).
#   The summary requires reading that digest prefix first; missing/unreadable
#   sources or a missing bullet are disclosed rather than inventing policy.
#   If the summary exceeds 2,000 bytes, redundant identity/directory prose and
#   optional section previews compact to their digest pointers, retaining the
#   lock warning, role, wake count, backlog counts and all section pointers.
#   A rule still too large to quote retains its full-rule pointer and explicitly
#   requires the digest prefix read, never clipping policy text. Instruction
#   refreshes and inline/error dumps retain their existing full-output paths.
#   Always exits 0: this is a reporting command, not a gate. A lock refusal is
#   reported as a loud banner, never a silent failure or a non-zero exit that
#   would make an agent skip the rest of the digest.
#
#   --reemit  This process ALREADY took the helm at its own startup and has
#             only lost its context (a /clear or a compaction). Skip the
#             mutating sweeps that startup already reconciled - the stale Herdr
#             projection cleanup and bootstrap's six mutating sweeps (fleet
#             sync, same-home backlog reconciliation, secondmate convergence and
#             liveness, pending remote handoff retry, X-mode
#             artifact writes) - and
#             re-emit the rest. Wake-queue presentation is NOT skipped: queued
#             records are this turn's work queue, they arrived after startup,
#             and a session that owns the lock is exactly the session that must
#             handle and acknowledge them. Lock acquisition still runs, because
#             ownership must be re-verified rather than assumed: fm-lock.sh
#             already treats a lock whose line 1 is this session's own
#             holder:<name> as its own, so the re-emit proceeds, while a lock
#             another live session or holder took meanwhile still produces
#             the ordinary read-only path.
#             Both ordinary startup and --reemit use the same compact fleet
#             projection and data/secondmates.md path-with-count summary: meta
#             summaries retain lane identity, location and delivery pointers;
#             declared paused/held status histories become their latest event
#             plus a full-log path; tasks-axi backlog hold reasons are omitted
#             (bin/fm-tasks-axi.sh show <id> --full recovers them) and
#             overlapping in-flight/held rows print once. Active status tails,
#             orphan logs, and all safety, wake, supervision and memory output
#             remain in full.
#
# NOTION HOLDS. fm-notion-held-lib.sh owns the local card-citation inventory.
# Card-cited captain holds are counted, not listed, in backlog groups and lane
# or orphan status history, without board configuration or live reads.
# In-flight work still prints normally. --render-backlog prints only this
# read-only section and its summary, without ownership or cursor writes.
#
#   --source  The native session-open source, supplied only by
#             fm-sessionstart-run.sh. A genuine `startup` that owns the active
#             session lock records AGENTS.md's SHA-256 baseline only after the
#             digest completion record is published, keyed to that lock's
#             line 1 (a harness pid or a holder:<name>). No resume, clear,
#             reset, compact, or other rebuild creates or replaces it. Pi and pi-signed compaction are the only
#             supported stale-cache rebuild pair: a missing baseline, a baseline
#             for another lock line 1, or a changed hash causes the complete
#             current AGENTS.md to print before the bulky digest. The baseline
#             remains immutable so every later drifted compaction refreshes
#             again, while an equal baseline emits no instruction refresh.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
COMPLETION_FILE="$STATE/.session-start-complete"
AGENTS_BASELINE_FILE="$STATE/.session-start-agents-baseline"

REEMIT=0
RENDER_BACKLOG=0
SESSION_SOURCE=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --render-backlog)
      RENDER_BACKLOG=1
      shift
      ;;
    --reemit)
      REEMIT=1
      shift
      ;;
    --source)
      SESSION_SOURCE=${2:-}
      if [ "$#" -ge 2 ]; then shift 2; else shift; fi
      ;;
    --source=*)
      SESSION_SOURCE=${1#--source=}
      shift
      ;;
    -h|--help)
      sed -n '2,/^set -u$/p' "$SCRIPT_DIR/fm-session-start.sh" | sed 's/^# \{0,1\}//; $d'
      exit 0
      ;;
    *)
      printf 'fm-session-start: unknown argument: %s\n' "$1" >&2
      printf 'usage: fm-session-start.sh [--reemit] [--source <source>]\n' >&2
      exit 2
      ;;
  esac
done

# --- 0. runtime bound ---------------------------------------------------------
# The ordered stage list is the contract behind the truncation banner: the child
# names the stage it is entering, and the parent reports every stage at or after
# that one as never emitted. Keep it in the exact order the digest prints.
SESSION_START_STAGES='lock role bootstrap wake-queue supervision-instructions read-once fleet-state network-checks context next-step'

stage() {  # <stage-name>: breadcrumb for the parent's truncation banner
  [ -n "${FM_SESSION_START_STAGE_FILE:-}" ] || return 0
  printf '%s\n' "$1" > "$FM_SESSION_START_STAGE_FILE" 2>/dev/null || true
}

# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"

# Compact previews, not safety records or the rule itself. The complete digest
# remains the read surface; a too-large quote is an explicit delivery diagnostic.
print_startup_summary() {
  local file=$1 compact omit_rule=0
  # Only a full contract dump bypasses compaction; Claude's short read pointer
  # passes through unchanged and is re-emitted by the too-large fallback below.
  if [ "$(wc -c < "$file")" -le 2000 ] \
    || { grep -q '^CURRENT AGENTS.md - INSTRUCTION REFRESH$' "$file" \
      && ! grep -q '^Before any other action, read `' "$file"; }; then
    cat "$file"
    return
  fi
  while :; do
    # shellcheck disable=SC2016 # Backticks are literal prompt markup.
    compact=$(LC_ALL=C awk -v omit_rule="$omit_rule" '
      /^SESSION START/ { sub(/ - .*/, ""); print; next }
      /^Shell directory persists:/ {
        print "No top-level `cd`/`pushd`/`popd`; use absolute paths or a subshell."; next
      }
      /^Read FIRST / { rule_line=NR+1; print; next }
      NR == rule_line && omit_rule {
        print "placement rule: too large to quote here; read the full digest prefix (full rule: captain-shared.d/dell-first.md) before choosing a host."; next
      }
      /^(=+)?$/ { next }
      /^(lanes|orphan status logs|afk|supervision|network checks) \(L[0-9]+\):/ {
        sub(/: .*/, ": read digest"); print; next
      }
      { print }
    ' "$file")
    if [ "$(printf '%s\n' "$compact" | wc -c)" -le 2000 ]; then
      printf '%s\n' "$compact"
      return
    fi
    [ "$omit_rule" -eq 0 ] || break
    omit_rule=1
  done
  # Pathological remaining metadata must not silently overrun the preview.
  # The diagnostic requires the full safety records before any action.
  # shortcut: path lengths are not budgeted, so root and home paths of several
  # hundred bytes each can still overrun 2,000 bytes; budget them if such homes appear.
  printf 'STARTUP SUMMARY TOO LARGE: read the full digest prefix for placement (full rule: captain-shared.d/dell-first.md), then its lock, role, wake queue and supervision instructions before acting.\n'
  grep '^Full digest:' "$file"
  sed -n '/^Before any other action, read `/,/^Then read the current seat selector/p' "$file"
}

if [ "$RENDER_BACKLOG" -eq 0 ] && [ -z "${FM_SESSION_START_STAGE_FILE:-}" ]; then
  SESSION_START_BUDGET=${FM_SESSION_START_TIMEOUT:-120}
  # A non-positive or non-numeric budget is not a budget (`timeout 0` disables
  # the deadline outright), so an unusable value falls back to the default
  # rather than silently removing the bound.
  case "$SESSION_START_BUDGET" in ''|*[!0-9]*) SESSION_START_BUDGET=120 ;; esac
  [ "$SESSION_START_BUDGET" -gt 0 ] 2>/dev/null || SESSION_START_BUDGET=120
  SESSION_START_STAGE_FILE=$(mktemp "${TMPDIR:-/tmp}/fm-session-start-stage.XXXXXX" 2>/dev/null) || SESSION_START_STAGE_FILE=
  if [ -z "$SESSION_START_STAGE_FILE" ]; then
    # Without a breadcrumb the bound still holds; only the banner's precision
    # is lost, so the child still runs bounded.
    SESSION_START_STAGE_FILE=/dev/null
  fi
  # Without a summary file the child prints the full digest inline instead.
  SESSION_START_SUMMARY_FILE=$(mktemp "${TMPDIR:-/tmp}/fm-session-start-summary.XXXXXX" 2>/dev/null) \
    || SESSION_START_SUMMARY_FILE=
  if [ "$REEMIT" -eq 1 ]; then
    if [ -n "$SESSION_SOURCE" ]; then
      fm_run_timed "$SESSION_START_BUDGET" \
        env FM_SESSION_START_STAGE_FILE="$SESSION_START_STAGE_FILE" \
        FM_SESSION_START_SUMMARY_FILE="$SESSION_START_SUMMARY_FILE" \
        "$SCRIPT_DIR/fm-session-start.sh" --reemit --source "$SESSION_SOURCE"
    else
      fm_run_timed "$SESSION_START_BUDGET" \
        env FM_SESSION_START_STAGE_FILE="$SESSION_START_STAGE_FILE" \
        FM_SESSION_START_SUMMARY_FILE="$SESSION_START_SUMMARY_FILE" \
        "$SCRIPT_DIR/fm-session-start.sh" --reemit
    fi
  elif [ -n "$SESSION_SOURCE" ]; then
    fm_run_timed "$SESSION_START_BUDGET" \
      env FM_SESSION_START_STAGE_FILE="$SESSION_START_STAGE_FILE" \
      FM_SESSION_START_SUMMARY_FILE="$SESSION_START_SUMMARY_FILE" \
      "$SCRIPT_DIR/fm-session-start.sh" --source "$SESSION_SOURCE"
  else
    fm_run_timed "$SESSION_START_BUDGET" \
      env FM_SESSION_START_STAGE_FILE="$SESSION_START_STAGE_FILE" \
      FM_SESSION_START_SUMMARY_FILE="$SESSION_START_SUMMARY_FILE" \
      "$SCRIPT_DIR/fm-session-start.sh"
  fi
  SESSION_START_RC=$?
  [ -z "$SESSION_START_SUMMARY_FILE" ] || print_startup_summary "$SESSION_START_SUMMARY_FILE" 2>/dev/null
  # ANY nonzero child exit is a truncation: the banner contract promises that
  # a stage that cannot print is named. Exit 124 is the bound firing; any
  # other status means the child died or was killed mid-stage, which truncates
  # silently when unbanned - the parent must banner it, never exit 0 around it.
  if [ "$SESSION_START_RC" -ne 0 ]; then
    SESSION_START_LAST_STAGE=$(cat "$SESSION_START_STAGE_FILE" 2>/dev/null) || SESSION_START_LAST_STAGE=
    [ -n "$SESSION_START_LAST_STAGE" ] || SESSION_START_LAST_STAGE=unknown
    SESSION_START_PENDING=$(
      printf '%s\n' "$SESSION_START_STAGES" | tr ' ' '\n' |
        awk -v from="$SESSION_START_LAST_STAGE" '$0 == from {seen = 1} seen' | tr '\n' ' '
    )
    [ -n "${SESSION_START_PENDING# }" ] || SESSION_START_PENDING='(unknown - the digest may be incomplete anywhere)'
    BAR='●━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
    printf '\n%s\n' "$BAR"
    if [ "$SESSION_START_RC" -eq 124 ]; then
      printf '●  STARTUP TRUNCATED - SESSION START HIT ITS %ss RUNTIME BOUND\n' "$SESSION_START_BUDGET"
    else
      printf '●  STARTUP TRUNCATED - SESSION START DIED UNEXPECTEDLY (exit %s, not its runtime bound)\n' "$SESSION_START_RC"
    fi
    printf '●  It stopped during the "%s" stage, so everything above and the digest\n' "$SESSION_START_LAST_STAGE"
    printf '●  file (%s/.session-start-digest*) are COMPLETE only up to that point.\n' "$STATE"
    printf '●  RECONCILE these stages before acting on anything they would have shown:\n'
    printf '●    %s\n' "${SESSION_START_PENDING% }"
    printf '●  Rerun bin/fm-session-start.sh now to finish taking the helm. If it truncates\n'
    if [ "$SESSION_START_RC" -eq 124 ]; then
      printf '●  again, raise FM_SESSION_START_TIMEOUT and report the slow stage - a stage that\n'
      printf '●  cannot finish inside the bound is a fleet problem, not a reporting detail.\n'
    else
      printf '●  again, report the exit status and the stage - raising the runtime bound\n'
      printf '●  cannot help a digest that died, and a stage that dies is a fleet problem.\n'
    fi
    printf '%s\n' "$BAR"
  fi
  rm -f "$SESSION_START_STAGE_FILE" 2>/dev/null || true
  [ -z "$SESSION_START_SUMMARY_FILE" ] || rm -f "$SESSION_START_SUMMARY_FILE" 2>/dev/null || true
  exit 0
fi

PRIMARY_HARNESS=$("$SCRIPT_DIR/fm-harness.sh" 2>/dev/null || printf unknown)

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-public-followup-lib.sh
. "$SCRIPT_DIR/fm-public-followup-lib.sh"
# shellcheck source=bin/fm-trace-context-lib.sh
. "$SCRIPT_DIR/fm-trace-context-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-line-cap-lib.sh
. "$SCRIPT_DIR/fm-line-cap-lib.sh"
# shellcheck source=bin/fm-hold-reason-lib.sh
. "$SCRIPT_DIR/fm-hold-reason-lib.sh"
# shellcheck source=bin/fm-notion-held-lib.sh
. "$SCRIPT_DIR/fm-notion-held-lib.sh"
fm_notion_held_load "$DATA/backlog.md"

# Classify declared waits to compact their status history on every session start.
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# Count canonical data/secondmates.md route entries with the shared parser.
# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"

# One tasks-axi compatibility verdict per session start. The probe costs three
# tasks-axi subprocesses and this digest needs the same answer twice - here for
# the backlog listing and again inside the fm-bootstrap.sh child, which reports
# an incompatible build as OUTDATED. Computing it once and handing it, with the
# reason behind it, to that child collapses six subprocesses to three; the reason
# travels too so the child's OUTDATED requirement text names a missing capability
# without running the child's own `--help` probes over again. fm-tasks-axi-lib.sh
# owns both reuse layers and the one-hop consumption rule that keeps them out of
# any agent's environment.
if fm_tasks_axi_compatible; then TASKS_AXI_COMPATIBLE=1; else TASKS_AXI_COMPATIBLE=0; fi
TASKS_AXI_CHECK_REASON=$(fm_tasks_axi_check_reason)

STATUS_TAIL=${FM_SESSION_START_STATUS_TAIL:-5}
case "$STATUS_TAIL" in ''|*[!0-9]*) STATUS_TAIL=5 ;; esac
QUEUED_LIMIT=${FM_SESSION_START_QUEUED_LIMIT:-20}
case "$QUEUED_LIMIT" in ''|*[!0-9]*|0) QUEUED_LIMIT=20 ;; esac
HELD_LIMIT=${FM_SESSION_START_HELD_LIMIT:-20}
case "$HELD_LIMIT" in ''|*[!0-9]*|0) HELD_LIMIT=20 ;; esac
# One per-task endpoint read may never outlive this bound: a hung backend CLI
# becomes that task's endpoint: error line instead of the digest's whole
# runtime budget.
ENDPOINT_TIMEOUT=${FM_SESSION_START_ENDPOINT_TIMEOUT:-10}
case "$ENDPOINT_TIMEOUT" in ''|*[!0-9]*) ENDPOINT_TIMEOUT=10 ;; esac
if [ "$ENDPOINT_TIMEOUT" -gt 0 ] 2>/dev/null; then
  ENDPOINT_TIMEOUT=$((10#$ENDPOINT_TIMEOUT))
else
  ENDPOINT_TIMEOUT=10
fi
BACKLOG_FIELDS=blocked_by,hold_kind,hold_until

RULE='================================================================================'
SUBRULE='--------------------------------------------------------------------------------'

section() { printf '\n%s\n%s\n%s\n' "$RULE" "$1" "$RULE"; }
subsection() { printf '\n%s\n%s\n' "$1" "$SUBRULE"; }

# print_file_or_absent <path> <label>: full contents under a labeled
# subsection, or an explicit ABSENT marker. Absence is semantically
# meaningful for every one of these files (captain.md absent = firstmate
# repo built-in defaults, projects.md absent = rebuild from clones, etc. -
# .agents/firstmate-supervisor.md section 3) and must never be confused with an empty-but-present
# file, so the two cases print differently.
print_file_or_absent() {
  local path=$1 label=$2
  subsection "$label"
  if [ -f "$path" ]; then
    if [ -s "$path" ]; then
      cat "$path"
    else
      printf '(present, empty)\n'
    fi
  else
    printf 'ABSENT\n'
  fi
}

# print_secondmates_summary <path> <label>: list data/secondmates.md as its
# path and entry count rather than full text, preserving ABSENT and
# (present, empty) distinctions. Canonical entries are counted with the shared
# secondmate_registry_parse_line parser; any unrecognized "- " bullet lines are
# disclosed without dumping route text.
print_secondmates_summary() {
  local path=$1 label=$2 line entries=0 unrecognized=0 entry_word bullet_word
  subsection "$label"
  if [ ! -f "$path" ]; then
    printf 'ABSENT\n'
    return 0
  fi
  if [ ! -r "$path" ]; then
    printf '%s (unreadable; check permissions before routing)\n' "$path"
    return 0
  fi
  if [ ! -s "$path" ]; then
    printf '(present, empty) - %s (0 entries)\n' "$path"
    return 0
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "- "*)
        if secondmate_registry_parse_line "$line"; then
          entries=$((entries + 1))
        else
          unrecognized=$((unrecognized + 1))
        fi
        ;;
    esac
  done < "$path"
  entry_word=entries
  [ "$entries" -eq 1 ] && entry_word=entry
  if [ "$unrecognized" -gt 0 ]; then
    bullet_word='unrecognized bullet lines'
    [ "$unrecognized" -eq 1 ] && bullet_word='unrecognized bullet line'
    printf '%s (%d %s, %d %s; read directly when routing or inspecting secondmate routes)\n' \
      "$path" "$entries" "$entry_word" "$unrecognized" "$bullet_word"
  else
    printf '%s (%d %s; read directly when routing or inspecting secondmate routes)\n' \
      "$path" "$entries" "$entry_word"
  fi
}

print_backlog_pointer() {
  printf 'Full task bodies remain available on demand: bin/fm-tasks-axi.sh show <id> --full when compatible tasks-axi is available, or data/backlog.md.\n'
}

# A queued title line whose own text already marks it held or blocked. The
# manual renderer has no task model, so this is the only signal it gets, and it
# is the one tasks-axi's markdown backend writes: "(hold: ...)", "(hold-kind:
# ...)", and "blocked-by: ...". Bracket expressions rather than backslashes,
# because awk's -v applies escape processing before the regex is ever compiled.
MANUAL_KEEP_RE='[(]hold|blocked-by:'

print_backlog_manual_compact() {
  local path=$1 reason=$2
  printf 'compact backlog listing (%s; done rows omitted; every in-flight and blocked title line kept; held bounded to %s; other queued bounded to %s; indented task bodies omitted)\n' \
    "$reason" "$HELD_LIMIT" "$QUEUED_LIMIT"
  # Newline-separated ids go through ENVIRON: BSD awk rejects them in -v.
  { FM_NOTION_HELD_IDS=$FM_NOTION_HELD_IDS awk -v max="$QUEUED_LIMIT" -v hmax="$HELD_LIMIT" -v keep_re="$MANUAL_KEEP_RE" '
    BEGIN { n = split(ENVIRON["FM_NOTION_HELD_IDS"], a, "\n"); for (i = 1; i <= n; i++) drop[a[i]] = 1 }
    function state_for_heading(line, heading) {
      heading = line
      sub(/^##[[:space:]]+/, "", heading)
      sub(/[[:space:]]+$/, "", heading)
      if (heading == "In flight") return "in_flight"
      if (heading == "Queued") return "queued"
      if (heading == "Done") return "done"
      return ""
    }
    /^##[[:space:]]+/ {
      state = state_for_heading($0)
      # The Done heading is recognized so its items are skipped, never printed.
      if (state != "" && state != "done") print $0
      next
    }
    state == "in_flight" && /^[-*][[:space:]]+/ { in_flight++; print $0; next }
    state == "done" && /^[-*][[:space:]]+/ { done_total++; next }
    state == "queued" && /^[-*][[:space:]]+/ {
      id = $0; sub(/^[-*][[:space:]]+(\[.\][[:space:]]+)?/, "", id); sub(/[[:space:]].*/, "", id)
      if (id in drop) { notion_held++; next }
      queued_total++
      # Blocked first: a row both blocked and held is never cut by the held cap.
      if ($0 ~ /blocked-by:/) { gated++; print $0; next }
      if ($0 ~ keep_re) {
        held_total++
        if (held_shown < hmax) { held_shown++; gated++; print $0 }
        next
      }
      if (plain_shown < max) { plain_shown++; print $0 }
      next
    }
    END {
      if (notion_held) printf "%d held on Notion cards (not listed)\n", notion_held
      plain_total = queued_total - gated - (held_total - held_shown)
      if (in_flight + queued_total + done_total == 0) {
        print "(no backlog item title lines found)"
      } else {
        printf "(shown %d in-flight, %d held or blocked queued, %d of %d other queued title line(s); %d done row(s) omitted)\n", \
          in_flight, gated, plain_shown, plain_total, done_total
        if (plain_total > plain_shown) {
          printf "(%d more queued - raise FM_SESSION_START_QUEUED_LIMIT or read data/backlog.md for the rest)\n", plain_total - plain_shown
        }
        if (held_total > 0) printf "(shown %d of %d held title line(s))\n", held_shown, held_total
        if (held_total > held_shown) {
          printf "(%d more held - raise FM_SESSION_START_HELD_LIMIT or read data/backlog.md for the rest)\n", held_total - held_shown
        }
      }
    }
  ' "$path" || printf 'title-line listing failed (awk exit %s) - read data/backlog.md\n' "$?"; } | fm_hold_reason_decode_stream markdown
}

# tasks-axi closes every listing with its own help block. This section composes
# four listings, so keeping them would repeat the same pointers four times, once
# per group, each carrying this home's full backlog path. The section prints one
# equivalent pointer of its own (print_backlog_pointer), so the per-group help
# blocks stop at their `help[` header instead.
strip_axi_help() {
  awk '/^help\[/ { exit } { print }'
}

# Bound the dispatchable-now listing without rewriting the tool's own rendering:
# `tasks-axi ready` rows are the indented lines under its ready[N]{...} header,
# and every other line it prints (its count, its public-followup line) passes
# through untouched. Whatever is cut is disclosed exactly.
print_ready_queued_bounded() {
  local ready=$1
  printf '%s\n' "$ready" | awk -v max="$QUEUED_LIMIT" '
    /^help\[/ { exit }
    /^ready\[/ { rows = 1; print; next }
    rows && /^[[:space:]]/ {
      total++
      if (shown < max) { print; shown++ }
      next
    }
    { rows = 0; print }
    END {
      if (total > 0) {
        printf "(shown %d of %d ready queued item(s))\n", shown, total
        if (total > shown) {
          printf "(%d more queued - bin/fm-tasks-axi.sh ready)\n", total - shown
        }
      }
    }
  '
}

# Bound the held group's rows (indented listing lines; every other line passes
# through) and disclose exactly what was cut.
print_held_bounded() {
  awk -v max="$HELD_LIMIT" '
    /^  / { total++; if (shown < max) { print; shown++ }; next }
    { print }
    END {
      if (total > 0) printf "(shown %d of %d held item(s))\n", shown, total
      if (total > shown) printf "(%d more held - bin/fm-tasks-axi.sh list --state held)\n", total - shown
    }
  '
}

# Filter only rows already emitted by the in-flight listing, retaining the
# tool's headers and explicit counts (which are labeled as pre-deduplication).
print_deduped_held() {
  local in_flight=$1 held=$2
  { printf '%s\n' "$in_flight" | strip_axi_help; printf '\034\n';
    printf '%s\n' "$held" | strip_axi_help; } | awk '
    $0 == "\034" { held = 1; next }
    /^[[:space:]]/ {
      id = $0; sub(/^[[:space:]]+/, "", id); sub(/,.*/, "", id)
      if (!held) { seen[id] = 1; next }
      if (id in seen) next
    }
    held { print }
  '
}

print_backlog_tasks_axi_compact() {
  local path=$1 in_flight held blocked ready err
  if ! in_flight=$(tasks-axi list --file "$path" --state in_flight --fields "$BACKLOG_FIELDS" 2>&1); then
    err=$in_flight
  elif ! held=$(tasks-axi list --file "$path" --state held --fields "$BACKLOG_FIELDS" 2>&1); then
    err=$held
  elif ! blocked=$(tasks-axi list --file "$path" --state queued --blocked --fields "$BACKLOG_FIELDS" 2>&1); then
    err=$blocked
  elif ! ready=$(tasks-axi ready --file "$path" 2>&1); then
    err=$ready
  else
    BACKLOG_SUMMARY=$(
      printf 'in flight: %s; held: %s (bin/fm-tasks-axi.sh list --state held); blocked queued: %s; ready queued: %s' \
        "$(printf '%s\n' "$in_flight" | strip_axi_help | axi_row_ids | cap_words 30)" \
        "$(print_deduped_held "$in_flight" "$held" | fm_notion_held_filter_toon | axi_row_count)" \
        "$(printf '%s\n' "$blocked" | strip_axi_help | axi_row_count)" \
        "$(printf '%s\n' "$ready" | awk '/^help\[/ { exit } /^ready\[/ { r = 1; next } r && /^[[:space:]]/ { n++; next } { r = 0 } END { print n + 0 }')"
    )
    printf 'compact backlog listing (tasks-axi; done rows omitted; hold reasons omitted, use bin/fm-tasks-axi.sh show <id> --full; overlapping in-flight/held rows shown once; held bounded to %s; ready queued bounded to %s; task bodies omitted)\n' \
      "$HELD_LIMIT" "$QUEUED_LIMIT"
    printf '\nin flight:\n'
    printf '%s\n' "$in_flight" | strip_axi_help
    printf '\nheld (captain- or time-gated; in-flight rows already shown above omitted; tool counts include overlaps):\n'
    # IDs are the first field of tasks-axi listing rows. Do not parse titles
    # or reasons as CSV: those fields may contain quoted commas/newlines.
    # This listing requests no reason/body fields, so each identity is one row.
    print_deduped_held "$in_flight" "$held" | fm_notion_held_filter_toon | print_held_bounded
    printf '\nblocked queued:\n'
    printf '%s\n' "$blocked" | strip_axi_help | fm_notion_held_filter_toon
    printf '\nready queued (dispatchable now):\n'
    print_ready_queued_bounded "$ready"
    return 0
  fi
  printf 'tasks-axi compact listing failed; falling back to title-line rendering.\n'
  BACKLOG_SUMMARY='tasks-axi listing FAILED; title-line fallback printed there'
  printf '%s\n' "$err"
  print_backlog_manual_compact "$path" "fallback"
}

# The ids (first field) of a tasks-axi listing's indented rows, space-separated,
# or "none"; axi_row_count counts the same rows.
axi_row_ids() {
  awk '/^  / { id = $0; sub(/^  /, "", id); sub(/,.*/, "", id); out = out (out ? " " : "") id }
    END { print (out ? out : "none") }'
}
axi_row_count() { awk '/^  / { n++ } END { print n + 0 }'; }

# cap_words <max>: at most <max> space-separated words of stdin and at most 80
# characters, then "+N more", reserving preview space for the placement rule.
# No summary list can push the summary past the
# hook preview.
cap_words() {
  awk -v max="$1" '{ for (i = 1; i <= NF; i++) { n++
      if (n <= max && length(out) + length($i) < 80) { out = out (out ? " " : "") $i; kept++ } } }
    END { if (n > kept) out = out " +" (n - kept) " more"; print out }'
}

# Sets BACKLOG_SUMMARY, the one backlog line for the stdout summary.
print_backlog_compact() {
  local path=$1 label=$2 listing
  subsection "$label"
  BACKLOG_SUMMARY=
  if [ -f "$path" ]; then
    if [ -s "$path" ]; then
      if fm_tasks_axi_backend_available "$CONFIG"; then
        print_backlog_tasks_axi_compact "$path"
      else
        if fm_backlog_backend_manual "$CONFIG"; then
          listing=$(print_backlog_manual_compact "$path" "manual backend")
        else
          listing=$(print_backlog_manual_compact "$path" "tasks-axi unavailable or incompatible")
        fi
        printf '%s\n' "$listing"
        BACKLOG_SUMMARY=$(printf 'in flight: %s; %s' \
          "$(printf '%s\n' "$listing" | awk '
            /^##[[:space:]]+/ { f = ($0 ~ /^##[[:space:]]+In flight[[:space:]]*$/); next }
            f && /^[-*][[:space:]]+/ { l = $0; sub(/^[-*][[:space:]]+(\[.\][[:space:]]+)?/, "", l); sub(/[[:space:]].*/, "", l); out = out (out ? " " : "") l }
            END { print (out ? out : "none") }' | cap_words 30)" \
          "$(printf '%s\n' "$listing" | grep '^(shown ' | tr '\n' ' ')")
      fi
      [ -n "$BACKLOG_SUMMARY" ] || BACKLOG_SUMMARY='listing printed there'
      print_backlog_pointer
    else
      printf '(present, empty)\n'
      BACKLOG_SUMMARY='(present, empty)'
    fi
  else
    printf 'ABSENT\n'
    BACKLOG_SUMMARY=ABSENT
  fi
}

print_status_tail() {
  local status=$1 compact=${2:-1} line latest
  if [ "$compact" -eq 1 ]; then
    latest=$(last_status_line "$status")
    if status_is_paused_or_captain_held "$latest"; then
      printf 'status history compacted (declared paused/held; latest wake-EVENT, not current state; full log: %s):\n' "$status"
      printf '%s\n' "$latest" | fm_notion_held_filter_status "$(basename "$status" .status)" | while IFS= read -r line; do fm_cap_line "$line"; done
      return 0
    fi
  fi
  printf 'status tail (last %s line(s), each capped at %s characters, wake-EVENT history, not current state; full log: %s):\n' \
    "$STATUS_TAIL" "$FM_LINE_CAP_DEFAULT" "$status"
  # A crewmate writes its own status lines, so their length is unbounded: one
  # observed line ran 865 characters. Cap each one the way the wake digest's
  # OPEN DECISIONS section does; the lede carries the state word and the key,
  # and the full log path above reaches the rest.
  while IFS= read -r line || [ -n "$line" ]; do
    fm_cap_line "$line"
  done < <(tail -n "$STATUS_TAIL" "$status" | fm_notion_held_filter_status "$(basename "$status" .status)")
}

# A display projection, never a replacement for the meta format or a current
# state classifier. Preserve values without shell interpretation, and do not cap
# paths/URLs. Unknown and malformed records remain available by the full path.
print_meta_summary() {
  local meta=$1 key value
  printf 'meta summary:'
  while IFS='=' read -r key value || [ -n "$key" ]; do
    case "$key" in
      kind|window|terminal|t3_thread_id|worktree|harness|backend|project|branch|base_branch|pr|home)
        printf ' %s=%q' "$key" "$value" ;;
    esac
  done < "$meta"
  printf '\n'
}

# fm_session_start_endpoint_read <backend> <target> [expected-label] [remote-id]:
# ONE bounded, crash-isolated endpoint-liveness read. The read runs in its own
# bash under fm_run_timed's bound instead of in this digest process, because
# a per-task backend liveness read that dies mid-read would otherwise take
# every later stage with it. Isolation turns any death, hang, or nonzero
# surprise in one task's read into that task's own endpoint line - never a
# silently missing rest of digest. The inner bash re-sources fm-backend.sh
# per read; that cost is a few milliseconds per task and buys the isolation.
# A remote secondmate (its meta records remote_host=) is read on its own host
# through fm_backend_remote_endpoint_state instead: exit 0 alive, 1 when the
# host itself says dead or missing, 2 when the host or endpoint gave no verdict.
# For a remote read, fm_backend_remote_endpoint_state owns the per-call timeout
# (clamped to ENDPOINT_TIMEOUT) so it reaps its ssh process group cleanly before
# returning, while the outer fm_run_timed stays above its KILL grace as a
# crash/hang backstop for the child bash.
fm_session_start_endpoint_read() {  # <backend> <target> [expected-label] [remote-id]
  local backend=$1 target=$2 label=${3:-} remote_id=${4:-} remote_bound remote_override outer_bound
  if [ -n "$remote_id" ]; then
    remote_bound=$ENDPOINT_TIMEOUT
    case "${FM_BACKEND_REMOTE_STATE_TIMEOUT:-}" in
      ''|*[!0-9]*) ;;
      *)
        if [ "$FM_BACKEND_REMOTE_STATE_TIMEOUT" -gt 0 ] 2>/dev/null; then
          remote_override=$((10#$FM_BACKEND_REMOTE_STATE_TIMEOUT))
          [ "$remote_override" -lt "$remote_bound" ] && remote_bound=$remote_override
        fi
        ;;
    esac
    outer_bound=$((remote_bound + 3))
    [ "$outer_bound" -gt "$remote_bound" ] 2>/dev/null || outer_bound=$remote_bound
    # shellcheck disable=SC2016  # Positional parameters expand inside the child bash, not here.
    fm_run_timed "$outer_bound" env FM_HOME="$FM_HOME" \
      FM_BACKEND_REMOTE_STATE_TIMEOUT="$remote_bound" bash -c '
      . "$1"
      case "$(fm_backend_remote_endpoint_state "$2")" in
        alive) exit 0 ;;
        dead|missing) exit 1 ;;
        *) exit 2 ;;
      esac
    ' _ "$SCRIPT_DIR/fm-backend.sh" "$remote_id"
    return $?
  fi
  # shellcheck disable=SC2016  # Positional parameters expand inside the child bash, not here.
  fm_run_timed "$ENDPOINT_TIMEOUT" env FM_HOME="$FM_HOME" bash -c '
    . "$1"
    fm_backend_target_exists "$2" "$3" "$4"
  ' _ "$SCRIPT_DIR/fm-backend.sh" "$backend" "$target" "$label"
}

hash_file_sha256() {
  local file=$1 digest
  [ -f "$file" ] || return 1
  if command -v shasum >/dev/null 2>&1; then
    digest=$(shasum -a 256 "$file" 2>/dev/null | awk '
      length($1) == 64 && $1 !~ /[^[:xdigit:]]/ { print "sha256:" $1; found=1; exit }
      END { if (!found) exit 1 }
    ') && [ -n "$digest" ] && { printf '%s\n' "$digest"; return 0; }
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    digest=$(sha256sum "$file" 2>/dev/null | awk '
      length($1) == 64 && $1 !~ /[^[:xdigit:]]/ { print "sha256:" $1; found=1; exit }
      END { if (!found) exit 1 }
    ') && [ -n "$digest" ] && { printf '%s\n' "$digest"; return 0; }
  fi
  return 1
}

# A pre-split home has only AGENTS.md; retain its baseline representation.
# Split homes also fingerprint the complete supervisor contract so a contract-
# only update cannot hide behind an unchanged seat selector.
hash_supervisor_instructions() {
  local router_hash contract_hash
  router_hash=$(hash_file_sha256 "$FM_ROOT/AGENTS.md") || return 1
  if [ -e "$FM_ROOT/.agents/firstmate-supervisor.md" ] || [ -L "$FM_ROOT/.agents/firstmate-supervisor.md" ]; then
    contract_hash=$(hash_file_sha256 "$FM_ROOT/.agents/firstmate-supervisor.md") || return 1
    printf '%s:%s\n' "$router_hash" "$contract_hash"
  else
    printf '%s\n' "$router_hash"
  fi
}

# The baseline describes instructions this true session started with, not the
# most recently emitted instructions. It is intentionally immutable for this
# lock owner: every later stale-context rebuild needs the current file again.
write_agents_baseline() {  # <lock-pid> <agents-hash>
  local lock_pid=$1 agents_hash=$2 tmp
  [ -n "$lock_pid" ] && [ -n "$agents_hash" ] || return 1
  tmp=$(mktemp "$STATE/.session-start-agents-baseline.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n%s\n' "$lock_pid" "$agents_hash" > "$tmp" 2>/dev/null \
    && mv -f "$tmp" "$AGENTS_BASELINE_FILE" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

agents_baseline_drifted() {  # <rebuilding-session-pid>
  local lock_pid=$1 baseline_pid baseline_hash current_hash
  [ -f "$AGENTS_BASELINE_FILE" ] && [ ! -L "$AGENTS_BASELINE_FILE" ] || return 0
  baseline_pid=$(sed -n '1p' "$AGENTS_BASELINE_FILE" 2>/dev/null || true)
  baseline_hash=$(sed -n '2p' "$AGENTS_BASELINE_FILE" 2>/dev/null || true)
  current_hash=$(hash_supervisor_instructions 2>/dev/null || true)
  [ -n "$current_hash" ] || return 0
  [ "$baseline_pid" = "$lock_pid" ] && [ "$baseline_hash" = "$current_hash" ] && return 1
  return 0
}

# A split contract is read as supervisor context, not auto-injected as native
# project instructions, so rebuild delivery must include it even without drift.
# Pre-split homes retain the existing version-scoped Pi cache-refresh behavior.
agents_refresh_required() {  # <rebuilding-session-pid>
  local lock_pid=$1
  if [ -f "$FM_ROOT/.agents/firstmate-supervisor.md" ]; then
    case "$PRIMARY_HARNESS:$SESSION_SOURCE" in claude:startup|claude:new) return 0 ;; esac
    case "$SESSION_SOURCE" in compact|clear) return 0 ;; esac
  fi
  case "$PRIMARY_HARNESS:$SESSION_SOURCE" in
    pi:compact|pi-signed:compact) ;;
    *) return 1 ;;
  esac
  agents_baseline_drifted "$lock_pid"
}

print_agents_refresh_if_required() {  # <rebuilding-session-pid>
  local lock_pid=$1
  agents_refresh_required "$lock_pid" || return 0
  section "CURRENT AGENTS.md - INSTRUCTION REFRESH"
  if [ "$PRIMARY_HARNESS" = claude ] && [ -f "$FM_ROOT/.agents/firstmate-supervisor.md" ]; then
    printf "Before any other action, read \`%s/.agents/firstmate-supervisor.md\` completely.\n" "$FM_ROOT"
    printf 'Use the Read tool alone and wait for its complete result before any other tool call.\n'
    printf 'Read it before opening any launch message, operational inbox, or steering inbox.\n'
    printf 'This notice is not the contract; neither a hook preview nor prior context replaces that read.\n'
    printf "Then read the current seat selector \`%s/AGENTS.md\` and follow the current instructions.\n" "$FM_ROOT"
    return 0
  fi
  if [ -f "$FM_ROOT/AGENTS.md" ]; then
    cat <<'EOF'
The on-disk seat selector and complete supervisor contract below supersede the
instruction copy this session started with. Apply them as the current Firstmate
instruction contract.

EOF
    cat "$FM_ROOT/AGENTS.md"
    if [ -f "$FM_ROOT/.agents/firstmate-supervisor.md" ]; then
      printf '\nCURRENT .agents/firstmate-supervisor.md\n\n'
      cat "$FM_ROOT/.agents/firstmate-supervisor.md"
    fi
  else
    printf 'The original AGENTS.md baseline no longer matches, but the current file is absent.\n'
  fi
}

# Select by the stable full-rule reference, never by a captain's wording or
# host names. Fold Markdown continuation lines into the same bullet so its
# operative requirement and pointer travel together on both delivery surfaces.
placement_rule() {
  local source=$DATA/captain-shared.md
  if [ ! -f "$source" ]; then
    printf 'placement rule: ABSENT source %s; no rule available.\n' "$source"
  elif [ ! -r "$source" ]; then
    printf 'placement rule: unreadable source %s; no rule available.\n' "$source"
  else
    awk '
      function emit() {
        if (bullet ~ /captain-shared[.]d\/dell-first[.]md/) { print bullet; found=1; exit }
      }
      function append(line) {
        sub(/^[[:space:]]+/, "", line); bullet=bullet " " line; blank=0
      }
      /^ ? ? ?[-*+][[:space:]]+/ {
        depth=match($0, /[^[:space:]]/)-1
        if (bullet != "" && depth > bullet_depth) { append($0); next }
        emit(); bullet=$0; bullet_depth=depth; blank=0; next
      }
      /^[[:space:]]*$/ { blank=1; next }
      /^[[:space:]]+[^[:space:]]/ { if (bullet != "") append($0); next }
      !blank && bullet != "" && $0 !~ /^(#|```|~~~)/ { append($0); next }
      { emit(); bullet=""; blank=0 }
      END {
        if (!found) emit()
        if (!found) print "placement rule: no bullet referencing captain-shared.d/dell-first.md in " FILENAME
      }
    ' "$source"
  fi
}

AGENTS_START_HASH=
if [ "$REEMIT" -eq 0 ] && [ "$SESSION_SOURCE" = startup ]; then
  AGENTS_START_HASH=$(hash_supervisor_instructions 2>/dev/null || true)
fi

# Read-only rendering seam: no fleet ownership, queue drain, bootstrap, or
# digest/cursor writes. Used to verify the actual renderer over an existing home.
if [ "$RENDER_BACKLOG" -eq 1 ]; then
  print_backlog_compact "$DATA/backlog.md" "data/backlog.md"
  printf 'BACKLOG SUMMARY: %s\n' "$BACKLOG_SUMMARY"
  exit 0
fi

# --- 1. lock -----------------------------------------------------------
stage lock
LOCK_OUT=$("$SCRIPT_DIR/fm-lock.sh" 2>&1)
LOCK_RC=$?
READ_ONLY=0
[ "$LOCK_RC" -eq 0 ] || READ_ONLY=1

# The full digest goes to a file and stdout carries only the compact summary, so
# the hook output fits a harness's inline preview (Claude: about 2,000
# characters). The child appends summary lines to the parent's summary file,
# which the parent prints after the child ends; the child never holds the real
# stdout once the digest file is open, so no detached grandchild can keep the
# hook's output pipe open. A read-only session writes its own digest file so it
# never replaces the lock holder's.
SUMMARY_FILE=${FM_SESSION_START_SUMMARY_FILE:-}
DIGEST_FILE=$STATE/.session-start-digest
[ "$READ_ONLY" -eq 0 ] || DIGEST_FILE=$STATE/.session-start-digest.read-only
if [ -z "$SUMMARY_FILE" ]; then
  DIGEST_FILE=
elif ! { : > "$DIGEST_FILE" && chmod 600 "$DIGEST_FILE"; } 2>/dev/null || ! exec 1>>"$DIGEST_FILE"; then
  printf 'SESSION START: could not write the digest file %s, so the full digest follows inline.\n' "$DIGEST_FILE" >> "$SUMMARY_FILE"
  DIGEST_FILE=
fi
# shellcheck disable=SC2059 # callers pass the format string
summary_line() { [ -z "$SUMMARY_FILE" ] || printf "$@" >> "$SUMMARY_FILE"; }
# digest_line_ref: the digest line where the next section starts, for a summary pointer.
digest_line_ref() {
  local n
  [ -n "$DIGEST_FILE" ] || { printf 'inline'; return 0; }
  n=$(wc -l < "$DIGEST_FILE" 2>/dev/null) || n=0
  printf 'L%d' "$((n + 2))"
}
if [ "$REEMIT" -eq 1 ]; then
  summary_line 'SESSION START (context re-emit) - %s\n' "$FM_HOME"
else
  summary_line 'SESSION START - %s\n' "$FM_HOME"
fi
if [ -n "$DIGEST_FILE" ]; then
  summary_line 'Full digest: %s (section pointers: Lnn)\n' "$DIGEST_FILE"
fi
# shellcheck disable=SC2016 # Backticks are literal prompt markup.
summary_line 'Shell directory persists: never run a top-level `cd`/`pushd`/`popd` here; use absolute paths or `( cd ... && ... )`.\n'

PLACEMENT_RULE=$(placement_rule)
PLACEMENT_AT=L1
[ -n "$DIGEST_FILE" ] || PLACEMENT_AT=inline
summary_line 'Read FIRST (%s): placement rule from data/captain-shared.md\n%s\n' "$PLACEMENT_AT" "$PLACEMENT_RULE"
printf 'PLACEMENT RULE - %s/captain-shared.md\n%s\n' "$DATA" "$PLACEMENT_RULE"

if [ "$REEMIT" -eq 1 ]; then
  section "SESSION START (CONTEXT RE-EMIT) - $FM_HOME"
  printf 'This session already took the helm at its own startup and has only lost its\n'
  printf 'context. Lock ownership is re-verified and the durable records below are\n'
  printf 'reprinted, but the sweeps startup already reconciled - project clone refresh,\n'
  printf 'secondmate convergence and liveness, pending remote handoff\n'
  printf 'retry, X-mode artifact writes, and stale Herdr child cleanup - are NOT repeated.\n'
  printf 'Queued wakes ARE still drained: they arrived after startup and are this turn work.\n'
else
  section "SESSION START - $FM_HOME"
fi
# shellcheck disable=SC2016 # Backticks are literal prompt markup.
printf 'This shell'"'"'s working directory persists; never run a top-level `cd`/`pushd`/`popd` here - use absolute paths, `git -C`, or `( cd ... && ... )`.\n'
summary_line 'lock (%s): %s\n' "$(digest_line_ref)" "$(printf '%s' "$LOCK_OUT" | tr '\n' ' ' | cut -c1-200)"
subsection "LOCK"
printf '%s\n' "$LOCK_OUT"
if [ "$READ_ONLY" -eq 1 ]; then
  summary_line 'READ-ONLY SESSION: fleet lock ownership was not verified, so every mutating step was skipped; do not spawn, steer, merge, drain, or otherwise mutate fleet state from this session.\n'
  BAR='●━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
  {
    printf '%s\n' "$BAR"
    printf '●  READ-ONLY SESSION - FLEET LOCK OWNERSHIP WAS NOT VERIFIED\n'
    printf '●  %s\n' "$LOCK_OUT"
    printf '●  Skipping every mutating step: stale Herdr child cleanup,\n'
    printf '●  secondmate convergence, secondmate liveness, pending remote handoff retry,\n'
    printf '●  X-mode artifacts, fleet sync, and wake-queue drain. Detect-only bootstrap\n'
    printf '●  diagnostics and the rest of this read-only-safe digest still ran below.\n'
    printf '●  Operate read-only until this resolves - do not spawn, steer, merge, or\n'
    printf '●  otherwise mutate fleet state from this session.\n'
    printf '%s\n' "$BAR"
  }
fi
# The rebuilding session's identity is the lock line 1 it now holds - a pid or a
# named holder - the same value the completion and AGENTS baseline records are
# keyed to. A read-only session holds no line, so it has no identity to match
# and always refreshes against its own startup copy.
REBUILDING_SESSION_PID=
if [ "$READ_ONLY" -eq 0 ]; then
  REBUILDING_SESSION_PID=$(head -n 1 "$STATE/.lock" 2>/dev/null || true)
  fm_session_lock_identity_valid "$REBUILDING_SESSION_PID" || REBUILDING_SESSION_PID=
fi
# Instruction refresh stays inline; Claude receives a mandatory complete-file
# read pointer instead of contract bytes its native hook would truncate.
if [ -n "$DIGEST_FILE" ]; then
  print_agents_refresh_if_required "$REBUILDING_SESSION_PID" >> "$SUMMARY_FILE"
else
  print_agents_refresh_if_required "$REBUILDING_SESSION_PID"
fi

# --- 1b. home role -------------------------------------------------------
# This home's firstmate-repository role: user/operator unless an explicit
# local or receipt-proven inherited grant says otherwise (bin/fm-role-lib.sh).
# Purely local resolution - no network, no gh call.
stage role
subsection "HOME ROLE"
ROLE_OUT=$(FM_HOME="$FM_HOME" FM_CONFIG_OVERRIDE="$CONFIG" "$SCRIPT_DIR/fm-role.sh" report 2>/dev/null) \
  || ROLE_OUT='fm-role: unknown (bin/fm-role.sh report failed)'
printf '%s\n' "$ROLE_OUT"
summary_line '%s\n' "$ROLE_OUT"

if [ "$READ_ONLY" -eq 0 ]; then
  if [ "$REEMIT" -eq 0 ]; then
    rm -f "$COMPLETION_FILE" 2>/dev/null || true
  fi
  fm_trace_context_session_start "$CONFIG" "$STATE/.trace-context-effective"
  # A full locked start publishes this home's current structured summary.
  # Publication is side-band and best-effort, so it can never change the
  # session-start result. A context re-emit is not another session start.
  if [ "$REEMIT" -eq 0 ]; then
    "$SCRIPT_DIR/fm-home-summary-refresh.sh" --best-effort || true
  fi
  # Every network call and the potentially slow inactive-outcome startup scan
  # are launched HERE, detached and bounded, so they run concurrently with the
  # whole digest below instead of in front of it. Step 7 harvests whatever has
  # finished, without ever waiting.
  # --reemit passes --locked 0 for the same reason it runs bootstrap detect-only:
  # this process already ran the mutating sweeps at its own startup, so only the
  # read-only GitHub-auth probe is owed. A read-only session starts nothing at
  # all: it holds no mutation authority for the sweeps, and it must not spawn,
  # steer, or merge anyway, so it has no action left for an auth verdict to gate.
  NETWORK_STAGE_LOCKED=1
  [ "$REEMIT" -eq 0 ] || NETWORK_STAGE_LOCKED=0
  "$SCRIPT_DIR/fm-startup-network.sh" start \
    --locked "$NETWORK_STAGE_LOCKED" --harvest-pid $$ >/dev/null 2>&1 || true
fi

# --- 2. bootstrap --------------------------------------------------------
# FM_BOOTSTRAP_NETWORK=skip on every path: bootstrap's own network half is what
# the deferred stage above is running right now, and running it twice would both
# re-block this digest and race the worker's sweeps against themselves.
stage bootstrap
BOOT_AT=$(digest_line_ref)
subsection "BOOTSTRAP"
if [ "$READ_ONLY" -eq 1 ]; then
  BOOT_OUT=$(FM_BOOTSTRAP_DETECT_ONLY=1 FM_BOOTSTRAP_NETWORK=skip \
    FM_TASKS_AXI_COMPATIBLE="$TASKS_AXI_COMPATIBLE" \
    FM_TASKS_AXI_CHECK_REASON="$TASKS_AXI_CHECK_REASON" "$SCRIPT_DIR/fm-bootstrap.sh" 2>&1)
elif [ "$REEMIT" -eq 1 ]; then
  BOOT_OUT=$(FM_BOOTSTRAP_DETECT_ONLY=1 FM_BOOTSTRAP_LOCKED=1 FM_BOOTSTRAP_NETWORK=skip \
    FM_TASKS_AXI_COMPATIBLE="$TASKS_AXI_COMPATIBLE" \
    FM_TASKS_AXI_CHECK_REASON="$TASKS_AXI_CHECK_REASON" "$SCRIPT_DIR/fm-bootstrap.sh" 2>&1)
else
  BOOT_OUT=$(
    "$SCRIPT_DIR/fm-herdr-session-cleanup.sh" 2>&1 || true
    FM_BOOTSTRAP_NETWORK=skip FM_TASKS_AXI_COMPATIBLE="$TASKS_AXI_COMPATIBLE" \
      FM_TASKS_AXI_CHECK_REASON="$TASKS_AXI_CHECK_REASON" \
      "$SCRIPT_DIR/fm-bootstrap.sh" 2>&1
  )
fi
if [ -n "$BOOT_OUT" ]; then
  printf '%s\n' "$BOOT_OUT"
  summary_line 'bootstrap (%s): %s diagnostic line(s)\n' "$BOOT_AT" "$(printf '%s\n' "$BOOT_OUT" | grep -c .)"
else
  printf '(silent - all good)\n'
  summary_line 'bootstrap: silent - all good\n'
fi

# --- 3. wake-drain ---------------------------------------------------------
# The inactive-outcome startup scan runs in the deferred worker launched above,
# where its potentially slow current-state reads cannot block this digest. It
# publishes findings through the same durable queue drained here; the watcher's
# separate 900-second cadence remains unchanged.
# Presented records are this turn's first work queue and remain durable until
# post-handling acknowledgement. The drain's separate OPEN DECISIONS section
# remains actionable even when that queue is empty (.agents/firstmate-supervisor.md sections 3 and 8).
# The drain also runs fm-guard.sh internally on the locked path, so the
# tangle/watcher-liveness alarms land right here too, ahead of the bulk digest
# below. The read-only path never touches the queue because it lacks mutation
# authority, and another session may be actively handling it. It still runs
# fm-guard.sh directly with non-mutating advisory text, so the same alarms
# surface without repair commands.
stage wake-queue
WAKE_AT=$(digest_line_ref)
subsection "WAKE QUEUE"
QLEN=0
[ -s "$STATE/.wake-queue" ] && QLEN=$(grep -c . "$STATE/.wake-queue" 2>/dev/null || printf '0')
if [ "$READ_ONLY" -eq 1 ]; then
  printf 'skipped (read-only session) - %s record(s) remain queued because this session lacks verified fleet-lock ownership.\n' "$QLEN"
  GUARD_OUT=$(FM_GUARD_READ_ONLY=1 "$SCRIPT_DIR/fm-guard.sh" 2>&1)
  [ -n "$GUARD_OUT" ] && printf '%s\n' "$GUARD_OUT"
  if [ -n "$GUARD_OUT" ]; then
    summary_line 'wake queue (%s): skipped (read-only) - %s record(s) remain queued; guard alarms printed there\n' "$WAKE_AT" "$QLEN"
  else
    summary_line 'wake queue: skipped (read-only) - %s record(s) remain queued\n' "$QLEN"
  fi
else
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-branch-outcome.sh" seed-tail >/dev/null 2>&1 || true
  # Pi supervision-branch recovery, locked path only: clear leases whose
  # supervising session died, and surface outcomes the branch stored durably
  # that never reached main (docs/pi-supervision-branch.md). Gated to the
  # pi/pi-signed primary so a non-Pi home runs neither step - homes on any
  # other harness stay entirely untouched (captain-decided criterion).
  if [ "$PRIMARY_HARNESS" = pi ] || [ "$PRIMARY_HARNESS" = pi-signed ]; then
    FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-lease.sh" sweep 2>/dev/null || true
    BRANCH_REPLAY_OUT=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
      "$SCRIPT_DIR/fm-branch-outcome.sh" startup-replay 2>&1) || BRANCH_REPLAY_OUT=
    if [ -n "$BRANCH_REPLAY_OUT" ]; then
      printf '%s\n' "$BRANCH_REPLAY_OUT"
    fi
  fi
  DRAIN_OUT=$("$SCRIPT_DIR/fm-wake-drain.sh" 2>&1)
  if [ -n "$DRAIN_OUT" ] || [ -n "${BRANCH_REPLAY_OUT:-}" ]; then
    [ -z "$DRAIN_OUT" ] || printf '%s\n' "$DRAIN_OUT"
    # Name every safety section the drain printed, so none is dropped unseen.
    WAKE_PARTS=$(printf '%s\n%s\n' "${BRANCH_REPLAY_OUT:-}" "$DRAIN_OUT" | awk '
      /^OPEN DECISIONS \(/ { p["OPEN DECISIONS"] = 1 }
      /^UNREAD STATUS \(/ { p["UNREAD STATUS"] = 1 }
      /^RECORD DIVERGENCE \(/ { p["RECORD DIVERGENCE"] = 1 }
      /^BRANCH OUTCOMES/ { p["BRANCH OUTCOMES"] = 1 }
      /^WAKE_ACK_REQUIRED:/ { p["WAKE_ACK_REQUIRED"] = 1 }
      END { n = split("OPEN DECISIONS,UNREAD STATUS,RECORD DIVERGENCE,BRANCH OUTCOMES,WAKE_ACK_REQUIRED", o, ",")
        for (i = 1; i <= n; i++) if (o[i] in p) out = out (out ? ", " : "") o[i]
        print out }')
    summary_line 'wake queue (%s): %s queued record(s)%s\n' \
      "$WAKE_AT" "$QLEN" "${WAKE_PARTS:+; includes $WAKE_PARTS}"
  else
    printf '(no queued wakes)\n'
    summary_line 'wake queue: none queued\n'
  fi
fi

# --- 4. supervision operating instructions ----------------------------------
stage supervision-instructions
SUP_AT=$(digest_line_ref)
AFK_PRESENT=0
[ -e "$STATE/.afk" ] && AFK_PRESENT=1
AFK_MODE=$(fm_afk_mode "$STATE")
X_MODE_PRESENT=0
[ -f "$CONFIG/x-mode.env" ] && X_MODE_PRESENT=1

if [ "$PRIMARY_HARNESS" = pi ] || [ "$PRIMARY_HARNESS" = pi-signed ]; then
  PI_EXT="$FM_ROOT/.pi/extensions/fm-primary-pi-watch.ts"
  PI_TURNEND_EXT="$FM_ROOT/.pi/extensions/fm-primary-turnend-guard.ts"
  PI_WATCH_MARKER="$STATE/.pi-watch-extension-loaded"
  PI_TURNEND_MARKER="$STATE/.pi-turnend-extension-loaded"
  PI_LOCK="$STATE/.lock"
  PI_RESTART_COMMAND=$PRIMARY_HARNESS
  [ "$PRIMARY_HARNESS" != pi ] || PI_RESTART_COMMAND='plain pi'
  PI_WATCH_VERSION=$(fm_pi_extension_version "$PI_EXT" || printf '')
  PI_TURNEND_VERSION=$(fm_pi_extension_version "$PI_TURNEND_EXT" || printf '')
  if ! fm_pi_extension_loaded "$PI_WATCH_MARKER" "$PI_WATCH_VERSION" "$PI_LOCK" active \
    || ! fm_pi_extension_loaded "$PI_TURNEND_MARKER" "$PI_TURNEND_VERSION" "$PI_LOCK"; then
    printf 'PI_WATCH_EXTENSION: not loaded - approve Pi project trust once per clone, then restart %s so %s and %s auto-load for turn-end guard and background wake coverage; use -e %s -e %s only if project hooks are not trusted\n' "$PI_RESTART_COMMAND" "$PI_TURNEND_EXT" "$PI_EXT" "$PI_TURNEND_EXT" "$PI_EXT"
  fi
fi
# omp (Oh My Pi) has no project-trust gate: it auto-discovers <cwd>/.omp/extensions
# with no dialog, so the only ways both tracked primary extensions fail to load
# are a session started outside this home, an extension disabled in the omp
# config, or a build older than the tracked file. The markers carry the loaded
# build plus the loading pid, exactly as the Pi ones do (bin/fm-wake-lib.sh).
if [ "$PRIMARY_HARNESS" = omp ]; then
  OMP_EXT="$FM_ROOT/.omp/extensions/fm-primary-omp-watch.ts"
  OMP_TURNEND_EXT="$FM_ROOT/.omp/extensions/fm-primary-turnend-guard.ts"
  OMP_WATCH_MARKER="$STATE/.omp-watch-extension-loaded"
  OMP_TURNEND_MARKER="$STATE/.omp-turnend-extension-loaded"
  OMP_LOCK="$STATE/.lock"
  OMP_WATCH_VERSION=$(fm_pi_extension_version "$OMP_EXT" || printf '')
  OMP_TURNEND_VERSION=$(fm_pi_extension_version "$OMP_TURNEND_EXT" || printf '')
  if ! fm_pi_extension_loaded "$OMP_WATCH_MARKER" "$OMP_WATCH_VERSION" "$OMP_LOCK" \
    || ! fm_pi_extension_loaded "$OMP_TURNEND_MARKER" "$OMP_TURNEND_VERSION" "$OMP_LOCK"; then
    OMP_HOME_PHYS=$(cd -P "$FM_HOME" 2>/dev/null && pwd -P || printf '%s' "$FM_HOME")
    OMP_ROOT_PHYS=$(cd -P "$FM_ROOT" 2>/dev/null && pwd -P || printf '%s' "$FM_ROOT")
    if [ "$OMP_HOME_PHYS" = "$OMP_ROOT_PHYS" ]; then
      printf 'OMP_WATCH_EXTENSION: not loaded - restart omp with this home as its working directory so %s and %s auto-load from .omp/extensions/ for turn-end guard and background wake coverage; pass -e %s -e %s only when omp must start from another directory, never together with auto-discovery (omp loads a file named both ways twice)\n' "$OMP_TURNEND_EXT" "$OMP_EXT" "$OMP_TURNEND_EXT" "$OMP_EXT"
    else
      # shellcheck disable=SC2016  # backticks are literal text in the diagnostic
      printf 'OMP_WATCH_EXTENSION: not loaded - exit omp and relaunch through `fm <project>` (the launcher sets FM_HOME and --cwd) so %s and %s auto-load for this home; a bare omp or /resume from the firstmate checkout does not register the extensions for this home\n' "$OMP_TURNEND_EXT" "$OMP_EXT"
    fi
    # Warning only: name the cause when existing facts establish it.
    OMP_MARKER_PID=$(sed -n '2p' "$OMP_WATCH_MARKER" 2>/dev/null || true)
    # The marker records the omp process that loaded the extension. A pid that
    # is no longer a live harness cannot be this session.
    if [ -n "$OMP_MARKER_PID" ] && ! fm_harness_pid_alive "$OMP_MARKER_PID"; then
      printf 'OMP_WATCH_CAUSE: the extension marker %s names pid %s, which is not this session (that pid is not a live harness)\n' "$OMP_WATCH_MARKER" "$OMP_MARKER_PID"
    fi
  fi
fi
"$SCRIPT_DIR/fm-supervision-instructions.sh" \
  --harness "$PRIMARY_HARNESS" \
  --read-only "$READ_ONLY" \
  --afk "$AFK_PRESENT" \
  --afk-mode "$AFK_MODE" \
  --x-mode "$X_MODE_PRESENT"
SUP_NOTE=
if [ -n "$DIGEST_FILE" ] && grep -q '^\(PI\|OMP\)_WATCH_EXTENSION:' "$DIGEST_FILE" 2>/dev/null; then
  SUP_NOTE='; a primary extension is NOT loaded - its restart line is there'
fi
summary_line 'supervision (%s): harness %s%s\n' \
  "$SUP_AT" "$PRIMARY_HARNESS" "$SUP_NOTE"

# --- 5. read-once contract -------------------------------------------------
# Ahead of the two digests it governs, not after them: a truncated tail is
# exactly what drops a closing reminder, and this contract is what stops the
# next turn from re-reading everything the digest just printed. Because it now
# arrives BEFORE its subject, it also names the one condition that voids it -
# a stage that never ran, which the truncation banner names by stage.
stage read-once
summary_line 'read-once contract (%s)\n' "$(digest_line_ref)"
section "READ-ONCE CONTRACT"
cat <<EOF
Fleet records are compacted here:
  - each lane has a one-line meta summary (identity, endpoint, location and delivery pointers);
    read $STATE/<id>.meta for its full metadata, or bin/fm-crew-state.sh <id> for current state;
  - declared paused/held lanes show only their latest status event, with a full log path;
    active lanes and orphan logs keep bounded recent status tails;
  - tasks-axi backlog hold reasons are omitted and overlapping in-flight/held rows appear once;
    use bin/fm-tasks-axi.sh show <id> --full for a full task record;
  - data/secondmates.md is listed as its path and entry count rather than full text;
    read $DATA/secondmates.md directly when routing or inspecting secondmate routes.
Wake queue, open decisions, unread status, supervision instructions, data/projects.md,
data/captain.md, data/captain-shared.md, and data/learnings.md are printed here in full,
so a section read here replaces reading its source.

Go to a source directly only when:
  - this digest flagged it ABSENT (then rebuild or create it per AGENTS.md),
  - its contents looked unparseable or corrupt,
  - an individual full status log is needed for older wake-event history, or a
    status line was capped and its tail matters (each task's full log path is
    printed with its tail),
  - a lane's omitted metadata is needed ($STATE/<id>.meta),
  - a full task body or hold reason is needed (bin/fm-tasks-axi.sh show <id> --full, or data/backlog.md),
  - the backlog listing disclosed omitted held or queued items and this turn needs them,
  - secondmate routing or inspection needs the route table ($DATA/secondmates.md),
  - the NETWORK CHECKS section reported its checks still IN PROGRESS and this
    turn needs their verdict (bin/fm-startup-network.sh report),
  - a targeted workflow must inspect a source before writing,
  - or a STARTUP TRUNCATED banner named the stage that would have printed it: the
    interrupted stage may be incomplete and later stages were not emitted, so
    follow the banner's recovery instructions and reconcile those stages.
EOF

# --- 6. fleet-state digest ---------------------------------------------
# Before CONTEXT: see this file's ORDERING note. Live fleet identity is what a
# truncated tail must never take.
stage fleet-state
FLEET_AT=$(digest_line_ref)
section "FLEET STATE"
print_backlog_compact "$DATA/backlog.md" "data/backlog.md"
summary_line 'backlog (%s): %s\n' "$FLEET_AT" "$BACKLOG_SUMMARY"

LANES_AT=$(digest_line_ref)
subsection "Work under way (state/*.meta)"
META_FOUND=0
NOTION_LANES=0
LANES=
for meta in "$STATE"/*.meta; do
  [ -f "$meta" ] || continue
  META_FOUND=1
  id=$(basename "$meta" .meta)
  if fm_notion_held_match "$id"; then NOTION_LANES=$((NOTION_LANES + 1)); continue; fi
  printf '\n--- %s ---\n' "$id"
  print_meta_summary "$meta"

  window=$(fm_meta_get "$meta" window)
  target=$(fm_backend_target_of_meta "$meta")
  if [ -n "$window" ]; then
    backend=$(fm_backend_of_meta "$meta")
    remote_host=$(fm_meta_get "$meta" remote_host)
    where="backend=$backend window=$window${remote_host:+ remote_host=$remote_host}"
    endpoint_rc=0
    fm_session_start_endpoint_read "$backend" "${target:-$window}" "fm-$id" "${remote_host:+$id}" || endpoint_rc=$?
    # Only the timeout owner's own statuses mean the read itself failed: 124 is
    # the bound firing and >=128 is a signal death. Every other nonzero status
    # is the probe's own verdict that the endpoint is gone, except a remote
    # read's 2, which means its host gave no verdict and is never proof of death.
    if [ "$endpoint_rc" -eq 0 ]; then
      printf 'endpoint: alive (%s)\n' "$where"
      LANES="$LANES $id=alive"
    elif [ "$endpoint_rc" -eq 124 ] || [ "$endpoint_rc" -ge 128 ]; then
      printf 'endpoint: error (%s - the endpoint read died or hit its %ss bound; the digest continued past it)\n' \
        "$where" "$ENDPOINT_TIMEOUT"
      LANES="$LANES $id=ERROR"
    elif [ -n "$remote_host" ] && [ "$endpoint_rc" -eq 2 ]; then
      printf 'endpoint: error (%s - the remote host was unreachable or its endpoint unreadable; not proof of death)\n' "$where"
      LANES="$LANES $id=ERROR"
    else
      printf 'endpoint: dead (%s)\n' "$where"
      LANES="$LANES $id=DEAD"
    fi
  else
    printf 'endpoint: unknown (no window recorded)\n'
    LANES="$LANES $id=NO-WINDOW"
  fi

  status="$STATE/$id.status"
  if [ -f "$status" ]; then
    print_status_tail "$status"
  else
    printf 'status tail: (no status file yet: %s)\n' "$status"
  fi
done
[ "$META_FOUND" -eq 1 ] || printf '(none)\n'
fm_notion_held_count "$NOTION_LANES"
summary_line 'lanes (%s): %s\n' "$LANES_AT" "$(printf '%s' "${LANES:-none}" | cap_words 25)"

ORPHANS_AT=$(digest_line_ref)
subsection "Orphan status logs (state/*.status without matching .meta)"
ORPHAN_STATUS_FOUND=0
NOTION_ORPHANS=0
ORPHANS=
for status in "$STATE"/*.status; do
  [ -f "$status" ] || continue
  id=$(basename "$status" .status)
  [ -f "$STATE/$id.meta" ] && continue
  ORPHAN_STATUS_FOUND=1
  if fm_notion_held_match "$id"; then NOTION_ORPHANS=$((NOTION_ORPHANS + 1)); continue; fi
  ORPHANS="$ORPHANS $id"
  printf '\n--- %s ---\n' "$id"
  print_status_tail "$status" 0
done
[ "$ORPHAN_STATUS_FOUND" -eq 1 ] || printf '(none)\n'
fm_notion_held_count "$NOTION_ORPHANS"
[ -z "$ORPHANS" ] || summary_line 'orphan status logs (%s): %s\n' "$ORPHANS_AT" "$(printf '%s' "$ORPHANS" | cap_words 10)"

AFK_AT=$(digest_line_ref)
subsection "AFK"
# The away posture is the record (bin/fm-afk-contract.sh); the legacy flag
# still marks a running daemon on the harnesses that launch one.
# A quiet record (bin/fm-afk-contract.sh mode) is a present captain: it holds
# nothing for a return.
if [ -f "$STATE/.afk-contract" ]; then
  if [ "$("$SCRIPT_DIR/fm-afk-contract.sh" mode 2>/dev/null)" = quiet ]; then
    printf 'present - quiet mode recorded at %s (the captain is present and nothing is held for a return: requested actions proceed under ordinary attended authority; only an explicit /quiet off exits it)' \
      "$("$SCRIPT_DIR/fm-afk-contract.sh" field entered 2>/dev/null || printf unknown)"
  else
    printf 'present - away posture recorded at %s (hold-for-return only; bin/fm-afk-contract.sh readback for the mandate)' \
      "$("$SCRIPT_DIR/fm-afk-contract.sh" field entered 2>/dev/null || printf unknown)"
  fi
  if [ -e "$STATE/.afk" ]; then
    if [ "$AFK_MODE" = quiet ]; then
      printf '; the quiet daemon owns the watcher.\n'
    else
      printf '; the away daemon owns the watcher.\n'
    fi
  else
    printf '; no daemon runs, the ordinary supervision session continues.\n'
  fi
elif [ -e "$STATE/.afk" ]; then
  if [ "$AFK_MODE" = quiet ]; then
    printf 'present - quiet-mode supervision is active; the daemon owns the watcher, only an explicit /quiet off exits it (legacy flag with no posture record).\n'
  else
    printf 'present - away-mode supervision is active; the daemon owns the watcher (legacy flag with no posture record).\n'
  fi
else
  printf 'absent\n'
fi
if [ -n "$DIGEST_FILE" ] && [ "$(tail -n 1 "$DIGEST_FILE")" != absent ]; then
  summary_line 'afk (%s): %s\n' "$AFK_AT" "$(tail -n 1 "$DIGEST_FILE" | cut -c1-160)"
fi

# Public commitments made through the myfirstmate relay. A promise to reply in a
# public thread must survive compaction and restart, so it is surfaced from disk
# here rather than from conversation memory. fm-public-followup-lib.sh owns both
# gates: a home that never opted into the relay runs one [ -f ] test, prints no
# subsection, and never reaches fm-public-followup.sh.
if fm_pf_relay_active "$FM_HOME" \
  && { fm_pf_has_registrations "$STATE" || fm_pf_has_events "$STATE"; }; then
  PUBLIC_FOLLOWUP=$("$SCRIPT_DIR/fm-public-followup.sh" pending 2>/dev/null) || PUBLIC_FOLLOWUP=
  if [ -n "$PUBLIC_FOLLOWUP" ]; then
    summary_line 'public commitments (%s): %s loop(s) still held\n' "$(digest_line_ref)" "$(printf '%s\n' "$PUBLIC_FOLLOWUP" | grep -c .)"
    subsection "Public commitments"
    printf '%s\n' "$PUBLIC_FOLLOWUP"
    printf '\nEach line is a public loop this home still holds: a reply still owed, or an open loop with nothing owed.\n'
    printf 'Reconcile terminal results with %s/bin/fm-public-followup.sh consume, then deliver a ready one with\n' "$FM_ROOT"
    printf '%s/bin/fm-public-followup.sh deliver <id>. Hand a delivered loop on with rechain, or close it with\n' "$FM_ROOT"
    printf '%s/bin/fm-public-followup.sh retire <id> --reason "...". Load fmx-respond for the procedure.\n' "$FM_ROOT"
  fi
fi

# --- 7. network checks ------------------------------------------------------
# Deliberately here and not later: these lines are actionable (a stuck clone, a
# secondmate that could not be relaunched, broken GitHub auth), and the section
# after this one is the curated memory a truncated tail is meant to take first.
# Deliberately here and not earlier: this is the last point in the digest, so the
# worker started at step 1 has had the whole composition above to finish in. It
# is a NON-BLOCKING read either way - whatever the worker has published by now is
# printed, and whatever it has not is named as not yet confirmed.
stage network-checks
NET_AT=$(digest_line_ref)
section "NETWORK CHECKS"
if [ "$READ_ONLY" -eq 1 ]; then
  summary_line 'network checks: skipped (read-only session)\n'

  printf 'skipped (read-only session) - GitHub authentication, project clone refresh,\n'
  printf 'secondmate liveness and convergence, and pending handoff delivery were not run.\n'
  printf 'They need the fleet lock, and this session must not spawn, steer, or merge, so it\n'
  printf 'has no action they would gate. The session holding the lock runs them.\n'
else
  NET_OUT=$("$SCRIPT_DIR/fm-startup-network.sh" harvest --pid $$ 2>&1) || true
  printf '%s\n' "$NET_OUT"
  NET_ACTION=$(printf '%s\n' "$NET_OUT" | grep -c '^NETWORK_CHECKS:')
  summary_line 'network checks (%s): %s%s\n' "$NET_AT" "$(printf '%s\n' "$NET_OUT" | head -n 1 | cut -c1-120)" \
    "$([ "$NET_ACTION" -eq 0 ] || printf '; %s actionable NETWORK_CHECKS line(s)' "$NET_ACTION")"
fi

# --- 8. context digest -----------------------------------------------------
# Last of the bulk sections deliberately: curated memory is stable session to
# session, already governed by config/startup-memory-budget, and recoverable
# with one targeted read, so it is the cheapest thing for a truncated tail to
# take (see this file's ORDERING note).
stage context
CONTEXT_AT=$(digest_line_ref)
section "CONTEXT"
print_file_or_absent "$DATA/projects.md" "data/projects.md"
print_secondmates_summary "$DATA/secondmates.md" "data/secondmates.md"
print_file_or_absent "$DATA/captain.md" "data/captain.md"
print_file_or_absent "$DATA/captain-shared.md" "data/captain-shared.md (shared, main-authoritative, read-only in secondmate homes)"
print_file_or_absent "$DATA/learnings.md" "data/learnings.md"
CONTEXT_LIST=
for f in projects secondmates captain captain-shared learnings; do
  if [ ! -f "$DATA/$f.md" ]; then
    CONTEXT_LIST="$CONTEXT_LIST $f.md=ABSENT"
  elif [ ! -s "$DATA/$f.md" ]; then
    CONTEXT_LIST="$CONTEXT_LIST $f.md=empty"
  else
    CONTEXT_LIST="$CONTEXT_LIST $f.md"
  fi
done
summary_line 'context (%s): data/{%s}\n' "$CONTEXT_AT" "$(printf '%s' "${CONTEXT_LIST# }" | tr ' ' ',')"

# --- 9. closing reminder -----------------------------------------------
stage next-step
summary_line 'next step (%s)\n' "$(digest_line_ref)"
section "NEXT STEP"
if [ "$READ_ONLY" -eq 1 ]; then
  cat <<'EOF'
This session did not acquire the fleet lock. Stay read-only: do not arm,
drain, spawn, steer, merge, or repair fleet state from here. Only a session
with verified fleet-lock ownership may perform mutable follow-up.

EOF
elif [ "$AFK_PRESENT" -eq 1 ] && [ "$AFK_MODE" = quiet ]; then
  cat <<'EOF'
Quiet mode is active. Follow the supervision operating instructions block
above: load /quiet and ensure the daemon is running, because the daemon owns
watcher supervision. Ordinary captain chat does not exit it; only an
explicit /quiet off does.

EOF
elif [ "$AFK_PRESENT" -eq 1 ]; then
  cat <<'EOF'
Away mode is active. Follow the supervision operating instructions block above:
load /afk and ensure the daemon is running, because the daemon owns watcher
supervision.

EOF
elif [ -f "$CONFIG/x-mode.env" ]; then
  cat <<EOF
Follow the supervision operating instructions block above for harness '$PRIMARY_HARNESS'.
X mode is active, so the emitted block's cadence instruction applies.
This script never starts supervision itself.

EOF
else
cat <<EOF
Follow the supervision operating instructions block above for harness '$PRIMARY_HARNESS'.
This script never starts supervision itself.

EOF
fi
cat <<'EOF'
The digest above is complete for this session start. The READ-ONCE CONTRACT
section near the top of it governs what may still be read from disk.
EOF

if [ "$READ_ONLY" -eq 0 ] && [ "$REEMIT" -eq 0 ]; then
  COMPLETION_RECORDED=0
  COMPLETION_PID=$(cat "$STATE/.lock" 2>/dev/null || true)
  fm_session_lock_identity_valid "$COMPLETION_PID" || COMPLETION_PID=
  COMPLETION_TMP=$(mktemp "$STATE/.session-start-complete.XXXXXX" 2>/dev/null || true)
  if [ -n "$COMPLETION_PID" ] && [ -n "$COMPLETION_TMP" ] \
    && printf '%s\n' "$COMPLETION_PID" > "$COMPLETION_TMP" 2>/dev/null \
    && mv -f "$COMPLETION_TMP" "$COMPLETION_FILE" 2>/dev/null; then
    COMPLETION_RECORDED=1
  else
    [ -z "$COMPLETION_TMP" ] || rm -f "$COMPLETION_TMP" 2>/dev/null || true
    printf '\nSESSION_START_COMPLETION: not recorded - the next clear or compact will run a full startup.\n'
  fi
  if [ "$SESSION_SOURCE" = startup ] && [ "$COMPLETION_RECORDED" -eq 1 ] && [ -n "$AGENTS_START_HASH" ]; then
    if ! write_agents_baseline "$COMPLETION_PID" "$AGENTS_START_HASH"; then
      printf '\nSESSION_START_AGENTS_BASELINE: not recorded - a later supported rebuild will re-emit AGENTS.md.\n'
    fi
  fi
fi

exit 0
