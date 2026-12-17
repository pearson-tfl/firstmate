#!/usr/bin/env bash
# fm-remote-readiness-lib.sh - the remote second-mate readiness gate sequence.
#
# Source this file and call:
#   fm_remote_readiness_ensure <bin-dir> <secondmate-id>
#
# It runs bin/fm-remote-doctor.sh on that route's configured host, and when the
# read-only run reports any gap it runs the doctor again with --fix and then a
# third read-only time. That last read-only run is the verdict, so a repair is
# never trusted on its own word. bin/fm-remote-doctor.sh remains the single
# owner of every check, every repair, and every message; nothing here restates
# them.
#
# Returns 0 when the host is ready, 1 when a gap remains, and 255 when SSH could
# not complete. 255 means unknown remote completion, so a caller preserves its
# route and reconciles on the same host instead of treating it as a refusal.
# Read-only doctor checks retry identically once after 1s on exit 255 (discarding
# the failed attempt's output) via fm_remote_readiness_run_readonly so a single
# transient transport drop does not surface as a host outage while a down host
# still fails 255 on the same pass; mutating `--fix` never retries on exit 255
# and sets FM_REMOTE_READINESS_REPAIR_UNKNOWN=1 so liveness callers can run one
# bounded read-only reconciliation check before declaring the host unreachable.
# FM_REMOTE_READINESS_OUT always holds the output of the last run, which carries
# the check lines, the remaining human: gaps, and their exact operator actions.

# Consumed by sourcing callers, so these assignments read as unused here.
# shellcheck disable=SC2034
FM_REMOTE_READINESS_OUT=
# shellcheck disable=SC2034
FM_REMOTE_READINESS_PROBE_OUT=
# shellcheck disable=SC2034
FM_REMOTE_READINESS_REPAIR_UNKNOWN=0

# Run one read-only fm-on.sh command and store its output in
# FM_REMOTE_READINESS_PROBE_OUT. On SSH transport failure (exit 255), discard
# the failed attempt's output, pause 1s, and retry identically once. Never call
# this for mutating commands whose completion is unknown after exit 255.
fm_remote_readiness_run_readonly() { # [--merge-stderr] <bin-dir> <fm-on-args...>
  local merge_stderr=0 bin_dir out rc attempt
  if [ "${1:-}" = --merge-stderr ]; then
    merge_stderr=1
    shift
  fi
  bin_dir=$1
  shift
  FM_REMOTE_READINESS_PROBE_OUT=
  for attempt in 1 2; do
    rc=0
    if [ "$merge_stderr" -eq 1 ]; then
      out=$("$bin_dir/fm-on.sh" "$@" < /dev/null 2>&1) || rc=$?
    else
      out=$("$bin_dir/fm-on.sh" "$@" < /dev/null 2>/dev/null) || rc=$?
    fi
    if [ "$rc" -ne 255 ] || [ "$attempt" -eq 2 ]; then
      break
    fi
    sleep 1
  done
  FM_REMOTE_READINESS_PROBE_OUT=$out
  return "$rc"
}

fm_remote_readiness_ensure() { # <bin-dir> <secondmate-id>
  local bin_dir=$1 id=$2 out rc
  FM_REMOTE_READINESS_REPAIR_UNKNOWN=0

  rc=0
  fm_remote_readiness_run_readonly --merge-stderr "$bin_dir" "$id" fm-remote-doctor.sh || rc=$?
  FM_REMOTE_READINESS_OUT=$FM_REMOTE_READINESS_PROBE_OUT
  [ "$rc" -ne 0 ] || return 0
  [ "$rc" -ne 255 ] || return 255

  rc=0
  out=$("$bin_dir/fm-on.sh" "$id" fm-remote-doctor.sh --fix < /dev/null 2>&1) || rc=$?
  FM_REMOTE_READINESS_OUT=$out
  if [ "$rc" -eq 255 ]; then
    FM_REMOTE_READINESS_REPAIR_UNKNOWN=1
    return 255
  fi

  rc=0
  fm_remote_readiness_run_readonly --merge-stderr "$bin_dir" "$id" fm-remote-doctor.sh || rc=$?
  FM_REMOTE_READINESS_OUT=$FM_REMOTE_READINESS_PROBE_OUT
  [ "$rc" -ne 255 ] || return 255
  [ "$rc" -eq 0 ] || return 1
  return 0
}
