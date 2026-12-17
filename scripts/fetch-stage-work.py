#!/usr/bin/env python3
"""Restore the latest stage work artifact of the current workflow run.

Usage: fetch-stage-work.py STAGE SLOT

Bootstrap jobs upload ``<stage>-work-<run attempt>-<slot>`` when they end. A
job in slot SLOT of the current attempt resumes from the newest artifact that
precedes it, ordered by (attempt, slot): a continuation slot picks up the slot
before it, a rerun picks up the latest earlier attempt of the same run. Only
artifacts of the same run are eligible, because state.json carries no input
fingerprint and a commit cannot change inside a run.

The script writes ``resume=true|false`` to ``$GITHUB_OUTPUT`` and restores the
artifact into the checkout when one is found. It requires ``gh`` with
``GH_TOKEN`` and the ``actions: read`` permission.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHANNELS = {"dirty": "dirty", "result": "result", "selfhost": "result-rebuild"}


def output(name, value):
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
            stream.write(f"{name}={value}\n")


def latest(stage, attempt, slot):
    repository = os.environ["GITHUB_REPOSITORY"]
    run = os.environ["GITHUB_RUN_ID"]
    pattern = re.compile(rf"^{re.escape(stage)}-work-(\d+)-(\d+)$")
    candidates = []
    page = 1
    while True:
        listing = subprocess.run(
            [
                "gh",
                "api",
                f"repos/{repository}/actions/runs/{run}/artifacts"
                f"?per_page=100&page={page}",
            ],
            check=True,
            text=True,
            capture_output=True,
        )
        artifacts = json.loads(listing.stdout)["artifacts"]
        if not artifacts:
            break
        for artifact in artifacts:
            match = pattern.match(artifact["name"])
            if match and not artifact["expired"]:
                key = (int(match[1]), int(match[2]))
                if key < (attempt, slot):
                    candidates.append((key, artifact["name"]))
        page += 1
    return max(candidates)[1] if candidates else None


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in CHANNELS:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    stage, slot = sys.argv[1], int(sys.argv[2])
    attempt = int(os.environ["GITHUB_RUN_ATTEMPT"])
    name = latest(stage, attempt, slot)
    if name is None:
        print(f"No earlier {stage} work artifact in this run; starting fresh.")
        output("resume", "false")
        return
    print(f"Resuming from artifact {name}.")
    destination = ROOT / ".build-output/fetched-work"
    subprocess.run(
        [
            "gh",
            "run",
            "download",
            "--repo",
            os.environ["GITHUB_REPOSITORY"],
            os.environ["GITHUB_RUN_ID"],
            "--name",
            name,
            "--dir",
            str(destination),
        ],
        check=True,
    )
    (tarballs,) = destination.glob("*.tar.gz")
    subprocess.run(
        [
            sys.executable,
            str(ROOT / "scripts/stage-state.py"),
            "unpack",
            "--tarball",
            str(tarballs),
            "--state-dir",
            str(ROOT / ".build-output/stage-work" / CHANNELS[stage]),
            "--channel-dir",
            str(ROOT / "channels" / CHANNELS[stage]),
        ],
        check=True,
    )
    output("resume", "true")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
