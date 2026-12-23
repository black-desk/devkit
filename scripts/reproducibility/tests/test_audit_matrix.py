"""Exercise the audit matrix."""

import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location(
    "audit_matrix", ROOT / "scripts/reproducibility/audit-matrix.py"
)
MATRIX = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MATRIX)


class MatrixTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name) / "recipes"
        for name in ("b", "a"):
            (self.root / name).mkdir(parents=True)
            (self.root / name / "recipe.yaml").write_text("schema_version: 1\n")

    def test_empty_selection_lists_every_recipe(self):
        self.assertEqual(MATRIX.recipes(self.root), ["a", "b"])
        self.assertEqual(
            MATRIX.matrix([], self.root),
            {"include": [{"recipe": "a"}, {"recipe": "b"}]},
        )

    def test_unknown_recipe_is_rejected(self):
        with self.assertRaises(SystemExit):
            MATRIX.matrix(["missing"], self.root)

    def test_selection_is_sorted_and_deduplicated(self):
        self.assertEqual(
            MATRIX.matrix(["b", "a", "b"], self.root),
            {"include": [{"recipe": "a"}, {"recipe": "b"}]},
        )


if __name__ == "__main__":
    unittest.main()
