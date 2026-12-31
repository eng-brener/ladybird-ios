#!/usr/bin/env python3
"""Derives the iOS vcpkg manifest from upstream's vcpkg.json, so versions always follow upstream."""
import json, sys, pathlib

src, dst = map(pathlib.Path, sys.argv[1:3])
m = json.loads(src.read_text())

# Not used on iOS: UI toolkit, terminal line editing, desktop stack traces and font discovery (we use CoreText).
DROP = {"qtbase", "qtpositioning", "qtsvg", "sparkle", "libedit", "cpptrace", "libdwarf", "fontconfig", "dbus",
        "dirent", "vulkan", "vulkan-headers", "vulkan-memory-allocator"}

def convert(dep):
    if isinstance(dep, str):
        return None if dep in DROP else dep
    if dep["name"] in DROP:
        return None
    platform = dep.get("platform", "")
    if platform and "osx" not in platform and not platform.startswith("!"):
        return None
    dep = {k: v for k, v in dep.items() if k != "platform"}
    if "features" in dep:
        dep["features"] = [f for f in dep["features"]
                           if (isinstance(f, str) and f != "fontconfig")]
    # Skia's fallback for fonts that CoreText does not take. On macOS it comes along with fontconfig.
    if dep["name"] == "skia":
        dep["features"].append("freetype")
    return dep

m["dependencies"] = [d for d in map(convert, m["dependencies"]) if d]
# A tool of the build, which runs on the Mac, links this too.
m["dependencies"].append({"name": "simdutf", "host": True})
m.pop("features", None)
dst.parent.mkdir(parents=True, exist_ok=True)
text = json.dumps(m, indent=2) + "\n"
if not dst.exists() or dst.read_text() != text:
    dst.write_text(text)
