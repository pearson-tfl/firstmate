#!/usr/bin/env python3
"""Placement for a fresh ship or scout spawn on a Mac home: registered
worker hosts in preference order (Hetzner, Dell by default).

docs/configuration.md "Dell-first placement" owns the policy; fm-spawn.sh
owns when this runs. --mac-reason takes '<category>: <specific Mac-only need>':
account (Mac-only credential), mac-config (live Mac configuration), macos-tools
(macOS-only tool or attached device), route (Mac launchd job), or john
(explicitly requested Mac session).
Prints the one-line mac_reason and exits 0 to start on the Mac; exits 1 with
the refusal on stderr. Either outcome appends one
"<UTC time> <task> mac: <reason>" or "<UTC time> <task> refused: <why>"
line to --log.
"""

import argparse
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import time
from types import SimpleNamespace

# Importing the external probe must not create files in its checkout.
sys.dont_write_bytecode = True

AHR = Path.home() / "Code/Agent-Harness-Reconfig"
TOOLS_SECONDS = 60
DEFAULT_HOST_PREFERENCE = ("hetzner-ax102", "dell")
MAC_ONLY_CATEGORIES = ("account", "mac-config", "macos-tools", "route", "john")


class Unreadable(Exception):
    """A worker host or AHR's probe of it could not be read."""


def one_line(text):
    return " ".join(str(text).split())


def mac_reason(text):
    """Require a categorized, specific Mac-only declaration, not a fallback."""
    reason = one_line(text)
    if not reason:
        return ""
    category, separator, need = reason.partition(":")
    file_reading = re.search(
        r"\bfile[- ]reading\b|\b(?:mac[- ]only|local) (?:files?|data)\b|"
        r"\bfiles? (?:in|on|at|under|from)\b|"
        r"\b(?:read|reads|reading|open|opens|opening|load|parse|scan|inspect|"
        r"consult|review|access|needs?)\b.*"
        r"(?:\b(?:files?|data|documents?|docs)\b|(?<!\w)(?:~/|/)[^\s/])",
        need, re.IGNORECASE)
    if (category not in MAC_ONLY_CATEGORIES or not separator or not need.strip()
            or file_reading):
        raise ValueError("--mac-reason requires '<category>: <specific Mac-only need>', "
                         f"category one of {', '.join(MAC_ONLY_CATEGORIES)}; "
                         "file-reading is not a Mac-only need: sync the required files "
                         "to a registered remote partner before handing off. "
                         "Remote capacity, missing routes or tools are not Mac-only reasons")
    return f"{category}: {need.strip()}"


def load_placement():
    path = AHR / "ops/claude-lane/placement.py"
    if not path.is_file():
        raise Unreadable(f"no AHR placement probe at {path}")
    spec = importlib.util.spec_from_file_location("placement", path)
    placement = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(placement)
        return placement, placement.settings()
    except (Exception, SystemExit) as exc:
        raise Unreadable(f"AHR placement probe failed to load: {exc}") from exc


def name(placement, host):
    return "Dell" if host == placement.DELL else host


def whose(placement, host):
    return "the Dell's" if host == placement.DELL else f"{host}'s"


def validate_tools(tools):
    """Reject unknown tool names even when no remote partner needs probing."""
    if not tools:
        return
    path = AHR / "ops/lane-tools/tools.json"
    try:
        known = {t["name"] for t in json.loads(path.read_text())["tools"]}
    except (OSError, ValueError, KeyError, TypeError) as exc:
        raise ValueError(f"cannot read the lane-tools list {path}: {exc}") from exc
    unknown = [t for t in tools if t not in known]
    if unknown:
        raise ValueError(f"--needs-tool {', '.join(unknown)} is not in the lane-tools "
                         f"list ({', '.join(sorted(known))}); give --mac-reason instead")


def host_lacks(placement, tools, host):
    """The validated named tools the host lacks, per its lane-tools --check line."""
    check = f"{placement.DELL_CHECKOUT}/ops/lane-tools/lane-tools.py"
    try:
        proc = subprocess.run(
            ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", host,
             "python3", check, "--check"],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=TOOLS_SECONDS)
    except subprocess.TimeoutExpired as exc:
        raise Unreadable(f"{whose(placement, host)} lane-tools --check did not answer within {TOOLS_SECONDS}s") from exc
    # --check exits 1 when an installable tool is missing; its line still stands.
    m = re.search(r": missing (.*?); gaps (.*?)(?: \(reasons in .*\))?$", proc.stdout.strip())
    if not m:
        raise Unreadable(f"{whose(placement, host)} lane-tools --check gave no line (exit {proc.returncode}: "
                         f"{one_line(proc.stderr)})")
    absent = {n for group in m.groups() for n in group.split(", ") if n != "none"}
    return [t for t in tools if t in absent]


