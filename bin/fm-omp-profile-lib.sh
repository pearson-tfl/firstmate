#!/usr/bin/env bash
# fm-omp-profile-lib.sh - the single owner of which omp profile (`omp --profile
# <name>`: omp's own isolated auth, sessions, settings, and caches) an omp
# launch runs on: the usage-based pick, the explicit ship/scout pin and the
# per-secondmate pin that override it, how each profile maps to its login,
# their parsing, and the refusals.
#
# docs/configuration.md "omp profile choice" owns the operator-facing
# contract. Sourced by bin/fm-spawn.sh, bin/fm-control.sh, and
# bin/fm-exhaust-switch.sh.
#
# Usage-based pick. Every canonical omp launch without a pin - ship, scout, or
# local secondmate, at spawn, relaunch, and recovery - picks the named profile
# under omp's own root ($HOME/${PI_CONFIG_DIR:-.omp}/profiles, the rule omp
# itself uses) whose Anthropic login has the most usage left. A profile's login
# is its enabled anthropic row in agent/agent.db auth_credentials (read-only),
# matched to a cswap account by login and organization; usage, the
# config/account-rules lines, and the exhausted-login record all come from
# bin/fm-worker-account-lib.sh's fm_account_rules_ranked, so profiles that
# share a login share one budget. A login cswap does not list ranks after every
# listed one, as unknown usage, and is no candidate when config/account-rules
# exists. A machine with no named profile keeps today's
# ambient launch byte for byte; a machine whose profiles are all exhausted,
# forbidden, or out of headroom refuses rather than landing on one. Profiles
# without an Anthropic login are never picked.
#
# Pins are the explicit override: a pin wins over the pick unless its login is
# recorded exhausted, in which case the launch picks by usage and says so.
# A ship/scout pin is an explicit --omp-profile name, reused from
# omp_profile= (or omp_profile_pin= while overridden) on relaunch while the
# harness remains omp. It never reads secondmate files.
# config/crew-dispatch.json carries that name as omp_profile; the validator
# below shares the same name parser with spawn and control.
#
# The secondmate pin is config/secondmate-accounts/<id>/omp-profile in the
# launching (primary) home, read only for a local secondmate's own omp agent.
# A present file must hold one profile name matching omp's own rule (omp
# 18.4.3: ^[a-z0-9][a-z0-9._-]{0,63}$, never ending in ".", never a Windows
# reserved device name with or without an extension), with an optional final
# newline; anything else refuses before any endpoint, worktree, or record
# exists. A raw omp launch command runs verbatim and cannot receive the flag,
# so a pinned mate refuses it and an unpinned one keeps its own command
# unchanged.

# shellcheck source=bin/fm-worker-account-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-worker-account-lib.sh"

# fm_omp_profile_read <file> | --name <name>
# Prints the profile name for a valid file pin or exact explicit name. Parses bytes before the shell can
# drop NULs or trailing newlines. Returns 0 on success, 3 when the file does
# not exist, 4 when it cannot be inspected (one error already printed), 5 when
# it is not a readable regular file, and 6 when it is malformed.
fm_omp_profile_read() {
  perl -MErrno=ENOENT -e '
    my ($f, $value) = @ARGV;
    my $body;
    if ($f eq "--name") {
      $body = $value // "";
    } else {
      unless (lstat $f) {
        exit 3 if $! == ENOENT;
        print STDERR "error: cannot inspect configuration source at $f: $!\n";
        exit 4;
      }
      (-f $f && -r _) or exit 5;
      open(my $fh, "<", $f) or exit 5;
      $body = do { local $/; <$fh> } // "";
      $body =~ s/\n\z//;
    }
    $body =~ /\A([a-z0-9][a-z0-9._-]{0,63})\z/ or exit 6;
    my $name = $1;
    $name =~ /\.\z/ and exit 6;
    $name =~ /\A(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)/ and exit 6;
    print $name;
  ' -- "$@"
}

# fm_omp_root: omp's config root, by omp's own rule (path.join of the home
# directory and PI_CONFIG_DIR, default .omp); FM_OMP_ROOT replaces it for tests.
fm_omp_root() {
  local dir=${PI_CONFIG_DIR:-.omp}
  printf '%s\n' "${FM_OMP_ROOT:-${HOME%/}/${dir#/}}"
}

