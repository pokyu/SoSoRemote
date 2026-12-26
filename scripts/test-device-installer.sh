#!/bin/bash
# Exercise the packaged command with no Apple account, network or hardware.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp 安装到iPhone或iPad.command "$work/install"
cd "$work"
mkdir -p usr/bin scripts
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
[[ "$2" == signed && "$3" == "$EXPECTED" ]] || exit 42
id=$(cat current)
echo "check $id" >> calls
[[ "$FAIL" != "check-$id" ]]
MOCK
chmod +x usr/bin/*
export DEVELOPMENT_TEAM=A123456789
check_run() {
    export FAIL="$1" EXPECTED="${6:-}"
    : > calls
    status=0
    printf '%s\n%s\n%s\n' "$2" "$EXPECTED" "$3" | bash install > output 2>&1 || status=$?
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
check_run '' '1 2' y 0 'build AA,check AA,install AA,build CC,check CC,install CC' 'https://directory.example.org:8443/team'
for address in 'http://example.org' 'https://127.0.0.1' 'https://user:pw@example.org' 'https://example.org:65536' 'https://example.org/?token=123'; do
    check_run '' '1' y 1 '' "$address"
done
echo '12 installer cases passed'
