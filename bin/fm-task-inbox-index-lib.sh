#!/usr/bin/env bash
# fm-task-inbox-index-lib.sh - side-effect-free owner of the steering-inbox
# .delivery-index metadata file.
#
# Kept dependency-free so bin/fm-pending-reply-lib.sh and
# bin/fm-task-inbox-lib.sh can share one .delivery-index schema without
# re-sourcing bin/fm-backend.sh or bin/fm-wake-lib.sh.
#
# Schema (7 tab-separated columns, append-only; latest row per record wins):
#   <msg>\t<mode>\t<tracked|untracked>\t<corrs>\t<skills>\t<event-id>\t<body-sha256>
#
# Field grammar (enforced on both write and read; any malformed row, truncated
# row, extra column, blank line, symlink, or unreadable index fails closed):
#   <msg>          numeric record basename matching ^[0-9]{1,12}\.msg$
#   <mode>         ordinary | fire-and-forget
#   <track>        tracked | untracked
#   <corrs>        "-" or comma-separated 16-hex lowercase correlation ids
#   <skills>       "-" or comma-separated non-empty non-whitespace skill names
#   <event-id>     "-" or 16-hex lowercase event id
#   <body-sha256>  "-" or 64-hex lowercase SHA-256 of the exact record body

_FM_TASK_INBOX_INDEX_VALID_AWK='
function fm_tii_hex(s, n) {
  return length(s) == n && s ~ /^[a-f0-9]+$/
}
function fm_tii_corrs(s, parts, k, i) {
  if (s == "-") return 1
  k = split(s, parts, ",")
  if (k < 1) return 0
  for (i = 1; i <= k; i++) {
    if (!fm_tii_hex(parts[i], 16)) return 0
  }
  return 1
}
function fm_tii_skills(s, parts, k, i) {
  if (s == "-") return 1
  k = split(s, parts, ",")
  if (k < 1) return 0
  for (i = 1; i <= k; i++) {
    if (parts[i] == "" || parts[i] ~ /[ \t\r\n\f\v]/) return 0
  }
  return 1
}
function fm_tii_row_valid(f1, f2, f3, f4, f5, f6, f7) {
  if (f1 !~ /^[0-9]+\.msg$/ || length(f1) > 16) return 0
  if (f2 != "ordinary" && f2 != "fire-and-forget") return 0
  if (f3 != "tracked" && f3 != "untracked") return 0
  if (!fm_tii_corrs(f4)) return 0
  if (!fm_tii_skills(f5)) return 0
  if (f6 != "-" && !fm_tii_hex(f6, 16)) return 0
  if (f7 != "-" && !fm_tii_hex(f7, 64)) return 0
  return 1
}
'

# Print the 64-character lowercase SHA-256 hex digest of stdin.
# Fails closed (returns 1) when no SHA-256 tool produces a valid digest.
fm_task_inbox_body_sha256() {
  local digest=''
  if command -v sha256sum >/dev/null 2>&1; then
    digest=$(sha256sum 2>/dev/null | awk '{print $1}') || return 1
  elif command -v shasum >/dev/null 2>&1; then
    digest=$(shasum -a 256 2>/dev/null | awk '{print $1}') || return 1
  elif command -v python3 >/dev/null 2>&1; then
    digest=$(python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())' 2>/dev/null) || return 1
  else
    return 1
  fi
  case "$digest" in
    *[!a-f0-9]*) return 1 ;;
  esac
  [ "${#digest}" -eq 64 ] || return 1
  printf '%s' "$digest"
}

# Single grammar owner: reuse _FM_TASK_INBOX_INDEX_VALID_AWK for both reads
# and writes so whitespace and field checks cannot diverge.
fm_task_inbox_index_skills_valid() {  # <skills>
  FM_TII_VAL="$1" LC_ALL=C awk "$_FM_TASK_INBOX_INDEX_VALID_AWK"'
    BEGIN { exit(fm_tii_skills(ENVIRON["FM_TII_VAL"]) ? 0 : 1) }
  '
}

