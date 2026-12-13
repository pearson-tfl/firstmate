#!/usr/bin/env python3
"""Place Mac/Dell ships and scouts via registered worker hosts.
--dell permits local fallback below load 12, checked again with --check-dell-load.
The Mac requires an explicit reason identifying a Mac-only resource.
--mac-reason takes '<category>: <specific Mac-only need>':
account (Mac-only credential), mac-config (live Mac configuration), macos-tools
(macOS-only tool or attached device), route (Mac launchd job), or john
(explicitly requested Mac session); the need must still name the resource.
--recorded-reason rechecks automatic placement outcomes instead of treating
those prior results as explicit declarations; other recorded text must meet
the current --mac-reason syntax.
docs/configuration.md "Dell-first placement" owns the decision; fm-spawn.sh
owns when this runs, and fm-control.sh runs the same relaunch check before
stopping the agent it replaces. Prints the validated one-line mac_reason and exits 0
to start on the Mac (empty stdout on Dell); exits 1 with the refusal on stderr.
Appends "<UTC time> <task> mac: <reason>", "dell: local launch" or "refused: <why>"
line to --log.
"""

import argparse
import importlib.util
import json
import math
import os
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
MAC_REASON_FORM = "'<category>: <specific Mac-only need>'"


class Unreadable(Exception):
    """A worker host or AHR's probe of it could not be read."""


def one_line(text):
    return " ".join(str(text).split())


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


def validate_tools(tools, local_dell=False):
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
        remedy = "correct or omit --needs-tool" if local_dell else "give --mac-reason instead"
        raise ValueError(f"--needs-tool {', '.join(unknown)} is not in the lane-tools "
                         f"list ({', '.join(sorted(known))}); {remedy}")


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


def refuse(placement, host, route, local_dell=False):
    where = "the Dell" if host == placement.DELL else host
    how = f"hand it to the {name(placement, host)} partner with {route}"
    message = f"{where} has room, so this worker belongs there: {how}"
    if not local_dell:
        message += (f". To start it on the Mac, give --mac-reason {MAC_REASON_FORM} "
                    "identifying a Mac-only resource. Use --needs-tool <tool> to "
                    "filter remote hosts by a required lane tool, not to authorize the Mac")
    raise ValueError(message)


def mac_resource(reason):
    """Recognize a stated local dependency, not a scheduling justification.

    This checks the declaration, not its truth: the caller still owns proving
    that the named resource is needed. A worker vendor, charter, missing clone
    or partner, deadline and remote capacity are not resources on their own.
    """
    # These resources are specific to macOS even without the word "Mac".
    if re.search(r"\b(?:launchd|launchctl|keychain)\b", reason, re.I):
        return True
    if re.search(r"\bOrca(?:['’]s)?\s+(?:desktop|browser|window|tabs?|panes?|sidebar)\b", reason, re.I):
        return True
    if re.search(r"/(?:System/)?Applications/[^;\n]+\.app\b", reason):
        return True
    if not re.search(r"\b(?:Mac|macOS|Darwin)\b", reason, re.I):
        return False
    # A local private/live input or machine operation, not a clone of source.
    local = re.search(r"\b(?:only|local|live|saved|own|John['’]s)\b|Mac[- ]only|Mac['’]s|~/|/Users/", reason, re.I)
    resource = re.search(
        r"\b(?:files?|folders?|disk|directories|transcripts?|mailboxes?|"
        r"process(?:es)?|CPU|swap|Documents|Desktop|Downloads|"
        r"credentials?|keychain|launchd|launchctl)\b|"
        r"\b(?:home|config|data|logs?|state)\b.{0,80}\b(?:only|live|local)\b|"
        r"\b(?:only|live|local)\b.{0,80}\b(?:home|config|data|logs?|state)\b",
        reason, re.I)
    dependency = re.search(
        r"\b(?:reads?|inspects?|edits?|writes?|installs?|samples?|measures?|"
        r"inventories|reproduces?|drives?|captures?|frees?|moves?|retires?)\b|"
        r"Mac[- ]only\s+(?:private\s+)?(?:files?|config|data|logs?|state)\b|"
        r"\bprivate\s+files?\b",
        reason, re.I)
    if local and resource and dependency:
        return True
    if re.search(r"\b(?:Orca|Codex|ChatGPT|Teams|Notion|Outlook|WhatsApp)\b.{0,40}"
                 r"\b(?:app|desktop|GUI|browser)\b", reason, re.I):
        return True
    # A named signed-in app/MCP session is different from a worker CLI choice.
    return bool(re.search(
        r"\b(?:Outlook|Gmail|WhatsApp|Teams|Notion|ntn|mcpc|MCP|1Password|"
        r"cswap|Wrangler|rclone)\b", reason, re.I) and re.search(
        r"\b(?:login|signed[- ]in|session|auth|credentials?|mail|mailboxes?|server|store)\b",
        reason, re.I))


