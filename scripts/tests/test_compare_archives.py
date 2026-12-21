"""Exercise the archive comparison tool."""

import importlib.util
import io
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path

import compression.zstd

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "compare_archives", ROOT / "scripts/compare-archives.py"
)
COMPARE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(COMPARE)


def make_conda(path, files, symlinks=(), info=b"{}"):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w") as tar:
        for name, data in files.items():
            member = tarfile.TarInfo(name)
            member.size = len(data)
            tar.addfile(member, io.BytesIO(data))
        for name, target in symlinks:
            member = tarfile.TarInfo(name)
            member.type = tarfile.SYMTYPE
            member.linkname = target
            tar.addfile(member)
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(
            "pkg-test-1.0-0.tar.zst", compression.zstd.compress(raw.getvalue())
        )
        archive.writestr("info-test-1.0-0.tar.zst", compression.zstd.compress(info))


def make_tar_bz2(path, files):
    with tarfile.open(path, "w:bz2") as tar:
        for name, data in files.items():
            member = tarfile.TarInfo(name)
            member.size = len(data)
            tar.addfile(member, io.BytesIO(data))


class CompareTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_equal_archives_compare_equal(self):
        first = self.root / "a.conda"
        second = self.root / "b.conda"
        make_conda(first, {"lib/data": b"hello"})
        make_conda(second, {"lib/data": b"hello"})
        report = COMPARE.compare(COMPARE.members(first), COMPARE.members(second))
        self.assertTrue(report["equal"])
        self.assertEqual(report["differences"], [])

    def test_different_content_is_reported(self):
        first = self.root / "a.conda"
        second = self.root / "b.conda"
        make_conda(first, {"lib/data": b"hello"})
        make_conda(second, {"lib/data": b"world"})
        report = COMPARE.compare(COMPARE.members(first), COMPARE.members(second))
        self.assertFalse(report["equal"])
        self.assertEqual(
            [difference["path"] for difference in report["differences"]],
            ["lib/data"],
        )

    def test_missing_file_is_reported(self):
        first = self.root / "a.conda"
        second = self.root / "b.conda"
        make_conda(first, {"lib/a": b"1", "lib/b": b"2"})
        make_conda(second, {"lib/a": b"1"})
        report = COMPARE.compare(COMPARE.members(first), COMPARE.members(second))
        self.assertEqual(
            [
                (difference["status"], difference["path"])
                for difference in report["differences"]
            ],
            [("only-in-first", "lib/b")],
        )

    def test_info_is_ignored(self):
        first = self.root / "a.tar.bz2"
        second = self.root / "b.tar.bz2"
        make_tar_bz2(first, {"info/index.json": b'{"build": 1}', "lib/data": b"x"})
        make_tar_bz2(second, {"info/index.json": b'{"build": 2}', "lib/data": b"x"})
        report = COMPARE.compare(COMPARE.members(first), COMPARE.members(second))
        self.assertTrue(report["equal"])

    def test_symlink_target_is_compared(self):
        first = self.root / "a.conda"
        second = self.root / "b.conda"
        make_conda(first, {}, symlinks=[("lib/link", "target-a")])
        make_conda(second, {}, symlinks=[("lib/link", "target-b")])
        report = COMPARE.compare(COMPARE.members(first), COMPARE.members(second))
        self.assertFalse(report["equal"])


if __name__ == "__main__":
    unittest.main()
