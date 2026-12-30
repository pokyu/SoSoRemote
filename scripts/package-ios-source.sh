#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?expected an output zip path}
preset=${2:-https://remote.sosobase.com}
python3 scripts/validate-directory.py "$preset"
git archive --format=zip --prefix=SoSoRemote/ -o "$output" HEAD
python3 - "$output" "$preset" <<'PRESET'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "a") as archive:
    archive.writestr("SoSoRemote/账号服务.txt", sys.argv[2] + "\n")
PRESET
unzip -tq "$output"
python3 - "$output" "$preset" <<'CHECK'
import sys, zipfile, pathlib
with zipfile.ZipFile(sys.argv[1]) as archive:
    assert archive.read("SoSoRemote/账号服务.txt").decode().strip() == sys.argv[2]
    for file in ["安装到iPhone或iPad.command", "真机安装说明.md", "scripts/check-device-build.sh", "scripts/profile-covers.py", "scripts/development-teams.py", "scripts/validate-directory.py", "scripts/device-archive.py",
                 "OpenScreens.xcodeproj/project.pbxproj", "Vendor/rootshell-vnc/Package.swift"]:
        entry = archive.getinfo("SoSoRemote/" + file)
        assert archive.read(entry) == pathlib.Path(file).read_bytes()
        if file.endswith(".command"):
            assert (entry.external_attr >> 16) & 0o100
CHECK
