# shellcheck shell=sh
# fm-orca-claude-pin.sh - resume-time Claude pin for Orca terminals.
#
# Sourced from the login-shell startup file when ORCA_TERMINAL_HANDLE is set.
# Reads the pin record Firstmate wrote for this working directory and exports
# CLAUDE_CONFIG_DIR to that root so Orca's claude wrapper passes through
# (CLAUDE_CONFIG_DIR differs from the injected managed profile). A `default`
# record unsets it instead: the ordinary ~/.claude login needs the variable
# unset, because Claude keys its Keychain entry to any value that is set.
# Orca's wrapper otherwise treats an unset CLAUDE_CONFIG_DIR as "use the
# selected managed profile", so a matched record also unsets
# ORCA_CLAUDE_PROFILE_POINTER and ORCA_CLAUDE_INJECTED_CONFIG_DIR.
# Lookup is the path in ORCA_WORKTREE_ID (uuid::/path), then the physical cwd,
# because an Orca login shell may source this file before cwd is the seat, and
# the worktree id names the seat the terminal was launched for.
# Context-bearing records also wrap Orca's next Claude invocation with the
# seat-only account/trust preflight in bin/fm-orca-claude-restore.sh. Legacy
# root-only records retain their original behavior until their owner resumes.
# Outside Orca, or when no pin record exists, this file changes nothing.
#
# Back out: remove the source line from the login-shell startup file.
# bin/fm-worker-account-lib.sh owns writing and clearing the record.

_fm_orca_claude_pin() {
  [ -n "${ORCA_TERMINAL_HANDLE-}" ] || return 0

  _fm_orca_claude_pin_state=${XDG_STATE_HOME:-${HOME:-}/.local/state}/firstmate/orca-claude-pin
  _fm_orca_claude_pin_hash=
  if command -v shasum >/dev/null 2>&1; then
    _fm_orca_claude_pin_hash=shasum
  elif command -v sha256sum >/dev/null 2>&1; then
    _fm_orca_claude_pin_hash=sha256sum
  else
    unset _fm_orca_claude_pin_state _fm_orca_claude_pin_hash
    return 0
  fi

  _fm_orca_claude_pin_cwd=$PWD
  _fm_orca_claude_pin_wt=
  case "${ORCA_WORKTREE_ID-}" in
  *::*) _fm_orca_claude_pin_wt=${ORCA_WORKTREE_ID#*::} ;;
  esac

  _fm_orca_claude_pin_seen=
  for _fm_orca_claude_pin_cand in "$_fm_orca_claude_pin_wt" "$_fm_orca_claude_pin_cwd"; do
    [ -n "$_fm_orca_claude_pin_cand" ] || continue
    if [ -d "$_fm_orca_claude_pin_cand" ]; then
      _fm_orca_claude_pin_canon=$( ( cd -- "$_fm_orca_claude_pin_cand" && pwd -P ) 2>/dev/null) ||
        _fm_orca_claude_pin_canon=$_fm_orca_claude_pin_cand
    else
      _fm_orca_claude_pin_canon=$_fm_orca_claude_pin_cand
    fi
    [ "$_fm_orca_claude_pin_canon" = "$_fm_orca_claude_pin_seen" ] && continue
    _fm_orca_claude_pin_seen=$_fm_orca_claude_pin_canon
    if [ "$_fm_orca_claude_pin_hash" = shasum ]; then
      _fm_orca_claude_pin_key=$(printf '%s' "$_fm_orca_claude_pin_canon" | shasum -a 256 | awk '{print $1}')
    else
      _fm_orca_claude_pin_key=$(printf '%s' "$_fm_orca_claude_pin_canon" | sha256sum | awk '{print $1}')
    fi
    _fm_orca_claude_pin_file=$_fm_orca_claude_pin_state/$_fm_orca_claude_pin_key
    [ -n "$_fm_orca_claude_pin_key" ] && [ -r "$_fm_orca_claude_pin_file" ] || continue
    _fm_orca_claude_pin_root=$(sed -n '1p' "$_fm_orca_claude_pin_file")
    _fm_orca_claude_restore_helper=$(sed -n '2p' "$_fm_orca_claude_pin_file")
    case "$_fm_orca_claude_restore_helper" in
      /*)
        # Orca's bash/zsh login shells support the ownership test.
        # shellcheck disable=SC3067
        if [ -f "$_fm_orca_claude_restore_helper" ] && [ -O "$_fm_orca_claude_pin_file" ] && [ ! -L "$_fm_orca_claude_pin_file" ]; then
          _FM_ORCA_CLAUDE_RESTORE=$_fm_orca_claude_restore_helper
          _FM_ORCA_CLAUDE_PIN_RECORD=$_fm_orca_claude_pin_file
          claude() { command bash "$_FM_ORCA_CLAUDE_RESTORE" "$_FM_ORCA_CLAUDE_PIN_RECORD" "$@"; }
        fi
        ;;
    esac
    case "$_fm_orca_claude_pin_root" in
    /*)
      export CLAUDE_CONFIG_DIR="$_fm_orca_claude_pin_root"
      unset ORCA_CLAUDE_PROFILE_POINTER ORCA_CLAUDE_INJECTED_CONFIG_DIR
      break
      ;;
    default)
      unset CLAUDE_CONFIG_DIR ORCA_CLAUDE_PROFILE_POINTER ORCA_CLAUDE_INJECTED_CONFIG_DIR
      break
      ;;
    esac
  done
  unset _fm_orca_claude_pin_state _fm_orca_claude_pin_hash _fm_orca_claude_pin_cwd \
    _fm_orca_claude_pin_wt _fm_orca_claude_pin_cand _fm_orca_claude_pin_canon \
    _fm_orca_claude_pin_seen _fm_orca_claude_pin_key _fm_orca_claude_pin_file \
    _fm_orca_claude_pin_root _fm_orca_claude_restore_helper
}

_fm_orca_claude_pin
unset -f _fm_orca_claude_pin