_fm_task_inbox_index_row_valid() {  # <base> <mode> <track> <corrs> <skills> <event-id> <body-sha256>
  FM_TII_F1="$1" FM_TII_F2="$2" FM_TII_F3="$3" FM_TII_F4="$4" \
    FM_TII_F5="$5" FM_TII_F6="$6" FM_TII_F7="$7" \
    LC_ALL=C awk "$_FM_TASK_INBOX_INDEX_VALID_AWK"'
      BEGIN {
        exit(fm_tii_row_valid(ENVIRON["FM_TII_F1"], ENVIRON["FM_TII_F2"],
          ENVIRON["FM_TII_F3"], ENVIRON["FM_TII_F4"], ENVIRON["FM_TII_F5"],
          ENVIRON["FM_TII_F6"], ENVIRON["FM_TII_F7"]) ? 0 : 1)
      }
    '
}

# 0 when <inbox-dir>/.delivery-index is absent or a readable, writable regular
# non-symlink file.
fm_task_inbox_index_path_ok() {  # <inbox-dir>
  local idx="$1/.delivery-index"
  [ ! -L "$idx" ] || return 1
  if [ -e "$idx" ]; then
    [ -f "$idx" ] && [ -r "$idx" ] && [ -w "$idx" ] || return 1
  fi
}

# Read the latest .delivery-index row for <basename> in <inbox-dir>.
# Returns:
#   0  valid index and row found; sets FM_TASK_INBOX_IDX_{MODE,TRACK,CORRS,SKILLS,EVENT,SHA256}
#   1  index absent or valid index has no row for <basename>
#   2  index exists as a symlink, non-regular file, unreadable file, or contains any malformed row
fm_task_inbox_index_lookup() {  # <inbox-dir> <basename>
  local dir=$1 want=$2 idx="$1/.delivery-index" row='' rc=0
  FM_TASK_INBOX_IDX_MODE=''
  FM_TASK_INBOX_IDX_TRACK=''
  FM_TASK_INBOX_IDX_CORRS=''
  FM_TASK_INBOX_IDX_SKILLS=''
  FM_TASK_INBOX_IDX_EVENT=''
  FM_TASK_INBOX_IDX_SHA256=''
  if [ ! -e "$idx" ] && [ ! -L "$idx" ]; then
    return 1
  fi
  if [ ! -f "$idx" ] || [ -L "$idx" ] || [ ! -r "$idx" ]; then
    return 2
  fi
  row=$(FM_TII_WANT="$want" LC_ALL=C awk -F'\t' "$_FM_TASK_INBOX_INDEX_VALID_AWK"'
    BEGIN { want = ENVIRON["FM_TII_WANT"] }
    {
      if (NF != 7 || !fm_tii_row_valid($1, $2, $3, $4, $5, $6, $7)) {
        bad = 1
        exit 2
      }
      if ($1 == want) {
        found = 1
        out = $2 "\t" $3 "\t" $4 "\t" $5 "\t" $6 "\t" $7
      }
    }
    END {
      if (bad) exit 2
      if (!found) exit 3
      print out
    }
  ' "$idx" 2>/dev/null) || rc=$?
  case "$rc" in
    0) ;;
    3) return 1 ;;
    *) return 2 ;;
  esac
  IFS=$'\t' read -r FM_TASK_INBOX_IDX_MODE FM_TASK_INBOX_IDX_TRACK \
    FM_TASK_INBOX_IDX_CORRS FM_TASK_INBOX_IDX_SKILLS \
    FM_TASK_INBOX_IDX_EVENT FM_TASK_INBOX_IDX_SHA256 <<EOF
$row
EOF
  return 0
}

