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


def check_resources(contents):
    # Both packages access Bundle.module at runtime. A successfully linked
    # executable alone cannot guarantee the bundles are in the disk image.
    for name, resource in (
        ("OpenScreensKit_OpenScreensUI", "CHANGELOG.md"),
        ("rootshellVNC_rootshellVNC", "zh-Hans.lproj/Localizable.strings"),
    ):
        folder = contents / "Resources" / (name + ".bundle") / "Contents"
        for file in (folder / "Info.plist", folder / "Resources" / resource):
            if not file.is_file() or not file.stat().st_size:
                raise SystemExit(f"Missing resource: {file.relative_to(contents)}")


def check_dependencies(binary, executable, arch, inherited=()):
    """Verify required non-system imports use this app's bundled libraries."""
    text = subprocess.check_output(
        ["xcrun", "otool", "-arch", arch, "-l", str(binary)], text=True
    )
    commands = re.findall(
        r"^\s*cmd (LC_\w+)\n\s*cmdsize \d+\n\s*(?:name|path) (.+?) \(offset \d+\)", text, re.M
    )
    if not commands:
        raise SystemExit(f"Cannot read load commands for {binary.name} ({arch})")

    def expand(path):
        return Path(path.replace("@executable_path", str(executable.parent))
                    .replace("@loader_path", str(binary.parent)))

    roots = [expand(path) for cmd, path in commands if cmd == "LC_RPATH"]
    roots.extend(inherited)
    for cmd, name in commands:
        if cmd not in {"LC_LOAD_DYLIB", "LC_LOAD_UPWARD_DYLIB", "LC_REEXPORT_DYLIB"}:
            continue
        if name.startswith(("/usr/lib/", "/System/Library/")):
            continue
        if name.startswith("@rpath/"):
            candidates = [root / name[7:] for root in roots]
        else:
            candidates = [expand(name)]
        if not any(executable.parent.parent in p.resolve().parents and p.is_file() for p in candidates):
            raise SystemExit(f"{binary.name} ({arch}): missing bundled dependency {name}")
    return roots


def verify(app):
    contents = app.resolve() / "Contents"
    with (contents / "Info.plist").open("rb") as file:
        info = plistlib.load(file)
    target = (14, 0, 0)
    declared = info.get("LSMinimumSystemVersion")
    if version(declared) != target:
        raise SystemExit(f"Expected macOS 14.0 in Info.plist, found {declared}")
    per_arch = info.get("LSMinimumSystemVersionByArchitecture", {})
    executable = contents / "MacOS" / info["CFBundleExecutable"]
    frameworks = contents / "Frameworks"
    libraries = list(frameworks.rglob("*.dylib"))
    libraries.extend(f / f.stem for f in frameworks.rglob("*.framework"))
    for arch in ("x86_64", "arm64"):
        if version(per_arch.get(arch, declared)) != target:
            raise SystemExit(f"Unexpected Info.plist minimum for {arch}")
        minimum = deployment(executable, arch)
        if minimum != target:
            raise SystemExit(f"{executable.name} ({arch}): expected macOS 14.0, found {minimum}")
        roots = check_dependencies(executable, executable, arch)
        for library in libraries:
            if deployment(library, arch) > target:
                raise SystemExit(f"{library.name} ({arch}) requires a newer macOS")
            check_dependencies(library.resolve(), executable, arch, roots)
    check_resources(contents)
    print("PASS: macOS 14.0 in Info.plist and both CPUs, bundled dependencies and UI resources")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