def host_room(placement, cfg, project, host):
    """None when the host has room, else why not. Capacity only: Claude usage,
    trust and clone checks belong to AHR's own lanes, not every worker vendor."""
    args = SimpleNamespace(repo=project, account=None, codex=True, glm=None, backend=None)
    try:
        if host == placement.DELL:
            dell, why = placement.read_dell(args, cfg)
        else:
            cfg = placement.host_settings(host, cfg)
            dell, why = placement.read_host(host, args, cfg)
    except (Exception, SystemExit) as exc:
        raise Unreadable(f"{whose(placement, host)} placement probe failed: {exc}") from exc
    if dell is None:
        raise Unreadable(why)
    named = {} if host == placement.DELL else {"name": host}
    kb, disc = dell.get("mem_available_kb"), dell.get("disc_free_mb")
    if type(kb) is not int or type(disc) is not int or not placement.usable_cpu(dell):
        raise Unreadable("no usable capacity reading: " + placement.dell_readings(dell, why, cfg, **named))
    dell = {k: v for k, v in dell.items() if k not in ("repo_error", "account_error")}
    fault, detail = placement.dell_fault(dell, why, cfg, anthropic=False)
    print(f"fm-spawn: {placement.dell_readings(dell, why, cfg, **named)}", file=sys.stderr)
    return f"{fault}: {detail}" if fault else None


def registered(home):
    """(id, host, summary and scope) for each remote route in home's registry,
    read through the shared parser (bin/fm-secondmate-registry-lib.sh)."""
    reg = Path(home) / "data/secondmates.md"
    try:
        reg.lstat()
    except FileNotFoundError:
        return []
    except OSError as exc:
        raise ValueError(f"cannot read secondmate registry {reg}: {exc}") from exc
    if not reg.is_file():
        raise ValueError(f"cannot read secondmate registry {reg}: not a readable file")
    proc = subprocess.run(["bash", "-c", """. "$1" || exit 2
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    "- "*)
      secondmate_registry_parse_line "$line" || {
        printf 'malformed secondmate registry entry: %s\\n' "$line" >&2
        exit 2
      }
      if [ "$SECONDMATE_REGISTRY_REMOTE" = 1 ]; then
        case "$SECONDMATE_REGISTRY_HOST" in
          ''|-*|*[!A-Za-z0-9._-]*)
            printf 'unsafe SSH host alias for %s: %s\\n' "$SECONDMATE_REGISTRY_ID" "$SECONDMATE_REGISTRY_HOST" >&2
            exit 2
            ;;
        esac
        printf '%s\\t%s\\t%s %s\\n' "$SECONDMATE_REGISTRY_ID" "$SECONDMATE_REGISTRY_HOST" \\
          "$SECONDMATE_REGISTRY_SUMMARY" "$SECONDMATE_REGISTRY_SCOPE"
      fi
      ;;
  esac
done < "$2" || exit 2
exit 0
""", "registry", str(Path(__file__).resolve().parent / "fm-secondmate-registry-lib.sh"), str(reg)],
        capture_output=True, text=True)
    if proc.returncode:
        raise ValueError(f"cannot read secondmate registry {reg}: {one_line(proc.stderr)}")
    return [line.split("\t", 2) for line in proc.stdout.splitlines()]


def host_routes(home, task):
    """Hand-offs grouped by registered host. A local secondmate's partner is
    registered in its parent home, preferring the route that names this home."""
    routes = {}
    for sid, host, _ in registered(home):
        routes.setdefault(host, []).append(f"bin/fm-backlog-handoff.sh {sid} {task}")
    try:
        marker = dict(line.split("=", 1) for line in
                      (Path(home) / ".fm-secondmate-parent").read_text().splitlines() if "=" in line)
        me = (Path(home) / ".fm-secondmate-home").read_text().strip()
    except OSError:
        marker, me = {}, ""
    parent = marker.get("parent_home") if marker.get("route") == "local" else None
    if parent:
        theirs = {}
        for sid, host, text in registered(parent):
            theirs.setdefault(host, []).append((sid, text))
        for host, partners in theirs.items():
            mine = [p for p, text in partners if re.search(rf"\b{re.escape(me)}\b", text)] if me else []
            routes.setdefault(host, []).extend(
                f"FM_HOME={parent} bin/fm-backlog-handoff.sh {p} {task}"
                for p in (mine or [p for p, _ in partners]))
    return {host: " or ".join(commands) for host, commands in routes.items()}


