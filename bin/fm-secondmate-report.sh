#!/usr/bin/env bash
# fm-secondmate-report.sh - append a correlated parent report: the normal path
# for a secondmate's answer to a marked from-firstmate request.
#
# The parent resolves its pending-reply record only from a line carrying the
# request's corr=<id> token, and re-rings REPOST REQUIRED when the reply lacks
# it (bin/fm-pending-reply-lib.sh). So this helper fills the corr in itself:
# with no corr argument it answers the single open marked request in this
# mate's steering inbox, and it refuses at write time a reply it cannot
# correlate - no open request, several open requests (pass the one you are
# answering), or an explicit corr already answered on the parent channel while
# another request is open (a stale reply); with none open, that call appends a
# follow-up such as a correction. Correlation is by token, never by task or time. A hand-written
# status line can also resolve the parent record under the same reply gates.
# A done answering a request that named required skills is subject to the
# proof gate owned by bin/fm-required-skill-lib.sh; the refusal names the exact
# helper call. Proof lines go through this
# helper as `working` notes and never answer the request.
# An addressed report with --to may also publish without an open request; it
# then carries an event ID, not an invented request correlation.
#
# The write destination is mechanical: this helper never takes a status path.
# It resolves the parent channel through fm_parent_channel_destination
# (bin/fm-parent-channel-lib.sh): a local mate writes the parent home's
# state/<id>.status, and a remote mate writes this home's
# state/parent-replies.status. Call it from the secondmate home with FM_HOME
# set to that home.
#
# Usage:
#   fm-secondmate-report.sh <verb> [corr_id] <note...>
#   fm-secondmate-report.sh --doc <verb> [corr_id] <doc-path> <note...>
#   fm-secondmate-report.sh --to <seat[,seat...]> [--event-id <16hex>] <verb> [corr_id] <note...>
#   fm-secondmate-report.sh --deliver
# --to writes fixed [to=...] and [event=...] fields on the parent report.
# --event-id preserves the identity on a producer retry; otherwise one is minted.
# --deliver runs the bounded mechanical retry pass, without invoking an agent.
#
# Examples:
#   fm-secondmate-report.sh done "audit clean"
#   fm-secondmate-report.sh done abcdef0123456789 "audit clean"
#   fm-secondmate-report.sh --doc done data/x/report.md "see report"
set -eu

CALLER_FM_HOME=${FM_HOME:-}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pending-reply-lib.sh
. "$SCRIPT_DIR/fm-pending-reply-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$SCRIPT_DIR/fm-task-inbox-lib.sh"

usage() {
  cat <<'EOF' >&2
Usage:
  fm-secondmate-report.sh <verb> [corr_id] <note...>
  fm-secondmate-report.sh --doc <verb> [corr_id] <doc-path> <note...>
  fm-secondmate-report.sh --to <seat[,seat...]> [--event-id <16hex>] <verb> [corr_id] <note...>
  fm-secondmate-report.sh --deliver
EOF
  exit 2
}

if [ "${1:-}" = --deliver ]; then
  [ "$#" -eq 1 ] && [ -n "$CALLER_FM_HOME" ] || usage
  fm_report_delivery_tick "$CALLER_FM_HOME" "${FM_STATE_OVERRIDE:-$CALLER_FM_HOME/state}"
  exit $?
fi

case "${1:-}" in
  --help) awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"; exit 0 ;;
esac

DOC_MODE=0
TO=
EVENT=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --doc) DOC_MODE=1; shift ;;
    --to)
      [ "$#" -ge 2 ] || usage
      fm_report_delivery_recipients_valid "$2" || { echo 'error: invalid --to seats' >&2; exit 1; }
      TO=$2; shift 2 ;;
    --event-id) [ "$#" -ge 2 ] || usage; EVENT=$2; shift 2 ;;
    *) break ;;
  esac
done
if [ -n "$TO$EVENT" ]; then
  fm_report_delivery_recipients_valid "$TO" || { echo 'error: invalid --to seats' >&2; exit 1; }
  [ -n "$EVENT" ] || EVENT=$(fm_pending_reply_new_id)
  [[ "$EVENT" =~ ^[a-f0-9]{16}$ ]] || { echo 'error: --event-id must be 16 lowercase hex characters' >&2; exit 1; }
