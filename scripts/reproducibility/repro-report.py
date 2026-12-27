#!/usr/bin/env python3
"""Aggregate the per-recipe audit results into a summary and a report."""

from __future__ import annotations

import argparse
import datetime as dt
import json
from pathlib import Path

ORDER = {
    "different": 0,
    "build-failed": 1,
    "not-published": 2,
    "no-archive": 3,
    "partial": 4,
    "error": 5,
    "missing": 6,
    "equal": 7,
}


def load_results(directory: Path) -> list[dict]:
    results = []
    for path in sorted(directory.glob("*.json")):
        try:
            data = json.loads(path.read_text())
        except (OSError, ValueError) as error:
            data = {"recipe": path.stem, "status": "error", "error": str(error)}
        results.append(data)
    return results


def summarize(results: list[dict], expected: list[str]) -> dict:
    by_recipe = {item.get("recipe"): item for item in results}
    for recipe in sorted(set(expected) - set(by_recipe)):
        results.append({"recipe": recipe, "status": "missing", "comparisons": []})
    counts: dict[str, int] = {}
    for item in results:
        status = item.get("status", "error")
        counts[status] = counts.get(status, 0) + 1
    results.sort(
        key=lambda item: (
            ORDER.get(item.get("status"), 99),
            str(item.get("recipe", "")),
        )
    )
    channels = sorted({item.get("channel") for item in results if item.get("channel")})
    return {
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "channel": channels[0] if len(channels) == 1 else channels,
        "total": len(results),
        "counts": counts,
        "packages": results,
    }


def detail(item: dict) -> str:
    status = item.get("status")
    if status == "different":
        comparisons = [
            c for c in item.get("comparisons", []) if c.get("status") == "different"
        ]
        paths = []
        for comparison in comparisons:
            if comparison.get("compare", {}).get("depends_equal") is False:
                paths.append("info/index.json (depends)")
            paths.extend(
                difference["path"]
                for difference in comparison.get("compare", {}).get("differences", [])
            )
        return f"{len(comparisons)} archive(s) differ; first: {', '.join(paths[:5]) or 'n/a'}"
    if status == "build-failed":
        lines = item.get("build_log_tail", "").strip().splitlines()
        return lines[-1] if lines else "build failed"
    if status == "not-published":
        errors = [
            c.get("error", "")
            for c in item.get("comparisons", [])
            if c.get("status") == "not-published"
        ]
        return errors[0] if errors else "not published"
    if status == "error":
        errors = [c["error"] for c in item.get("comparisons", []) if c.get("error")]
        return (
            (item.get("error") or next(iter(errors), "error")).strip().splitlines()[-1]
        )
    if status == "missing":
        return "no result artifact"
    if status == "no-archive":
        return "build produced no archive"
    if status == "partial":
        return "mixed comparison results"
    return ""


def markdown(summary: dict) -> str:
    lines = [
        "# Reproducibility audit",
        "",
        f"Generated: {summary['generated_at']}",
        f"Channel: {summary['channel']}",
        "",
        "## Counts",
        "",
        "| Status | Count |",
        "| --- | --- |",
    ]
    for status, count in sorted(
        summary["counts"].items(), key=lambda kv: ORDER.get(kv[0], 99)
    ):
        lines.append(f"| {status} | {count} |")
    lines += [
        "",
        "## Packages",
        "",
        "| Recipe | Status | Detail |",
        "| --- | --- | --- |",
    ]
    for item in summary["packages"]:
        detail_text = detail(item).replace("|", "\\|")
        lines.append(
            f"| `{item.get('recipe')}` | {item.get('status')} | {detail_text} |"
        )
    return "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--results", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--matrix", default="", help="JSON matrix from the plan job")
    args = parser.parse_args()
    matrix = json.loads(args.matrix) if args.matrix else {"include": []}
    expected = [item["recipe"] for item in matrix.get("include", [])]
    summary = summarize(load_results(args.results), expected)
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    report = markdown(summary)
    (args.output / "report.md").write_text(report)
    print(report)


if __name__ == "__main__":
    main()
