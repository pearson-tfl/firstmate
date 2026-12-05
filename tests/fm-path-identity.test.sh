#!/usr/bin/env bash
# Public CLI of bin/fm_path_identity.py: one folder under two names (symlink,
# bind mount) is the same folder; a different, missing or empty one is not.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(fm_test_tmproot fm-path-identity)
same() { python3 "$ROOT/bin/fm_path_identity.py" same "$@"; }
mkdir -p "$T/real/sub" "$T/other"
ln -s "$T/real" "$T/link"
same "$T/real" "$T/link/"; expect_code 0 $? 'a symlinked name is the same folder'
same "$T/link/sub" "$T/real/sub"; expect_code 0 $? 'a folder beneath a symlinked name is the same folder'
fm_test_bind_alias_python "$T/real" "$T/bind" "$ROOT/bin/fm_path_identity.py" same "$T/bind" "$T/real"
expect_code 0 $? 'a bind-mounted name (same device and inode, different realpath) is the same folder'
same "$T/real" "$T/other"; expect_code 1 $? 'a different folder is not the same folder'
same "$T/missing" "$T/missing"; expect_code 0 $? 'a missing folder matches only its own spelling'
same "$T/missing" "$T/real"; expect_code 1 $? 'a missing folder never matches an existing one'
same "" "$T/real"; expect_code 1 $? 'an empty name matches nothing'
same "$T/real"; expect_code 2 $? 'a malformed call is a usage error'
pass 'folder identity: symlinked and bind-mounted names match; different, missing and empty names do not'