# fm_omp_profile_logins <cswap-list-json> [<profile>]
# Prints "<profile><TAB><login>" for each named profile (or just the one given)
# that holds an enabled Anthropic login: cswap:<num> when cswap lists that
# login, otherwise login:<12-hex digest of login and organization>. Nothing is
# printed for a profile without one. Never prints a login itself.
fm_omp_profile_logins() {
  local list=$1 only=${2:-} dir name key
  if ! command -v sqlite3 >/dev/null 2>&1; then
    [ -z "$(find "$(fm_omp_root)/profiles" -mindepth 3 -maxdepth 3 -name agent.db 2>/dev/null | head -n 1)" ] \
      || echo "warning: sqlite3 not found; omp profile logins cannot be read, so omp profiles are not chosen by usage" >&2
    return 0
  fi
  for dir in "$(fm_omp_root)"/profiles/*/; do
    name=${dir%/}
    name=${name##*/}
    [ -z "$only" ] || [ "$name" = "$only" ] || continue
    key=$(fm_omp_db_login "$dir/agent/agent.db" "$list")
    [ -z "$key" ] || printf '%s\t%s\n' "$name" "$key"
  done
}

# fm_omp_db_login <agent.db> <cswap-list-json>
# Prints the login key of one omp agent database's enabled Anthropic login
# (the keys fm_omp_profile_logins describes), or nothing without one.
fm_omp_db_login() {
  local db=$1 list=$2 row email org num
  [ -f "$db" ] || return 0
  row=$(sqlite3 -readonly -separator $'\t' "$db" \
    "select json_extract(data,'\$.email'), json_extract(data,'\$.orgId') from auth_credentials
     where provider = 'anthropic' and disabled_cause is null order by id limit 1" 2>/dev/null) || return 0
  [ -n "$row" ] || return 0
  email=${row%%$'\t'*}
  org=${row#*$'\t'}
  num=$(printf '%s\n' "$list" | jq -r --arg e "$email" --arg o "$org" \
    'first(.accounts[]? | select((.email // "" | ascii_downcase) == ($e | ascii_downcase)
      and ($o == "" or .organizationUuid == null or .organizationUuid == $o)) | .number) // empty' 2>/dev/null)
  if [ -n "$num" ]; then
    printf 'cswap:%s\n' "$num"
  else
    printf 'login:%s\n' "$(printf '%s|%s' "$email" "$org" | tr '[:upper:]' '[:lower:]' | shasum -a 256 | cut -c1-12)"
  fi
}

# fm_omp_profile_login <profile> [<cswap-list-json>]
# Prints one profile's login key: its fm_omp_profile_logins key, or
# omp:<profile> when it holds no Anthropic login (its own budget). An empty
# profile is omp's unnamed default profile, keyed omp:default without a login.
fm_omp_profile_login() {
  local key
  if [ -n "$1" ]; then
    key=$(fm_omp_profile_logins "${2:-}" "$1" | cut -f2)
  elif command -v sqlite3 >/dev/null 2>&1; then
    key=$(fm_omp_db_login "$(fm_omp_root)/agent/agent.db" "${2:-}")
  fi
  printf '%s\n' "${key:-omp:${1:-default}}"
}

# fm_omp_cswap_list: cswap's account list for login mapping. Without cswap
# installed the list is empty and logins key by digest; an installed cswap that
# fails prints one error and returns 1, because a login mapped by digest would
# miss its cswap:<num> rules and exhausted record.
fm_omp_cswap_list() {
  if command -v cswap >/dev/null 2>&1; then
    fm_account_rules_list
  else
    printf '%s\n' '{"schemaVersion":1,"accounts":[]}'
  fi
}

# fm_omp_profile_pick <config-dir> <project-name> [<excluded-login>] [<secondmate-id>]
# Prints the profile the usage rule above chooses, or nothing when this
# machine has no named profile with an Anthropic login. A login cswap does not
# list is a candidate only without config/account-rules, whose lines name cswap
# accounts. On refusal prints one error and returns 1.
fm_omp_profile_pick() {
  local config=$1 project=$2 exclude=${3:-} mate=${4:-} list logins ranked unlisted=1 picked
  [ -n "$(find "$(fm_omp_root)/profiles" -mindepth 3 -maxdepth 3 -name agent.db 2>/dev/null | head -n 1)" ] || return 0
  list=$(fm_omp_cswap_list) || return 1
  logins=$(fm_omp_profile_logins "$list")
  [ -n "$logins" ] || return 0
  ranked=$(fm_account_rules_ranked "$config" "$project" "$list" "" "$mate") || return 1
  { [ ! -e "$config/account-rules" ] && [ ! -L "$config/account-rules" ]; } || unlisted=0
  picked=$(awk -F'\t' -v ranked="$(printf '%s' "$ranked" | tr '\n' ' ')" -v out="$(fm_login_exhausted_list | tr '\n' ' ')" \
      -v exclude="$exclude" -v unlisted="$unlisted" '
    BEGIN {
      n = split(ranked, r, " ")
      for (i = 1; i < n; i += 2) rank["cswap:" r[i]] = r[i + 1]
      m = split(out, o, " ")
      for (i = 1; i <= m; i++) gone[o[i]] = 1
    }
    $2 == exclude || ($2 in gone) { next }
    $2 ~ /^cswap:/ { if ($2 in rank) print rank[$2] "\t" $1; next }
    unlisted == 1 { print 1001 "\t" $1 }
  ' <<<"$logins" | sort -t $'\t' -k1,1n -k2,2 | head -n 1 | cut -f2)
  if [ -z "$picked" ]; then
    echo "error: no omp profile under $(fm_omp_root)/profiles has a login with usage left for '$project' (rules, usage, and exhausted logins in $(fm_login_exhausted_file) leave none${exclude:+ besides $exclude}); refusing to launch on an exhausted login" >&2
    return 1
  fi
  printf '%s\n' "$picked"
}

# fm_omp_profile_select <harness> <config-dir> <secondmate-id> [<raw-command>] [<worker-profile>] [<project-name>]
# The whole launch-time decision. Prints nothing when no profile applies: a
# harness other than omp, an unpinned raw command, or a machine with no named
# profile. An explicit worker profile is accepted only for a canonical omp
# ship/scout; otherwise only a local omp secondmate reads its pin file.
# Otherwise prints "<profile><TAB><pin|usage>". On refusal prints one error
# naming the source and returns 1. bin/fm-spawn.sh runs it before any endpoint
# exists, and bin/fm-control.sh before a relaunch stops the live agent.
fm_omp_profile_select() {
  local harness=$1 config=$2 mate=${3:-} raw=${4:-} worker=${5:-} project=${6:-} cfg name rc login picked source list
  if [ -n "$worker" ]; then
    if [ "$harness" != omp ] || [ -n "$mate" ] || [ -n "$raw" ]; then
      echo "error: --omp-profile requires a ship or scout using the canonical --harness omp launch" >&2
      return 1
    fi
    name=$(fm_omp_profile_read --name "$worker") || {
      echo "error: --omp-profile must name one valid omp profile (lowercase letters, digits, dot, underscore, hyphen; 1-64 characters, no trailing dot or reserved device name)" >&2
      return 1
    }
    source="--omp-profile pins omp profile $name"
  else
    [ "$harness" = omp ] || return 0
    if [ -n "$mate" ]; then
      cfg="$config/secondmate-accounts/$mate/omp-profile"
      name=$(fm_omp_profile_read "$cfg")
      rc=$?
    else
      rc=3
    fi
    case "$rc" in
    0) ;;
    3)
      [ -z "$raw" ] || return 0
      picked=$(fm_omp_profile_pick "$config" "$project" "" "$mate") || return 1
      [ -z "$picked" ] || printf '%s\tusage\n' "$picked"
      return 0
      ;;
    4) return 1 ;;
    5)
      echo "error: $cfg must be a readable regular file" >&2
      return 1
      ;;
    *)
      echo "error: $cfg must hold one omp profile name on a single line, matching ^[a-z0-9][a-z0-9._-]{0,63}\$, not ending in '.', and not a Windows reserved device name (con, prn, aux, nul, com0-9, lpt0-9, alone or with an extension), with no other lines or control characters" >&2
      return 1
      ;;
    esac
    if [ -n "$raw" ]; then
      echo "error: $cfg pins secondmate $mate to omp profile $name, and a raw omp launch command runs verbatim, so it cannot carry --profile; launch with --harness omp instead, or remove $cfg" >&2
      return 1
    fi
    source="$cfg pins omp profile $name"
  fi
  list=$(fm_omp_cswap_list) || return 1
  login=$(fm_omp_profile_login "$name" "$list")
  if fm_login_exhausted_list | grep -qxF "$login"; then
    picked=$(fm_omp_profile_pick "$config" "$project" "$login" "$mate") || return 1
    if [ -n "$picked" ]; then
      echo "notice: $source, whose login $login is recorded exhausted; launching on $picked by usage instead" >&2
      printf '%s\tusage\n' "$picked"
      return 0
    fi
    echo "error: $source, whose login $login is recorded exhausted, and no replacement profile has a readable Anthropic login; refusing to launch on an exhausted login" >&2
    return 1
  fi
  printf '%s\tpin\n' "$name"
}

