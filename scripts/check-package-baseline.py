#!/usr/bin/env python3
"""Require the PR base and published main to agree on package inputs."""

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts/dependency-graph"))
from dependency_graph.plan import classify_changes  # noqa: E402


def main():
    published, base = sys.argv[1:]
    if not published:
        sys.exit("No successful main publication found. Run main Packages first.")
    changed_paths = subprocess.check_output(
        ["git", "diff", "--name-only", "--no-renames", "-z", published, base],
        cwd=ROOT,
        text=True,
    ).split("\0")
    recipes, global_change = classify_changes(str(ROOT), changed_paths)
    if recipes or global_change:
        sys.exit(
            f"PR base {base[:12]} and published main {published[:12]} have "
            "different package inputs. Run Packages again after the base "
            "publishes, or update the PR to the current published main."
        )


if __name__ == "__main__":
    main()
