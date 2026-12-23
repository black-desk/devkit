#!/usr/bin/env python3
"""Write the GitHub Actions matrix for the reproducibility audit."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def recipes(root: Path = ROOT / "recipes") -> list[str]:
    return sorted(path.parent.name for path in root.glob("*/recipe.yaml"))


def matrix(selected: list[str], root: Path = ROOT / "recipes") -> dict:
    available = set(recipes(root))
    unknown = sorted(set(selected) - available)
    if unknown:
        raise SystemExit(f"error: unknown recipes: {', '.join(unknown)}")
    chosen = sorted(set(selected)) or recipes(root)
    return {"include": [{"recipe": name} for name in chosen]}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--recipes",
        default="",
        help="space-separated recipe names; empty selects every recipe",
    )
    args = parser.parse_args()
    selected = args.recipes.split() or recipes()
    print(json.dumps(matrix(selected), separators=(",", ":")))


if __name__ == "__main__":
    main()
