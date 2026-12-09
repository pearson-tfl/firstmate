#!/usr/bin/env python3
"""Read a Claude secondmate's current context without driving its lifecycle.

Usage: fm-secondmate-context.py --harness NAME --session-id ID --account-root DIR
       --limit-file FILE [--remote]
The caller supplies the current trusted home lock's session id, never the
spawn-time id (which /clear may replace), and checks it again after the read.
No project-directory encoding or newest-file heuristic is used: exactly one
projects/*/<session-id>.jsonl must exist under the recorded account root.

Output is one context object: status over_limit (tokens >= limit_tokens),
within_limit, or unknown; tokens and session_id are null without evidence.
source identifies claude-transcript or none; reason explains unknown evidence.
The limit-file configuration contract is owned by docs/configuration.md,
"Secondmate context flag".
Context is the maximum input + cache-read + cache-creation usage in the final
200 records after the latest compact_boundary. Output tokens never count.
Missing, malformed, sidechain-only, or usage-free evidence is unknown, not zero.
This command only reads regular files and emits JSON; it never writes state.
"""
import argparse
from collections import deque
import json
from pathlib import Path
import re
import stat


def regular_read(path):
    # Do not block on a FIFO masquerading as a transcript or config file.
    if not stat.S_ISREG(path.stat().st_mode):
        raise ValueError("not a regular file")
    return path.open(encoding="utf-8")


def observe(args):
    result = dict(status="unknown", tokens=None, limit_tokens=None,
                  session_id=None, source="none", reason=None)
    try:
        try:
            with regular_read(Path(args.limit_file)) as handle:
                raw = handle.read().strip()
        except FileNotFoundError:
            try:
                Path(args.limit_file).lstat()
            except FileNotFoundError:
                raw = "150000"
            else:
                raise ValueError("unreadable context limit")
        if not re.fullmatch(r"[0-9]+", raw) or int(raw) <= 0:
            raise ValueError("invalid context limit")
        result["limit_tokens"] = int(raw)
    except (OSError, UnicodeError, ValueError):
        result["reason"] = "invalid or unreadable context limit"
        return result
    if args.remote or args.harness != "claude":
        result["reason"] = "remote or unsupported harness"
        return result
    sid = args.session_id
    if not re.fullmatch(r"[A-Za-z0-9_-]+", sid) or not Path(args.account_root).is_absolute():
        result["reason"] = "current session or account root unavailable"
        return result
    result["source"] = "claude-transcript"
    try:
        candidates = list((Path(args.account_root) / "projects").glob(f"*/{sid}.jsonl"))
        if len(candidates) != 1:
            raise ValueError("current transcript missing or ambiguous")
        window = deque(maxlen=200)
        with regular_read(candidates[0]) as handle:
            for line in handle:
                record = json.loads(line)
                if not isinstance(record, dict):
                    raise ValueError("invalid transcript record")
                if record.get("type") == "system" and record.get("subtype") == "compact_boundary":
                    window.clear()
                else:
                    window.append(record)
        usage = []
        for record in window:
            if record.get("type") != "assistant" or record.get("isSidechain") or record.get("isApiErrorMessage"):
                continue
            if record.get("sessionId") != sid:
                continue
            message = record.get("message")
            u = message.get("usage") if isinstance(message, dict) else None
            if not isinstance(u, dict) or "input_tokens" not in u:
                continue
            values = [u.get(key, 0) for key in
                      ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens")]
            if any(type(value) is not int or value < 0 for value in values):
                raise ValueError("invalid usage")
            usage.append(sum(values))
        if not usage:
            raise ValueError("no current usage")
        result.update(tokens=max(usage), session_id=sid,
                      status="over_limit" if max(usage) >= result["limit_tokens"] else "within_limit")
    except (OSError, UnicodeError, ValueError):
        result["reason"] = "current transcript unavailable or has no valid usage"
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--harness", required=True)
    parser.add_argument("--session-id", required=True)
    parser.add_argument("--account-root", required=True)
    parser.add_argument("--limit-file", required=True)
    parser.add_argument("--remote", action="store_true")
    print(json.dumps(observe(parser.parse_args())))
