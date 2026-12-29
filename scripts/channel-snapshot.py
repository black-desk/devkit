#!/usr/bin/env python3
"""Download a verified copy of the public Conda channel."""

import argparse
import hashlib
import json
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import quote

SUBDIRS = ("linux-64", "noarch")


def fetch(channel, path, *, output=None, fresh=False):
    url = f"{channel.rstrip('/')}/{quote(str(path))}"
    if fresh and url.startswith(("http://", "https://")):
        # Read past CDN caches when checking for a concurrent publication.
        url += f"?ts={time.time_ns()}"
    command = ["curl", "--fail", "--silent", "--show-error", "--location"]
    command += ["--connect-timeout", "15", "--max-time", "300", "--retry", "3"]
    if output is not None:
        command += ["--output", str(output)]
    return subprocess.run(command + [url], check=True, stdout=subprocess.PIPE).stdout


def read_metadata(channel):
    # The monolithic indexes make the snapshot independent of the shard CDN.
    paths = [Path("notices.json")]
    for subdir in SUBDIRS:
        paths.extend(
            Path(subdir) / filename
            for filename in ("repodata.json", "repodata.json.zst")
        )
    return {path: fetch(channel, path, fresh=True) for path in paths}


def download_archive(channel, directory, path, record):
    output = directory / path
    fetch(channel, path, output=output)
    with output.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    if digest != record["sha256"]:
        raise ValueError(f"SHA-256 mismatch for {path}")


def snapshot(channel, output):
    if output.exists():
        raise ValueError(f"output already exists: {output}")
    metadata = read_metadata(channel)
    indexes = {
        path: json.loads(data)
        for path, data in metadata.items()
        if path.name == "repodata.json"
    }
    archives = {}
    for subdir in SUBDIRS:
        index = indexes[Path(subdir) / "repodata.json"]
        compressed = subprocess.run(
            ["zstd", "-dc"],
            input=metadata[Path(subdir) / "repodata.json.zst"],
            stdout=subprocess.PIPE,
            check=True,
        ).stdout
        if json.loads(compressed) != index:
            raise ValueError(f"compressed and plain repodata disagree for {subdir}")
        for section in ("packages", "packages.conda"):
            for filename, record in index.get(section, {}).items():
                if Path(filename).name != filename or not filename.endswith(
                    (".conda", ".tar.bz2")
                ):
                    raise ValueError(
                        f"invalid package filename in {subdir}: {filename}"
                    )
                if not record.get("sha256"):
                    raise ValueError(f"no SHA-256 in repodata for {subdir}/{filename}")
                path = Path(subdir) / filename
                if path in archives:
                    raise ValueError(f"duplicate repodata entry for {path}")
                archives[path] = record
    if not archives:
        raise ValueError("the channel indexes list no packages")

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        directory = Path(temporary) / "channel"
        for path, data in metadata.items():
            destination = directory / path
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)

        with ThreadPoolExecutor(max_workers=8) as pool:
            downloads = [
                pool.submit(download_archive, channel, directory, path, record)
                for path, record in archives.items()
            ]
            for download in downloads:
                download.result()

        # A snapshot must describe one set of packages, even during cleanup.
        if read_metadata(channel) != metadata:
            raise ValueError(
                "channel metadata changed during download; retry the snapshot"
            )
        directory.rename(output)
    print(f"Verified {len(archives)} package archives in {output}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--channel", required=True)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    try:
        snapshot(args.channel, args.output)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Channel snapshot failed: {error}\n")


if __name__ == "__main__":
    main()
