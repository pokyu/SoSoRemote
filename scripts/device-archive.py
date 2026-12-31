"""Local development IPA reuse. Always recheck the extracted app before install."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def source_key(team, endpoint):
    digest = hashlib.sha256(json.dumps([team, endpoint]).encode())
    for name in ("Apps", "Config", "OpenScreens.xcodeproj", "Packages", "Vendor", "scripts"):
        root = Path(name)
        if not root.is_dir():
            raise ValueError("安装工程不完整")
        for path in sorted(root.rglob("*")):
            if path.parts[:2] == ("Apps", "Android"):
                continue
            if set(path.parts).intersection({".build", ".git", "xcuserdata", ".DS_Store"}):
                continue
            if path.is_symlink():
                raise ValueError("工程含符号链接，本次跳过缓存")
            if path.is_file():
                digest.update(str(path).encode() + b"\0")
                digest.update(hashlib.sha256(path.read_bytes()).digest())
    digest.update(Path("安装到iPhone或iPad.command").read_bytes())
    return digest.hexdigest()


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def archive(app, output):
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        payload = Path(tmp) / "Payload"
        payload.mkdir()
        subprocess.run(["/usr/bin/ditto", app, payload / "OpenScreens.app"], check=True)
        package = Path(tmp) / "SoSoRemote.ipa"
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", payload, package], check=True)
        subprocess.run(["/usr/bin/unzip", "-tqq", package], check=True)
        output.with_suffix(".sha256").write_text(checksum(package))
        os.replace(package, output)


def main():
    os.umask(0o077)
    command, *args = sys.argv[1:]
    if command == "key":
        print(source_key(*args))
    elif command == "pack":
        archive(*map(Path, args))
    elif command == "extract":
        package, target = map(Path, args)
        if package.with_suffix(".sha256").read_text() != checksum(package):
            raise ValueError("缓存文件不完整")
        subprocess.run(["/usr/bin/ditto", "-x", "-k", package, target], check=True)
    elif command == "save":
        # Prepare a complete set before replacing the previously successful one.
        source, target = map(Path, args)
        if target.name != "Development-IPAs":
            raise ValueError("缓存目录不正确")
        target.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
            staged = Path(tmp) / "new"
            shutil.copytree(source, staged)
            old = Path(tmp) / "previous"
            if target.exists():
                target.rename(old)
            try:
                staged.rename(target)
            except OSError:
                if old.exists():
                    old.rename(target)
                raise
    elif command == "clear":
        target = Path(args[0])
        if target.name == "Development-IPAs" and target.is_dir():
            shutil.rmtree(target)
    else:
        raise ValueError(command)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
