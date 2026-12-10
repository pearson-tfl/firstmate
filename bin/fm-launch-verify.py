#!/usr/bin/env python3
"""Launch readback, independent of account selection and model policy.

Usage: fm-launch-verify.py record-claude RECEIPT GENERATION < SessionStart.json
       fm-launch-verify.py verify --help
Claude's SessionStart hook records its own config root and native transcript.
Only real assistant records after that start supply served model and effort.
Pi/pi-signed/omp extensions record the session's selected provider/model at
session_start (not launch argv); Pi also records its agent root. Their effort
and omp account identity are not verified. Other harnesses, raw commands and
provider-owned backends without this wiring remain explicitly unverified.
A missing/partial readback is never a pass or a mismatch. No model/account
rules are encoded here. A --model or --effort of `default` is unrequested,
the same as an empty value. Folders (worktree, account root) match by identity
(bin/fm_path_identity.py), never path text. Exit 0=verified, 1=mismatch, 2=unverified.
Receipts are generation-bound, atomic, private, and local to the task.
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import sys
import time

sys.dont_write_bytecode = True
from fm_path_identity import same_folder  # noqa: E402


def root(path):
    return os.path.realpath(os.path.expanduser(path))


def record_claude(path, generation):
    event = json.load(sys.stdin)
    record = dict(generation=generation, harness="claude", at=time.time(),
                  session=event.get("session_id"), cwd=event.get("cwd"),
                  transcript=event.get("transcript_path"),
                  root=root(os.environ.get("CLAUDE_CONFIG_DIR") or str(Path.home() / ".claude")))
    temp = f"{path}.{os.getpid()}.tmp"
    try:
        with os.fdopen(os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as stream:
            json.dump(record, stream)
        os.replace(temp, path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def epoch(stamp):
    try:
        return datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except (ValueError, AttributeError):
        return 0


def claude_response(record):
    try:
        with open(record.get("transcript") or "", encoding="utf-8") as stream:
            for line in stream:
                try:
                    row = json.loads(line)
                except ValueError:
                    continue  # A writer may still be appending the final line.
                if not isinstance(row, dict) or row.get("type") != "assistant":
                    continue
                message = row.get("message") or {}
                model = message.get("model")
                if (not model or model == "<synthetic>" or row.get("isApiErrorMessage")
                        or row.get("sessionId") != record.get("session")
                        or epoch(row.get("timestamp")) < record["at"]):
                    continue
                return model, row.get("effort")
    except (OSError, UnicodeError):
        pass
    return None, None


def model_matches(expected, served, harness):
    if expected == served:
        return True
    # Only Claude's documented family aliases, never fuzzy substring matching.
    if harness == "claude" and expected in ("opus", "sonnet", "haiku"):
        return served.startswith(f"claude-{expected}-")
    # Pi accepts a bare id as well as provider/id. A specified provider stays binding.
    return harness in ("pi", "pi-signed", "omp") and "/" not in expected and served.rsplit("/", 1)[-1] == expected


def inspect(args):
    try:
        record = json.loads(Path(args.receipt).read_text())
        if (record.get("generation") != args.generation or record.get("harness") != args.harness
                or not same_folder(record.get("cwd"), args.worktree)
                or (args.session and record.get("session") != args.session)):
            return {}, None, None
        if args.harness == "claude":
            model, effort = claude_response(record)
        else:
            model, effort = record.get("model"), None
        return record, model, effort
    except (OSError, ValueError, TypeError, AttributeError, KeyError):
        return {}, None, None


def verify(args):
    if args.model == "default":
        args.model = ""
    if args.effort == "default":
        args.effort = ""
    supported = args.harness in ("claude", "pi", "pi-signed", "omp")
    deadline = time.monotonic() + max(0, args.timeout)
    record, model, effort = {}, None, None
    reason = "no requested axes" if not (args.model or args.effort or args.expect_root) else "readback unavailable or incomplete"
    while supported and (args.model or args.effort or args.expect_root):
        record, model, effort = inspect(args)
        actual_root = record.get("root")
        mismatch = ((args.expect_root and actual_root and not same_folder(args.expect_root, actual_root))
                    or (args.model and model and not model_matches(args.model, model, args.harness))
                    or (args.effort and effort and args.effort != effort))
        if mismatch:
            account = args.account[6:] if args.account.startswith("cswap:") else args.account
            print(f"LAUNCH MISMATCH {args.task}: asked account={account or 'unrequested'} model={args.model or 'unrequested'}; "
                  f"served account-root={actual_root or 'unknown'} model={model or 'unknown'}. "
                  "Fix: config/account-rules or the crew-dispatch.json rule selecting this profile. "
                  f"effort asked={args.effort or 'unrequested'} served={effort or 'unknown'}.", file=sys.stderr)
            return 1
        missing = []
        if args.expect_root and not actual_root:
            missing.append("account-root")
        if args.model and not model:
            missing.append("model")
        if args.effort and not effort:
            missing.append("effort")
        if record and not missing:
            print(f"LAUNCH VERIFIED {args.task}: account-root={actual_root or 'unrequested'} model={model or 'unrequested'} effort={effort or 'unrequested'}")
            return 0
        reason = "missing " + ",".join(missing) if missing else "session identity unavailable"
        # Pi/omp have no served effort source here. Do not spend the whole
        # timeout waiting for evidence that this adapter cannot produce.
        if record and args.harness != "claude":
            break
        if time.monotonic() >= deadline:
            break
        time.sleep(min(0.1, max(0, deadline - time.monotonic())))
    if not supported:
        reason = f"{args.harness} has no native launch readback"
    print(f"LAUNCH UNVERIFIED {args.task}: {reason}; account-root={record.get('root') or 'unknown'} model={model or 'unknown'} effort={effort or 'unknown'}")
    return 2


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    recorder = sub.add_parser("record-claude")
    recorder.add_argument("receipt")
    recorder.add_argument("generation")
    check = sub.add_parser("verify")
    for name in ("receipt", "generation", "harness", "worktree", "task"):
        check.add_argument("--" + name, required=True)
    for name in ("session", "account", "expect-root", "model", "effort"):
        check.add_argument("--" + name, default="")
    check.add_argument("--timeout", type=float, default=30)
    args = parser.parse_args()
    if args.command == "record-claude":
        record_claude(args.receipt, args.generation)
        return 0
    return verify(args)


if __name__ == "__main__":
    sys.exit(main())
