#!/usr/bin/env bash
# fm-worker-account-lib.sh - the single owner of the opt-in per-home worker
# and per-secondmate account pins: which runners can be pinned, how a pin file
# is parsed and resolved, the launch-time sign-in check under it, and the
# environment credentials a pinned Claude launch sheds.
#
# docs/configuration.md "Worker account pin" owns the operator-facing contract.
# Sourced by bin/fm-spawn.sh, bin/fm-control.sh, and bin/fm-teardown.sh.
# Orca reopen cannot re-run the launch wrap: spawn writes a pin record keyed by
# the seat working directory, the login-shell snippet in bin/fm-orca-claude-pin.sh
# exports that root as CLAUDE_CONFIG_DIR (or unsets it for a `default` record,
# the ordinary ~/.claude login), writing a record also installs that snippet
# next to the records directory, and teardown clears the record.
#
# Pinnable runners, each a credential store inside a root its vendor lets a
# process select:
#   claude          CLAUDE_CONFIG_DIR     config/claude-account
#   pi, pi-signed   PI_CODING_AGENT_DIR   config/pi-account
#
# The pin is opt-in: an absent file is no pin, and the launch keeps today's
# ambient behavior byte for byte. A present file must resolve, or the launch
# refuses; nothing falls back to an ambient or vendor-default login once a
# home has declared one. `ordinary` selects the vendor default: for Claude
# that is CLAUDE_CONFIG_DIR unset, because Claude reads $CLAUDE_CONFIG_DIR/
# .claude.json and keys its macOS Keychain entry to any CLAUDE_CONFIG_DIR that
# is set, even $HOME/.claude; for Pi it is $HOME/.pi/agent. Any other value is
# one absolute path to an existing readable, searchable directory. Firstmate
# never copies credentials or changes a global login.
#
# A Pi root can hold several provider identities, so config/pi-account names
# the root on line 1 and the providers that home may spend on line 2,
# separated by spaces. A pinned Pi launch must name its provider explicitly as
# --model <provider>/<id>, and that provider must be declared; Firstmate never
# guesses a provider for an unqualified model. The canonical launch also
# passes --provider <that provider>, because without it Pi may resolve a
# provider-prefixed model under another authenticated provider. A raw Pi
# launch command is launched verbatim and cannot receive that flag, so a home
# with config/pi-account refuses raw Pi launches. A raw Claude launch command
# runs after the pinned root and shed credentials are applied, so its own
# leading CLAUDE_CONFIG_DIR or shed-credential assignment would override the
# pin; a home with config/claude-account refuses such a command.
#
# The sign-in check asks the runner itself, with only HOME, PATH, TMPDIR,
# USER, LOGNAME, and the selected root in its environment, so a credential
# variable left in the caller cannot answer for a root that has no login:
#   Claude: `claude auth status`, which exits 0 only when signed in.
#   Pi:     `pi auth check --provider <p> --json --no-refresh`; status "ready"
#           passes. `pi auth check` loads no extensions, so it answers
#           not_ready/provider_not_found for an extension-registered provider,
#           and a Pi without the command (before 0.84.1) prints no JSON. Both
#           fall through to `pi --list-models <p>`, which lists only the models
#           a root can authenticate; a row whose provider column is exactly
#           <p> passes. --no-refresh keeps the check from rewriting a root's
#           tokens while other workers use them.
# A pinned Claude launch also unsets the environment credentials Claude ranks
# above the root's stored login, so an ambient API key or token cannot outrank
# the pin. Pi ranks a root's stored credentials above environment variables,
# and the check refuses a provider the root has not stored, so a pinned Pi
# launch unsets nothing.

_FM_WORKER_ACCOUNT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-timeout-lib.sh
. "$_FM_WORKER_ACCOUNT_LIB_DIR/fm-timeout-lib.sh"

# fm_worker_account_orca_pin_state
# Prints the directory that holds Orca Claude pin records for this HOME.
fm_worker_account_orca_pin_state() {
  printf '%s\n' "${XDG_STATE_HOME:-${HOME:-}/.local/state}/firstmate/orca-claude-pin"
}

# fm_worker_account_orca_pin_key <workdir>
# Prints the filename for the pin record of <workdir> (sha256 of the
# physical path when the directory exists).
fm_worker_account_orca_pin_key() {
  local dir=$1 canon hash
  if [ -d "$dir" ]; then
    canon=$(cd "$dir" && pwd -P) || canon=$dir
  else
    canon=$dir
  fi
  if command -v shasum >/dev/null 2>&1; then
    hash=$(printf '%s' "$canon" | shasum -a 256 | awk '{print $1}')
  elif command -v sha256sum >/dev/null 2>&1; then
    hash=$(printf '%s' "$canon" | sha256sum | awk '{print $1}')
  else
    echo "error: cannot hash the Orca Claude pin key for $dir (need shasum or sha256sum)" >&2
    return 1
  fi
  case "$hash" in
    *[!0-9a-fA-F]*|'') echo "error: cannot hash the Orca Claude pin key for $dir" >&2; return 1 ;;
  esac
  printf '%s\n' "$hash"
}

# fm_worker_account_orca_pin_install_snippet
# Copies bin/fm-orca-claude-pin.sh to firstmate/orca-claude-pin.sh next to the
# records directory, the path an Orca login shell sources.
fm_worker_account_orca_pin_install_snippet() {
  local src dest tmp state
  src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-orca-claude-pin.sh"
  [ -r "$src" ] || {
    echo "error: Orca Claude pin snippet is missing at $src" >&2
    return 1
  }
  state=$(fm_worker_account_orca_pin_state) || return 1
  dest="$(dirname "$state")/orca-claude-pin.sh"
  mkdir -p "$(dirname "$dest")" || return 1
  if [ -r "$dest" ] && command -v cmp >/dev/null 2>&1 && cmp -s "$src" "$dest"; then
    return 0
  fi
  tmp="$dest.tmp.$$"
  (umask 077; cat "$src" > "$tmp") || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$dest"
}

