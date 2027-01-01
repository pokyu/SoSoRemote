#!/bin/bash
# End-to-end controller check for an isolated, fresh Android emulator on macOS.
# Requires JDK 17, the API 35 ARM image, Xcode, Node 24 and Service/tunnel npm ci.
set -euo pipefail
umask 077
ulimit -c 0
cd "$(dirname "$0")/.."
root=$PWD
src=Packages/OpenScreensKit/Sources
d="$src/OpenScreensCore/Models"
: "${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK}"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
ctl=$(mktemp -d)
gateway="$ctl/gateway"
ad="$root/Apps/Android"
alab="$ctl/Android"
export ANDROID_AVD_HOME="$ctl/avd"
mkdir "$gateway" "$ANDROID_AVD_HOME"
cleanup() {
    for child in ${host_pid:-} ${tls_pid:-} ${gw_pid:-} ${vm_pid:-}; do
        kill "$child" 2>/dev/null || true
    done
    wait 2>/dev/null || true
    rm -rf "$ctl"
}
trap cleanup EXIT
fail() { echo "Android desktop check failed during $1" >&2; exit 1; }
xcrun swiftc -swift-version 6 -D SOSO_RELAY_TEST -D SOSO_STANDBY_TEST -D SOSO_DESKTOP_LAB "$src/OpenScreensCore/Store/SecretStorage.swift" "$d"/{AccountDirectory,DirectoryClient,RelayStream,SecureRelay,DesktopPath,DesktopVideo,MediaCongestion,NativeDesktop}.swift Service/CheckRelay.swift Service/CheckAndroidDesktop.swift -o "$ctl/host"
cd "$gateway"
OPENSSL=/opt/homebrew/opt/openssl/bin/openssl
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 32 -subj /CN=localhost -addext subjectAltName=DNS:localhost,IP:127.0.0.1 -addext basicConstraints=critical,CA:TRUE -addext extendedKeyUsage=serverAuth -addext keyUsage=critical,digitalSignature,keyEncipherment,keyCertSign -keyout origin-key.pem -out origin-cert.pem 2>"certificate-build.log"
"$OPENSSL" x509 -in origin-cert.pem -outform der -out cert.der
"$OPENSSL" rand -hex 10 > fixture-password
python3 - <<'PY'
import socket,pathlib
socks=[]
for name in ['tunnel-port','tls-port']:
 s=socket.socket()
 s.bind(('127.0.0.1',0))
 pathlib.Path(name).write_text(str(s.getsockname()[1]))
 socks.append(s)
PY

TUNNEL_PORT="$(cat tunnel-port)" node "$root/Service/tunnel/server.mjs" >gateway.log 2>&1 &
gw_pid=$!
for i in {1..100}; do test -s origin-port && break; sleep .1; done
test -s origin-port || fail gateway
node --input-type=module -e '
import {readFileSync as read} from "node:fs"
import {createServer} from "node:tls"
import {connect} from "node:net"
const host = "127.0.0.1"
createServer({key:read("origin-key.pem"),cert:read("origin-cert.pem")},socket=>{
 const peer=connect(+read("tunnel-port"),host)
 socket.on("error",()=>peer.destroy())
 peer.on("error",()=>socket.destroy())
 socket.on("close",()=>peer.destroy())
 peer.on("close",()=>socket.destroy())
 socket.pipe(peer).pipe(socket)
}).listen(+read("tls-port"),host)' >tls.log 2>&1 &
tls_pid=$!
for i in {1..50}; do
    curl --cacert origin-cert.pem --max-time 1 -sf "https://127.0.0.1:$(cat tls-port)/v1/status" >/dev/null && break
    sleep .1
done
{ DIRECTORY_DB="$gateway/accounts.sqlite" node "$root/Service/directory.mjs" invite; cat fixture-password; } >host-setup
LAB_RELAY_ONLY=1 "$ctl/host" "https://127.0.0.1:$(cat origin-port)" "$gateway/cert.der" \
    "https://127.0.0.1:$(cat tls-port)" <host-setup >host.log 2>&1 &
host_pid=$!
for i in {1..50}; do [[ -s host.log ]] && grep -q 'Studio Mac ready' host.log && break; sleep .1; done
grep -q 'Studio Mac ready' host.log || fail host

# Only the transient copy knows the test endpoint and its certificate.
# It still uses the real authentication flow and normal hostname checks.
tlsport=$(cat "$gateway/tls-port")
mkdir -p "$alab";rsync -aq --delete --exclude .gradle --exclude build --exclude 'local.properties' "$ad/" "$alab/"
cd "$alab"
python3 -I - "$tlsport" <<'PY'
from pathlib import Path
import sys
code = Path("app/src/main/java/dev/pokyu/sosoremote")
for file, old, new in [
    ("Directory.java", "https://remote.sosobase.com/v1/", "https://127.0.0.1:"+str(int(sys.argv[1]))+"/v1/"),
    ("DesktopSession.java", "path.discover();", "/* Loopback relay only */")
]:
    source = code/file
    text = source.read_text()
    if text.count(old)!=1:
        raise SystemExit("Unexpected test configuration in "+file)
    source.write_text(text.replace(old,new))
