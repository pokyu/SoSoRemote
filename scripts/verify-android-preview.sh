#!/bin/bash
# Verify the actual APK, including a copy extracted from a delivery archive.
set -euo pipefail
cd "$(dirname "$0")/.."
apk=${1:?Provide the Android APK}
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
[[ -d "$sdk" ]] || { echo 'Set ANDROID_HOME to the installed Android SDK.' >&2; exit 1; }
signer="$sdk/build-tools/35.0.0/apksigner"
inspect="$sdk/cmdline-tools/latest/bin/apkanalyzer"
[[ -x "$signer" && -x "$inspect" ]] || { echo 'Install build-tools 35.0.0 and command-line tools.' >&2; exit 1; }
"$signer" verify --verbose "$apk"
"$signer" verify --print-certs-pem "$apk" | openssl x509 -noout -checkend 0 >/dev/null
if [[ -n "${2:-}" ]]; then
    fingerprint() {
        "$signer" verify --print-certs "$1" |
            awk '/certificate SHA-256 digest:/ {print $NF}'
    }
    previous=$(fingerprint "$2")
    [[ $previous =~ ^[0-9a-fA-F]{64}$ && "$previous" == "$(fingerprint "$apk")" ]] || {
        echo 'Android 签名已变化，请换回原构建机的签名密钥。' >&2
        exit 1
    }
    echo "PASS: Android update uses the same signing certificate"
fi
python3 -I - "$inspect" "$apk" <<'PY'
from pathlib import Path
import subprocess, sys, xml.etree.ElementTree as ET, zipfile

manifest = ET.fromstring(subprocess.check_output([sys.argv[1],"manifest","print",sys.argv[2]]))
ns = "{http://schemas.android.com/apk/res/android}"
version = dict(line.split(" = ",1) for line in Path("Config/Base.xcconfig").read_text().splitlines() if " = " in line)
package = "dev.pokyu.sosoremote"
assert manifest.get("package") == package
assert manifest.get(ns+"versionCode") == version["CURRENT_PROJECT_VERSION"]
assert manifest.get(ns+"versionName") == version["MARKETING_VERSION"]
assert manifest.find("uses-sdk").get(ns+"minSdkVersion") == "29"
assert manifest.find("uses-sdk").get(ns+"targetSdkVersion") == "36"
assert {node.get(ns+"name") for node in manifest.findall("uses-permission")} == {
    "android.permission."+name for name in ["INTERNET","FOREGROUND_SERVICE",
        "FOREGROUND_SERVICE_MEDIA_PROJECTION","POST_NOTIFICATIONS"]}
app = manifest.find("application")
assert app.get(ns+"debuggable","false") == "false"
assert app.get(ns+"allowBackup") == app.get(ns+"usesCleartextTraffic") == "false"
assert not app.findall("receiver") and not app.findall("provider")
assert ns+"networkSecurityConfig" not in app.attrib
activities = {v.get(ns+"name"): v for v in app.findall("activity")}
assert activities[package+".DesktopActivity"].get(ns+"exported") == "false"
assert not manifest.findall("instrumentation")
services = {s.get(ns+"name"):s for s in app.findall("service")}
assert set(services) == {package+".ShareService",package+".TouchAccess"}
share = services[package+".ShareService"]
assert share.get(ns+"exported") == "false" and share.get(ns+"stopWithTask") == "true"
assert share.get(ns+"foregroundServiceType") in ("0x20","mediaProjection")
assert services[package+".TouchAccess"].get(ns+"permission") == "android.permission.BIND_ACCESSIBILITY_SERVICE"
with zipfile.ZipFile(sys.argv[2]) as archive:
    assert not any(path.endswith((".jks",".keystore",".p12","lab.json",".sqlite",".pem")) for path in archive.namelist())
    code = [archive.read(path) for path in archive.namelist() if path.endswith(".dex")]
    assert any(b"https://remote.sosobase.com/v1/" in dex for dex in code)
    assert not any(b"dev.pokyu.sosoremote.lab" in dex or b"https://127.0.0.1:" in dex for dex in code)
print("PASS: non-debuggable Android preview, version, permissions and HTTPS endpoint")
PY
