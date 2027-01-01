from __future__ import annotations

import shutil
import os
import io
import json
from contextlib import redirect_stdout, redirect_stderr
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from dataclasses import replace
from pathlib import Path

from dependency_graph.models import RenderOptions, RenderedOutput
from dependency_graph.plan import (
    calculate_plan,
    channel_plan,
    classify_changes,
    ordinary_dependencies,
    repository_plan,
)
from dependency_graph.rattler import RenderError, _requirements, build_graph


def actions(report):
    return {item["package"]: item["action"] for item in report["selected"]}


def output(name, recipe=None, **kwargs):
    return RenderedOutput(
        name=name,
        version="1",
        build_string="h1234567_0",
        recipe=recipe or f"recipes/{name}",
        target_platform="linux-64",
        bootstrap=False,
        **kwargs,
    )


class PlanTests(unittest.TestCase):
    def plan(self, old, new, changed):
        return calculate_plan(
            build_graph(old), build_graph(new), set(changed), False, []
        )

    def test_pr_plans_pending_revisions_from_the_published_table(self):
        provider = replace(
            output("provider"), build_number=3, build_string="h1234567_3"
        )
        consumer = output("consumer", requirements={"host": ["provider"]})
        compiler = replace(output("compiler"), bootstrap=True)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            recipe = root / "recipes" / "compiler" / "recipe.yaml"
            recipe.parent.mkdir(parents=True)
            recipe.touch()
            (root / "bootstrap-order.json").write_text('["compiler"]')
            table = root / "fingerprints.json"
            table.write_text(
                json.dumps(
                    {
                        "schema": 1,
                        "packages": [
                            {
                                "name": node.name,
                                "version": node.version,
                                "build_number": number,
                                "build_string": f"h1234567_{number}",
                                "subdir": node.target_platform,
                                "fingerprint": None,
                            }
                            for node, number in (
                                (provider, 2),
                                (consumer, 0),
                                (compiler, 0),
                            )
                        ],
                    }
                )
            )
            options = RenderOptions(directory, "linux-64", (), "", frozenset(), "")
            with patch(
                "dependency_graph.plan.render_outputs",
                return_value=([consumer, provider, compiler], []),
            ):
                report = channel_plan(options, table)

        self.assertTrue(report["valid"])
        self.assertEqual(report["planning_base"], "published-channel")
        self.assertEqual(
            actions(report),
            {"compiler": "verify", "provider": "publish", "consumer": "verify"},
        )
        self.assertEqual(
            report["ordinary_dependencies"], {"provider": [], "consumer": ["provider"]}
        )
        revision = next(
            item for item in report["selected"] if item["package"] == "provider"
        )
        self.assertEqual(revision["previous_build_number"], 2)

    def test_unchanged_consumer_with_removed_edge_is_retested_not_built(self):
        # The old edge still selects b, but a is no longer in its build or
        # test environment, so nothing about b can change: only its published
        # archive is tested again.
        a = output("a")
        b = output("b", requirements={"host": ["a >=1"]})
        report = self.plan(
            [a, b],
            [
                replace(a, build_number=1, build_string="h1234567_1"),
                replace(b, requirements={}),
            ],
            ["recipes/a"],
        )
        self.assertTrue(report["valid"])
        self.assertEqual({i["package"] for i in report["selected"]}, {"a", "b"})
        self.assertEqual(actions(report), {"a": "publish", "b": "retest"})
        self.assertEqual(report["ordinary_recipes"], ["a"])
        self.assertEqual(report["retest_recipes"], ["b"])
        self.assertEqual(report["ordinary_dependencies"], {"a": []})

    def test_actions_follow_build_and_test_environments(self):
        lib = output("lib")
        tool = output("tool", requirements={"host": ["lib >=1"]})
        # test reaches lib only through the test environment
        tester = output("tester", requirements={"test": ["lib >=1"]})
        runner = output("runner", requirements={"run": ["lib >=1"]})
        # a build dependency's run dependency is in the build environment
        deep = output("deep", requirements={"host": ["mid >=1"]})
        mid = output("mid", requirements={"run": ["lib >=1"]})
        # a pure run dependency's own run dependency is not
        shallow = output("shallow", requirements={"run": ["mid >=1"]})
        graph = build_graph([lib, tool, tester, runner, deep, mid, shallow])
        report = calculate_plan(graph, graph, {"recipes/lib"}, False, [])
        # lib's recipe changed without a bump: it is rebuilt and compared.
        self.assertEqual(
            actions(report),
            {
                "lib": "verify",
                "tool": "verify",
                "mid": "retest",
                "deep": "verify",
                "tester": "retest",
                "runner": "retest",
                "shallow": "retest",
            },
        )
        self.assertEqual(report["ordinary_recipes"], ["lib", "tool", "deep"])
        self.assertEqual(
            sorted(report["retest_recipes"]), ["mid", "runner", "shallow", "tester"]
        )

    def test_global_change_verifies_every_unchanged_output(self):
        a = output("a")
        b = replace(
            output("b", requirements={"host": ["a"]}),
            build_number=3,
            build_string="h1234567_3",
        )
        graph = build_graph([a, b])
        report = calculate_plan(graph, graph, set(), True, [])
        self.assertTrue(report["valid"])
        self.assertEqual(actions(report), {"a": "verify", "b": "verify"})
        self.assertEqual(report["ordinary_recipes"], ["a", "b"])

    def test_new_provider_and_consumer_and_version_change(self):
        a = output("a")
        b = output("b", requirements={"host": ["a"]})
        report = self.plan([], [a, b], ["recipes/a", "recipes/b"])
        self.assertTrue(report["valid"])
        self.assertEqual([i["package"] for i in report["selected"]], ["a", "b"])
        self.assertTrue(
            self.plan([a], [replace(a, version="2")], ["recipes/a"])["valid"]
        )

    def test_revision_rules(self):
        a = replace(output("a"), build_number=2, build_string="h1234567_2")
        for number, string, valid in [
            (1, "h1234567_1", False),  # the number never decreases
            (2, "h7654321_2", False),  # the string changes only with the number
            (3, "h1234567_2", False),  # the string changes with the number
            (2, "h1234567_2", True),  # the same identity: verified, not published
            (3, "h7654321_3", True),  # a bump claims a change
            (5, "h7654321_5", True),  # any larger number
        ]:
            with self.subTest(number=number, string=string):
                self.assertEqual(
                    self.plan(
                        [a],
                        [replace(a, build_number=number, build_string=string)],
                        ["recipes/a"],
                    )["valid"],
                    valid,
                )
        # A new version starts at build number 0.
        bumped = replace(a, version="2", build_number=0, build_string="h1234567_0")
        self.assertTrue(self.plan([a], [bumped], ["recipes/a"])["valid"])
        self.assertEqual(
            actions(self.plan([a], [bumped], ["recipes/a"])), {"a": "publish"}
        )
        late = replace(a, version="2", build_number=5, build_string="h1234567_5")
        self.assertFalse(self.plan([a], [late], ["recipes/a"])["valid"])

    def test_sibling_outputs_are_atomic_and_both_checked(self):
        a = output("a", "recipes/pair")
        b = output("b", "recipes/pair", requirements={"host": ["z"]})
        z = output("z")
        report = self.plan([], [a, b, z], ["recipes/pair", "recipes/z"])
        self.assertEqual([i["package"] for i in report["selected"]], ["z", "a", "b"])
        report = self.plan([a, b, z], [a, b, replace(z, version="2")], ["recipes/z"])
        # The new version starts at 0; the siblings keep their numbers and
        # are rebuilt to be compared, since z is in b's build environment.
        self.assertTrue(report["valid"])
        self.assertEqual(
            actions(report), {"z": "publish", "b": "verify", "a": "retest"}
        )
        report = self.plan(
            [a, b, z],
            [a, b, replace(z, version="2", build_number=1, build_string="h1234567_1")],
            ["recipes/z"],
        )
        self.assertFalse(report["valid"])

    def test_recipe_level_cycle_rejected(self):
        a = output("a", "recipes/pair")
        b = output("b", "recipes/pair", requirements={"host": ["c"]})
        c = output("c", requirements={"host": ["a"]})
        with self.assertRaisesRegex(ValueError, "cycle"):
            self.plan([], [a, b, c], ["recipes/pair", "recipes/c"])

    def test_removed_output_rejected(self):
        with self.assertRaisesRegex(RenderError, "deletion"):
            self.plan([output("a")], [], ["recipes/a"])

    def test_explicit_retirement_drops_old_edges_from_schedule(self):
        old = [output("gcc"), output("app", requirements={"build": ["gcc"]})]
        new = [replace(output("app"), version="2")]
        report = calculate_plan(
            build_graph(old),
            build_graph(new),
            {"recipes/app"},
            True,
            [],
            frozenset({"gcc"}),
        )
        self.assertTrue(report["valid"])
        self.assertEqual(report["retired"], ["gcc"])
        self.assertEqual([item["package"] for item in report["selected"]], ["app"])

    def test_retirement_does_not_allow_unlisted_deletion(self):
        with self.assertRaisesRegex(RenderError, "deletion"):
            calculate_plan(
                build_graph([output("a"), output("b")]),
                build_graph([]),
                set(),
                True,
                [],
                frozenset({"a"}),
            )

    def test_retired_output_must_be_absent(self):
        with self.assertRaisesRegex(RenderError, "still present"):
            calculate_plan(
                build_graph([output("a")]),
                build_graph([output("a")]),
                set(),
                True,
                [],
                frozenset({"a"}),
            )

    def test_unsolved_requirements_include_tests_pins_exports(self):
        reqs = _requirements(
            {
                "recipe": {
                    "package": {"name": "a"},
                    "requirements": {
                        "host": ["b >=1"],
                        "run_constraints": ["c <2"],
                        "run": [{"pin_subpackage": {"name": "d", "exact": True}}],
                        "run_exports": {"strong": ["a >=1", "e >=2"]},
                    },
                    "tests": [{"requirements": {"run": ["test-tool"]}}],
                }
            }
        )
        graph = build_graph(
            [output("a", requirements=reqs)]
            + [output(n) for n in ["b", "c", "d", "e", "test-tool"]]
        )
        self.assertEqual(
            {e.provider for e in graph.edges}, {"b", "c", "d", "e", "test-tool"}
        )

    def test_shared_cache_inputs_request_planning_instead_of_empty_skip(self):
        options = RenderOptions(
            "/fixture",
            "linux-64",
            (),
            "/fixture/variants.yaml",
            frozenset(),
            "rattler-build",
        )
        for name in (
            "pixi.lock",
            "pixi.toml",
            "bootstrap-order.json",
            "retired-packages.json",
            "scripts/build-package.sh",
            "scripts/build-in-namespace.sh",
            "scripts/normalize-timestamps.py",
            "variants.yaml",
        ):
            with self.subTest(name=name), patch(
                "dependency_graph.plan.git", side_effect=["base", name, ""]
            ), patch(
                "dependency_graph.plan.render_outputs",
                side_effect=RenderError("render requested"),
            ):
                with self.assertRaisesRegex(RenderError, "render requested"):
                    repository_plan(options, "base")

    def test_plan_reads_the_variant_from_a_pre_move_baseline(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            package = root / "recipes" / "a"
            package.mkdir(parents=True)
            (package / "recipe.yaml").touch()
            (root / "bootstrap-order.json").write_text('["a"]')
            legacy = root / "variants/result.yaml"
            legacy.parent.mkdir()
            legacy.write_text("sysroot_triplet: [old]\n")
            for args in (
                ("init", "-q"),
                ("add", "."),
                (
                    "-c",
                    "user.name=Test",
                    "-c",
                    "user.email=test@example.com",
                    "-c",
                    "commit.gpgsign=false",
                    "commit",
                    "-qm",
                    "base",
                ),
            ):
                subprocess.run(["git", *args], cwd=root, check=True)
            current = root / "variants.yaml"
            legacy.unlink()
            current.write_text("sysroot_triplet: [new]\n")
            options = RenderOptions(
                directory, "linux-64", (), str(current), frozenset(), ""
            )
            rendered_configs = []

            def render(inputs):
                rendered_configs.append(Path(inputs.variant_config).read_text())
                return [output("a")], []

            with patch("dependency_graph.plan.render_outputs", side_effect=render):
                report = repository_plan(options, "HEAD")

            self.assertTrue(report["global_change"])
            self.assertTrue(report["valid"])
            self.assertEqual(
                rendered_configs,
                ["sysroot_triplet: [new]\n", "sysroot_triplet: [old]\n"],
            )

    def test_documentation_and_planner_changes_do_not_render_packages(self):
        options = RenderOptions(
            "/fixture",
            "linux-64",
            (),
            "/fixture/variants.yaml",
            frozenset(),
            "rattler-build",
        )
        for tracked, untracked in (
            ("recipes/clang/README.md", "recipes/icu/README.md"),
            ("README.md\0docs/usage.md", "recipes/tool/README.md"),
            (
                "scripts/dependency-graph/dependency_graph/plan.py",
                "scripts/dependency-graph/tests/test_plan.py",
            ),
            (
                "scripts/reproducibility/repro-audit.py",
                "scripts/reproducibility/tests/test_repro_audit.py",
            ),
            (".github/workflows/packages.yml", "scripts/closure.sh"),
            (
                "scripts/ordinary.sh\0scripts/channel-artifact.py",
                "scripts/check-result.sh",
            ),
        ):
            with self.subTest(tracked=tracked, untracked=untracked), patch(
                "dependency_graph.plan.git", side_effect=["base", tracked, untracked]
            ), patch("dependency_graph.plan.render_outputs") as render:
                report = repository_plan(options, "base")
                self.assertTrue(report["valid"])
                self.assertFalse(report["global_change"])
                self.assertEqual(report["changed_recipes"], [])
                self.assertEqual(report["selected"], [])
                render.assert_not_called()

    def test_documentation_does_not_hide_real_recipe_or_global_inputs(self):
        options = RenderOptions(
            "/fixture",
            "linux-64",
            (),
            "/fixture/variants.yaml",
            frozenset(),
            "rattler-build",
        )
        for path in (
            "recipes/tool/recipe.yaml",
            "recipes/tool/build.sh",
            "recipes/tool/patches/fix.patch",
            "recipes/tool/source/README.md",
            "recipes/tool/tests/README.md",
            "recipes/tool/fixture.md",
            "scripts/build-package.sh",
            "variants.yaml",
        ):
            with self.subTest(path=path), patch(
                "dependency_graph.plan.git",
                side_effect=["base", "recipes/tool/README.md", path],
            ), patch(
                "dependency_graph.plan.render_outputs",
                side_effect=RenderError("render requested"),
            ):
                with self.assertRaisesRegex(RenderError, "render requested"):
                    repository_plan(options, "base")

    @unittest.skipUnless(
        shutil.which("rattler-build") and shutil.which("rattler-index"),
        "rattler tools are needed",
    )
    def test_real_renderer_unpublished_dependency_and_worktree_edits(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def recipe(name, requirements=""):
                path = root / "recipes" / name
                path.mkdir(parents=True, exist_ok=True)
                (path / "recipe.yaml").write_text(
                    f'package:\n  name: devkit-plan-{name}\n  version: "1"\n'
                    "build:\n  number: 0\n  string: h${{ hash }}_${{ build_number }}\n"
                    + requirements
                )

            recipe("seed")
            (root / "bootstrap-order.json").write_text('["seed"]')
            (root / "variants.yaml").write_text("{}")

            def git(*args):
                return subprocess.run(
                    ["git", "-C", directory, *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("init")
            git("add", ".")
            git(
                "-c",
                "user.name=Test",
                "-c",
                "user.email=test@example.com",
                "commit",
                "-m",
                "base",
            )
            base = git("rev-parse", "HEAD")
            recipe("lib")
            recipe("tool", "requirements:\n  host:\n    - devkit-plan-lib >=1\n")
            options = RenderOptions(
                directory,
                "linux-64",
                (),
                str(root / "variants.yaml"),
                frozenset(),
                "rattler-build",
            )
            report = repository_plan(options, base)
            self.assertTrue(report["valid"])
            self.assertEqual(
                [i["package"] for i in report["selected"]],
                ["devkit-plan-lib", "devkit-plan-tool"],
            )
            # Build the unpublished provider, index it, then build its consumer.
            # The consumer's script proves the host prefix contains that artifact.
            for name, script in [
                (
                    "lib",
                    'mkdir -p "$PREFIX/share/probe"; echo proof > "$PREFIX/share/probe/input"',
                ),
                (
                    "tool",
                    'test "$(cat "$PREFIX/share/probe/input")" = proof; mkdir -p "$PREFIX/share/tool"; echo ok > "$PREFIX/share/tool/result"',
                ),
            ]:
                path = root / "recipes" / name / "recipe.yaml"
                source = path.read_text().replace(
                    "  number: 0", "  number: 0\n  script: |\n    " + script
                )
                path.write_text(source)
            channel = root / "channel"
            (channel / "linux-64").mkdir(parents=True)
            (channel / "noarch").mkdir()
            env = dict(
                os.environ,
                RATTLER_CACHE_DIR=str(root / "cache"),
                XDG_CACHE_HOME=str(root / "xdg"),
            )
            for name in ["lib", "tool"]:
                subprocess.run(
                    ["rattler-index", "fs", str(channel)],
                    check=True,
                    capture_output=True,
                    env=env,
                )
                result = subprocess.run(
                    [
                        "rattler-build",
                        "build",
                        "--recipe",
                        str(root / "recipes" / name / "recipe.yaml"),
                        "--no-config",
                        "--target-platform",
                        "linux-64",
                        "--channel",
                        str(channel),
                        "--output-dir",
                        str(channel),
                    ],
                    text=True,
                    capture_output=True,
                    env=env,
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            # Generated build artifacts must not become inputs in the Git fixture.
            (root / ".gitignore").write_text("channel/\ncache/\nxdg/\n")
            git("add", ".")
            git(
                "-c",
                "user.name=Test",
                "-c",
                "user.email=test@example.com",
                "commit",
                "-m",
                "chain",
            )
            base = git("rev-parse", "HEAD")
            # Documentation in a tracked recipe and an untracked recipe README
            # must not select unchanged outputs or require revision bumps.
            (root / "recipes/lib/README.md").write_text("Design rationale\n")
            git("add", "recipes/lib/README.md")
            (root / "recipes/tool/README.md").write_text("Usage\n")
            self.assertEqual(repository_plan(options, base)["selected"], [])
            (root / "recipes/lib/helper.sh").write_text("echo changed\n")
            # A changed recipe without a bump is rebuilt and compared; the
            # plan is valid and CI verifies the claim that nothing changed.
            report = repository_plan(options, base)
            self.assertTrue(report["valid"])
            self.assertEqual(len(report["selected"]), 2)
            self.assertEqual(
                {i["package"]: i["action"] for i in report["selected"]},
                {"devkit-plan-lib": "verify", "devkit-plan-tool": "verify"},
            )
            from dependency_graph.cli import main

            stdout, stderr = io.StringIO(), io.StringIO()
            with redirect_stdout(stdout), redirect_stderr(stderr):
                status = main(["plan", "--root", directory, "--check", "--json", base])
            self.assertEqual(status, 0)
            self.assertTrue(json.loads(stdout.getvalue())["valid"])
            for name in ["lib", "tool"]:
                path = root / "recipes" / name / "recipe.yaml"
                path.write_text(path.read_text().replace("number: 0", "number: 1"))
            report = repository_plan(options, base)
            self.assertTrue(report["valid"])
            self.assertEqual(
                {i["package"]: i["action"] for i in report["selected"]},
                {"devkit-plan-lib": "publish", "devkit-plan-tool": "publish"},
            )

    def test_ordinary_dependencies_follow_selected_dependencies(self):
        a = output("a")
        b = output("b", requirements={"host": ["a"]})
        c = output("c", requirements={"run": ["b"]})
        d = output("d")
        e = replace(output("e"), bootstrap=True)
        f = output("f", requirements={"build": ["e"]})
        graph = build_graph([a, b, c, d, e, f])
        report = calculate_plan(
            graph, graph, {"recipes/a", "recipes/d", "recipes/f"}, False, ["e"]
        )
        # Bootstrap providers come from the sealed closure channel.
        # c reaches the change only through b's run requirement, so its
        # published archive is tested again instead of being rebuilt.
        self.assertEqual(
            report["ordinary_dependencies"], {"a": [], "b": ["a"], "d": [], "f": []}
        )
        self.assertEqual(report["retest_recipes"], ["c"])
        self.assertEqual(actions(report)["c"], "retest")
        with self.assertRaisesRegex(RenderError, "cycle"):
            ordinary_dependencies(
                build_graph([a, replace(b, requirements={"host": ["a", "c"]}), c]),
                {"a", "b", "c"},
                set(),
            )

    def test_ordinary_dependencies_include_runtime_of_a_published_build_tool(self):
        library = output("library")
        tool = output("tool", requirements={"run": ["library"]})
        consumer = output("consumer", requirements={"build": ["tool"]})
        graph = build_graph([library, tool, consumer])
        self.assertEqual(
            ordinary_dependencies(graph, {"library", "consumer"}, set()),
            {"library": [], "consumer": ["library"]},
        )

    def test_only_the_build_driver_is_a_global_script_input(self):
        with tempfile.TemporaryDirectory() as directory:
            tool = Path(directory, "recipes", "tool")
            tool.mkdir(parents=True)
            (tool / "recipe.yaml").write_text("name: tool\n")
            cases = {
                "scripts/build-package.sh": (set(), True),
                "scripts/build-in-namespace.sh": (set(), True),
                "scripts/normalize-timestamps.py": (set(), True),
                ".github/workflows/packages.yml": (set(), False),
                "scripts/closure.sh": (set(), False),
                "scripts/ordinary.sh": (set(), False),
                "scripts/check-result.sh": (set(), False),
                "recipes/tool/build.sh": ({"recipes/tool"}, False),
                "recipes/tool/README.md": (set(), False),
                "docs/guide.md": (set(), False),
            }
            for path, expected in cases.items():
                with self.subTest(path=path):
                    self.assertEqual(classify_changes(directory, [path]), expected)
            self.assertEqual(
                classify_changes(directory, ["recipes/packaging/recipe.yaml"]),
                ({"recipes/packaging"}, False),
            )

    def test_global_change_checks_every_package(self):
        a = output("a")
        b = output("b")
        graph = build_graph([a, b])
        report = calculate_plan(graph, graph, set(), True, [])
        self.assertEqual(len(report["selected"]), 2)
        self.assertTrue(report["valid"])
        self.assertEqual(report["ordinary_recipes"], ["a", "b"])

    def test_bootstrap_selected_through_consumer_expands_generation(self):
        a = output("a")
        b = replace(output("b", requirements={"build": ["a"]}), bootstrap=True)
        c = replace(output("c"), bootstrap=True)
        d = output("d", requirements={"run": ["c"]})
        graph = build_graph([a, b, c, d])
        from dependency_graph.graph import reverse_closure

        selected, _ = reverse_closure(graph, {"a"}, {"b", "c"})
        self.assertEqual(selected, {"a", "b", "c", "d"})
        with self.assertRaisesRegex(ValueError, "bootstrap generation cannot depend"):
            calculate_plan(graph, graph, {"recipes/a"}, False, ["b", "c"])
