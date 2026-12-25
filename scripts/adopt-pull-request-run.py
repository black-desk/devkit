#!/usr/bin/env python3
"""Find the pull request run whose channels a push to main can adopt.

A merge triggers a second complete build although the pull request already
built and tested the same inputs. The artifacts of that run are the storage.
This script resolves the pushed commit to its pull request, requires the
pushed tree to equal the pull request head's tree, finds the successful
Packages run of that head and checks that it still holds every artifact the
plan needs. The Plan job downloads them and channel-artifact.py adopt checks
them against the plan. A lookup that finds nothing is a complete build, not
an error.
"""

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

WORKFLOW = ".github/workflows/packages.yml"


def gh_json(*args):
    return json.loads(subprocess.check_output(["gh", "api", *args], text=True))


def gh_pages(path, key=None):
    """Return every item of a paginated endpoint.

    gh api --paginate prints one JSON document per page, concatenated. Older
    gh versions have no --slurp, so the documents are decoded one by one.
    """
    text = subprocess.check_output(["gh", "api", "--paginate", path], text=True)
    decoder = json.JSONDecoder()
    items = []
    while text.strip():
        document, end = decoder.raw_decode(text.lstrip())
        text = text.lstrip()[end:]
        items.extend(document[key] if key else document)
    return items


def select(pulls, head_tree, tree_of, runs_of, artifacts_of, required, notes):
    """Pick the pull request and run whose artifacts the push can adopt.

    pulls is the list of pull requests associated with the pushed commit;
    tree_of(sha) returns a commit's tree, runs_of(sha) its workflow runs and
    artifacts_of(run_id) the live artifact names of a run. Every candidate
    that is passed over is recorded in notes.
    """
    for pull in pulls:
        if not pull.get("merged_at") or pull["base"]["ref"] != "main":
            notes.append(f"pull request {pull['number']} is not merged to main")
            continue
        head = pull["head"]["sha"]
        if tree_of(head) != head_tree:
            notes.append(
                f"pull request {pull['number']} head {head[:12]} has another tree"
            )
            continue
        runs = [
            run
            for run in runs_of(head)
            if run.get("path") == WORKFLOW
            and run.get("event") == "pull_request"
            and run.get("status") == "completed"
            and run.get("conclusion") == "success"
        ]
        if not runs:
            notes.append(f"pull request {pull['number']} has no successful run")
            continue
        run = max(runs, key=lambda item: item["run_number"])
        missing = sorted(required - artifacts_of(run["id"]))
        if missing:
            notes.append(f"run {run['id']} lacks {', '.join(missing)}")
            continue
        return pull, run
    return None, None


def lookup(plan_path, notes):
    plan = json.loads(plan_path.read_text())
    required = set()
    if plan["bootstrap_required"]:
        required.add("selfhost-channel")
    if plan["ordinary_recipes"]:
        required.add("ordinary-channel")
    result = {"run_id": "", "pull_request": "", "pull_request_head": ""}
    if not required:
        notes.append("the plan needs no channel artifact")
        return result
    repo = os.environ["GITHUB_REPOSITORY"]
    pushed = os.environ["GITHUB_SHA"]
    head_tree = subprocess.check_output(
        ["git", "rev-parse", "HEAD^{tree}"], text=True
    ).strip()

    def tree_of(sha):
        return gh_json(f"repos/{repo}/git/commits/{sha}")["tree"]["sha"]

    def runs_of(sha):
        return gh_pages(
            f"repos/{repo}/actions/runs?head_sha={sha}"
            "&event=pull_request&per_page=20",
            key="workflow_runs",
        )

    def artifacts_of(run_id):
        return {
            artifact["name"]
            for artifact in gh_pages(
                f"repos/{repo}/actions/runs/{run_id}/artifacts?per_page=100",
                key="artifacts",
            )
            if not artifact["expired"]
        }

    pulls = gh_pages(f"repos/{repo}/commits/{pushed}/pulls")
    if not pulls:
        notes.append(f"{pushed[:12]} has no pull request")
        return result
    pull, run = select(
        pulls, head_tree, tree_of, runs_of, artifacts_of, required, notes
    )
    if pull is None:
        return result
    return {
        "run_id": str(run["id"]),
        "pull_request": str(pull["number"]),
        "pull_request_head": pull["head"]["sha"],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plan", type=Path, required=True)
    args = parser.parse_args()
    notes = []
    try:
        result = lookup(args.plan, notes)
    except (KeyError, OSError, subprocess.CalledProcessError, ValueError) as error:
        # The token, the API or the data is not what this script expects:
        # build instead of adopting, and say why.
        notes.append(f"lookup failed: {error!r}")
        result = {"run_id": "", "pull_request": "", "pull_request_head": ""}
    if result["run_id"]:
        notes.insert(
            0,
            f"adopting run {result['run_id']} of pull request "
            f"{result['pull_request']} (head {result['pull_request_head'][:12]})",
        )
    for name, value in result.items():
        if "GITHUB_OUTPUT" in os.environ:
            with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
                stream.write(f"{name}={value}\n")
    print(json.dumps(result))
    for note in notes:
        print(f"note: {note}")
        if "GITHUB_STEP_SUMMARY" in os.environ:
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as stream:
                stream.write(f"- {note}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
