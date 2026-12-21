#!/usr/bin/env python3
"""Compare the payload of two package archives, ignoring build metadata.

Phase 3a of the maintenance plan: a strict comparison of every file outside
info/. Build number and build string live in info/, so an identical rebuild
compares equal without normalization. Normalization beyond build metadata
needs a written reason beside the comparison rule.
"""

import argparse
import hashlib
import io
import json
import tarfile
import zipfile
from pathlib import Path

import compression.zstd

CHUNK = 1024 * 1024


def members(archive: Path) -> dict[str, dict]:
    """Return path -> description for payload members outside info/."""
    if archive.name.endswith(".conda"):
        with zipfile.ZipFile(archive) as z:
            name = next(n for n in z.namelist() if n.startswith("pkg-"))
            raw = compression.zstd.decompress(z.read(name))
        return _tar_members(io.BytesIO(raw))
    if archive.name.endswith(".tar.bz2"):
        with archive.open("rb") as stream:
            return _tar_members(stream, "r:bz2")
    raise SystemExit(f"error: unsupported archive: {archive}")


def _tar_members(source, mode="r:") -> dict[str, dict]:
    with tarfile.open(fileobj=source, mode=mode) as tar:
        result: dict[str, dict] = {}
        for member in tar:
            if member.name == "info" or member.name.startswith("info/"):
                continue
            if member.isdir():
                continue
            if member.issym():
                result[member.name] = {"kind": "symlink", "target": member.linkname}
            elif member.islnk():
                result[member.name] = {"kind": "hardlink", "target": member.linkname}
            elif member.isfile():
                digest = hashlib.sha256()
                stream = tar.extractfile(member)
                while chunk := stream.read(CHUNK):
                    digest.update(chunk)
                result[member.name] = {"kind": "file", "sha256": digest.hexdigest()}
            else:
                result[member.name] = {"kind": "other", "type": member.type}
        return result


def compare(first: dict[str, dict], second: dict[str, dict]) -> dict:
    differences = []
    for path in sorted(set(first) | set(second)):
        if path not in first:
            differences.append({"path": path, "status": "only-in-second"})
        elif path not in second:
            differences.append({"path": path, "status": "only-in-first"})
        elif first[path] != second[path]:
            differences.append(
                {
                    "path": path,
                    "status": "different",
                    "first": first[path],
                    "second": second[path],
                }
            )
    return {
        "equal": not differences,
        "files": len(set(first) & set(second)),
        "differences": differences,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("first", type=Path)
    parser.add_argument("second", type=Path)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    report = compare(members(args.first), members(args.second))
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(f"equal: {report['equal']}")
        print(f"files: {report['files']}")
        for difference in report["differences"]:
            print(f"  {difference['status']}: {difference['path']}")
    raise SystemExit(0 if report["equal"] else 1)


if __name__ == "__main__":
    main()