# fm_worker_account_orca_pin_write <workdir> <root> [config-dir project-path mate-id draft-dir]
# Optional restore context binds the login-shell wrapper to this seat only;
# fields are literal newline-free paths, not sourced shell instructions.
# The seventh field publishes the current launch's draft directory for owner
# control, whose task metadata can still describe the pre-reopen launch.
# Writes the absolute Claude config root for this seat working directory, or
# `default` for the ordinary login (CLAUDE_CONFIG_DIR unset), and installs the
# login-shell snippet next to the records.
fm_worker_account_orca_pin_write() {
  local dir=$1 root=$2 config=${3:-} project=${4:-} mate=${5:-} draft=${6:-} state key dest tmp helper
  case "$root" in
  /* | default) ;;
  *) echo "error: Orca Claude pin root must be an absolute path or 'default'" >&2; return 1 ;;
  esac
  state=$(fm_worker_account_orca_pin_state) || return 1
  key=$(fm_worker_account_orca_pin_key "$dir") || return 1
  mkdir -p "$state" || return 1
  dest="$state/$key"
  tmp="$dest.tmp.$$"
  helper="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-orca-claude-restore.sh"
  if [ -n "$config" ]; then
    case "$helper$config$dir$project$mate$draft" in *$'\n'*|*$'\r'*) return 1 ;; esac
    (umask 077; printf '%s\n' "$root" "$helper" "$dir" "$config" "$project" "$mate" "$draft" > "$tmp") || return 1
  else
    (umask 077; printf '%s\n' "$root" > "$tmp") || return 1
  fi
  mv "$tmp" "$dest" || return 1
  fm_worker_account_orca_pin_install_snippet
}

# fm_worker_account_orca_pin_draft <workdir>
# Prints the current launch's bridge directory; returns 3 for a missing or
# legacy record without it, 1 for an unsafe record/directory. Never sources it.
fm_worker_account_orca_pin_draft() {
  local state key record draft
  state=$(fm_worker_account_orca_pin_state) || return 1
  key=$(fm_worker_account_orca_pin_key "$1") || return 1
  record="$state/$key"
  [ -e "$record" ] || [ -L "$record" ] || return 3
  [ -f "$record" ] && [ -O "$record" ] && [ ! -L "$record" ] || return 1
  draft=$(sed -n '7p' "$record") || return 1
  [ -n "$draft" ] || return 3
  case "$draft" in /*) ;; *) return 1 ;; esac
  [ -d "$draft" ] && [ -O "$draft" ] && [ ! -L "$draft" ] || return 1
  printf '%s\n' "$draft"
}

# fm_worker_account_orca_pin_clear <workdir>
# Removes the pin record for this seat working directory if it exists.
fm_worker_account_orca_pin_clear() {
  local dir=$1 state key dest
  [ -n "$dir" ] || return 0
  state=$(fm_worker_account_orca_pin_state) || return 0
  key=$(fm_worker_account_orca_pin_key "$dir") || return 0
  dest="$state/$key"
  rm -f "$dest"
}

FM_WORKER_ACCOUNT_CHECK_SECONDS=${FM_WORKER_ACCOUNT_CHECK_SECONDS:-30}

# Credentials Claude Code ranks above the /login stored in its config root
# (code.claude.com/docs/en/authentication, "Authentication precedence"; the
# Claude Platform on AWS and Bedrock Mantle switches from
# code.claude.com/docs/en/env-vars).
FM_WORKER_ACCOUNT_CLAUDE_SHED="CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY CLAUDE_CODE_USE_ANTHROPIC_AWS CLAUDE_CODE_USE_MANTLE ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_PROFILE ANTHROPIC_FEDERATION_RULE_ID"

# fm_worker_account_file <harness>
# Prints the pin file name for a pinnable runner; returns 1 for any other.
fm_worker_account_file() {
  case "$1" in
  claude) printf '%s\n' claude-account ;;
  pi | pi-signed) printf '%s\n' pi-account ;;
  *) return 1 ;;
  esac
}

# fm_worker_account_read <harness> <file>
# Prints "declared<TAB>providers" for a valid pin, where declared is
# `ordinary` or the absolute path and providers is empty for Claude. The final
# newline is optional; any other control byte, including a CR, is malformed.
# Parses bytes before the shell can drop NULs or trailing newlines; paths are
# literal, never shell expressions. Returns 0 on success, 3 when the file does
# not exist, 4 when it cannot be inspected (one error already printed), 5 when
# it is not a readable regular file, and 6 when it is malformed.
fm_worker_account_read() {
  perl -MErrno=ENOENT -e '
    my ($harness, $f) = @ARGV;
    unless (lstat $f) {
      exit 3 if $! == ENOENT;
      print STDERR "error: cannot inspect configuration source at $f: $!\n";
      exit 4;
    }
    (-f $f && -r _) or exit 5;
    open(my $fh, "<", $f) or exit 5;
    my $body = do { local $/; <$fh> } // "";
    if ($harness eq "claude") {
      $body =~ /\A(ordinary|\/[^\x00-\x1f\x7f]*)\n?\z/ or exit 6;
      print $1, "\t";
    } else {
      $body =~ /\A(ordinary|\/[^\x00-\x1f\x7f]*)\n([A-Za-z0-9][A-Za-z0-9._-]*(?: +[A-Za-z0-9][A-Za-z0-9._-]*)*)\n?\z/ or exit 6;
      print $1, "\t", $2;
    }
  ' -- "$1" "$2"
}

# fm_worker_account_config <harness> <config-dir> [<secondmate-id>]
# Prints the directory containing the applicable pin. Only a missing per-mate
# file falls back to the home pin; unreadable or malformed files still select
# the override so the ordinary parser refuses them. Non-pinnable runners and
# ordinary workers keep the supplied directory unchanged.
fm_worker_account_config() {
  local harness=$1 config=$2 mate=${3:-} file candidate rc
  if [ -z "$mate" ] || ! file=$(fm_worker_account_file "$harness"); then
    printf '%s\n' "$config"
    return 0
  fi
  candidate="$config/secondmate-accounts/$mate"
  fm_worker_account_read "$harness" "$candidate/$file" >/dev/null
  rc=$?
  case "$rc" in
  3) printf '%s\n' "$config" ;;
  4) return 1 ;;
  *) printf '%s\n' "$candidate" ;;
  esac
}

# fm_worker_account_pin <harness> <config-dir> [<secondmate-id>]
# Checks whether a worker-account pin file applies to this harness/seat
# (per-secondmate pin if present, else home-wide pin). Prints the pin path and
# returns 0 whenever a pin file is present (including unreadable or malformed
# files, so callers fail closed). Returns 3 when no pin applies (absent or
# non-pinnable runner), and 1 when a pin location cannot be inspected (one
# error already printed).
fm_worker_account_pin() {
  local harness=$1 config=$2 mate=${3:-} file selected_config rc
  file=$(fm_worker_account_file "$harness") || return 3
  selected_config=$(fm_worker_account_config "$harness" "$config" "$mate") || return 1
  rc=0
  fm_worker_account_read "$harness" "$selected_config/$file" >/dev/null || rc=$?
  case "$rc" in
  3) return 3 ;;
  4) return 1 ;;
  *)
    printf '%s\n' "$selected_config/$file"
    return 0
    ;;
  esac
}

# fm_worker_account_roots_match <root-a> <root-b>
# Returns 0 when two resolved Claude account roots name the same store: both
# empty (ordinary default login with CLAUDE_CONFIG_DIR unset), or both non-empty
# paths pointing to the same folder by device/inode identity (symlinks and bind
# mounts included).
fm_worker_account_roots_match() {
  local left=$1 right=$2
  if [ -z "$left" ] && [ -z "$right" ]; then
    return 0
  fi
  if [ -z "$left" ] || [ -z "$right" ]; then
    return 1
  fi
  python3 "$_FM_WORKER_ACCOUNT_LIB_DIR/fm_path_identity.py" same "$left" "$right" >/dev/null 2>&1
}

# _fm_worker_account_identity_matches <cand-email> <cand-org> <target-email> <target-org> <target-is-org> <same-email-count>
# Returns 0 only when candidate email and organization identity unambiguously
# match the target cswap slot. Missing or mismatched organization identity on
# an organization account, or an email shared by multiple non-org slots, fails
# closed (returns 1).
_fm_worker_account_identity_matches() {
  local cand_email=$1 cand_org=$2 target_email=$3 target_org=$4 target_is_org=$5 same_email_count=$6
  [ -n "$cand_email" ] && [ -n "$target_email" ] || return 1
  [ "$cand_email" = "$target_email" ] || return 1
  if [ -n "$target_org" ] || [ "$target_is_org" = true ]; then
    [ -n "$target_org" ] && [ -n "$cand_org" ] && [ "$cand_org" = "$target_org" ] || return 1
    return 0
  fi
  [ -z "$cand_org" ] || return 1
  [ "$same_email_count" = 1 ] || return 1
  return 0
}

# _fm_worker_account_matches_cswap_session_store <pin-root> <num> <raw-email>
# Returns 0 when <pin-root> resolves by device/inode identity to cswap's own
# session store path for slot <num> under HOME's cswap backup root
# (`~/.claude-swap-backup/sessions/<num>-<slug>` or `~/.local/share/claude-swap/sessions/<num>-<slug>`,
# including symlinks to relocated profile directories). Used only as a read-only
# pre-filter for rotated-token `whoami` `unverified` results so non-cswap folders
# carrying the same email refuse before `cswap run`; final agreement still checks
# exact folder identity against `fm_account_rules_profile`.
_fm_worker_account_matches_cswap_session_store() {
  local pin_root=$1 num=$2 raw_email=$3
  [ -n "$pin_root" ] && [ -n "$num" ] && [ -n "$raw_email" ] && [ -n "${HOME:-}" ] || return 1
  python3 - "$pin_root" "$num" "$raw_email" "$HOME" <<'PY' >/dev/null 2>&1
import os, sys, unicodedata

pin_root, num, email, home = sys.argv[1:5]
slug = "".join(
    ch if (ch.isascii() and (ch.isalnum() or ch in "._-")) else "_"
    for ch in unicodedata.normalize("NFC", email)
)
for base in (
    os.path.join(home, ".claude-swap-backup"),
    os.path.join(home, ".local", "share", "claude-swap"),
):
    for name in (f"{num}-{slug}", num):
        cand = os.path.join(base, "sessions", name)
        try:
            if os.path.samefile(pin_root, cand):
                sys.exit(0)
        except OSError:
            pass
sys.exit(1)
PY
}

# fm_worker_account_pin_matches_cswap_readonly <pin-declared> <pin-root> <num>
# Read-only pre-check comparing a valid Claude pin against cswap account <num>
# without invoking `cswap run` (so a disagreeing or unproven pin never prepares
# another profile). Return codes:
#   0  proven match (ordinary pin matches active default login <num>)
#   1  mismatch or unproven read-only (refuse immediately, no profile preparation)
#   3  read-only slot/identity match (safe to verify exact folder identity via profile)
fm_worker_account_pin_matches_cswap_readonly() {
  local pin_declared=$1 pin_root=$2 num=$3
  local name list list_lines l_marker active slot_found target_email target_email_raw target_org target_is_org same_email_count
  local whoami_out whoami_rc=0 w_lines w_marker verdict cred_present cred_slot cfg_dir cfg_email cfg_org
  local -a clean=(env -i "HOME=${HOME:-}" "PATH=${PATH:-}")
  for name in TMPDIR USER LOGNAME; do
    [ -z "${!name:-}" ] || clean+=("$name=${!name}")
  done
  list=$(fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" "${clean[@]}" cswap list --json 2>/dev/null </dev/null) || list=
  l_marker=
  active=
  slot_found=unknown
  target_email=
  target_email_raw=
  target_org=
  target_is_org=false
  same_email_count=0
  if [ -n "$list" ]; then
    list_lines=$(printf '%s\n' "$list" | jq -r --argjson n "$num" '
      def opt_clean_str:
        if . == null then ""
        elif type == "string" and ((explode | any(. < 32 or . == 127)) | not) then .
        else error("invalid string")
        end;
      def opt_pos_int:
        if . == null then ""
        elif (type == "number") and (. == floor) and (. >= 1) then tostring
        else error("invalid int")
        end;
      def opt_bool:
        if . == null then "false"
        elif type == "boolean" then tostring
        else error("invalid bool")
        end;
      select(type == "object" and .schemaVersion == 1)
      | (.activeAccountNumber | opt_pos_int) as $a
      | if (.accounts | type) == "array" then
          ((.accounts | map(select(type == "object" and .number == $n)) | .[0]) // null) as $m
          | if $m == null then ["ok", $a, "0", "", "", "false", "0", ""]
            else
              ($m.email | opt_clean_str) as $em_raw
              | ($em_raw | ascii_downcase) as $em
              | ($m.organizationUuid | opt_clean_str) as $org
              | ($m.isOrganization | opt_bool) as $is_org
              | (.accounts | map(select(type == "object" and (.email | type) == "string" and ((.email | ascii_downcase) == $em) and $em != "")) | length | tostring) as $cnt
              | ["ok", $a, "1", $em, $org, $is_org, $cnt, $em_raw]
            end
        else ["ok", $a, "unknown", "", "", "false", "0", ""]
        end
      | join("\n")
    ' 2>/dev/null) || list_lines=
    if [ -n "$list_lines" ]; then
      {
        IFS= read -r l_marker || l_marker=
        IFS= read -r active || active=
        IFS= read -r slot_found || slot_found=
        IFS= read -r target_email || target_email=
        IFS= read -r target_org || target_org=
        IFS= read -r target_is_org || target_is_org=
        IFS= read -r same_email_count || same_email_count=
        IFS= read -r target_email_raw || target_email_raw=
      } <<EOF
$list_lines
EOF
      if [ "$l_marker" != ok ]; then
        active=
        slot_found=unknown
        target_email=
        target_email_raw=
        target_org=
        target_is_org=false
        same_email_count=0
      fi
    fi
  fi
  if [ "$pin_declared" = ordinary ]; then
    [ -n "$active" ] && [ "$active" = "$num" ] && return 0
    return 1
  fi
  # An explicit path pin naming the default ~/.claude directory is never a
  # cswap session store (and differs from `ordinary` on macOS Keychain hashing).
  if [ -n "${HOME:-}" ] && fm_worker_account_roots_match "$pin_root" "$HOME/.claude"; then
    return 1
  fi
  if [ "$slot_found" != 1 ]; then
    return 1
  fi
  whoami_out=$(fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" "${clean[@]}" \
    "CLAUDE_CONFIG_DIR=$pin_root" cswap whoami --json 2>/dev/null </dev/null) || whoami_rc=$?
  if [ "$whoami_rc" -ne 0 ] && [ "$whoami_rc" -ne 1 ]; then
    return 1
  fi
  w_lines=$(printf '%s\n' "$whoami_out" | jq -r '
    def opt_clean_str:
      if . == null then ""
      elif type == "string" and ((explode | any(. < 32 or . == 127)) | not) then .
      else error("invalid string")
      end;
    def opt_slot:
      if . == null then ""
      elif type == "string" then opt_clean_str
      elif (type == "number") and (. == floor) and (. >= 1) then tostring
      else error("invalid slot")
      end;
    def opt_bool:
      if . == null then "false"
      elif type == "boolean" then tostring
      else error("invalid bool")
      end;
    select(type == "object" and .schemaVersion == 1)
    | [
        "ok",
        (.verdict | opt_clean_str),
        (.credentialPresent | opt_bool),
        (.credentialSlot | opt_slot),
        (.configDir | opt_clean_str),
        ((.configEmail | opt_clean_str) | ascii_downcase),
        (.configOrgUuid | opt_clean_str)
      ]
    | join("\n")
  ' 2>/dev/null) || w_lines=
  [ -n "$w_lines" ] || return 1
  {
    IFS= read -r w_marker || w_marker=
    IFS= read -r verdict || verdict=
    IFS= read -r cred_present || cred_present=
    IFS= read -r cred_slot || cred_slot=
    IFS= read -r cfg_dir || cfg_dir=
    IFS= read -r cfg_email || cfg_email=
    IFS= read -r cfg_org || cfg_org=
  } <<EOF
$w_lines
EOF
  [ "$w_marker" = ok ] || return 1
  [ "$cred_present" = true ] || return 1
  if [ -n "$cfg_dir" ] && ! fm_worker_account_roots_match "$pin_root" "$cfg_dir"; then
    return 1
  fi
  case "$verdict" in
    agree)
      if [ -n "$cred_slot" ]; then
        case "$cred_slot" in
          *[!0-9]*) return 1 ;;
          *)
            [ "$cred_slot" = "$num" ] && return 3
            return 1
            ;;
        esac
      fi
      _fm_worker_account_identity_matches "$cfg_email" "$cfg_org" "$target_email" "$target_org" "$target_is_org" "$same_email_count" && return 3
      return 1
      ;;
    unverified)
      # A live cswap session rotates OAuth tokens in place without syncing back
      # to backup, so offline `cswap whoami` reports `unverified` with no
      # credentialSlot while still confirming credentialPresent and config
      # identity. Require device/inode agreement with cswap's slot-<num> store
      # plus unambiguous email/org identity so non-cswap dirs refuse before run.
      [ -z "$cred_slot" ] || return 1
      _fm_worker_account_matches_cswap_session_store "$pin_root" "$num" "$target_email_raw" || return 1
      _fm_worker_account_identity_matches "$cfg_email" "$cfg_org" "$target_email" "$target_org" "$target_is_org" "$same_email_count" && return 3
      return 1
      ;;
    *)
      return 1
      ;;
  esac
}

_fm_worker_account_refuse_pinned_err() {  # <pin-path> <account>
  echo "error: $1 pins this Claude seat; refusing explicit lane account $2" >&2
  return 1
}

# fm_worker_account_refuse_if_pinned <harness> <config-dir> <secondmate-id> <account> [<executable>] [<resolved-root>]
# Refuses an explicit Claude lane account whenever a worker-account pin file
# applies to this seat (or cannot be inspected) and does not resolve to the
# same Claude account root as <account>. A valid pin that names the exact same
# store as <account> is allowed; a pin naming any other store, or a malformed
# or unreadable pin, refuses as before without preparing another cswap profile.
# When <resolved-root> is omitted and profile resolution is needed to verify
# agreement, caches the resolved root in FM_WORKER_ACCOUNT_PIN_PROFILE_READY /
# FM_WORKER_ACCOUNT_PIN_PROFILE_ROOT so fm_worker_account_select prepares that
# profile at most once.
FM_WORKER_ACCOUNT_PIN_PROFILE_READY=0
FM_WORKER_ACCOUNT_PIN_PROFILE_ROOT=
fm_worker_account_refuse_if_pinned() {
  local harness=$1 config=$2 mate=$3 account=$4 executable=${5:-claude}
  local has_root=0 resolved_root=''
  if [ "$#" -ge 6 ]; then
    has_root=1
    resolved_root=$6
  fi
  FM_WORKER_ACCOUNT_PIN_PROFILE_READY=0
  FM_WORKER_ACCOUNT_PIN_PROFILE_ROOT=
  local pin_path pin_rc=0 selected_config pin_sel pin_declared pin_root num ro_rc=0 cswap_root
  pin_path=$(fm_worker_account_pin "$harness" "$config" "$mate") || pin_rc=$?
  if [ "$pin_rc" -eq 3 ]; then
    return 0
  elif [ "$pin_rc" -ne 0 ]; then
    return 1
  fi
  selected_config=$(dirname "$pin_path")
  if ! pin_sel=$(fm_worker_account_resolve "$harness" "$selected_config" "$pin_path" 2>/dev/null) || [ -z "$pin_sel" ]; then
    _fm_worker_account_refuse_pinned_err "$pin_path" "$account"
    return 1
  fi
  pin_declared=${pin_sel%%$'\t'*}
  pin_root=${pin_sel#*$'\t'}
  pin_root=${pin_root%%$'\t'*}
  case "$account" in
    cswap:[1-9]*)
      num=${account#cswap:}
      case "$num" in
        *[!0-9]*)
          _fm_worker_account_refuse_pinned_err "$pin_path" "$account"
          return 1
          ;;
      esac
      ;;
    *)
      _fm_worker_account_refuse_pinned_err "$pin_path" "$account"
      return 1
      ;;
  esac
  if [ "$has_root" -eq 1 ]; then
    fm_worker_account_roots_match "$pin_root" "$resolved_root" && return 0
    _fm_worker_account_refuse_pinned_err "$pin_path" "$account"
    return 1
  fi
  fm_worker_account_pin_matches_cswap_readonly "$pin_declared" "$pin_root" "$num" || ro_rc=$?
  case "$ro_rc" in
    0) return 0 ;;
    3) ;;
    *)
      _fm_worker_account_refuse_pinned_err "$pin_path" "$account"
      return 1
      ;;
  esac
  fm_account_rules_forbid_check "$config" "$num" || return 1
  cswap_root=$(fm_account_rules_profile "$num" "$executable" session) || return 1
  if fm_worker_account_roots_match "$pin_root" "$cswap_root"; then
    FM_WORKER_ACCOUNT_PIN_PROFILE_READY=1
    FM_WORKER_ACCOUNT_PIN_PROFILE_ROOT=$cswap_root
    return 0
  fi
  _fm_worker_account_refuse_pinned_err "$pin_path" "$account"
  return 1
}

# fm_worker_account_resolve <harness> <config-dir> <setting>
# Prints "declared<TAB>root<TAB>providers" for a valid pin, where root is the
# directory the launch selects (empty for ordinary Claude, meaning
# CLAUDE_CONFIG_DIR unset). Prints nothing and returns 0 when the runner is
# not pinnable or the home has no pin. On refusal prints one error naming the
# file and returns 1.
fm_worker_account_resolve() {
  local harness=$1 config=$2 setting=$3 file cfg token rc declared root fallback
  file=$(fm_worker_account_file "$harness") || return 0
  cfg="$config/$file"
  token=$(fm_worker_account_read "$harness" "$cfg")
  rc=$?
  case "$rc" in
  0) ;;
  3) return 0 ;;
  4) return 1 ;;
  5)
    echo "error: $setting must be a readable regular file: $cfg" >&2
    return 1
    ;;
  *)
    if [ "$file" = pi-account ]; then
      echo "error: $setting must hold 'ordinary' or one absolute path on line 1 and the providers this home may spend on line 2, separated by spaces, with no other lines or control characters: $cfg" >&2
    else
      echo "error: $setting must hold 'ordinary' or one absolute path on a single line with no control characters: $cfg" >&2
    fi
    return 1
    ;;
  esac
  declared=${token%%$'\t'*}
  root=$declared
  # shellcheck disable=SC2088  # The fallbacks are literal text for the refusal.
  case "$harness" in
  claude) fallback='~/.claude with CLAUDE_CONFIG_DIR unset' ;;
  *) fallback='~/.pi/agent' ;;
  esac
  if [ "$declared" = ordinary ]; then
    case "$harness" in
    claude) root= ;;
    *) root="${HOME:?HOME is required to resolve an ordinary Pi account}/.pi/agent" ;;
    esac
  fi
  if [ -n "$root" ] && { [ ! -d "$root" ] || [ ! -r "$root" ] || [ ! -x "$root" ]; }; then
    echo "error: $setting must name a readable, searchable existing directory (ordinary means $fallback): $cfg -> $root" >&2
    return 1
  fi
  printf '%s\t%s\t%s\n' "$declared" "$root" "${token#*$'\t'}"
}

# fm_worker_account_pi_provider <model>
# Prints the provider an explicit Pi --model <provider>/<id> names. Returns 1,
# silently, for anything else, so no caller can fall back to a guess.
fm_worker_account_pi_provider() {
  local model=$1
  case "$model" in
  */*)
    [ -n "${model%%/*}" ] && [ -n "${model#*/}" ] || return 1
    printf '%s\n' "${model%%/*}"
    ;;
  *) return 1 ;;
  esac
}

