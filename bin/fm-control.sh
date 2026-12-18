#!/usr/bin/env bash
# fm-control.sh - the CONTROL PLANE for a firstmate-owned agent: allowlisted
# lifecycle verbs addressed to an exact task id.
#
# Usage: fm-control.sh <task-id> interrupt
#        fm-control.sh <task-id> exit
#        fm-control.sh <task-id> relaunch [--harness <name>] [--model <name>]
#                                         [--effort <level>]
#                                         (--note <text> | --note-file <path>)
#        fm-control.sh <task-id> resume [--note <text> | --note-file <path>]
#                                       [--backend <name>]
#        fm-control.sh <task-id> account <cswap-number>
#
# account resumes the identical Claude conversation on the chosen subscription,
# using the verified clean exit and relaunch transaction. The native session
# record and authenticated email/org must match before success. Its exact draft
# is saved privately through Claude's external editor and restored without Enter.
# The saved file is retained and named even on failure. New Claude launches and
# resumes install the transparent editor bridge; legacy sessions can move only
# with an empty composer. No rendered text is scraped. account_override in the
# task record makes later launches retain this explicit choice over rules.
#
# Why this exists, and how it differs from fm-send.sh. bin/fm-send.sh is the
# DATA plane: conversational text for the agent to read, always routing-marked
# for a kind=secondmate target so the reply returns through the status path.
# That marking is right for a message and wrong for a lifecycle command - a
# marked "/quit" arrives as ordinary chat the agent reasons ABOUT instead of
# executing. This script is the control plane: semantic process control with a
# closed verb list, per-harness mechanics owned by an executable adapter
# (bin/fm-control-lib.sh) rather than improvised in agent prose, and a verified
# postcondition for every action. There is deliberately NO arbitrary-text and
# NO generic raw-key entry point here; fm-send remains the only way to send an
# agent something to read.
#
#   interrupt  Deliver the harness's verified interrupt sequence. The agent
#              keeps running. Postcondition: delivery succeeded, the endpoint
#              still exists, and the agent is still alive where the backend can
#              classify that. Cancellation is confirmed only from an adapter-
#              owned acknowledgement and otherwise reported unconfirmed. Busy
#              state is never rewritten as proof of the action. Devin
#              cancellation invalidates it to unknown because its native hooks
#              emit no cancellation close; this is not a success claim.
#              An adapter whose repeated interrupt key does something else on
#              an idle agent (Devin's revert picker) sends its later presses
#              only after the first press rendered a running turn, and
#              otherwise reports `cancel=not-running` having sent one press.
#   exit       Stop the agent, preserving its terminal endpoint, worktree, and
#              every uncommitted change. Interrupts first when the task reads
#              busy, then submits the harness's exit command. Postcondition:
#              the backend's recovery-grade classifier reports the agent gone.
#              Already-stopped is success (idempotent). An endpoint that reads
#              `missing` (or, on Rex, `unreadable`, which is how a stopped Rex
#              server reads without starting it) is put through the control
#              plane's per-backend absence
#              proof (fm_control_endpoint_absence_verdict) before anything is
#              claimed about it, because `missing` also covers an endpoint that
#              is merely unreachable from this seat. Herdr proves absence by
#              reading the session the record names; REX proves it because its
#              never-reused ids answer a structured not-found from the server
#              the record names.
#              Proven gone reports `endpoint-gone` rather than
#              `already-stopped`, because the endpoint this verb normally
#              preserves did not survive; a pane that turns out to be there and
#              idle is the ordinary `already-stopped`; one whose agent is back
#              takes the ordinary interrupt-then-exit path. Tmux absence uses
#              the recorded socket/stable window id or reboot proof owned by
#              fm_control_endpoint_absence_verdict; an unproven read refuses.
#              On Orca the agent ends its own terminal, so the stop is Orca
#              reporting the terminal exited (`orca terminal wait --for exit`);
#              a terminal still running once Orca lists no agent on it holds
#              only the agent's leftover shell and is closed as a last resort.
#              Orca's absence proof is in fm_control_endpoint_absence_verdict.
#              Refused on t3code before anything is sent: T3's `/mcp` tools
#              have no session stop (bin/fm-control-lib.sh
#              fm_control_backend_exit_supported); interrupt ends its turn.
#              Claude's background-task exit picker is confirmed (Enter on
#              Exit and stop tasks); listed leftovers are recorded; any other
#              recognised dialog still refuses as blocked on a prompt.
#   relaunch   Transactionally replace the running agent with a new one, in the
#              SAME worktree - and the same endpoint whenever that endpoint
#              still exists - on the same or a newly chosen
#              harness/model/effort - so switching harness is one ordinary use
#              of this verb. When the recorded endpoint is instead proven gone -
#              a Herdr pane or workspace destroyed in churn, a Rex block or
#              session gone with its server, or an Orca terminal that ended
#              with its agent or in an Orca restart - the launch owner re-creates one in
#              that worktree, in the herdr session the record names (Rex: the
#              recorded session while it survives, otherwise the ordinary Rex
#              placement), and the task's record rebinds to it; that is how a task
#              whose terminal was destroyed is reclaimed by the home that owns
#              it, rather than being stranded with a parked approval nobody can
#              answer. Tmux uses the same absence proof as `exit` above.
#              An explicit `default` model or effort clears that
#              axis for the replacement. With no explicit axis, a secondmate
#              re-resolves its durable config/secondmate-harness pin (harness
#              plus its optional model and effort tokens) exactly as any other
#              respawn does, while a ship or scout keeps the exact adapter
#              already recorded for it.
#              A prefixed raw-command basename cannot reconstruct its launch
#              command, so relaunch requires an explicit --harness for it.
#              A replacement Claude or Pi profile must also pass this home's
#              worker account pin (bin/fm-worker-account-lib.sh) here, so a pin
#              that no longer resolves or is signed out refuses before the old
#              agent stops.
#              A replacement omp agent likewise passes its omp profile choice
#              (bin/fm-omp-profile-lib.sh) before the old agent stops, and a
#              replacement secondmate the launch owner's model/catalog and
#              seeded-home checks via fm-spawn --relaunch
#              --preflight-secondmate. A proven-gone secondmate endpoint is
#              recreated through the ordinary secondmate spawn layout.
#              The same pre-stop refusal applies to this home's worker tool
#              exclusions (bin/fm-exclude-tools-lib.sh): a malformed list, or a
#              replacement runtime that cannot hide the listed tools.
#              Refused on t3code before anything is stopped: a T3 thread
#              keeps its conversation, so a new turn or a provider change on
#              it continues the same agent rather than a fresh one
#              (fm_control_backend_relaunch_supported).
#              --note is required for a ship or scout, whose replacement
#              inherits the local copy but none of the conversation; a
#              secondmate reconciles its own home's records at startup, so its
#              standing charter is never rewritten.
#              Records a durable checkpoint and that note, exits the old agent,
#              then delegates the launch to its single owner,
#              bin/fm-spawn.sh --relaunch. On a live local Orca secondmate
#              fresh relaunch, the order reverses: launch and confirm the
#              replacement in the same Orca workspace first (rolling back on
#              unconfirmed replacement), then exit and close only the
#              superseded terminal (docs/orca-backend.md#exit-and-relaunch).
#              A failure before publication keeps the prior durable record in
#              place and reports the concrete state; it never leaves a
#              half-transitioned task claiming to be running.
#
#   resume     On local Orca Claude seats, first reconcile the unique
#              connected restored pane in the recorded workspace. A kernel
#              process on that exact handle/session is already resumed: rebind
#              the record without starting another copy. A remaining shell
#              without positive primary-input proof refuses replacement and
#              stays intact; the backend owns that admission limit. Ambiguous
#              placement also refuses without typing or a terminal probe.
#              Codex has no verified exact-session resume; use `relaunch`.
#              Relaunch onto the task's RECORDED agent session instead of a
#              fresh one, so the agent comes back with its whole conversation.
#              Fresh Claude Code, Pi, and pi-signed spawns mint and record
#              agent_session_id=, and an omp agent records its live session
#              file in state/<id>.omp-session (fm_control_agent_session_flag
#              owns the flags). Claude's native SessionStart refreshes it after
#              /clear through bin/fm-claude-session-sync.sh. It is the same
#              transaction as relaunch, in
#              the same endpoint and worktree, with three differences: the
#              harness, model, and effort stay as recorded (no axis flags);
#              --note is optional and, with the inbox check, becomes the
#              resumed session's first prompt in state/<id>.resume-prompt.md
#              rather than being appended to instructions the session already
#              holds; and it refuses before anything stops when the adapter has
#              no exact-session resume form, the task was launched from a raw
#              command, the record carries no session id, or a Claude
#              transcript is missing or present in more than one config dir
#              (recorded account_root versus ordinary ~/.claude;
#              bin/fm-claude-session.py transcript-root names both paths, and
#              the two-dir refusal also names the record's account and
#              account_root rows and the account_root that would match the
#              other copy, without rewriting the record).
#              A unique transcript launches under that store even when the
#              recorded account pin names another. A failed resume on Orca
#              rebinds terminal= to the unique live pane Orca still lists.
#              An agent already stopped with `exit` is simply relaunched
#              on its session.
#              relaunch stays the default restart from the brief.
#              resume --backend <name> MOVES a secondmate seat to another
#              runtime backend on that same session: the seat's agent is
#              stopped, then a fresh endpoint opened on <name> (its own Orca
#              terminal in the home's entry, or its own tmux window) resumes
#              the recorded session, and the record follows once the
#              launch owner publishes it. Nothing is closed: the old endpoint
#              stays as the fallback, and no other terminal on the
#              destination is touched. Before the stop it refuses unless at
#              most one live process runs the session on this host, and before
#              the launch unless none does (fm-orca-agent-check.py
#              session-census; a harness it cannot attribute refuses). A destination
#              without replacement support refuses. On Orca the old terminal
#              ends with its agent, so only a move off tmux keeps a fallback
#              window. The journal records it as move_from=.
#
# Teardown and discard are NOT verbs here and never will be. `exit` stops an
# agent and preserves everything else; removing a worktree, killing an
# endpoint, or discarding work stays with bin/fm-teardown.sh, which owns the
# landed-work test.
#
# `resume` acts only where the launch recorded an exact session (a fixed id,
# or omp's recorded session file; bin/fm-control-lib.sh's header owns that
# reasoning); on every other adapter
# `relaunch` covers the same need, because the brief on disk, not a
# harness-private session, is the durable instruction.
#
# Targeting is EXACT: only a bare task id with a state/<id>.meta record in
# THIS home is accepted, and the record must pass the shared endpoint-identity
# validation (bin/fm-backend.sh's fm_backend_validate_task_endpoint). A legacy
# fm-<id> label, an explicit session:window endpoint, and a bare window name
# are all refused - a lifecycle command delivered to the wrong endpoint is far
# worse than a loud refusal.
#
# A remotely placed secondmate is refused by name: its agent runs on another
# host, so no postcondition this plane verifies could be read for it here.
#
# Fail-closed boundaries:
#   - An unverified harness, or a harness whose control mechanics are unknown,
#     is refused rather than guessed at.
#   - A backend that cannot deliver the harness's interrupt key is refused.
#   - `exit` and `relaunch` require a backend with a recovery-grade agent-state
#     classifier (tmux, herdr, rex, t3code, or orca), because without one the
#     "the agent stopped" postcondition cannot be proven. Relaunch also requires
#     replacement support, which t3code lacks. zellij, cmux, paseo, and tern are
#     refused rather than reported as successful blind.
#   - An ambiguous or unreadable endpoint state refuses; only a positively
#     classified state acts (a Rex `unreadable` first goes through the absence
#     proof `exit` describes, and refuses unless that proof settles it).
#   - A composer that visibly holds pending text refuses before an exit command
#     is typed, so existing text is preserved instead of being concatenated;
#     only firstmate's own doorbell lines are cleared first (docs/agent-control.md).
#
# Environment knobs (all bounded waits, seconds):
#   FM_CONTROL_POLL              poll interval for postcondition waits (0.5)
#   FM_CONTROL_SETTLE_WAIT       adapter acknowledgement wait after interrupt (5)
#   FM_CONTROL_COMPOSER_SETTLE   how long the composer must read unchanged after
#                                an interrupt before exit reads it (1)
#   FM_CONTROL_ARM_WAIT          wait for an armed interrupt's rendered proof
#                                after the press gap (1.5)
#   FM_CONTROL_EXIT_WAIT         alive->dead wait after the exit command
#                                (per-harness default from fm_control_exit_wait:
#                                60s for Claude, 30s otherwise)
#   FM_CONTROL_LAUNCH_WAIT       dead->alive wait after a relaunch (90)
#   FM_CONTROL_EXIT_RETRIES      Enter retries for the exit command (3)
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"

usage() {
  # The whole leading comment block, ending at the first non-comment line.
  sed -n '2,${/^#/!q;p;}' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
esac

# shellcheck source=bin/fm-gate-refuse-lib.sh
. "$SCRIPT_DIR/fm-gate-refuse-lib.sh"
# Fail closed before any fleet mutation: a no-mistakes gate agent must never
# drive a crewmate's lifecycle (see bin/fm-gate-refuse-lib.sh).
fm_refuse_if_gate_agent

if [ -z "${FM_HOME+x}" ] || [ -z "${FM_HOME:-}" ]; then
  echo "error: FM_HOME is not set; fm-control refuses to resolve a task without an explicit firstmate home" >&2
  exit 1
fi
[ -d "$FM_HOME" ] || {
  echo "error: FM_HOME '$FM_HOME' is not a directory" >&2
  exit 1
}
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
[ -d "$STATE" ] || {
  echo "error: state dir '$STATE' is missing; fm-control cannot resolve tasks for FM_HOME '$FM_HOME'" >&2
  exit 1
}

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$SCRIPT_DIR/fm-busy-lib.sh"
# shellcheck source=bin/fm-control-lib.sh
. "$SCRIPT_DIR/fm-control-lib.sh"
# shellcheck source=bin/fm-polytoken-lib.sh
. "$SCRIPT_DIR/fm-polytoken-lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-worker-account-lib.sh
. "$SCRIPT_DIR/fm-worker-account-lib.sh"
# shellcheck source=bin/fm-omp-profile-lib.sh
. "$SCRIPT_DIR/fm-omp-profile-lib.sh"
# shellcheck source=bin/fm-exclude-tools-lib.sh
. "$SCRIPT_DIR/fm-exclude-tools-lib.sh"
# shellcheck source=bin/fm-skill-opener.sh
. "$SCRIPT_DIR/fm-skill-opener.sh"
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$SCRIPT_DIR/fm-task-inbox-lib.sh"
# do_exit runs in a command substitution and inherits this; nested pane
# captures source composer-lib only in those inner shells.
# shellcheck source=bin/fm-composer-lib.sh
. "$SCRIPT_DIR/fm-composer-lib.sh"

POLL=${FM_CONTROL_POLL:-0.5}
SETTLE_WAIT=${FM_CONTROL_SETTLE_WAIT:-5}
COMPOSER_SETTLE=${FM_CONTROL_COMPOSER_SETTLE:-1}
ARM_WAIT=${FM_CONTROL_ARM_WAIT:-1.5}
EXIT_WAIT=${FM_CONTROL_EXIT_WAIT:-}
LAUNCH_WAIT=${FM_CONTROL_LAUNCH_WAIT:-90}
EXIT_RETRIES=${FM_CONTROL_EXIT_RETRIES:-3}

die() {  # <message>
  echo "error: $1" >&2
  exit 1
}

CONTROL_LOCK=
CONTROL_LOCK_HELD=0
CONTROL_LOCK_DELEGATED=
RELAUNCH_ACTIVE=0
RELAUNCH_PHASE=start

control_cleanup() {
  local status=$?
  if [ -n "${FM_ORCA_PIN_WORKTREE:-}" ]; then
    fm_backend_orca_pin_end || true
  fi
  if [ -n "${ACCOUNT_BACKUP:-}" ] && [ -f "$ACCOUNT_BACKUP" ]; then
    echo "composer backup retained: $ACCOUNT_BACKUP" >&2
  fi
  if [ "$RELAUNCH_ACTIVE" = 1 ] \
     && declare -F relaunch_rollback >/dev/null 2>&1; then
    relaunch_rollback || true
  fi
  # Remove the dialog file while the lock is still held: once it is released,
  # the next lifecycle command for this task writes the same path.
  if [ -n "${FM_COMPOSER_DIALOG_SINK:-}" ]; then
    rm -f "$FM_COMPOSER_DIALOG_SINK"
  fi
  if [ -n "${BACKGROUND_WORK_FILE:-}" ]; then
    rm -f "$BACKGROUND_WORK_FILE"
  fi
  if [ "$CONTROL_LOCK_HELD" = 1 ]; then
    CONTROL_LOCK_HELD=0
    fm_lock_release "$CONTROL_LOCK" || true
  fi
  if declare -F fm_lease_guard_release >/dev/null 2>&1; then
    fm_lease_guard_release || true
  fi
  return "$status"
}

# --- argument parsing -------------------------------------------------------

RAW_ID=${1:-}
VERB=${2:-}
[ -n "$RAW_ID" ] && [ -n "$VERB" ] || { usage >&2; exit 2; }
shift 2

if ! fm_control_verb_allowed "$VERB"; then
  {
    echo "error: '$VERB' is not a control verb"
    echo "allowed verbs:"
    fm_control_verbs | sed 's/^/  /'
  } >&2
  exit 2
fi

NEW_HARNESS=
NEW_MODEL=
NEW_EFFORT=
HARNESS_SET=0
MODEL_SET=0
EFFORT_SET=0
NOTE=
NOTE_SET=0
MOVE_BACKEND=
MOVE_SET=0
MOVE_FROM=
ACCOUNT_NUMBER=
ACCOUNT_BACKUP=
TARGET_ACCOUNT_ROOT=
ACCOUNT_PRIOR_GEN=
ACCOUNT_RECOVERED=0
if [ "$VERB" = account ]; then
  ACCOUNT_NUMBER=${1:-}
  case "$ACCOUNT_NUMBER" in ''|0*|*[!0-9]*) die "account requires a positive cswap account number" ;; esac
  shift
  [ "$#" -eq 0 ] || die "account accepts only a cswap account number"
