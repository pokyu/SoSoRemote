#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?expected an output zip path}
git archive --format=zip --prefix=SoSoRemote/ -o "$output" HEAD
unzip -tq "$output"
for file in 安装到iPhone或iPad.command 真机安装说明.md scripts/check-device-build.sh OpenScreens.xcodeproj/project.pbxproj Vendor/rootshell-vnc/Package.swift; do
  unzip -p "$output" "SoSoRemote/$file" | cmp - "$file"
done
