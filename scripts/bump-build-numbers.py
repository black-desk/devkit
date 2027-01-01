#!/usr/bin/env python3
"""Raise the build number of recipes.

The build number is the author's claim that an output changed, and CI
verifies it: a package that changed without a bump is reported in the
verify-failures file of the ordinary stage. This script turns that report
into the bump. Every output of a recipe moves together, as the planner
schedules them.
"""

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NUMBER = re.compile(r"^(\s*number:\s*)(\d+)(\s*)$")
FAILURE = re.compile(r"^recipes/(?P<recipe>[^\t/]+)\t")


def recipes_from_failures(text: str) -> list[str]:
    recipes = []
    for line in text.splitlines():
        match = FAILURE.match(line)
        if match and match["recipe"] not in recipes:
            recipes.append(match["recipe"])
    return recipes


def bump(recipe_dir: Path) -> list[tuple[str, int, int]]:
    """Raise every build number of a recipe; returns (path, old, new)."""
    path = recipe_dir / "recipe.yaml"
    changed = []
    out = []
    for line in path.read_text().splitlines(keepends=True):
        match = NUMBER.match(line.rstrip("\n"))
        if match:
            old = int(match.group(2))
            out.append(f"{match.group(1)}{old + 1}{match.group(3)}\n")
            changed.append((path.name, old, old + 1))
        else:
            out.append(line)
    if not changed:
        raise SystemExit(f"error: no build number in {path}")
    path.write_text("".join(out))
    return changed


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--failures",
        type=Path,
        nargs="*",
        default=[],
        help="verify-failures files from the ordinary build stage",
    )
    parser.add_argument("--recipe", nargs="*", default=[], help="recipe names")
    args = parser.parse_args()
    recipes = list(args.recipe)
    for path in args.failures:
        for recipe in recipes_from_failures(path.read_text()):
            if recipe not in recipes:
                recipes.append(recipe)
    if not recipes:
        print("nothing to bump", file=sys.stderr)
        return 0
    for recipe in recipes:
        recipe_dir = ROOT / "recipes" / recipe
        if not (recipe_dir / "recipe.yaml").is_file():
            raise SystemExit(f"error: no recipe recipes/{recipe}")
        for _, old, new in bump(recipe_dir):
            print(f"recipes/{recipe}: build number {old} -> {new}")
    print(
        "Commit the bump and push; CI rebuilds the bumped packages and takes the rest."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
