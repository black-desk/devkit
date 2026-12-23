"""Exercise the published-archive fetcher."""

import importlib.util
import hashlib
import io
import json
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import compression.zstd

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location(
    "fetch_published", ROOT / "scripts/reproducibility/fetch-published.py"
)
FETCH = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FETCH)


class FakeResponse:
    def __init__(self, data):
        self.data = data

    def read(self, size=-1):
        chunk, self.data = self.data[:size], self.data[size:]
        return chunk

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


def make_conda(path, index):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w") as tar:
        data = json.dumps(index).encode()
        member = tarfile.TarInfo("info/index.json")
        member.size = len(data)
        tar.addfile(member, io.BytesIO(data))
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(
            "pkg-x-1.0-0.tar.zst", compression.zstd.compress(raw.getvalue())
        )
        archive.writestr(
            "info-x-1.0-0.tar.zst", compression.zstd.compress(raw.getvalue())
        )


class FetchTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_read_index(self):
        archive = self.root / "x.conda"
        make_conda(archive, {"name": "x", "version": "1.0", "build": "h1_2"})
        self.assertEqual(FETCH.read_index(archive)["build"], "h1_2")

    def test_newest_build_wins(self):
        repodata = {
            "packages.conda": {
                "x-1.0-h1_1.conda": {"name": "x", "version": "1.0", "build_number": 1},
                "x-1.0-h1_3.conda": {"name": "x", "version": "1.0", "build_number": 3},
                "x-1.0-h1_2.conda": {"name": "x", "version": "1.0", "build_number": 2},
            }
        }
        filename, entry = FETCH.newest(repodata, "x", "1.0")
        self.assertEqual(filename, "x-1.0-h1_3.conda")
        self.assertEqual(entry["build_number"], 3)

    def test_fetch_downloads_the_newest_archive(self):
        archive = self.root / "rebuilt.conda"
        make_conda(archive, {"name": "x", "version": "1.0", "build": "h1_4"})
        repodata = {
            "packages.conda": {
                "x-1.0-h1_3.conda": {"name": "x", "version": "1.0", "build_number": 3}
            }
        }
        with (
            patch.object(FETCH, "fetch_json", return_value=repodata) as fetch_json,
            patch.object(FETCH, "download") as download,
        ):
            target = FETCH.fetch(
                "https://example.test/channel", archive, self.root / "pub"
            )
        self.assertEqual(target, self.root / "pub/linux-64/x-1.0-h1_3.conda")
        fetch_json.assert_called_once()
        self.assertIn(
            "https://example.test/channel/linux-64/repodata.json?audit=",
            fetch_json.call_args.args[0],
        )
        download.assert_called_once_with(
            "https://example.test/channel/linux-64/x-1.0-h1_3.conda",
            target,
            None,
        )

    def test_fetch_reports_a_missing_package(self):
        archive = self.root / "rebuilt.conda"
        make_conda(archive, {"name": "x", "version": "1.0"})
        with patch.object(FETCH, "fetch_json", return_value={"packages.conda": {}}):
            with self.assertRaises(LookupError):
                FETCH.fetch("https://example.test", archive, self.root / "pub")

    def test_download_writes_and_checks_the_checksum(self):
        data = b"package"
        target = self.root / "x.conda"
        checksum = hashlib.sha256(data).hexdigest()
        with patch("urllib.request.urlopen", return_value=FakeResponse(data)):
            FETCH.download("https://example.test/x", target, checksum)
        self.assertEqual(target.read_bytes(), data)

    def test_download_rejects_a_checksum_mismatch(self):
        target = self.root / "x.conda"
        with patch("urllib.request.urlopen", return_value=FakeResponse(b"package")):
            with self.assertRaises(ValueError):
                FETCH.download("https://example.test/x", target, "0" * 64)


if __name__ == "__main__":
    unittest.main()