fi
control_want_value=
for control_arg in "$@"; do
  if [ -n "$control_want_value" ]; then
    case "$control_arg" in
      --*) die "--$control_want_value requires a value" ;;
    esac
    case "$control_want_value" in
      harness) NEW_HARNESS=$control_arg; HARNESS_SET=1 ;;
      model) NEW_MODEL=$control_arg; MODEL_SET=1 ;;
      effort) NEW_EFFORT=$control_arg; EFFORT_SET=1 ;;
      note) NOTE=$control_arg; NOTE_SET=1 ;;
      backend) MOVE_BACKEND=$control_arg; MOVE_SET=1 ;;
      note_file)
        [ -f "$control_arg" ] || die "--note-file '$control_arg' is not a readable file"
        NOTE=$(cat "$control_arg")
        NOTE_SET=1
        ;;
    esac
    control_want_value=
    continue
  fi
  case "$control_arg" in
    --harness) control_want_value=harness ;;
    --harness=*) NEW_HARNESS=${control_arg#--harness=}; HARNESS_SET=1 ;;
    --model) control_want_value=model ;;
    --model=*) NEW_MODEL=${control_arg#--model=}; MODEL_SET=1 ;;
    --effort) control_want_value=effort ;;
    --effort=*) NEW_EFFORT=${control_arg#--effort=}; EFFORT_SET=1 ;;
    --note) control_want_value=note ;;
    --backend) control_want_value=backend ;;
    --backend=*) MOVE_BACKEND=${control_arg#--backend=}; MOVE_SET=1 ;;
    --note=*) NOTE=${control_arg#--note=}; NOTE_SET=1 ;;
    --note-file) control_want_value=note_file ;;
    --note-file=*)
      [ -f "${control_arg#--note-file=}" ] || die "--note-file '${control_arg#--note-file=}' is not a readable file"
      NOTE=$(cat "${control_arg#--note-file=}")
      NOTE_SET=1
      ;;
    *) die "unexpected argument '$control_arg'" ;;
  esac
done
if [ -n "$control_want_value" ]; then
  [ "$control_want_value" = note_file ] && die "--note-file requires a value"
  die "--$control_want_value requires a value"
fi

case "$VERB" in
  relaunch) ;;
  resume|account)
    [ "$HARNESS_SET" = 0 ] && [ "$MODEL_SET" = 0 ] && [ "$EFFORT_SET" = 0 ] \
      || die "--harness, --model, and --effort apply to 'relaunch' only; 'resume' keeps the recorded session's profile"
    ;;
  *)
    [ "$HARNESS_SET" = 0 ] && [ "$MODEL_SET" = 0 ] && [ "$EFFORT_SET" = 0 ] && [ "$NOTE_SET" = 0 ] \
      || die "--harness, --model, --effort, and --note apply to 'relaunch' only"
    ;;
esac
[ "$MOVE_SET" = 0 ] || [ "$VERB" = resume ] \
  || die "--backend applies to 'resume' only: a backend move carries the recorded session"
[ "$MOVE_SET" = 0 ] || [ -n "$MOVE_BACKEND" ] || die "--backend requires a non-empty value"
[ "$HARNESS_SET" = 0 ] || [ -n "$NEW_HARNESS" ] || die "--harness requires a non-empty value"
[ "$MODEL_SET" = 0 ] || [ -n "$NEW_MODEL" ] || die "--model requires a non-empty value"
[ "$EFFORT_SET" = 0 ] || [ -n "$NEW_EFFORT" ] || die "--effort requires a non-empty value"
case "$NEW_EFFORT" in
  ''|default|low|medium|high|xhigh|max|ultra) ;;
  *) die "--effort must be one of default, low, medium, high, xhigh, max, ultra" ;;
esac

# --- exact task-id resolution ----------------------------------------------

case "$RAW_ID" in
  *:*) die "'$RAW_ID' is an explicit backend endpoint; fm-control accepts an exact task id only, so a lifecycle command can never land on an endpoint this home does not own" ;;
esac
if ! fm_task_id_creation_valid "$RAW_ID"; then
  die "'$RAW_ID' is not a valid task id"
fi
ID=$RAW_ID
# Supervision lease guard: lifecycle control is overlap territory between the
# two Pi supervision actors; refuse while the OTHER actor holds this task's
# live lease (contract: bin/fm-lease-lib.sh; no-op in homes without leases).
# shellcheck source=bin/fm-lease-lib.sh
. "$SCRIPT_DIR/fm-lease-lib.sh"
fm_lease_guard "$ID" "lifecycle control (fm-control)"
CONTROL_LOCK="$STATE/.control-$ID.lock"
trap control_cleanup EXIT
# A holder that delegated this action names itself in FM_CONTROL_LOCK_OWNER (a
# liveness relaunch reaching here through fm-spawn's Orca restore handoff); it
# stays the owner, and only this transaction's own launches are handed that
# owner (CONTROL_LOCK_DELEGATED), never its other children.
CONTROL_LOCK_OWNER=${FM_CONTROL_LOCK_OWNER:-}
unset FM_CONTROL_LOCK_OWNER
if FM_LOCK_CLAIM_ROLE=fm-control fm_lock_try_acquire "$CONTROL_LOCK"; then
  CONTROL_LOCK_HELD=1
elif fm_lock_delegated_from "$CONTROL_LOCK" "$CONTROL_LOCK_OWNER"; then
  CONTROL_LOCK_DELEGATED=$CONTROL_LOCK_OWNER
else
  die "another lifecycle action is already running for task $ID"
fi
# do_exit runs in a command substitution. That subshell does not run this
# EXIT trap, so the parent has to hold the path the trap removes. Set it
# only once the lock is held: a process that loses the lock runs the same
# trap, and would remove the file the lock holder is reading.
FM_COMPOSER_DIALOG_SINK=$STATE/$ID.composer-dialog
BACKGROUND_WORK_FILE=$STATE/$ID.exit-background-work
META="$STATE/$ID.meta"
if [ ! -f "$META" ]; then
  case "$RAW_ID" in
    fm-*)
      if [ -f "$STATE/${RAW_ID#fm-}.meta" ]; then
        die "'$RAW_ID' is a window label, not a task id; pass the exact task id '${RAW_ID#fm-}'"
      fi
      ;;
  esac
  die "no task '$ID' in $STATE (fm-control resolves an exact task id only)"
fi

# A remotely placed secondmate records its endpoint on ANOTHER host, so every
# postcondition this plane verifies - the agent-state classification, the busy
# verdict, the endpoint's existence - would be read here for an endpoint that
# does not live here. Endpoint validation already refuses such a record, since
# `window=remote:<id>` can never match a local backend's required shape, so
# nothing can be delivered to a wrong endpoint either way. What that refusal
# cannot say is WHY, and "malformed metadata" is the wrong thing to tell an
# operator about a correctly configured remote route. Name the placement
# instead, using the same `remote_host` signal bin/fm-send.sh routes on.
if [ -n "$(fm_meta_get "$META" remote_host)" ]; then
  die "task $ID is a remotely placed secondmate on $(fm_meta_get "$META" remote_host); its agent runs outside this home, so no lifecycle action here could verify that it interrupted, stopped, or came back. Drive its lifecycle on that host, and reconcile it through the secondmate recovery path rather than this plane"
fi

fm_backend_validate_task_endpoint "$META" "$ID" || exit 1
BACKEND=$FM_BACKEND_VALIDATED_BACKEND
T=$FM_BACKEND_VALIDATED_TARGET
LABEL="fm-$ID"
RECORDED_HARNESS=$(fm_meta_get "$META" harness)
KIND=$(fm_meta_get "$META" kind)
WT=$(fm_meta_get "$META" worktree)
[ -n "$KIND" ] || KIND=ship
# OpenCode's composer exit key changed between its 1.x and 2.x lines; the major
# spawn detected is recorded here so the exit command below matches the running
# agent. Absent (a legacy record or a non-opencode task) it stays empty.
OPENCODE_MAJOR=$(fm_meta_get "$META" opencode_version); OPENCODE_MAJOR=${OPENCODE_MAJOR%%.*}

HARNESS=$(fm_control_harness_family "$RECORDED_HARNESS") \
  || die "task $ID records harness '${RECORDED_HARNESS:-none}', which has no verified control mechanics; fm-control refuses to guess an interrupt key or exit command"
fm_control_harness_supported "$HARNESS" \
  || die "task $ID records harness '${RECORDED_HARNESS:-none}', which has no verified control mechanics; fm-control refuses to guess an interrupt key or exit command"
# The recorded harness scopes the kiro-only composer rules for every composer
# read this control action makes (fm_composer_kiro_scope in bin/fm-composer-lib.sh).
# shellcheck disable=SC2034
FM_COMPOSER_HARNESS=$HARNESS

fm_backend_validate "$BACKEND" || exit 1
# Orca's stop postcondition reads its adapter directly (agent_gone below).
[ "$BACKEND" != orca ] || fm_backend_source orca || exit 1
if [ "$BACKEND" = orca ] && [ "${FM_CONTROL_ORCA_PIN_GUARDED:-}" != 1 ]; then
  case "$VERB" in
    relaunch|resume|account)
      fm_backend_orca_pin_begin "$(fm_meta_get "$META" orca_worktree_id)" "$ID"
      export FM_CONTROL_ORCA_PIN_GUARDED=1
      ;;
  esac
fi
if [ -n "$MOVE_BACKEND" ]; then
  [ "$KIND" = secondmate ] \
    || die "task $ID is a $KIND; only a secondmate seat moves to another backend (a worker is relaunched where it runs)"
  [ "$MOVE_BACKEND" != "$BACKEND" ] \
    || die "task $ID is already on $BACKEND; use plain 'resume' to resume it there"
  fm_backend_validate "$MOVE_BACKEND" || exit 1
  if ! fm_control_backend_state_verified "$MOVE_BACKEND" || ! fm_control_backend_relaunch_supported "$MOVE_BACKEND"; then
    die "backend '$MOVE_BACKEND' cannot prove a launched agent or host a replacement, so $ID cannot move there"
  fi
  fm_backend_source "$MOVE_BACKEND" || exit 1
fi
if [ "$BACKEND" = t3code ]; then
  fm_backend_runtime_check t3code || exit 1
fi

# --- shared helpers ---------------------------------------------------------

BUSY_VERDICT_ORCA_NATIVE_ONLY=0
RETIRE_BUSY_SKIP=0

agent_state() {
  fm_backend_agent_state "$BACKEND" "$T"
}

busy_verdict() {
  if [ "${BUSY_VERDICT_ORCA_NATIVE_ONLY:-0}" = 1 ] && [ "$BACKEND" = orca ]; then
    fm_backend_orca_busy_state "$T"
    return 0
  fi
  fm_busy_classify_meta "$META" "$ID" "$STATE"
}

# wait_agent_state <wanted...> <timeout>: poll until agent_state prints one of
# the wanted values. Prints the final observed state; returns 0 on a match.
wait_agent_state() {  # <timeout> <wanted>...
  local timeout=$1 state want elapsed=0
  shift
  while :; do
    state=$(agent_state)
    for want in "$@"; do
      if [ "$state" = "$want" ]; then
        printf '%s' "$state"
        return 0
      fi
    done
    awk -v e="$elapsed" -v t="$timeout" 'BEGIN{exit !(e < t)}' || break
    sleep "$POLL"
    elapsed=$(awk -v e="$elapsed" -v p="$POLL" 'BEGIN{printf "%.3f", e + p}')
  done
  printf '%s' "$state"
  return 1
}

# agent_gone: a proven idle shell preserves the endpoint. Legacy Orca
# launches may instead end the terminal; an authoritative exited read proves
# those stopped too, but a stale or unreadable handle never does.
agent_gone() {
  [ "$(agent_state)" != dead ] || return 0
  [ "$BACKEND" = orca ] && [ "$(fm_backend_orca_terminal_status "$T")" = exited ]
}

# wait_agent_gone <timeout>: poll either stop proof, without closing a shell
# merely because Orca stopped listing its agent.
wait_agent_gone() {  # <timeout>
  local elapsed=0
  if [ "$BACKEND" != orca ]; then
    wait_agent_state "$1" dead >/dev/null
    return
  fi
  while :; do
    agent_gone && return 0
    awk -v e="$elapsed" -v t="$1" 'BEGIN{exit !(e < t)}' || return 1
    sleep "$POLL"
    elapsed=$(awk -v e="$elapsed" -v p="$POLL" 'BEGIN{printf "%.3f", e + p}')
  done
}

require_state_verified_backend() {  # <verb>
  fm_control_backend_state_verified "$BACKEND" && return 0
  die "task $ID runs on the $BACKEND backend, which has no recovery-grade agent-state classifier, so '$1' cannot prove the agent actually stopped; refusing rather than reporting an unproven transition as done"
}

# refuse_blocking_prompt: the screen is a dialog a confirming Enter would
# answer. Name it and stop. Do not type Escape or an option: both dismiss
# or choose. Claude's background-task exit picker is confirmed instead
# (confirm_claude_background_exit_picker); this refusal is every other
# recognised dialog.
refuse_blocking_prompt() {  # <dialog-name>
  die "task $ID is blocked on a prompt: $1. Refusing to type Enter into it."
}

# record_background_exit_work: persist the picker's listed leftovers so a
# restart does not drop them. Writes the task status and a sidecar the
# control output reads after do_exit's command substitution.
record_background_exit_work() {  # <screen>
  local tasks line joined=
  tasks=$(fm_composer_background_exit_tasks "$1" 2>/dev/null) || return 0
  [ -n "$tasks" ] || return 0
  if ! command -v status_stamp_line >/dev/null 2>&1; then
    # shellcheck source=bin/fm-classify-lib.sh
    . "$SCRIPT_DIR/fm-classify-lib.sh" || true
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    joined="${joined:+$joined; }$line"
    if command -v status_stamp_line >/dev/null 2>&1; then
      printf '%s\n' "$(status_stamp_line "exit-background-work: $line")" >>"$STATE/$ID.status" || true
    else
      printf '%s\n' "exit-background-work: $line" >>"$STATE/$ID.status" || true
    fi
  done <<EOF
$tasks
EOF
  [ -n "$joined" ] || return 0
  printf '%s' "$joined" >"$BACKGROUND_WORK_FILE" || true
}

# confirm_claude_background_exit_picker: Enter confirms the selected
# "Exit and stop tasks" row, records the listed work, and waits for the
# agent to stop. Any other recognised dialog still refuses.
confirm_claude_background_exit_picker() {
  local screen wait dialog
  agent_gone && return 0
  screen=$(fm_backend_visible_capture "$BACKEND" "$T" "$LABEL" 2>/dev/null) || screen=
  [ -n "$screen" ] || die "task $ID shows the Claude background-task exit picker, but its screen could not be read; refusing to confirm it blindly"
  dialog=$(fm_composer_blocking_dialog "$screen" 2>/dev/null) || dialog=
  case "$dialog" in
    'Claude background-task exit picker')
      record_background_exit_work "$screen"
      ;;
    '')
      die "task $ID showed the Claude background-task exit picker, but the screen no longer matches it; refusing to confirm it blindly"
      ;;
    *)
      refuse_blocking_prompt "$dialog"
      ;;
  esac
  fm_backend_send_key "$BACKEND" "$T" Enter "$LABEL" \
    || die "task $ID shows the Claude background-task exit picker, and the Enter that confirms Exit and stop tasks was not delivered"
  wait=${EXIT_WAIT:-$(fm_control_exit_wait "$HARNESS")}
  wait_agent_gone "$wait" || {
    agent_gone && return 0
    die "exit-delivered $ID interrupt=${interrupt_result:-not-needed} exit-command=delivered agent-state=$(agent_state) exit=unconfirmed; confirmed the background-task picker but the agent did not stop within ${wait}s"
  }
}

handle_noted_dialog() {
  local dialog
  [ -s "${FM_COMPOSER_DIALOG_SINK:-}" ] || return 1
  dialog=$(cat "$FM_COMPOSER_DIALOG_SINK")
  [ -n "$dialog" ] || return 1
  case "$dialog" in
    'Claude background-task exit picker')
      confirm_claude_background_exit_picker
      return 0
      ;;
    *)
      refuse_blocking_prompt "$dialog"
      ;;
  esac
}

print_exit_result() {  # <kind>
  printf '%s' "$1"
  if [ -s "${BACKGROUND_WORK_FILE:-}" ]; then
    printf ' background-work=%s' "$(cat "$BACKGROUND_WORK_FILE")"
  fi
}

# split_exit_result: do_exit may print `stopped background-work=...`.
# Sets EXIT_KIND and EXIT_BG_FIELD (leading space, or empty).
split_exit_result() {  # <do_exit stdout>
  EXIT_KIND=$1
  EXIT_BG_FIELD=
  case "$1" in
    *' background-work='*)
      EXIT_KIND=${1%% background-work=*}
      EXIT_BG_FIELD=" background-work=${1#*" background-work="}"
      ;;
  esac
}

# wait_agent_gone_or_confirm_picker: the stop wait, but a Claude
# background-task exit picker is confirmed as soon as it is on screen
# instead of timing out with the restart half-done.
wait_agent_gone_or_confirm_picker() {  # <timeout>
  local elapsed=0
  while :; do
    agent_gone && return 0
    : > "${FM_COMPOSER_DIALOG_SINK:-/dev/null}" || true
    fm_backend_composer_state "$BACKEND" "$T" "$LABEL" >/dev/null 2>&1 || true
    handle_noted_dialog && return 0
    awk -v e="$elapsed" -v t="$1" 'BEGIN{exit !(e < t)}' || return 1
    sleep "$POLL"
    elapsed=$(awk -v e="$elapsed" -v p="$POLL" 'BEGIN{printf "%.3f", e + p}')
  done
}

# rendered_matches <ere>: whether any row of the visible viewport matches.
# An unreadable viewport is a no, so every caller treats it as missing proof.
rendered_matches() {  # <ere>
  local screen
  screen=$(fm_backend_visible_capture "$BACKEND" "$T" "$LABEL" 2>/dev/null) || return 1
  printf '%s\n' "$screen" | grep -Eq -- "$1"
}

# wait_rendered <ere> <timeout>: poll the viewport until a row matches.
wait_rendered() {  # <ere> <timeout>
  local elapsed=0 step
  step=$(awk -v p="$POLL" 'BEGIN{printf "%s", (p < 0.1 ? p : 0.1)}')
  while :; do
    rendered_matches "$1" && return 0
    awk -v e="$elapsed" -v t="$2" 'BEGIN{exit !(e < t)}' || return 1
    sleep "$step"
    elapsed=$(awk -v e="$elapsed" -v p="$step" 'BEGIN{printf "%.3f", e + p}')
  done
}

# dismiss_interrupt_hazard <key> <ere>: after the presses, close a surface a
# mistimed press opened (Devin's revert picker) with one more key, before
# anything else can be typed into it. Sets INTERRUPT_HAZARD.
dismiss_interrupt_hazard() {  # <key> <ere>
  local key=$1 hazard=$2 gap
  gap=$(fm_control_interrupt_press_gap "$HARNESS")
  sleep "$gap"
  rendered_matches "$hazard" || return 0
  fm_backend_send_key "$BACKEND" "$T" "$key" "$LABEL" \
    || die "task $ID shows the $HARNESS revert picker after its interrupt, and the $key that closes it was not delivered; nothing else was typed. Close it with $key, never Enter, before any other action"
  sleep "$gap"
  ! rendered_matches "$hazard" \
    || die "task $ID still shows the $HARNESS revert picker after one $key; nothing else was typed. Close it with $key, never Enter, before any other action"
  INTERRUPT_HAZARD=dismissed
}

