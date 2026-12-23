"""Exercise the audit report aggregation."""

import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location(
    "repro_report", ROOT / "scripts/reproducibility/repro-report.py"
)
REPORT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REPORT)


class ReportTests(unittest.TestCase):
    def test_summarize_counts_and_detects_missing(self):
        results = [
            {"recipe": "b", "status": "different", "comparisons": []},
            {"recipe": "a", "status": "equal", "comparisons": []},
        ]
        summary = REPORT.summarize(results, ["a", "b", "c"])
        self.assertEqual(summary["counts"], {"different": 1, "equal": 1, "missing": 1})
        self.assertEqual(
            [item["recipe"] for item in summary["packages"]], ["b", "c", "a"]
        )

    def test_detail_lists_the_first_differences(self):
        item = {
            "status": "different",
            "comparisons": [
                {
                    "status": "different",
                    "compare": {"differences": [{"path": "lib/a"}, {"path": "lib/b"}]},
                }
            ],
        }
        detail = REPORT.detail(item)
        self.assertIn("lib/a", detail)
        self.assertIn("1 archive(s) differ", detail)

    def test_detail_uses_the_build_log_tail(self):
        item = {
            "status": "build-failed",
            "build_log_tail": "first\nsecond\nlast line",
        }
        self.assertEqual(REPORT.detail(item), "last line")

    def test_markdown_contains_the_counts_and_packages(self):
        summary = {
            "generated_at": "2026-01-01T00:00:00+00:00",
            "channel": "https://example.test",
            "counts": {"different": 1, "equal": 2},
            "packages": [
                {"recipe": "b", "status": "different", "comparisons": []},
                {"recipe": "a", "status": "equal", "comparisons": []},
            ],
        }
        report = REPORT.markdown(summary)
        self.assertIn("| different | 1 |", report)
        self.assertIn("| `b` | different |", report)
        self.assertIn("| `a` | equal |", report)


if __name__ == "__main__":
    unittest.main()