def ordered_hosts(home, routes):
    """Registered hosts in the home's declared preference, then registry order."""
    path = Path(home) / "config/worker-host-preference"
    try:
        lines = path.read_text().splitlines()
    except FileNotFoundError as exc:
        if path.is_symlink():
            raise ValueError(f"cannot read {path}: {exc}") from exc
        preferred = DEFAULT_HOST_PREFERENCE
    except OSError as exc:
        raise ValueError(f"cannot read {path}: {exc}") from exc
    else:
        preferred = []
        for line in lines:
            host = line.strip()
            if not host or host.startswith("#"):
                continue
            if not re.fullmatch(r"[A-Za-z0-9._][A-Za-z0-9._-]*", host) or host in preferred:
                raise ValueError(f"{path}: expected one unique SSH host alias per line: {host!r}")
            preferred.append(host)
        if not preferred:
            raise ValueError(f"{path}: expected at least one SSH host alias")
    return [h for h in preferred if h in routes] + [h for h in routes if h not in preferred]


def refuse(placement, host, route):
    where = "the Dell" if host == placement.DELL else host
    how = f"hand it to the {name(placement, host)} partner with {route}"
    raise ValueError(f"{where} has room, so this worker belongs there: {how}. "
                     "Sync any required input files to that host before handing off. "
                     "Only a categorized --mac-reason '<category>: <specific Mac-only need>' "
                     "permits a Mac start (see --help)")


def place(args):
    """An explicit Mac-only reason, else refuse with a route or prerequisites.
    Each skipped host adds its reason; an unreadable one also warns."""
    reason = mac_reason(args.mac_reason)
    if reason:
        return reason
    routes = host_routes(args.home, args.task)
    hosts = ordered_hosts(args.home, routes)
    if not routes:
        validate_tools(args.needs_tool)
        raise ValueError(f"no remote partner registered for {args.home}; "
                         "register a remote secondmate on hetzner-ax102 or dell in "
                         "this home's data/secondmates.md (or its local parent's registry), "
                         "with host, root, home and scope plus projects and added date "
                         "using the supported secondmate provisioning path. "
                         "A missing route does not authorize a Mac start")
    placement, cfg = load_placement()
    validate_tools(args.needs_tool)
    reasons = []
    for host in hosts:
        label = name(placement, host)
        try:
            lacking = host_lacks(placement, args.needs_tool, host) if args.needs_tool else []
            if lacking:
                reasons.append(f"tool missing on {label}: " + ", ".join(lacking))
                continue
            fault = host_room(placement, cfg, args.project, host)
        except Unreadable as exc:
            reasons.append(f"{label} not readable: " + one_line(exc))
            print(f"warning: {reasons[-1]}", file=sys.stderr)
            continue
        if fault:
            reasons.append(f"{label} has no room: " + one_line(fault))
            continue
        refuse(placement, host, routes[host])
    raise ValueError("no remote worker host can take this task: " + "; ".join(reasons)
                     + ". Wait for remote capacity or repair the remote prerequisite; "
                     "this does not authorize a Mac start")


def log(path, task, outcome):
    if not path:
        return
    try:
        with open(path, "a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {task} {one_line(outcome)}\n")
    except OSError as exc:
        print(f"warning: cannot write the placement log {path}: {exc}", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", required=True)
    parser.add_argument("--task", required=True)
    parser.add_argument("--home", required=True)
    parser.add_argument("--mac-reason", default="", metavar="CATEGORY: NEED",
                        help="explicit Mac-only requirement; see categories above")
    parser.add_argument("--needs-tool", action="append", default=[])
    parser.add_argument("--log", default="")
    args = parser.parse_args()
    try:
        reason = place(args)
    except (Unreadable, ValueError) as exc:
        detail = ("worker placement not readable: " if isinstance(exc, Unreadable) else "") + str(exc)
        print(f"error: spawn refused: {detail}", file=sys.stderr)
        log(args.log, args.task, f"refused: {detail}")
        return 1
    print(f"fm-spawn: Mac start, mac_reason={reason}", file=sys.stderr)
    log(args.log, args.task, f"mac: {reason}")
    print(reason)
    return 0


if __name__ == "__main__":
    sys.exit(main())
