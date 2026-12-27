#!/usr/bin/env python3
"""Estimate, pack and unpack the work artifact of a resumable job.

The closure iteration runs one round per slot. ``pack`` stores the state
together with the published channel in one artifact, ``unpack`` restores it on
the next runner, and ``fetch`` (see fetch-stage-work.py) chooses the artifact.
``estimate`` reads the per-recipe minutes and the safety margin from
``scripts/bootstrap-estimates.json`` for the deadline check.
"""

import argparse
import hashlib
import json
import math
import shutil
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCHEMA = 1


class StateError(Exception):
    pass


def digest(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def state_path(work):
    return Path(work) / "state.json"


def load(work):
    path = state_path(work)
    if not path.is_file():
        raise StateError(f"no stage state in {path}; start the stage without --resume")
    try:
        state = json.loads(path.read_text())
    except ValueError as error:
        raise StateError(f"corrupt stage state {path}: {error}") from error
    if state.get("schema") != SCHEMA:
        raise StateError(f"unsupported stage state schema in {path}")
    return state


def load_estimates(path):
    estimates = json.loads(Path(path).read_text())
    if estimates.get("schema") != SCHEMA or "default_minutes" not in estimates:
        raise StateError(f"unsupported or incomplete estimates file: {path}")
    return estimates


def estimate(args):
    """Print the seconds reserved for a recipe: estimate times the margin."""
    estimates = load_estimates(args.estimates)
    default = estimates["default_minutes"].get(args.stage)
    minutes = estimates.get("recipes", {}).get(args.stage, {}).get(args.recipe)
    if minutes is None:
        if default is None:
            raise StateError(f"no estimate for stage {args.stage} in {args.estimates}")
        minutes = default
    print(math.ceil(minutes * estimates.get("margin", 1.0) * 60))


def pack(args):
    state = load(args.work)
    if not args.channel_dir.is_dir():
        raise StateError(f"stage channel is missing: {args.channel_dir}")
    if state["channel"] != args.channel_dir.name:
        raise StateError(
            f"state belongs to channel {state['channel']}, not {args.channel_dir.name}"
        )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    # One artifact carries state.json next to the published channel. Build
    # trees under output/ are deliberately left out.
    files = [state_path(args.work)] + sorted(
        path for path in args.channel_dir.rglob("*") if path.is_file()
    )
    with tarfile.open(args.output, "w:gz") as archive:
        for path in files:
            name = (
                "state.json"
                if path.name == "state.json" and path.parent == args.work
                else f"channel/{path.relative_to(args.channel_dir)}"
            )
            archive.add(path, arcname=name, recursive=False)


def unpack(args):
    state_file = state_path(args.state_dir)
    # The repository tracks a .gitkeep in every channel directory. It is not
    # stage work, so it must not make a fresh checkout look populated.
    populated = args.channel_dir.is_dir() and any(
        path.name != ".gitkeep" for path in args.channel_dir.iterdir()
    )
    if state_file.exists() or populated:
        raise StateError("stage work is unpacked into an empty location only")
    args.state_dir.mkdir(parents=True, exist_ok=True)
    args.channel_dir.mkdir(parents=True, exist_ok=True)
    with tarfile.open(args.tarball) as archive:
        for member in archive.getmembers():
            if member.name == "state.json":
                continue
            parts = Path(member.name).parts
            if (
                len(parts) < 2
                or parts[0] != "channel"
                or not member.isfile()
                or ".." in parts
            ):
                raise StateError(f"unexpected member in stage work: {member.name}")
            target = args.channel_dir.joinpath(*parts[1:])
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(member) as source, target.open("wb") as sink:
                shutil.copyfileobj(source, sink)
        state = archive.extractfile("state.json")
        if state is None:
            raise StateError(f"stage work without state.json: {args.tarball}")
        with state as source, state_file.open("wb") as sink:
            shutil.copyfileobj(source, sink)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)

    estimate_parser = commands.add_parser(
        "estimate", help="seconds reserved for a recipe"
    )
    estimate_parser.add_argument("--estimates", type=Path, required=True)
    estimate_parser.add_argument("--stage", required=True)
    estimate_parser.add_argument("recipe")

    pack_parser = commands.add_parser("pack", help="pack state and channel")
    pack_parser.add_argument("--work", type=Path, required=True)
    pack_parser.add_argument("--channel-dir", type=Path, required=True)
    pack_parser.add_argument("--output", type=Path, required=True)

    unpack_parser = commands.add_parser("unpack", help="restore a packed artifact")
    unpack_parser.add_argument("--tarball", type=Path, required=True)
    unpack_parser.add_argument("--state-dir", type=Path, required=True)
    unpack_parser.add_argument("--channel-dir", type=Path, required=True)

    args = parser.parse_args()
    try:
        if args.command == "estimate":
            estimate(args)
        elif args.command == "pack":
            pack(args)
        elif args.command == "unpack":
            unpack(args)
    except StateError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
