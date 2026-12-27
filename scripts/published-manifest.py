#!/usr/bin/env python3
"""Write the published-set manifest from a channel's repodata.

The publish job merges the stage channels into channels/result and indexes
them before uploading. The repodata therefore describes exactly the archives
that will be uploaded, with the package name, version, build and subdirectory
taken from the archive index rather than parsed from the filename.
"""

import argparse
import json
from pathlib import Path


def manifest(channel: Path) -> dict:
    packages = []
    for subdir in ("linux-64", "noarch"):
        repodata = channel / subdir / "repodata.json"
        if not repodata.is_file():
            continue
        data = json.loads(repodata.read_text())
        for section in ("packages.conda", "packages"):
            for filename, info in (data.get(section) or {}).items():
                packages.append(
                    {
                        "name": info["name"],
                        "version": info["version"],
                        "build": info["build"],
                        "build_number": info["build_number"],
                        "subdir": subdir,
                        "filename": filename,
                    }
                )
    return {"schema": 1, "packages": packages}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--channel", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    data = manifest(args.channel)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(data, indent=2) + "\n")
    print(f"published manifest: {len(data['packages'])} package(s)")


if __name__ == "__main__":
    main()
