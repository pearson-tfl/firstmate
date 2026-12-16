# shellcheck shell=bash
# Shared "supervision missing" predicate.
# Usage: . bin/fm-supervision-lib.sh
#
# Reports whether a firstmate home needs supervision (fm_supervision_status
# below is the single owner of that condition set), and whether its watcher has
# a fresh liveness beacon (state/.last-watcher-beat, touched every poll cycle,
# within the grace window).
# bin/fm-turnend-guard.sh uses the PID-strict fm_watcher_healthy from
# bin/fm-wake-lib.sh for its block decision. bin/fm-guard.sh uses the model-aware
# fm_watcher_supervision_verdict (also in bin/fm-wake-lib.sh), which owns what a
# live watcher process means per supervision model. The status fields here retain
# the beacon-age details used in their messages.

# Portable mtime; Linux stat lacks -f, macOS stat lacks -c.
fm_sup_stat_mtime() {
  if [ "$(uname)" = Darwin ]; then
    /usr/bin/stat -f %m "$1" 2>/dev/null
  else
    stat -c %Y "$1" 2>/dev/null
  fi
}

# fm_supervision_status <state-dir> [grace-seconds]
# Populates, for the state dir at $1:
#   FM_SUP_IN_FLIGHT      count of state/*.meta (in-flight tasks)
#   FM_SUP_SOURCES        count of registered process-to-event sources
#   FM_SUP_CHECKS         count of registered custom checks: a state/<id>.check.sh
#                         with the state/<id>.check-trust binding that
#                         bin/fm-check-register.sh writes. Task PR polls carry no
#                         such binding and are torn down with their task, and the
#                         relay shim keeps its own trust path, so neither counts
#                         here. Presence of the binding is the whole test: whether
#                         those bytes are still the registered ones is the check
#                         sweep's call at execution time, and a home whose check
#                         no longer validates needs the watcher precisely so the
#                         sweep can report the rejection instead of going quiet.
#   FM_SUP_NEEDED         true/false - in-flight work, an X-mode relay poll, a
#                         registered event source (a source is a wait on an
#                         external process, not a task, so it has no metadata),
#                         a registered custom check, or unread rows pending in
#                         state/.wake-queue
#   FM_SUP_WATCHER_FRESH  true/false - a watcher beacon within the grace window
#   FM_SUP_BEACON_DESC    human-readable beacon age, for banners ("never" if absent)
#   FM_SUP_QUEUE_PENDING  true/false - state/.wake-queue has unread records
# grace-seconds defaults to $FM_GUARD_GRACE, then 300, matching fm-guard.sh.
# Always returns 0; callers read the vars, or use fm_supervision_unhealthy below.
fm_supervision_status() {
  local state=$1 grace=${2:-${FM_GUARD_GRACE:-300}} meta source check id beat m age
  FM_SUP_IN_FLIGHT=0
  FM_SUP_NEEDED=false
  FM_SUP_WATCHER_FRESH=false
  FM_SUP_BEACON_DESC=never
  FM_SUP_QUEUE_PENDING=false

  for meta in "$state"/*.meta; do
    [ -e "$meta" ] || continue
    FM_SUP_IN_FLIGHT=$((FM_SUP_IN_FLIGHT + 1))
  done
  FM_SUP_SOURCES=0
  for source in "$state"/procevent/*.source; do
    [ -e "$source" ] || continue
    FM_SUP_SOURCES=$((FM_SUP_SOURCES + 1))
  done
  FM_SUP_CHECKS=0
  for check in "$state"/*.check.sh; do
    [ -e "$check" ] || continue
    id=${check##*/}
    id=${id%.check.sh}
    if [ "$id" = x-watch ]; then
      continue
    fi
    [ -e "$state/$id.check-trust" ] || continue
    FM_SUP_CHECKS=$((FM_SUP_CHECKS + 1))
  done
  # shellcheck disable=SC2034 # Read by callers (fm-guard.sh) after sourcing.
  [ -s "$state/.wake-queue" ] && FM_SUP_QUEUE_PENDING=true
  if [ "$FM_SUP_IN_FLIGHT" -gt 0 ] \
    || [ -f "$state/x-watch.check.sh" ] \
    || [ "$FM_SUP_SOURCES" -gt 0 ] \
    || [ "$FM_SUP_CHECKS" -gt 0 ] \
    || [ "$FM_SUP_QUEUE_PENDING" = true ]; then
    FM_SUP_NEEDED=true
  fi

  beat="$state/.last-watcher-beat"
  if [ -e "$beat" ]; then
    m=$(fm_sup_stat_mtime "$beat")
    if [ -n "$m" ]; then
      age=$(( $(date +%s) - m ))
      FM_SUP_BEACON_DESC="${age}s ago"
      [ "$age" -lt "$grace" ] && FM_SUP_WATCHER_FRESH=true
    else
      # shellcheck disable=SC2034 # Read by callers (fm-guard.sh) after sourcing.
      FM_SUP_BEACON_DESC=unknown
    fi
  fi

  return 0
}

