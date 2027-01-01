#!/usr/bin/env python3
"""Exercise local release publication with small archives and no network."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

PUBLISH = Path(__file__).with_name("publish-internet-version.py")
APK = "SoSoRemote-Android.apk"
LAUNCHER = "打开两台 Android.command"
FILES = [APK, LAUNCHER, "SoSoRemote-Mac.dmg", "SoSoRemote-iPhone-iPad.zip",
         "SoSoRemote-Simulator.zip", "快速开始.txt", "先读我.md", "实测/实测结果.md"]


def digest(data):
    return hashlib.sha256(data).hexdigest()


class PublishTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="SoSo 版本 ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.lasted = self.root / "lasted"

    def package(self, version, build, files=FILES, corrupt=False):
        archive = self.root / ("SoSoRemote-v" + version + ".zip")
        prefix = f"SoSoRemote-{version}-build{build}/"
        sums = []
        with zipfile.ZipFile(archive, "w") as z:
            for name in files:
                data = f"{version} {build} {name}".encode()
                z.writestr(prefix + name, data)
                sums.append(f"{digest(data)}  {name}\n")
            z.writestr(prefix + "SHA256SUMS", "".join(sums[1:] if corrupt else sums))
        Path(str(archive) + ".sha256").write_text(f"{digest(archive.read_bytes())}  {archive.name}\n")
        return archive

    def publish(self, archive, success=True):
        p = subprocess.run([sys.executable, "-I", str(PUBLISH), str(archive)],
                           capture_output=True, text=True)
        self.assertEqual(p.returncode == 0, success, p.stdout + p.stderr)
        self.assertNotIn("Traceback", p.stderr)

    def test_history_and_fixed_paths(self):
        first = self.package("1.9.9", 39)
        second = self.package("1.10.0", 42)
        self.publish(first)
        old = self.lasted.resolve()
        self.publish(second)
        self.publish(second)
        self.publish(first)
        self.assertEqual(old, self.root / "版本/v1.9.9")
        self.assertEqual(self.lasted.resolve(), self.root / "版本/v1.10.0")
        self.assertFalse(os.path.isabs(os.readlink(self.lasted)))
        self.assertEqual((old / "SoSoRemote.zip").read_bytes(), first.read_bytes())
        self.assertEqual((self.lasted / "SoSoRemote.zip").read_bytes(), second.read_bytes())
        self.assertTrue(os.access(self.lasted / LAUNCHER, os.X_OK))
        self.assertIn("42", (self.lasted / "版本.txt").read_text())
        for name in FILES:
            self.assertEqual((self.lasted / name).read_text(), f"1.10.0 42 {name}")
            self.assertFalse((self.lasted / name).is_symlink())

    def test_incomplete_or_invalid_archives_keep_current_release(self):
        self.publish(self.package("1.15.0", 42))
        old = self.lasted.resolve()
        bad_digest = self.package("1.16.0", 43)
        with bad_digest.open("ab") as f:
            f.write(b"changed")
        for archive in [bad_digest, self.package("1.16.1", 44, FILES[1:]),
                        self.package("1.17.0", 45, corrupt=True),
                        self.package("1.18.0", 46, FILES + ["../escape"]),
                        self.package("1.19.0", 47, FILES + ["仅限服务器/start.command"]),
                        self.package("1.20.0-rc1", 48), self.package("1.21.0", 41)]:
            self.publish(archive, False)
            self.assertEqual(self.lasted.resolve(), old)
        self.assertEqual(list((self.root / "版本").iterdir()), [old])

    def test_missing_link_never_promotes_an_older_version(self):
        first = self.package("1.15.0", 42)
        next_release = self.package("1.15.1", 43)
        self.publish(first)
        self.publish(next_release)
        self.lasted.unlink()
        self.publish(first)
        self.assertEqual(self.lasted.resolve(), self.root / "版本/v1.15.1")

    def test_interrupted_switch_never_selects_an_intermediate_version(self):
        self.publish(self.package("1.15.0", 42))
        self.publish(self.package("1.16.0", 51))
        # Reproduce a stop after the new directory was placed, before the link changed.
        self.lasted.unlink()
        self.lasted.symlink_to("版本/v1.15.0")
        self.publish(self.package("1.15.1", 43))
        self.assertEqual(self.lasted.resolve(), self.root / "版本/v1.16.0")

    def test_recovery_requires_a_complete_installation(self):
        first = self.package("1.15.0", 42)
        self.publish(first)
        self.publish(self.package("1.15.1", 43))
        # Do not re-link an incomplete snapshot after a partial manual cleanup.
        (self.lasted / APK).unlink()
        (self.lasted / "SHA256SUMS").write_text("")
        self.lasted.unlink()
        self.publish(first, False)
        self.assertFalse(os.path.lexists(self.lasted))

    def test_lost_shortcut_and_missing_version_info_block_rollback(self):
        old = self.package("1.15.0", 42)
        self.publish(old)
        self.publish(self.package("1.16.0", 51))
        (self.lasted / "版本.txt").unlink()
        self.lasted.unlink()
        self.publish(old, False)
        self.assertFalse(os.path.lexists(self.lasted))

    def test_changed_current_build_number_does_not_allow_downgrading(self):
        self.publish(self.package("1.16.0", 51))
        info = self.lasted / "版本.txt"
        info.write_text(info.read_text().replace("构建 51", "构建 41"))
        self.publish(self.package("1.16.1", 50), False)
        self.assertEqual(self.lasted.resolve(), self.root / "版本/v1.16.0")
        self.assertFalse((self.root / "版本/v1.16.1").exists())

    def test_modified_history_is_never_overwritten(self):
        archive = self.package("1.15.0", 42)
        self.publish(archive)
        (self.lasted / APK).write_text("local change")
        self.publish(archive, False)
        self.assertEqual((self.lasted / APK).read_text(), "local change")

    def test_parallel_release_order_is_numeric(self):
        files = [self.package(f"1.15.{patch}", 42 + patch) for patch in (10, 9, 2, 12, 7)]
        jobs = [subprocess.Popen([sys.executable, "-I", str(PUBLISH), str(p)],
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE) for p in files]
        results = [job.communicate(timeout=15) for job in jobs]
        self.assertTrue(all(p.returncode == 0 for p in jobs), results)
        self.assertEqual(self.lasted.resolve(), self.root / "版本/v1.15.12")
        self.assertEqual(len(list((self.root / "版本").iterdir())), len(files))

    def test_same_version_is_immutable(self):
        self.publish(self.package("1.15.0", 42))
        self.publish(self.package("1.15.0", 43), False)
        self.assertEqual((self.lasted / APK).read_text(), "1.15.0 42 " + APK)

    def test_preserves_existing_user_paths(self):
        package = self.package("1.15.0", 42)
        self.lasted.mkdir()
        (self.lasted / "mine").touch()
        self.publish(package, False)
        self.assertTrue((self.lasted / "mine").exists())
        (self.lasted / "mine").unlink()
        self.lasted.rmdir()
        self.lasted.symlink_to("my-own-folder")
        self.publish(package, False)
        self.assertEqual(os.readlink(self.lasted), "my-own-folder")


if __name__ == "__main__":
    unittest.main()