# fm_omp_profile_restore <target-harness> <prior-harness> <kind> <meta-file>
# Restores an optional recorded worker pin only while remaining on omp:
# omp_profile_pin= (a pin the usage pick overrode), else omp_profile= unless
# omp_profile_choice=usage (a usage pick is chosen again, never restored).
# An empty field is malformed, not absent. Callers source fm-meta-lib.sh.
fm_omp_profile_restore() {
  local target=$1 prior=$2 kind=$3 meta=$4 name key=omp_profile_pin
  [ "$kind" != secondmate ] && [ "$target" = omp ] && [ "$prior" = omp ] || return 0
  if ! grep -q '^omp_profile_pin=' "$meta"; then
    ! grep -qx 'omp_profile_choice=usage' "$meta" || return 0
    key=omp_profile
    grep -q '^omp_profile=' "$meta" || return 0
  fi
  name=$(fm_meta_get "$meta" "$key")
  if ! fm_omp_profile_read --name "$name"; then
    echo "error: invalid recorded $key in $meta" >&2
    return 1
  fi
}

# fm_omp_dispatch_validate <json-file>
# After structural dispatch-schema validation, check optional omp_profile
# fields using the launch parser. Prints one diagnostic on stdout on refusal.
fm_omp_dispatch_validate() {
  local file=$1 profiles name
  profiles=$(jq -c '[((.rules // [])[] | .use), .default // empty]
    | map(if type == "array" then .[] else . end)
    | map(select(has("omp_profile")))' "$file") || return 1
  if ! jq -e 'all(.[]; .harness == "omp" and
      (.omp_profile | type == "string" and (contains("\u0000") | not)))' <<< "$profiles" >/dev/null; then
    echo 'omp_profile requires harness omp and a valid omp profile name'
    return 1
  fi
  while IFS= read -r -d '' name; do
    if ! fm_omp_profile_read --name "$name" >/dev/null; then
      echo 'omp_profile requires harness omp and a valid omp profile name'
      return 1
    fi
  done < <(jq -j '.[] | .omp_profile, "\u0000"' <<< "$profiles")
}