# fm_worker_account_check <harness> <declared> <root> <executable> [<provider>] [<setting>]
# Returns 0 only when the runner's own check says the selected root is signed
# in for this launch; otherwise prints one error and returns 1.
fm_worker_account_check() {
  local harness=$1 declared=$2 root=$3 executable=$4 provider=${5:-} setting=${6:-} out verdict name
  [ -n "$setting" ] || setting="config/$(fm_worker_account_file "$harness")"
  local -a clean=(env -i "HOME=${HOME:-}" "PATH=${PATH:-}")
  for name in TMPDIR USER LOGNAME; do
    [ -z "${!name:-}" ] || clean+=("$name=${!name}")
  done
  case "$harness" in
  claude)
    [ -z "$root" ] || clean+=("CLAUDE_CONFIG_DIR=$root")
    if fm_run_timed "$FM_WORKER_ACCOUNT_CHECK_SECONDS" "${clean[@]}" \
      "$executable" auth status >/dev/null 2>&1 </dev/null; then
      return 0
    fi
    if [ -n "$root" ]; then
      echo "error: $setting pins Claude workers to $root, which is not signed in (claude auth status); sign in with CLAUDE_CONFIG_DIR=$root claude, then /login, or change the pin" >&2
    else
      echo "error: $setting pins Claude workers to the ordinary account, which is not signed in (claude auth status); sign in with env -u CLAUDE_CONFIG_DIR claude, then /login, or change the pin" >&2
    fi
    return 1
    ;;
  pi | pi-signed)
    clean+=("PI_CODING_AGENT_DIR=$root")
    out=$(fm_run_timed "$FM_WORKER_ACCOUNT_CHECK_SECONDS" "${clean[@]}" \
      "$executable" auth check --provider "$provider" --json --no-refresh 2>/dev/null </dev/null)
    verdict=$(printf '%s\n' "$out" | jq -r '
      if type != "object" or (has("status") | not) then "list"
      elif .status == "ready" then "ready"
      elif .status == "not_ready" and .reason == "provider_not_found" then "list"
      else "\(.status) \(.reason // "")"
      end' 2>/dev/null)
    case "${verdict:-list}" in
    ready) return 0 ;;
    list)
      if out=$(fm_run_timed "$FM_WORKER_ACCOUNT_CHECK_SECONDS" "${clean[@]}" \
        "$executable" --list-models "$provider" 2>/dev/null </dev/null) &&
        printf '%s\n' "$out" | awk -v p="$provider" 'NR > 1 && $1 == p { found = 1; exit } END { exit !found }'; then
        return 0
      fi
      verdict="no model listed for provider $provider"
      ;;
    esac
    echo "error: $setting pins Pi workers to $declared, which is not signed in for provider '$provider' ($verdict); sign in with PI_CODING_AGENT_DIR=$root $harness, then /login, or change the pin" >&2
    return 1
    ;;
  esac
  return 0
}

