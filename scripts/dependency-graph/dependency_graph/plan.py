from __future__ import annotations

import json
import subprocess
import tempfile
from dataclasses import replace
from pathlib import Path
from typing import Any

from .fingerprints import load_json, version_key
from .graph import non_bootstrap_cycles, reverse_closure, selected_schedule
from .models import DependencyGraph, GraphNode, RenderOptions, RenderedOutput
from .rattler import (
    RenderError,
    build_graph,
    load_bootstrap_order,
    render_outputs,
)

# The build driver: the only scripts whose content reaches every package.
DRIVER_INPUTS = {
    "scripts/build-package.sh",
    "scripts/build-in-namespace.sh",
    "scripts/normalize-timestamps.py",
}

# Files that change every output: what the channel is made of, what builds
# it and the variant configuration.
GLOBAL_INPUTS = {
    "bootstrap-order.json",
    "retired-packages.json",
    "pixi.toml",
    "pixi.lock",
    "variants.yaml",
    *DRIVER_INPUTS,
}


def load_retired_packages(root: str) -> frozenset[str]:
    path = Path(root) / "retired-packages.json"
    if not path.exists():
        return frozenset()
    try:
        names = json.loads(path.read_text())
    except (OSError, ValueError) as exc:
        raise RenderError(f"cannot load {path}: {exc}") from exc
    if (
        not isinstance(names, list)
        or not all(isinstance(name, str) and name for name in names)
        or len(names) != len(set(names))
    ):
        raise RenderError(f"{path} must contain unique package names")
    return frozenset(names)


def git(root: str, *args: str) -> str:
    return subprocess.check_output(["git", "-C", root, *args], text=True).strip()


def classify_changes(root: str, paths: list[str]) -> tuple[set[str], bool]:
    """Map changed paths to recipes; the flag marks a change of every output.

    Only the build driver scripts are inputs of every output. The workflow,
    the stage drivers and the checks under scripts/ schedule and validate
    builds without reaching a payload, so they select nothing: their own
    tests and runs validate them. Only a recipe's root README is
    documentation by convention: a README under source/ or tests/ can be a
    real build or test input.
    """
    changed: set[str] = set()
    full = False
    for path in filter(None, paths):
        if path in GLOBAL_INPUTS:
            full = True
        parts = path.split("/")
        if len(parts) == 3 and parts[0] == "recipes" and parts[2] == "README.md":
            continue
        if path.startswith("recipes/"):
            if len(parts) < 3:
                raise RenderError(f"unexpected file directly below recipes/: {path}")
            changed.add("/".join(parts[:2]))
    return changed, full


def revision_error(old: Any, new: Any) -> str | None:
    """Reject the revisions the identity rules forbid.

    A build number is the author's claim that the output changed, verified by
    CI, not a duty owed by every selected output: the same number is valid.
    """
    if old is None:
        return None
    if old.version != new.version:
        if new.build_number != 0:
            return "a new version starts at build number 0"
        return None
    if new.build_number < old.build_number:
        return "the build number of a version never decreases"
    if old.build_string != new.build_string:
        if new.build_number == old.build_number:
            return "the build string changes only with the build number"
        return None
    if new.build_number > old.build_number:
        return "build string must change with the build number"
    return None


# What a build or a test installs, by the kind of the edge that names it. The
# first hop follows the consumer's own requirement; the later hops follow the
# run requirements of what the first hop installed. Build dependencies of a
# build dependency are not installed, and neither are test requirements.
BUILD_ENV_FIRST = ("build", "host")
TEST_ENV_FIRST = ("run", "test")
RUN_CLOSURE = ("run", "run_exports")


def environment_members(
    graph: DependencyGraph, consumer: str, first: tuple[str, ...]
) -> set[str]:
    """The outputs installed into a consumer's build or test environment."""
    direct = {
        edge.provider
        for edge in graph.edges
        if edge.consumer == consumer and edge.kind in first
    }
    members = set(direct)
    frontier = list(direct)
    while frontier:
        member = frontier.pop()
        for edge in graph.edges:
            if edge.consumer == member and edge.kind in RUN_CLOSURE:
                if edge.provider not in members:
                    members.add(edge.provider)
                    frontier.append(edge.provider)
    return members


def classify_action(
    graph: DependencyGraph,
    name: str,
    changed_roots: set[str],
    identity_changed: bool,
    global_change: bool = False,
) -> str:
    """publish, verify or retest: what CI does with a selected output.

    An output whose identity changed is built, tested and published. One whose
    identity stayed but whose build environment holds a changed output is
    rebuilt and must equal the published archive. One that a change reaches
    only through its test environment is not rebuilt; the published archive is
    tested again. The decision to skip a rebuild altogether needs the
    resolved build fingerprints and is taken just before each recipe.
    """
    if identity_changed:
        return "publish"
    if global_change or name in changed_roots:
        return "verify"
    if changed_roots & environment_members(graph, name, BUILD_ENV_FIRST):
        return "verify"
    return "retest"


