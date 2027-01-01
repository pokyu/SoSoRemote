#!/bin/bash
# Publish a private, local archive only after checking its unpacked contents.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
source_dir=${1:?Provide a staging directory}
destination=${2:?Provide a new zip filename}
previous_mac=${3:-}
previous_apk=${4:-}
[[ "$destination" == *.zip && ! -e "$destination" && ! -L "$destination" ]] || {
    echo '请给新版本选择尚未使用的 ZIP 文件名。' >&2
    exit 1
}
folder=$(dirname "$destination")
work=$(mktemp -d "$folder/.sosoremote.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
version=$(awk '/^MARKETING_VERSION = / {print $3}' Config/Base.xcconfig)
build=$(awk '/^CURRENT_PROJECT_VERSION = / {print $3}' Config/Base.xcconfig)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]]
name="SoSoRemote-$version-build$build"
# Only a complete, version-named package advances the local installation shortcut.
publish=false
if [[ "${destination##*/}" == "SoSoRemote-v$version.zip" ]]; then
    publish=true
    [[ ! -e "$destination.sha256" && ! -L "$destination.sha256" ]] || {
        echo '同名校验文件已存在，请检查交付目录。' >&2
        exit 1
    }
fi
# Only approved end-user assets. Never recurse into server tools, the
# build profile, emulator data, test sessions or unreviewed screenshots.
python3 -I - "$source_dir" "$work/verified.zip" "$name" <<'PY'
from pathlib import Path
import hashlib, sys, zipfile
source, target = map(Path,sys.argv[1:3])
prefix = sys.argv[3] + "/"
files = ("SoSoRemote-Mac.dmg", "SoSoRemote-Android.apk", "打开两台 Android.command",
         "SoSoRemote-iPhone-iPad.zip", "SoSoRemote-Simulator.zip", "快速开始.txt", "先读我.md")
media = ("实测结果.md", "Mac-登录页.png", "iPhone-登录页.png", "iPad-登录页.png",
         "Mac-横屏.png", "Mac-竖屏.png", "Mac-宽窗口.png",
         "Android-Mac.mp4", "Mac-Mac.png",
         "Mac-Android-00.png", "Mac-Android-04.png", "Mac-Android-48.png", "Mac-Android-仅观看.png",
         "iPhone-暂停.png", "iPhone-仅观看.png", "iPad-暂停.png", "iPad-仅观看.png",
         "iPhone-Mac.png", "iPad-Mac.png", "Android-Mac.png", "Android-我的设备.png",
         "iPhone-Android.png", "iPad-Android.png", "Android-控制端.png", "Android-被控端.png", "iPhone-Android.mp4", "iPad-Android.mp4")
if (source / "实测").is_symlink():
    raise SystemExit("请使用已核对的测试资料目录。")
files += tuple("实测/"+f for f in media if (source/"实测"/f).exists())
hashes = []
with zipfile.ZipFile(target,"x",compression=zipfile.ZIP_DEFLATED,compresslevel=1) as out:
    for name in files:
        file = source/name
        if not file.is_file() or file.is_symlink() or file.stat().st_size == 0:
            raise SystemExit("缺少安装文件或文件无效 "+name)
        content = file.read_bytes()
        hashes.append(hashlib.sha256(content).hexdigest()+"  "+name+"\n")
        info = zipfile.ZipInfo.from_file(file,prefix+name)
        info.create_system = 3
        info.external_attr = (0o100755 if name.endswith(".command") else 0o100644) << 16
        out.writestr(info,content,compress_type=zipfile.ZIP_DEFLATED,compresslevel=1)
    out.writestr(prefix+"SHA256SUMS","".join(hashes))
PY
unzip -tq "$work/verified.zip"
ditto -x -k "$work/verified.zip" "$work/finder"
release="$work/finder/$name"
bash scripts/check-internet-release.sh "$release" "$previous_mac" "$previous_apk"
/usr/bin/unzip -q "$work/verified.zip" -d "$work/shell"
(cd "$work/shell/$name" && test -x '打开两台 Android.command' && shasum -a 256 -c SHA256SUMS)
(cd "$source_dir" && shasum -a 256 -c -) < "$release/SHA256SUMS"
# Use a same-filesystem link so a previous delivery cannot be overwritten.
ln "$work/verified.zip" "$destination"
echo "Verified $version ($build)"
if [[ "$publish" == true ]]; then
    (cd "$folder" && shasum -a 256 "SoSoRemote-v$version.zip") > "$work/checksum"
    ln "$work/checksum" "$destination.sha256"
    cat "$work/checksum"
    python3 -I scripts/publish-internet-version.py "$destination"
else
    shasum -a 256 "$destination"
fi
