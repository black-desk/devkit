import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "find_merged_package_run", ROOT / "scripts/find-merged-package-run.py"
)
ADOPT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ADOPT)


def pull(number, head, *, merged=True, base="main"):
    return {
        "number": number,
        "head": {"sha": head},
        "base": {"ref": base},
        "merged_at": "2026-12-25T00:00:00Z" if merged else None,
    }


def run(run_id, number, **changes):
    return {
        "id": run_id,
        "run_number": number,
        "path": ADOPT.WORKFLOW,
        "event": "pull_request",
        "status": "completed",
        "conclusion": "success",
        **changes,
    }


class SelectTests(unittest.TestCase):
    REQUIRED = {"closure-channel", "ordinary-channel"}

    def select(self, pulls, runs, artifacts, required=None, trees=None):
        notes = []
        trees = trees or {}
        result = ADOPT.select(
            pulls,
            "tree-head",
            lambda sha: trees.get(sha, "tree-head"),
            lambda sha: runs.get(sha, []),
            lambda run_id: artifacts.get(run_id, set()),
            self.REQUIRED if required is None else required,
            notes,
        )
        return result, notes

    def test_selects_the_successful_run_of_a_tree_identical_head(self):
        pulls = [pull(7, "pr-head")]
        (chosen, runs), notes = self.select(
            pulls, {"pr-head": [run(11, 1)]}, {11: self.REQUIRED}
        )
        self.assertEqual((chosen["number"], runs["id"]), (7, 11))
        self.assertEqual(notes, [])

    def test_passes_over_everything_that_does_not_match(self):
        cases = {
            "open": [pull(1, "open", merged=False)],
            "base": [pull(2, "other-base", base="release")],
            "tree": [pull(3, "other-tree")],
            "failed": [pull(4, "failed")],
            "push": [pull(5, "push-run")],
            "running": [pull(6, "running")],
            "artifacts": [pull(8, "expired")],
            "no-request": [],
        }
        runs = {
            "failed": [run(1, 1, conclusion="failure")],
            "push-run": [run(2, 1, event="push")],
            "running": [run(3, 1, status="in_progress", conclusion=None)],
            "expired": [run(4, 1)],
        }
        artifacts = {4: {"ordinary-channel"}}
        for name, pulls in cases.items():
            with self.subTest(name):
                (chosen, runs_), notes = self.select(
                    pulls, runs, artifacts, trees={"other-tree": "another-tree"}
                )
                self.assertIsNone(chosen)
                self.assertEqual(len(notes), 1 if pulls else 0, notes)

    def test_prefers_the_latest_successful_run_and_honors_the_plan(self):
        pulls = [pull(9, "head")]
        runs = {"head": [run(1, 1), run(3, 3), run(2, 2)]}
        (chosen, runs_), _ = self.select(
            pulls, runs, {1: self.REQUIRED, 2: set(), 3: self.REQUIRED}
        )
        self.assertEqual(runs_["id"], 3)
        # A plan without a bootstrap selection does not need that artifact.
        (chosen, runs_), _ = self.select(
            pulls,
            {"head": [run(5, 1)]},
            {5: {"ordinary-channel"}},
            required={"ordinary-channel"},
        )
        self.assertEqual(runs_["id"], 5)

    def test_promotion_lets_the_tested_checkout_prove_tree_equivalence(self):
        required = {"build-plan", "verification-inputs"}
        chosen, selected = ADOPT.select(
            [pull(7, "pr-head")],
            None,
            lambda _: self.fail(
                "promotion must inspect the tested tree, not the PR head"
            ),
            lambda _: [run(11, 1)],
            lambda _: required,
            required,
            [],
        )
        self.assertEqual((chosen["number"], selected["id"]), (7, 11))


if __name__ == "__main__":
    unittest.main()
