"""Exercise the keep computation of the channel cleanup."""

import datetime as dt
import importlib.util
import unittest
from unittest.mock import patch
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "channel_cleanup", ROOT / "scripts/channel-cleanup.py"
)
CLEANUP = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CLEANUP)


def variant(
    filename,
    version,
    platform="linux-64",
    yanked=None,
    created="2026-10-01T00:00:00+00:00",
):
    return {
        "filename": filename,
        "version": version,
        "platform": platform,
        "yankedReason": yanked,
        "createdAt": created,
    }


class VariantPagingTests(unittest.TestCase):
    def test_variants_starts_at_page_zero(self):
        pages = [
            {
                "package": {
                    "variants": {
                        "current": 0,
                        "pages": 2,
                        "page": [{"filename": "a"}],
                    }
                }
            },
            {
                "package": {
                    "variants": {
                        "current": 1,
                        "pages": 2,
                        "page": [{"filename": "b"}],
                    }
                }
            },
        ]
        with patch.object(CLEANUP, "graphql", side_effect=pages) as query:
            items = CLEANUP.variants("token", "black-desk", "zlib")
        self.assertEqual([item["filename"] for item in items], ["a", "b"])
        self.assertEqual(
            [call.args[2]["page"] for call in query.call_args_list], [0, 1]
        )


class StaleTests(unittest.TestCase):
    def test_rebuilt_name_loses_only_its_older_builds(self):
        manifest = [
            {
                "name": "zlib",
                "version": "1.3.2",
                "subdir": "linux-64",
                "filename": "zlib-1.3.2-h1_15.conda",
            }
        ]
        variants = {
            "zlib": [
                variant("zlib-1.3.2-h1_15.conda", "1.3.2"),
                variant("zlib-1.3.2-h1_14.conda", "1.3.2"),
                variant("zlib-1.3.2-h1_13.conda", "1.3.2"),
                variant("zlib-1.2.13-h1_5.conda", "1.2.13"),
            ]
        }
        items = CLEANUP.compute_stale(manifest, variants)
        self.assertEqual(
            [item["filename"] for item in items],
            ["zlib-1.3.2-h1_13.conda", "zlib-1.3.2-h1_14.conda"],
        )

    def test_name_not_rebuilt_is_untouched(self):
        manifest = [
            {
                "name": "curl",
                "version": "8.22.0",
                "subdir": "linux-64",
                "filename": "curl-8.22.0-h1_3.conda",
            }
        ]
        variants = {
            "curl": [variant("curl-8.22.0-h1_3.conda", "8.22.0")],
            "zlib": [variant("zlib-1.3.2-h1_14.conda", "1.3.2")],
        }
        self.assertEqual(CLEANUP.compute_stale(manifest, variants), [])

    def test_version_bump_keeps_the_old_version(self):
        manifest = [
            {
                "name": "zlib",
                "version": "1.3.2",
                "subdir": "linux-64",
                "filename": "zlib-1.3.2-h1_15.conda",
            }
        ]
        variants = {"zlib": [variant("zlib-1.2.13-h1_5.conda", "1.2.13")]}
        self.assertEqual(CLEANUP.compute_stale(manifest, variants), [])

    def test_newest_manifest_replaces_the_older_manifest_versions(self):
        manifest = [
            {
                "name": "devkit-manifest",
                "version": "0.2000000000",
                "subdir": "noarch",
                "filename": "devkit-manifest-0.2000000000-noarch_0.conda",
            }
        ]
        variants = [
            {
                "filename": "devkit-manifest-0.2000000000-noarch_0.conda",
                "platform": "noarch",
                "version": "0.2000000000",
                "yankedReason": None,
            },
            {
                "filename": "devkit-manifest-0.1000000000-noarch_0.conda",
                "platform": "noarch",
                "version": "0.1000000000",
                "yankedReason": None,
            },
        ]
        items = CLEANUP.compute_stale(manifest, {"devkit-manifest": variants})
        self.assertEqual(
            [item["filename"] for item in items],
            ["devkit-manifest-0.1000000000-noarch_0.conda"],
        )

    def test_already_yanked_variants_are_left_alone(self):
        manifest = [
            {
                "name": "zlib",
                "version": "1.3.2",
                "subdir": "linux-64",
                "filename": "zlib-1.3.2-h1_15.conda",
            }
        ]
        variants = {"zlib": [variant("zlib-1.3.2-h1_14.conda", "1.3.2", yanked="old")]}
        self.assertEqual(CLEANUP.compute_stale(manifest, variants), [])

    def test_platform_is_part_of_the_key(self):
        manifest = [
            {
                "name": "glib",
                "version": "2.0",
                "subdir": "noarch",
                "filename": "glib-2.0-h1_1.conda",
            }
        ]
        variants = {
            "glib": [
                variant("glib-2.0-h1_1.conda", "2.0", platform="noarch"),
                variant("glib-2.0-h1_1.conda", "2.0", platform="linux-64"),
            ]
        }
        self.assertEqual(CLEANUP.compute_stale(manifest, variants), [])


if __name__ == "__main__":
    unittest.main()
