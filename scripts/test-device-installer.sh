#!/bin/bash
# Exercise the packaged command with no Apple account, network or hardware.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp 安装到iPhone或iPad.command "$work/install"
cp scripts/validate-directory.py scripts/profile-covers.py "$work/"
cd "$work"
mkdir -p usr/bin scripts
mv validate-directory.py profile-covers.py scripts/
cat >usr/bin/curl <<'MOCK'
#!/bin/bash
set -eu
[[ "${!#}" == "${EXPECTED%/}/v1/status" ]] || exit 2
while [[ "$1" != --output ]]; do shift; done
echo probe >> calls
echo '{"service":"SoSoRemote-Directory","api":1}' > "$2"
case "$FAIL" in
    redirect) printf 302 ;;
    offline) exit 7 ;;
    wrong) echo '{"service":"other","api":1}' > "$2"; printf 200 ;;
    *) printf 200 ;;
esac
MOCK
cat >usr/bin/security <<'MOCK'
#!/bin/bash
[[ "$1" == cms ]] || exit 1
/usr/bin/python3 - <<'PYTHON'
import datetime, os, plistlib, sys
mode = os.environ['PROFILE']
team = os.environ['DEVELOPMENT_TEAM']
if mode == 'bad': sys.exit(1)
entitlements = {
    'get-task-allow': mode != 'distribution',
    'com.apple.developer.team-identifier': team,
    'application-identifier': team + '.dev.pokyu.sosoremote.t' + (team if mode != 'wrong-app' else 'OTHER')
}
plistlib.dump({
    'Entitlements': entitlements,
    'TeamIdentifier': [team if mode != 'wrong-team' else 'OTHER'],
    'ApplicationIdentifierPrefix': [team],
    'ProvisionedDevices': ['AA'] if mode == 'single' else ['AA', 'cc'],
    'ExpirationDate': datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        + datetime.timedelta(days=-1 if mode == 'expired' else 1)
}, sys.stdout.buffer)
PYTHON
MOCK
export TEST_PYTHON=$(xcrun --find python3)
export DEVELOPER_DIR="$work" HOME="$work" PATH="$work/usr/bin:/usr/bin:/bin"
cat >usr/bin/xcrun <<'MOCK'
#!/bin/bash
set -eu
if [[ $1 == python3 ]]; then shift; exec "$TEST_PYTHON" "$@"; fi
if [[ $2 == list ]]; then
    cat > "$5" <<'JSON'
{"result":{"devices":[
{"hardwareProperties":{"platform":"iOS","udid":"AA"},"connectionProperties":{"pairingState":"paired"},"deviceProperties":{"name":"Phone"}},
{"hardwareProperties":{"platform":"iOS","udid":"BB"},"connectionProperties":{"pairingState":"unpaired"},"deviceProperties":{"name":"Other"}},
{"hardwareProperties":{"platform":"iPadOS","udid":"CC"},"connectionProperties":{"pairingState":"paired"},"deviceProperties":{"name":"Tablet"}}
]}}
JSON
else
    echo "install $6" >> calls
    if [[ "$FAIL" == reuse && "$6" == CC && $(cat current) == AA ]]; then exit 1; fi
    [[ "$FAIL" != "install-$6" ]]
fi
MOCK
cat >usr/bin/xcodebuild <<'MOCK'
#!/bin/bash
set -eu
[[ " $* " == *" SOSOREMOTE_DIRECTORY_URL=$EXPECTED "* ]] || exit 42
for option in "$@"; do
    if [[ $option == platform=iOS,id=* ]]; then
        id=${option##*=}
        echo "$id" > current
        echo "build $id" >> calls
        [[ "$FAIL" != "build-$id" ]] || exit 65
    fi
done
MOCK
cat >scripts/check-device-build.sh <<'MOCK'
[[ "$2" == signed && "$3" == "$EXPECTED" && "$4" == dev.pokyu.sosoremote.tA123456789 ]] || exit 42
id=$(cat current)
echo "check $id" >> calls
[[ "$FAIL" != "check-$id" ]]
MOCK
chmod +x usr/bin/*
export DEVELOPMENT_TEAM=A123456789
check_run() {
    export PROFILE="${7:-single}" FAIL="$1" EXPECTED="${6:-}"
    : > calls
    status=0
    printf '%s\n%s\n%s\n' "$2" "${8-$EXPECTED}" "$3" | bash install > output 2>&1 || status=$?
    if [[ $status != "$4" || $(paste -sd, calls) != "$5" ]]; then
        cat output calls
        exit 1
    fi
}
check_run '' '1 2 1' y 0 'build AA,check AA,install AA,build CC,check CC,install CC'
check_run '' '1 3' y 1 ''
check_run '' '1 2' n 0 ''
check_run build-AA '1 2' y 1 'build AA,build CC,check CC,install CC'
check_run check-AA '1 2' y 1 'build AA,check AA,build CC,check CC,install CC'
check_run install-AA '1 2' y 1 'build AA,check AA,install AA,build CC,check CC,install CC'
check_run '' '1 2' y 0 'probe,build AA,check AA,install AA,build CC,check CC,install CC' 'https://directory.example.org:8443/team'
for address in 'http://example.org' 'https://127.0.0.1' 'https://user:pw@example.org' 'https://example.org:65536' 'https://example.org/?token=123'; do
    check_run '' '1' y 1 '' "$address"
done
check_run '' '1 2' y 0 'build AA,check AA,install AA,check AA,install CC' '' shared
check_run reuse '1 2' y 0 'build AA,check AA,install AA,check AA,install CC,build CC,check CC,install CC' '' shared
for profile in expired distribution bad wrong-app wrong-team; do
    check_run '' '1 2' y 0 'build AA,check AA,install AA,build CC,check CC,install CC' '' "$profile"
done
for failure in redirect offline wrong; do
    check_run "$failure" '1' y 1 'probe' 'https://directory.example.org/'
done
check_run offline '1' $'y\ny' 0 'probe,build AA,check AA,install AA' 'https://directory.example.org/'
check_run '' '1' n 0 '' 'https://directory.example.org/'
echo https://directory.example.org/team > 账号服务.txt
check_run '' '1' y 0 'probe,build AA,check AA,install AA' 'https://directory.example.org/team' single ''
check_run '' '1' y 0 'probe,build AA,check AA,install AA' 'https://alt.example.org'
echo http://invalid.example.org > 账号服务.txt
check_run '' '1' y 1 ''
echo '27 installer cases passed'
