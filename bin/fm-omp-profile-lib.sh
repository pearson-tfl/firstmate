#!/usr/bin/env bash
# fm-omp-profile-lib.sh - the single owner of which omp profile a launch uses:
# the opt-in per-secondmate file pin and explicit ship/scout profile pin,
# their parsing, and their refusals.
#
# docs/configuration.md "Per-secondmate omp profile" owns the operator-facing
# contract. Sourced by bin/fm-spawn.sh and bin/fm-control.sh.
#
# A ship/scout pin is an explicit --omp-profile name, reused from omp_profile=
# on relaunch while the harness remains omp. It never reads secondmate files.
# config/crew-dispatch.json carries that name as omp_profile; the validator
# below shares the same name parser with spawn and control.
#
# The secondmate pin is config/secondmate-accounts/<id>/omp-profile in the launching
# (primary) home. Only a local secondmate's own omp agent reads it: ships,
# scouts, other harnesses, and remote secondmates never do, and there is no
# home-wide fallback file. It names an omp profile (`omp --profile <name>`,
# omp's own isolated auth, sessions, settings, and caches); it is independent
# of the worker account pin in bin/fm-worker-account-lib.sh, which pins a
# runner's credential root rather than an omp profile.
#
# The pin is opt-in: an absent file is no pin, and the launch keeps today's
# ambient behavior byte for byte. A present file must hold one profile name
# matching omp's own rule (omp 18.4.3: ^[a-z0-9][a-z0-9._-]{0,63}$, never
# ending in ".", never a Windows reserved device name with or without an
# extension), with an optional final newline; anything else refuses
# before any endpoint, worktree, or record exists, and nothing falls back to
# the ambient profile once the file exists. A raw omp launch command runs
# verbatim and cannot receive the flag, so a pinned mate refuses it.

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

# fm_omp_profile_select <harness> <config-dir> <secondmate-id> [<raw-command>] [<worker-profile>]
# The whole launch-time decision. Prints nothing when no profile applies.
# An explicit worker profile is accepted only for a canonical omp ship/scout;
# otherwise only a local omp secondmate reads its pin file.
# Prints the selected name. On refusal prints one error naming the source and
# returns 1. bin/fm-spawn.sh runs it before any endpoint exists, and
# bin/fm-control.sh before a relaunch stops the live agent.
fm_omp_profile_select() {
  local harness=$1 config=$2 mate=${3:-} raw=${4:-} worker=${5:-} cfg name rc
  if [ -n "$worker" ]; then
    if [ "$harness" != omp ] || [ -n "$mate" ] || [ -n "$raw" ]; then
      echo "error: --omp-profile requires a ship or scout using the canonical --harness omp launch" >&2
      return 1
    fi
    if ! fm_omp_profile_read --name "$worker"; then
      echo "error: --omp-profile must name one valid omp profile (lowercase letters, digits, dot, underscore, hyphen; 1-64 characters, no trailing dot or reserved device name)" >&2
      return 1
    fi
    return 0
  fi
  [ "$harness" = omp ] || return 0
  [ -n "$mate" ] || return 0
  cfg="$config/secondmate-accounts/$mate/omp-profile"
  name=$(fm_omp_profile_read "$cfg")
  rc=$?
  case "$rc" in
  0) ;;
  3) return 0 ;;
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
  printf '%s\n' "$name"
}

# fm_omp_profile_restore <target-harness> <prior-harness> <kind> <meta-file>
# Restores an optional recorded worker pin only while remaining on omp.
# An empty field is malformed, not absent. Callers source fm-meta-lib.sh.
fm_omp_profile_restore() {
  local target=$1 prior=$2 kind=$3 meta=$4 name
  [ "$kind" != secondmate ] && [ "$target" = omp ] && [ "$prior" = omp ] || return 0
  grep -q '^omp_profile=' "$meta" || return 0
  name=$(fm_meta_get "$meta" omp_profile)
  if ! fm_omp_profile_read --name "$name"; then
    echo "error: invalid recorded omp_profile in $meta" >&2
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
