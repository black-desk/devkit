import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ordinary-cache.sh"


class OrdinaryCacheTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.artifacts = self.root / "artifacts"
        self.artifacts.mkdir()
        self.channel = self.root / "channels/ordinary/linux-64"
        self.channel.mkdir(parents=True)
        self.destination = self.root / "cache"
        gh = self.root / "gh"
        gh.write_text('#!/usr/bin/env bash\ncp "$ARTIFACTS/$5.tar.gz" "$7"\n')
        gh.chmod(0o755)
        self.env = {
            **os.environ,
            "PATH": f"{self.root}:{os.environ['PATH']}",
            "ARTIFACTS": str(self.artifacts),
        }

    def run_cache(self, *args, listing=None):
        return subprocess.run(
            ["bash", SCRIPT, *args],
            env=self.env,
            input=listing,
            text=True,
            capture_output=True,
        )

    def pack(self, artifact, payload):
        archive = self.channel / "tool.conda"
        archive.write_text(payload)
        archive.with_suffix(".conda.fingerprint.json").write_text("{}")
        result = self.run_cache(
            "pack", self.channel.parents[1], self.artifacts / f"{artifact}.tar.gz"
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_recovers_completed_archives_from_the_highest_failed_level(self):
        (self.channel / "unfinished.conda").touch()
        (self.channel / "orphan.conda.fingerprint.json").touch()
        (self.channel / "repodata.json").touch()
        self.pack("ordinary-level-1", "completed level")
        self.pack("ordinary-cache-2-9", "older attempt")
        self.pack("ordinary-cache-2-10", "latest work")
        result = self.run_cache(
            "fetch",
            "123",
            self.destination,
            listing=(
                "ordinary-cache-2-9\nordinary-level-1\nordinary-cache-2-10\n"
                "ordinary-channel\nclosure-channel\n"
            ),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        packages = self.destination / "linux-64"
        self.assertEqual((packages / "tool.conda").read_text(), "latest work")
        self.assertEqual(
            sorted(p.name for p in packages.iterdir()),
            ["tool.conda", "tool.conda.fingerprint.json"],
        )

    def test_prefers_a_sealed_channel_and_then_a_completed_level(self):
        self.pack("ordinary-cache-2-2", "failed attempt")
        self.pack("ordinary-level-2", "completed level")
        self.pack("ordinary-channel", "sealed channel")
        listing = "ordinary-level-2\nordinary-channel\nordinary-cache-2-2\n"
        for missing, expected in (
            (None, "sealed channel"),
            ("ordinary-channel", "completed level"),
        ):
            with self.subTest(expected=expected):
                if missing:
                    (self.artifacts / f"{missing}.tar.gz").unlink()
                    shutil.rmtree(self.destination)
                result = self.run_cache(
                    "fetch", "123", self.destination, listing=listing
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                archive = self.destination / "linux-64/tool.conda"
                self.assertEqual(archive.read_text(), expected)

    def test_empty_cache_leaves_nothing_to_upload_or_restore(self):
        output = self.artifacts / "ordinary-cache-0-1.tar.gz"
        packed = self.run_cache("pack", self.channel.parents[1], output)
        self.assertEqual(packed.returncode, 3, packed.stderr)
        self.assertFalse(output.exists())
        fetched = self.run_cache(
            "fetch", "123", self.destination, listing="ordinary-cache-0-1\n"
        )
        self.assertEqual(fetched.returncode, 3, fetched.stderr)
        self.assertFalse(self.destination.exists())