# send_interrupt_keys: deliver the harness's interrupt key the verified number
# of times, then the composer-clear key when the adapter needs one. Refuses
# before sending anything when the backend cannot deliver either key, because
# an interrupt that cancels the turn but leaves the restored prompt in the
# composer would make the next submitted line concatenate onto it. An adapter
# with an arm signal (fm_control_interrupt_arm_signal) gets each later press
# only after the viewport proves the first one armed a running turn, and never
# sooner than its press gap; without that proof INTERRUPT_ARMED=no and no
# further press is sent. Its hazard surface is then closed before returning.
# Such an adapter is refused on orca before any press.
send_interrupt_keys() {
  local key repeat clear arm hazard gap i=0
  key=$(fm_control_interrupt_key "$HARNESS")
  repeat=$(fm_control_interrupt_repeat "$HARNESS")
  clear=$(fm_control_interrupt_clear_key "$HARNESS")
  arm=$(fm_control_interrupt_arm_signal "$HARNESS")
  hazard=$(fm_control_interrupt_hazard_signal "$HARNESS")
  gap=$(fm_control_interrupt_press_gap "$HARNESS")
  fm_control_backend_supports_key "$BACKEND" "$key" \
    || die "harness $HARNESS interrupts with $key, which the $BACKEND backend cannot deliver; refusing to send a different key"
  [ -z "$clear" ] || fm_control_backend_supports_key "$BACKEND" "$clear" \
    || die "harness $HARNESS needs $clear to clear its composer after an interrupt, which the $BACKEND backend cannot deliver; refusing to leave the cancelled prompt where the next submitted line would concatenate onto it"
  [ -z "$arm$hazard" ] || fm_backend_visible_capture_supported "$BACKEND" \
    || die "harness $HARNESS must see its screen between interrupt presses, because a repeated $key on an idle agent opens its revert picker, and the $BACKEND backend has no verified viewport read; refusing to press blind"
  # Orca's screen read has never been verified with a real Devin or Command Code on it.
  [ -z "$arm$hazard" ] || [ "$BACKEND" != orca ] \
    || die "harness $HARNESS must see its screen between interrupt presses, because a repeated $key on an idle agent opens its revert picker, and the orca screen read has never been verified with a real $HARNESS on it, so it is no verified viewport read for this harness; refusing to press blind"
  INTERRUPT_ARMED=yes
  INTERRUPT_HAZARD=none
  while [ "$i" -lt "$repeat" ]; do
    fm_backend_send_key "$BACKEND" "$T" "$key" "$LABEL" \
      || die "interrupt key $key was not delivered to task $ID on $BACKEND"
    i=$((i + 1))
    [ "$i" -lt "$repeat" ] || break
    sleep "$gap"
    if [ -n "$arm" ] && ! wait_rendered "$arm" "$ARM_WAIT"; then
      INTERRUPT_ARMED=no
      break
    fi
  done
  [ -z "$hazard" ] || dismiss_interrupt_hazard "$key" "$hazard"
  [ -z "$clear" ] || fm_backend_send_key "$BACKEND" "$T" "$clear" "$LABEL" \
    || die "interrupt key $key reached task $ID, but $clear did not, so its composer still holds the cancelled prompt; clear it before the next lifecycle action"
}

prepare_interrupt_ack() {
  INTERRUPT_ACK_SOURCE=$(fm_control_interrupt_ack_source "$HARNESS")
  INTERRUPT_ACK_LOG=
  INTERRUPT_ACK_RUN=
  case "$INTERRUPT_ACK_SOURCE" in
    muse-session-terminal)
      INTERRUPT_ACK_LOG=$(fm_busy_muse_session_log "$STATE" "$ID" 2>/dev/null || true)
      [ -n "$INTERRUPT_ACK_LOG" ] || return 0
      INTERRUPT_ACK_RUN=$(fm_busy_muse_active_run_id "$INTERRUPT_ACK_LOG" 2>/dev/null || true)
      ;;
  esac
}

interrupt_cancel_claim() {
  local elapsed=0 terminal=
  case "$INTERRUPT_ACK_SOURCE:$INTERRUPT_ACK_RUN" in
    muse-session-terminal:?*) ;;
    *) printf 'unconfirmed'; return 0 ;;
  esac
  while :; do
    terminal=$(fm_busy_muse_run_terminal "$INTERRUPT_ACK_LOG" "$INTERRUPT_ACK_RUN" 2>/dev/null || true)
    case "$terminal" in
      cancelled) printf 'confirmed'; return 0 ;;
      ?*) printf 'unconfirmed'; return 0 ;;
    esac
    awk -v e="$elapsed" -v t="$SETTLE_WAIT" 'BEGIN{exit !(e < t)}' || break
    sleep "$POLL"
    elapsed=$(awk -v e="$elapsed" -v p="$POLL" 'BEGIN{printf "%.3f", e + p}')
  done
  printf 'unconfirmed'
}

# deliver_interrupt: deliver and observe the strongest adapter-owned
# cancellation claim available after delivery. `not-running` means an armed
# adapter's first press rendered no running turn, so nothing was cancelled; a
# dismissed revert picker is reported beside the claim.
# The rest transport (polytoken) takes a typed branch before any key is read:
# the TUI has no interrupt chord at all (fm_control_interrupt_transport), so
# POST /turn/cancel on the session daemon is the one verified interrupt, with
# its typed acknowledgement (cancel_requested plus the turn settling) as the
# claim, and the busy close written here because a cancelled turn emits no
# stop hook (verified live).
deliver_interrupt() {
  local cancel devin_gen='' port cred token
  if [ "$(fm_control_interrupt_transport "$HARNESS")" = rest ]; then
    port=$(fm_meta_get "$META" polytoken_port)
    cred=$(fm_meta_get "$META" polytoken_credential)
    if [ -z "$port" ] || [ -z "$cred" ]; then
      die "task $ID records no polytoken session binding (port or credential absent from its record); the REST control verbs address the session's own daemon, so an interrupt cannot be delivered without it. The session has likely ended or was launched raw; reconcile the task or relaunch it"
    fi
    token=$(fm_polytoken_credential_token "$cred") || token=
    [ -n "$token" ] || die "task $ID's polytoken credential at $cred is missing or unreadable, so the session cannot be interrupted through its daemon; the session has likely ended. Reconcile the task or relaunch it"
    # A cancelled turn emits no stop hook (verified live), so the close the
    # hooks would have written lands with the cancel: the settled turn is the
    # typed proof this incarnation is no longer busy, unless a queued prompt
    # has reopened it (fm_polytoken_interrupt_task).
    cancel=$(fm_polytoken_interrupt_task "$SCRIPT_DIR" "$STATE" "$ID" "$port" "$token" "$SETTLE_WAIT") \
      || die "task $ID's polytoken turn cancel was not acknowledged on port $port within ${SETTLE_WAIT}s; the interrupt status is unknown, so no further control action is safe here"
    INTERRUPT_ARMED=yes
    INTERRUPT_HAZARD=none
    printf '%s' "$cancel"
    return 0
  fi
  # Devin does not emit Stop for cancellation. Capture this incarnation before
  # keys, then invalidate its state conservatively rather than claiming idle.
  if [ "$HARNESS" = devin ]; then
    devin_gen=$(fm_busy_current_gen "$STATE" "$ID" 2>/dev/null || true)
  fi
  # T3 Code has no keys: its native interrupt confirms the run's end itself.
  if [ "$BACKEND" = t3code ]; then
    cancel=$(fm_backend_t3code_native_interrupt "$T") \
      || die "interrupt was not delivered to task $ID on $BACKEND"
    printf '%s' "${cancel:-unconfirmed}"
    return 0
  fi
  prepare_interrupt_ack
  send_interrupt_keys
  if [ "$INTERRUPT_ARMED" = no ]; then
    cancel=not-running
  else
    cancel=$(interrupt_cancel_claim)
    if [ "$HARNESS" = devin ] && [ -n "$devin_gen" ]; then
      "$SCRIPT_DIR/fm-busy-event.sh" apply "$STATE" "$ID" unknown \
        --gen "$devin_gen" --source fm-interrupt --event interrupt >/dev/null 2>&1 || true
    fi
  fi
  [ "$INTERRUPT_HAZARD" = none ] || cancel="$cancel revert-picker=$INTERRUPT_HAZARD"
  printf '%s' "$cancel"
}

verify_interrupt_running() {
  local proof after
  fm_backend_target_exists "$BACKEND" "$T" "$LABEL" \
    || die "task $ID's endpoint disappeared while interrupting it; no further control action is safe"
  proof=endpoint
  if fm_control_backend_state_verified "$BACKEND"; then
    # An interrupt cancels a turn; it must never have stopped the agent. This
    # is the postcondition that separates a landed interrupt from an accident.
    after=$(agent_state)
    [ "$after" = alive ] \
      || die "task $ID's agent is '$after' after its interrupt key; an interrupt must leave the agent running"
    proof="agent-alive"
  fi
  printf '%s' "$proof"
}

do_interrupt() {
  local proof cancel
  cancel=$(deliver_interrupt) || return $?
  proof=$(verify_interrupt_running) || return $?
  printf '%s cancel=%s' "$proof" "$cancel"
}

# Drop busy_gen from the task record when it still names <gen>.
# fm-busy-event.sh owns the sidecar and the record; fm_backlog_atomic_transition
# publish owns the task record. Clearing the line inside the busy writer would
# take the task-record lock that teardown and spawn already hold; the busy
# writer is their child process, so it would wait on a live holder that is
# itself waiting on the child, and neither would ever proceed.
clear_retired_meta_busy_gen() {  # <gen>
  local gen=$1 meta="$STATE/$ID.meta" lock tmp current line
  [ -n "$gen" ] || return 0
  [ -f "$meta" ] && [ ! -L "$meta" ] || return 0
  if ! declare -F fm_backlog_atomic_transition >/dev/null 2>&1; then
    # shellcheck source=bin/fm-tasks-axi-lib.sh
    . "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
    # shellcheck source=bin/fm-backlog-transition-lib.sh
    . "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
  fi
  lock=$(fm_meta_lock_path "$meta") || return 1
  fm_lock_acquire_wait "$lock"
  current=$(fm_meta_get "$meta" busy_gen)
  if [ "$current" != "$gen" ]; then
    fm_lock_release "$lock"
    return 0
  fi
  tmp=$(mktemp "$STATE/.$ID.meta.retire.XXXXXX") || {
    fm_lock_release "$lock"
    return 1
  }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      busy_gen=*) ;;
      *)
        printf '%s\n' "$line" >> "$tmp" || {
          rm -f "$tmp"
          fm_lock_release "$lock"
          return 1
        }
        ;;
    esac
  done < "$meta" || {
    rm -f "$tmp"
    fm_lock_release "$lock"
    return 1
  }
  if ! fm_backlog_atomic_transition publish "$tmp" "$meta" "task record" "$STATE"; then
    rm -f "$tmp"
    fm_lock_release "$lock"
    return 1
  fi
  fm_lock_release "$lock"
}

retire_busy_incarnation() {
  [ "${RETIRE_BUSY_SKIP:-0}" != 1 ] || return 0
  local gen=
  if [ -f "$STATE/$ID.busy-gen" ]; then
    gen=$(fm_busy_current_gen "$STATE" "$ID" 2>/dev/null || true)
    if [ -n "$gen" ] \
      && "$SCRIPT_DIR/fm-busy-event.sh" retire "$STATE" "$ID" --gen "$gen" >/dev/null 2>&1; then
      clear_retired_meta_busy_gen "$gen" || true
    fi
  fi
}

# clear_leftover_doorbell: 0 only when the composer held nothing but
# firstmate's own doorbell lines, steering or operational-input
# (fm_task_inbox_held_doorbells_only), C-u cleared them, and a fresh read
# proves it empty. An interrupted turn puts its prompt back into the composer:
# omp a queued steering doorbell (verified on omp 18.22.2 and 19.4.4), Claude
# the launch or resume doorbell it had not yet answered (verified on Claude
# Code 2.1.337). Each record stays durable, so clearing loses nothing; any
# other text is left for the refusal below. Claude's C-u clears one screen row
# of a wrapped line, so it repeats while each read is a shorter prefix of the
# doorbell text, which proves nothing else was typed meanwhile.
clear_leftover_doorbell() {
  local held was now
  held=$(fm_task_inbox_composer_text "$BACKEND" "$T" "$LABEL") || return 1
  fm_task_inbox_held_doorbells_only "$held" operational || return 1
  fm_control_backend_supports_key "$BACKEND" C-u || return 1
  held=$(fm_task_inbox_squash "$held")
  was=$held
  while :; do
    fm_backend_send_key "$BACKEND" "$T" C-u "$LABEL" || return 1
    sleep "$POLL"
    [ "$(fm_backend_composer_state "$BACKEND" "$T" "$LABEL" 2>/dev/null)" != empty ] || return 0
    now=$(fm_task_inbox_composer_text "$BACKEND" "$T" "$LABEL") || return 1
    now=$(fm_task_inbox_squash "$now")
    [ -n "$now" ] && [ "${#now}" -lt "${#was}" ] && [ "${held#"$now"}" != "$held" ] || return 1
    was=$now
  done
}

# settle_composer: Claude restores an interrupted prompt into its composer
# 0.2-0.5s after the interrupt key (verified on Claude Code 2.1.337), so a read
# straight after the key sees an empty composer that then refills and turns
# the typed exit command into a chat message. Wait until the composer has read
# the same for COMPOSER_SETTLE seconds; fail when it is still changing
# SETTLE_WAIT seconds after the interrupt.
settle_composer() {
  local last='' now same=0 elapsed=0
  while awk -v e="$elapsed" -v t="$SETTLE_WAIT" -v w="$COMPOSER_SETTLE" 'BEGIN{exit !(e < t + w)}'; do
    now=$(fm_backend_composer_state "$BACKEND" "$T" "$LABEL" 2>/dev/null) || now=unknown
    if [ "$now" = "$last" ]; then
      same=$(awk -v s="$same" -v p="$POLL" 'BEGIN{printf "%.3f", s + p}')
      awk -v s="$same" -v w="$COMPOSER_SETTLE" 'BEGIN{exit !(s >= w)}' && return 0
    else
      last=$now
      same=0
    fi
    sleep "$POLL"
    elapsed=$(awk -v e="$elapsed" -v p="$POLL" 'BEGIN{printf "%.3f", e + p}')
  done
  return 1
}

# do_exit: stop the running agent, preserving endpoint and worktree. Prints
# `already-stopped`, `endpoint-gone`, or `stopped`.
do_exit() {
  local state cmd hazard verdict composer_state cancel absence interrupt_result=not-needed exit_wait
  # Scopes agy's and Pi's structural composer read to this stop (fm_composer_stop_scope).
  # shellcheck disable=SC2034 # Consumed by the sourced composer classifier.
  local FM_COMPOSER_STOP_STEP=1
  require_state_verified_backend exit
  fm_control_backend_exit_supported "$BACKEND" \
    || die "task $ID runs on the $BACKEND backend, whose T3 Orchestrator V2 tools have no session stop, so 'exit' cannot stop its agent; 'interrupt' ends the running turn and teardown archives the thread"
  state=$(agent_state)
  case "$state" in
    dead)
      print_exit_result already-stopped
      return 0
      ;;
    alive) ;;
    *)
      fm_control_absence_recheck_applies "$BACKEND" "$state" \
        || die "task $ID's endpoint reads '$state' rather than a positively classified state; refusing to send a lifecycle command into an unattributed endpoint"
      # `missing` on its own is not a finding about the endpoint: it conflates
      # "destroyed" with "unreachable from this seat". Route it through the
      # control plane's one absence proof - the same one the relaunch gate uses
      # - and report what that proof actually established, never more.
      absence=$(fm_control_endpoint_absence_verdict "$BACKEND" "$T" "$META")
      case "${absence%%$'\t'*}" in
        gone)
          # Proven gone, so the agent that lived in it went with it: exit's
          # postcondition already holds and there is nothing to send. Its own
          # outcome rather than `already-stopped`, because the endpoint this
          # verb normally preserves did not survive. The worktree and every
          # uncommitted change are untouched, and `relaunch` re-creates the
          # endpoint from here.
          print_exit_result endpoint-gone
          return 0
          ;;
        dead)
          # The endpoint was only unreachable and is there after all, holding
          # no agent - a herdr pane whose session server was merely stopped is
          # the common case. Nothing is gone, so this is the ordinary
          # already-stopped outcome.
          print_exit_result already-stopped
          return 0
          ;;
        alive)
          # The agent came back with its endpoint. Fall through to the ordinary
          # alive path: interrupt if busy, then the harness's exit command.
          ;;
        *)
          die "task $ID's endpoint $T reads '$state', but ${absence#*$'\t'}; exit will not claim an agent stopped at an address it cannot trust, nor send lifecycle input to one"
          ;;
      esac
      ;;
  esac
  # A busy agent is interrupted first before the exit command is submitted.
  case "$(busy_verdict)" in
    busy*)
      cancel=$(deliver_interrupt) || return $?
      state=$(agent_state)
      [ "$state" != missing ] || ! agent_gone || state=dead
      case "$state" in
        dead)
          retire_busy_incarnation
          print_exit_result stopped
          return 0
          ;;
        alive)
          interrupt_result="delivered verified=agent-alive cancel=$cancel"
          settle_composer \
            || die "task $ID's composer kept changing for ${SETTLE_WAIT}s after the interrupt, so a restored prompt may still arrive; refusing to type the $(fm_control_exit_command "$HARNESS" "$OPENCODE_MAJOR") exit command onto it. Retry '$VERB'"
          ;;
        missing) die "task $ID's recorded endpoint disappeared after interrupt delivery, so exit cannot prove whether the agent stopped" ;;
        *) die "task $ID's endpoint reads '$state' after interrupt delivery rather than a positively classified state; exit cannot prove whether the agent stopped" ;;
      esac
      ;;
  esac
  cmd=$(fm_control_exit_command "$HARNESS" "$OPENCODE_MAJOR")
  hazard=$(fm_control_interrupt_hazard_signal "$HARNESS")
  if [ -n "$hazard" ] && rendered_matches "$hazard"; then
    die "task $ID shows the $HARNESS revert picker, where typed text becomes a search and Enter reverts file changes; refusing to type the $cmd exit command. Close it with $(fm_control_interrupt_key "$HARNESS"), never Enter, then retry '$VERB'"
  fi
  : > "$FM_COMPOSER_DIALOG_SINK" \
    || die "task $ID's dialog check could not be recorded"
  composer_state=$(fm_backend_composer_state "$BACKEND" "$T" "$LABEL" 2>/dev/null) \
    || composer_state=unknown
  # The classify that filled the sink ran in a subshell, so read the file
  # rather than a function that subshell sourced. The background-task picker
  # is already the exit confirmation: Enter it, do not type /exit into it.
  if handle_noted_dialog; then
    retire_busy_incarnation
    print_exit_result stopped
    return 0
  fi
  [ "$composer_state" = empty ] || ! clear_leftover_doorbell || composer_state=empty
  case "$composer_state" in
    empty) ;;
    pending)
      die "task $ID's composer visibly holds pending text; refusing to type the $cmd exit command because it would concatenate onto that text. Clear or submit the pending text, then retry '$VERB'"
      ;;
    *)
      die "task $ID's composer state is '$composer_state', not proven empty; refusing to type the $cmd exit command because it could concatenate onto existing text. Clear the composer, then retry '$VERB'"
      ;;
  esac
  # The submit verdict is NOT the postcondition here: a successful exit command
  # destroys the composer the verdict is read from, so a post-exit read can
  # legitimately report anything. Only a hard transport failure aborts; the
  # authoritative proof is the agent-state wait below. The retried Enter still
  # matters, because a slash command opens a completion popup on some TUIs that
  # swallows the first Enter. OpenCode 2 exits from an empty composer on a
  # single Ctrl-C (verified on 2.0.11, 2.0.21, and 2.0.22); typing /exit also
  # exits but opens a completion popup, so the raw key plane avoids that popup
  # interacting with the typed submit verification. A Ctrl-C over leftover
  # composer text only clears it, so Ctrl-U clears the composer first and one
  # more Ctrl-C follows if the agent is still alive.
  case "$cmd" in
    C-c)
      fm_backend_send_key "$BACKEND" "$T" C-u "$LABEL" \
        || die "the exit key could not be sent to task $ID on $BACKEND"
      fm_backend_send_key "$BACKEND" "$T" C-c "$LABEL" \
        || die "the exit key could not be sent to task $ID on $BACKEND"
      if ! wait_agent_gone "$SETTLE_WAIT"; then
        fm_backend_send_key "$BACKEND" "$T" C-c "$LABEL" \
          || die "the exit key could not be sent to task $ID on $BACKEND"
      fi
      ;;
    *)
      verdict=$(fm_backend_send_text_submit "$BACKEND" "$T" "$cmd" "$EXIT_RETRIES" "$POLL" 1.2 "$LABEL") \
        || die "the exit command could not be sent to task $ID on $BACKEND"
      [ "$verdict" != send-failed ] \
        || die "the exit command could not be sent to task $ID on $BACKEND"
      # The submitting Enter can open the picker. The agent is still alive, and
      # another Enter confirms Exit and stop tasks. A dead agent may leave the
      # same text behind; that is not a prompt still waiting.
      if ! agent_gone; then
        handle_noted_dialog && {
          retire_busy_incarnation
          print_exit_result stopped
          return 0
        }
      fi
      ;;
  esac
  exit_wait=${EXIT_WAIT:-$(fm_control_exit_wait "$HARNESS")}
  wait_agent_gone_or_confirm_picker "$exit_wait" || {
    state=$(agent_state)
    # Recheck once more before reporting unconfirmed: the agent can finish
    # leaving the pane during the last poll interval.
    agent_gone && {
      retire_busy_incarnation
      print_exit_result stopped
      return 0
    }
    die "exit-delivered $ID interrupt=$interrupt_result exit-command=delivered agent-state=$state exit=unconfirmed; the agent did not stop within ${exit_wait}s"
  }
  # The incarnation is over: retire its busy wiring so no stale record or
  # orphaned generation survives the agent that produced it.
  retire_busy_incarnation
  print_exit_result stopped
}