if any("remote.sosobase.com" in source.read_text() for source in code.glob("*.java")):
    raise SystemExit("Unexpected production endpoint in test build")
PY
sed -i '' "s/applicationId 'dev.pokyu.sosoremote'/applicationId 'dev.pokyu.sosoremote.lab'/" app/build.gradle
sed -i '' 's/<application android:label/<application android:networkSecurityConfig="@xml\/lab" android:label/' app/src/main/AndroidManifest.xml
mkdir -p app/src/main/res/raw
cp "$gateway/cert.der" app/src/main/res/raw/lab_ca.der
echo '<network-security-config><domain-config cleartextTrafficPermitted="false"><domain includeSubdomains="false">127.0.0.1</domain><trust-anchors><certificates src="@raw/lab_ca"/></trust-anchors></domain-config></network-security-config>' >app/src/main/res/xml/lab.xml
mkdir -p app/src/androidTest/java/dev/pokyu/sosoremote
cp "$root/scripts/android-desktop/DesktopCheck.java" app/src/androidTest/java/dev/pokyu/sosoremote/
sed -i '' -e '/^android {/a\
    testBuildType "preview"
' -e '/defaultConfig {/a\
        testInstrumentationRunner "dev.pokyu.sosoremote.DesktopCheck"
' app/build.gradle
./gradlew --console=plain :app:assemblePreview :app:assemblePreviewAndroidTest
vm="DesktopCheck$$"
avdmanager create avd -n "$vm" -k "system-images;android-35;default;arm64-v8a" -d pixel_6 </dev/null
port=$(python3 - <<'PY'
import socket
for n in range(5554,5586,2):
    try:
        with socket.socket() as a, socket.socket() as b:
            a.bind(('127.0.0.1',n))
            b.bind(('127.0.0.1',n+1))
            print(n)
            break
    except OSError:
        pass
else:
    raise SystemExit("No available emulator port")
PY
)
avd1="emulator-$port"
emulator -avd "$vm" -port "$port" -no-window -no-audio -no-boot-anim -no-snapshot \
    -gpu swiftshader_indirect -memory 2048 >"$ctl/emulator.log" 2>&1 &
vm_pid=$!
for i in {1..180}; do
    kill -0 "$vm_pid" || fail emulator
    [[ $(adb -s "$avd1" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && break
    sleep 1
done
[[ $(adb -s "$avd1" emu avd name | tr -d '\r' | head -1) == "$vm" ]] || fail "isolated emulator identity"
tlsport=$(cat "$gateway/tls-port")
adb -s "$avd1" reverse "tcp:$tlsport" "tcp:$tlsport"
adb -s "$avd1" install -r "$alab/app/build/outputs/apk/preview/app-preview.apk"
adb -s "$avd1" install -r "$alab/app/build/outputs/apk/androidTest/preview/app-preview-androidTest.apk"
adb -s "$avd1" shell wm user-rotation lock 0
adb -s "$avd1" shell am wait-for-broadcast-idle >/dev/null
adb -s "$avd1" shell input keyevent KEYCODE_HOME

{ printf 'am instrument -w -e fixture %s dev.pokyu.sosoremote.lab.test/dev.pokyu.sosoremote.DesktopCheck\n' \
    "$(cat "$gateway/fixture-password")"; } | adb -s "$avd1" shell sh | tee "$ctl/result"
grep -q 'PASS Android controller and view-only' "$ctl/result" || fail client
python3 -I - "$gateway/host.log" <<'PY'
import sys, pathlib
sessions=pathlib.Path(sys.argv[1]).read_text().split("Authenticated\n")[1:]
assert len(sessions)==4, "Expected fresh sessions after background and display sleep"
control, resumed, viewing, awake = sessions
assert resumed.count("Event down 0 ")==resumed.count("Event up 0 ")==1
assert "Text units " not in resumed and "Event keyDown " not in resumed
assert "Event " not in awake, "View-only wake sent input"
for data in sessions:
    assert "Desktop balanced relay" in data
    assert "video 1 size" in data or "compact " in data
assert "Event " not in viewing, "View-only sent input"
assert control.count("Text units ") == 1 and "Chinese commit" in control
assert control.count("Event keyDown 123 ") == control.count("Event keyUp 123 ") == 1
assert control.count("Event keyDown 48 ") == control.count("Event keyUp 48 ") == 2
assert control.count("Event keyDown 124 ") == 2 and control.count("Event keyUp 124 ") == 1
assert "Event keyDown 51 " not in control and "Event keyUp 51 " not in control
assert control.count("Event keyDown ") == 6
assert control.count("Event down 0 ") == control.count("Event up 0 ") == 4
assert control.count("Event down 1 ") == control.count("Event up 1 ") == 1
assert "Event drag " in control and "Event scroll " in control
print("PASS: authenticated desktop, pointer, mouse, scroll, key release, composition, pause/resume, background, display sleep and view-only")
PY
