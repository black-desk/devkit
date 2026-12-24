from __future__ import annotations

import json
import subprocess
import tempfile
from dataclasses import replace
from pathlib import Path
from typing import Any

from .graph import non_bootstrap_cycles, reverse_closure, selected_schedule
from .models import DependencyGraph, RenderOptions
from .rattler import (
    RenderError,
    build_graph,
    load_bootstrap_order,
    render_outputs,
)

# Scripts that recipes use only by declaring them as local sources.
RECIPE_INPUT_SCRIPTS = "scripts/packaging/"

GLOBAL_INPUTS = {
    "bootstrap-order.json",
    "seed-packages.tsv",
    "retired-packages.json",
    "pixi.toml",
    "pixi.lock",
    ".github/workflows/packages.yml",
    ".gitignore",
    ".gitmodules",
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


def declaring_recipes(root: str, script: str) -> set[str]:
    """Return the recipes that declare the script as a local source."""
    declared = f"../../{script}"
    recipes = set()
    for recipe in sorted(Path(root, "recipes").glob("*/recipe.yaml")):
        try:
            text = recipe.read_text()
        except OSError:
            continue
        if declared in text:
            recipes.add(f"recipes/{recipe.parent.name}")
    return recipes


def classify_changes(root: str, paths: list[str]) -> tuple[set[str], bool]:
    """Map changed paths to recipes; the flag marks a change of every output.

    The planner, its tests and the reproducibility audit schedule and compare
    builds; they do not produce package payloads, and their own CI tests
    validate changes without a channel rebuild. Only a recipe's root README is
    documentation by convention: a README under source/ or tests/ can be a real
    build or test input.

    scripts/packaging is a library of recipe inputs. A recipe uses a file from
    it only by declaring the file as a local source, so a change selects the
    recipes that declare it. Every other script is build tooling and changes
    every output.
    """
    changed: set[str] = set()
    full = False
    for path in filter(None, paths):
        if path.startswith(("scripts/dependency-graph/", "scripts/reproducibility/")):
            continue
        parts = path.split("/")
        if len(parts) == 3 and parts[0] == "recipes" and parts[2] == "README.md":
            continue
        if path in GLOBAL_INPUTS or path.startswith("variants/"):
            full = True
        elif path.startswith("scripts/"):
            consumers = (
                declaring_recipes(root, path)
                if path.startswith(RECIPE_INPUT_SCRIPTS)
                else set()
            )
            if consumers:
                changed |= consumers
            else:
                full = True
        if path.startswith("recipes/"):
            if len(parts) < 3:
                raise RenderError(f"unexpected file directly below recipes/: {path}")
            changed.add("/".join(parts[:2]))
    return changed, full


def revision_error(old: Any, new: Any) -> str | None:
    if old is None:
        return None
    if old.version == new.version:
        if new.build_number <= old.build_number:
            return "same version requires a larger build number"
        if old.build_string == new.build_string:
            return "build string must change with the build number"
    return None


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
        items.append(
            {
                "package": name,
                "recipe": new.recipe,
                "bootstrap": new.bootstrap,
                "reasons": reasons.get(name, []),
                "version": new.version,
                "build_number": new.build_number,
                "build_string": new.build_string,
                "previous_version": old.version if old else None,
                "previous_build_number": old.build_number if old else None,
                "error": error,
            }
        )
    return {
        "schema": "devkit-affected-build-plan-v2",
        "retired": sorted(removed),
        "roots": sorted(roots),
        "global_change": full,
        "changed_recipes": sorted(changed),
        "selected": items,
        "ordinary_levels": ordinary_levels(current, selected, bootstrap),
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
    with tempfile.TemporaryDirectory(prefix="devkit-plan-base-") as directory:
        archive = subprocess.run(
            [
                "git",
                "-C",
                options.root,
                "archive",
                baseline,
                "recipes",
                "variants",
                "bootstrap-order.json",
            ],
            check=True,
            capture_output=True,
        )
        subprocess.run(["tar", "-x", "-C", directory], input=archive.stdout, check=True)
        variant_relative = Path(options.variant_config).relative_to(options.root)
        previous_options = replace(
            options,
            root=directory,
            variant_config=str(Path(directory) / variant_relative),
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