# --- transactional relaunch -------------------------------------------------
#
# The transaction's durable record is state/<id>.control-relaunch, with the
# prior metadata and brief preserved beside it. Every failure path runs through
# relaunch_rollback (an EXIT trap, so a refusal raised deep inside a shared
# helper is covered too) and leaves either the pre-relaunch durable record or a
# concrete, named partial state - never a task whose record claims an agent
# that is not running.

JOURNAL="$STATE/$ID.control-relaunch"
META_PRIOR="$JOURNAL.meta-prior"
BRIEF_PRIOR="$JOURNAL.brief-prior"
NOTE_FILE="$JOURNAL.note"
RELAUNCH_META_PUBLISHED=0
RELAUNCH_AGENT_CONFIRMED=0
RELAUNCH_POSTCONDITIONS_CONFIRMED=0
RELAUNCH_MISMATCH_LIVE=0
RELAUNCH_TX=
RELAUNCH_BRIEF=
ORCA_REPLACE_LIVE=0
ORCA_REPLACE_OLD_T=
ORCA_REPLACE_OLD_WORKTREE_ID=
ORCA_REPLACE_OLD_HARNESS=
ORCA_REPLACE_OLD_OPENCODE_MAJOR=
ORCA_REPLACE_NEW_T=
ORCA_REPLACE_PRIOR_DIR=
ORCA_REPLACE_META_PRIOR_SHA256=
ORCA_REPLACE_OLD_PROCESS_RECORD=
ORCA_REPLACE_OLD_SHELL_RECORD=
ORCA_REPLACE_LOCK_RECEIPT=
ORCA_REPLACE_LOCK_MINTED=0
ORCA_CLOSE_EXITED_OLD=0
PRIOR_HARNESS=$HARNESS
PRIOR_RECORDED_HARNESS=$RECORDED_HARNESS
CONFIG_HARNESS=
CONFIG_MODEL=
CONFIG_EFFORT=
PRIOR_MODEL=
PRIOR_EFFORT=
TARGET_HARNESS=$HARNESS
TARGET_MODEL=
TARGET_EFFORT=

journal_write() {  # <phase> [extra-line]...
  local phase=$1
  shift
  if {
    echo "v1"
    echo "task=$ID"
    echo "phase=$phase"
    echo "ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "backend=$BACKEND"
    echo "endpoint=$T"
    echo "worktree=$WT"
    echo "kind=$KIND"
    echo "from_harness=$PRIOR_RECORDED_HARNESS"
    echo "from_model=$PRIOR_MODEL"
    echo "from_effort=$PRIOR_EFFORT"
    echo "to_harness=$TARGET_HARNESS"
    echo "to_model=$TARGET_MODEL"
    echo "to_effort=$TARGET_EFFORT"
    [ -z "$RELAUNCH_TX" ] || echo "relaunch_tx=$RELAUNCH_TX"
    if [ -n "$ACCOUNT_NUMBER" ]; then
      echo "account_number=$ACCOUNT_NUMBER"
      echo "account_session=$RESUME_SESSION_ID"
      echo "account_spawn_gen=$ACCOUNT_PRIOR_GEN"
      echo "composer_backup=$ACCOUNT_BACKUP"
    fi
    local line
    for line in "$@"; do
      echo "$line"
    done
  } > "$JOURNAL.tmp" && mv -f "$JOURNAL.tmp" "$JOURNAL"; then
    RELAUNCH_PHASE=$phase
    return 0
  fi
  return 1
}

relaunch_rollback() {
  local state
  [ "$RELAUNCH_ACTIVE" = 1 ] || return 0
  [ "$RELAUNCH_PHASE" != complete ] || return 0
  RELAUNCH_ACTIVE=0
  case "$RELAUNCH_PHASE" in
    checkpoint|noted)
      # The old agent was never touched. Restore the instructions byte-exact so
      # a refused relaunch leaves nothing behind.
      if [ -n "$RELAUNCH_BRIEF" ] && [ -f "$BRIEF_PRIOR" ]; then
        cp -p "$BRIEF_PRIOR" "$RELAUNCH_BRIEF" 2>/dev/null || true
      fi
      journal_write "failed:$RELAUNCH_PHASE" "rollback=instructions-restored" || true
      echo "error: relaunch of $ID was refused before its agent was touched; nothing changed" >&2
      ;;
    stopping)
      state=$(agent_state 2>/dev/null || printf unknown)
      case "$state" in
        alive)
          if [ -n "$RELAUNCH_BRIEF" ] && [ -f "$BRIEF_PRIOR" ]; then
            cp -p "$BRIEF_PRIOR" "$RELAUNCH_BRIEF" 2>/dev/null || true
          fi
          journal_write "failed:$RELAUNCH_PHASE" "rollback=instructions-restored-agent-alive" || true
          echo "error: relaunch of $ID failed while stopping the old agent, which is still running; its original instructions were restored" >&2
          ;;
        dead)
          journal_write "failed:$RELAUNCH_PHASE" "rollback=prior-record-kept-agent-dead" || true
          echo "error: $ID's agent stopped but relaunch did not reach replacement launch; no agent is running, and its work plus progress note are preserved at $WT" >&2
          ;;
        *)
          # The old agent was NOT proven stopped, so no replacement is coming
          # and the agent that may still be reading these instructions is the
          # original one. The note exists to brief a replacement; leaving it in
          # a possibly-live agent's brief would be an unrequested edit to a
          # running task. Restore byte-exact, exactly as the alive case does.
          if [ -n "$RELAUNCH_BRIEF" ] && [ -f "$BRIEF_PRIOR" ]; then
            cp -p "$BRIEF_PRIOR" "$RELAUNCH_BRIEF" 2>/dev/null || true
          fi
          journal_write "failed:$RELAUNCH_PHASE" "rollback=instructions-restored-agent-state-$state" || true
          echo "error: relaunch of $ID failed while stopping the old agent and its state is '$state', so it was not proven stopped; its original instructions were restored and the durable record was retained for recovery" >&2
          ;;
      esac
      ;;
    replacing)
      if [ "$RELAUNCH_MISMATCH_LIVE" = 1 ]; then
        printf '%s\n' "$(status_stamp_line "$(fm_control_launch_mismatch_line not-stopped)")" >>"$STATE/$ID.status" || true
      fi
      if orca_replace_restore_prior; then
        if [ "$RELAUNCH_MISMATCH_LIVE" = 1 ]; then
          journal_write "failed:replacing" "rollback=prior-seat-preserved-mismatched-replacement-not-stopped" "old_endpoint=$ORCA_REPLACE_OLD_T" "new_endpoint=$ORCA_REPLACE_NEW_T" || true
          echo "error: mismatched replacement for $ID on $ORCA_REPLACE_NEW_T could not be proven stopped; prior seat on $ORCA_REPLACE_OLD_T was left running and its record was restored" >&2
        else
          journal_write "failed:replacing" "rollback=prior-seat-preserved" "old_endpoint=$ORCA_REPLACE_OLD_T" || true
          echo "error: replacement for $ID failed before confirmation; prior seat on $ORCA_REPLACE_OLD_T was left running and its record was restored" >&2
        fi
      else
        journal_write "failed:replacing" "rollback=partial-restore-failed" "old_endpoint=$ORCA_REPLACE_OLD_T" "prior_dir=$ORCA_REPLACE_PRIOR_DIR" || true
        echo "error: replacement for $ID failed before confirmation and rollback could not restore every prior artifact; prior seat on $ORCA_REPLACE_OLD_T was left running and recovery snapshot was retained at $ORCA_REPLACE_PRIOR_DIR and $META_PRIOR" >&2
      fi
      ;;
    retiring-old)
      journal_write "failed:retiring-old" "rollback=none-new-agent-confirmed" "old_endpoint=$ORCA_REPLACE_OLD_T" "new_endpoint=$ORCA_REPLACE_NEW_T" || true
      echo "error: replacement for $ID is running on $ORCA_REPLACE_NEW_T and its published record was kept, but superseded Orca terminal $ORCA_REPLACE_OLD_T did not retire cleanly; inspect and close $ORCA_REPLACE_OLD_T" >&2
      ;;
    exited|launching)
      rebind_failed_resume_orca_terminal || true
      if [ "$RELAUNCH_MISMATCH_LIVE" = 1 ]; then
        # Every refusal between the mismatch and a proven stop lands here.
        printf '%s\n' "$(status_stamp_line "$(fm_control_launch_mismatch_line not-stopped)")" >>"$STATE/$ID.status" || true
        journal_write "failed:$RELAUNCH_PHASE" "rollback=mismatched-replacement-not-stopped" || true
      elif [ "$RELAUNCH_AGENT_CONFIRMED" = 1 ]; then
        journal_write "failed:$RELAUNCH_PHASE" "rollback=none-new-agent-confirmed" || true
        if [ "$RELAUNCH_POSTCONDITIONS_CONFIRMED" = 1 ]; then
          echo "error: $ID's replacement is running on $TARGET_HARNESS, but transaction completion could not be persisted; its published record was retained for reconciliation" >&2
        else
          echo "error: $ID's replacement is running on $TARGET_HARNESS, but relaunch postconditions did not complete; its published record and journal were retained for reconciliation" >&2
        fi
      elif [ "$RELAUNCH_META_PUBLISHED" = 1 ] \
         || { [ -n "$RELAUNCH_TX" ] \
              && [ "$(fm_meta_get "$META" control_relaunch_tx)" = "$RELAUNCH_TX" ]; }; then
        # The launch owner published the new incarnation's record. Leaving it
        # in place is the honest state: the task is now recorded on the new
        # harness with no agent confirmed, which is exactly what recovery
        # reconciles. Rewriting it back to the old harness would be a second,
        # worse inaccuracy.
        journal_write "failed:$RELAUNCH_PHASE" "rollback=none-new-record-kept" || true
        echo "error: $ID was relaunched on $TARGET_HARNESS but no running agent could be confirmed; its work is preserved at $WT" >&2
      else
        journal_write "failed:$RELAUNCH_PHASE" "rollback=prior-record-kept" || true
        echo "error: $ID's agent was stopped but the replacement did not launch; no agent is running, and its work plus the recorded progress note are preserved at $WT" >&2
      fi
      ;;
  esac
  return 0
}

resolve_relaunch_profile() {
  PRIOR_HARNESS=$HARNESS
  PRIOR_RECORDED_HARNESS=$RECORDED_HARNESS
  PRIOR_MODEL=$(fm_meta_get "$META" model)
  PRIOR_EFFORT=$(fm_meta_get "$META" effort)
  [ -n "$PRIOR_MODEL" ] || PRIOR_MODEL=default
  [ -n "$PRIOR_EFFORT" ] || PRIOR_EFFORT=default
  if [ "$HARNESS_SET" = 0 ] \
     && [ "$PRIOR_RECORDED_HARNESS" != "$PRIOR_HARNESS" ]; then
    die "task $ID records harness '$PRIOR_RECORDED_HARNESS', whose original launch command cannot be reconstructed from its recorded basename; relaunching without --harness would substitute the canonical adapter '$PRIOR_HARNESS' for the command actually running. Pass an explicit --harness to choose the replacement runtime deliberately"
  fi
  CONFIG_HARNESS=
  CONFIG_MODEL=
  CONFIG_EFFORT=
  if [ "$KIND" = secondmate ] && [ "$HARNESS_SET" = 0 ] && [ -z "$ACCOUNT_NUMBER" ]; then
    # A secondmate's harness, model, and effort are a durable configured pin
    # that every respawn re-resolves (the secondmate-provisioning contract), so
    # a relaunch with no explicit harness picks up a newly configured one
    # instead of freezing whatever this incarnation happens to run. The mate id
    # is passed so a per-mate override line is honored here too; a crewmate or
    # scout deliberately does NOT resolve config here: their harness comes
    # from firstmate's own dispatch-profile judgment at intake, and silently
    # re-resolving it would bypass that consultation.
    if ! CONFIG_HARNESS=$("$SCRIPT_DIR/fm-harness.sh" secondmate "$ID"); then
      die "the configured secondmate runtime pin for $ID cannot be read; fix config/secondmate-harness rather than relaunching onto an unresolved runtime"
    fi
    if ! CONFIG_MODEL=$("$SCRIPT_DIR/fm-harness.sh" secondmate-model "$ID"); then
      die "the configured secondmate model pin for $ID cannot be read; fix config/secondmate-harness rather than relaunching onto an unresolved model"
    fi
    if ! CONFIG_EFFORT=$("$SCRIPT_DIR/fm-harness.sh" secondmate-effort "$ID"); then
      die "the configured secondmate effort pin for $ID cannot be read; fix config/secondmate-harness rather than relaunching onto an unresolved effort"
    fi
    case "$CONFIG_EFFORT" in
      ''|low|medium|high|xhigh|max|ultra) ;;
      *)
        echo "warning: config/secondmate-harness effort token '$CONFIG_EFFORT' is not one of low, medium, high, xhigh, max, ultra; ignoring" >&2
        CONFIG_EFFORT=
        ;;
    esac
  fi
  if [ "$HARNESS_SET" = 1 ]; then
    fm_control_harness_supported "$NEW_HARNESS" \
      || die "'$NEW_HARNESS' is not a verified harness; fm-control refuses to relaunch onto an adapter with no verified control or launch mechanics"
    TARGET_HARNESS=$NEW_HARNESS
  elif [ "$HARNESS_SET" = 0 ] && [ -n "$CONFIG_HARNESS" ]; then
    fm_control_harness_supported "$CONFIG_HARNESS" \
      || die "the configured secondmate harness '$CONFIG_HARNESS' is not verified; fm-control refuses to relaunch onto an adapter with no verified control or launch mechanics"
    TARGET_HARNESS=$CONFIG_HARNESS
  else
    TARGET_HARNESS=$PRIOR_HARNESS
  fi
  # The launch owner refuses an adapter that cannot run this task's kind, but it
  # is only reached after the old agent has been stopped. Asking the same
  # capability table here keeps that refusal on the pre-stop side of the
  # transaction, where nothing has changed yet.
  fm_control_harness_supports_kind "$TARGET_HARNESS" "$KIND" \
    || die "'$TARGET_HARNESS' is not verified to run a $KIND task, so relaunching $ID onto it would stop the running agent for a launch that must be refused; choose an adapter verified for this kind"
  # The same pre-stop rule for bin/fm-spawn.sh's Command Code backend refusal.
  [ "$TARGET_HARNESS" != commandcode ] || [ "$BACKEND" = tmux ] || [ "$BACKEND" = herdr ] \
    || die "commandcode is verified on the tmux and herdr backends only, so relaunching $ID onto it on $BACKEND would stop the running agent for a launch that must be refused; choose another adapter"
  # The launch owner refuses a non-ship workflow brief whose skill opener the
  # target adapter cannot render; ships fall back to their plain brief.
  if [ "$KIND" != ship ]; then
    local skill_brief="$DATA/$ID/brief.md" skill_home skill_name
    if [ "$KIND" = secondmate ]; then
      skill_home=$(fm_meta_get "$META" home)
      [ -n "$skill_home" ] || skill_home=$WT
      [ ! -f "$skill_home/data/charter.md" ] || skill_brief="$skill_home/data/charter.md"
    fi
    if [ -f "$skill_brief" ] && skill_name=$(fm_skill_brief_name "$skill_brief"); then
      fm_skill_invocation "$TARGET_HARNESS" "$skill_name" >/dev/null 2>&1 \
        || die "'$TARGET_HARNESS' has no verified invocation for the /$skill_name workflow that opens $skill_brief, so relaunching $ID onto it would stop the running agent for a launch that must be refused; choose an adapter with a verified skill form"
    fi
  fi
  # A model or effort chosen for the previous harness does not transfer to a
  # different one, so an explicit harness change resets both axes unless the
  # caller names them too.
  if [ "$MODEL_SET" = 1 ]; then
    TARGET_MODEL=$NEW_MODEL
  elif [ "$HARNESS_SET" = 0 ] && [ -n "$CONFIG_HARNESS" ]; then
    TARGET_MODEL=${CONFIG_MODEL:-default}
  elif [ "$TARGET_HARNESS" = "$PRIOR_HARNESS" ]; then
    TARGET_MODEL=$PRIOR_MODEL
  else
    TARGET_MODEL=default
  fi
  if [ "$EFFORT_SET" = 1 ]; then
    TARGET_EFFORT=$NEW_EFFORT
  elif [ "$HARNESS_SET" = 0 ] && [ -n "$CONFIG_HARNESS" ]; then
    TARGET_EFFORT=${CONFIG_EFFORT:-default}
  elif [ "$TARGET_HARNESS" = "$PRIOR_HARNESS" ]; then
    TARGET_EFFORT=$PRIOR_EFFORT
  else
    TARGET_EFFORT=default
  fi
  if [ "$TARGET_EFFORT" = ultra ]; then
    "$SCRIPT_DIR/fm-harness.sh" validate-native-effort "$TARGET_HARNESS" "$TARGET_MODEL" "$TARGET_EFFORT" || return 1
  fi
  # The launch owner applies this home's worker account pin too, but only after
  # the old agent has been stopped, so a pin that no longer resolves or is
  # signed out must refuse here, while nothing has changed yet.
  local account_model=$TARGET_MODEL account_mate='' account_project
  [ "$account_model" != default ] || account_model=
  [ "$KIND" != secondmate ] || account_mate=$ID
  account_project=$(fm_worker_account_project "$(fm_meta_get "$META" project)")
  local account_override account_selection
  account_override=$(fm_meta_get "$META" account_override)
  [ -z "$ACCOUNT_NUMBER" ] || account_override="cswap:$ACCOUNT_NUMBER"
  account_selection=$(fm_worker_account_select "$TARGET_HARNESS" "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}" \
    "$account_model" "$TARGET_HARNESS" "" "$account_mate" "$account_project" "$account_override") || return 1
  TARGET_ACCOUNT_ROOT=${account_selection#*$'\t'}
  TARGET_ACCOUNT_ROOT=${TARGET_ACCOUNT_ROOT%%$'\t'*}
  local worker_omp_profile
  worker_omp_profile=$(fm_omp_profile_restore "$TARGET_HARNESS" "$PRIOR_HARNESS" "$KIND" "$META") || return 1
  fm_omp_profile_select "$TARGET_HARNESS" "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}" \
    "$account_mate" '' "$worker_omp_profile" "$account_project" >/dev/null || return 1
  # Likewise polytoken's launch profile and wiring refusals
  # (bin/fm-polytoken-lib.sh owns them). The launch owner retires the prior
  # incarnation's own generated hook layer, so only one it did not generate
  # refuses here.
  if [ "$TARGET_HARNESS" = polytoken ]; then
    local polytoken_bin polytoken_state
    polytoken_bin=$(fm_polytoken_binary) || return 1
    fm_polytoken_launch_ref "$polytoken_bin" "$TARGET_MODEL" "$TARGET_EFFORT" >/dev/null || return 1
    polytoken_state=$(cd "$STATE" && pwd -P) || return 1
    fm_polytoken_require_handler_path "$(fm_polytoken_busy_script "$polytoken_state" "$ID")" || return 1
    fm_control_harness_wiring_paths "$PRIOR_HARNESS" "$WT" "$STATE" "$ID" "$KIND" \
        | grep -qxF "$(fm_polytoken_hooks_file "$WT")" \
      || fm_polytoken_require_hooks_free "$WT" || return 1
  fi
  # Likewise config/crew-exclude-tools: a malformed file, or a replacement
  # runtime that cannot hide the listed tools, refuses here, before the old
  # agent stops. Secondmate agents are not covered.
  if [ "$KIND" != secondmate ]; then
    fm_exclude_tools_check "$TARGET_HARNESS" 0 "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}" >/dev/null || return 1
  fi
}

