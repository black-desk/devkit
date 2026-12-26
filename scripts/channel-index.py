#!/usr/bin/env python3
"""Upload only what the channel storage lacks, and wait for its index.

prefix.dev stores an upload at once but regenerates a channel's repodata
asynchronously; on 2026-12-26 that took 26 minutes. Until the index lists the
new builds, a solver still sees the superseded ones. A publish therefore
uploads only the archives the storage lacks, so a rerun uploads nothing, and
succeeds only when the index lists every archive of its manifest. A rerun of
a timed-out publish passes as soon as the index has caught up.
"""

import argparse
import json
import sys
import time
from concurrent.futures import ThreadPoolExecutor
import urllib.error
import urllib.request
from pathlib import Path

USER_AGENT = "devkit-channel-index"


def manifest_archives(path):
    """The (subdir, filename) pairs of a published manifest, sorted."""
    data = json.loads(Path(path).read_text())
    archives = [(item["subdir"], item["filename"]) for item in data["packages"]]
    return sorted(archives)


def http_status(url):
    """The status code of a HEAD request, or None when the request failed."""
    request = urllib.request.Request(
        url, method="HEAD", headers={"User-Agent": USER_AGENT}
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return response.status
    except urllib.error.HTTPError as error:
        return error.code
    except (urllib.error.URLError, OSError):
        return None


def storage_url(channel, subdir, filename):
    return f"{channel.rstrip('/')}/{subdir}/{filename}"


def in_storage(channel, archive):
    return http_status(storage_url(channel, *archive)) == 200


def fetch_index(channel, subdir):
    """The archive file names a subdirectory's repodata lists."""
    url = f"{channel.rstrip('/')}/{subdir}/repodata.json?ts={time.time_ns()}"
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = json.load(response)
    return set(data.get("packages", {})) | set(data.get("packages.conda", {}))


def indexed_archives(channel, subdirs, fetch=fetch_index):
    """The (subdir, filename) pairs listed in the channel index."""
    found = set()
    for subdir in sorted(subdirs):
        for filename in fetch(channel, subdir):
            found.add((subdir, filename))
    return found


def wait_for_index(
    archives,
    channel,
    timeout,
    interval,
    fetch=fetch_index,
    sleep=time.sleep,
    clock=time.monotonic,
):
    """Return once the index lists every archive, or the still missing ones.

    A failed fetch counts as "not listed yet"; the timeout bounds the wait.
    """
    deadline = clock() + timeout
    while True:
        try:
            listed = indexed_archives(
                channel, {subdir for subdir, _ in archives}, fetch
            )
        except (urllib.error.URLError, OSError, ValueError):
            listed = set()
        missing = [archive for archive in archives if archive not in listed]
        if not missing:
            return []
        if clock() >= deadline:
            return missing
        print(
            f"waiting for the channel index: {len(missing)} of "
            f"{len(archives)} archives not listed yet",
            flush=True,
        )
        sleep(min(interval, max(0.0, deadline - clock())))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("missing", "wait"))
    parser.add_argument("--channel", required=True, help="channel base URL")
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--timeout", type=float, default=3600, help="seconds to wait")
    parser.add_argument(
        "--interval", type=float, default=60, help="seconds between polls"
    )
    args = parser.parse_args()
    archives = manifest_archives(args.manifest)
    if args.action == "missing":
        # One HEAD request per archive; in parallel, the probe of a hundred
        # archives takes seconds instead of minutes.
        with ThreadPoolExecutor(max_workers=8) as pool:
            present = list(
                pool.map(lambda archive: in_storage(args.channel, archive), archives)
            )
        for (subdir, filename), there in zip(archives, present):
            if not there:
                print(filename)
        return 0
    missing = wait_for_index(archives, args.channel, args.timeout, args.interval)
    if missing:
        print(
            "the channel index does not list these archives yet: "
            + ", ".join(filename for _, filename in missing),
            file=sys.stderr,
        )
        print(
            "Nothing is published consistently until the index catches up; "
            "rerun this job later. It uploads nothing the storage already holds.",
            file=sys.stderr,
        )
        return 1
    print(f"the channel index lists all {len(archives)} archives")
    return 0


if __name__ == "__main__":
    sys.exit(main())
