#!/usr/bin/env python3
"""Rebuild one recipe against the published channel and compare its archives.

The audit workflow runs this once per recipe. A build failure, a missing
published archive or a payload difference is recorded in the result file; the
process exits successfully so that one recipe cannot stop the matrix. An
internal error is recorded as status "error" and also exits successfully.
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import os
import subprocess
import traceback
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MAX_DIFFERENCES = 100
LOG_TAIL_LINES = 100


def load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


FETCH = load("fetch_published", Path(__file__).with_name("fetch-published.py"))
FP = load(
    "fingerprints", ROOT / "scripts/dependency-graph/dependency_graph/fingerprints.py"
)


def bootstrap_order() -> set[str]:
    return set(json.loads((ROOT / "bootstrap-order.json").read_text()))


def is_noarch(recipe: str) -> bool:
    """Return whether the recipe's build section is noarch.

    Test sections can also contain a noarch key; only the build section
    decides whether the package is built for linux-64.
    """
    lines = (ROOT / "recipes" / recipe / "recipe.yaml").read_text().splitlines()
    in_build = False
    for line in lines:
        if line.startswith("build:"):
            in_build = True
            continue
        if not in_build:
            continue
        if line and not line.startswith(" "):
            in_build = False
            continue
        if line.startswith("  noarch:"):
            return True
    return False


def variant_config(recipe: str) -> Path | None:
    """Match the closure iteration: closure recipes build with the result variant.

    The two noarch closure packages and every ordinary package build without a
    variant config, exactly as the published channel did.
    """
    if recipe in bootstrap_order() and not is_noarch(recipe):
        return ROOT / "variants/result.yaml"
    return None


def build(recipe: str, channel: str, output_dir: Path, log_path: Path) -> int:
    command = [
        "bash",
        str(ROOT / "scripts/build-package.sh"),
        "--recipe",
        recipe,
        "--output-dir",
        str(output_dir),
    ]
    variant = variant_config(recipe)
    if variant is not None:
        command += ["--variant-config", str(variant)]
    command += ["--", "--channel", channel]
    log_path.parent.mkdir(parents=True, exist_ok=True)
    # Source-tree tests belong to the pull-request pipeline; the audit measures
    # payload equality and uses the same test skipping as the closure builds.
    env = dict(os.environ, DEVKIT_RUN_TESTS="0")
    with log_path.open("wb") as log:
        process = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, env=env)
    return process.returncode


def tail(path: Path, lines: int = LOG_TAIL_LINES) -> str:
    try:
        data = path.read_text(errors="replace").splitlines()
    except OSError:
        return ""
    return "\n".join(data[-lines:])


def truncate(report: dict) -> dict:
    differences = report.get("differences", [])
    result = dict(report)
    result["differences_total"] = len(differences)
    result["differences"] = differences[:MAX_DIFFERENCES]
    return result


def audit(
    recipe: str, channel: str, output_dir: Path, result_path: Path, table=None
) -> dict:
    result = {
        "recipe": recipe,
        "channel": channel,
        "status": "error",
        "comparisons": [],
    }
    log_path = result_path.parent / f"{recipe}.build.log"
    code = build(recipe, channel, output_dir, log_path)
    if code != 0:
        result["status"] = "build-failed"
        result["build_exit_code"] = code
        result["build_log_tail"] = tail(log_path)
        return result
    archives = sorted(output_dir.glob("linux-64/*.conda")) + sorted(
        output_dir.glob("noarch/*.conda")
    )
    if not archives:
        result["status"] = "no-archive"
        result["build_log_tail"] = tail(log_path)
        return result
    statuses = []
    published_entries = {
        (entry["subdir"], entry["filename"]): entry
        for entry in (table or {}).get("packages", [])
    }
    for archive in archives:
        comparison = {"archive": archive.name, "status": "error"}
        try:
            comparison["rebuilt_build"] = FETCH.read_index(archive).get("build")
            published = FETCH.fetch(channel, archive, result_path.parent / "published")
            comparison["published"] = published.name
            comparison["published_build"] = FETCH.read_index(published).get("build")
        except Exception as error:  # noqa: BLE001 - recorded per package
            comparison["status"] = "not-published"
            comparison["error"] = f"{type(error).__name__}: {error}"
            result["comparisons"].append(comparison)
            statuses.append(comparison["status"])
            continue
        try:
            if table is not None:
                entry = published_entries[(published.parent.name, published.name)]
                if (
                    FP.sha256_file(published) != entry["sha256"]
                    or FP.payload_hash(published) != entry["payload_hash"]
                    or FP.depends(published) != entry["depends"]
                ):
                    raise ValueError(
                        f"published archive disagrees with manifest: {published.name}"
                    )
            report = FP.compare(archive, published)
            comparison["status"] = "equal" if report["equal"] else "different"
            comparison["compare"] = truncate(report)
        except Exception as error:  # noqa: BLE001 - recorded per package
            comparison["status"] = "error"
            comparison["error"] = f"{type(error).__name__}: {error}"
        result["comparisons"].append(comparison)
        statuses.append(comparison["status"])
    if "different" in statuses:
        result["status"] = "different"
    elif "error" in statuses:
        result["status"] = "error"
    elif "not-published" in statuses:
        result["status"] = "not-published"
    elif statuses and all(status == "equal" for status in statuses):
        result["status"] = "equal"
    else:
        result["status"] = "partial"
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--recipe", required=True)
    parser.add_argument("--channel", required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--result", type=Path, required=True)
    parser.add_argument("--fingerprints", type=Path, required=True)
    args = parser.parse_args()
    args.result.parent.mkdir(parents=True, exist_ok=True)
    try:
        result = audit(
            args.recipe,
            args.channel,
            args.output_dir,
            args.result,
            FP.load_json(args.fingerprints),
        )
    except Exception:  # noqa: BLE001 - the matrix must keep going
        result = {
            "recipe": args.recipe,
            "channel": args.channel,
            "status": "error",
            "comparisons": [],
            "error": traceback.format_exc(),
        }
    args.result.write_text(json.dumps(result, indent=2) + "\n")
    print(f"{args.recipe}: {result['status']}")
    for comparison in result.get("comparisons", []):
        print(f"  {comparison['archive']}: {comparison['status']}")


if __name__ == "__main__":
    main()
