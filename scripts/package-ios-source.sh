#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?expected an output zip path}
preset=${2:-https://remote.sosobase.com}
python3 scripts/validate-directory.py "$preset"
python3 - "$output" "$preset" <<'PRESET'
import pathlib, subprocess, sys, tempfile, zipfile
out = pathlib.Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(dir=out.parent) as work:
    source, ready = pathlib.Path(work)/"source.zip", pathlib.Path(work)/"ready.zip"
    subprocess.run(["git", "archive", "--format=zip", "--prefix=SoSoRemote/", "-o", str(source), "HEAD"], check=True)
    with zipfile.ZipFile(source) as original, zipfile.ZipFile(ready, "w") as archive:
        archive.comment = original.comment
        for entry in original.infolist():
            data = original.read(entry)
            # macOS unzip converts non-ASCII names from a DOS code page on
            # plain files from git archive, even when the UTF-8 flag is set.
            if entry.create_system == 0:
                entry.create_system = 3
                entry.external_attr = (0o40755 << 16 | 0x10) if entry.is_dir() else (0o100644 << 16)
            archive.writestr(entry, data)
        archive.writestr("SoSoRemote/账号服务.txt", sys.argv[2] + "\n")
    ready.replace(out)
PRESET
unzip -tq "$output"
python3 - "$output" "$preset" <<'CHECK'
import sys, zipfile, pathlib
with zipfile.ZipFile(sys.argv[1]) as archive:
    assert archive.read("SoSoRemote/账号服务.txt").decode().strip() == sys.argv[2]
    assert all(f.create_system == 3 for f in archive.infolist() if not f.filename.isascii())
    for file in ["安装到iPhone或iPad.command", "真机安装说明.md", "scripts/check-device-build.sh", "scripts/profile-covers.py", "scripts/development-teams.py", "scripts/validate-directory.py", "scripts/device-archive.py",
                 "OpenScreens.xcodeproj/project.pbxproj", "Vendor/rootshell-vnc/Package.swift"]:
        entry = archive.getinfo("SoSoRemote/" + file)
        assert archive.read(entry) == pathlib.Path(file).read_bytes()
        if file.endswith(".command"):
            assert (entry.external_attr >> 16) & 0o100
CHECK