# fm_worker_account_select <harness> <config-dir> <model> <executable> [<raw-command>] [<secondmate-id>] [<project-name>] [<account>]
# The whole launch-time decision. An explicit Claude lane account (`cswap:<num>`)
# refuses whenever a per-secondmate or home-wide Claude pin file applies and
# does not resolve to the same account root (checked before profile preparation
# and re-checked after the sign-in check), and otherwise passes the
# forbidden-account and sign-in checks. A Claude launch
# from a home with config/account-rules chooses through cswap
# (fm_account_rules_resolve) and then passes the same raw-command guard and
# sign-in check as a pin. Prints nothing for an unpinned runner, so
# the caller keeps today's launch unchanged. For a pinned one prints
# "declared<TAB>root<TAB>provider", where provider is the Pi launch model's
# own (empty for Claude), after the model guard and the sign-in check pass. On
# refusal prints one error and returns 1. bin/fm-spawn.sh runs it before any
# endpoint exists, and bin/fm-control.sh before a relaunch stops the live
# agent.
fm_worker_account_select() {
  local harness=$1 config=$2 model=$3 executable=$4 raw=${5:-} mate=${6:-} project=${7:-} account=${8:-}
  local selection declared root providers word provider='' selected_config setting
  selected_config=$(fm_worker_account_config "$harness" "$config" "$mate") || return 1
  setting="config/$(fm_worker_account_file "$harness")"
  [ "$selected_config" = "$config" ] || setting="$selected_config/$(fm_worker_account_file "$harness")"
  if [ "$harness" = claude ] && [ -n "$account" ]; then
    case "$account" in
      cswap:[1-9]*)
        case "${account#cswap:}" in *[!0-9]*) echo "error: malformed lane account $account" >&2; return 1 ;; esac
        ;;
      *) echo "error: malformed lane account $account" >&2; return 1 ;;
    esac
    fm_worker_account_refuse_if_pinned "$harness" "$config" "$mate" "$account" "$executable" || return 1
    if [ "${FM_WORKER_ACCOUNT_PIN_PROFILE_READY:-0}" -eq 1 ]; then
      root=$FM_WORKER_ACCOUNT_PIN_PROFILE_ROOT
    else
      root=$(fm_account_rules_allowed_profile "$config" "${account#cswap:}" "$executable") || return 1
      fm_worker_account_refuse_if_pinned "$harness" "$config" "$mate" "$account" "$executable" "$root" || return 1
    fi
    selection=$(printf '%s\t%s\t' "$account" "$root")
    setting="lane account $account"
  elif [ "$harness" = claude ] && { [ -e "$config/account-rules" ] || [ -L "$config/account-rules" ]; }; then
    setting=config/account-rules
    selection=$(fm_account_rules_resolve "$config" "$project" "$executable" "$selected_config" "$mate") || return 1
  else
    selection=$(fm_worker_account_resolve "$harness" "$selected_config" "$setting") || return 1
  fi
  if [ -z "$selection" ]; then
    [ "$selected_config" = "$config" ] && return 0
    echo "error: secondmate account pin disappeared during selection: $setting" >&2
    return 1
  fi
  declared=${selection%%$'\t'*}
  root=${selection#*$'\t'}
  providers=${root#*$'\t'}
  root=${root%%$'\t'*}
  if [ "$harness" = claude ]; then
    if [ -n "$raw" ] && [[ "$declared" == cswap:* ]]; then
      echo "error: cswap account selection requires the canonical Claude launch, not a raw command" >&2
      return 1
    fi
    for word in $raw; do
      case "$word" in
      [A-Za-z_]*=*)
        case " CLAUDE_CONFIG_DIR $FM_WORKER_ACCOUNT_CLAUDE_SHED " in
        *" ${word%%=*} "*)
          echo "error: $setting pins Claude workers, but the raw launch command sets ${word%%=*}, which would override the pinned account; remove ${word%%=*} from the raw command, or change or remove $setting" >&2
          return 1
          ;;
        esac
        ;;
      *) break ;;
      esac
    done
  else
    if [ -n "$raw" ]; then
      echo "error: $setting pins Pi workers, and a raw Pi launch command runs verbatim, so it cannot carry the pinned --provider; launch with --harness $harness and --model <provider>/<id> instead" >&2
      return 1
    fi
    provider=$(fm_worker_account_pi_provider "$model") || {
      echo "error: $setting pins Pi workers to providers ($providers), so a Pi launch needs --model <provider>/<id> naming one of them; '${model:-none}' names no provider, and Firstmate does not guess one" >&2
      return 1
    }
    case " $providers " in
    *" $provider "*) ;;
    *)
      echo "error: $setting pins Pi workers to providers ($providers), but --model '$model' names provider '$provider'" >&2
      return 1
      ;;
    esac
  fi
  fm_worker_account_check "$harness" "$declared" "$root" "$executable" "$provider" "$setting" || return 1
  if [ "$harness" = claude ] && [ -n "$account" ]; then
    fm_worker_account_refuse_if_pinned "$harness" "$config" "$mate" "$account" "$executable" "$root" || return 1
  fi
  printf '%s\t%s\t%s\n' "$declared" "$root" "$provider"
}

