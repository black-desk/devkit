#!/usr/bin/env python3
"""Keep the resumable per-recipe state of one bootstrap stage.

The driver writes ``state.json`` into the stage's work directory.  It records
``pending``, ``done`` or ``failed`` for every bootstrap recipe, the archives a
done recipe published with their checksums, and the wall-clock duration of
every attempt.  Durations belong to the stage, not the recipe: the same
recipe runs different workloads (upstream tests) in different stages.

The state does not fingerprint recipe inputs.  It stores the commit and plan
only to reject a state that comes from another checkout; a resume assumes the
same commit of the same run.  Before a ``done`` entry is trusted on resume,
the recorded archives are checked against the channel, so an empty or tampered
channel never turns into a silent skip.

Job handoff in CI uses the same work directory: ``pack`` stores the state
together with the published channel in one artifact, ``unpack`` restores it on
the next runner, and ``fetch`` (see fetch-stage-work.py) chooses the artifact.
"""

import argparse
import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
import tarfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCHEMA = 1
STATUSES = ("pending", "done", "failed")
SUBDIRS = ("linux-64", "noarch")


class StateError(Exception):
    pass


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def optional_digest(path):
    if not path or not Path(path).is_file():
        return None
    return digest(Path(path))


def head():
    try:
        return subprocess.check_output(
            ["git", "-C", str(ROOT), "rev-parse", "HEAD"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except (OSError, subprocess.CalledProcessError):
        return None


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


def save(work, state):
    state["updated_at"] = time.time()
    path = state_path(work)
    path.parent.mkdir(parents=True, exist_ok=True)
    # Replace atomically: a job killed during a write leaves the previous state.
    temporary = path.with_suffix(".json.tmp")
    temporary.write_text(json.dumps(state, indent=2) + "\n")
    os.replace(temporary, path)


def new_entry():
    return {
        "status": "pending",
        "attempts": 0,
        "seconds": None,
        "started_at": None,
        "archives": [],
    }


def init(args):
    recipes = args.recipes
    if not recipes or len(recipes) != len(set(recipes)):
        raise StateError("stage state needs a non-empty list of unique recipes")
    plan_sha256 = optional_digest(os.environ.get("PLAN_FILE"))
    if args.resume:
        state = load(args.work)
        for field, current in (
            ("stage", args.stage),
            ("channel", args.channel),
            ("head_sha", head()),
            ("plan_sha256", plan_sha256),
        ):
            if state.get(field) != current:
                raise StateError(
                    f"stage state {field} is {state.get(field)!r}, not {current!r}; "
                    "it comes from another stage, commit or plan"
                )
        if list(state["recipes"]) != recipes:
            raise StateError("stage state does not match the bootstrap order")
        for name, entry in state["recipes"].items():
            if entry["status"] == "failed":
                # A failed recipe is rebuilt; its duration stays recorded.
                entry["status"] = "pending"
                entry["started_at"] = None
            elif entry["status"] == "done":
                verify_archives(args.channel_dir, name, entry)
    else:
        state = {
            "schema": SCHEMA,
            "stage": args.stage,
            "channel": args.channel,
            "head_sha": head(),
            "plan_sha256": plan_sha256,
            "created_at": time.time(),
            "recipes": {name: new_entry() for name in recipes},
        }
    save(args.work, state)


def verify_archives(channel_dir, name, entry):
    if not entry["archives"]:
        raise StateError(f"done recipe {name} recorded no archives")
    for archive in entry["archives"]:
        path = Path(channel_dir) / archive["path"]
        if not path.is_file() or digest(path) != archive["sha256"]:
            raise StateError(
                f"archive of done recipe {name} is missing or changed in the "
                f"channel: {path}"
            )


def recipe(state, args):
    try:
        return state["recipes"][args.recipe]
    except KeyError:
        raise StateError(f"recipe is not part of this stage: {args.recipe}") from None


def start(args):
    state = load(args.work)
    entry = recipe(state, args)
    entry["status"] = "pending"
    entry["attempts"] += 1
    entry["started_at"] = time.time()
    save(args.work, state)


def finish(args, status):
    state = load(args.work)
    entry = recipe(state, args)
    if entry["started_at"] is None:
        raise StateError(f"recipe was not started in this stage: {args.recipe}")
    entry["seconds"] = round(time.time() - entry["started_at"], 1)
    entry["started_at"] = None
    entry["status"] = status
    if status == "done":
        archives = []
        for subdir in SUBDIRS:
            for path in sorted((Path(args.output_dir) / subdir).glob("*.conda")):
                archives.append(
                    {
                        "path": f"{subdir}/{path.name}",
                        "size": path.stat().st_size,
                        "sha256": digest(path),
                    }
                )
        if not archives:
            raise StateError(f"recipe produced no archive: {args.output_dir}")
        entry["archives"] = archives
    save(args.work, state)


def show(args):
    print(recipe(load(args.work), args)["status"])


def manifest(args):
    state = load(args.work)
    for entry in state["recipes"].values():
        if entry["status"] == "done":
            for archive in entry["archives"]:
                print(archive["path"])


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


def estimates(args):
    """Print the stage's entry with the durations recorded in the state."""
    state = load(args.work)
    measured = {
        name: (None if entry["seconds"] is None else round(entry["seconds"] / 60, 1))
        for name, entry in state["recipes"].items()
    }
    known = [minutes for minutes in measured.values() if minutes is not None]
    print(
        json.dumps(
            {
                "default_minutes": max(known) if known else None,
                "recipes": measured,
            },
            indent=2,
        )
    )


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


def summary(args):
    state = load(args.work)
    print("| Recipe | Status | Minutes |")
    print("| --- | --- | --- |")
    total = 0.0
    for name, entry in state["recipes"].items():
        minutes = "-" if entry["seconds"] is None else f"{entry['seconds'] / 60:.1f}"
        print(f"| {name} | {entry['status']} | {minutes} |")
        if entry["status"] == "done" and entry["seconds"] is not None:
            total += entry["seconds"]
    done = sum(1 for entry in state["recipes"].values() if entry["status"] == "done")
    print(
        f"\nStage {state['stage']}: {done}/{len(state['recipes'])} done, "
        f"{total / 60:.1f} minutes in completed recipes."
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)

    def work(sub):
        sub.add_argument("--work", type=Path, required=True)

    init_parser = commands.add_parser("init", help="create or reuse a stage state")
    work(init_parser)
    init_parser.add_argument("--stage", required=True)
    init_parser.add_argument("--channel", required=True)
    init_parser.add_argument(
        "--channel-dir",
        type=Path,
        help="published channel, checked before a done entry is reused",
    )
    init_parser.add_argument("--resume", action="store_true")
    init_parser.add_argument("recipes", nargs="+")

    start_parser = commands.add_parser("start", help="record an attempt")
    work(start_parser)
    start_parser.add_argument("recipe")

    for name, status in (("done", "done"), ("fail", "failed")):
        sub = commands.add_parser(
            name, help=f"record the end of an attempt as {status}"
        )
        work(sub)
        sub.add_argument("recipe")
        if status == "done":
            sub.add_argument("--output-dir", type=Path, required=True)

    for name in ("show",):
        sub = commands.add_parser(name, help="print the status of a recipe")
        work(sub)
        sub.add_argument("recipe")

    for name, text in (
        ("manifest", "print the archives of done recipes"),
        ("summary", "print a Markdown duration table"),
        ("estimates", "print this stage's entry for bootstrap-estimates.json"),
    ):
        sub = commands.add_parser(name, help=text)
        work(sub)

    estimate_parser = commands.add_parser(
        "estimate", help="print the seconds reserved for a recipe"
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
        if args.command == "init":
            if args.resume and args.channel_dir is None:
                raise StateError("--resume requires --channel-dir")
            init(args)
        elif args.command == "start":
            start(args)
        elif args.command in ("done", "fail"):
            finish(args, "done" if args.command == "done" else "failed")
        elif args.command == "show":
            show(args)
        elif args.command == "manifest":
            manifest(args)
        elif args.command == "estimate":
            estimate(args)
        elif args.command == "estimates":
            estimates(args)
        elif args.command == "pack":
            pack(args)
        elif args.command == "unpack":
            unpack(args)
        else:
            summary(args)
    except (StateError, OSError, ValueError, subprocess.CalledProcessError) as error:
        if isinstance(error, subprocess.CalledProcessError):
            error = f"command failed with status {error.returncode}"

        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
