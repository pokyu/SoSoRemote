#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?expected an output zip path}
git archive --format=zip --prefix=SoSoRemote/ -o "$output" HEAD
unzip -tq "$output"
python3 - "$output" <<'CHECK'
import sys, zipfile, pathlib
with zipfile.ZipFile(sys.argv[1]) as archive:
    for file in ["安装到iPhone或iPad.command", "真机安装说明.md", "scripts/check-device-build.sh", "scripts/profile-covers.py",
                 "OpenScreens.xcodeproj/project.pbxproj", "Vendor/rootshell-vnc/Package.swift"]:
        entry = archive.getinfo("SoSoRemote/" + file)
        assert archive.read(entry) == pathlib.Path(file).read_bytes()
        if file.endswith(".command"):
            assert (entry.external_attr >> 16) & 0o100
CHECK
