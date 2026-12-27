"""Exercise the per-recipe audit."""

import importlib.util
import io
import json
import re
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import compression.zstd

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location(
    "repro_audit", ROOT / "scripts/reproducibility/repro-audit.py"
)
REPRO = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REPRO)


def make_conda(path, payload, index):
    pkg = io.BytesIO()
    with tarfile.open(fileobj=pkg, mode="w") as tar:
        for name, data in payload.items():
            member = tarfile.TarInfo(name)
            member.size = len(data)
            tar.addfile(member, io.BytesIO(data))
    info = io.BytesIO()
    with tarfile.open(fileobj=info, mode="w") as tar:
        data = json.dumps(index).encode()
        member = tarfile.TarInfo("info/index.json")
        member.size = len(data)
        tar.addfile(member, io.BytesIO(data))
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("pkg-test.tar.zst", compression.zstd.compress(pkg.getvalue()))
        archive.writestr(
            "info-test.tar.zst", compression.zstd.compress(info.getvalue())
        )


class VariantTests(unittest.TestCase):
    def test_variant_config_matches_the_published_builds(self):
        self.assertEqual(
            REPRO.variant_config("perl"), REPRO.ROOT / "variants/result.yaml"
        )
        self.assertIsNone(REPRO.variant_config("ripgrep"))
        self.assertIsNone(REPRO.variant_config("ca-certificates"))
        self.assertIsNone(REPRO.variant_config("gnuconfig"))

    def test_variant_rule_matches_the_closure_driver(self):
        text = (REPRO.ROOT / "scripts/closure.sh").read_text()
        function = re.search(r"variant_args\(\) \{\n(.*?)\n\}\n", text, re.S)
        self.assertIsNotNone(function)
        body = re.search(r'case "\$recipe" in\n(.*?)\)\n', function.group(1), re.S)
        self.assertIsNotNone(body)
        listed = {name.strip() for name in body.group(1).split("|")}
        order = json.loads((REPRO.ROOT / "bootstrap-order.json").read_text())
        expected = {name for name in order if not REPRO.is_noarch(name)}
        self.assertEqual(listed, expected)


class AuditTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.output = self.root / "out"
        self.result = self.root / "results" / "test.json"

    def build_ok(self, payload, name="test"):
        def build(recipe, channel, output_dir, log_path):
            output_dir.mkdir(parents=True, exist_ok=True)
            archive = output_dir / "linux-64" / f"{name}.conda"
            archive.parent.mkdir(parents=True, exist_ok=True)
            make_conda(
                archive,
                payload,
                {"name": name, "version": "1.0", "build": "h1_2"},
            )
            return 0

        return build

    def test_equal_payload_is_equal(self):
        payload = {"lib/data": b"hello"}
        published = self.root / "published.conda"
        make_conda(
            published,
            payload,
            {"name": "test", "version": "1.0", "build": "h1_1"},
        )
        with (
            patch.object(REPRO, "build", self.build_ok(payload)),
            patch.object(REPRO.FETCH, "fetch", return_value=published),
        ):
            result = REPRO.audit(
                "test", "https://example.test", self.output, self.result
            )
        self.assertEqual(result["status"], "equal")
        self.assertEqual(result["comparisons"][0]["status"], "equal")

    def test_different_payload_is_different(self):
        payload = {"lib/data": b"hello"}
        published = self.root / "published.conda"
        make_conda(
            published,
            {"lib/data": b"world"},
            {"name": "test", "version": "1.0", "build": "h1_1"},
        )
        with (
            patch.object(REPRO, "build", self.build_ok(payload)),
            patch.object(REPRO.FETCH, "fetch", return_value=published),
        ):
            result = REPRO.audit(
                "test", "https://example.test", self.output, self.result
            )
        self.assertEqual(result["status"], "different")
        self.assertEqual(result["comparisons"][0]["status"], "different")

    def test_different_run_dependencies_are_different(self):
        payload = {"lib/data": b"hello"}
        published = self.root / "published.conda"
        make_conda(
            published,
            payload,
            {"name": "test", "version": "1.0", "build": "h1_1", "depends": ["perl"]},
        )
        with (
            patch.object(REPRO, "build", self.build_ok(payload)),
            patch.object(REPRO.FETCH, "fetch", return_value=published),
        ):
            result = REPRO.audit(
                "test", "https://example.test", self.output, self.result
            )
        self.assertEqual(result["status"], "different")
        self.assertFalse(result["comparisons"][0]["compare"]["depends_equal"])

    def test_build_failure_is_recorded(self):
        def build(recipe, channel, output_dir, log_path):
            log_path.parent.mkdir(parents=True, exist_ok=True)
            log_path.write_text("first\nsecond\n")
            return 1

        with patch.object(REPRO, "build", build):
            result = REPRO.audit(
                "test", "https://example.test", self.output, self.result
            )
        self.assertEqual(result["status"], "build-failed")
        self.assertEqual(result["build_exit_code"], 1)
        self.assertEqual(result["build_log_tail"], "first\nsecond")

    def test_missing_published_archive_is_recorded(self):
        payload = {"lib/data": b"hello"}
        with (
            patch.object(REPRO, "build", self.build_ok(payload)),
            patch.object(REPRO.FETCH, "fetch", side_effect=LookupError("not found")),
        ):
            result = REPRO.audit(
                "test", "https://example.test", self.output, self.result
            )
        self.assertEqual(result["status"], "not-published")
        self.assertIn("not found", result["comparisons"][0]["error"])

    def test_missing_archive_is_recorded(self):
        with patch.object(REPRO, "build", return_value=0):
            result = REPRO.audit(
                "test", "https://example.test", self.output, self.result
            )
        self.assertEqual(result["status"], "no-archive")


if __name__ == "__main__":
    unittest.main()
