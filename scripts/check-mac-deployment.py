"""Verify the Finder requirement and both native slices of the Internet app."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"\d+(?:\.\d+){0,2}", value):
        raise SystemExit(f"Missing or invalid macOS version: {value!r}")
    numbers = list(map(int, value.split(".")))
    return tuple(numbers + [0] * (3 - len(numbers)))


def deployment(binary, arch):
    text = subprocess.check_output(
        ["xcrun", "vtool", "-arch", arch, "-show-build", str(binary)], text=True
    )
    # Swift back-deployment libraries can contain a legacy macOS entry
    # alongside a separate Mac Catalyst platform in the same CPU slice.
    targets = []
    for block in text.split("Load command ")[1:]:
        if "LC_VERSION_MIN_MACOSX" in block:
            key = "version"
        elif "LC_BUILD_VERSION" in block and re.search(r"\bplatform\s+MACOS\b", block):
            key = "minos"
        else:
            continue
        entry = re.search(rf"\b{key}\s+(\S+)", block)
        targets.append(version(entry.group(1) if entry else None))
    if len(targets) != 1:
        raise SystemExit(f"{binary.name} ({arch}): expected one macOS deployment target")
    return targets[0]


def verify(app):
    contents = app / "Contents"
    with (contents / "Info.plist").open("rb") as file:
        info = plistlib.load(file)
    target = (14, 0, 0)
    declared = info.get("LSMinimumSystemVersion")
    if version(declared) != target:
        raise SystemExit(f"Expected macOS 14.0 in Info.plist, found {declared}")
    per_arch = info.get("LSMinimumSystemVersionByArchitecture", {})
    executable = contents / "MacOS" / info["CFBundleExecutable"]
    for arch in ("x86_64", "arm64"):
        if version(per_arch.get(arch, declared)) != target:
            raise SystemExit(f"Unexpected Info.plist minimum for {arch}")
        minimum = deployment(executable, arch)
        if minimum != target:
            raise SystemExit(f"{executable.name} ({arch}): expected macOS 14.0, found {minimum}")
        for library in (contents / "Frameworks").glob("*.dylib"):
            if deployment(library, arch) > target:
                raise SystemExit(f"{library.name} ({arch}) requires a newer macOS")
    print("PASS: macOS 14.0 in Info.plist, Intel and Apple silicon binaries and runtime compatibility")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
