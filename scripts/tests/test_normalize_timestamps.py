"""Exercise the timestamp normalization of package archives."""

import importlib.util
import io
import json
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path

import compression.zstd

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "normalize_timestamps", ROOT / "scripts/normalize-timestamps.py"
)
NORMALIZE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(NORMALIZE)

BUILD_PREFIX = "/tmp/devkit-build/out/bld/rattler-build_test/host_env_placehold"


def make_package(path, files, info_files=None):
    pkg = io.BytesIO()
    with tarfile.open(fileobj=pkg, mode="w") as tar:
        for name, data in files.items():
            member = tarfile.TarInfo(name)
            member.size = len(data)
            member.mtime = 12345
            member.uid = member.gid = 1000
            member.uname = member.gname = "builder"
            tar.addfile(member, io.BytesIO(data))
    info = io.BytesIO()
    with tarfile.open(fileobj=info, mode="w") as tar:
        for name, data in (info_files or {}).items():
            member = tarfile.TarInfo(name)
            member.size = len(data)
            member.mtime = 12345
            member.uid = member.gid = 1000
            member.uname = member.gname = "builder"
            tar.addfile(member, io.BytesIO(data))
    with zipfile.ZipFile(path, "w") as package:
        package.writestr("metadata.json", '{"conda_pkg_format_version": 2}')
        package.writestr(
            "pkg-test-1.0-0.tar.zst", compression.zstd.compress(pkg.getvalue())
        )
        package.writestr(
            "info-test-1.0-0.tar.zst", compression.zstd.compress(info.getvalue())
        )


def read_package(path):
    with zipfile.ZipFile(path) as package:
        entries = package.infolist()
        pkg_name = next(n for n in package.namelist() if n.startswith("pkg-"))
        info_name = next(n for n in package.namelist() if n.startswith("info-"))
        pkg_raw = compression.zstd.decompress(package.read(pkg_name))
        info_raw = compression.zstd.decompress(package.read(info_name))
    files, metadata = {}, {}
    with tarfile.open(fileobj=io.BytesIO(pkg_raw)) as tar:
        for member in tar:
            if member.isfile():
                files[member.name] = tar.extractfile(member).read()
                metadata[member.name] = (
                    member.mtime,
                    member.uid,
                    member.gid,
                    member.uname,
                    member.gname,
                )
    info_files = {}
    with tarfile.open(fileobj=io.BytesIO(info_raw)) as tar:
        for member in tar:
            if member.isfile():
                info_files[member.name] = tar.extractfile(member).read()
    return entries, files, metadata, info_files


class NormalizeTimestampsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_tar_members_are_normalized(self):
        archive = self.root / "test.conda"
        make_package(archive, {"lib/data": b"x"})
        NORMALIZE.normalize(archive)
        _, _, metadata, _ = read_package(archive)
        self.assertEqual(metadata["lib/data"], (NORMALIZE.FIXED_MTIME, 0, 0, "", ""))

    def test_info_timestamps_are_normalized(self):
        archive = self.root / "test.conda"
        rendered = (
            "build_dir: /tmp/devkit-build/out/bld/rattler-build_test\n"
            "  timestamp: 2026-12-21T17:59:08.024126058Z\n"
            "dependencies:\n"
            "      timestamp: 1797875948024\n"
        ).encode()
        index = b'{"timestamp": 1797875948024, "build": "h1_0"}'
        make_package(
            archive,
            {"lib/data": b"x"},
            {
                "info/index.json": index,
                "info/recipe/rendered_recipe.yaml": rendered,
            },
        )
        NORMALIZE.normalize(archive)
        _, _, _, info_files = read_package(archive)
        self.assertIn(
            f'"timestamp": {NORMALIZE.FIXED_MTIME * 1000}'.encode(),
            info_files["info/index.json"],
        )
        self.assertIn(
            f"  timestamp: {NORMALIZE.FIXED_TIMESTAMP}".encode(),
            info_files["info/recipe/rendered_recipe.yaml"],
        )
        # Only the build timestamp changes; the build directory and dependency
        # timestamps are part of the build inputs.
        self.assertIn(
            b"build_dir: /tmp/devkit-build/out/bld/rattler-build_test\n",
            info_files["info/recipe/rendered_recipe.yaml"],
        )
        self.assertIn(
            b"      timestamp: 1797875948024\n",
            info_files["info/recipe/rendered_recipe.yaml"],
        )

    def test_payload_and_paths_are_unchanged(self):
        archive = self.root / "test.conda"
        pc = f"prefix={BUILD_PREFIX}\n".encode()
        paths = json.dumps(
            {
                "paths": [
                    {
                        "_path": "lib/test.pc",
                        "path_type": "hardlink",
                        "file_mode": "text",
                        "prefix_placeholder": BUILD_PREFIX,
                    }
                ]
            }
        ).encode()
        make_package(
            archive,
            {"lib/test.pc": pc},
            {"info/paths.json": paths},
        )
        NORMALIZE.normalize(archive)
        _, files, _, info_files = read_package(archive)
        self.assertEqual(files["lib/test.pc"], pc)
        self.assertEqual(info_files["info/paths.json"], paths)

    def test_zip_entries_are_normalized(self):
        archive = self.root / "test.conda"
        make_package(archive, {"lib/data": b"x"})
        NORMALIZE.normalize(archive)
        entries, _, _, _ = read_package(archive)
        for entry in entries:
            self.assertEqual(entry.date_time, NORMALIZE.ZIP_DATE_TIME)
            self.assertEqual(entry.external_attr, NORMALIZE.ZIP_EXTERNAL_ATTR)

    def test_non_conda_archive_is_skipped(self):
        archive = self.root / "test.tar.bz2"
        archive.write_bytes(b"not a conda package")
        result = NORMALIZE.normalize(archive)
        self.assertTrue(result["skipped"])
        self.assertEqual(archive.read_bytes(), b"not a conda package")


if __name__ == "__main__":
    unittest.main()
