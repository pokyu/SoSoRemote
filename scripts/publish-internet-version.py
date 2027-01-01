#!/usr/bin/env python3
"""Publish an already checked, local SoSoRemote ZIP. Never contact a server."""
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import tempfile
import zipfile

NUMBER = r"(?:0|[1-9][0-9]*)"
VERSION = rf"v{NUMBER}\.{NUMBER}\.{NUMBER}"
LAUNCHER = "打开两台 Android.command"
REQUIRED = {"SoSoRemote-Mac.dmg", "SoSoRemote-Android.apk", LAUNCHER,
            "SoSoRemote-iPhone-iPad.zip", "SoSoRemote-Simulator.zip", "快速开始.txt", "先读我.md"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def checked_files(manifest, expected):
    entries = {}
    for line in manifest.splitlines():
        sha256, sep, name = line.partition("  ")
        require(sep and re.fullmatch("[0-9a-f]{64}", sha256) and name not in entries, "校验清单无效。")
        require(name in expected or re.fullmatch(r"实测/(?:实测结果\.md|[\w-]+\.(?:png|mp4))", name),
                "包含非交付文件 " + name)
        entries[name] = sha256
    require(expected <= entries.keys(), "校验清单缺少交付文件。")
    return entries


def unpack(archive, version, stage):
    """Check both the outer checksum and the exact, client-only inner inventory."""
    checksum = archive.with_name(archive.name + ".sha256")
    bundle = stage / "SoSoRemote.zip"
    require(not archive.is_symlink() and archive.is_file(), "请选择原始版本压缩包。")
    shutil.copyfile(archive, bundle)
    sha = digest(bundle)
    require(checksum.read_text().strip() == f"{sha}  {archive.name}", "完整包的校验值不匹配。")
    with zipfile.ZipFile(bundle) as z:
        names = z.namelist()
        require(names and len(names) == len(set(names)), "压缩包为空或存在重复路径。")
        folder = names[0].split("/")[0]
        match = re.fullmatch(f"SoSoRemote-{re.escape(version[1:])}-build([1-9][0-9]*)", folder)
        require(match, "文件名与包内版本不一致。")
        build = int(match[1])
        prefix = folder + "/"
        manifest = z.read(prefix + "SHA256SUMS").decode()
        entries = checked_files(manifest, REQUIRED)
        require(set(names) == {prefix + name for name in [*entries, "SHA256SUMS"]},
                "缺少客户端或有未登记的文件。")
        for name, expected in entries.items():
            item = z.getinfo(prefix + name)
            target = stage / name
            require(item.file_size and not stat.S_ISLNK(item.external_attr >> 16), "无效文件 " + name)
            target.parent.mkdir(exist_ok=True)
            with z.open(item) as src, target.open("xb") as dst:
                shutil.copyfileobj(src, dst)
            require(digest(target) == expected, "校验失败 " + name)
    (stage / LAUNCHER).chmod(0o700)
    info = stage / "版本.txt"
    info.write_text(f"SoSoRemote {version}\n构建 {build}\n完整包 SoSoRemote.zip\n")
    (stage / "SHA256SUMS").write_text(
        manifest.rstrip("\n") + f"\n{sha}  {bundle.name}\n{digest(info)}  {info.name}\n"
    )
    return build


def version_key(version):
    return tuple(map(int, version[1:].split(".")))


def previous_version(history, lasted):
    if os.path.lexists(lasted):
        require(lasted.is_symlink() and re.fullmatch("版本/" + VERSION, os.readlink(lasted)),
                "已保留现有 lasted，未覆盖用户文件。")
        current = history / Path(os.readlink(lasted)).name
        require(not current.is_symlink() and current.is_dir() and (current / "版本.txt").is_file(),
                "原版本目录无效。")
    # Recover from a deleted shortcut or an interruption between directory and link renames.
    # A missing metadata file must never make the newest version disappear from comparison.
    versions = [p for p in history.iterdir() if re.fullmatch(VERSION, p.name)]
    if not versions:
        return None, 0
    previous = max(versions, key=lambda p: version_key(p.name))
    require(previous.is_dir() and not previous.is_symlink(), "请检查历史版本目录。")
    sums = previous / "SHA256SUMS"
    require(sums.is_file() and not sums.is_symlink(), "无法核对历史版本。")
    entries = checked_files(sums.read_text(), REQUIRED | {"SoSoRemote.zip", "版本.txt"})
    for name, sha in entries.items():
        path = previous / name
        require(path.resolve() == path and path.is_file() and digest(path) == sha,
                "历史版本校验失败，请检查 " + previous.name)
    require(os.access(previous / LAUNCHER, os.X_OK), "模拟器启动脚本不可执行。")
    lines = (previous / "版本.txt").read_text().splitlines()
    require(len(lines) >= 2 and lines[0] == f"SoSoRemote {previous.name}"
            and re.fullmatch(r"构建 [0-9]+", lines[1]), "版本信息无效。")
    return previous, int(lines[1].split()[1])


def publish(archive):
    match = re.fullmatch(rf"SoSoRemote-({VERSION})\.zip", archive.name)
    require(match, "只接受 SoSoRemote-v主版本.次版本.修订号.zip 完整包。")
    version = match[1]
    base = archive.parent
    history = base / "版本"
    target = history / version
    lasted = base / "lasted"
    history.mkdir(exist_ok=True)
    require(not history.is_symlink(), "请使用本机版本目录。")
    with tempfile.TemporaryDirectory(prefix=".lasted-", dir=base) as tmp:
        stage = Path(tmp) / "files"
        stage.mkdir()
        build = unpack(archive, version, stage)
        # Serialize the version comparison and the switch, including simultaneous builds.
        fd = os.open(history, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            previous, previous_build = previous_version(history, lasted)
            advance = previous is None or version_key(version) > version_key(previous.name)
            require(not advance or build > previous_build, "新版本的构建号必须高于当前版本。")
            if os.path.lexists(target):
                require(target.is_dir() and not target.is_symlink(), "版本路径已被占用。")
                for f in stage.rglob("*"):
                    existing = target / f.relative_to(stage)
                    require(not existing.is_symlink() and (existing.is_dir() if f.is_dir()
                            else existing.is_file() and digest(f) == digest(existing)),
                            "已保留同名版本。请检查文件或发布新的修订号。")
            else:
                stage.rename(target)
            selected = (target if advance else previous).relative_to(base)
            if not os.path.lexists(lasted):
                lasted.symlink_to(selected)
            elif lasted.is_symlink() and os.readlink(lasted) != str(selected):
                link = Path(tmp) / "lasted"
                link.symlink_to(selected)
                link.replace(lasted)
            print(f"已核对 {version}（构建 {build}），lasted → {os.readlink(lasted)}")
        finally:
            os.close(fd)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        require(len(sys.argv) == 2, "请提供完整包路径。")
        source = Path(sys.argv[1])
        publish(source.parent.resolve() / source.name)
    except (OSError, ValueError, KeyError, RuntimeError, zipfile.BadZipFile) as error:
        sys.exit(f"版本入口未更新。{error}")