# fm_worker_account_claude_shed
# Prints the `env` launch prefix that unsets the environment credentials Claude
# ranks above a pinned root's stored login. The caller appends the root
# assignment, or -u CLAUDE_CONFIG_DIR for the ordinary account.
fm_worker_account_claude_shed() {
  local var prefix=env
  for var in $FM_WORKER_ACCOUNT_CLAUDE_SHED; do
    prefix="$prefix -u $var"
  done
  printf '%s\n' "$prefix"
}

# --- Rules-based Claude account selection through cswap -------------------
# docs/configuration.md "Account rules (config/account-rules)" owns the rules
# format, the ranking, and the report line; this block owns the
# mechanics. The account list is `cswap list --json` schemaVersion 1.
# When `cswap run --help` advertises --prepare-only, `cswap run <num>
# --share-history --prepare-only --json` returns the selected configDir.
# Only older cswap without that capability uses PATH interception, forwarding
# auxiliary Claude calls and capturing its zero-argument launch's root.
# Both paths require the same real Claude sign-in check before a pinned launch.
# Nothing here runs `cswap switch`.

FM_ACCOUNT_RULES_CSWAP_SECONDS=${FM_ACCOUNT_RULES_CSWAP_SECONDS:-60}

# fm_account_rules_parse <file>
# Validates the rules file and prints its directives, one per line, with
# comments and blank lines dropped. A `# limit` or `# pool` comment is still
# a directive (same as best-login.py). On a malformed line prints one error
# naming the line and returns 1.
fm_account_rules_parse() {
  perl -e '
    my $f = shift;
    open(my $fh, "<", $f) or do { print STDERR "error: cannot read account rules $f: $!\n"; exit 1 };
    my (%project, $n);
    while (my $line = <$fh>) {
      $n++;
      chomp $line;
      next if $line =~ /\A\s*\z/;
      my $body = $line;
      $body =~ s/\A\s*#\s*//;
      if ($body =~ /\Alimit\s+([1-9][0-9]*)\s+(\d+(?:\.\d+)?)\s*\z/) {
        print "limit $1 $2\n";
      } elsif ($body =~ /\Apool((?:\s+[1-9][0-9]*)+)\s*\z/) {
        print "pool", join(" ", "", split(" ", $1)), "\n";
      } elsif ($line =~ /\A\s*#/) {
        next;
      } elsif ($line =~ /\A\s*forbid((?:\s+[1-9][0-9]*)+)\s*\z/) {
        print "forbid", join(" ", "", split(" ", $1)), "\n";
      } elsif ($line =~ /\A\s*project\s+([A-Za-z0-9][A-Za-z0-9._-]*)((?:\s+[1-9][0-9]*)+)\s*\z/) {
        if ($project{lc $1}++) {
          print STDERR "error: config/account-rules line $n repeats project $1; give each project one line\n";
          exit 1;
        }
        print "project $1", join(" ", "", split(" ", $2)), "\n";
      } else {
        print STDERR "error: config/account-rules line $n is not \"forbid <num>...\", \"project <name> <num>...\", \"limit <num> <pct>\" or \"pool <num>...\": $line\n";
        exit 1;
      }
    }
  ' -- "$1"
}