# fm_supervision_needed <state-dir> [grace-seconds]
# Exit 0 (true) exactly when the home needs a watcher.
fm_supervision_needed() {
  fm_supervision_status "$@"
  [ "$FM_SUP_NEEDED" = true ]
}

# fm_supervision_unhealthy <state-dir> [grace-seconds]
# Exit 0 (true) exactly when supervision is needed and no watcher has a fresh
# beacon. Exit 1 (false) otherwise.
fm_supervision_unhealthy() {
  fm_supervision_status "$@"
  [ "$FM_SUP_NEEDED" = true ] && [ "$FM_SUP_WATCHER_FRESH" = false ]
}

# Stop-parked hooks (bin/fm-turnend-guard-agy.sh, bin/fm-turnend-guard-cursor.sh)
# capture each arm in state/.<harness>-park-output.<hook-pid>.<random>. Their
# EXIT trap removes it, but a hook killed outright (SIGKILL, alone or with its
# process group) runs no trap, so the next park sweeps what no live park owns.

# fm_park_output_new <state-dir> <harness>: create and print a capture file.
fm_park_output_new() {
  mktemp "$1/.$2-park-output.$$.XXXXXX"
}

# fm_park_output_sweep <state-dir> <harness> <recorded-owner-pid>
# Remove each capture file whose hook pid is not alive, and record each removal
# in state/.park-output-sweep.log (capped). A legacy file (no pid in its name)
# goes only once <recorded-owner-pid> is dead and the file is older than the
# 28800s Stop-hook timeout both harnesses register (.agents/hooks.json,
# .cursor/hooks.json), which bounds the park that made it. Sweeps serialize
# on state/.park-output-sweep.lock (bin/fm-wake-lib.sh); a busy lock skips this
# sweep for the next park.
# shortcut: a dead hook's reused pid keeps its file until that pid exits.
fm_park_output_sweep() {
  local state=$1 prefix=".$2-park-output." owner=$3 f rest pid m log tmp lock i=0
  log="$state/.park-output-sweep.log"
  lock="$state/.park-output-sweep.lock"
  while ! fm_lock_try_acquire "$lock"; do
    [ "$i" -lt 20 ] || return 0
    sleep 0.02
    i=$((i + 1))
  done
  for f in "$state/$prefix"*; do
    [ -f "$f" ] || continue
    rest=${f##*/"$prefix"}
    case "$rest" in
      *.*) pid=${rest%%.*} ;;
      *) # An unreadable mtime proves no age, so the file stays.
         m=$(fm_path_mtime "$f") && [ "$(( $(date +%s) - m ))" -gt 28800 ] || continue
         pid=$owner ;;
    esac
    case "$pid" in
      '') ;;
      *[!0-9]*) continue ;;
      *) { kill -0 "$pid" 2>/dev/null || ps -p "$pid" >/dev/null 2>&1; } && continue ;;
    esac
    rm -f "$f" 2>/dev/null || continue
    printf '%s\tremoved\t%s\towner pid %s not alive\n' "$(date +%s)" "$f" "${pid:-unrecorded}" >> "$log" 2>/dev/null || true
  done
  if [ -f "$log" ] && [ "$(wc -l < "$log")" -gt 200 ] && tmp=$(mktemp "$log.tmp.XXXXXX" 2>/dev/null); then
    tail -n 100 "$log" > "$tmp" 2>/dev/null && mv -f "$tmp" "$log" 2>/dev/null
    rm -f "$tmp" 2>/dev/null || true
  fi
  fm_lock_release "$lock"
}
