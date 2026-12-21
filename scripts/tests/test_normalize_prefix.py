"""Exercise the fixed-prefix and timestamp normalization of package archives."""

import hashlib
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
    "normalize_prefix", ROOT / "scripts/normalize-prefix.py"
)
NORMALIZE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(NORMALIZE)


def make_package(path, files, placeholders):
    pkg = io.BytesIO()
    with tarfile.open(fileobj=pkg, mode="w") as tar:
        for name, data in files.items():
            member = tarfile.TarInfo(name)
            member.size = len(data)
            member.mtime = 12345
            tar.addfile(member, io.BytesIO(data))
    paths = {"paths": []}
    for name, placeholder in placeholders.items():
        data = files[name]
        paths["paths"].append(
            {
                "_path": name,
                "path_type": "hardlink",
                "file_mode": "text",
                "prefix_placeholder": placeholder,
                "sha256": hashlib.sha256(data).hexdigest(),
                "size_in_bytes": len(data),
            }
        )
    info = io.BytesIO()
    with tarfile.open(fileobj=info, mode="w") as tar:
        data = json.dumps(paths).encode()
        member = tarfile.TarInfo("info/paths.json")
        member.size = len(data)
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
        pkg_name = next(n for n in package.namelist() if n.startswith("pkg-"))
        info_name = next(n for n in package.namelist() if n.startswith("info-"))
        pkg_raw = compression.zstd.decompress(package.read(pkg_name))
        info_raw = compression.zstd.decompress(package.read(info_name))
    files, mtimes = {}, {}
    with tarfile.open(fileobj=io.BytesIO(pkg_raw)) as tar:
        for member in tar:
            if member.isfile():
                files[member.name] = tar.extractfile(member).read()
                mtimes[member.name] = member.mtime
    paths = None
    with tarfile.open(fileobj=io.BytesIO(info_raw)) as tar:
        for member in tar:
            if member.name == "info/paths.json":
                paths = json.loads(tar.extractfile(member).read())
    return files, mtimes, paths


class NormalizeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_text_prefix_is_rewritten(self):
        archive = self.root / "test.conda"
        build_prefix = "/tmp/build/bld/rattler-build_test/host_env_placehold"
        content = f"prefix={build_prefix}\n".encode()
        make_package(archive, {"lib/test.pc": content}, {"lib/test.pc": build_prefix})
        NORMALIZE.normalize(archive)
        files, _, paths = read_package(archive)
        expected = f"prefix={NORMALIZE.FIXED_PLACEHOLDER}\n".encode()
        self.assertEqual(files["lib/test.pc"], expected)
        entry = paths["paths"][0]
        self.assertEqual(entry["prefix_placeholder"], NORMALIZE.FIXED_PLACEHOLDER)
        self.assertEqual(entry["sha256"], hashlib.sha256(expected).hexdigest())
        self.assertEqual(entry["size_in_bytes"], len(expected))

    def test_tar_timestamps_are_normalized(self):
        archive = self.root / "test.conda"
        make_package(archive, {"lib/data": b"x"}, {})
        NORMALIZE.normalize(archive)
        _, mtimes, _ = read_package(archive)
        self.assertEqual(mtimes["lib/data"], NORMALIZE.FIXED_MTIME)

    def test_binary_placeholder_is_refused(self):
        archive = self.root / "test.conda"
        make_package(archive, {"lib/data": b"x"}, {})
        with zipfile.ZipFile(archive) as package:
            pkg_name = next(n for n in package.namelist() if n.startswith("pkg-"))
            info_name = next(n for n in package.namelist() if n.startswith("info-"))
            pkg_raw = compression.zstd.decompress(package.read(pkg_name))
            info_raw = compression.zstd.decompress(package.read(info_name))
        paths = json.loads(
            tarfile.open(fileobj=io.BytesIO(info_raw))
            .extractfile("info/paths.json")
            .read()
        )
        paths["paths"].append(
            {
                "_path": "lib/data",
                "path_type": "hardlink",
                "file_mode": "binary",
                "prefix_placeholder": "/tmp/build",
                "sha256": "0" * 64,
                "size_in_bytes": 1,
            }
        )
        info = io.BytesIO()
        with tarfile.open(fileobj=info, mode="w") as tar:
            data = json.dumps(paths).encode()
            member = tarfile.TarInfo("info/paths.json")
            member.size = len(data)
            tar.addfile(member, io.BytesIO(data))
        with zipfile.ZipFile(archive, "w") as package:
            package.writestr("metadata.json", '{"conda_pkg_format_version": 2}')
            package.writestr(
                "pkg-test-1.0-0.tar.zst", compression.zstd.compress(pkg_raw)
            )
            package.writestr(
                "info-test-1.0-0.tar.zst", compression.zstd.compress(info.getvalue())
            )
        with self.assertRaises(SystemExit):
            NORMALIZE.normalize(archive)


if __name__ == "__main__":
    unittest.main()