# safe_checkpoint: prove, before anything is stopped, that the work a relaunch
# must preserve is actually there and recoverable afterwards. Fills
# CHECKPOINT_LINES with the journal lines describing what it proved, and
# refuses outright when any of it cannot be established.
CHECKPOINT_LINES=()
safe_checkpoint() {
  local wt_top head head_ref head_ref_status status_output dirty children marker child_meta
  CHECKPOINT_LINES=()
  [ -n "$WT" ] || die "task $ID has no recorded worktree; refusing to relaunch without a recorded local copy to preserve"
  [ -d "$WT" ] || die "task $ID's recorded worktree $WT is missing; refusing to relaunch and lose track of its work"
  wt_top=$(git -C "$WT" rev-parse --show-toplevel 2>/dev/null) \
    || die "task $ID's recorded worktree $WT is not a git worktree; refusing to relaunch without a checkout whose unlanded work can be accounted for"
  python3 "$SCRIPT_DIR/fm_path_identity.py" same "$WT" "$wt_top" \
    || die "task $ID's recorded worktree $WT is not a worktree root (root is $wt_top); refusing to relaunch against an ambiguous checkout"
  # A stopped worker's Treehouse slot may since have been handed to another
  # task (claim: bin/fm-wake-lib.sh); bin/fm-spawn.sh refuses that relaunch
  # too, but only after this agent has been stopped.
  if [ "$KIND" != secondmate ] && fm_treehouse_slot_reassigned "$(fm_meta_get "$META" project)" "$WT" "$ID"; then
    die "task $ID's recorded worktree $WT now belongs to $FM_TREEHOUSE_SLOT_REASSIGNED_REASON; refusing to relaunch into another task's copy"
  fi
  if head=$(git -C "$WT" rev-parse --verify HEAD 2>/dev/null); then
    :
  elif head_ref=$(git -C "$WT" symbolic-ref -q HEAD 2>/dev/null); then
    if git -C "$WT" show-ref --verify --quiet "$head_ref" 2>/dev/null; then
      die "task $ID's worktree HEAD exists but cannot be resolved; refusing to relaunch from an unreadable checkout"
    else
      head_ref_status=$?
      [ "$head_ref_status" -eq 1 ] \
        || die "task $ID's worktree HEAD cannot be inspected; refusing to relaunch from an unreadable checkout"
      head=unborn
    fi
  else
    die "task $ID's worktree HEAD cannot be inspected; refusing to relaunch from an unreadable checkout"
  fi
  status_output=$(git -C "$WT" status --porcelain 2>/dev/null) \
    || die "task $ID's worktree status cannot be inspected; refusing to relaunch without accounting for local changes"
  if [ -n "$status_output" ]; then
    dirty=yes
  else
    dirty=no
  fi
  CHECKPOINT_LINES+=("worktree_head=$head" "worktree_dirty=$dirty")
  if [ "$KIND" = secondmate ]; then
    # A secondmate's own crewmates outlive its relaunch: they run in their own
    # endpoints, and the relaunched secondmate reconciles them from its home's
    # durable records at startup. The checkpoint proves those records are
    # readable BEFORE the agent stops, so a relaunch can never strand child
    # work behind an unreadable home.
    marker=$(cat "$WT/.fm-secondmate-home" 2>/dev/null || true)
    [ "$marker" = "$ID" ] \
      || die "task $ID's home $WT is not marked as its own seeded secondmate home (marker: ${marker:-none}); refusing to relaunch"
    # Do not walk state/ with find(1): watcher scratch files can vanish
    # mid-scan and make find fail even when every child *.meta is readable.
    [ -d "$WT/state" ] && [ -r "$WT/state" ] && [ -x "$WT/state" ] \
      || die "secondmate $ID's home has no readable state directory, so its child work cannot be accounted for; refusing to relaunch"
    children=0
    for child_meta in "$WT/state"/*.meta; do
      if [ ! -e "$child_meta" ] && [ ! -L "$child_meta" ]; then
        continue
      fi
      if [ ! -f "$child_meta" ] || [ -L "$child_meta" ] \
         || ! cat "$child_meta" >/dev/null 2>&1; then
        die "secondmate $ID's child record $child_meta is not a readable regular file; refusing to relaunch"
      fi
      children=$((children + 1))
    done
    CHECKPOINT_LINES+=("children=$children")
  fi
}

# record_note: put the required progress note somewhere durable, and - for a
# ship or scout, whose only record of the interrupted reasoning is the
# conversation about to be discarded - into the instructions the replacement
# actually reads. A secondmate's charter is a durable standing document and is
# never rewritten: a secondmate reconciles its own home's records at startup,
# so the note stays parent-side audit evidence.
record_note() {
  local stamp inbox_q
  [ -n "$NOTE" ] || return 0
  stamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf '%s\n' "$NOTE" > "$NOTE_FILE"
  # A resume carries its note in the resume prompt instead (write_resume_prompt).
  [ -n "$RELAUNCH_BRIEF" ] || return 0
  case "$KIND" in
    ship|scout)
      cp -p "$RELAUNCH_BRIEF" "$BRIEF_PRIOR" \
        || die "could not preserve task $ID's instructions before recording the progress note"
      {
        echo
        echo "## Progress note ($stamp)"
        echo
        echo "This task was relaunched. Continue from here; the local copy and every"
        echo "uncommitted change are exactly as the previous worker left them."
        echo
        inbox_q=$(printf '%s' "$STATE/$ID.inbox" | sed "s/'/'\\\\''/g")
        echo "First, check your instruction inbox: list it with"
        echo "\`find '$inbox_q' -maxdepth 1 -name '*.msg' 2>/dev/null | sort -V\`, act on"
        echo "each message in numeric order, then mv each handled file into"
        echo "'$inbox_q/handled/'. A steer sent before the relaunch survives there."
        echo
        printf '%s\n' "$NOTE"
      } >> "$RELAUNCH_BRIEF" \
        || die "could not append the progress note to task $ID's instructions"
      ;;
  esac
}

# resume_preflight: the refusals a resume owes before anything is stopped.
# Sets RESUME_SESSION_ID.
RESUME=0
RESUME_SESSION_ID=
RESUME_PROMPT="$STATE/$ID.resume-prompt.md"
relaunch_endpoint_is_stopped() {
  local state absence
  state=$(agent_state)
  [ "$state" != dead ] || return 0
  fm_control_absence_recheck_applies "$BACKEND" "$state" || return 1
  absence=$(fm_control_endpoint_absence_verdict "$BACKEND" "$T" "$META")
  case "${absence%%$'\t'*}" in gone|dead) return 0 ;; esac
  return 1
}

resume_preflight() {
  [ "$RECORDED_HARNESS" = "$HARNESS" ] \
    || die "task $ID was launched from the raw command '$RECORDED_HARNESS', whose session cannot be resumed; relaunch it with an explicit --harness instead"
  fm_control_agent_session_flag "$HARNESS" resume >/dev/null \
    || die "$HARNESS has no verified resume form for an exact agent session; relaunch $ID instead, which restarts it from its instructions"
  # Rotation and SessionStart own the metadata pointer. A same-generation
  # launch receipt can predate /clear: validate it, but never replay its session
  # over the record here (Agent-Harness-Reconfig #7102, follow-up to #6728).
  if [ "$HARNESS" = claude ] && [ -f "$STATE/$ID.launch-readback.json" ] \
     && [ -f "$STATE/$ID.busy-gen" ] && [ -n "$(fm_meta_get "$META" busy_gen)" ]; then
    local sync_rc=0 sync_out
    sync_out=$(bash "$SCRIPT_DIR/fm-claude-session-sync.sh" "$STATE" "$ID" --check-only 2>&1) || sync_rc=$?
    if [ "$sync_rc" -ne 0 ]; then
      # A failed replacement can publish its generation before SessionStart.
      # Ignore only a proven retired receipt on a proven-stopped endpoint,
      # never a held lock, malformed identity, or possibly live incarnation.
      if [ "$sync_rc" -ne 76 ] || ! relaunch_endpoint_is_stopped; then
        [ -z "$sync_out" ] || printf '%s\n' "$sync_out" >&2
        die "Claude SessionStart reconciliation is unavailable or does not match the recorded incarnation; retry or reconcile $META before resuming"
      fi
    fi
  fi
  RESUME_SESSION_ID=
  [ "$HARNESS" != omp ] || RESUME_SESSION_ID=$(fm_omp_session_file "$STATE" "$ID")
  [ -n "$RESUME_SESSION_ID" ] || RESUME_SESSION_ID=$(fm_meta_get "$META" agent_session_id)
  [ -n "$RESUME_SESSION_ID" ] \
    || die "task $ID records no agent session id (it was spawned before spawns fixed one), so there is no exact session to resume; relaunch it instead, which restarts it from its instructions"
  [ "$TARGET_HARNESS" = "$HARNESS" ] \
    || die "task $ID's configured runtime is now $TARGET_HARNESS, not the recorded $HARNESS, so its session cannot be resumed there; relaunch it to switch runtime"
  if [ "$HARNESS" = claude ]; then
    # The pointer is authoritative, not automatically valid. Refuse a malformed
    # UUID before stopping the agent rather than repairing it from a receipt.
    python3 - "$RESUME_SESSION_ID" <<'PY' || die "task $ID records an invalid Claude session id; reconcile $META before resuming"
import sys
import uuid
try:
    valid = str(uuid.UUID(sys.argv[1])) == sys.argv[1]
except (ValueError, AttributeError):
    valid = False
sys.exit(0 if valid else 1)
PY
    local recorded ordinary ord_canon root rc=0
    recorded=$(fm_meta_get "$META" account_root)
    [ -n "$recorded" ] || recorded=${TARGET_ACCOUNT_ROOT:-}
    ordinary=$HOME/.claude
    if [ -n "$recorded" ]; then
      ord_canon=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$ordinary")
      if ! python3 "$SCRIPT_DIR/fm_path_identity.py" same "$recorded" "$ordinary"; then
        root=$(python3 "$SCRIPT_DIR/fm-claude-session.py" transcript-root \
          "$RESUME_SESSION_ID" "$recorded" "$ordinary" 2>&1) || rc=$?
        [ "$rc" != 2 ] \
          || die "${root#error: }; task record $META names account=$(fm_meta_get "$META" account) and account_root=$recorded, which may be stale after an outside login move - account_root=$ord_canon would match the other copy; the record was not changed"
        [ "$rc" = 0 ] || die "${root#error: }"
        if python3 "$SCRIPT_DIR/fm_path_identity.py" same "$root" "$ordinary"; then
          export FM_CONTROL_RESUME_CONFIG_DIR=default
        else
          export FM_CONTROL_RESUME_CONFIG_DIR=$root
        fi
      fi
    fi
  fi
}

# rewrite_task_terminal <handle>: the one terminal= row becomes <handle>.
rewrite_task_terminal() {
  python3 - "$META" "$1" <<'PY' || return 1
import os, pathlib, sys, tempfile
path = pathlib.Path(sys.argv[1])
rows = path.read_text().splitlines()
if sum(row.startswith('terminal=') for row in rows) != 1:
    raise SystemExit('ambiguous terminal record')
fd, tmp = tempfile.mkstemp(prefix=path.name + '.', dir=path.parent)
try:
    os.fchmod(fd, path.stat().st_mode & 0o777)
    with os.fdopen(fd, 'w') as out:
        out.write('\n'.join('terminal=' + sys.argv[2] if row.startswith('terminal=') else row for row in rows) + '\n')
    os.replace(tmp, path)
finally:
    if os.path.exists(tmp):
        os.unlink(tmp)
PY
}

# A failed resume may have opened or remounted an Orca pane the record
# still names by the previous handle. Rebind only with recorded/native identity.
rebind_failed_resume_orca_terminal() {
  local worktree candidate
  [ "$BACKEND" = orca ] || return 0
  [ "$RESUME" = 1 ] || return 0
  worktree=$(fm_meta_get "$META" orca_worktree_id)
  [ -n "$worktree" ] || return 0
  candidate=$(fm_backend_orca_restore_target "$worktree" "$WT" "$T" "$HARNESS" "$RESUME_SESSION_ID") || return 0
  [ "$candidate" != "$(fm_meta_get "$META" terminal)" ] || return 0
  rewrite_task_terminal "$candidate" || return 1
  T=$candidate
}

# write_resume_prompt: the first prompt of the resumed session - which already
# holds its brief and conversation - naming the inbox and the optional note.
write_resume_prompt() {
  local inbox_q
  {
    echo "Firstmate resumed this session after its agent stopped."
    echo "Continue your task from where you left off; the local copy and every"
    echo "uncommitted change are exactly as you left them."
    case "$KIND" in
      ship|scout)
        inbox_q=$(printf '%s' "$STATE/$ID.inbox" | sed "s/'/'\\\\''/g")
        echo
        echo "First, check your instruction inbox: list it with"
        echo "\`find '$inbox_q' -maxdepth 1 -name '*.msg' 2>/dev/null | sort -V\`, act on"
        echo "each message in numeric order, then mv each handled file into"
        echo "'$inbox_q/handled/'. A steer sent while you were stopped waits there."
        ;;
    esac
    if [ -n "$NOTE" ]; then
      echo
      printf '%s\n' "$NOTE"
    fi
  } > "$RESUME_PROMPT" || die "could not write task $ID's resume prompt at $RESUME_PROMPT"
}

# Orca's native reopen bypasses spawn's metadata publication. Its pin record
# follows the live bridge; older records and other backends retain metadata.
account_draft_directory() {
  local directory rc workspace=$WT
  if [ "$BACKEND" = orca ]; then
    [ "$KIND" != secondmate ] || workspace=$(fm_meta_get "$META" home)
    directory=$(fm_worker_account_orca_pin_draft "$workspace"); rc=$?
    case "$rc" in
      0) printf '%s\n' "$directory"; return 0 ;;
      3) ;; # No current bridge record: preserve legacy metadata behavior.
      *) echo "error: unsafe Orca Claude bridge record for $ID" >&2; return 1 ;;
    esac
  fi
  fm_meta_get "$META" claude_draft_dir
}

# Use the native editor file, including exact whitespace and trailing newlines.
account_draft() {  # <take|restore|read>
  local operation=$1 directory nonce placeholder=
  directory=$(account_draft_directory) || return 1
  [ -n "$directory" ] || die "task $ID has no Claude editor bridge"
  if [ "$operation" = restore ]; then
    [ "$(fm_backend_composer_state "$BACKEND" "$T" "$LABEL")" = empty ] || return 1
    # Claude ignores Ctrl-G on an empty composer. Insert only a nonce; the
    # editor replaces it only when every byte matches. Never send Enter.
    placeholder="fm-draft-${BASHPID:-$$}-$RANDOM-$RANDOM"
  fi
  nonce=$(python3 "$SCRIPT_DIR/fm-claude-draft.py" prepare "$directory" "$operation" "$ACCOUNT_BACKUP" "$placeholder") || return 1
  if [ -n "$placeholder" ]; then
    fm_backend_source "$BACKEND" || return 1
    "fm_backend_${BACKEND}_send_literal" "$T" "$placeholder" "$LABEL" || return 1
  fi
  fm_backend_send_key "$BACKEND" "$T" C-g "$LABEL" || return 1
  python3 "$SCRIPT_DIR/fm-claude-draft.py" wait "$directory" "$nonce" || return 1
  sleep "$POLL"
}

# Capture a legacy tmux task's endpoint identity before its account move can
# close the window. The same proof licenses a retry or an ordinary relaunch.
account_checkpoint_endpoint() {
  [ "$BACKEND" = tmux ] || return 0
  local identity lock tmp
  fm_backend_source tmux || return 1
  identity=$(fm_backend_tmux_endpoint_identity "$T") || return 1
  # shellcheck source=bin/fm-tasks-axi-lib.sh
  . "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
  # shellcheck source=bin/fm-backlog-transition-lib.sh
  . "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
  lock=$(fm_meta_lock_path "$META") || return 1
  fm_lock_acquire_wait "$lock"
  tmp=$(mktemp "$STATE/.$ID.meta.endpoint.XXXXXX") || { fm_lock_release "$lock"; return 1; }
  if awk -F= '$1 != "tmux_socket" && $1 != "tmux_window_id"' "$META" > "$tmp" \
     && printf '%s\n' "$identity" >> "$tmp" \
     && fm_backlog_atomic_transition publish "$tmp" "$META" 'task record' "$STATE"; then
    fm_lock_release "$lock"
    return 0
  fi
  rm -f "$tmp"
  fm_lock_release "$lock"
  return 1
}

# A killed caller may leave no native process to inspect. Only this exact
# source incarnation's unfinished journal can authorize reusing its draft;
# endpoint absence is still proved by the ordinary control-plane mechanism.
account_retry_target_preflight() {
  local pending
  pending=$(fm_control_pending_account_number "$JOURNAL") || return 0
  [ "$pending" = "$ACCOUNT_NUMBER" ] \
    || die "unfinished account move targets cswap:$pending; retry that destination before requesting another account"
}

account_recovery_preflight() {
  local session backup phase
  fm_control_pending_account_number "$JOURNAL" >/dev/null || return 1
  phase=$(fm_meta_get "$JOURNAL" phase)
  case "$phase" in checkpoint|noted|stopping|exited|launching|failed:*) ;; *) die "unfinished account move has an unknown phase; reconcile $JOURNAL" ;; esac
  session=$(fm_meta_get "$JOURNAL" account_session)
  [ -n "$session" ] || session=$(fm_meta_get "$JOURNAL" resume_session)
  if ! { [ "$session" = "$RESUME_SESSION_ID" ] \
    && grep -q '^account_spawn_gen=' "$JOURNAL" \
    && python3 "$SCRIPT_DIR/fm_path_identity.py" same "$(fm_meta_get "$JOURNAL" worktree)" "$WT"; }; then
    die "unfinished account move belongs to a different session or launch; reconcile $JOURNAL rather than replacing its saved draft"
  fi
  ACCOUNT_RECOVERED=1
  if [ "$(fm_meta_get "$JOURNAL" account_spawn_gen)" != "$(fm_meta_get "$META" spawn_gen)" ]; then
    local tx
    tx=$(fm_meta_get "$JOURNAL" relaunch_tx)
    if ! { [ -n "$tx" ] && [ "$tx" = "$(fm_meta_get "$META" control_relaunch_tx)" ] \
      && [ "$(fm_meta_get "$META" account_override)" = "cswap:$ACCOUNT_NUMBER" ] \
      && python3 "$SCRIPT_DIR/fm_path_identity.py" same "$(fm_meta_get "$META" account_root)" "${TARGET_ACCOUNT_ROOT:-$HOME/.claude}"; }; then
      die "unfinished account move belongs to a different launch; reconcile $JOURNAL rather than replacing its saved draft"
    fi
    ACCOUNT_RECOVERED=2
    RELAUNCH_TX=$tx
  fi
  backup=$(fm_meta_get "$JOURNAL" composer_backup)
  case "$backup" in "$STATE/$ID.composer."*.txt) ;; *) die "unfinished account move has no task-owned draft path; reconcile $JOURNAL" ;; esac
  [ -f "$backup" ] && [ ! -L "$backup" ] \
    || die "unfinished account move's saved draft is unavailable at $backup; reconcile $JOURNAL"
  ACCOUNT_BACKUP=$backup
  ACCOUNT_PRIOR_GEN=$(fm_meta_get "$JOURNAL" account_spawn_gen)
  return 0
}

account_preflight() {
  local source_root source_account composer directory stopped=0
  [ "$HARNESS" = claude ] || die "account moves require a canonical Claude session"
  fm_control_backend_supports_key "$BACKEND" C-g \
    || die "account moves require a backend with verified clean exit and editor-key delivery"
  source_root=$(fm_meta_get "$META" account_root)
  source_account=$(fm_meta_get "$META" account)
  if [ -z "$source_root" ]; then
    case "$source_account" in
      cswap:*) source_root=$(fm_account_rules_profile "${source_account#cswap:}" claude) || return 1 ;;
      /*) source_root=$source_account ;;
      ordinary) source_root=$HOME/.claude ;;
      *) source_root=${CLAUDE_CONFIG_DIR:-$HOME/.claude} ;;
    esac
  elif [[ "$source_account" == cswap:* ]]; then
    # Migrate a legacy profile's local transcript into the shared store too.
    fm_account_rules_profile "${source_account#cswap:}" claude >/dev/null || return 1
  fi
  account_recovery_preflight || true
  if [ "$ACCOUNT_RECOVERED" != 0 ]; then
    if relaunch_endpoint_is_stopped; then stopped=1; fi
    if [ "$stopped" = 1 ] && [ "$ACCOUNT_RECOVERED" = 2 ]; then
      # Publication can precede startup. The transaction-bound, proven-stopped
      # replacement becomes this retry's source, keeping the original draft.
      ACCOUNT_RECOVERED=1
      ACCOUNT_PRIOR_GEN=$(fm_meta_get "$META" spawn_gen)
      RELAUNCH_TX=
    fi
  fi
  if [ "$stopped" = 0 ]; then
    if [ "$ACCOUNT_RECOVERED" = 2 ]; then
      python3 "$SCRIPT_DIR/fm-claude-session.py" "${source_root:-$HOME/.claude}" "$RESUME_SESSION_ID" "$WT" >/dev/null || return 1
    else
      python3 "$SCRIPT_DIR/fm-claude-session.py" "${source_root:-$HOME/.claude}" "$RESUME_SESSION_ID" "$WT" idle >/dev/null || return 1
    fi
    composer=$(fm_backend_composer_state "$BACKEND" "$T" "$LABEL") || composer=unknown
  else
    composer=empty
  fi
  directory=$(account_draft_directory) || return 1
  if [ -z "$directory" ]; then
    [ "$composer" = empty ] || die "move waits for an empty composer or the lane's next relaunch; existing text is untouched"
  else
    case "$composer" in empty|pending) ;; *) die "Claude composer is not ready for an account move ($composer)" ;; esac
  fi
  # Require the shared transcript before stopping, not merely --resume argv.
  find "$HOME/.claude/projects" -name "$RESUME_SESSION_ID.jsonl" -type f -print -quit 2>/dev/null | grep -q . \
    || die "session $RESUME_SESSION_ID has no shared transcript; the session remains running"
  [ "$ACCOUNT_RECOVERED" != 2 ] || return 0
  if [ "$stopped" = 0 ]; then
    account_checkpoint_endpoint || die "could not checkpoint the source tmux socket and stable window id; the session remains running"
  fi
  if [ "$ACCOUNT_RECOVERED" = 1 ]; then
    [ "$composer" = empty ] || die "unfinished account move retains its draft at $ACCOUNT_BACKUP, but the source composer is not empty; nothing was stopped"
    return 0
  fi
  ACCOUNT_PRIOR_GEN=$(fm_meta_get "$META" spawn_gen)
  ACCOUNT_BACKUP="$STATE/$ID.composer.$(date +%s).${BASHPID:-$$}.$RANDOM.txt"
  if [ -n "$directory" ] && [ "$composer" = pending ]; then
    account_draft take || die "could not save the composer; any saved text is retained at $ACCOUNT_BACKUP"
  else
    (umask 077; set -C; : > "$ACCOUNT_BACKUP") || return 1
  fi
}

account_verify() {
  local elapsed=0 root=${TARGET_ACCOUNT_ROOT:-$HOME/.claude} expected actual
  # Identity is independent of turn status. Resume hooks can already have
  # started work; draft readiness is verified separately before restoration.
  while ! python3 "$SCRIPT_DIR/fm-claude-session.py" "$root" "$RESUME_SESSION_ID" "$WT" >/dev/null 2>&1; do
    awk -v e="$elapsed" -v t="$LAUNCH_WAIT" 'BEGIN{exit !(e < t)}' || die "resumed Claude session identity could not be verified; draft retained at $ACCOUNT_BACKUP"
    sleep "$POLL"
    elapsed=$(awk -v e="$elapsed" -v p="$POLL" 'BEGIN{print e+p}')
  done
  expected=$(fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" cswap list --json | jq -cer --argjson n "$ACCOUNT_NUMBER" '.accounts[] | select(.number == $n) | [.email, (.organizationUuid | if . == null then "" else . end)]') || return 1
  local -a clean=(env -i "HOME=$HOME" "PATH=$PATH" "USER=${USER:-$(id -un)}" "LOGNAME=${LOGNAME:-$(id -un)}")
  [ -z "$TARGET_ACCOUNT_ROOT" ] || clean+=("CLAUDE_CONFIG_DIR=$TARGET_ACCOUNT_ROOT")
  actual=$(fm_run_timed "$FM_WORKER_ACCOUNT_CHECK_SECONDS" "${clean[@]}" claude auth status --json | jq -cer 'select(.loggedIn == true and .authMethod == "claude.ai") | [.email, (.orgId | if . == null then "" else . end)]') || return 1
  [ "$actual" = "$expected" ] || die "resumed session's authenticated identity does not match cswap account $ACCOUNT_NUMBER; draft retained at $ACCOUNT_BACKUP"
  if [ -s "$ACCOUNT_BACKUP" ]; then
    # A retry after restoration must not clear or duplicate that draft. Read
    # existing text byte-exact; restore only into a proven empty composer.
    if [ "$(fm_backend_composer_state "$BACKEND" "$T" "$LABEL")" = empty ]; then
      account_draft restore || die "could not restore the composer; saved text retained at $ACCOUNT_BACKUP"
    fi
    account_draft read || die "could not verify restored composer; saved text retained at $ACCOUNT_BACKUP"
  else
    [ "$(fm_backend_composer_state "$BACKEND" "$T" "$LABEL")" = empty ] \
      || die "resumed composer is not empty; saved empty draft retained at $ACCOUNT_BACKUP"
  fi
}

# Only this home's locked task record is rebound; no other home's inventory
# or records are touched. A restore is not permission to replace a live agent.
ORCA_RESTORE_SHELL=
reconcile_orca_restore() {
  local candidate rc verdict worktree session
  [ "$BACKEND" = orca ] && [ -z "$ACCOUNT_NUMBER" ] || return 1
  # An ordinary relaunch may intentionally replace a live agent. Only a stale
  # endpoint needs restore reconciliation there; resume also handles a shell
  # that Orca has already rebound under the same handle.
  if [ "$RESUME" != 1 ]; then
    case "$(fm_backend_orca_terminal_status "$T")" in stale|exited) ;; *) return 1 ;; esac
  fi
  worktree=$(fm_meta_get "$META" orca_worktree_id)
  session=$(fm_meta_get "$META" agent_session_id)
  case "$HARNESS" in
    claude|codex) ;;
    *) reconcile_orca_vacant "$worktree" || true; return 1 ;;
  esac
  candidate=$(fm_backend_orca_restore_target "$worktree" "$WT" "$T" "$HARNESS" "$session"); rc=$?
  [ "$rc" != 3 ] || return 1
  if [ "$rc" != 0 ]; then
    reconcile_orca_vacant "$worktree" "$session" && return 1
    die "cannot identify exactly one connected restored pane for $ID in its recorded workspace; no terminal was opened or sent input"
  fi
  if [ "$candidate" != "$T" ]; then
    rewrite_task_terminal "$candidate" \
      || die "could not rebind $ID to its restored pane"
    T=$candidate
  fi
  verdict=$(fm_backend_orca_exact_agent_state "$candidate" "$HARNESS" "$session") || true
  case "$verdict" in
    alive) ;;
    empty)
      # The recorded pane itself is present: no vacant-pane admission here.
      fm_backend_orca_restore_shell "$candidate" "$worktree" "$WT" "$HARNESS" \
        || die "restored pane for $ID is not a proven plain shell; no agent was resumed"
      ORCA_RESTORE_SHELL=$candidate
      ;;
    *) die "restored pane for $ID has an unverified or different live session; refusing to start another copy" ;;
  esac
  [ "$verdict" = alive ] && [ "$RESUME" = 1 ] || return 1
  echo "already-resumed $ID harness=$HARNESS session=$session endpoint=$T"
  return 0
}

# reconcile_orca_vacant <worktree-id> [session]: the recorded terminal is gone
# and Orca restored the seat's tab under a new handle with no agent in it
# (fm_backend_orca_vacant_restore owns that proof). With a recorded session,
# no live process anywhere may still run it. Rebinds the record to that pane
# and marks it for launch in place, keeping its sidebar slot.
reconcile_orca_vacant() {
  local handle pids
  handle=$(fm_backend_orca_vacant_restore "$1" "$WT" "$T" "$(fm_meta_get "$META" window)") || return 1
  # Only a pane under a new handle; a present recorded terminal keeps the refusal.
  [ "$handle" != "$T" ] || return 1
  if [ -n "${2:-}" ]; then
    pids=$(python3 "$SCRIPT_DIR/fm-orca-agent-check.py" session-census "$HARNESS" "$2" "$WT" 2>/dev/null) || return 1
    [ -z "$pids" ] || return 1
  fi
  rewrite_task_terminal "$handle" || die "could not rebind $ID to its restored pane"
  T=$handle
  ORCA_RESTORE_SHELL=$handle
}

# move_session_census <allowed> <when>: refuse a backend move while more than
# <allowed> live processes on this host run the recorded session.
move_session_census() {
  local pids count
  pids=$(python3 "$SCRIPT_DIR/fm-orca-agent-check.py" session-census "$HARNESS" "$RESUME_SESSION_ID" "$WT" 2>&1) \
    || die "cannot move $ID: ${pids#error: }; refusing rather than risking a second live copy of session $RESUME_SESSION_ID"
  count=$(printf '%s\n' "$pids" | grep -c '[0-9]' || true)
  [ "$count" -le "$1" ] \
    || die "session $RESUME_SESSION_ID of $ID runs in $count live processes ($(printf '%s' "$pids" | tr '\n' ' ')) $2; refusing to start a second live copy on $MOVE_BACKEND"
}

# --- Orca live secondmate replace-before-exit helpers -----------------------

# Snapshot prior sidecars, harness wiring, and the old terminal's root process
# identity before opening the replacement terminal, so a failed replacement
# restores the old seat byte-exact and post-confirmation exit proves the old
# terminal dead even after fm-spawn overwrote state/<id>.orca-process.json.
orca_replace_snapshot_file() {  # <abs-path>
  local path=$1 idx
  [ -n "$path" ] || return 0
  if [ -f "$ORCA_REPLACE_PRIOR_DIR/manifest.tsv" ] \
    && awk -F'\t' -v p="$path" '$3 == p { found = 1 } END { exit !found }' "$ORCA_REPLACE_PRIOR_DIR/manifest.tsv"; then
    return 0
  fi
  ORCA_REPLACE_SNAP_IDX=$((ORCA_REPLACE_SNAP_IDX + 1))
  idx=$ORCA_REPLACE_SNAP_IDX
  if [ -f "$path" ] && [ ! -L "$path" ]; then
    cp -p "$path" "$ORCA_REPLACE_PRIOR_DIR/file.$idx" || return 1
    printf '%s\t1\t%s\n' "$idx" "$path" >> "$ORCA_REPLACE_PRIOR_DIR/manifest.tsv" || return 1
  elif [ ! -e "$path" ] && [ ! -L "$path" ]; then
    printf '%s\t0\t%s\n' "$idx" "$path" >> "$ORCA_REPLACE_PRIOR_DIR/manifest.tsv" || return 1
  fi
}

orca_replace_file_sha256() {  # <path>
  python3 -c 'import hashlib, pathlib, sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())' "$1" 2>/dev/null
}

orca_replace_snapshot_prior() {
  local p token_path token auth_path
  ORCA_REPLACE_PRIOR_DIR="$JOURNAL.orca-replace-prior"
  ORCA_REPLACE_SNAP_IDX=0
  ORCA_REPLACE_META_PRIOR_SHA256=$(orca_replace_file_sha256 "$META_PRIOR") \
    || die "could not digest prior task record $META_PRIOR before launching replacement for $ID"
  rm -rf -- "$ORCA_REPLACE_PRIOR_DIR" 2>/dev/null || true
  (umask 077 && mkdir -p "$ORCA_REPLACE_PRIOR_DIR/home-lock") \
    || die "could not create replacement rollback snapshot directory for $ID"
  : > "$ORCA_REPLACE_PRIOR_DIR/manifest.tsv" \
    || die "could not initialize replacement rollback manifest for $ID"
  for p in "$STATE/$ID.orca-process.json" "$STATE/$ID.orca-shell.json" \
    "$STATE/$ID.busy-gen" "$STATE/$ID.busy-state" "$STATE/$ID.launch-readback.json"; do
    orca_replace_snapshot_file "$p" \
      || die "could not preserve $p before launching replacement for $ID"
  done
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    orca_replace_snapshot_file "$p" \
      || die "could not preserve harness wiring $p before launching replacement for $ID"
  done <<EOF
$(fm_control_harness_wiring_paths "$PRIOR_HARNESS" "$WT" "$STATE" "$ID" "$KIND")
$(fm_control_harness_wiring_paths "$TARGET_HARNESS" "$WT" "$STATE" "$ID" "$KIND")
EOF
  token_path=$(fm_control_harness_turnend_token_path "$PRIOR_HARNESS" "$STATE" "$ID") || token_path=
  if [ -n "$token_path" ] && [ -f "$token_path" ]; then
    IFS= read -r token < "$token_path" || token=
    auth_path=$(fm_control_harness_turnend_auth_path "$PRIOR_HARNESS" "$token") || auth_path=
    [ -z "$auth_path" ] || orca_replace_snapshot_file "$auth_path" || true
  fi
  ORCA_REPLACE_OLD_PROCESS_RECORD=
  if [ -f "$STATE/$ID.orca-process.json" ] \
    && python3 "$SCRIPT_DIR/fm-orca-agent-check.py" root-fields "$STATE/$ID.orca-process.json" "$ORCA_REPLACE_OLD_T" >/dev/null 2>&1; then
    cp -p "$STATE/$ID.orca-process.json" "$ORCA_REPLACE_PRIOR_DIR/old-orca-process.json" \
      || die "could not copy prior Orca process record for $ID"
    ORCA_REPLACE_OLD_PROCESS_RECORD="$ORCA_REPLACE_PRIOR_DIR/old-orca-process.json"
  elif FM_BACKEND_ORCA_FIRST_TERMINAL_WAIT_S=0 python3 "$SCRIPT_DIR/fm-orca-agent-check.py" \
    handle-root "$ORCA_REPLACE_PRIOR_DIR/old-orca-process.json" "$ORCA_REPLACE_OLD_T" "$WT" >/dev/null 2>&1; then
    ORCA_REPLACE_OLD_PROCESS_RECORD="$ORCA_REPLACE_PRIOR_DIR/old-orca-process.json"
  fi
  ORCA_REPLACE_OLD_SHELL_RECORD=
  if [ -f "$STATE/$ID.orca-shell.json" ]; then
    cp -p "$STATE/$ID.orca-shell.json" "$ORCA_REPLACE_PRIOR_DIR/old-orca-shell.json" \
      || die "could not copy prior Orca shell record for $ID"
    ORCA_REPLACE_OLD_SHELL_RECORD="$ORCA_REPLACE_PRIOR_DIR/old-orca-shell.json"
  fi
}

# Mint a cooperative lock receipt on the secondmate home BEFORE launching the
# replacement so the replacement passes fm-lock.sh while the old seat is still
# alive, while fencing the old seat out of re-acquiring the lock.
orca_replace_mint_home_lock() {
  local home_state="$WT/state" f recorded identity cur_receipt receipt
  if [ -e "$home_state/.helm" ] || [ -L "$home_state/.helm" ]; then
    die "secondmate $ID's home $WT is helm-managed; refusing Orca live replacement before helm release"
  fi
  for f in .lock .lock-session .lock-receipt .lock-released; do
    if [ -f "$home_state/$f" ] && [ ! -L "$home_state/$f" ]; then
      cp -p "$home_state/$f" "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f" \
        || die "could not snapshot $home_state/$f before launching replacement for $ID"
      printf '1' > "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f.present"
    elif [ ! -e "$home_state/$f" ] && [ ! -L "$home_state/$f" ]; then
      printf '0' > "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f.present"
    else
      die "secondmate $ID's lock path $home_state/$f is not a regular file; refusing replacement"
    fi
  done
  if [ ! -e "$home_state/.lock" ] && [ ! -L "$home_state/.lock" ]; then
    receipt=$(FM_HOME="$WT" FM_STATE_OVERRIDE="$home_state" FM_LOCK_HOLDER="$ID" \
      "$SCRIPT_DIR/fm-lock.sh" reserve --absent-only 2>/dev/null) \
      || die "could not reserve secondmate $ID's session lock for replacement"
  else
    recorded=$(cat "$home_state/.lock" 2>/dev/null) || recorded=
    if [ "$recorded" != "holder:$ID" ]; then
      die "secondmate $ID's session lock at $home_state/.lock is held by '${recorded:-unknown}', not holder:$ID; refusing replacement"
    fi
    if [ ! -e "$home_state/.lock-receipt" ] && [ ! -L "$home_state/.lock-receipt" ]; then
      identity=$(python3 - "$home_state/.lock" <<'PY'
import os, sys
s = os.lstat(sys.argv[1])
print(f"{s.st_dev}:{s.st_ino}:{s.st_ctime_ns}:{s.st_mtime_ns}:{s.st_size}")
PY
) || die "could not stat secondmate $ID's session lock at $home_state/.lock"
      receipt=$(FM_HOME="$WT" FM_STATE_OVERRIDE="$home_state" FM_LOCK_HOLDER="$ID" \
        "$SCRIPT_DIR/fm-lock.sh" handoff-legacy --expect-file "$identity" 2>/dev/null) \
        || die "could not hand off secondmate $ID's legacy session lock for replacement"
    else
      cur_receipt=$(cat "$home_state/.lock-receipt" 2>/dev/null) || cur_receipt=
      if [[ ! "$cur_receipt" =~ ^v1:[0-9a-f]{32}$ ]]; then
        die "secondmate $ID's session lock receipt at $home_state/.lock-receipt is malformed; refusing replacement"
      fi
      receipt=$(FM_HOME="$WT" FM_STATE_OVERRIDE="$home_state" FM_LOCK_HOLDER="$ID" \
        FM_LOCK_RECEIPT="$cur_receipt" "$SCRIPT_DIR/fm-lock.sh" handoff-receipt 2>/dev/null) \
        || die "could not rotate secondmate $ID's session lock receipt for replacement"
    fi
  fi
  if [[ ! "$receipt" =~ ^v1:[0-9a-f]{32}$ ]]; then
    die "secondmate $ID's lock handoff did not return a valid receipt"
  fi
  ORCA_REPLACE_LOCK_RECEIPT=$receipt
  ORCA_REPLACE_LOCK_MINTED=1
}

orca_replace_restore_new_context() {  # <new-proc-rec> <new-shell-rec>
  T=$ORCA_REPLACE_NEW_T
  HARNESS=$(fm_control_harness_family "$TARGET_HARNESS" 2>/dev/null || printf '%s' "$TARGET_HARNESS")
  # shellcheck disable=SC2034 # Consumed by the sourced composer classifier.
  FM_COMPOSER_HARNESS=$HARNESS
  export FM_BACKEND_ORCA_PROCESS_RECORD=$1
  FM_BACKEND_ORCA_SHELL_RECORD=$2
  FM_BACKEND_ORCA_EXACT_HANDLE_ONLY=0
  BUSY_VERDICT_ORCA_NATIVE_ONLY=0
  RETIRE_BUSY_SKIP=0
}

orca_replace_restore_prior() {
  local failed_new_h='' idx present path home_state="$WT/state" claim_lock f meta_lock tmp_meta restore_ok=1
  if [ "$RELAUNCH_MISMATCH_LIVE" != 1 ]; then
    if [ -n "$ORCA_REPLACE_NEW_T" ] && [ "$ORCA_REPLACE_NEW_T" != "$ORCA_REPLACE_OLD_T" ]; then
      failed_new_h=$ORCA_REPLACE_NEW_T
    elif [ -f "$STATE/$ID.orca-process.json" ]; then
      failed_new_h=$(python3 - "$STATE/$ID.orca-process.json" <<'PY' 2>/dev/null || true
import json, pathlib, sys
d = json.loads(pathlib.Path(sys.argv[1]).read_text())
h = d.get('handle', '')
if isinstance(h, str):
    print(h)
PY
)
      [ "$failed_new_h" != "$ORCA_REPLACE_OLD_T" ] || failed_new_h=
    fi
    if [ -n "$failed_new_h" ] && [ -n "$ORCA_REPLACE_OLD_WORKTREE_ID" ]; then
      fm_backend_orca_close_replaced_terminal "$failed_new_h" "$ORCA_REPLACE_OLD_WORKTREE_ID" "$WT" "$ORCA_REPLACE_OLD_T" >/dev/null 2>&1 || true
    fi
  fi
  if [ -n "$META_PRIOR" ]; then
    local restored_sha=''
    if [ ! -f "$META_PRIOR" ] || [ ! -r "$META_PRIOR" ]; then
      echo "error: rollback failed to read prior task record $META_PRIOR" >&2
      restore_ok=0
    elif [[ ! "$ORCA_REPLACE_META_PRIOR_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
      echo "error: rollback missing recorded digest for prior task record $META_PRIOR" >&2
      restore_ok=0
    else
      if ! declare -F fm_backlog_atomic_transition >/dev/null 2>&1; then
        # shellcheck source=bin/fm-tasks-axi-lib.sh
        . "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
        # shellcheck source=bin/fm-backlog-transition-lib.sh
        . "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
      fi
      if meta_lock=$(fm_meta_lock_path "$META" 2>/dev/null); then
        if fm_lock_acquire_wait "$meta_lock"; then
          if tmp_meta=$(mktemp "$STATE/.$ID.meta.restore.XXXXXX" 2>/dev/null); then
            if ! cp -p "$META_PRIOR" "$tmp_meta" 2>/dev/null; then
              rm -f -- "$tmp_meta" 2>/dev/null || true
              echo "error: rollback failed to copy prior task record $META_PRIOR" >&2
              restore_ok=0
            elif ! restored_sha=$(orca_replace_file_sha256 "$tmp_meta") \
              || [ "$restored_sha" != "$ORCA_REPLACE_META_PRIOR_SHA256" ]; then
              rm -f -- "$tmp_meta" 2>/dev/null || true
              echo "error: rollback refused to restore $META because $META_PRIOR failed SHA-256 verification" >&2
              restore_ok=0
            elif ! fm_backlog_atomic_transition publish "$tmp_meta" "$META" "task record" "$STATE" >/dev/null 2>&1; then
              rm -f -- "$tmp_meta" 2>/dev/null || true
              echo "error: rollback failed to restore task record $META from $META_PRIOR" >&2
              restore_ok=0
            fi
          else
            echo "error: rollback failed to allocate temp file to restore $META" >&2
            restore_ok=0
          fi
          fm_lock_release "$meta_lock" || true
        else
          echo "error: rollback failed to acquire lock $meta_lock for $META" >&2
          restore_ok=0
        fi
      else
        echo "error: rollback failed to resolve lock path for $META" >&2
        restore_ok=0
      fi
    fi
  fi
  if [ -n "$ORCA_REPLACE_PRIOR_DIR" ]; then
    if [ ! -f "$ORCA_REPLACE_PRIOR_DIR/manifest.tsv" ] || [ ! -r "$ORCA_REPLACE_PRIOR_DIR/manifest.tsv" ]; then
      echo "error: rollback failed to read prior artifact manifest $ORCA_REPLACE_PRIOR_DIR/manifest.tsv" >&2
      restore_ok=0
    elif ! {
      local mline extra
      while IFS= read -r mline || [ -n "$mline" ]; do
        case "$mline" in
          *$'\t'*$'\t'*) ;;
          *)
            echo "error: rollback encountered truncated or malformed manifest line in $ORCA_REPLACE_PRIOR_DIR/manifest.tsv" >&2
            restore_ok=0
            continue
            ;;
        esac
        IFS=$'\t' read -r idx present path extra <<<"$mline"
        if [[ ! "$idx" =~ ^[0-9]+$ ]] || [ -z "$path" ] || [ -n "${extra:-}" ]; then
          echo "error: rollback encountered malformed manifest entry in $ORCA_REPLACE_PRIOR_DIR/manifest.tsv" >&2
          restore_ok=0
          continue
        fi
        if [ "$present" = 1 ]; then
          if [ ! -f "$ORCA_REPLACE_PRIOR_DIR/file.$idx" ] \
            || [ ! -r "$ORCA_REPLACE_PRIOR_DIR/file.$idx" ] \
            || ! mkdir -p "$(dirname "$path")" 2>/dev/null \
            || ! cp -p "$ORCA_REPLACE_PRIOR_DIR/file.$idx" "$path" 2>/dev/null; then
            echo "error: rollback failed to restore $path from $ORCA_REPLACE_PRIOR_DIR/file.$idx" >&2
            restore_ok=0
          fi
        elif [ "$present" = 0 ]; then
          if [ -e "$path" ] || [ -L "$path" ]; then
            if ! rm -f -- "$path" 2>/dev/null; then
              echo "error: rollback failed to remove newly created $path" >&2
              restore_ok=0
            fi
          fi
        else
          echo "error: rollback encountered malformed manifest entry for $path" >&2
          restore_ok=0
        fi
      done
    } < "$ORCA_REPLACE_PRIOR_DIR/manifest.tsv"; then
      echo "error: rollback failed while reading $ORCA_REPLACE_PRIOR_DIR/manifest.tsv" >&2
      restore_ok=0
    fi
  fi
  if [ "$ORCA_REPLACE_LOCK_MINTED" = 1 ]; then
    if [ -z "$ORCA_REPLACE_PRIOR_DIR" ] || [ ! -d "$ORCA_REPLACE_PRIOR_DIR/home-lock" ] || [ ! -r "$ORCA_REPLACE_PRIOR_DIR/home-lock" ]; then
      echo "error: rollback missing home-lock snapshot under ${ORCA_REPLACE_PRIOR_DIR:-unset}/home-lock" >&2
      restore_ok=0
    else
      claim_lock="$home_state/.lock.acquire"
      if fm_lock_acquire_wait "$claim_lock"; then
        local lock_restore_ok=1
        for f in .lock-receipt .lock-session .lock-released .lock; do
          if [ ! -f "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f.present" ] || [ ! -r "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f.present" ]; then
            echo "error: rollback missing presence marker for $home_state/$f" >&2
            lock_restore_ok=0
            continue
          fi
          present=$(cat "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f.present" 2>/dev/null) || {
            echo "error: rollback failed to read presence marker for $home_state/$f" >&2
            lock_restore_ok=0
            continue
          }
          if [ "$present" = 1 ]; then
            if [ ! -f "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f" ] \
              || [ ! -r "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f" ] \
              || ! cp -p "$ORCA_REPLACE_PRIOR_DIR/home-lock/$f" "$home_state/$f" 2>/dev/null; then
              echo "error: rollback failed to restore $home_state/$f" >&2
              lock_restore_ok=0
            fi
          elif [ "$present" = 0 ]; then
            if [ -e "$home_state/$f" ] || [ -L "$home_state/$f" ]; then
              if ! rm -f -- "$home_state/$f" 2>/dev/null; then
                echo "error: rollback failed to remove uncommitted $home_state/$f" >&2
                lock_restore_ok=0
              fi
            fi
          else
            echo "error: rollback encountered malformed presence marker for $home_state/$f" >&2
            lock_restore_ok=0
          fi
        done
        fm_lock_release "$claim_lock" || true
        if [ "$lock_restore_ok" = 1 ]; then
          ORCA_REPLACE_LOCK_MINTED=0
        else
          restore_ok=0
        fi
      else
        echo "error: rollback failed to acquire home-lock mutex $claim_lock" >&2
        restore_ok=0
      fi
    fi
  fi
  T=$ORCA_REPLACE_OLD_T
  HARNESS=$ORCA_REPLACE_OLD_HARNESS
  OPENCODE_MAJOR=$ORCA_REPLACE_OLD_OPENCODE_MAJOR
  FM_COMPOSER_HARNESS=$ORCA_REPLACE_OLD_HARNESS
  export FM_BACKEND_ORCA_PROCESS_RECORD="$STATE/$ID.orca-process.json"
  FM_BACKEND_ORCA_SHELL_RECORD="$STATE/$ID.orca-shell.json"
  FM_BACKEND_ORCA_EXACT_HANDLE_ONLY=0
  BUSY_VERDICT_ORCA_NATIVE_ONLY=0
  RETIRE_BUSY_SKIP=0
  if [ "$restore_ok" = 1 ]; then
    [ -z "$ORCA_REPLACE_PRIOR_DIR" ] || rm -rf -- "$ORCA_REPLACE_PRIOR_DIR" 2>/dev/null || true
    return 0
  fi
  return 1
}

do_relaunch() {
  local exit_result state note_line elapsed old_initial_state new_proc_rec new_shell_rec
  local RELAUNCH_BG_FIELD=
  local -a spawn_args

  require_state_verified_backend relaunch
  fm_control_backend_relaunch_supported "$BACKEND" \
    || die "task $ID runs on the $BACKEND backend, where a thread keeps its conversation and a new turn or provider change continues the same agent, so no fresh replacement can be launched into its endpoint; 'interrupt' ends its turn, and a fresh task needs a teardown and a new dispatch"
  [ -z "$ACCOUNT_NUMBER" ] || account_retry_target_preflight
  resolve_relaunch_profile
  [ "$RESUME" = 0 ] || resume_preflight
  if [ -n "$MOVE_BACKEND" ]; then
    # At most the seat's own agent may run the session before it stops.
    move_session_census 1 "before the seat's own agent stops"
    MOVE_FROM="$BACKEND:$T"
  else
    reconcile_orca_restore && return 0
  fi

  case "$KIND" in
    ship|scout)
      if [ "$RESUME" = 1 ]; then
        # The resumed session already holds its instructions and
        # conversation, so they are neither required nor rewritten.
        RELAUNCH_BRIEF=
      else
        RELAUNCH_BRIEF="$DATA/$ID/brief.md"
        [ -f "$RELAUNCH_BRIEF" ] \
          || die "task $ID has no instructions at $RELAUNCH_BRIEF; refusing to relaunch a worker with nothing to work from"
        [ "$NOTE_SET" = 1 ] && [ -n "$NOTE" ] \
          || die "relaunch of a $KIND task requires --note (or --note-file): the replacement worker inherits the local copy but none of the conversation, so it must be told what happened"
      fi
      ;;
    secondmate)
      # The charter in the secondmate's own home is its instruction source and
      # stays untouched.
      RELAUNCH_BRIEF=
      ;;
    *)
      die "task $ID records kind '$KIND', which has no defined relaunch shape"
      ;;
  esac

  if [ -n "$NOTE" ]; then
    note_line="note_file=$NOTE_FILE"
  else
    note_line="note=none"
  fi
  safe_checkpoint
  spawn_args=("$ID" --relaunch --harness "$TARGET_HARNESS")
  [ -z "$MOVE_BACKEND" ] || spawn_args+=(--backend "$MOVE_BACKEND")
  [ "$TARGET_MODEL" = default ] || spawn_args+=(--model "$TARGET_MODEL")
  [ "$TARGET_EFFORT" = default ] || spawn_args+=(--effort "$TARGET_EFFORT")
  if [ "$KIND" = secondmate ]; then
    # Use the launch owner's actual resolver, including the mate's omp profile
    # catalog, before any stop. The launch rechecks after exit under its locks.
    FM_CONTROL_LOCK_OWNER="$CONTROL_LOCK_DELEGATED" FM_CONTROL_ORCA_RESTORE="$ORCA_RESTORE_SHELL" FM_CONTROL_ACCOUNT="${ACCOUNT_NUMBER:+cswap:$ACCOUNT_NUMBER}" \
      "$SCRIPT_DIR/fm-spawn.sh" "${spawn_args[@]}" --preflight-secondmate >/dev/null \
      || die "replacement preflight for secondmate $ID failed; its agent was not stopped"
  fi
  if [ -n "$ACCOUNT_NUMBER" ]; then
    account_preflight
    if [ "$ACCOUNT_RECOVERED" = 2 ]; then
      account_verify
      journal_write complete "${CHECKPOINT_LINES[@]}" "resume_session=$RESUME_SESSION_ID" "exit_result=previously-stopped" \
        || die "account postconditions passed but transaction completion could not be persisted; retry the same account to reconcile $JOURNAL"
      echo "account-moved $ID account=cswap:$ACCOUNT_NUMBER session=$RESUME_SESSION_ID composer_backup=$ACCOUNT_BACKUP"
      return 0
    fi
  fi
  # bin/fm-spawn.sh rechecks Mac placement only after this agent stops, so a
  # refused replacement would leave the task with no worker; refuse here first.
  if [ "$KIND" != secondmate ] && [ -f "$DATA/$ID/brief.md" ] && [ "$(uname -s)" = Darwin ]; then
    placement_args=(--project "$(fm_meta_get "$META" project)" --task "$ID" --home "$FM_HOME"
      --mac-reason "$(fm_meta_get "$META" mac_reason)" --recorded-reason --log "$STATE/mac-placement.log")
    read -r -a placement_tools <<< "$(fm_meta_get "$META" needs_tools)"
    for needs_tool in ${placement_tools[@]+"${placement_tools[@]}"}; do
      placement_args+=(--needs-tool "$needs_tool")
    done
    python3 "$SCRIPT_DIR/fm-dell-first.py" "${placement_args[@]}" >/dev/null \
      || die "worker placement refused the replacement for $ID; its agent was not stopped"
  fi
  cp -p "$META" "$META_PRIOR" || die "could not preserve task $ID's durable record before relaunching"
  RELAUNCH_ACTIVE=1
  journal_write checkpoint "${CHECKPOINT_LINES[@]}" "$note_line"

  record_note
  if [ "$RESUME" = 1 ]; then
    if [ -z "$ACCOUNT_NUMBER" ]; then write_resume_prompt; else : > "$RESUME_PROMPT"; fi
    note_line="$note_line"$'\n'"resume_session=$RESUME_SESSION_ID"
    [ -z "$MOVE_FROM" ] || note_line="$note_line"$'\n'"move_from=$MOVE_FROM"
  fi
  journal_write noted "${CHECKPOINT_LINES[@]}" "$note_line"

  ORCA_REPLACE_LIVE=0
  ORCA_CLOSE_EXITED_OLD=0
  ORCA_REPLACE_OLD_T=$T
  ORCA_REPLACE_OLD_WORKTREE_ID=
  ORCA_REPLACE_OLD_HARNESS=$HARNESS
  ORCA_REPLACE_OLD_OPENCODE_MAJOR=$OPENCODE_MAJOR
  ORCA_REPLACE_NEW_T=
  ORCA_REPLACE_LOCK_RECEIPT=
  ORCA_REPLACE_LOCK_MINTED=0
  if [ "$BACKEND" = orca ] && [ "$KIND" = secondmate ] && [ "$RESUME" = 0 ] \
    && [ -z "$MOVE_BACKEND" ] && [ -z "$ACCOUNT_NUMBER" ] && [ -z "$ORCA_RESTORE_SHELL" ]; then
    ORCA_REPLACE_OLD_WORKTREE_ID=$(fm_meta_get "$META" orca_worktree_id)
    old_initial_state=$(agent_state)
    if [ "$old_initial_state" = alive ]; then
      ORCA_REPLACE_LIVE=1
    elif [ "$old_initial_state" = missing ]; then
      ORCA_CLOSE_EXITED_OLD=1
    fi
  fi

  if [ "$ORCA_REPLACE_LIVE" = 1 ]; then
    # Live Orca secondmate restart: launch and prove the replacement in the
    # same Orca workspace FIRST (keeping its sidebar slot), then exit and close
    # ONLY the superseded terminal. A failed replacement leaves the old seat
    # alive and untouched.
    orca_replace_snapshot_prior
    orca_replace_mint_home_lock
    RELAUNCH_TX="${BASHPID:-$$}.$(date -u +%Y%m%dT%H%M%SZ).$RANDOM"
    journal_write replacing "${CHECKPOINT_LINES[@]}" "$note_line" "old_endpoint=$ORCA_REPLACE_OLD_T"
    if FM_CONTROL_LOCK_OWNER="$CONTROL_LOCK_DELEGATED" \
        FM_CONTROL_ORCA_REPLACE_LIVE=1 \
        FM_CONTROL_SECONDMATE_LOCK_RECEIPT="$ORCA_REPLACE_LOCK_RECEIPT" \
        FM_CONTROL_RELAUNCH_TX="$RELAUNCH_TX" \
        "$SCRIPT_DIR/fm-spawn.sh" "${spawn_args[@]}" >/dev/null; then
      RELAUNCH_META_PUBLISHED=1
      if fm_backend_validate_task_endpoint "$META" "$ID" >/dev/null \
         && [ -n "$FM_BACKEND_VALIDATED_TARGET" ]; then
        T=$FM_BACKEND_VALIDATED_TARGET
        BACKEND=$FM_BACKEND_VALIDATED_BACKEND
        ORCA_REPLACE_NEW_T=$T
      else
        die "the replacement agent for $ID was launched, but task $ID's republished record no longer passes endpoint validation; restoring prior seat $ORCA_REPLACE_OLD_T"
      fi
      [ "$ORCA_REPLACE_NEW_T" != "$ORCA_REPLACE_OLD_T" ] \
        || die "the replacement for $ID reused old Orca terminal $ORCA_REPLACE_OLD_T instead of opening a fresh replacement terminal"
    else
      spawn_result=$?
      [ "$(fm_meta_get "$META" control_relaunch_tx)" != "$RELAUNCH_TX" ] \
        || RELAUNCH_META_PUBLISHED=1
      if [ "$spawn_result" -eq 76 ] && [ "$RELAUNCH_META_PUBLISHED" = 1 ]; then
        RELAUNCH_MISMATCH_LIVE=1
        if fm_backend_validate_task_endpoint "$META" "$ID" >/dev/null \
           && [ -n "$FM_BACKEND_VALIDATED_TARGET" ] \
           && [ "$FM_BACKEND_VALIDATED_TARGET" != "$ORCA_REPLACE_OLD_T" ]; then
          T=$FM_BACKEND_VALIDATED_TARGET
          BACKEND=$FM_BACKEND_VALIDATED_BACKEND
          ORCA_REPLACE_NEW_T=$T
          HARNESS=$(fm_control_harness_family "$TARGET_HARNESS") || exit 1
          # shellcheck disable=SC2034 # Consumed by the sourced composer classifier.
          FM_COMPOSER_HARNESS=$HARNESS
          if (RETIRE_BUSY_SKIP=1 BUSY_VERDICT_ORCA_NATIVE_ONLY=1 FM_BACKEND_ORCA_EXACT_HANDLE_ONLY=1 do_exit >/dev/null); then
            RELAUNCH_MISMATCH_LIVE=0
            printf '%s\n' "$(status_stamp_line "$(fm_control_launch_mismatch_line stopped)")" >>"$STATE/$ID.status"
          else
            die "the mismatched replacement for $ID could not be proven stopped on $ORCA_REPLACE_NEW_T"
          fi
        else
          die "mismatched replacement endpoint could not be validated; inspect $META"
        fi
      fi
      die "the replacement agent for $ID could not be launched on $TARGET_HARNESS"
    fi

    # Prove the replacement is alive on its EXACT handle (never fooled by the
    # still-running old seat in the same workspace folder).
    state=$(FM_BACKEND_ORCA_EXACT_HANDLE_ONLY=1 wait_agent_state "$LAUNCH_WAIT" alive) || {
      die "the replacement agent for $ID did not come up on $ORCA_REPLACE_NEW_T within ${LAUNCH_WAIT}s (endpoint reads '$state')"
    }
    case "$TARGET_HARNESS" in
      claude|codex)
        elapsed=0
        while ! fm_backend_orca_exact_agent_state "$ORCA_REPLACE_NEW_T" "$TARGET_HARNESS" "$(fm_meta_get "$META" agent_session_id)" >/dev/null; do
          awk -v e="$elapsed" -v t="$LAUNCH_WAIT" 'BEGIN{exit !(e < t)}' \
            || die "replacement for $ID has no live agent on its exact handle/session ($ORCA_REPLACE_NEW_T)"
          sleep "$POLL"
          elapsed=$(awk -v e="$elapsed" -v p="$POLL" 'BEGIN{print e + p}')
        done
        ;;
    esac
    RELAUNCH_AGENT_CONFIRMED=1

    # Replacement is proven running; now exit and close ONLY the superseded terminal.
    journal_write retiring-old "${CHECKPOINT_LINES[@]}" "$note_line" \
      "old_endpoint=$ORCA_REPLACE_OLD_T" "new_endpoint=$ORCA_REPLACE_NEW_T"
    new_proc_rec=${FM_BACKEND_ORCA_PROCESS_RECORD:-}
    new_shell_rec=${FM_BACKEND_ORCA_SHELL_RECORD:-}
    T=$ORCA_REPLACE_OLD_T
    HARNESS=$ORCA_REPLACE_OLD_HARNESS
    OPENCODE_MAJOR=$ORCA_REPLACE_OLD_OPENCODE_MAJOR
    FM_COMPOSER_HARNESS=$ORCA_REPLACE_OLD_HARNESS
    export FM_BACKEND_ORCA_PROCESS_RECORD=$ORCA_REPLACE_OLD_PROCESS_RECORD
    FM_BACKEND_ORCA_SHELL_RECORD=$ORCA_REPLACE_OLD_SHELL_RECORD
    FM_BACKEND_ORCA_EXACT_HANDLE_ONLY=1
    BUSY_VERDICT_ORCA_NATIVE_ONLY=1
    RETIRE_BUSY_SKIP=1
    if ! exit_result=$(do_exit); then
      orca_replace_restore_new_context "$new_proc_rec" "$new_shell_rec"
      die "replacement for $ID is running on $ORCA_REPLACE_NEW_T, but superseded terminal $ORCA_REPLACE_OLD_T could not be exited cleanly; inspect and close $ORCA_REPLACE_OLD_T"
    fi
    split_exit_result "$exit_result"
    exit_result=$EXIT_KIND
    RELAUNCH_BG_FIELD=$EXIT_BG_FIELD
    if ! fm_backend_orca_close_replaced_terminal "$ORCA_REPLACE_OLD_T" "$ORCA_REPLACE_OLD_WORKTREE_ID" "$WT" "$ORCA_REPLACE_NEW_T"; then
      orca_replace_restore_new_context "$new_proc_rec" "$new_shell_rec"
      die "replacement for $ID is running on $ORCA_REPLACE_NEW_T and superseded agent in $ORCA_REPLACE_OLD_T stopped, but $ORCA_REPLACE_OLD_T could not be closed cleanly; inspect and close $ORCA_REPLACE_OLD_T"
    fi
    orca_replace_restore_new_context "$new_proc_rec" "$new_shell_rec"
    rm -rf -- "$ORCA_REPLACE_PRIOR_DIR" 2>/dev/null || true
    RELAUNCH_POSTCONDITIONS_CONFIRMED=1

    journal_write complete "${CHECKPOINT_LINES[@]}" "$note_line" \
      "exit_result=$exit_result" "old_endpoint=$ORCA_REPLACE_OLD_T" "new_endpoint=$ORCA_REPLACE_NEW_T"
    RELAUNCH_ACTIVE=0
    echo "relaunched $ID harness=$TARGET_HARNESS from=$PRIOR_RECORDED_HARNESS model=$TARGET_MODEL effort=$TARGET_EFFORT backend=$BACKEND endpoint=$T worktree=$WT$RELAUNCH_BG_FIELD"
    return 0
  fi

  journal_write stopping "${CHECKPOINT_LINES[@]}" "$note_line"
  # Propagate the stop refusal explicitly: never let a later journal write
  # turn a failed stop into a successful replacement transaction.
  if [ -n "$ORCA_RESTORE_SHELL" ]; then
    # No agent needs exiting, but restored-shell launch still requires the
    # backend's input-state admission; a retained pane blocks replacement.
    fm_backend_orca_restore_shell "$T" "$(fm_meta_get "$META" orca_worktree_id)" "$WT" "$HARNESS" "$(fm_meta_get "$META" window)" \
      || die "restored shell changed before resume; nothing was launched"
    exit_result=restored-shell
  else
    exit_result=$(do_exit) || exit $?
    split_exit_result "$exit_result"
    exit_result=$EXIT_KIND
    RELAUNCH_BG_FIELD=$EXIT_BG_FIELD
  fi
  journal_write exited "${CHECKPOINT_LINES[@]}" "$note_line" "exit_result=$exit_result"
  # The seat's own agent is proven stopped, so any copy still running is a
  # second one; the record still names the fallback endpoint.
  [ -z "$MOVE_BACKEND" ] || move_session_census 0 "after the seat's own agent stopped"

  # The launch owner (fm-spawn --relaunch) clears the previous incarnation's
  # per-task harness wiring before arming the new one, so nothing to do here.
  RELAUNCH_TX="${BASHPID:-$$}.$(date -u +%Y%m%dT%H%M%SZ).$RANDOM"
  journal_write launching "${CHECKPOINT_LINES[@]}" "$note_line"
  [ "$RESUME" = 0 ] || spawn_args+=(--resume-session "$RESUME_PROMPT")
  if FM_CONTROL_LOCK_OWNER="$CONTROL_LOCK_DELEGATED" FM_CONTROL_ORCA_RESTORE="$ORCA_RESTORE_SHELL" FM_CONTROL_RELAUNCH_TX="$RELAUNCH_TX" FM_CONTROL_ACCOUNT="${ACCOUNT_NUMBER:+cswap:$ACCOUNT_NUMBER}" \
      "$SCRIPT_DIR/fm-spawn.sh" "${spawn_args[@]}" >/dev/null; then
    RELAUNCH_META_PUBLISHED=1
    # $T was resolved from the record before the launch. When the recorded
    # endpoint was gone, the launch owner created a fresh one and republished
    # the record pointing at it, so every postcondition below must be read from
    # the endpoint the task now HAS, not the one it had. Re-resolving through
    # the same shared validation is what makes that safe: a record that no
    # longer passes it refuses here rather than leaving this transaction
    # polling an address nothing owns.
    # stdout is dropped (it is only the resolved target), but the refusal on
    # stderr names the exact row that failed - and in this one branch the record
    # was just rewritten by the launch owner, so that row is the whole
    # diagnostic. Let it through rather than dying with nothing to act on.
    if fm_backend_validate_task_endpoint "$META" "$ID" >/dev/null \
       && [ -n "$FM_BACKEND_VALIDATED_TARGET" ]; then
      T=$FM_BACKEND_VALIDATED_TARGET
      # A move republishes the record on its destination backend.
      BACKEND=$FM_BACKEND_VALIDATED_BACKEND
    else
      die "the replacement agent for $ID was launched, but task $ID's republished record no longer passes endpoint validation (the refusal above names the row), so this transaction cannot say which endpoint to confirm it on; reconcile $META before any further control action"
    fi
  else
    spawn_result=$?
    [ "$(fm_meta_get "$META" control_relaunch_tx)" != "$RELAUNCH_TX" ] \
      || RELAUNCH_META_PUBLISHED=1
    # fm-spawn reserves 76 for a proven launch mismatch. This transaction
    # already owns the control lock, so it stops its replacement itself using
    # the ordinary verified exit path, never a competing nested fm-control,
    # and records whether that stop was proven.
    if [ "$spawn_result" -eq 76 ] && [ "$RELAUNCH_META_PUBLISHED" = 1 ]; then
      RELAUNCH_MISMATCH_LIVE=1
      fm_backend_validate_task_endpoint "$META" "$ID" >/dev/null \
        || die "mismatched replacement endpoint could not be validated; inspect $META"
      T=$FM_BACKEND_VALIDATED_TARGET
      BACKEND=$FM_BACKEND_VALIDATED_BACKEND
      HARNESS=$(fm_control_harness_family "$TARGET_HARNESS") || exit 1
      # shellcheck disable=SC2034 # Consumed by the sourced composer classifier.
      FM_COMPOSER_HARNESS=$HARNESS
      # A subshell, so a refusal inside the exit path still reaches the record.
      if (do_exit >/dev/null); then
        RELAUNCH_MISMATCH_LIVE=0
        printf '%s\n' "$(status_stamp_line "$(fm_control_launch_mismatch_line stopped)")" >>"$STATE/$ID.status"
      else
        die "the mismatched replacement for $ID could not be proven stopped and may still be running on endpoint $T; its work is preserved at $WT"
      fi
    fi
    die "the replacement agent for $ID could not be launched on $TARGET_HARNESS"
  fi

  state=$(wait_agent_state "$LAUNCH_WAIT" alive) || {
    die "the replacement agent for $ID did not come up within ${LAUNCH_WAIT}s (endpoint reads '$state')"
  }
  if [ "$BACKEND" = orca ]; then
    case "$TARGET_HARNESS" in
      claude|codex)
        elapsed=0
        while ! fm_backend_orca_exact_agent_state "$T" "$TARGET_HARNESS" "$(fm_meta_get "$META" agent_session_id)" >/dev/null; do
          awk -v e="$elapsed" -v t="$LAUNCH_WAIT" 'BEGIN{exit !(e < t)}' \
            || die "replacement for $ID has no live agent on its exact restored handle/session"
          sleep "$POLL"
          elapsed=$(awk -v e="$elapsed" -v p="$POLL" 'BEGIN{print e + p}')
        done
        ;;
    esac
  fi
  RELAUNCH_AGENT_CONFIRMED=1
  if [ "$ORCA_CLOSE_EXITED_OLD" = 1 ] && [ "$BACKEND" = orca ] \
    && [ -n "$ORCA_REPLACE_OLD_T" ] && [ "$T" != "$ORCA_REPLACE_OLD_T" ] \
    && [ -n "$ORCA_REPLACE_OLD_WORKTREE_ID" ]; then
    ORCA_REPLACE_NEW_T=$T
    journal_write retiring-old "${CHECKPOINT_LINES[@]}" "$note_line" \
      "old_endpoint=$ORCA_REPLACE_OLD_T" "new_endpoint=$ORCA_REPLACE_NEW_T"
    fm_backend_orca_close_replaced_terminal "$ORCA_REPLACE_OLD_T" "$ORCA_REPLACE_OLD_WORKTREE_ID" "$WT" "$ORCA_REPLACE_NEW_T" \
      || die "replacement for $ID is running on $ORCA_REPLACE_NEW_T, but previously exited terminal $ORCA_REPLACE_OLD_T could not be closed cleanly; inspect and close $ORCA_REPLACE_OLD_T"
  fi
  [ -z "$ACCOUNT_NUMBER" ] || account_verify
  RELAUNCH_POSTCONDITIONS_CONFIRMED=1

  journal_write complete "${CHECKPOINT_LINES[@]}" "$note_line" "exit_result=$exit_result"
  RELAUNCH_ACTIVE=0
  if [ -n "$ACCOUNT_NUMBER" ]; then
    echo "account-moved $ID account=cswap:$ACCOUNT_NUMBER session=$RESUME_SESSION_ID composer_backup=$ACCOUNT_BACKUP"
    return 0
  fi
  if [ -n "$MOVE_FROM" ]; then
    echo "moved $ID harness=$TARGET_HARNESS session=$RESUME_SESSION_ID from=$MOVE_FROM backend=$BACKEND endpoint=$T worktree=$WT"
    return 0
  fi
  if [ "$RESUME" = 1 ]; then
    echo "resumed $ID harness=$TARGET_HARNESS session=$RESUME_SESSION_ID model=$TARGET_MODEL effort=$TARGET_EFFORT backend=$BACKEND endpoint=$T worktree=$WT"
    return 0
  fi
  echo "relaunched $ID harness=$TARGET_HARNESS from=$PRIOR_RECORDED_HARNESS model=$TARGET_MODEL effort=$TARGET_EFFORT backend=$BACKEND endpoint=$T worktree=$WT$RELAUNCH_BG_FIELD"
}

# --- verbs ------------------------------------------------------------------

case "$VERB" in
  interrupt)
    state=$(agent_state)
    case "$state" in
      alive) ;;
      unverified)
        # No recovery-grade classifier on this backend. Interrupt is
        # non-destructive and its endpoint-existence postcondition is still
        # real, so it proceeds - the printed proof names exactly what was
        # verified rather than implying more.
        ;;
      dead|missing) die "no agent is running at task $ID's recorded endpoint (state: $state); there is nothing to interrupt" ;;
      *) die "task $ID's endpoint reads '$state' rather than a positively classified state; refusing to send a lifecycle key into an unattributed endpoint" ;;
    esac
    proof=$(do_interrupt)
    echo "interrupt-delivered $ID harness=$HARNESS backend=$BACKEND verified=$proof"
    ;;
  exit)
    result=$(do_exit) || exit $?
    split_exit_result "$result"
    echo "$EXIT_KIND $ID harness=$HARNESS backend=$BACKEND endpoint=$T worktree=$WT$EXIT_BG_FIELD"
    ;;
  relaunch)
    do_relaunch
    ;;
  account|resume)
    RESUME=1
    do_relaunch
    ;;
esac
