#!/usr/bin/env python3
"""Replaces directories of this computer in binaries, which messages of failed assertions have, with others of the same
length. Usage: erase-paths.py <app directory> <directory>..."""
import pathlib
import sys

app, *directories = sys.argv[1:]
# The longest go first, as one can be in another.
directories = sorted({d.rstrip("/").encode() for d in directories if len(d.rstrip("/")) > 1}, key=len, reverse=True)
for path in pathlib.Path(app).rglob("*"):
    if path.is_symlink() or not path.is_file():
        continue
    old = path.read_bytes()
    new = old
    for directory in directories:
        new = new.replace(directory, b"/src".ljust(len(directory), b"/")[: len(directory)])
    if new != old:
        assert len(new) == len(old)
        path.write_bytes(new)
