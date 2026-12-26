"""The publish uploads only what the storage lacks and waits for the index."""

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "channel_index", ROOT / "scripts/channel-index.py"
)
INDEX = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(INDEX)

ARCHIVES = [
    ("linux-64", "a-1.0-0.conda"),
    ("linux-64", "b-2.0-1.conda"),
    ("noarch", "c-3.0-0.conda"),
]


class ChannelIndexTests(unittest.TestCase):
    def manifest(self, archives):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = Path(directory.name) / "published-manifest.json"
        path.write_text(
            json.dumps(
                {"packages": [{"subdir": s, "filename": f} for s, f in archives]}
            )
        )
        return path

    def test_manifest_archives_are_sorted_pairs(self):
        self.assertEqual(
            INDEX.manifest_archives(self.manifest(ARCHIVES)),
            sorted(ARCHIVES),
        )

    def test_missing_reports_only_what_the_storage_lacks(self):
        def status(url):
            return 200 if url.endswith("b-2.0-1.conda") else 404

        with patch.object(INDEX, "http_status", side_effect=status):
            present = {a for a in ARCHIVES if INDEX.in_storage("https://x/c", a)}
        self.assertEqual(present, {("linux-64", "b-2.0-1.conda")})

    def test_wait_returns_once_every_archive_is_listed(self):
        polls = [
            {"a-1.0-0.conda"},
            {"a-1.0-0.conda", "b-2.0-1.conda"},
            {"a-1.0-0.conda", "b-2.0-1.conda", "c-3.0-0.conda"},
        ]
        seen = []
        slept = []

        def fetch(channel, subdir):
            seen.append(subdir)
            return polls[min(len([s for s in seen if s == subdir]) - 1, len(polls) - 1)]

        missing = INDEX.wait_for_index(
            ARCHIVES, "https://x/c", 600, 30, fetch=fetch, sleep=slept.append
        )
        self.assertEqual(missing, [])
        # The third poll lists everything, so the loop sleeps twice.
        self.assertEqual(len(slept), 2)
        self.assertEqual(sorted(set(seen)), ["linux-64", "noarch"])

    def test_wait_gives_up_at_the_timeout_with_the_missing_archives(self):
        def fetch(channel, subdir):
            return {"a-1.0-0.conda"} if subdir == "linux-64" else set()

        now = [0.0]

        def sleep(seconds):
            now[0] += seconds

        with patch("builtins.print"):
            missing = INDEX.wait_for_index(
                ARCHIVES,
                "https://x/c",
                100,
                60,
                fetch=fetch,
                sleep=sleep,
                clock=lambda: now[0],
            )
        # Polls at 0, 60 and 100: the second sleep is cut to the remaining time.
        self.assertEqual(now[0], 100)
        self.assertEqual(
            missing, [("linux-64", "b-2.0-1.conda"), ("noarch", "c-3.0-0.conda")]
        )

    def test_indexed_archives_merges_subdirectories(self):
        def fetch(channel, subdir):
            return {"linux-64": {"a.conda"}, "noarch": {"b.conda"}}[subdir]

        self.assertEqual(
            INDEX.indexed_archives("https://x/c", {"noarch", "linux-64"}, fetch),
            {("linux-64", "a.conda"), ("noarch", "b.conda")},
        )


if __name__ == "__main__":
    unittest.main()
