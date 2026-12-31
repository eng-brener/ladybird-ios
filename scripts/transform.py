#!/usr/bin/env python3
"""Mechanical part of the iOS port, applied to a pristine upstream checkout.

iOS and macOS share almost all of their system API, so everything upstream gates on macOS is made to cover iOS too.
Only what iOS really lacks is then handled by hand, in patches/. Being mechanical, this follows upstream's new code
without conflicts. It is idempotent.

usage: transform.py <upstream directory>
"""

import re
import subprocess
import sys
from pathlib import Path

OS_GATE = re.compile(r'target_os\s*=\s*"macos"')
# Build scripts name the target they build for. The ones that pass -mmacosx-version-min for macOS stay as they are: the
# cc crate passes the iOS equivalent itself.
BUILD_SCRIPT = (
    ('env::var("CARGO_CFG_TARGET_OS")? == "macos"', 'env::var("CARGO_CFG_TARGET_VENDOR")? == "apple"'),
    ('"linux" | "macos" | "windows"', '"linux" | "macos" | "ios" | "windows"'),
)

SKIP = ("Tests/", "Meta/Linters/", "UI/Qt/", "Utilities/")


def main():
    root = Path(sys.argv[1])
    files = subprocess.run(
        ["git", "-C", str(root), "ls-files", "*.rs", "*Cargo.toml"], check=True, capture_output=True, text=True
    ).stdout.splitlines()

    changed = 0
    for name in files:
        if name.startswith(SKIP):
            continue
        path = root / name
        text = path.read_text(encoding="utf-8")
        new = OS_GATE.sub('target_vendor = "apple"', text)
        if name.endswith("build.rs"):
            for old, replacement in BUILD_SCRIPT:
                new = new.replace(replacement, old).replace(old, replacement)
        if new != text:
            path.write_text(new, encoding="utf-8")
            changed += 1

    # The helpers are libraries on iOS, which ios/cmake/services.cmake makes. (vcpkg already overrides add_executable(),
    # and CMake can only do so once.)
    for path in sorted((root / "Services").glob("*/CMakeLists.txt")):
        text = path.read_text(encoding="utf-8")
        new = re.sub(r"^add_executable\(", "ladybird_add_executable(", text, flags=re.MULTILINE)
        if new != text:
            path.write_text(new, encoding="utf-8")
            changed += 1
    print(f"transform: {changed} files changed")


if __name__ == "__main__":
    main()
