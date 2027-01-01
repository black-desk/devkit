#!/usr/bin/env python3
"""Schedule ordinary builds, save archives and verify independent rebuilds."""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from collections import deque
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from graphlib import TopologicalSorter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "dependency-graph"))
from dependency_graph import fingerprints as FP  # noqa: E402


def store(source, destinations):
    for archive in sorted(source.glob("*/*.conda")):
        sidecar = FP.sidecar_path(archive)
        if not sidecar.is_file():
            raise ValueError(f"missing fingerprint for {archive}")
        value = FP.load_json(sidecar)["fingerprint"]
        if not re.fullmatch("[0-9a-f]{64}", value):
            raise ValueError(f"invalid fingerprint for {archive}")
        for destination in destinations:
            target = destination / value / archive.parent.name / archive.name
            if target.is_file() and FP.sidecar_path(target).is_file():
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(archive, target)
            shutil.copy2(sidecar, FP.sidecar_path(target))


def recipe_archives(channel):
    recipes = {}
    mapping = channel / "recipe-packages.txt"
    if mapping.is_file():
        for line in mapping.read_text().splitlines():
            recipe, path = line.split("\t")
            recipes.setdefault(recipe, []).append(path)
    return recipes


def ordinary_recipes(plan):
    if "ordinary_dependencies" in plan:
        return plan["ordinary_recipes"]
    return [recipe for level in plan["ordinary_levels"] for recipe in level]


def ordinary_providers(plan, recipe):
    if "ordinary_dependencies" not in plan:
        # Reconstruct the channel used by older, serial build plans.
        ordered = ordinary_recipes(plan)
        return ordered[: ordered.index(recipe)]
    graph = plan["ordinary_dependencies"]
    providers = set()
    pending = list(graph[recipe])
    while pending:
        provider = pending.pop()
        if provider not in providers:
            providers.add(provider)
            pending.extend(graph[provider])
    return sorted(providers)


def reproduction_matrix(args):
    plan = FP.load_json(args.plan)
    archives = recipe_archives(args.channel)
    recipes = archives if args.stage == "closure" else ordinary_recipes(plan)
    published = {
        f"{entry['subdir']}/{entry['filename']}": entry["fingerprint"]
        for entry in FP.load_json(args.published)["packages"]
    }
    changed = []
    for recipe in recipes:
        # Retest-only recipes do not occur in the ordinary build levels. A
        # built output without a published fingerprint still needs verification.
        paths = archives[recipe]
        for path in paths:
            entry = FP.load_json(FP.sidecar_path(args.channel / path))
            if not entry["fingerprint"] or entry["fingerprint"] != published.get(path):
                changed.append(recipe)
                break
    print(json.dumps(sorted(changed), separators=(",", ":")))


def build_output_signatures(archives):
    signatures = {}
    for path, archive in archives.items():
        entry = FP.load_json(FP.sidecar_path(archive))
        if not entry["fingerprint"] or FP.sha256_file(archive) != entry["sha256"]:
            raise ValueError(f"missing or invalid build fingerprint for {archive}")
        signatures[path] = {
            key: entry[key] for key in ("fingerprint", "payload_hash", "depends")
        }
    return signatures


def ordinary_overlay(channel, overlay, providers, archives):
    # Use the same provider set for the first build and independent rebuild.
    # The archives stay on the same disk. Each build indexes its own view.
    shutil.rmtree(overlay, ignore_errors=True)
    for subdir in ("linux-64", "noarch"):
        (overlay / subdir).mkdir(parents=True)
    for recipe in providers:
        for path in archives[recipe]:
            source = channel / path
            os.link(source, overlay / path)
            sidecar = FP.sidecar_path(source)
            if sidecar.is_file():
                os.link(sidecar, FP.sidecar_path(overlay / path))
    for subdir in ("linux-64", "noarch"):
        subprocess.run(
            ["rattler-index", "fs", str(overlay), "--target-platform", subdir],
            check=True,
            stdout=subprocess.DEVNULL,
        )


def schedule(args):
    plan = FP.load_json(args.plan)
    graph = TopologicalSorter(plan["ordinary_dependencies"])
    graph.prepare()
    available_cpus = len(os.sched_getaffinity(0))
    requested = int(os.environ.get("DEVKIT_ORDINARY_WORKERS", "2"))
    if requested < 1:
        raise ValueError("DEVKIT_ORDINARY_WORKERS must be positive")
    workers = min(requested, available_cpus)
    print(
        f"Ordinary build: up to {workers} workers on {available_cpus} CPUs",
        flush=True,
    )
    command = ["bash", str(FP.ROOT / "scripts/ordinary.sh")]
    ready = deque(sorted(graph.get_ready()))
    running = {}
    with ThreadPoolExecutor(max_workers=workers) as pool:
        while ready or running:
            while ready and len(running) < workers:
                # A lone ready recipe can use the whole runner. No other
                # recipe becomes ready until an active build completes.
                cpus = available_cpus // workers
                if not running and len(ready) == 1:
                    cpus = available_cpus
                worker_env = os.environ.copy()
                worker_env.setdefault("CPU_COUNT", str(cpus))
                recipe = ready.popleft()
                overlay = args.work / recipe / "ordinary"
                ordinary_overlay(
                    args.channel,
                    overlay,
                    ordinary_providers(plan, recipe),
                    recipe_archives(args.channel),
                )
                future = pool.submit(
                    subprocess.run,
                    [*command, "worker", recipe, str(overlay)],
                    env=worker_env,
                    check=True,
                )
                running[future] = recipe
            finished, _ = wait(running, return_when=FIRST_COMPLETED)
            # Surface failed workers before making any new tasks eligible.
            for future in finished:
                future.result()
            for future in sorted(finished, key=running.__getitem__):
                recipe = running.pop(future)
                subprocess.run([*command, "collect", recipe], check=True)
                graph.done(recipe)
            ready.extend(sorted(graph.get_ready()))


