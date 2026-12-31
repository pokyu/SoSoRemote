#!/bin/bash
# Exercise the delivered macOS launcher with an isolated home and a fake adb.
# No real device, running emulator, private key or Android SDK is required.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$1
cmp scripts/launch-android-simulators.command "$out/打开两台 Android.command"
[[ -x "$out/打开两台 Android.command" && -s "$out/SoSoRemote-Android.apk" ]]
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work/临时 用户"
tools="$HOME/Library/Caches/SoSoRemoteDev"
sdk="$tools/android"
mkdir -p "$work/app 体验" "$tools/avd" "$sdk"/{platform-tools,emulator} "$work/bin"
export PATH="$work/bin:/usr/bin:/bin:/usr/sbin:/sbin"
cp "$out/打开两台 Android.command" "$work/app 体验/start.command"
printf 'current apk' >"$work/app 体验/SoSoRemote-Android.apk"
touch "$tools"/avd/SoSoPhone{1,2}.ini
printf '#!/bin/bash\necho arm64\n' >"$work/bin/uname"
printf '#!/bin/bash\necho unexpected >>"$HOME/events"\nexit 1\n' >"$sdk/emulator/emulator"
cat >"$sdk/platform-tools/adb" <<'STUB'
#!/bin/bash
set -eu
case "$1" in
    start-server) exit 0 ;;
    devices) printf 'unrelated-usb\tdevice\nemulator-5564\tdevice\nemulator-5566\tdevice\n'; exit 0 ;;
esac
[[ "$1" == -s ]]
case "$2" in
    emulator-5564) n=1 ;;
    emulator-5566) n=2 ;;
    *) echo unexpected >>"$HOME/events";exit 1 ;;
esac
shift 2
case "$*" in
    "emu avd name")
        if [[ "$TEST_CASE" == mismatch ]]; then echo AnotherAVD; else echo "SoSoPhone$n"; fi
        echo OK ;;
    "shell getprop sys.boot_completed") echo 1 ;;
    "shell pm path dev.pokyu.sosoremote")
        if [[ "$TEST_CASE" == bad-path ]]; then echo "package:/other";exit 0;fi
        echo "package:/data/app/~~folder==/dev.pokyu.sosoremote-app==/base.apk" ;;
    "exec-out cat /data/app/~~folder==/dev.pokyu.sosoremote-app==/base.apk")
        if [[ "$n" == 1 ]]; then printf 'current apk';else printf 'older apk';fi ;;
    "install -r "*)
        [[ "$#" == 3 && "$1" == install && "$2" == -r && -r "$3" ]]
        echo "install $n" >>"$HOME/events" ;;
    "shell am start -W -n dev.pokyu.sosoremote/.MainActivity")
        echo "launch $n" >>"$HOME/events"
        if [[ "$TEST_CASE" == timeout ]];then echo "Status: timeout";else echo "Status: ok";fi ;;
    *) echo unexpected >>"$HOME/events";exit 1 ;;
esac
STUB
chmod +x "$work/bin/uname" "$sdk/platform-tools/adb" "$sdk/emulator/emulator"
run_case() {
    : >"$HOME/events"
    TEST_CASE="$1" /bin/bash "$work/app 体验/start.command" >"$work/log" 2>&1
}
run_case matching || { cat "$work/log"; exit 1; }
[[ "$(cat "$HOME/events")" == $'launch 1\ninstall 2\nlaunch 2' ]]
for scenario in mismatch bad-path; do
    if run_case "$scenario"; then exit 1; fi
    [[ ! -s "$HOME/events" ]]
done
if run_case timeout; then exit 1; fi
[[ "$(cat "$HOME/events")" == 'launch 1' ]]
echo "PASS: paired Android launcher, unchanged APK, scoped upgrade, unexpected AVD and launch failure"
