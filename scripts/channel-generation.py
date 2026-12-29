#!/usr/bin/env python3
"""Read the published generation or check the one recorded by Plan."""

import argparse
import hashlib
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "dependency-graph"))
from dependency_graph import fingerprints as FP  # noqa: E402


def read_indexes(channel):
    indexes = {}
    for subdir in ("linux-64", "noarch"):
        url = f"{channel.rstrip('/')}/{subdir}/repodata.json"
        if url.startswith(("http://", "https://")):
            url += f"?ts={time.time_ns()}"
        indexes[subdir] = FP.fetch_json(url)
    return indexes


def index_digest(indexes):
    return hashlib.sha256(FP.canonical(indexes)).hexdigest()


def remove_publication_additions(indexes, candidate, previous, manifest_version):
    """Ignore only this publication's additions when a partial upload is retried."""
    recorded = {(entry["subdir"], entry["filename"]) for entry in previous["packages"]}
    for subdir, index in indexes.items():
        files = {path.name: path for path in (candidate / subdir).glob("*.conda")}
        for section in ("packages", "packages.conda"):
            entries = index.get(section) or {}
            for filename in files.keys() & entries.keys():
                if (subdir, filename) in recorded:
                    continue
                info = entries[filename]
                own_manifest = (
                    info["name"] == FP.MANIFEST_PACKAGE
                    and info["version"] == manifest_version
                )
                if own_manifest or info.get("sha256") == FP.sha256_file(
                    files[filename]
                ):
                    del entries[filename]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("channel")
    parser.add_argument("--plan", type=Path)
    parser.add_argument("--allow-version")
    parser.add_argument("--index-digest", action="store_true")
    parser.add_argument("--promotion-output", type=Path)
    args = parser.parse_args()
    if args.index_digest:
        print(index_digest(read_indexes(args.channel)))
        return
    entry = FP.newest_of_name(args.channel, FP.MANIFEST_PACKAGE)
    current = entry["version"] if entry else "unpublished"
    if not args.plan:
        print(current)
        return
    plan = json.loads(args.plan.read_text())
    planned = plan["published_generation"]
    if current not in (planned, args.allow_version):
        sys.exit(
            f"Published channel changed from {planned} to {current}. "
            "Re-run the entire Packages workflow from Plan."
        )
    if args.promotion_output:
        indexes = read_indexes(args.channel)
        expected = plan["published_index_sha256"]
        if index_digest(indexes) != expected:
            previous = json.loads(Path(os.environ["DEVKIT_FINGERPRINTS"]).read_text())
            remove_publication_additions(
                indexes, args.promotion_output, previous, args.allow_version
            )
            if index_digest(indexes) != expected:
                sys.exit(
                    "Published index changed since this PR was tested. "
                    "Re-run the entire Packages workflow from Plan."
                )


if __name__ == "__main__":
    main()
