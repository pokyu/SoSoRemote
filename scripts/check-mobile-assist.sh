#!/bin/bash
# Requires macOS with Xcode, JDK 17 and npm ci in Service/tunnel.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ulimit -c 0
node --test Service/tunnel/assist.test.mjs
android=Apps/Android/app/src/main/java/dev/pokyu/sosoremote
swift=Packages/OpenScreensKit/Sources/MobileAssist
javac --release 17 -d "$work" "$android"/{AssistCipher,DirectAssist,PublicMapping,DatagramRecords}.java \
    Service/MobileChecks/{Peer,PathPeer}.java
for name in Peer PathPeer; do
    xcrun swiftc -swift-version 6 -parse-as-library "$swift"/{AssistCipher,AssistDatagram,AssistPath}.swift \
        "Service/MobileChecks/$name.swift" -o "$work/$name"
    python3 - "$work" "$name" <<'PY'
import os, subprocess, sys
root, name = sys.argv[1:]
read_fd, write_fd = os.pipe()
swift = subprocess.Popen([root+'/'+name],stdin=read_fd,stdout=subprocess.PIPE)
os.close(read_fd)
try:
    with os.fdopen(write_fd, 'wb') as stream:
        java = subprocess.Popen(['java','-cp',root,'dev.pokyu.sosoremote.'+name],stdin=swift.stdout,stdout=stream)
    swift.stdout.close()
    try:
        assert java.wait(timeout=18) == 0
        assert swift.wait(timeout=18) == 0
    finally:
        if java.poll() is None: java.kill()
finally:
    if swift.poll() is None: swift.kill()
print('PASS:',name)
PY
done
xcrun swiftc -swift-version 6 -parse-as-library "$swift"/*.swift Service/MobileChecks/Pixels.swift -o "$work/Pixels"
"$work/Pixels"

xcrun swiftc -swift-version 6 -parse-as-library Packages/OpenScreensKit/Sources/OpenScreensUI/Library/PhonePointer.swift \
    Packages/OpenScreensKit/Sources/OpenScreensUI/App/PhoneInputFrame.swift \
    Service/MobileChecks/PhonePointerCheck.swift -o "$work/PhonePointerCheck"
"$work/PhonePointerCheck"
