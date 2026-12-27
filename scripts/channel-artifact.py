#!/usr/bin/env python3
"""Validate plans and seal portable channel artifacts between CI stages."""

import argparse
import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STAGES = ("closure", "ordinary")
# The channel directory that each published artifact carries.
ARTIFACT_DIR = {"closure": "closure", "ordinary": "ordinary"}


# The driver files whose content reaches a package; the closure input binds to
# them beside the fingerprint table and the closure recipes.
DRIVER = (
    "scripts/build-package.sh",
    "scripts/build-in-namespace.sh",
    "scripts/normalize-timestamps.py",
)


def closure_digest():
    """The inputs of the closure iteration: the published channel's fingerprint
    table, the closure recipes, the variant and the build driver."""
    table = os.environ.get("DEVKIT_FINGERPRINTS")
    if not table or not Path(table).is_file():
        raise ValueError("no fingerprint table for the closure input")
    hasher = hashlib.sha256()
    hasher.update(b"devkit-closure-v1\0")
    for name in ("bootstrap-order.json", "variants", *DRIVER):
        path = ROOT / name
        if path.is_dir():
            for file in sorted(path.rglob("*")):
                if file.is_file():
                    hasher.update(str(file.relative_to(ROOT)).encode())
                    hasher.update(digest(file).encode())
        else:
            hasher.update(name.encode())
            hasher.update(digest(path).encode())
    order = json.loads((ROOT / "bootstrap-order.json").read_text())
    for recipe in order:
        for file in sorted((ROOT / "recipes" / recipe).rglob("*")):
            if file.is_file() and not file.name.endswith("README.md"):
                hasher.update(str(file.relative_to(ROOT)).encode())
                hasher.update(digest(file).encode())
    hasher.update(digest(Path(table)).encode())
    return hasher.hexdigest()


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def head():
    return subprocess.check_output(
        ["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True
    ).strip()


def validate_plan(path):
    plan = json.loads(path.read_text())
    if plan.get("head_sha") != head() or plan.get("valid") is not True:
        raise ValueError("plan belongs to another commit or has invalid revisions")
    selected = plan["selected"]
    if any(item.get("error") is not None for item in selected):
        raise ValueError("plan contains invalid package revisions")
    bootstrap = any(item["bootstrap"] for item in selected)
    ordinary_recipes = [
        item["recipe"].removeprefix("recipes/")
        for item in selected
        if not item["bootstrap"]
    ]
    # The levels build the outputs whose action is publish or verify; the
    # others only have their published archives tested again. A plan written
    # before the field existed publishes everything it selects.
    build = list(
        dict.fromkeys(
            item["recipe"].removeprefix("recipes/")
            for item in selected
            if not item["bootstrap"]
            and item.get("action", "publish") in ("publish", "verify")
        )
    )
    retest = [
        recipe for recipe in dict.fromkeys(ordinary_recipes) if recipe not in build
    ]
    if (
        plan["bootstrap_required"] != bootstrap
        or plan["ordinary_recipes"] != build
        or plan.get("retest_recipes", []) != retest
    ):
        raise ValueError("plan control fields disagree with selected packages")
    # Levels partition the ordinary recipes for parallel scheduling. Whether
    # they respect the dependency edges is the planner's responsibility.
    levels = plan.get("ordinary_levels")
    flat = (
        [recipe for level in levels for recipe in level]
        if isinstance(levels, list) and all(isinstance(level, list) for level in levels)
        else None
    )
    if (
        flat is None
        or any(not level for level in levels)
        or len(flat) != len(set(flat))
        or sorted(flat) != sorted(build)
    ):
        raise ValueError("plan levels do not partition the ordinary recipes")
    for recipe in ordinary_recipes:
        if "/" in recipe or not (ROOT / "recipes" / recipe / "recipe.yaml").is_file():
            raise ValueError(f"invalid recipe in plan: {recipe}")
    return plan


def expected_parents(stage, plan):
    if stage == "closure":
        return set()
    if stage == "ordinary" and plan["bootstrap_required"]:
        return {"closure"}
    return set()


def channel_files(channel):
    files = []
    for subdir in ("linux-64", "noarch"):
        directory = channel / subdir
        if not (directory / "repodata.json").is_file():
            raise ValueError(f"missing {subdir}/repodata.json")
        files.extend(p for p in directory.iterdir() if p.is_file())
    files.append(channel / "stage-packages.txt")
    if not files[-1].is_file():
        raise ValueError("missing stage package manifest")
    if any(p.is_symlink() for p in files):
        raise ValueError("channel artifacts must contain real files, not symlinks")
    return {
        str(p.relative_to(channel)): {
            "size": p.stat().st_size,
            "sha256": digest(p),
        }
        for p in sorted(files)
    }


def validate_manifest(channel):
    entries = (channel / "stage-packages.txt").read_text().splitlines()
    # An ordinary stage that only retested published archives publishes
    # nothing; an empty manifest is then the right answer.
    if len(entries) != len(set(entries)):
        raise ValueError("duplicate package manifest")
    for entry in entries:
        path = Path(entry)
        if (
            len(path.parts) != 2
            or path.parts[0] not in ("linux-64", "noarch")
            or path.suffix != ".conda"
            or not (channel / path).is_file()
        ):
            raise ValueError(f"invalid or missing package: {entry}")


def check_integrity(channel, stage, report):
    """Check a channel against its own seal: stage, inputs, files and manifest.

    The seal of a channel built elsewhere is binding for everything except the
    commit and plan, which only the ordinary stage records; see verify.
    """
    state = json.loads((channel / "stage-state.json").read_text())
    if state["schema"] != 2 or state["stage"] != stage:
        raise ValueError("channel stage provenance mismatch")
    if stage == "closure" and state["bootstrap_input_sha256"] != closure_digest():
        raise ValueError("channel closure input provenance mismatch")
    if set(state["inputs"]) != expected_parents(stage, report):
        raise ValueError("channel has incorrect input stage provenance")
    if state["files"] != channel_files(channel):
        raise ValueError("channel files are missing, unexpected or corrupted")
    validate_manifest(channel)
    return state


def verify(channel, stage, plan):
    report = validate_plan(plan)
    state = check_integrity(channel, stage, report)
    if stage in ("closure", "ordinary") and (
        state["head_sha"] != head() or state["plan_sha256"] != digest(plan)
    ):
        raise ValueError("channel commit/plan provenance mismatch")
    return state


def plan_archives(report):
    """Archives the plan expects to publish, by stage."""
    archives = {"closure": set(), "ordinary": set()}
    for item in report["selected"]:
        if item.get("action", "publish") != "publish":
            continue
        stage = "closure" if item["bootstrap"] else "ordinary"
        archives[stage].add(
            f"{item['package']}-{item['version']}-{item['build_string']}.conda"
        )
    return archives


def adopt(adopt_dir, plan, output_dir):
    """Adopt the channel artifacts of a pull request run for this plan.

    The caller has established that this commit has the tree of the pull
    request head whose run produced the artifacts and that the run succeeded.
    The archives must be exactly the plan's selection, so the merge publishes
    nothing this commit did not select. The ordinary channel is then sealed to
    this commit and plan like a channel built here. The closure channel's seal
    binds it to the fingerprint table and the closure inputs, and
    check_integrity has confirmed they match. Returns the adopted stages.
    """
    report = validate_plan(plan)
    expected = plan_archives(report)
    tarballs = {
        path.name[: -len(".tar.gz")]: path for path in adopt_dir.glob("*.tar.gz")
    }
    channels = {}
    required = {
        "closure": report["bootstrap_required"],
        "ordinary": bool(report["ordinary_recipes"] or report.get("retest_recipes")),
    }
    for stage in ("closure", "ordinary"):
        if not required[stage]:
            continue
        tarball = tarballs.get(f"{stage}-channel")
        if tarball is None:
            raise ValueError(f"missing {stage}-channel artifact")
        with tarfile.open(tarball, "r:gz") as archive:
            if {Path(name).parts[0] for name in archive.getnames()} != {
                ARTIFACT_DIR[stage]
            }:
                raise ValueError(f"{stage}-channel artifact has an unexpected layout")
            archive.extractall(ROOT / "channels", filter="data")
        channel = ROOT / "channels" / ARTIFACT_DIR[stage]
        check_integrity(channel, stage, report)
        actual = {
            Path(line).name
            for line in (channel / "stage-packages.txt").read_text().splitlines()
        }
        if actual != expected[stage]:
            raise ValueError(
                f"{stage} channel differs from the plan: missing "
                f"{sorted(expected[stage] - actual)}, unexpected "
                f"{sorted(actual - expected[stage])}"
            )
        channels[stage] = channel
    if "ordinary" in channels:
        inputs = [("closure", channels["closure"])] if "closure" in channels else []
        seal(channels["ordinary"], "ordinary", plan, inputs)
    output_dir.mkdir(parents=True, exist_ok=True)
    for stage, channel in channels.items():
        subprocess.run(
            [
                "tar",
                "--create",
                "--gzip",
                "--file",
                str(output_dir / f"{stage}-channel.tar.gz"),
                "--directory",
                str(ROOT / "channels"),
                ARTIFACT_DIR[stage],
            ],
            check=True,
        )
    return sorted(channels)


def seal(channel, stage, plan, inputs):
    report = validate_plan(plan)
    if {parent for parent, _ in inputs} != expected_parents(stage, report):
        raise ValueError("incorrect input stages for channel artifact")
    validate_manifest(channel)
    parents = {}
    for expected, path in inputs:
        verify(path, expected, plan)
        parents[expected] = digest(path / "stage-state.json")
    state = {
        "schema": 2,
        "stage": stage,
        "head_sha": head(),
        "plan_sha256": digest(plan),
        "bootstrap_input_sha256": closure_digest() if stage == "closure" else None,
        "inputs": parents,
        "files": channel_files(channel),
    }
    (channel / "stage-state.json").write_text(json.dumps(state, indent=2) + "\n")


def merge(output, plan, inputs):
    # Verify all inputs before deleting the destination. Never copy stale indexes.
    report = validate_plan(plan)
    expected = set()
    if report["bootstrap_required"]:
        expected.add("closure")
    if report["ordinary_recipes"]:
        expected.add("ordinary")
    if not expected or {stage for stage, _ in inputs} != expected:
        raise ValueError("publication inputs disagree with the build plan")
    archives = {}
    states = {}
    for stage, channel in inputs:
        states[stage] = verify(channel, stage, plan)
        if channel.resolve() == output.resolve():
            raise ValueError("merge output must differ from its input channels")
        for key in (channel / "stage-packages.txt").read_text().splitlines():
            if key in archives:
                raise ValueError(f"duplicate publication archive: {key}")
            archives[key] = channel / key
    for state in states.values():
        for parent, checksum in state["inputs"].items():
            for stage, channel in inputs:
                if stage == parent and digest(channel / "stage-state.json") != checksum:
                    raise ValueError(
                        "publication inputs come from different stage attempts"
                    )
    shutil.rmtree(output, ignore_errors=True)
    for subdir in ("linux-64", "noarch"):
        (output / subdir).mkdir(parents=True)
    for name, archive in archives.items():
        shutil.copy2(archive, output / name)
    for subdir in ("linux-64", "noarch"):
        subprocess.run(
            ["rattler-index", "fs", str(output), "--target-platform", subdir],
            check=True,
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "action", choices=("validate-plan", "seal", "verify", "merge", "adopt")
    )
    parser.add_argument("--plan", type=Path, required=True)
    parser.add_argument("--channel", type=Path)
    parser.add_argument("--stage", choices=STAGES)
    parser.add_argument("--adopt-dir", type=Path)
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument(
        "--input",
        nargs=2,
        action="append",
        default=[],
        metavar=("STAGE", "CHANNEL"),
    )
    args = parser.parse_args()
    inputs = [(stage, Path(path)) for stage, path in args.input]
    if args.action == "validate-plan":
        validate_plan(args.plan)
    elif args.action == "adopt":
        # A rejection is a fallback to a complete build, not a failure; any
        # other error is a bug worth seeing.
        try:
            stages = adopt(args.adopt_dir, args.plan, args.output_dir)
        except ValueError as error:
            print(f"adopt: {error}", file=sys.stderr)
            return 3
        print(f"adopted: {' '.join(stages)}")
        return 0
    else:
        if args.channel is None or (args.action != "merge" and args.stage is None):
            parser.error("--channel and --stage are required for seal/verify")
        if args.action == "seal":
            seal(args.channel, args.stage, args.plan, inputs)
        elif args.action == "verify":
            verify(args.channel, args.stage, args.plan)
        else:
            merge(args.channel, args.plan, inputs)


if __name__ == "__main__":
    sys.exit(main())
