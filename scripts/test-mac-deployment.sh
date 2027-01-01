#!/bin/bash
# Use real load commands. A universal app can still exclude Sonoma on just one CPU.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/Test App.app"
file="$app/Contents/MacOS/Probe"
info="$app/Contents/Info.plist"
lib="$app/Contents/Frameworks/Compatibility.dylib"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
plutil -create binary1 "$info"
plutil -insert CFBundleExecutable -string Probe "$info"
plutil -insert LSMinimumSystemVersion -string '14.0' "$info"
echo 'int main(void) { return 0; }' > "$work/probe.c"
for cpu in arm64 x86_64; do
    for minimum in 14.0 15.0; do
        xcrun clang -target "$cpu-apple-macos$minimum" "$work/probe.c" -o "$work/$cpu-$minimum"
    done
done

assemble() {
    xcrun lipo -create "$work/x86_64-$1" "$work/arm64-$2" -output "$file"
}
reject() {
    if python3 scripts/check-mac-deployment.py "$app" >"$work/error" 2>&1; then
        echo "Unexpected success for $1" >&2
        exit 1
    fi
    grep -F "$1" "$work/error"
}

# Include an Intel LC_VERSION_MIN_MACOSX as well as LC_BUILD_VERSION.
xcrun clang -dynamiclib -target x86_64-apple-macos10.14 "$work/probe.c" -o "$work/intel.dylib"
xcrun clang -dynamiclib -target arm64-apple-macos14.0 "$work/probe.c" -o "$work/arm.dylib"
xcrun lipo -create "$work/intel.dylib" "$work/arm.dylib" -output "$lib"
assemble 14.0 14.0
python3 scripts/check-mac-deployment.py "$app"
assemble 15.0 14.0
reject 'Probe (x86_64)'
assemble 14.0 15.0
reject 'Probe (arm64)'
assemble 14.0 14.0
plutil -replace LSMinimumSystemVersion -string '15.0' "$info"
reject 'Expected macOS 14.0 in Info.plist'
plutil -replace LSMinimumSystemVersion -string '14.0' "$info"
plutil -insert LSMinimumSystemVersionByArchitecture -json '{"x86_64":"14.1"}' "$info"
reject 'minimum for x86_64'
plutil -remove LSMinimumSystemVersionByArchitecture "$info"
xcrun clang -dynamiclib -target x86_64-apple-macos15.0 "$work/probe.c" -o "$work/intel.dylib"
xcrun lipo -create "$work/intel.dylib" "$work/arm.dylib" -output "$lib"
reject 'Compatibility.dylib (x86_64)'
echo 'PASS: both CPUs, global and per-CPU requirements and embedded libraries checked'
