import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "channel_generation", ROOT / "scripts/channel-generation.py"
)
GENERATION = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GENERATION)


class IndexTests(unittest.TestCase):
    def test_digest_detects_manual_removal_without_a_new_generation(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for subdir in ("linux-64", "noarch"):
                path = root / subdir / "repodata.json"
                path.parent.mkdir()
                path.write_text(json.dumps({"packages.conda": {"old.conda": {}}}))
            before = GENERATION.index_digest(GENERATION.read_indexes(root.as_uri()))
            (root / "linux-64/repodata.json").write_text('{"packages.conda": {}}')
            self.assertNotEqual(
                before, GENERATION.index_digest(GENERATION.read_indexes(root.as_uri()))
            )

    def test_retry_ignores_matching_additions_and_keeps_other_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            (output / "linux-64").mkdir()
            (output / "noarch").mkdir()
            new = output / "linux-64/new.conda"
            new.write_bytes(b"new archive")
            manifest = output / "noarch/devkit-manifest-0.42-noarch.conda"
            manifest.touch()
            previous = {"packages": [{"subdir": "linux-64", "filename": "old.conda"}]}
            old = {"name": "old", "sha256": "old bytes"}
            current = {
                "linux-64": {
                    "packages.conda": {
                        "old.conda": old,
                        new.name: {
                            "name": "new",
                            "sha256": GENERATION.FP.sha256_file(new),
                        },
                        "unexpected.conda": {
                            "name": "unexpected",
                            "sha256": "different",
                        },
                    }
                },
                "noarch": {
                    "packages.conda": {
                        manifest.name: {"name": "devkit-manifest", "version": "0.42"}
                    }
                },
            }
            (output / "linux-64/unexpected.conda").write_bytes(b"local archive")
            GENERATION.remove_publication_additions(current, output, previous, "0.42")
            self.assertEqual(current["noarch"]["packages.conda"], {})
            self.assertEqual(
                set(current["linux-64"]["packages.conda"]),
                {"old.conda", "unexpected.conda"},
            )