def reproduce(args):
    plan = FP.load_json(args.plan)
    archives = recipe_archives(args.channel)
    if not args.closure and args.recipe not in ordinary_recipes(plan):
        raise ValueError(f"{args.recipe} has no ordinary build in the plan")
    paths = archives.get(args.recipe)
    if not paths:
        raise ValueError(f"no first build of {args.recipe}")
    first = {path: args.channel / path for path in paths}
    signatures = build_output_signatures(first)
    key = hashlib.sha256(FP.canonical(signatures)).hexdigest()
    record = Path("reproducible-v1") / f"{key}.json"
    if args.cache and (args.cache / record).is_file():
        if FP.load_json(args.cache / record) == signatures:
            print(f"Reusing reproducibility verification for recipes/{args.recipe}")
            return

    # Equal closure rounds can have been built with different inputs or taken
    # from cache. Rebuild against the sealed channel to check the final input
    # fingerprint and outputs together.
    overlay = args.channel
    if not args.closure:
        overlay = args.work / "ordinary"
        ordinary_overlay(
            args.channel, overlay, ordinary_providers(plan, args.recipe), archives
        )
    output = args.work / "rebuild"
    channels = [str(overlay), *args.channel_input]
    tables = [*args.table, str(overlay), *args.local_table]
    command = [
        "bash",
        str(FP.ROOT / "scripts/build-package.sh"),
        "--recipe",
        args.recipe,
        "--output-dir",
        str(output),
    ]
    if args.variant_config:
        command += ["--variant-config", args.variant_config]
    for table in tables:
        command += ["--fingerprint-table", table]
    command.append("--")
    for channel in channels:
        command += ["--channel", channel]
    subprocess.run(command, check=True)
    second = {str(path.relative_to(output)): path for path in output.glob("*/*.conda")}
    other = build_output_signatures(second)
    if signatures != other:
        for path in sorted(signatures.keys() | other.keys()):
            previous, rebuilt = signatures.get(path), other.get(path)
            if previous == rebuilt:
                continue
            if previous is None or rebuilt is None:
                print(f"{path}: missing from one build", file=sys.stderr)
            elif previous["fingerprint"] != rebuilt["fingerprint"]:
                print(f"{path}: build input fingerprint differs", file=sys.stderr)
            else:
                report = FP.compare(first[path], second[path])
                print(f"{path}: {json.dumps(report)}", file=sys.stderr)
        raise ValueError(f"independent builds differ for {args.recipe}")
    if args.save:
        target = args.save / record
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps(signatures, sort_keys=True) + "\n")
    print(f"Verified reproducible outputs for recipes/{args.recipe}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    pack = sub.add_parser("store")
    pack.add_argument("source", type=Path)
    pack.add_argument("destinations", type=Path, nargs="+")
    matrix = sub.add_parser("matrix")
    matrix.add_argument("--stage", choices=("ordinary", "closure"), required=True)
    matrix.add_argument("--plan", type=Path, required=True)
    matrix.add_argument("--channel", type=Path, required=True)
    matrix.add_argument("--published", type=Path, required=True)
    build = sub.add_parser("schedule")
    build.add_argument("--plan", type=Path, required=True)
    build.add_argument("--channel", type=Path, required=True)
    build.add_argument("--work", type=Path, required=True)
    check = sub.add_parser("reproduce")
    check.add_argument("recipe")
    check.add_argument("--plan", type=Path, required=True)
    check.add_argument("--channel", type=Path, required=True)
    check.add_argument("--closure", action="store_true")
    check.add_argument("--work", type=Path, required=True)
    check.add_argument("--cache", type=Path)
    check.add_argument("--save", type=Path)
    check.add_argument("--variant-config")
    check.add_argument("--channel-input", action="append", default=[])
    check.add_argument("--table", action="append", default=[])
    check.add_argument("--local-table", action="append", default=[])
    args = parser.parse_args()
    try:
        if args.command == "store":
            store(args.source, args.destinations)
        elif args.command == "matrix":
            reproduction_matrix(args)
        elif args.command == "schedule":
            schedule(args)
        else:
            reproduce(args)
    except (KeyError, OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"package build cache: {error}")


if __name__ == "__main__":
    main()
