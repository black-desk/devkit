#!/usr/bin/env python3
"""Fetch the newest published archive for a rebuilt package.

The reproducibility audit rebuilds a recipe against the published channel and
compares the result with the archive the channel serves. Repodata entries are
keyed by filename and carry a build number; the newest build of the same name
and version is the comparison target. Build numbers may differ from the rebuilt
archive, which is why the comparison ignores info/.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import tarfile
import time
import urllib.request
import zipfile
from pathlib import Path

import compression.zstd

SUBDIRS = ("linux-64", "noarch")
USER_AGENT = "devkit-reproducibility-audit"
CHUNK = 1024 * 1024


def read_index(archive: Path) -> dict:
    """Return info/index.json of a .conda archive."""
    with zipfile.ZipFile(archive) as package:
        name = next(n for n in package.namelist() if n.startswith("info-"))
        raw = compression.zstd.decompress(package.read(name))
    with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
        stream = tar.extractfile("info/index.json")
        if stream is None:
            raise ValueError(f"missing info/index.json in {archive}")
        return json.load(stream)


def fetch_json(url: str) -> dict:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request) as response:
        return json.load(response)


def download(url: str, target: Path, sha256: str | None = None) -> None:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    target.parent.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    with urllib.request.urlopen(request) as response, target.open("wb") as stream:
        while chunk := response.read(CHUNK):
            stream.write(chunk)
            digest.update(chunk)
    if sha256 and digest.hexdigest() != sha256:
        raise ValueError(f"checksum mismatch for {target}")


def build_number(entry: dict) -> int:
    value = entry.get("build_number")
    if isinstance(value, int):
        return value
    try:
        return int(entry.get("build", "").rsplit("_", 1)[-1])
    except ValueError:
        return -1


def newest(repodata: dict, name: str, version: str) -> tuple[str, dict] | None:
    """Return the filename and entry of the newest build of name/version."""
    best: tuple[str, dict] | None = None
    for key in ("packages.conda", "packages"):
        for filename, entry in repodata.get(key, {}).items():
            if entry.get("name") != name or entry.get("version") != version:
                continue
            if best is None or build_number(entry) > build_number(best[1]):
                best = (entry.get("fn") or filename, entry)
    return best


def repodata_url(base: str, subdir: str) -> str:
    """Return a repodata URL that bypasses the CDN cache.

    Prefix.dev can serve a stale repodata for a while after a publish. A unique
    query parameter makes the request a distinct cache key.
    """
    return f"{base}/{subdir}/repodata.json?audit={time.time_ns()}"


def fetch(channel: str, archive: Path, output_dir: Path) -> Path:
    """Download the newest published archive for the rebuilt archive."""
    index = read_index(archive)
    name, version = index["name"], index["version"]
    base = channel.rstrip("/")
    for subdir in SUBDIRS:
        repodata = fetch_json(repodata_url(base, subdir))
        found = newest(repodata, name, version)
        if found is None:
            continue
        filename, entry = found
        filename = filename.rsplit("/", 1)[-1]
        target = output_dir / subdir / filename
        download(f"{base}/{subdir}/{filename}", target, entry.get("sha256"))
        return target
    raise LookupError(f"no published {name} {version} in {channel}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--channel", required=True)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()
    try:
        path = fetch(args.channel, args.archive, args.output_dir)
    except (OSError, ValueError, LookupError, KeyError) as error:
        raise SystemExit(f"error: {error}")
    print(path)


if __name__ == "__main__":
    main()
