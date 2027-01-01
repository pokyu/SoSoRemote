#!/bin/bash
# Local test APK. The Gradle debug signing key stays on the build Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:?Provide a distribution directory}
(cd Apps/Android && ./gradlew :app:testPreviewUnitTest :app:lintPreview :app:assemblePreview)
apk=Apps/Android/app/build/outputs/apk/preview/app-preview.apk
bash scripts/verify-android-preview.sh "$apk" "${2:-}"
mkdir -p "$out"
cp "$apk" "$out/SoSoRemote-Android.apk"
bash -n scripts/launch-android-simulators.command
install -m 755 scripts/launch-android-simulators.command "$out/打开两台 Android.command"
shasum -a 256 "$out/SoSoRemote-Android.apk" "$out/打开两台 Android.command"