# Join a list of pending record paths (one per line on stdin) against
# <inbox-dir>/.delivery-index in one linear pass.
# Prints one tab-separated line per input path:
#   I\t<path>\t<msg>\t<mode>\t<track>\t<corrs>\t<skills>\t<event-id>\t<body-sha256>
#   U\t<path>
# Returns:
#   0  valid index joined
#   1  .delivery-index is absent (prints nothing)
#   2  .delivery-index exists as a symlink, non-regular, unreadable, or corrupt file (prints nothing)
fm_task_inbox_index_join_pending() {  # <inbox-dir>  (stdin: pending record paths)
  local dir=$1 idx="$1/.delivery-index"
  if [ ! -e "$idx" ] && [ ! -L "$idx" ]; then
    return 1
  fi
  if [ ! -f "$idx" ] || [ -L "$idx" ] || [ ! -r "$idx" ]; then
    return 2
  fi
  FM_TII_IDX="$idx" LC_ALL=C awk -F'\t' "$_FM_TASK_INBOX_INDEX_VALID_AWK"'
    BEGIN { idx = ENVIRON["FM_TII_IDX"] }
    FILENAME == idx {
      if (NF != 7 || !fm_tii_row_valid($1, $2, $3, $4, $5, $6, $7)) {
        bad = 1
        exit 2
      }
      latest[$1] = $0
      next
    }
    {
      path = $0
      if (path == "") next
      base = path
      sub(/.*\//, "", base)
      if (base in latest) printf "I\t%s\t%s\n", path, latest[base]
      else printf "U\t%s\n", path
    }
    END {
      if (bad) exit 2
    }
  ' "$idx" - 2>/dev/null || return 2
}

# Append one validated row to <inbox-dir>/.delivery-index. Refuses a symlink,
# non-regular index, or malformed field.
fm_task_inbox_index_append() {  # <inbox-dir> <basename> <mode> <track> <corrs> <skills> <event-id> [body-sha256]
  local dir=$1 base=$2 mode=$3 track=$4 corrs=${5:--} skills=${6:--} ev=${7:--} sha=${8:--}
  local idx="$1/.delivery-index"
  [ -n "$corrs" ] || corrs='-'
  [ -n "$skills" ] || skills='-'
  [ -n "$ev" ] || ev='-'
  [ -n "$sha" ] || sha='-'
  _fm_task_inbox_index_row_valid "$base" "$mode" "$track" "$corrs" "$skills" "$ev" "$sha" || return 1
  fm_task_inbox_index_path_ok "$dir" || return 1
  { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$base" "$mode" "$track" "$corrs" "$skills" "$ev" "$sha" >> "$idx"; } 2>/dev/null
}

# Update the tracking flag of an already-indexed record (append-only, preserving
# all metadata). Never invents tracking for pre-upgrade unindexed records.
fm_task_inbox_index_set_track() {  # <inbox-dir> <basename> <tracked|untracked>
  local dir=$1 base=$2 track=$3
  fm_task_inbox_index_lookup "$dir" "$base" || return 1
  [ "$FM_TASK_INBOX_IDX_TRACK" != "$track" ] || return 0
  fm_task_inbox_index_append "$dir" "$base" "$FM_TASK_INBOX_IDX_MODE" "$track" \
    "$FM_TASK_INBOX_IDX_CORRS" "$FM_TASK_INBOX_IDX_SKILLS" \
    "$FM_TASK_INBOX_IDX_EVENT" "$FM_TASK_INBOX_IDX_SHA256"
}

# Ensure <basename> in <inbox-dir> is not read-tracked.
# Returns 0 when the record is already unindexed (absent or valid index without
# it), already untracked, or after appending an untracked row.
# Fails closed (returns 1) when .delivery-index is unreadable/symlink/corrupt,
# or when the record is tracked and persisting untracked fails.
fm_task_inbox_index_ensure_untracked() {  # <inbox-dir> <basename>
  local dir=$1 base=$2 rc=0
  fm_task_inbox_index_lookup "$dir" "$base" || rc=$?
  case "$rc" in
    0)
      [ "$FM_TASK_INBOX_IDX_TRACK" != untracked ] || return 0
      fm_task_inbox_index_append "$dir" "$base" "$FM_TASK_INBOX_IDX_MODE" untracked \
        "$FM_TASK_INBOX_IDX_CORRS" "$FM_TASK_INBOX_IDX_SKILLS" \
        "$FM_TASK_INBOX_IDX_EVENT" "$FM_TASK_INBOX_IDX_SHA256"
      ;;
    1) return 0 ;;
    *) return 1 ;;
  esac
}
