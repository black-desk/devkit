#!/usr/bin/env python3
"""Read the published generation or check the one recorded by Plan."""

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "dependency-graph"))
from dependency_graph import fingerprints as FP  # noqa: E402


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("channel")
    parser.add_argument("--plan", type=Path)
    parser.add_argument("--allow-version")
    args = parser.parse_args()
    entry = FP.newest_of_name(args.channel, FP.MANIFEST_PACKAGE)
    current = entry["version"] if entry else "unpublished"
    if not args.plan:
        print(current)
        return
    planned = json.loads(args.plan.read_text())["published_generation"]
    if current not in (planned, args.allow_version):
        sys.exit(
            f"Published channel changed from {planned} to {current}. "
            "Re-run the entire Packages workflow from Plan."
        )


if __name__ == "__main__":
    main()
