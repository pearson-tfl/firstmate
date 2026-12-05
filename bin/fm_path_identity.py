#!/usr/bin/env python3
"""Folder identity: one folder reached under two names is one folder.

Usage: fm_path_identity.py same LEFT RIGHT   exit 0 same folder, 1 not
A symlinked name resolves to the same text under realpath, but a bind-mounted
name (a host serving /home/<user> again as /Users/<user>) does not, so folders
are compared by device and inode. A name that cannot be stat'ed matches only
its own resolved spelling; an empty name matches nothing.
"""
import os
import sys


def _expand(path):
    return os.path.expanduser(os.fspath(path))


def same_folder(left, right):
    if not left or not right:
        return False
    left, right = _expand(left), _expand(right)
    try:
        return os.path.samefile(left, right)
    except OSError:
        return os.path.realpath(left) == os.path.realpath(right)


def folder_key(path):
    """A hashable identity for deduplicating folders reached under many names."""
    path = _expand(path)
    try:
        stat = os.stat(path)
        return stat.st_dev, stat.st_ino
    except OSError:
        return os.path.realpath(path)


if __name__ == "__main__":
    if len(sys.argv) != 4 or sys.argv[1] != "same":
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        sys.exit(2)
    sys.exit(0 if same_folder(sys.argv[2], sys.argv[3]) else 1)
