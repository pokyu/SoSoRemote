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
ui="$app/Contents/Resources/OpenScreensKit_OpenScreensUI.bundle/Contents"
viewer="$app/Contents/Resources/rootshellVNC_rootshellVNC.bundle/Contents"
mkdir -p "$ui/Resources" "$viewer/Resources/zh-Hans.lproj"
for folder in "$ui" "$viewer"; do
    plutil -create binary1 "$folder/Info.plist"
done
echo "Changes" > "$ui/Resources/CHANGELOG.md"
echo '"Test" = "Test";' > "$viewer/Resources/zh-Hans.lproj/Localizable.strings"
plutil -create binary1 "$info"
plutil -insert CFBundleExecutable -string Probe "$info"
plutil -insert LSMinimumSystemVersion -string '14.0' "$info"
echo 'int sample(void) { return 0; }' > "$work/sample.c"
echo 'int sample(void); int main(void) { return sample(); }' > "$work/probe.c"

library() {
    xcrun clang -dynamiclib -target "$1-apple-macos$2" "$work/sample.c" \
        -install_name @rpath/Compatibility.dylib -o "$work/$1.dylib"
}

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
library x86_64 10.14
library arm64 14.0
xcrun lipo -create "$work/x86_64.dylib" "$work/arm64.dylib" -output "$lib"
for cpu in arm64 x86_64; do
    for minimum in 14.0 15.0; do
        xcrun clang -target "$cpu-apple-macos$minimum" "$work/probe.c" "$lib" \
            -Wl,-rpath,@executable_path/../Frameworks -o "$work/$cpu-$minimum"
    done
done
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
mv "$ui" "$work/ui"
reject 'Missing resource: Resources/OpenScreensKit_OpenScreensUI.bundle'
mv "$work/ui" "$ui"
mv "$viewer/Resources" "$work/translations"
reject 'Missing resource: Resources/rootshellVNC_rootshellVNC.bundle'
mv "$work/translations" "$viewer/Resources"
mv "$lib" "$work/hold"
reject 'missing bundled dependency @rpath/Compatibility.dylib'
mv "$work/hold" "$lib"
library x86_64 15.0
xcrun lipo -create "$work/x86_64.dylib" "$work/arm64.dylib" -output "$lib"
reject 'Compatibility.dylib (x86_64)'
nested="$app/Contents/Frameworks/Extra.framework"
mkdir "$nested"
mv "$lib" "$nested/Extra"
library x86_64 14.0
xcrun lipo -create "$work/x86_64.dylib" "$work/arm64.dylib" -output "$lib"
reject 'Extra (x86_64)'
echo 'PASS: Finder and CPU minimums, embedded libraries, framework, linking and resources checked'
