#!/usr/bin/env python3
"""Usage: bind-alias-fixture.py REAL ALIAS SCRIPT [ARGS...]

Run SCRIPT while ALIAS, and every path beneath it, stats as REAL: the shape a
bind mount gives one folder under two names (same device and inode), which an
unprivileged test cannot mount. realpath keeps the two names apart, so only an
identity comparison treats them as one folder. Directory listing is not
aliased; only stat-based identity is.
"""
import os
import runpy
import sys

real, alias, script = sys.argv[1:4]
probe = os.stat


def stat(path, *rest, **named):
    text = os.fspath(path) if isinstance(path, (str, os.PathLike)) else path
    if isinstance(text, str) and (text == alias or text.startswith(alias + "/")):
        path = real + text[len(alias):]
    return probe(path, *rest, **named)


os.stat = stat
sys.argv = sys.argv[3:]
sys.path.insert(0, os.path.dirname(os.path.abspath(script)))
runpy.run_path(script, run_name="__main__")
