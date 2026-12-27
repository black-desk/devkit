#!/usr/bin/env python3
"""Keep the round and per-recipe state of the closure iteration.

The closure is one strongly connected component, so a change to one member can
change the payloads of the others through build edges. The driver iterates the
closure in ``bootstrap-order.json`` for three rounds and requires round three
to reproduce round two. This file records the current round, the signatures
of the previous round and the per-recipe progress of the current round.

The state is packed with the channel by ``stage-state.py pack`` and restored by
``fetch-stage-work.py``; both only require the ``schema`` and ``channel``
fields, which this state provides.
"""

import argparse
import hashlib
import json
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts/dependency-graph"))

from dependency_graph import fingerprints as FP  # noqa: E402

SCHEMA = 1
MAX_ROUNDS = 3
STATUSES = ("pending", "done", "failed")


class StateError(Exception):
    pass


def digest(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def optional_digest(path):
    if not path or not Path(path).is_file():
        return None
    return digest(path)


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
        raise StateError(f"no closure state in {path}; start without --resume")
    try:
        state = json.loads(path.read_text())
    except ValueError as error:
        raise StateError(f"corrupt closure state {path}: {error}") from error
    if state.get("schema") != SCHEMA:
        raise StateError(f"unsupported closure state schema in {path}")
    return state


def save(work, state):
    state["updated_at"] = time.time()
    path = state_path(work)
    path.parent.mkdir(parents=True, exist_ok=True)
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


def signature(archive):
    return {
        "payload_hash": FP.payload_hash(archive),
        "depends": FP.depends(archive),
    }


def signatures(channel_dir):
    """The signatures of every package archive in a closure channel."""
    result = {}
    for subdir in ("linux-64", "noarch"):
        for archive in sorted((Path(channel_dir) / subdir).glob("*.conda")):
            result[f"{subdir}/{archive.name}"] = signature(archive)
    return result


def init(args):
    recipes = args.recipes
    if not recipes or len(recipes) != len(set(recipes)):
        raise StateError("closure state needs a non-empty list of unique recipes")
    plan_sha256 = optional_digest(os.environ.get("PLAN_FILE"))
    if args.resume:
        state = load(args.work)
        for field, current in (
            ("stage", "closure"),
            ("channel", "closure"),
            ("head_sha", head()),
            ("plan_sha256", plan_sha256),
        ):
            if state.get(field) != current:
                raise StateError(
                    f"closure state {field} is {state.get(field)!r}, not {current!r}; "
                    "it comes from another commit or plan"
                )
        if list(state["recipes"]) != recipes:
            raise StateError("closure state does not match the bootstrap order")
        for name, entry in state["recipes"].items():
            if entry["status"] == "failed":
                entry["status"] = "pending"
                entry["started_at"] = None
            elif entry["status"] == "done":
                for archive in entry["archives"]:
                    path = Path(args.channel_dir) / archive["path"]
                    if not path.is_file() or digest(path) != archive["sha256"]:
                        raise StateError(
                            f"done recipe {name} recorded an archive that is "
                            f"missing or changed: {archive['path']}"
                        )
    else:
        state = {
            "schema": SCHEMA,
            "stage": "closure",
            "channel": "closure",
            "head_sha": head(),
            "plan_sha256": plan_sha256,
            "created_at": time.time(),
            "round": 1,
            "previous": None,
            "recipes": {name: new_entry() for name in recipes},
        }
    save(args.work, state)


def recipe(state, args):
    try:
        return state["recipes"][args.recipe]
    except KeyError:
        raise StateError(f"recipe is not part of this closure: {args.recipe}") from None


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
    # A taken recipe is marked done without a start; only a build has a
    # duration.
    if entry.get("started_at") is not None:
        entry["seconds"] = time.time() - entry["started_at"]
    entry["started_at"] = None
    entry["status"] = status
    if status == "done":
        if not args.archive:
            raise StateError(f"done recipe {args.recipe} recorded no archive")
        entry["archives"] = [
            {"path": path, "sha256": digest(Path(args.channel_dir) / path)}
            for path in args.archive
        ]
    save(args.work, state)


def show(args):
    print(recipe(load(args.work), args)["status"])


def manifest(args):
    state = load(args.work)
    for name, entry in state["recipes"].items():
        if entry["status"] != "done":
            continue
        for archive in entry["archives"]:
            print(archive["path"])


def round_number(args):
    state = load(args.work)
    print(state["round"])


def print_signatures(args):
    print(json.dumps(signatures(args.channel_dir), indent=2, sort_keys=True))


def round_finish(args):
    state = load(args.work)
    current = json.loads(args.signatures.read_text())
    previous = state.get("previous")
    if state["round"] == MAX_ROUNDS:
        # Keep the second round and the completed recipe records on a rerun.
        # Rechecking the same checkpoint must give the same verdict.
        added = sorted(current.keys() - previous.keys())
        removed = sorted(previous.keys() - current.keys())
        changed = sorted(
            key
            for key in current.keys() & previous.keys()
            if current[key] != previous[key]
        )
        converged = not (added or removed or changed)
        state["converged"] = converged
        save(args.work, state)
        print(
            json.dumps(
                {
                    "converged": converged,
                    "round": MAX_ROUNDS,
                    "added": added,
                    "removed": removed,
                    "changed": changed,
                }
            )
        )
        return 0 if converged else 1
    state["previous"] = current
    state["round"] += 1
    state["converged"] = False
    for entry in state["recipes"].values():
        entry["status"] = "pending"
        entry["started_at"] = None
    save(args.work, state)
    print(json.dumps({"converged": False, "next_round": state["round"]}))
    return 75


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)

    def work(sub):
        sub.add_argument("--work", type=Path, required=True)

    init_parser = commands.add_parser("init", help="create or reuse a state")
    work(init_parser)
    init_parser.add_argument("--channel-dir", type=Path, required=True)
    init_parser.add_argument("--resume", action="store_true")
    init_parser.add_argument("recipes", nargs="+")

    start_parser = commands.add_parser("start", help="record an attempt")
    work(start_parser)
    start_parser.add_argument("recipe")

    for name in ("done", "fail"):
        sub = commands.add_parser(name, help=f"mark a recipe {name}")
        work(sub)
        sub.add_argument("--channel-dir", type=Path)
        sub.add_argument("--archive", action="append", default=[])
        sub.add_argument("recipe")

    show_parser = commands.add_parser("show", help="print the status")
    work(show_parser)
    show_parser.add_argument("recipe")

    manifest_parser = commands.add_parser("manifest", help="archives of done recipes")
    work(manifest_parser)

    round_parser = commands.add_parser("round", help="print the current round")
    work(round_parser)

    signatures_parser = commands.add_parser(
        "signatures", help="payload and depends of every archive in a channel"
    )
    signatures_parser.add_argument("--channel-dir", type=Path, required=True)

    finish_parser = commands.add_parser(
        "round-finish", help="compare with the previous round"
    )
    work(finish_parser)
    finish_parser.add_argument("--signatures", type=Path, required=True)

    args = parser.parse_args()
    try:
        if args.command == "init":
            init(args)
        elif args.command == "start":
            start(args)
        elif args.command in ("done", "fail"):
            finish(args, "done" if args.command == "done" else "failed")
        elif args.command == "show":
            show(args)
        elif args.command == "manifest":
            manifest(args)
        elif args.command == "round":
            round_number(args)
        elif args.command == "signatures":
            print_signatures(args)
        elif args.command == "round-finish":
            return round_finish(args)
    except StateError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