def ordinary_levels(
    graph: DependencyGraph, selected: set[str], bootstrap: set[str]
) -> list[list[str]]:
    """Group selected ordinary recipes into levels for parallel scheduling.

    A recipe lands in the level after the highest level of the selected
    ordinary recipes it depends on, so every recipe can build as soon as the
    levels before it are published. Bootstrap outputs are channels, not
    levels, and unselected recipes resolve from the public channel. All
    dependency kinds count, exactly as in the serial schedule.
    """

    recipes = {
        node.output.recipe
        for name, node in graph.nodes.items()
        if name in selected and name not in bootstrap
    }
    providers: dict[str, set[str]] = {recipe: set() for recipe in recipes}
    for edge in graph.edges:
        if edge.provider not in selected or edge.consumer not in selected:
            continue
        provider = graph.nodes[edge.provider].output.recipe
        consumer = graph.nodes[edge.consumer].output.recipe
        if provider != consumer and provider in recipes and consumer in recipes:
            providers[consumer].add(provider)
    levels: list[list[str]] = []
    depth: dict[str, int] = {}
    pending = set(recipes)
    while pending:
        ready = sorted(
            recipe for recipe in pending if providers[recipe] <= depth.keys()
        )
        if not ready:
            raise RenderError("non-bootstrap dependency cycle among ordinary recipes")
        for recipe in ready:
            depth[recipe] = (
                max(depth[provider] for provider in providers[recipe]) + 1
                if providers[recipe]
                else 0
            )
            while len(levels) <= depth[recipe]:
                levels.append([])
            levels[depth[recipe]].append(recipe.rsplit("/", 1)[-1])
            pending.remove(recipe)
    return levels


def calculate_plan(
    before: DependencyGraph,
    current: DependencyGraph,
    changed: set[str],
    full: bool,
    bootstrap_order: list[str],
    retired: frozenset[str] = frozenset(),
) -> dict[str, Any]:
    cycles = non_bootstrap_cycles(current)
    if cycles:
        raise RenderError(f"non-bootstrap dependency cycles: {cycles}")
    missing = {node.output.recipe for node in before.nodes.values()} - {
        node.output.recipe for node in current.nodes.values()
    }
    removed = set(before.nodes) - set(current.nodes)
    still_present = retired & set(current.nodes)
    if still_present:
        raise RenderError(
            "retired outputs are still present: " + ", ".join(sorted(still_present))
        )
    unsupported_recipes = {
        recipe
        for recipe in missing
        if any(
            name not in retired
            for name, node in before.nodes.items()
            if node.output.recipe == recipe
        )
    }
    unsupported_outputs = removed - retired
    if unsupported_recipes or unsupported_outputs:
        raise RenderError(
            "recipe/output deletion or rename is unsupported: "
            + ", ".join(sorted(unsupported_recipes | unsupported_outputs))
        )
    # Old edges participate only in impact analysis. Scheduling uses the new
    # graph, so changing dependency direction cannot create an artificial cycle.
    merged = DependencyGraph(
        nodes=current.nodes,
        edges=[
            edge
            for edge in set(before.edges + current.edges)
            if edge.provider in current.nodes and edge.consumer in current.nodes
        ],
    )
    roots = {
        name
        for name, node in current.nodes.items()
        if full or node.output.recipe in changed
    }
    bootstrap = {name for name, node in current.nodes.items() if node.output.bootstrap}
    selected, reasons = reverse_closure(merged, roots, bootstrap)
    schedule = selected_schedule(current, selected, bootstrap_order)
    items = []
    for name in schedule:
        new = current.nodes[name].output
        old = before.nodes[name].output if name in before.nodes else None
        error = revision_error(old, new)
        identity_changed = (
            old is None
            or old.version != new.version
            or old.build_number != new.build_number
        )
        # A closure output is classified like an ordinary one: the closure
        # iteration takes, builds and compares it with the same rules.
        action = classify_action(current, name, roots, identity_changed, full)
        items.append(
            {
                "package": name,
                "recipe": new.recipe,
                "bootstrap": new.bootstrap,
                "action": action,
                "reasons": reasons.get(name, []),
                "version": new.version,
                "build_number": new.build_number,
                "build_string": new.build_string,
                "previous_version": old.version if old else None,
                "previous_build_number": old.build_number if old else None,
                "error": error,
            }
        )
    build_recipes = list(
        dict.fromkeys(
            item["recipe"].removeprefix("recipes/")
            for item in items
            if not item["bootstrap"] and item["action"] in ("publish", "verify")
        )
    )
    retest_recipes = [
        recipe
        for recipe in dict.fromkeys(
            item["recipe"].removeprefix("recipes/")
            for item in items
            if not item["bootstrap"]
        )
        if recipe not in build_recipes
    ]
    build_paths = {f"recipes/{recipe}" for recipe in build_recipes}
    return {
        "schema": "devkit-affected-build-plan-v2",
        "retired": sorted(removed),
        "roots": sorted(roots),
        "global_change": full,
        "changed_recipes": sorted(changed),
        "selected": items,
        # ordinary_recipes are built in the levels; retest_recipes only have
        # their published archives tested again.
        "ordinary_recipes": build_recipes,
        "retest_recipes": retest_recipes,
        "ordinary_levels": ordinary_levels(
            current,
            {
                name
                for name, node in current.nodes.items()
                if name in selected and node.output.recipe in build_paths
            },
            bootstrap,
        ),
        "valid": all(item["error"] is None for item in items),
    }


