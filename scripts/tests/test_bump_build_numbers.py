"""The bump script turns verification failures into build number bumps."""

import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "bump_build_numbers", ROOT / "scripts/bump-build-numbers.py"
)
BUMP = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(BUMP)

FAILURES = """recipes/lib\tlib 1.0 3 changed without a bump: ["bin/lib"]
recipes/tool\ttool 2.0 1 changed without a bump: ["bin/tool"]
recipes/lib\tlib 1.0 3 changed without a bump: ["bin/other"]
recipes/clangd\tclangd 23.1.3 12 is bumped but equal to the published archive
"""


class BumpTests(unittest.TestCase):
    def test_failures_name_each_recipe_once_and_skip_equal_bumps(self):
        self.assertEqual(
            BUMP.recipes_from_failures(FAILURES), ["lib", "tool", "clangd"]
        )

    def test_bump_raises_every_output_of_a_recipe(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            recipe = root / "recipes" / "pair"
            recipe.mkdir(parents=True)
            (recipe / "recipe.yaml").write_text(
                "build:\n  number: 4\n  string: h${{ hash }}_${{ build_number }}\n"
                "outputs:\n  - package:\n      name: a\n    build:\n      number: 4\n"
                "  - package:\n      name: b\n    build:\n      number: 9\n"
            )
            changed = BUMP.bump(recipe)
            self.assertEqual([c[1:] for c in changed], [(4, 5), (4, 5), (9, 10)])
            numbers = [
                int(line.split(":")[1])
                for line in (recipe / "recipe.yaml").read_text().splitlines()
                if "number:" in line
            ]
            self.assertEqual(numbers, [5, 5, 10])


if __name__ == "__main__":
    unittest.main()
