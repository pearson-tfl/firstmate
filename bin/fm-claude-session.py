#!/usr/bin/env python3
"""Verify Claude's native session identity, including process generation.

Usage: fm-claude-session.py ROOT SESSION WORKTREE [idle]
       fm-claude-session.py transcript-root SESSION ROOT [ROOT...]
Print the sole live native PID matching the exact conversation and local copy.
transcript-root prints the first config dir for the unique physical projects
store containing */<session>.jsonl (stores and local copies match by folder
identity, bin/fm_path_identity.py), or names every candidate on ambiguity:
exit 2 when more than one store holds it, 1 when none does.
Never infer a successful resume from launch arguments or rendered banners.
"""
import json
import os
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
from fm_path_identity import folder_key, same_folder  # noqa: E402


def matching(root, session, worktree, idle=False):
    found = []
    for path in (Path(root) / "sessions").glob("*.json"):
        try:
            record = json.loads(path.read_text())
            pid = int(path.stem)
            if record.get("pid") != pid or record.get("sessionId") != session:
                continue
            if not same_folder(record.get("cwd"), worktree):
                continue
            start = record.get("procStart", "").strip()
            if not start:
                continue
            # Separate columns: macOS truncates comm when lstart follows it.
            # Locale is fixed because Claude writes the C-locale ps form.
            env = dict(os.environ, LC_ALL="C")
            proc = subprocess.run(["ps", "-ww", "-p", str(pid), "-o", "comm="],
                                  capture_output=True, text=True, timeout=5, env=env)
            if proc.returncode or "claude" not in proc.stdout.strip().lower():
                continue
            if start.isdigit():
                stat = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
                if stat[19] != start:
                    continue
            else:
                live = subprocess.run(["ps", "-p", str(pid), "-o", "lstart="],
                                      capture_output=True, text=True, timeout=5, env=env)
                if live.returncode or " ".join(live.stdout.split()) != " ".join(start.split()):
                    continue
            found.append((pid, record.get("status")))
        except (OSError, ValueError, TypeError, subprocess.SubprocessError):
            continue
    if len(found) != 1:
        raise ValueError(f"expected one live Claude record for session {session} in {root}; found {len(found)}")
    pid, status = found[0]
    if idle and status != "idle":
        raise ValueError(f"Claude session {session} is {status or 'unknown'} (pid {pid}); "
                         "wait until it is idle before moving accounts; nothing was stopped")
    return pid


def transcript_roots(session, roots):
    found = []
    named = []
    seen = set()
    for raw in roots:
        if not raw:
            continue
        root = Path(raw).resolve()
        label = str(root)
        named.append(label)
        projects = (root / "projects").resolve()
        if folder_key(projects) in seen:
            continue
        seen.add(folder_key(projects))
        if not projects.is_dir():
            continue
        for child in projects.iterdir():
            if child.is_dir() and (child / (session + ".jsonl")).is_file():
                found.append(label)
                break
    return found, named


if __name__ == "__main__":
    try:
        if sys.argv[1:2] == ["transcript-root"]:
            session = sys.argv[2]
            found, named = transcript_roots(session, sys.argv[3:])
            labeled = " and ".join(named)
            if len(found) == 1:
                print(found[0])
            elif not found:
                raise ValueError(f"session {session} has no transcript in {labeled}")
            else:
                print("error: session " + session + " has transcripts in more than one config dir: "
                      + " and ".join(found), file=sys.stderr)
                sys.exit(2)
        else:
            print(matching(*sys.argv[1:4], idle=sys.argv[4:] == ["idle"]))
    except (ValueError, IndexError) as error:
        print("error: " + str(error), file=sys.stderr)
        sys.exit(1)