# fm_omp_session_file <state-dir> <task-id>
# Prints the omp session file the task's live agent last reported through its
# spawn-written extension (state/<id>.omp-session), when that file exists.
# A seat spawned before that record existed falls back to the newest session in
# omp's own folder for its profile and working directory: omp keeps sessions
# under <profile>/agent/sessions/<cwd relative to HOME, with / as ->, a layout
# tests/fm-exhaust-switch-omp-live-e2e.test.sh checks on the installed omp.
fm_omp_session_file() {
  local f x meta="$1/$2.meta" wt profile dir
  if [ -f "$1/$2.omp-session" ]; then
    f=$(head -n 1 "$1/$2.omp-session")
    case "$f" in /*.jsonl) [ -f "$f" ] && printf '%s\n' "$f" ;; *) return 1 ;; esac
    return
  fi
  [ -f "$meta" ] || return 1
  wt=$(sed -n 's/^worktree=//p' "$meta" | tail -n 1)
  [ -n "$wt" ] || return 1
  profile=$(sed -n 's/^omp_profile=//p' "$meta" | tail -n 1)
  dir="$(fm_omp_root)${profile:+/profiles/$profile}/agent/sessions/$(printf '%s' "${wt#"${HOME%/}"}" | tr '/' '-')"
  f=
  for x in "$dir"/*.jsonl; do
    [ -f "$x" ] || continue
    [ -n "$f" ] && [ ! "$x" -nt "$f" ] || f=$x
  done
  [ -n "$f" ] && printf '%s\n' "$f"
}