# --- Exhausted logins -------------------------------------------------------
# A login that answered a long rate-limit wait is recorded here by
# bin/fm-exhaust-switch.sh, so no launch on this machine picks it until the
# wait it was given has passed, whichever home launches. cswap's own usage
# figure can be stale for days, so this observed refusal is the stronger fact.
# One line per record: "<login> <until-epoch> <recorded-epoch> <source>", where
# login is cswap:<num>, or login:<digest> / omp:<profile> for an omp login cswap
# does not list (bin/fm-omp-profile-lib.sh). The file is append-only; the
# latest unexpired line for a login wins.

fm_login_exhausted_file() {
  printf '%s\n' "${FM_EXHAUSTED_LOGINS:-${XDG_STATE_HOME:-$HOME/.local/state}/firstmate/exhausted-logins}"
}

# fm_login_exhausted_list: prints each login whose recorded wait has not passed.
fm_login_exhausted_list() {
  local f
  f=$(fm_login_exhausted_file)
  [ -f "$f" ] || return 0
  awk -v now="$(date +%s)" '$2 ~ /^[0-9]+$/ && $2 > now { print $1 }' "$f" | sort -u
}

# fm_login_exhausted_record <login> <until-epoch> <source>
fm_login_exhausted_record() {
  local f
  f=$(fm_login_exhausted_file)
  mkdir -p "$(dirname "$f")" && printf '%s %s %s %s\n' "$1" "$2" "$(date +%s)" "$3" >> "$f"
}

# fm_account_rules_list: cswap's account list, or one error and return 1.
fm_account_rules_list() {
  fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" cswap list --json 2>/dev/null </dev/null || {
    echo "error: config/account-rules needs cswap's account list, but cswap list --json failed; check that cswap is installed and on PATH" >&2
    return 1
  }
}

