#!/usr/bin/env bash
# fm-undispatched.sh - hourly zero-model reminder for this main home's ready work.
# Usage: fm-undispatched.sh scan [--now <epoch>]
#
# bin/fm-watch.sh calls scan on its ordinary check sweep and wraps nonempty
# stdout in a check wake to main. Nothing here contacts the captain, a parent
# channel, or an external party; secondmate homes do not run this check.
# Top priority means explicit backlog priority 0 (urgent) or 1 (high), not
# listing order or inferred urgency. tasks-axi ready owns readiness: queued,
# unblocked, unheld, dependencies clear, and no public-followup obligations.
# A matching state/<id>.meta or .status means somebody has started it and
# excludes it, including a worker whose backlog transition has not caught up.
#
# state/.undispatched holds @checked<TAB>epoch, then <id><TAB>ready-since rows.
# A task's age starts at its first observed ready, top-priority, unstarted
# scan, NOT its date-only created field. At each hourly scan, still-ready
# items older than 3600 seconds are reported again until started or no longer
# eligible. Losing eligibility resets the observed age; this conservative
# sampled clock cannot detect a hold and release entirely between scans.
# The hourly cadence and age survive watcher restarts. A failed read does not
# advance the clock or replace the ledger. Publication is through the existing
# watcher check/wake path; this script never dispatches or mutates backlog rows.
# A home with neither a markdown backlog nor tasks-axi configuration is inert.
# Configured homes still read through the wrapper, which validates full TOML;
# backend selection alone does not validate it. Non-markdown adapters need no
# markdown file. The routine backlog wrapper owns addressing in every case.
# Backlog reads are bounded to 20 seconds each. Exit 1 reports read/write errors,
# 2 usage errors; callers must surface errors, not treat them as an empty scan.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
LEDGER="$STATE/.undispatched"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"

usage() { awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; }
fail() { printf 'fm-undispatched: %s\n' "$*" >&2; exit 1; }
case "${1:-}" in
  --help|-h) usage; exit 0 ;;
  scan) shift ;;
  *) usage >&2; exit 2 ;;
esac
NOW=$(date +%s)
case "$#:${1:-}" in
  0:) ;;
  2:--now) NOW=$2 ;;
  *) usage >&2; exit 2 ;;
esac
case "$NOW" in ''|0*|*[!0-9]*) echo 'fm-undispatched: --now must be positive whole seconds' >&2; exit 2 ;; esac
[ "${#NOW}" -le 12 ] || { usage >&2; exit 2; }
[ ! -e "$FM_HOME/.fm-secondmate-home" ] || exit 0
[ -d "$DATA" ] || exit 0
[ -d "$STATE" ] || fail "state directory missing: $STATE"
fm_backlog_tasks_axi_addressing "$DATA" || fail "${FM_BACKLOG_TRANSITION_ERROR:-cannot resolve backlog}"
backlog_configured=${TASKS_AXI_BACKEND+x}
for backlog_config in "$FM_BACKLOG_AXI_ROOT/.tasks.toml" "${HOME:-}/.tasks-axi/config.toml"; do
  if [ -e "$backlog_config" ] || [ -L "$backlog_config" ]; then backlog_configured=x; fi
done
if [ -z "$backlog_configured" ] && [ -n "$FM_BACKLOG_AXI_FILE" ] \
  && [ ! -e "$FM_BACKLOG_AXI_FILE" ] && [ ! -L "$FM_BACKLOG_AXI_FILE" ]; then
  exit 0
fi
old=''
if [ -e "$LEDGER" ] || [ -L "$LEDGER" ]; then
  [ -f "$LEDGER" ] && [ ! -L "$LEDGER" ] || fail 'ledger is not a regular file'
  old=$(<"$LEDGER") || fail 'cannot read ledger'
fi
last=$(printf '%s\n' "$old" | awk -F '\t' '$1 == "@checked" { print $2; exit }')
case "$last" in ''|*[!0-9]*) last=0 ;; esac
if [ "$last" -gt 0 ] && [ "$NOW" -ge "$last" ] && [ $((NOW - last)) -lt 3600 ]; then exit 0; fi

ready=$(fm_exec_timed 20 1 bash "$SCRIPT_DIR/fm-tasks-axi.sh" ready 2>&1) || fail "ready read failed: $ready"
priorities=$(fm_exec_timed 20 1 bash "$SCRIPT_DIR/fm-tasks-axi.sh" list --state queued --fields priority 2>&1) || fail "priority read failed: $priorities"
# Decode the tools' named TOON columns, not comma-split titles. Both listings
# must carry their expected header and row count before an empty result counts.
candidates=$(printf '%s\n\034\n%s\n' "$ready" "$priorities" | perl -MJSON::PP -e '
  my (%ready, %columns, %seen); my ($group, $remaining) = ("", 0);
  while (<STDIN>) {
    if (/^(ready|tasks): 0 /) {
      die "incomplete listing\n" if $remaining;
      $seen{$1}++; next;
    }
    if (/^(ready|tasks)\[(\d+)\]\{([^}]*)\}:/) {
      die "incomplete listing\n" if $remaining;
      $group = $1; $remaining = $2; $seen{$group}++;
      my @names = split /,/, $3;
      %columns = map { $names[$_] => $_ } 0 .. $#names;
      die "missing id column\n" unless exists $columns{id};
      die "missing priority column\n" if $group eq "tasks" && !exists $columns{priority};
      next;
    }
    next unless $remaining && /^  (.*)$/;
    my @fields = map { /^"/ ? JSON::PP->new->allow_nonref->decode($_) : $_ }
      $1 =~ /("(?:[^"\\]|\\.)*"|[^,]+)/g;
    die "wrong row width\n" unless @fields == keys %columns;
    my $id = $fields[$columns{id}] // "";
    die "invalid task id\n" unless $id =~ /^[A-Za-z0-9._-]+$/;
    if ($group eq "ready") { $ready{$id} = 1; }
    elsif ($ready{$id} && ($fields[$columns{priority}] // "") =~ /^[01]$/) { print "$id\n"; }
    $remaining--;
  }
  die "missing or incomplete listings\n" unless $seen{ready} && $seen{tasks} && !$remaining;
' 2>&1) || fail "backlog listing unreadable: $candidates"

rows="@checked"$'\t'"$NOW"$'\n'
out=''
while IFS= read -r id; do
  [ -n "$id" ] || continue
  [ ! -e "$STATE/$id.meta" ] && [ ! -e "$STATE/$id.status" ] || continue
  since=$(printf '%s\n' "$old" | awk -F '\t' -v id="$id" '$1 == id { print $2; exit }')
  case "$since" in ''|*[!0-9]*) since=$NOW ;; esac
  [ "$since" -le "$NOW" ] || since=$NOW
  rows="$rows$id"$'\t'"$since"$'\n'
  if [ $((NOW - since)) -gt 3600 ]; then
    out="${out:+$out, }$id ($((NOW - since))s)"
  fi
done <<EOF
$candidates
EOF
stage=$(mktemp "$STATE/.undispatched.XXXXXX") || fail 'cannot stage ledger'
if ! printf '%s' "$rows" > "$stage" || ! mv -f "$stage" "$LEDGER"; then
  rm -f -- "$stage"
  fail 'cannot save ledger'
fi
[ -z "$out" ] || printf 'ready top-priority work undispatched over an hour: %s; dispatch now or record the concrete blocker in this home; do not notify the captain\n' "$out"
exit 0