fi

[ $# -ge 2 ] || usage
VERB=$1
shift
# An optional explicit corr is the second argument; a note never starts with one.
CORR=
case "$1" in
  corr=*) CORR=${1#corr=}; shift ;;
  [a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9])
    CORR=$1; shift ;;
esac
if [ "$DOC_MODE" = 1 ]; then
  [ $# -ge 1 ] && [ -n "$1" ] || usage
else
  [ $# -ge 1 ] && [ -n "$*" ] || usage
fi

if [ -n "$CORR" ]; then
  case "$CORR" in
    [a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9]) ;;
    *)
      echo "error: corr_id must be 16 hex characters (got '$CORR')" >&2
      exit 1
      ;;
  esac
  CORR=$(printf '%s' "$CORR" | tr 'A-F' 'a-f')
fi

HOME_DIR=$CALLER_FM_HOME
case "$HOME_DIR" in
  '')
    echo "error: FM_HOME is required so the helper can resolve the parent channel" >&2
    exit 1
    ;;
esac
STATE_DIR="${FM_STATE_OVERRIDE:-$HOME_DIR/state}"

DESTINATION=
DEST_RC=0
DESTINATION=$(fm_parent_channel_destination "$HOME_DIR" "$STATE_DIR") || DEST_RC=$?
if [ "$DEST_RC" -ne 0 ] || [ -z "$DESTINATION" ]; then
  echo "error: cannot resolve the parent channel from this home (not a seeded secondmate?)" >&2
  exit 1
fi
mkdir -p "$(dirname "$DESTINATION")" 2>/dev/null || true
if [ ! -d "$(dirname "$DESTINATION")" ]; then
  echo "error: cannot create parent directory for status file '$DESTINATION'" >&2
  exit 1
fi

# The inbox is parsed once per call; both the corr choice and the done gate read it.
INBOX=$(fm_pending_reply_mate_inbox_dir "$HOME_DIR" "$STATE_DIR") || INBOX=
REQUESTS=$(mktemp "${TMPDIR:-/tmp}/fm-mate-requests.XXXXXX") || exit 1
trap 'rm -f "$REQUESTS"' EXIT
[ -z "$INBOX" ] || fm_pending_reply_mate_requests "$INBOX" > "$REQUESTS"
CORR=$(fm_pending_reply_mate_reply_corr "$HOME_DIR" "$STATE_DIR" "$DESTINATION" "$CORR" "$REQUESTS" "${TO:+allow-unsolicited}") || exit 1
# A request that named required skills takes no done until the channel says
# how each shaped the work (bin/fm-required-skill-lib.sh owns the gate).
if [ "$VERB" = "done" ]; then
  if ! REASON=$(fm_required_skills_done_refusal "$DESTINATION" \
    "$(fm_pending_reply_requests_skills "$REQUESTS" "$CORR")" "$CORR"); then
    echo "error: $REASON" >&2
    exit 1
  fi
fi
token=$(fm_pending_reply_corr_token "$CORR")
if [ "$DOC_MODE" = 1 ]; then
  DOC_PATH=$1
  shift
  NOTE=$*
  if [ -n "$NOTE" ]; then
    printf -v line '%s [%s]: %s (%s via-helper)' "$VERB" "$token" "$NOTE" "$DOC_PATH"
  else
    printf -v line '%s [%s]: %s (via-helper)' "$VERB" "$token" "$DOC_PATH"
  fi
else
  NOTE=$*
  printf -v line '%s [%s]: %s (via-helper)' "$VERB" "$token" "$NOTE"
fi
if [ -n "$TO" ]; then
  if [ -z "$CORR" ]; then
    line="$VERB [to=$TO] [event=$EVENT]:${line#*:}"
  else
    line="${line%%:*} [to=$TO] [event=$EVENT]:${line#*:}"
  fi
fi
fm_parent_channel_append_once "$DESTINATION" "$(status_stamp_line "$line")" "$HOME_DIR" "$STATE_DIR"