# fm_account_rules_ranked <config-dir> <project-name> <cswap-list-json> [<excluded-numbers>] [<secondmate-id>]
# Prints "<num> <position>" for every cswap account the rules allow the
# project, best first (position 1 is the account fm_account_rules_pick
# chooses). A `project` line sets preference order among the allowed set
# without admitting logins outside `pool` or excluding other allowed logins
# when its preferred logins are spent; a direct single-login `project <name> <num>`
# pin also keeps the ordinary 95% headroom mark for that login instead of a
# lower `limit` cap. A `pool` is the allowed set when present; without
# a pool, every login except `forbid` is allowed. Only `forbid`, a `pool`
# omission, a reached applicable `limit` (for pool launches, multi-login
# project lists, and `project secondmates`), the 95% headroom mark, an org
# spend stop, or an unexpired exhausted-login record excludes a login. An
# absent rules file allows every account.
# A non-empty fifth argument is a secondmate id: a `project secondmates`
# line then matches unless a line names this project's own folder.
# When nothing is left, prints each live-monitor refusal reason as an error.
# On malformed rules or list prints one error and returns 1.
fm_account_rules_ranked() {
  local config=$1 project=$2 list=$3 rules='' forbidden=${4:-} mate=${5:-} allowed='' pool='' ranked line name want pct
  local limits='{}' source=all alias_allowed='' name_lc um='{}' um_dir um_file now
  local monitor='{}' candidates platform helper exhausted preferred=''
  local have_rules=0 direct_project=0
  if [ -e "$config/account-rules" ] || [ -L "$config/account-rules" ]; then
    rules=$(fm_account_rules_parse "$config/account-rules") || return 1
    have_rules=1
  fi
  exhausted=$(fm_login_exhausted_list | sed -n 's/^cswap://p' | tr '\n' ' ')
  forbidden="$forbidden $exhausted"
  want=$(printf '%s' "$project" | tr '[:upper:]' '[:lower:]')
  while IFS= read -r line; do
    case "$line" in
    "forbid "*) forbidden="$forbidden ${line#forbid }" ;;
    "pool "*) pool=${line#pool } ;;
    "limit "*)
      name=${line#limit }
      pct=${name#* }
      name=${name%% *}
      limits=$(jq -cn --argjson cur "$limits" --arg n "$name" --argjson p "$pct" \
        '$cur + {($n): $p}') || return 1
      ;;
    "project "*)
      name=${line#project }
      name=${name%% *}
      name_lc=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
      if [ "$name_lc" = "$want" ]; then
        allowed=${line#"project $name "}
        source=project
        [ "$name_lc" = "secondmates" ] || direct_project=1
      elif [ -n "$mate" ] && [ "$name_lc" = "secondmates" ]; then
        alias_allowed=${line#"project $name "}
      fi
      ;;
    esac
  done <<<"$rules"
  if [ "$source" != project ] && [ -n "$alias_allowed" ]; then
    allowed=$alias_allowed
    source=project
  fi
  if [ -z "$allowed" ]; then
    allowed=$pool
    [ -z "$pool" ] || source=pool
  else
    # Project list is preference, not a cage (John, 13 Dec 2026). The pool,
    # when present, is the allowed set; project numbers outside it are not
    # added. Isolation to one login needs that login as the whole pool, not
    # merely first. A direct single-login project pin still keeps the standard
    # 95% mark instead of a lower `limit` cap. Andrew's seats prefer
    # login 2 via a home-folder project line so they do not take project
    # secondmates (John, 9 Dec 2026). Without a pool, ranked jq treats empty
    # $only as every login except forbid.
    preferred=$allowed
    allowed=$pool
  fi
  # Without a rules file (an omp profile pick) unknown usage ranks last, as
  # for an assigned account, and the Linux monitor is not consulted.
  [ "$have_rules" = 1 ] || source=project
  # Filter once: monitor candidates and final ranking share the same policy.
  list=$(printf '%s\n' "$list" | jq -ce --arg forbidden "$forbidden" --arg allowed "$allowed" '
    if .schemaVersion != 1 then error("schema") else . end
    | ($forbidden | split(" ") | map(select(. != "") | tonumber)) as $no
    | ($allowed | split(" ") | map(select(. != "") | tonumber)) as $only
    | .accounts |= map(select((.number | IN($no[])) | not)
      | select(($only | length) == 0 or (.number | IN($only[]))))
  ' 2>/dev/null) || {
    echo "error: config/account-rules needs cswap's account list in schemaVersion 1, and cswap list --json printed something else" >&2
    return 1
  }
  # Linux has no local monitor writer. Read the live Mac source only for
  # eligible unread accounts; never let lastGood or a project assignment
  # turn an unknown Linux reading into headroom. Mac selection is unchanged.
  platform=$(uname -s) || return 1
  if [ "$platform" = Linux ] && [ "$have_rules" = 1 ]; then
    candidates=$(printf '%s\n' "$list" | jq -c '
      .accounts |= map(select(.usageStatus != "ok" or (.usage.sevenDay.pct | type) != "number"))
    ') || return 1
    if [ "$(printf '%s\n' "$candidates" | jq '.accounts | length')" -gt 0 ]; then
      helper="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-account-monitor.py"
      monitor=$(printf '%s\n' "$candidates" | fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" python3 "$helper") || {
        echo 'error: config/account-rules has unknown usage: live usage monitor read failed' >&2
        return 1
      }
    fi
  fi
  # Mac's existing best-login.py fallback: $UM_DIR or the local monitor.
  um_dir="${UM_DIR:-${HOME:-}/.orca/bots/usage-monitor}"
  um_file="$um_dir/logins.json"
  now=$(date +%s) || now=
  if [ "$platform" != Linux ] && [ -n "$now" ] && [ -f "$um_file" ]; then
    um=$(jq -c --argjson now "$now" '
      if ((.epoch | type) != "number") or ($now - .epoch > 1500) then
        {}
      else
        ([.logins[]? | select((.number | type) == "number")
          | {(.number|tostring): {five: .five, seven: .seven}}]
         | add) // {}
      end
    ' "$um_file" 2>/dev/null) || um='{}'
    [ -n "$um" ] || um='{}'
  fi
  ranked=$(printf '%s\n' "$list" | jq -r \
    --arg allowed "$allowed" --arg pref "$preferred" --arg source "$source" --arg direct_project "$direct_project" --argjson limits "$limits" --argjson um "$um" --argjson monitor "$monitor" '
    ($allowed | split(" ") | map(select(. != "") | tonumber)) as $only
    | ($pref | split(" ") | map(select(. != "") | tonumber)) as $pref_nums
    | [ .accounts[]
        | . as $a
        | ($monitor[($a.number|tostring)] // null) as $remote
        | select($remote == null or $remote.reason == null)
        | (if $remote != null then {fiveHour: {pct: $remote.five}, sevenDay: {pct: $remote.seven},
             spend: (if $a.usageStatus == "ok" then $a.usage.spend else null end)}
           elif $a.usageStatus == "ok" then $a.usage else $a.lastGoodUsage end) as $src
        | (($src // {}) | .fiveHour.pct) as $raw5
        | (($src // {}) | .sevenDay.pct) as $seven
        | (
            if $a.usageStatus == "ok"
               and (($raw5 | type) != "number")
               and (($seven | type) == "number")
            then 0
            else $raw5
            end
          ) as $five
        | (($src // {}) | .spend.pct) as $spend
        | (($five | type) == "number") as $cswap5
        | (($seven | type) == "number") as $cswap7
        | ($um[($a.number|tostring)] // {}) as $umrow
        | (if (($cswap5 and $cswap7) | not)
             and (($umrow.five | type) == "number")
             and (($umrow.seven | type) == "number")
           then $umrow
           else {five: $five, seven: $seven}
           end) as $windows
        | $windows.five as $five
        | $windows.seven as $seven
        | (($five | type) == "number") as $has5
        | (($seven | type) == "number") as $has7
        | ($source == "project" and $direct_project == "1" and (($pref_nums | unique | length) == 1) and ($a.number | IN($pref_nums[]))) as $project_pin
        | (if $project_pin then 95 else ($limits[($a.number|tostring)] // 95) end) as $mark
        | (
            ($has5 and $five >= $mark)
            or ($has7 and $seven >= $mark)
            or (($spend | type) == "number" and $spend >= 100)
          ) as $over
        | (($has5 | not) or ($has7 | not)) as $unread
        | ($source == "project" and (($pref_nums | length) == 0 or ($a.number | IN($pref_nums[])))) as $assigned
        | select($over | not)
        | select(($unread | not) or $assigned)
        | {
            n: $a.number,
            live: ($a.usageStatus == "ok"),
            u: (if $has5 and $has7 then ([$five, $seven] | max) else null end)
          }
        | .tier = (if .live then 0 elif .u != null then 1 else 2 end)
        | .ord = (if ($pref_nums | length) > 0 and ($a.number | IN($pref_nums[]))
                  then ($pref_nums | index($a.number))
                  elif ($only | length) > 0
                  then (1000 + (($only | index($a.number)) // 2000))
                  else 2000 end) ]
    | sort_by([.ord, .tier, (.u // 1000), .n]) | to_entries[] | "\(.value.n) \(.key + 1)"' 2>/dev/null) || {
    echo "error: config/account-rules needs cswap's account list in schemaVersion 1, and cswap list --json printed something else" >&2
    return 1
  }
  if [ -z "$ranked" ]; then
    printf '%s\n' "$monitor" | jq -r 'to_entries[] | select(.value.reason != null)
      | "error: config/account-rules cswap account \(.key): \(.value.reason)"' >&2
    return 0
  fi
  printf '%s\n' "$ranked"
}

# fm_account_rules_pick <config-dir> <project-name> [<excluded-numbers>] [<secondmate-id>]
# Prints the cswap account number the valid rules choose for the project:
# the first account fm_account_rules_ranked lists.
# On refusal prints one error and returns 1.
fm_account_rules_pick() {
  local config=$1 project=$2 excluded=${3:-} mate=${4:-} list ranked picked
  list=$(fm_account_rules_list) || return 1
  ranked=$(fm_account_rules_ranked "$config" "$project" "$list" "$excluded" "$mate") || return 1
  picked=$(printf '%s\n' "$ranked" | awk 'NF { print $1; exit }')
  if [ -z "$picked" ]; then
    echo "error: config/account-rules allows no cswap account with headroom for project '$project' (rules, usage, and exhausted logins in $(fm_login_exhausted_file) leave none${excluded:+ besides ${excluded# }})" >&2
    return 1
  fi
  printf '%s\n' "$picked"
}

# fm_account_rules_stored_login_refused <num>
# Return 0 when cswap reports <num> as a dead stored copy, independent of
# its store layout. Ask cswap rather than guessing its stale-marker path.
# `cswap run` can still reuse a live session and pass a relaunch pre-check;
# this check must run before preparation or stopping the agent (#7098).
fm_account_rules_stored_login_refused() {
  local num=$1 list status
  [ -n "$num" ] || return 1
  list=$(fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" cswap list --json 2>/dev/null </dev/null) || return 1
  status=$(printf '%s\n' "$list" | jq -r --argjson n "$num" '
    select(.schemaVersion == 1)
    | [.accounts[] | select(.number == $n) | .usageStatus] | first // empty
  ' 2>/dev/null) || return 1
  [ "$status" = stored_credential_stale ]
}

# fm_account_rules_profile <num> <claude-executable> [session]
# Prints the Claude config root `cswap run <num>` launches that account on,
# empty when it is the default login. Passing `session` as the third argument
# resolves <num>'s isolated session profile even when <num> is currently the
# active default login, by setting CLAUDE_CONFIG_DIR to an empty probe-local
# sentinel path that cswap never treats as ~/.claude and that can never equal
# any caller pin root. On failure prints one error, return 1.
# A stale stored login is refused before `cswap run`.
fm_account_rules_profile() {
  local num=$1 executable=$2 mode=${3:-} real probe rc name help root preset=''
  if [ -n "$mode" ] && [ "$mode" != session ]; then
    echo "error: fm_account_rules_profile unknown mode '$mode'" >&2
    return 1
  fi
  if fm_account_rules_stored_login_refused "$num"; then
    echo "error: config/account-rules chose cswap account $num, but its stored login is refused (usageStatus=stored_credential_stale)" >&2
    return 1
  fi
  real=$(command -v "$executable") || {
    echo "error: config/account-rules launches Claude through cswap, but $executable is not on PATH" >&2
    return 1
  }
  probe=$(mktemp -d "${TMPDIR:-/tmp}/fm-cswap-probe.XXXXXX") || return 1
  local -a clean=(env -i "HOME=${HOME:-}" "PATH=${PATH:-}")
  for name in TMPDIR USER LOGNAME; do
    [ -z "${!name:-}" ] || clean+=("$name=${!name}")
  done
  if [ "$mode" = session ]; then
    preset="$probe/preset"
    mkdir -p "$preset" || { rm -rf "$probe"; return 1; }
    clean+=("CLAUDE_CONFIG_DIR=$preset")
  fi
  # Capability absence alone permits the legacy interception. A broken help
  # command, failed preparation or malformed response must never fall back.
  help=$(fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" "${clean[@]}" cswap run --help 2>&1 </dev/null)
  rc=$?
  printf '%s\n' "$help" > "$probe/err"
  if [ "$rc" -eq 0 ] && ! printf '%s\n' "$help" | grep -Eiq -- '^[[:space:]]*usage:[[:space:]]+(cswap|claude-swap)[[:space:]]+run([[:space:]]|$)'; then
    echo 'unreadable cswap run --help; refusing legacy profile probe' > "$probe/err"
    rc=1
  fi
  if [ "$rc" -eq 0 ]; then
    if printf '%s\n' "$help" | grep -Eq -- '^[[:space:]]*--prepare-only([[:space:],]|$)'; then
      fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" "${clean[@]}" cswap run "$num" --share-history --prepare-only --json \
        >"$probe/response" 2>"$probe/err" </dev/null
      rc=$?
      if [ "$rc" -eq 0 ]; then
        root=$(jq -ser --argjson n "$num" '
          select(length == 1) | .[0]
          | select(.schemaVersion == 1 and .accountNumber == $n)
          | .configDir | select(type == "string")
          | select(. == "" or startswith("/"))
          | select(index("\u0000") == null and index("\r") == null and index("\n") == null and index("\t") == null)
        ' "$probe/response" 2>/dev/null)
        rc=$?
        if [ "$rc" -eq 0 ]; then
          printf '%s' "$root" > "$probe/root"
        else
          echo 'invalid cswap preparation JSON (expected selected account and absolute configDir or empty default)' > "$probe/err"
        fi
      fi
    else
      # Old cswap execs the first claude on PATH. Auxiliary calls still reach
      # real Claude; only its zero-argument final launch records the root.
      # shellcheck disable=SC2016
      {
        printf '#!/usr/bin/env bash\n'
        printf 'if [ "$#" -gt 0 ]; then exec %q "$@"; fi\n' "$real"
        printf 'printf %%s "${CLAUDE_CONFIG_DIR-}" > %q\n' "$probe/root"
      } > "$probe/claude"
      chmod +x "$probe/claude"
      fm_run_timed "$FM_ACCOUNT_RULES_CSWAP_SECONDS" "${clean[@]}" "PATH=$probe:${PATH:-}" cswap run "$num" --share-history -- \
        >/dev/null 2>"$probe/err" </dev/null
      rc=$?
    fi
  fi
  if [ "$rc" -eq 0 ] && [ "$mode" = session ] && [ -f "$probe/root" ]; then
    root=$(cat "$probe/root")
    if [ -n "$root" ] && fm_worker_account_roots_match "$root" "$preset"; then
      echo 'cswap run echoed sentinel CLAUDE_CONFIG_DIR instead of resolving a session profile' > "$probe/err"
      rc=1
    fi
  fi
  if [ "$rc" -ne 0 ] || [ ! -f "$probe/root" ]; then
    echo "error: config/account-rules chose cswap account $num, but cswap run $num ($(cswap --version 2>/dev/null | head -n 1)) could not prepare $executable ($("$real" --version 2>/dev/null | head -n 1)) (exit $rc): $(tail -n 1 "$probe/err" 2>/dev/null)" >&2
    rm -rf "$probe"
    return 1
  fi
  cat "$probe/root"
  rm -rf "$probe"
}

# fm_account_rules_forbid_check <config-dir> <num>
# Checks whether config/account-rules forbids cswap account <num> (or is
# malformed) without preparing any profile.
fm_account_rules_forbid_check() {
  local config=$1 num=$2 rules line
  if [ -e "$config/account-rules" ] || [ -L "$config/account-rules" ]; then
    rules=$(fm_account_rules_parse "$config/account-rules") || return 1
    while IFS= read -r line; do
      case "$line" in
      "forbid "*)
        case " ${line#forbid } " in
        *" $num "*)
          echo "error: config/account-rules forbids cswap account $num" >&2
          return 1
          ;;
        esac
        ;;
      esac
    done <<<"$rules"
  fi
}

# fm_account_rules_allowed_profile <config-dir> <num> <claude-executable>
# The shared pre-profile guard for ranked and explicit accounts. Explicit
# accounts bypass preference ordering, but never a forbidden-account rule.
# An absent rules file keeps explicit lane accounts available without rules.
fm_account_rules_allowed_profile() {
  local config=$1 num=$2 executable=$3
  fm_account_rules_forbid_check "$config" "$num" || return 1
  fm_account_rules_profile "$num" "$executable"
}

# fm_account_rules_resolve <config-dir> <project-name> <claude-executable> <pin-config-dir> [<secondmate-id>]
# The rules counterpart of fm_worker_account_resolve: prints
# "cswap:<num><TAB>root<TAB>" or prints one error and returns 1. Refuses when
# a Claude pin file is present in <pin-config-dir>, because the rules replace it.
fm_account_rules_resolve() {
  local config=$1 project=$2 executable=$3 pin_config=$4 mate=${5:-} num root excluded=''
  if [ -e "$pin_config/claude-account" ] || [ -L "$pin_config/claude-account" ]; then
    echo "error: config/account-rules replaces the per-home Claude account setting, so $pin_config/claude-account must be removed" >&2
    return 1
  fi
  # Keep the existing headroom ranking, excluding each failed login for this
  # attempt only. Never change global credentials or retry a forbidden login.
  while num=$(fm_account_rules_pick "$config" "$project" "$excluded" "$mate"); do
    if root=$(fm_account_rules_allowed_profile "$config" "$num" "$executable") \
      && fm_worker_account_check claude "cswap:$num" "$root" "$executable" '' config/account-rules; then
      printf 'cswap:%s\t%s\t\n' "$num" "$root"
      return 0
    fi
    echo "warning: Claude account $num could not sign in; trying another allowed account with room" >&2
    excluded="$excluded $num"
  done
  return 1
}

# fm_worker_account_project <project-path>
# Prints the project name account rules match: the path's last component.
fm_worker_account_project() {
  local path=${1%/}
  printf '%s\n' "${path##*/}"
}

# fm_account_rules_report <data-dir> <task-id> <from> <to>
# Appends and prints the one report line for an account choice; from is the
# task's previous account, or none.
fm_account_rules_report() {
  local data=$1 id=$2 from=$3 to=$4 line
  line="$(date -u +%Y-%m-%dT%H:%M:%SZ) task=$id from=$from to=$to"
  if ! { mkdir -p "$data" && printf '%s\n' "$line" >> "$data/account-switches.log"; }; then
    echo "warning: could not append the account report line to $data/account-switches.log: $line" >&2
    return 0
  fi
  printf 'account-switch: %s\n' "$line"
}
