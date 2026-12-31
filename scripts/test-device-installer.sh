#!/bin/bash
# Exercise the packaged command with no Apple account, network or hardware.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp 安装到iPhone或iPad.command "$work/install"
cp scripts/development-teams.py scripts/device-archive.py scripts/validate-directory.py scripts/profile-covers.py "$work/"
cd "$work"
mkdir -p usr/bin scripts
mv development-teams.py validate-directory.py profile-covers.py device-archive.py scripts/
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
case "$1" in
    find-identity) cat identities; exit ;;
    find-certificate) cat certs; exit ;;
esac
[[ "$1" == cms ]] || exit 1
/usr/bin/python3 - "$4" <<'PYTHON'
import datetime, os, plistlib, sys
mode = os.environ['PROFILE']
extension = sys.argv[1].endswith('/SoSoBroadcast.appex/embedded.mobileprovision')
if extension and mode == 'expired-extension': mode = 'expired'
if extension and mode == 'extension-single': mode = 'single'
team = os.environ['DEVELOPMENT_TEAM']
if mode == 'bad': sys.exit(1)
entitlements = {
    'get-task-allow': mode != 'distribution',
    'com.apple.developer.team-identifier': team,
    'application-identifier': team + '.dev.pokyu.sosoremote.t' + (team if mode != 'wrong-app' else 'OTHER')
        + ('.broadcast' if extension else ''),
    'keychain-access-groups': ['OTHER.*'] if mode == 'wrong-group' and extension else [team+'.*']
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
    if [[ "$7" == */Payload/* ]]; then
        test -f "$7/fixture"
        echo "reinstall $6" >> calls
        [[ "$FAIL" != cached-install ]]
        exit
    fi
    echo "install $6" >> calls
    if [[ "$FAIL" == "once-$6" && $(grep -c "^install $6$" calls) == 1 ]]; then exit 1; fi
    if [[ "$FAIL" == reuse && "$6" == CC && $(cat current) == AA ]]; then exit 1; fi
    [[ "$FAIL" != "install-$6" ]]
fi
MOCK
cat >usr/bin/xcodebuild <<'MOCK'
#!/bin/bash
set -eu
[[ " $* " == *" SOSOREMOTE_DIRECTORY_URL=$EXPECTED "* ]] || exit 42
[[ " $* " == *" SOSO_IOS_ENTITLEMENTS=Apps/iOS/Internet.entitlements "* ]] || exit 43
[[ " $* " != *" CODE_SIGN_ENTITLEMENTS="* ]] || exit 44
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
if [[ "$1" == */Payload/* ]]; then
    echo "check cache" >> calls
    [[ "$FAIL" != cached-check ]]
    exit
fi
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
# In the normal internet installer the second prompt is the install confirmation.
internet=https://remote.sosobase.com
check_run '' '1' '' 0 'probe,build AA,check AA,install AA' "$internet" single y
echo 'https://REMOTE.sosobase.com:443/' > 账号服务.txt
check_run '' '2' '' 0 'probe,build CC,check CC,install CC' "$internet" single y
echo "$internet" > 账号服务.txt
check_run '' '1' '' 0 '' "$internet" single n
check_run '' '1' '' 0 'probe,build AA,check AA,install AA' "$internet" single y
rm 账号服务.txt
# Explicit developer mode preserves alternate-service and older installation workflows.
export SOSOREMOTE_CHOOSE_SERVICE=1
# The displayed developer suffix deliberately differs from the team.
: > identities
: > certs
fixture_team() {
    local team=$1 fingerprint
    /usr/bin/openssl req -new -newkey rsa:2048 -nodes -x509 -days 1 -keyout /dev/null \
        -subj "/CN=Apple Development: Test (ZZZZZZZZZZ)/OU=$team" -out fixture.pem 2>/dev/null
    cat fixture.pem >> certs
    fingerprint=$(/usr/bin/openssl x509 -in fixture.pem -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
    printf '  1) %s "Apple Development: Test (ZZZZZZZZZZ)"\n' "$fingerprint" >> identities
}
DEVELOPMENT_TEAM='' check_run '' 1 y 0 'build AA,check AA,install AA' '' single $'A123456789\n'
fixture_team A123456789
fixture_team A123456789
DEVELOPMENT_TEAM='' check_run '' a y 0 'build AA,check AA,install AA,build CC,check CC,install CC' '' single $'\n'
fixture_team B123456789
DEVELOPMENT_TEAM='' check_run '' 1 y 0 'build AA,check AA,install AA' '' single $'1\n'
DEVELOPMENT_TEAM='' check_run '' 1 y 1 '' '' single $'3\n'
DEVELOPMENT_TEAM='' check_run '' 1 y 1 '' '' single $'\n'
: > identities
test -z "$(/usr/bin/python3 scripts/development-teams.py)"
echo '  1) 0000000000000000000000000000000000000000 "Apple Development: Unmatched"' > identities
test -z "$(/usr/bin/python3 scripts/development-teams.py)"
check_run '' 'a' n 0 ''
check_run '' 'a 2' y 1 ''
check_run '' '' y 1 ''
sed -i '' 's/"udid":"CC"/"udid":""/' usr/bin/xcrun
check_run '' '' y 0 'build AA,check AA,install AA'
sed -i '' 's/"udid":""/"udid":"CC"/' usr/bin/xcrun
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
for profile in expired distribution bad wrong-app wrong-team wrong-group expired-extension extension-single; do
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
rm 账号服务.txt
record="$HOME/Library/Application Support/SoSoRemote/Installer/last-install"
test ! -e "$record"
url=https://directory.example.org/team
both='probe,build AA,check AA,install AA,build CC,check CC,install CC'
check_run '' '1 2' s 0 "$both" "$url"
test "$(stat -f %Lp "$record")" = 600
printf '%s\n' "$DEVELOPMENT_TEAM" "$url" AA CC | cmp - "$record"
# On repeat, the second prompt is the installation confirmation.
check_run '' r '' 0 '' "$url" single n
check_run '' r '' 0 "$both" "$url" single y
check_run install-AA 1 s 1 'build AA,check AA,install AA'
printf '%s\n' "$DEVELOPMENT_TEAM" "$url" AA CC | cmp - "$record"
echo https://alt.example.org > 账号服务.txt
check_run '' r '' 1 '' "$url" single y
echo "$url" > 账号服务.txt
DEVELOPMENT_TEAM=B123456789 check_run '' r '' 1 '' "$url" single y
sed -i '' 's/"udid":"AA"/"udid":"DD"/' usr/bin/xcrun
check_run '' r '' 1 '' "$url" single y
# Only CC is still paired. DD occupies the former phone's row.
check_run '' 'r 2' '' 0 'probe,build CC,check CC,install CC' "$url" single y
check_run '' 'r 1' '' 1 '' "$url" single y
check_run '' 'r 2 1' '' 1 '' "$url" single y
check_run '' 'r 3' '' 1 '' "$url" single y
check_run '' 'r 2' '' 1 '' "$url" single s
check_run '' 'r 2' '' 0 '' "$url" single n
printf '%s\n' "$DEVELOPMENT_TEAM" "$url" AA CC | cmp - "$record"
sed -i '' 's/"udid":"CC"/"udid":"AA"/;s/"udid":"DD"/"udid":"CC"/' usr/bin/xcrun
check_run '' r '' 0 "$both" "$url" single y
rm 账号服务.txt
check_run '' 1 s 0 'build CC,check CC,install CC'
check_run '' r '' 0 'build CC,check CC,install CC' '' single y
check_run '' d '' 0 ''
test ! -e "$record"
check_run '' r '' 1 ''
check_run '' 1 s 0 'build CC,check CC,install CC'
# Exercise real IPA packing/extraction using a mock app and signed-build verifier.
mkdir -p Apps Config OpenScreens.xcodeproj Packages Vendor
cp install 安装到iPhone或iPad.command
app="$HOME/Library/Developer/Xcode/DerivedData/SoSoRemote-$DEVELOPMENT_TEAM/Build/Products/Release-iphoneos/OpenScreens.app"
mkdir -p "$app"
echo sample > "$app/fixture"
cache="$(dirname "$record")/Development-IPAs"
check_run once-CC '1 2' $'s\ny' 0 'build CC,check CC,install CC,check CC,install AA,check CC,install CC' '' shared
grep -q '安装成功 1 台，失败 1 台' output
grep -q '安装成功 2 台，失败 0 台' output
test -s "$cache/CC.ipa" && test -s "$cache/AA.ipa"
check_run '' '1 2' s 0 'build CC,check CC,install CC,check CC,install AA' '' shared
test -s "$cache/CC.ipa" && test -s "$cache/AA.ipa"
unzip -p "$cache/AA.ipa" Payload/OpenScreens.app/fixture | cmp - "$app/fixture"
check_run '' r '' 0 'check cache,reinstall CC,check cache,reinstall AA' '' shared y
check_run '' 'r 1 1' '' 0 'check cache,reinstall CC' '' shared y
check_run '' 'r 2' '' 0 'check cache,reinstall AA' '' shared y
test -s "$cache/CC.ipa" && test -s "$cache/AA.ipa"
printf '%s\n' "$DEVELOPMENT_TEAM" '' CC AA | cmp - "$record"
check_run '' 2 s 0 'build AA,check AA,install AA'
test ! -e "$cache/CC.ipa"
check_run '' r '' 0 'check cache,reinstall AA' '' single y
check_run cached-check r '' 0 'check cache,build AA,check AA,install AA' '' single y
check_run cached-install r '' 0 'check cache,reinstall AA,build AA,check AA,install AA' '' single y
check_run '' r '' 0 'build AA,check AA,install AA' '' expired y
echo change > Apps/input.swift
check_run '' r '' 0 'build AA,check AA,install AA' '' single y
rm Apps/input.swift
echo damaged > "$cache/AA.ipa"
check_run '' r '' 0 'build AA,check AA,install AA' '' single y
sed -i '' 's/"paired"/"unpaired"/g' usr/bin/xcrun
check_run '' r '' 1 ''
test -f "$record"
check_run '' d '' 0 ''
test ! -e "$record"
test ! -e "$cache"
echo 'Installer cases passed'