def mac_reason(text):
    """A categorized, nonempty Mac-only declaration whose need names its resource."""
    reason = one_line(text)
    if not reason:
        return ""
    category, separator, need = reason.partition(":")
    need = need.strip()
    if category not in MAC_ONLY_CATEGORIES or not separator or not need:
        raise ValueError(f"--mac-reason requires {MAC_REASON_FORM}, "
                         f"category one of {', '.join(MAC_ONLY_CATEGORIES)}")
    if not mac_resource(need):
        raise ValueError("--mac-reason must identify a Mac-only resource "
                         "(local private files, a live Mac process/launchd job, "
                         "GUI, or a named Mac login/MCP session); a missing partner "
                         "or clone, charter, C8, worker CLI preference, urgency or "
                         "remote capacity is not enough. Route ordinary work to "
                         "hetzner-ax102, then Dell; report provisioning blockers")
    return f"{category}: {need}"


def check_dell_load():
    """A fresh local load reading, independent of the remote room probe."""
    try:
        load = os.getloadavg()[0]
    except OSError as exc:
        raise ValueError(f"cannot read Dell 1-minute load: {exc}") from exc
    if not math.isfinite(load) or load < 0 or load >= 12:
        raise ValueError(f"Dell 1-minute load {load:g}; launch requires load below 12")
    return ""


def place(args):
    """Use shared remote placement; only the Dell permits a local fallback."""
    reason = one_line(args.mac_reason)
    if args.recorded_reason and (reason == "no remote partner registered" or re.match(
            r"^(?:tool missing on [^:]+:|[^:]+ has no room:|[^:]+ not readable:|"
            r"worker placement not readable:)", reason)):
        # Prior capacity/tool/probe results are evidence, not standing Mac permission.
        reason = ""
    reason = "" if args.dell else mac_reason(reason)
    if reason:
        return reason
    routes = host_routes(args.home, args.task)
    hosts = [h for h in ordered_hosts(args.home, routes) if not args.dell or h != "dell"]
    if not routes and not args.dell:
        validate_tools(args.needs_tool)
        raise ValueError(f"no remote partner registered for home {args.home}; "
                         "report the missing Hetzner/Dell partner instead of launching "
                         "ordinary work on the Mac; --mac-reason must name a Mac-only resource")
    placement, cfg = load_placement() if hosts else (None, None)
    validate_tools(args.needs_tool, args.dell)
    reasons = []
    unreadable = False
    for host in hosts:
        label = name(placement, host)
        try:
            lacking = host_lacks(placement, args.needs_tool, host) if args.needs_tool else []
            if lacking:
                reasons.append(f"tool missing on {label}: " + ", ".join(lacking))
                continue
            fault = host_room(placement, cfg, args.project, host)
        except Unreadable as exc:
            unreadable = True
            reasons.append(f"{label} not readable: " + one_line(exc))
            print(f"warning: {reasons[-1]}", file=sys.stderr)
            continue
        if fault:
            reasons.append(f"{label} has no room: " + one_line(fault))
            continue
        refuse(placement, host, routes[host], args.dell)
    if args.dell:
        return check_dell_load()
    if unreadable:
        raise Unreadable("; ".join(reasons))
    raise ValueError("; ".join(reasons) + "; no remote worker host is usable; "
                     "defer ordinary work or report the blocker, not a Mac fallback. "
                     "Mac-only work requires --mac-reason naming its resource")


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
    parser.add_argument("--dell", action="store_true", help="place a launch from the Dell home")
    parser.add_argument("--check-dell-load", action="store_true", help="recheck local load just before launch")
    parser.add_argument("--project", required=True)
    parser.add_argument("--task", required=True)
    parser.add_argument("--home", required=True)
    parser.add_argument("--mac-reason", default="", metavar="CATEGORY: NEED",
                        help="explicit Mac-only requirement; see categories above")
    parser.add_argument("--recorded-reason", action="store_true",
                        help="re-evaluate an automatic recorded placement outcome on relaunch")
    parser.add_argument("--needs-tool", action="append", default=[])
    parser.add_argument("--log", default="")
    args = parser.parse_args()
    try:
        reason = check_dell_load() if args.check_dell_load else place(args)
    except (Unreadable, ValueError) as exc:
        detail = str(exc)
        if isinstance(exc, Unreadable):
            detail = ("worker placement not readable: " + one_line(exc)
                      + "; repair the worker-host connection or AHR placement probe and retry"
                      + ("" if args.dell else f", or give --mac-reason {MAC_REASON_FORM}"))
        print(f"error: spawn refused: {detail}", file=sys.stderr)
        log(args.log, args.task, f"refused: {detail}")
        return 1
    if args.check_dell_load:
        return 0
    if args.dell:
        log(args.log, args.task, "dell: local launch")
    else:
        print(f"fm-spawn: Mac start, mac_reason={reason}", file=sys.stderr)
        log(args.log, args.task, f"mac: {reason}")
        print(reason)
    return 0


if __name__ == "__main__":
    sys.exit(main())