def repository_plan(options: RenderOptions, base: str) -> dict[str, Any]:
    baseline = git(options.root, "merge-base", base, "HEAD")
    paths = git(
        options.root, "diff", "--no-renames", "--name-only", "-z", baseline
    ).split("\0")
    paths += git(
        options.root, "ls-files", "--others", "--exclude-standard", "-z"
    ).split("\0")
    changed, full = classify_changes(options.root, paths)
    if not changed and not full:
        return {
            "schema": "devkit-affected-build-plan-v2",
            "base": baseline,
            "global_change": False,
            "changed_recipes": [],
            "roots": [],
            "selected": [],
            "ordinary_levels": [],
            "valid": True,
        }
    # Compare missing recipes against baseline outputs below, where the
    # explicit retirement manifest can authorize removal of every output.
    current = build_graph(render_outputs(options)[0])
    variant_path = Path(options.variant_config).relative_to(options.root).as_posix()
    archive_paths = ["recipes", "bootstrap-order.json"]
    if git(options.root, "ls-tree", "--name-only", baseline, "--", variant_path):
        archive_paths.append(variant_path)
    elif variant_path == "variants.yaml":
        # Main can still plan from a publication before the config moved.
        legacy_path = "variants/result.yaml"
        if git(options.root, "ls-tree", "--name-only", baseline, "--", legacy_path):
            variant_path = legacy_path
            archive_paths.append(variant_path)
    with tempfile.TemporaryDirectory(prefix="devkit-plan-base-") as directory:
        archive = subprocess.run(
            ["git", "-C", options.root, "archive", baseline, "--", *archive_paths],
            check=True,
            capture_output=True,
        )
        subprocess.run(["tar", "-x", "-C", directory], input=archive.stdout, check=True)
        previous_options = replace(
            options,
            root=directory,
            variant_config=str(Path(directory) / variant_path),
        )
        before = build_graph(render_outputs(previous_options)[0])
    report = calculate_plan(
        before,
        current,
        changed,
        full,
        load_bootstrap_order(options.root),
        load_retired_packages(options.root),
    )
    report["base"] = baseline
    return report


def channel_plan(options: RenderOptions, table: Path) -> dict[str, Any]:
    current = build_graph(render_outputs(options)[0])
    manifest = load_json(table)
    if manifest.get("schema") != 1:
        raise RenderError(f"unsupported published fingerprint table: {table}")

    # The manifest records identities without the old build graph. The
    # published build of the requested version governs revision checks if it
    # exists. Otherwise any older identity distinguishes a new version from
    # a new package.
    published: dict[str, dict] = {}
    ranks = {}
    for entry in manifest["packages"]:
        name = entry["name"]
        node = current.nodes.get(name)
        rank = (
            node is not None and entry["version"] == node.output.version,
            version_key(entry["version"]),
            entry["version"],
            entry["build_number"],
        )
        if name not in ranks or rank > ranks[name]:
            published[name] = entry
            ranks[name] = rank
    before = DependencyGraph(
        nodes={
            name: GraphNode(
                RenderedOutput(
                    name=name,
                    version=entry["version"],
                    build_string=entry["build_string"],
                    recipe=(
                        current.nodes[name].output.recipe
                        if name in current.nodes
                        else f"recipes/{name}"
                    ),
                    target_platform=entry["subdir"],
                    bootstrap=False,
                    build_number=entry["build_number"],
                )
            )
            for name, entry in published.items()
        }
    )
    # Schedule every recipe, then solve just before each build against the
    # candidate assembled so far. Early solves against only the public
    # channel would miss today's providers and fail on new dependencies.
    report = calculate_plan(
        before,
        current,
        set(),
        True,
        load_bootstrap_order(options.root),
        load_retired_packages(options.root),
    )
    report.update({"planning_base": "published-channel", "global_change": False})
    for item in report["selected"]:
        item["reasons"] = ["resolve against the published and candidate channels"]
    return report
