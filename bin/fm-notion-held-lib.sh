#!/usr/bin/env bash
# Presentation-only inventory of captain-held items citing Notion cards.
# fm_notion_held_load [backlog]: read this home's local markdown backlog once
# per rendering process; no board config, network, tasks CLI, or receipt needed.
# Only queued captain holds qualify. In-flight rows are never omitted.
# fm_notion_held_match <task> [key] [note]: set FM_NOTION_HELD_MATCH to the held id for
# a direct task, an inventory key (including legacy <origin>-decision-<key>),
# or a forwarded captain-hold-<id>-<occurrence> decision. A forwarded hold
# with a card in its note qualifies even when its task belongs to another home.
# fm_notion_held_filter_toon: omit matching listing rows and print one count.
# None of these functions changes the backlog, status fold, or acknowledgements.

# shellcheck source=bin/fm-notion-card-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-notion-card-lib.sh"
# shellcheck source=bin/fm-hold-reason-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-hold-reason-lib.sh"

fm_notion_held_load() {
  local path=${1:-${FM_DATA_OVERRIDE:-$FM_HOME/data}/backlog.md} id text
  FM_NOTION_HELD_IDS=''
  [ -r "$path" ] || return 0
  while IFS=$'\t' read -r id text; do
    [ -n "$id" ] || continue
    [ -n "$(fm_notion_card_id "$text" text)" ] || continue
    FM_NOTION_HELD_IDS="${FM_NOTION_HELD_IDS}${id}
"
  done < <(fm_hold_reason_decode_stream markdown < "$path" | perl -MJSON::PP -ne '
    if (/^##\s+(.*?)\s*$/) { $queued = $1 eq "Queued"; next }
    next unless $queued && /^[-*]\s+(?:\[.\]\s+)?([A-Za-z0-9][A-Za-z0-9._-]*)\s+(.*)/;
    ($id, $text) = ($1, $2);
    next unless $text =~ /\(hold-kind:\s*captain\)/;
    $reason = $text =~ /\(hold:\s*("(?:[^"\\]|\\.)*"|[^)]*)\)/ ? $1 : "";
    if ($reason =~ /^"/) { $reason = eval { JSON::PP->new->decode($reason) } // "" }
    $text =~ s/\s*\((?:repo|kind|hold|hold-kind|hold-until|blocked-by):.*//;
    $text .= " " . $reason;
    $text =~ s/[\r\n\t]/ /g;
    print "$id\t$text\n";
  ')
}

fm_notion_held_match() {
  local task=$1 key=${2:-} note=${3:-} id occurrence
  FM_NOTION_HELD_MATCH=''
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    if [ "$task" = "$id" ] || { [ -n "$key" ] && { [ "$key" = "$id" ] || [ "$id" = "$task-decision-$key" ]; }; }; then
      FM_NOTION_HELD_MATCH=$id; return 0
    fi
    case "$key" in
      "captain-hold-$id-"*)
        occurrence=${key#"captain-hold-$id-"}
        case "$occurrence" in ''|*[!0-9]*) continue ;; esac
        FM_NOTION_HELD_MATCH=$id; return 0 ;;
    esac
  done <<< "$FM_NOTION_HELD_IDS"
  if [[ "$key" =~ ^captain-hold-([A-Za-z0-9][A-Za-z0-9._-]*)-[0-9]+$ ]]; then
    id=${BASH_REMATCH[1]}
    if [ -n "$(fm_notion_card_id "$note" text)" ]; then
      FM_NOTION_HELD_MATCH=$id; return 0
    fi
  fi
  return 1
}

fm_notion_held_count() {
  [ "$1" -eq 0 ] || printf '%s held on Notion cards (not listed)\n' "$1"
}

# Filter forwarded decision history too, including a parent's mixed status tail.
fm_notion_held_filter_status() {
  local task=$1 line key ids=''
  while IFS= read -r line || [ -n "$line" ]; do
    key=''
    if [[ "$line" =~ \[key=([^]]+)\] ]]; then key=${BASH_REMATCH[1]}; fi
    if fm_notion_held_match "$task" "$key" "$line"; then
      ids="$ids$FM_NOTION_HELD_MATCH
"
    else
      printf '%s\n' "$line"
    fi
  done
  fm_notion_held_count "$(printf '%s' "$ids" | sort -u | awk 'NF { n++ } END { print n + 0 }')"
}

# The id list is newline-separated, so it reaches awk through ENVIRON: BSD awk
# (macOS) rejects a newline in a -v value. A failed filter says so in the digest.
fm_notion_held_filter_toon() {
  local rc=0
  FM_NOTION_HELD_IDS=$FM_NOTION_HELD_IDS awk '
    BEGIN { n = split(ENVIRON["FM_NOTION_HELD_IDS"], a, "\n"); for (i = 1; i <= n; i++) drop[a[i]] = 1 }
    /^  / {
      id = $0; sub(/^  /, "", id); sub(/,.*/, "", id)
      if (id in drop) { omitted[id] = 1; next }
    }
    { print }
    END { for (id in omitted) count++; if (count) printf "%d held on Notion cards (not listed)\n", count }
  ' || rc=$?
  [ "$rc" -eq 0 ] || printf 'Notion-held filter failed (awk exit %s); this group may be incomplete - read data/backlog.md\n' "$rc"
}
