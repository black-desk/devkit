"""Exercise stage handoffs and CI failure/skip behavior without compiling packages."""

import datetime
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "channel_artifact", ROOT / "scripts/channel-artifact.py"
)
ARTIFACT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ARTIFACT)


class ArtifactTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "seed-packages.tsv").write_text("fixed seed\n")
        self.plan = self.root / "plan.json"
        self.plan.write_text(
            json.dumps(
                {
                    "head_sha": "abc",
                    "valid": True,
                    "selected": [{"recipe": "recipes/compiler", "bootstrap": True}],
                    "bootstrap_required": True,
                    "ordinary_recipes": [],
                    "ordinary_levels": [],
                }
            )
        )
        self.addCleanup(patch.stopall)
        patch.object(ARTIFACT, "ROOT", self.root).start()
        patch.object(ARTIFACT, "head", return_value="abc").start()
        patch.object(
            ARTIFACT,
            "bootstrap_digest",
            side_effect=lambda: ARTIFACT.digest(self.root / "seed-packages.tsv"),
        ).start()
        self.channel = self.root / "dirty"
        self.make_channel(self.channel)
        ARTIFACT.seal(self.channel, "dirty", self.plan, [])

    def make_channel(self, path):
        for subdir in ("linux-64", "noarch"):
            (path / subdir).mkdir(parents=True)
            (path / subdir / "repodata.json").write_text("{}")
        (path / "linux-64/pkg.conda").write_bytes(b"package")
        (path / "stage-packages.txt").write_text("linux-64/pkg.conda\n")

    def test_portable_channel_and_parent_handoff(self):
        moved = self.root / "another-runner" / "dirty"
        moved.parent.mkdir()
        shutil.move(self.channel, moved)
        ARTIFACT.verify(moved, "dirty", self.plan)
        result = self.root / "result"
        self.make_channel(result)
        ARTIFACT.seal(result, "result", self.plan, [("dirty", moved)])
        state = ARTIFACT.verify(result, "result", self.plan)
        self.assertEqual(
            state["inputs"],
            {"dirty": ARTIFACT.digest(moved / "stage-state.json")},
        )
        self.assertNotIn(str(self.root), (result / "stage-state.json").read_text())

    def test_rejects_tampered_missing_and_extra_files(self):
        package = self.channel / "linux-64/pkg.conda"
        for mutate, restore in (
            (
                lambda: package.write_bytes(b"tampered"),
                lambda: package.write_bytes(b"package"),
            ),
            (package.unlink, lambda: package.write_bytes(b"package")),
            (
                lambda: (self.channel / "noarch/extra.conda").touch(),
                lambda: (self.channel / "noarch/extra.conda").unlink(),
            ),
            (
                lambda: (self.channel / "noarch/repodata.json").write_text(
                    '{"changed": true}'
                ),
                lambda: (self.channel / "noarch/repodata.json").write_text("{}"),
            ),
        ):
            mutate()
            with self.assertRaises(ValueError):
                ARTIFACT.verify(self.channel, "dirty", self.plan)
            restore()
        ARTIFACT.verify(self.channel, "dirty", self.plan)

    def test_bootstrap_reuse_across_commits_and_plans_requires_same_inputs(
        self,
    ):
        with self.assertRaises(ValueError):
            ARTIFACT.verify(self.channel, "selfhost", self.plan)
        original = json.loads(self.plan.read_text())
        with patch.object(ARTIFACT, "head", return_value="different"):
            # The current plan must still match the current checkout.
            with self.assertRaises(ValueError):
                ARTIFACT.verify(self.channel, "dirty", self.plan)
            self.plan.write_text(json.dumps({**original, "head_sha": "different"}))
            ARTIFACT.verify(self.channel, "dirty", self.plan)
        self.plan.write_text(json.dumps(original) + "\n")
        ARTIFACT.verify(self.channel, "dirty", self.plan)
        with patch.object(ARTIFACT, "bootstrap_digest", return_value="changed-inputs"):
            with self.assertRaisesRegex(ValueError, "bootstrap input"):
                ARTIFACT.verify(self.channel, "dirty", self.plan)
        (self.root / "seed-packages.tsv").write_text("different seed\n")
        with self.assertRaises(ValueError):
            ARTIFACT.verify(self.channel, "dirty", self.plan)

    def test_ordinary_is_still_bound_to_current_commit_and_plan(self):
        recipe = self.root / "recipes/first"
        recipe.mkdir(parents=True)
        (recipe / "recipe.yaml").touch()
        report = json.loads(self.plan.read_text())
        report.update(
            bootstrap_required=False,
            ordinary_recipes=["first"],
            ordinary_levels=[["first"]],
            selected=[{"recipe": "recipes/first", "bootstrap": False}],
        )
        self.plan.write_text(json.dumps(report))
        ARTIFACT.seal(self.channel, "ordinary", self.plan, [])
        ARTIFACT.verify(self.channel, "ordinary", self.plan)
        self.plan.write_text(self.plan.read_text() + "\n")
        with self.assertRaisesRegex(ValueError, "commit/plan"):
            ARTIFACT.verify(self.channel, "ordinary", self.plan)
        report["head_sha"] = "new"
        self.plan.write_text(json.dumps(report))
        with patch.object(ARTIFACT, "head", return_value="new"):
            with self.assertRaisesRegex(ValueError, "commit/plan"):
                ARTIFACT.verify(self.channel, "ordinary", self.plan)

    def test_levels_may_be_ordered_differently_from_the_schedule(self):
        recipe = self.root / "recipes/first"
        recipe.mkdir(parents=True)
        (recipe / "recipe.yaml").touch()
        (recipe.parent / "second").mkdir()
        (recipe.parent / "second/recipe.yaml").touch()
        report = json.loads(self.plan.read_text())
        report.update(
            bootstrap_required=False,
            # Levels are sorted per level; the serial schedule need not be.
            ordinary_recipes=["first", "second"],
            ordinary_levels=[["second"], ["first"]],
            selected=[
                {"recipe": "recipes/first", "bootstrap": False},
                {"recipe": "recipes/second", "bootstrap": False},
            ],
        )
        self.plan.write_text(json.dumps(report))
        ARTIFACT.seal(self.channel, "ordinary", self.plan, [])
        ARTIFACT.verify(self.channel, "ordinary", self.plan)
        # A recipe listed twice is not a partition.
        report["ordinary_levels"] = [["first", "first"], ["second"]]
        self.plan.write_text(json.dumps(report))
        with self.assertRaisesRegex(ValueError, "partition"):
            ARTIFACT.validate_plan(self.plan)

    def test_rejects_missing_parents_and_escaping_manifest(self):
        with self.assertRaises(ValueError):
            ARTIFACT.seal(self.channel, "selfhost", self.plan, [])
        (self.channel / "stage-packages.txt").write_text("../outside.conda\n")
        with self.assertRaises(ValueError):
            ARTIFACT.seal(self.channel, "dirty", self.plan, [])

    def test_failed_merge_preserves_destination(self):
        destination = self.root / "destination"
        destination.mkdir()
        sentinel = destination / "keep"
        sentinel.touch()
        (self.channel / "linux-64/pkg.conda").unlink()
        with self.assertRaises(ValueError):
            ARTIFACT.merge(destination, self.plan, [("dirty", self.channel)])
        self.assertTrue(sentinel.exists())

    def test_publication_skips_archives_the_ordinary_stage_took(self):
        plan = json.loads(self.plan.read_text())
        plan["selected"] = [
            {"recipe": "recipes/compiler", "bootstrap": True},
            {"recipe": "recipes/built", "bootstrap": False},
        ]
        plan["bootstrap_required"] = True
        plan["ordinary_recipes"] = ["built"]
        plan["retest_recipes"] = []
        plan["ordinary_levels"] = [["built"]]
        self.plan.write_text(json.dumps(plan))
        (self.root / "recipes/built").mkdir(parents=True)
        (self.root / "recipes/built/recipe.yaml").write_text("name: built\n")
        result = self.root / "result"
        self.make_channel(result)
        ARTIFACT.seal(result, "result", self.plan, [("dirty", self.channel)])
        selfhost = self.root / "selfhost"
        self.make_channel(selfhost)
        ARTIFACT.seal(selfhost, "selfhost", self.plan, [("result", result)])
        ordinary = self.root / "ordinary"
        self.make_channel(ordinary)
        (ordinary / "linux-64/pkg.conda").unlink()
        for name in ("built-1.0-h1_0.conda", "taken-1.0-h1_0.conda"):
            (ordinary / "linux-64" / name).write_bytes(name.encode())
        (ordinary / "stage-packages.txt").write_text("linux-64/built-1.0-h1_0.conda\n")
        (ordinary / "taken-packages.txt").write_text("linux-64/taken-1.0-h1_0.conda\n")
        ARTIFACT.seal(ordinary, "ordinary", self.plan, [("selfhost", selfhost)])
        with patch.object(ARTIFACT.subprocess, "run"):
            ARTIFACT.merge(
                self.root / "publication",
                self.plan,
                [("selfhost", selfhost), ("ordinary", ordinary)],
            )
        published = sorted(
            p.name for p in (self.root / "publication/linux-64").glob("*.conda")
        )
        self.assertEqual(published, ["built-1.0-h1_0.conda", "pkg.conda"])

    def test_publication_rejects_mixed_selfhost_attempts(self):
        recipe = self.root / "recipes/first"
        recipe.mkdir(parents=True)
        (recipe / "recipe.yaml").touch()
        report = json.loads(self.plan.read_text())
        report["selected"].append({"recipe": "recipes/first", "bootstrap": False})
        report["ordinary_recipes"] = ["first"]
        report["ordinary_levels"] = [["first"]]
        self.plan.write_text(json.dumps(report))
        ARTIFACT.seal(self.channel, "dirty", self.plan, [])
        result = self.root / "result"
        self.make_channel(result)
        ARTIFACT.seal(result, "result", self.plan, [("dirty", self.channel)])
        selfhost = self.root / "selfhost"
        self.make_channel(selfhost)
        ARTIFACT.seal(selfhost, "selfhost", self.plan, [("result", result)])
        ordinary = self.root / "ordinary"
        self.make_channel(ordinary)
        (ordinary / "linux-64/pkg.conda").rename(ordinary / "linux-64/first.conda")
        (ordinary / "stage-packages.txt").write_text("linux-64/first.conda\n")
        ARTIFACT.seal(ordinary, "ordinary", self.plan, [("selfhost", selfhost)])
        # Each artifact is valid, but ordinary was built from a different attempt.
        (selfhost / "linux-64/pkg.conda").write_bytes(b"new build")
        ARTIFACT.seal(selfhost, "selfhost", self.plan, [("result", result)])
        with self.assertRaisesRegex(ValueError, "different stage attempts"):
            ARTIFACT.merge(
                self.root / "publication",
                self.plan,
                [("selfhost", selfhost), ("ordinary", ordinary)],
            )

    def adopt_fixture(self):
        """Channels of a pull request run for this plan's selection."""
        self.plan.write_text(
            json.dumps(
                {
                    "head_sha": "abc",
                    "valid": True,
                    "selected": [
                        {
                            "package": "compiler",
                            "version": "1.0",
                            "build_string": "h1_0",
                            "recipe": "recipes/compiler",
                            "bootstrap": True,
                        },
                        {
                            "package": "tool",
                            "version": "2.0",
                            "build_string": "h2_3",
                            "recipe": "recipes/tool",
                            "bootstrap": False,
                        },
                    ],
                    "bootstrap_required": True,
                    "ordinary_recipes": ["tool"],
                    "ordinary_levels": [["tool"]],
                }
            )
        )
        (self.root / "recipes/tool").mkdir(parents=True)
        (self.root / "recipes/tool/recipe.yaml").write_text("name: tool\n")
        result = self.root / "pr-result"
        self.make_channel(result)
        ARTIFACT.seal(result, "result", self.plan, [("dirty", self.channel)])
        self.channels = self.root / "pr-channels"
        for stage, directory, archives, inputs in (
            (
                "selfhost",
                "result-rebuild",
                ["compiler-1.0-h1_0.conda"],
                [("result", result)],
            ),
            (
                "ordinary",
                "ordinary",
                ["tool-2.0-h2_3.conda"],
                [("selfhost", self.channels / "result-rebuild")],
            ),
        ):
            channel = self.channels / directory
            self.make_channel(channel)
            (channel / "linux-64/pkg.conda").unlink()
            (channel / "stage-packages.txt").write_text(
                "".join(f"linux-64/{name}\n" for name in archives)
            )
            for name in archives:
                (channel / "linux-64" / name).write_bytes(name.encode())
            ARTIFACT.seal(channel, stage, self.plan, inputs)
        return self.pack()

    def pack(self):
        adopt = self.root / "adopt"
        shutil.rmtree(adopt, ignore_errors=True)
        adopt.mkdir()
        for stage, directory in (
            ("selfhost", "result-rebuild"),
            ("ordinary", "ordinary"),
        ):
            subprocess.run(
                [
                    "tar",
                    "--create",
                    "--gzip",
                    "--file",
                    str(adopt / f"{stage}-channel.tar.gz"),
                    "--directory",
                    str(self.channels),
                    directory,
                ],
                check=True,
            )
        return adopt

    def test_adopt_binds_the_pull_request_channels_to_this_commit_and_plan(self):
        # The pull request head is another commit with the same tree; the
        # caller has established that, and the bootstrap digest confirms it.
        adopt = self.adopt_fixture()
        output = self.root / "output"
        self.assertEqual(
            ARTIFACT.adopt(adopt, self.plan, output), ["ordinary", "selfhost"]
        )
        for stage in ("selfhost", "ordinary"):
            self.assertTrue((output / f"{stage}-channel.tar.gz").is_file())
        for stage, directory in (
            ("selfhost", "result-rebuild"),
            ("ordinary", "ordinary"),
        ):
            ARTIFACT.verify(self.root / "channels" / directory, stage, self.plan)
        state = json.loads(
            (self.root / "channels/ordinary/stage-state.json").read_text()
        )
        self.assertEqual(state["head_sha"], "abc")
        self.assertEqual(state["plan_sha256"], ARTIFACT.digest(self.plan))
        # The publication merge accepts the adopted channels unchanged.
        with patch.object(ARTIFACT.subprocess, "run") as index:
            ARTIFACT.merge(
                self.root / "result",
                self.plan,
                [
                    ("selfhost", self.root / "channels/result-rebuild"),
                    ("ordinary", self.root / "channels/ordinary"),
                ],
            )
        self.assertEqual(index.call_count, 2)

    def test_adopt_rejects_anything_but_exactly_the_plan(self):
        # An archive the plan does not select would be published by the merge.
        self.adopt_fixture()
        ordinary = self.channels / "ordinary"
        (ordinary / "stage-packages.txt").write_text(
            (ordinary / "stage-packages.txt").read_text()
            + "linux-64/extra-2.0-h2_3.conda\n"
        )
        (ordinary / "linux-64/extra-2.0-h2_3.conda").write_bytes(b"x")
        ARTIFACT.seal(
            ordinary,
            "ordinary",
            self.plan,
            [("selfhost", self.channels / "result-rebuild")],
        )
        with self.assertRaisesRegex(ValueError, "unexpected"):
            ARTIFACT.adopt(self.pack(), self.plan, self.root / "output")
        shutil.rmtree(self.root / "channels")

        # A selected archive that is missing is the same rejection.
        (ordinary / "stage-packages.txt").write_text("linux-64/extra-2.0-h2_3.conda\n")
        (ordinary / "linux-64/tool-2.0-h2_3.conda").rename(
            ordinary / "linux-64/extra-2.0-h2_3.conda"
        )
        ARTIFACT.seal(
            ordinary,
            "ordinary",
            self.plan,
            [("selfhost", self.channels / "result-rebuild")],
        )
        with self.assertRaisesRegex(ValueError, "missing"):
            ARTIFACT.adopt(self.pack(), self.plan, self.root / "output")
        shutil.rmtree(self.root / "channels")

        # A file that differs from its seal is corruption, not a selection.
        (ordinary / "linux-64/extra-2.0-h2_3.conda").rename(
            ordinary / "linux-64/tool-2.0-h2_3.conda"
        )
        (ordinary / "stage-packages.txt").write_text("linux-64/tool-2.0-h2_3.conda\n")
        ARTIFACT.seal(
            ordinary,
            "ordinary",
            self.plan,
            [("selfhost", self.channels / "result-rebuild")],
        )
        (ordinary / "linux-64/tool-2.0-h2_3.conda").write_bytes(b"tampered")
        with self.assertRaisesRegex(ValueError, "corrupted"):
            ARTIFACT.adopt(self.pack(), self.plan, self.root / "output")


class PipelineTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "scripts").mkdir()
        for name in (
            "bootstrap.sh",
            "build-ordinary.sh",
            "affected-plan.sh",
            "channel-artifact.py",
            "bootstrap-fingerprint.py",
            "clean-build-outputs.py",
            "normalize-timestamps.py",
            "stage-state.py",
            "fetch-stage-work.py",
            "build-package.sh",
            "build-in-namespace.sh",
            "ordinary.sh",
            "test-bootstrap-stage.sh",
        ):
            shutil.copy2(ROOT / "scripts" / name, self.root / "scripts" / name)
        # The fingerprint tool is faked: its decisions come from the environment.
        (self.root / "scripts" / "dependency-graph").mkdir()
        self.write_script(
            self.root / "scripts" / "dependency-graph" / "graph",
            """#!/usr/bin/env bash
# The real tool renders and fingerprints; the fixture decides from the environment.
exec python3 - "$@" <<'PY'
import json, os, shutil, sys
from pathlib import Path
args = sys.argv[1:]
with open(os.environ['PIPELINE_LOG'], 'a') as stream:
    stream.write(json.dumps({'tool': 'graph', 'args': args}) + '\\n')
sub = args[1] if args[0] == 'fingerprints' else args[0]
if sub == 'decide':
    destination = Path(args[args.index('--destination') + 1])
    skip = os.environ.get('PIPELINE_SKIP_DIR')
    archives = []
    if skip:
        recipe = Path(args[args.index('--recipe-dir') + 1]).name
        for archive in sorted(Path(skip).glob(recipe + '-*.conda')):
            target = destination / 'linux-64' / archive.name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(archive, target)
            archives.append(str(target))
    print(json.dumps({'decision': 'skip' if archives else 'build', 'archives': archives,
                      'reason': 'fixture'}))
elif sub == 'sidecar':
    pass
elif sub == 'fetch-published':
    name = args[args.index('--name') + 1]
    source = Path(os.environ.get('PIPELINE_PUBLISHED_DIR', '/nonexistent')) / (name + '.conda')
    if not source.is_file():
        sys.exit(3)
    destination = Path(args[args.index('--destination') + 1]) / 'linux-64'
    destination.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, destination / 'published.conda')
    print(destination / 'published.conda')
elif sub == 'compare':
    equal = os.environ.get('PIPELINE_COMPARE_EQUAL', 'true') == 'true'
    print(json.dumps({'equal': equal, 'differences': [] if equal else [{'path': 'bin/x'}]}))
PY
""",
        )
        (self.root / "bootstrap-order.json").write_text('["llvm-libgcc", "cmake"]')
        (self.root / "seed-packages.tsv").write_text("fixed seed")
        for name in ("llvm-libgcc", "cmake", "first", "second"):
            path = self.root / "recipes" / name
            path.mkdir(parents=True)
            (path / "recipe.yaml").touch()
        (self.root / "variants").mkdir()
        for stage in ("dirty", "result"):
            (self.root / "variants" / f"{stage}.yaml").write_text(stage)
        for name in ("pixi.toml", "pixi.lock"):
            (self.root / name).write_text("locked tools")
        self.log = self.root / "calls.jsonl"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = {
            **os.environ,
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "PIPELINE_LOG": str(self.log),
            "PIPELINE_ROOT": str(self.root),
        }
        self.write_script(
            self.bin / "rattler-build",
            """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args=sys.argv[1:]
with open(os.environ['PIPELINE_LOG'],'a') as stream:
 stream.write(json.dumps({'tool':'rattler-build','args':args,'tests':os.environ.get('DEVKIT_RUN_TESTS')})+'\\n')
if args[0]=='test':
 sys.exit(int(os.environ.get('FAIL_PACKAGE_TEST','0')))
recipe=Path(args[args.index('--recipe')+1]).parent.name
if args[0]=='build' and os.environ.get('FAIL_BUILD')==recipe:
 sys.exit(1)
output=Path(args[args.index('--output-dir')+1])/'linux-64'
output.mkdir(parents=True,exist_ok=True)
filename = recipe + '.conda'
if recipe in ('first', 'second'):
 plan = json.loads(Path(os.environ['PLAN_FILE']).read_text())
 item = next(item for item in plan['selected'] if item['recipe'] == 'recipes/' + recipe)
 filename = f"{recipe}-{item['version']}-{item['build_string']}.conda"
(output / filename).write_text(recipe)
""",
        )
        self.write_script(
            self.bin / "rattler-index",
            """#!/usr/bin/env python3
import sys
from pathlib import Path
args=sys.argv[1:]
root=Path(args[1]); subdir=args[args.index('--target-platform')+1]
(root/subdir).mkdir(parents=True,exist_ok=True)
(root/subdir/'repodata.json').write_text('{}')
""",
        )
        for name in ("mamba", "curl"):
            self.write_script(self.bin / name, "#!/bin/sh\nprintf '%s\\n' '{}'\n")
        self.write_script(
            self.root / "scripts/fetch-seed.sh",
            """#!/bin/sh
mkdir -p "$PIPELINE_ROOT/channels/seed/noarch"
printf tzdata > "$PIPELINE_ROOT/channels/seed/noarch/tzdata-test.conda"
""",
        )
        for name in ("check-seed.sh", "check-result.sh"):
            self.write_script(
                self.root / "scripts" / name,
                """#!/bin/bash
python3 - "$0" "$@" <<'PY'
import json,os,sys
with open(os.environ['PIPELINE_LOG'],'a') as stream:
 stream.write(json.dumps({'tool':os.path.basename(sys.argv[1]),'args':sys.argv[2:]})+'\\n')
PY
""",
            )
        self.run_cmd(["git", "init", "-q"])
        self.run_cmd(["git", "add", "."])
        self.run_cmd(
            [
                "git",
                "-c",
                "user.name=Pipeline Test",
                "-c",
                "user.email=test@example.invalid",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-qm",
                "fixture",
            ]
        )
        self.head = self.run_cmd(["git", "rev-parse", "HEAD"]).stdout.strip()
        self.plan = self.root / "plan.json"
        self.env["PLAN_FILE"] = str(self.plan)
        self.set_plan(True, [])

    def write_script(self, path, text):
        path.write_text(text)
        path.chmod(0o755)

    def run_cmd(self, args, check=True, extra=None):
        return subprocess.run(
            args,
            cwd=self.root,
            env={**self.env, **(extra or {})},
            check=check,
            text=True,
            capture_output=True,
        )

    def set_plan(
        self,
        bootstrap,
        ordinary,
        levels=None,
        fields=None,
        retest=None,
        retest_fields=None,
    ):
        selected = [{"bootstrap": True, "recipe": "recipes/cmake"}] if bootstrap else []
        selected += [
            {
                "bootstrap": False,
                "recipe": "recipes/" + r,
                "package": r,
                "version": "1.0",
                "build_number": 0,
                "build_string": "h0_0",
                "action": "publish",
                **(fields or {}).get(r, {}),
            }
            for r in ordinary
        ]
        selected += [
            {"bootstrap": False, "recipe": "recipes/" + r, **field}
            for r, field in (retest_fields or {}).items()
        ]
        self.plan.write_text(
            json.dumps(
                {
                    "head_sha": self.head,
                    "valid": True,
                    "bootstrap_required": bootstrap,
                    "ordinary_recipes": ordinary,
                    "retest_recipes": retest or [],
                    # Fixture plans are flat unless a test asks for levels.
                    "ordinary_levels": (
                        [ordinary] if (levels is None and ordinary) else (levels or [])
                    ),
                    "selected": selected,
                }
            )
        )

    def stage(self, name, check=True, extra=None):
        return self.run_cmd(
            ["bash", "scripts/bootstrap.sh", name], check=check, extra=extra
        )

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def test_stage_inputs_tests_and_immutable_selfhost(self):
        self.stage("dirty")
        # Result must work on a fresh runner with only the transferred dirty channel.
        shutil.rmtree(self.root / "channels/seed")
        self.stage("result")
        shutil.rmtree(self.root / "channels/dirty")
        self.stage("selfhost")
        artifact = self.root / "channels/result-rebuild/stage-state.json"
        before = artifact.read_bytes()
        self.stage("test")
        self.assertEqual(artifact.read_bytes(), before)
        builds = [
            c
            for c in self.calls()
            if c["tool"] == "rattler-build" and c["args"][0] == "build"
        ]
        self.assertEqual([c["tests"] for c in builds], ["0", "0", "0", "0", "1", "1"])
        for i, call in enumerate(builds):
            args = call["args"]
            channels = [args[j + 1] for j, a in enumerate(args) if a == "--channel"]
            expected = (
                ["dirty", "seed"] if i < 2 else ["dirty"] if i < 4 else ["result"]
            )
            self.assertEqual(
                channels, [str(self.root / "channels" / p) for p in expected]
            )
            self.assertEqual(args[args.index("--test") + 1], "skip")
        package_tests = [
            c
            for c in self.calls()
            if c["tool"] == "rattler-build" and c["args"][0] == "test"
        ]
        self.assertEqual(len(package_tests), 2)
        self.assertTrue(
            all(
                "result-rebuild" in c["args"][c["args"].index("--channel") + 1]
                for c in package_tests
            )
        )

    def test_bad_input_stops_before_clearing_output(self):
        self.stage("dirty")
        output = self.root / "channels/result"
        output.mkdir()
        sentinel = output / "keep"
        sentinel.touch()
        (self.root / "channels/dirty/linux-64/cmake.conda").write_text("corrupt")
        before = len(self.calls())
        self.assertNotEqual(self.stage("result", check=False).returncode, 0)
        self.assertEqual(len(self.calls()), before)
        self.assertTrue(sentinel.exists())

    def test_retry_only_clears_its_own_stage(self):
        self.stage("dirty")
        sibling = self.root / "channels/result"
        sibling.mkdir()
        sentinel = sibling / "keep"
        sentinel.touch()
        self.stage("dirty")
        self.assertTrue(sentinel.exists())

    def builds(self):
        return [
            Path(c["args"][c["args"].index("--recipe") + 1]).parent.name
            for c in self.calls()
            if c["tool"] == "rattler-build" and c["args"][0] == "build"
        ]

    def state(self, channel):
        return json.loads(
            (
                self.root / ".build-output/stage-work" / channel / "state.json"
            ).read_text()
        )

    def test_stage_records_done_recipes_and_durations(self):
        result = self.stage("dirty")
        state = self.state("dirty")
        self.assertEqual(state["stage"], "dirty")
        self.assertEqual(state["head_sha"], self.head)
        self.assertEqual(state["plan_sha256"], ARTIFACT.digest(self.plan))
        self.assertEqual(
            [e["status"] for e in state["recipes"].values()], ["done", "done"]
        )
        for recipe, entry in state["recipes"].items():
            (archive,) = entry["archives"]
            self.assertIsInstance(entry["seconds"], float)
            self.assertEqual(archive["path"], f"linux-64/{recipe}.conda")
            self.assertEqual(archive["size"], len(recipe))
            published = self.root / "channels/dirty" / archive["path"]
            self.assertEqual(archive["sha256"], ARTIFACT.digest(published))
        self.assertEqual(
            (self.root / "channels/dirty/stage-packages.txt").read_text(),
            "linux-64/llvm-libgcc.conda\nlinux-64/cmake.conda\n",
        )
        self.assertIn("| cmake | done | ", result.stdout)
        # The driver state stays out of the sealed channel.
        self.assertFalse((self.root / "channels/dirty/state.json").exists())

    def test_failed_recipe_is_rebuilt_and_done_recipes_skipped_on_resume(self):
        failed = self.stage("dirty", check=False, extra={"FAIL_BUILD": "cmake"})
        self.assertEqual(failed.returncode, 1)
        state = self.state("dirty")
        self.assertEqual(state["recipes"]["llvm-libgcc"]["status"], "done")
        self.assertEqual(state["recipes"]["cmake"]["status"], "failed")
        self.assertEqual(len(self.builds()), 2)

        resumed = self.run_cmd(["bash", "scripts/bootstrap.sh", "dirty", "--resume"])
        self.assertEqual(self.builds()[2:], ["cmake"])
        self.assertIn("Skip llvm-libgcc", resumed.stdout)
        state = self.state("dirty")
        self.assertEqual(state["recipes"]["cmake"]["attempts"], 2)
        self.assertEqual(state["recipes"]["cmake"]["status"], "done")
        self.assertEqual(
            sorted(p.name for p in (self.root / "channels/dirty/linux-64").iterdir()),
            ["cmake.conda", "llvm-libgcc.conda", "repodata.json"],
        )
        self.assertTrue((self.root / "channels/dirty/stage-state.json").is_file())

    def test_resume_rejects_foreign_state_and_damaged_channel(self):
        self.stage("dirty")
        before = len(self.builds())
        self.plan.write_text(self.plan.read_text() + "\n")
        foreign = self.run_cmd(
            ["bash", "scripts/bootstrap.sh", "dirty", "--resume"], check=False
        )
        self.assertEqual(foreign.returncode, 1)
        self.assertIn("plan_sha256", foreign.stderr)
        self.assertEqual(len(self.builds()), before)

        # The same state with a changed archive is not trusted either.
        state_file = self.root / ".build-output/stage-work/dirty/state.json"
        saved = state_file.read_bytes()
        self.set_plan(True, [])
        (self.root / "channels/dirty/linux-64/cmake.conda").write_text("tampered")
        damaged = self.run_cmd(
            ["bash", "scripts/bootstrap.sh", "dirty", "--resume"], check=False
        )
        self.assertEqual(damaged.returncode, 1)
        self.assertIn("missing or changed", damaged.stderr)
        self.assertEqual(len(self.builds()), before)
        self.assertEqual(state_file.read_bytes(), saved)
        for stage in ("all", "test"):
            rejected = self.run_cmd(
                ["bash", "scripts/bootstrap.sh", stage, "--resume"], check=False
            )
            self.assertEqual(rejected.returncode, 2)

    def state_tool(self, *args):
        return self.run_cmd(
            [sys.executable, "scripts/stage-state.py", *args], check=False
        )

    def test_deadline_stops_before_a_recipe_with_exit_75(self):
        estimates = self.root / "estimates.json"
        estimates.write_text(
            json.dumps(
                {
                    "schema": 1,
                    "margin": 1.5,
                    "default_minutes": {"dirty": 20},
                    "recipes": {"dirty": {"llvm-libgcc": 1, "cmake": 100}},
                }
            )
        )
        env = {"BOOTSTRAP_ESTIMATES": str(estimates)}
        deadline = self.datetime_arg

        # The deadline has passed: even the first recipe exceeds it.
        stopped = self.run_cmd(
            [
                "bash",
                "scripts/bootstrap.sh",
                "dirty",
                "--deadline",
                deadline(datetime.timedelta()),
            ],
            check=False,
            extra=env,
        )
        self.assertEqual(stopped.returncode, 75)
        self.assertEqual(self.builds(), [])
        self.assertIn("incomplete: llvm-libgcc would not finish", stopped.stdout)

        # Twenty minutes are left: llvm-libgcc (1 minute) fits, cmake (100
        # minutes) is not started.
        limited = self.run_cmd(
            [
                "bash",
                "scripts/bootstrap.sh",
                "dirty",
                "--deadline",
                deadline(datetime.timedelta(minutes=20)),
            ],
            check=False,
            extra=env,
        )
        self.assertEqual(limited.returncode, 75)
        self.assertEqual(self.builds(), ["llvm-libgcc"])
        state = self.state("dirty")
        self.assertEqual(state["recipes"]["llvm-libgcc"]["status"], "done")
        self.assertEqual(state["recipes"]["cmake"]["status"], "pending")

        # The reserved estimate is the recorded duration of the last attempt.
        recorded = self.state_tool(
            "estimate", "--estimates", str(estimates), "--stage", "dirty", "cmake"
        )
        self.assertEqual(recorded.stdout.strip(), "9000")

        # Without a deadline the resumed stage finishes and seals the channel.
        done = self.run_cmd(["bash", "scripts/bootstrap.sh", "dirty", "--resume"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertTrue((self.root / "channels/dirty/stage-state.json").is_file())
        for stage_name in ("all", "test"):
            rejected = self.run_cmd(
                ["bash", "scripts/bootstrap.sh", stage_name, "--deadline", "now"],
                check=False,
            )
            self.assertEqual(rejected.returncode, 2)
        broken = self.run_cmd(
            ["bash", "scripts/bootstrap.sh", "dirty", "--deadline", "never"],
            check=False,
        )
        self.assertEqual(broken.returncode, 2)

    @staticmethod
    def datetime_arg(delta):
        moment = datetime.datetime.now(datetime.timezone.utc) + delta
        return moment.strftime("%Y-%m-%dT%H:%M:%SZ")

    def test_stage_work_pack_and_unpack_round_trip(self):
        self.stage("dirty")
        work = self.root / ".build-output/stage-work/dirty"
        channel = self.root / "channels/dirty"
        tarball = self.root / "work.tar.gz"
        packed = self.state_tool(
            "pack", "--work", work, "--channel-dir", channel, "--output", tarball
        )
        self.assertEqual(packed.returncode, 0, packed.stderr)
        names = subprocess.check_output(
            ["tar", "--list", "--gzip", "--file", str(tarball)], text=True
        ).splitlines()
        self.assertEqual(
            names,
            [
                "state.json",
                "channel/linux-64/cmake.conda",
                "channel/linux-64/llvm-libgcc.conda",
                "channel/linux-64/repodata.json",
                "channel/noarch/repodata.json",
                "channel/noarch/tzdata-test.conda",
                "channel/stage-packages.txt",
                "channel/stage-state.json",
            ],
        )

        # Unpacking never merges into an existing stage.
        refused = self.state_tool(
            "unpack",
            "--tarball",
            tarball,
            "--state-dir",
            work,
            "--channel-dir",
            channel,
        )
        self.assertEqual(refused.returncode, 1)

        moved_state = self.root / "elsewhere/state"
        moved_channel = self.root / "elsewhere/channels/dirty"
        # The repository tracks a .gitkeep in every channel directory.
        moved_channel.mkdir(parents=True)
        (moved_channel / ".gitkeep").touch()
        restored = self.state_tool(
            "unpack",
            "--tarball",
            tarball,
            "--state-dir",
            moved_state,
            "--channel-dir",
            moved_channel,
        )
        self.assertEqual(restored.returncode, 0, restored.stderr)
        self.assertEqual(
            (moved_state / "state.json").read_bytes(),
            (work / "state.json").read_bytes(),
        )
        self.assertEqual((moved_channel / "linux-64/cmake.conda").read_text(), "cmake")

    def test_fetch_stage_work_picks_the_nearest_earlier_artifact(self):
        self.stage("dirty")
        work = self.root / ".build-output/stage-work/dirty"
        tarball = self.root / "dirty-work-1-2.tar.gz"
        self.state_tool(
            "pack",
            "--work",
            work,
            "--channel-dir",
            self.root / "channels/dirty",
            "--output",
            tarball,
        )
        shutil.move(str(work), str(self.root / "saved-state"))
        shutil.move(str(self.root / "channels/dirty"), str(self.root / "saved-channel"))
        spec = self.root / "gh.json"
        # Slot 3 of attempt 1 may use attempt 1 slot 2, but not the later
        # attempt 2, the expired artifact or the name of another stage.
        spec.write_text(
            json.dumps(
                {
                    "pages": [
                        {
                            "artifacts": [
                                {"name": "dirty-work-1-1", "expired": True},
                                {"name": "dirty-work-1-3", "expired": False},
                                {"name": "dirty-work-2-1", "expired": False},
                                {"name": "result-work-1-2", "expired": False},
                                {"name": "dirty-work-1-2", "expired": False},
                            ]
                        }
                    ],
                    "download": {"dirty-work-1-2": str(tarball)},
                }
            )
        )
        self.write_script(
            self.bin / "gh",
            """#!/usr/bin/env python3
import json, os, shutil, sys
from pathlib import Path
args = sys.argv[1:]
spec = json.loads(Path(os.environ["FAKE_GH_SPEC"]).read_text())
with open(os.environ["PIPELINE_LOG"], "a") as stream:
    stream.write(json.dumps({"tool": "gh", "args": args}) + "\\n")
if args[0] == "api":
    page = int(args[-1].rsplit("page=", 1)[1])
    pages = spec["pages"]
    print(json.dumps(pages[page - 1] if page <= len(pages) else {"artifacts": []}))
else:
    name = args[args.index("--name") + 1]
    target = Path(args[args.index("--dir") + 1])
    target.mkdir(parents=True, exist_ok=True)
    shutil.copy2(spec["download"][name], target / (name + ".tar.gz"))
""",
        )
        env = {
            "FAKE_GH_SPEC": str(spec),
            "GITHUB_REPOSITORY": "example/devkit",
            "GITHUB_RUN_ID": "7",
            "GITHUB_RUN_ATTEMPT": "1",
            "GH_TOKEN": "test-token",
        }
        output_file = self.root / "output.txt"

        def fetch(slot):
            Path(output_file).write_text("")
            return self.run_cmd(
                [sys.executable, "scripts/fetch-stage-work.py", "dirty", slot],
                check=False,
                extra={**env, "GITHUB_OUTPUT": str(output_file)},
            )

        resumed = fetch("3")
        self.assertEqual(resumed.returncode, 0, resumed.stderr)
        self.assertEqual(output_file.read_text(), "resume=true\n")
        downloads = [
            c["args"][c["args"].index("--name") + 1]
            for c in self.calls()
            if c["tool"] == "gh" and c["args"][0] == "run"
        ]
        self.assertEqual(downloads, ["dirty-work-1-2"])
        self.assertEqual(
            (self.root / "channels/dirty/linux-64/cmake.conda").read_text(), "cmake"
        )
        self.assertEqual(self.state("dirty")["recipes"]["cmake"]["status"], "done")
        # The restored work is accepted by the driver's resume checks.
        continued = self.run_cmd(["bash", "scripts/bootstrap.sh", "dirty", "--resume"])
        self.assertEqual(continued.returncode, 0, continued.stderr)
        self.assertIn("Skip llvm-libgcc", continued.stdout)

        spec.write_text(
            json.dumps(
                {
                    "pages": [
                        {"artifacts": [{"name": "dirty-work-3-1", "expired": False}]}
                    ],
                    "download": {},
                }
            )
        )
        shutil.rmtree(self.root / ".build-output/fetched-work")
        fresh = fetch("2")
        self.assertEqual(fresh.returncode, 0, fresh.stderr)
        self.assertEqual(output_file.read_text(), "resume=false\n")

    def test_local_all_entry_promotes_only_after_tests(self):
        self.stage("all")
        self.assertTrue((self.root / "channels/result/linux-64/cmake.conda").is_file())
        self.assertTrue(
            (self.root / "channels/result/noarch/tzdata-test.conda").is_file()
        )
        calls = self.calls()
        self.assertEqual(
            len(
                [
                    c
                    for c in calls
                    if c["tool"] == "rattler-build" and c["args"][0] == "test"
                ]
            ),
            2,
        )

    def test_package_test_failure_propagates(self):
        for stage in ("dirty", "result", "selfhost"):
            self.stage(stage)
        self.assertNotEqual(
            self.stage(
                "test", check=False, extra={"FAIL_PACKAGE_TEST": "1"}
            ).returncode,
            0,
        )

    def published(self, *names):
        """A directory of published archives the fake tool hands out."""
        directory = self.root / "published"
        directory.mkdir(exist_ok=True)
        for name in names:
            (directory / f"{name}.conda").write_text(f"published {name}")
        return directory

    def test_level_takes_an_archive_whose_inputs_match_the_published_one(self):
        self.set_plan(
            False,
            ["first", "second"],
            levels=[["first", "second"]],
            fields={"first": {"action": "verify"}},
        )
        skip = self.root / "skip"
        skip.mkdir()
        (skip / "first-1.0-h0_0.conda").write_text("taken")
        self.run_cmd(
            ["bash", "scripts/ordinary.sh", "level", "0"],
            extra={
                "PIPELINE_SKIP_DIR": str(skip),
                "PIPELINE_PUBLISHED_DIR": str(self.published("first")),
            },
        )
        self.assertEqual(self.builds(), ["second"])
        channel = self.root / "channels/ordinary"
        self.assertEqual(
            (channel / "taken-packages.txt").read_text().splitlines(),
            ["linux-64/first-1.0-h0_0.conda"],
        )
        self.assertEqual(
            (channel / "stage-packages.txt").read_text().splitlines(),
            ["linux-64/second-1.0-h0_0.conda"],
        )
        self.assertIn(
            "first\tlinux-64/first-1.0-h0_0.conda",
            (channel / "recipe-packages.txt").read_text().splitlines(),
        )

    def test_unbumped_rebuild_that_differs_fails_the_level_and_stays(self):
        self.set_plan(
            False,
            ["first"],
            levels=[["first"]],
            fields={
                "first": {
                    "package": "first",
                    "version": "1.0",
                    "build_number": 0,
                    "action": "verify",
                }
            },
        )
        published = self.published("first")
        result = self.run_cmd(
            ["bash", "scripts/ordinary.sh", "level", "0"],
            check=False,
            extra={
                "PIPELINE_PUBLISHED_DIR": str(published),
                "PIPELINE_COMPARE_EQUAL": "false",
            },
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("first 1.0 0 changed without a bump", result.stderr)
        # The differing archive stays in the channel so consumers can be verified.
        self.assertTrue(
            (self.root / "channels/ordinary/linux-64/first-1.0-h0_0.conda").is_file()
        )

    def test_unbumped_rebuild_that_is_equal_is_not_published(self):
        self.set_plan(
            False,
            ["first"],
            levels=[["first"]],
            fields={
                "first": {
                    "package": "first",
                    "version": "1.0",
                    "build_number": 0,
                    "action": "verify",
                }
            },
        )
        published = self.published("first")
        self.run_cmd(
            ["bash", "scripts/ordinary.sh", "level", "0"],
            extra={"PIPELINE_PUBLISHED_DIR": str(published)},
        )
        channel = self.root / "channels/ordinary"
        self.assertEqual((channel / "stage-packages.txt").read_text(), "")
        self.assertEqual(
            (channel / "taken-packages.txt").read_text().splitlines(),
            ["linux-64/first-1.0-h0_0.conda"],
        )

    def test_bumped_rebuild_that_is_equal_fails_the_level(self):
        self.set_plan(
            False,
            ["first"],
            levels=[["first"]],
            fields={
                "first": {
                    "package": "first",
                    "version": "1.0",
                    "build_number": 1,
                    "action": "publish",
                }
            },
        )
        published = self.published("first")
        result = self.run_cmd(
            ["bash", "scripts/ordinary.sh", "level", "0"],
            check=False,
            extra={"PIPELINE_PUBLISHED_DIR": str(published)},
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("first 1.0 1 is bumped but equal", result.stderr)

    def test_bumped_rebuild_that_differs_is_published(self):
        self.set_plan(
            False,
            ["first", "second"],
            levels=[["first", "second"]],
            fields={
                "first": {
                    "build_number": 1,
                    "build_string": "h0_1",
                    "action": "publish",
                }
            },
        )
        self.run_cmd(
            ["bash", "scripts/ordinary.sh", "level", "0"],
            extra={
                "PIPELINE_PUBLISHED_DIR": str(self.published("first")),
                "PIPELINE_COMPARE_EQUAL": "false",
            },
        )
        self.assertEqual(self.builds(), ["first", "second"])
        manifest = self.root / "channels/ordinary/stage-packages.txt"
        self.assertIn(
            "linux-64/first-1.0-h0_1.conda", manifest.read_text().splitlines()
        )

    def test_seal_takes_the_published_builds_of_retest_recipes(self):
        self.set_plan(
            False,
            [],
            retest=["second"],
            retest_fields={
                "second": {
                    "package": "second",
                    "version": "2.0",
                    "build_number": 3,
                    "action": "retest",
                }
            },
        )
        published = self.published("second")
        self.run_cmd(
            ["bash", "scripts/ordinary.sh", "seal"],
            extra={"PIPELINE_PUBLISHED_DIR": str(published)},
        )
        channel = self.root / "channels/ordinary"
        self.assertEqual(
            (channel / "taken-packages.txt").read_text().splitlines(),
            ["linux-64/published.conda"],
        )
        self.assertEqual(
            (channel / "recipe-packages.txt").read_text().splitlines(),
            ["second\tlinux-64/published.conda"],
        )
        self.run_cmd(["bash", "scripts/ordinary.sh", "test", "second"])
        self.assertEqual(
            len(
                [
                    c
                    for c in self.calls()
                    if c["tool"] == "rattler-build" and c["args"][0] == "test"
                ]
            ),
            1,
        )

    def test_ordinary_only_uses_overlay_and_online_baseline(self):
        self.set_plan(False, ["first", "second"], levels=[["first"], ["second"]])
        # CI runs one level per job on a fresh checkout; repeat that here.
        self.run_cmd(["bash", "scripts/ordinary.sh", "level", "0"])
        shutil.rmtree(self.root / "output")
        self.run_cmd(["bash", "scripts/ordinary.sh", "level", "1"])
        self.run_cmd(["bash", "scripts/ordinary.sh", "test", "first", "second"])
        self.run_cmd(["bash", "scripts/ordinary.sh", "seal"])
        calls = [c for c in self.calls() if c["tool"] == "rattler-build"]
        builds = [c for c in calls if c["args"][0] == "build"]
        tests = [c for c in calls if c["args"][0] == "test"]
        self.assertEqual(len(builds), 2)
        # Package tests moved out of the build into their own step.
        for build in builds:
            self.assertEqual(build["args"][build["args"].index("--test") + 1], "skip")
        self.assertEqual(len(tests), 2)
        self.assertEqual(
            (self.root / "channels/ordinary/recipe-packages.txt")
            .read_text()
            .splitlines(),
            [
                "first\tlinux-64/first-1.0-h0_0.conda",
                "second\tlinux-64/second-1.0-h0_0.conda",
            ],
        )
        for call in builds + tests:
            args = call["args"]
            channels = [args[j + 1] for j, a in enumerate(args) if a == "--channel"]
            self.assertEqual(
                channels,
                [
                    str(self.root / "channels/ordinary"),
                    "https://prefix.dev/black-desk",
                ],
            )
        self.assertEqual(
            (self.root / "channels/ordinary/stage-packages.txt")
            .read_text()
            .splitlines(),
            ["linux-64/first-1.0-h0_0.conda", "linux-64/second-1.0-h0_0.conda"],
        )

    def test_ordinary_after_bootstrap_preserves_selfhost_input(self):
        self.set_plan(True, ["first"])
        for stage in ("dirty", "result", "selfhost", "test"):
            self.stage(stage)
        state = self.root / "channels/result-rebuild/stage-state.json"
        before = state.read_bytes()
        self.run_cmd(["bash", "scripts/build-ordinary.sh"])
        self.assertEqual(state.read_bytes(), before)
        args = [c for c in self.calls() if c["tool"] == "rattler-build"][-1]["args"]
        self.assertEqual(
            [args[j + 1] for j, a in enumerate(args) if a == "--channel"],
            [
                str(self.root / "channels/ordinary"),
                str(self.root / "channels/result-rebuild"),
                "https://prefix.dev/black-desk",
            ],
        )
        self.assertFalse(
            (self.root / "channels/ordinary/linux-64/cmake.conda").exists()
        )
        self.run_cmd(
            [
                "python3",
                "scripts/channel-artifact.py",
                "merge",
                "--plan",
                str(self.plan),
                "--channel",
                "channels/publication",
                "--input",
                "selfhost",
                "channels/result-rebuild",
                "--input",
                "ordinary",
                "channels/ordinary",
            ]
        )
        self.assertEqual(
            {
                p.name
                for p in (self.root / "channels/publication/linux-64").glob("*.conda")
            },
            {"llvm-libgcc.conda", "cmake.conda", "first-1.0-h0_0.conda"},
        )
        self.assertEqual(state.read_bytes(), before)

    def test_cached_selfhost_from_prior_commit_runs_tests_and_builds_ordinary(
        self,
    ):
        self.set_plan(True, ["first"])
        for stage in ("dirty", "result", "selfhost", "test"):
            self.stage(stage)
        state = self.root / "channels/result-rebuild/stage-state.json"
        before = state.read_bytes()
        self.run_cmd(
            [
                "git",
                "-c",
                "user.name=Pipeline Test",
                "-c",
                "user.email=test@example.invalid",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "--allow-empty",
                "-qm",
                "ordinary-only follow-up",
            ]
        )
        self.head = self.run_cmd(["git", "rev-parse", "HEAD"]).stdout.strip()
        self.set_plan(True, ["first"])
        # Only the cached selfhost channel is transferred to the new runner.
        for name in ("seed", "dirty", "result"):
            shutil.rmtree(self.root / "channels" / name)
        self.log.write_text("")
        self.stage("test")
        self.run_cmd(["bash", "scripts/build-ordinary.sh"])
        self.run_cmd(
            [
                "python3",
                "scripts/channel-artifact.py",
                "merge",
                "--plan",
                str(self.plan),
                "--channel",
                "channels/publication",
                "--input",
                "selfhost",
                "channels/result-rebuild",
                "--input",
                "ordinary",
                "channels/ordinary",
            ]
        )
        calls = [c for c in self.calls() if c["tool"] == "rattler-build"]
        self.assertTrue(any(c["args"][0] == "test" for c in calls))
        builds = [c for c in calls if c["args"][0] == "build"]
        self.assertEqual(len(builds), 1)
        self.assertIn(str(self.root / "recipes/first/recipe.yaml"), builds[0]["args"])
        self.assertEqual(state.read_bytes(), before)

    def plan_from_report(self, report):
        directory = self.root / "scripts/dependency-graph"
        directory.mkdir(exist_ok=True)
        self.write_script(directory / "graph", '#!/bin/sh\ncat "$PLANNER_REPORT"\n')
        report_file = self.root / "report.json"
        report_file.write_text(json.dumps(report))
        output = self.root / "github-output"
        result = self.run_cmd(
            ["bash", "scripts/affected-plan.sh", self.head],
            check=False,
            extra={
                "PLANNER_REPORT": str(report_file),
                "GITHUB_OUTPUT": str(output),
            },
        )
        return result, output

    def test_plan_has_commit_control_outputs_and_ordered_unique_recipes(self):
        report = {
            "valid": True,
            "global_change": False,
            "changed_recipes": ["recipes/cmake"],
            "ordinary_levels": [["first"], ["second"]],
            "selected": [
                {"bootstrap": True, "recipe": "recipes/cmake", "reasons": []},
                {"bootstrap": False, "recipe": "recipes/first", "reasons": []},
                {"bootstrap": False, "recipe": "recipes/first", "reasons": []},
                {"bootstrap": False, "recipe": "recipes/second", "reasons": []},
            ],
        }
        result, output = self.plan_from_report(report)
        self.assertEqual(result.returncode, 0, result.stderr)
        plan = json.loads(self.plan.read_text())
        self.assertEqual(plan["head_sha"], self.head)
        self.assertEqual(plan["ordinary_recipes"], ["first", "second"])
        self.assertEqual(
            output.read_text().splitlines(),
            [
                "bootstrap_required=true",
                "ordinary_required=true",
                "build_required=true",
                'ordinary_levels=[["first"],["second"]]',
                "ordinary_level_count=2",
                'ordinary_recipes=["first","second"]',
                "retest_recipes=[]",
                'test_recipes=["first","second"]',
            ],
        )

    def test_empty_plan_skips_all_builds(self):
        result, output = self.plan_from_report({"valid": True, "selected": []})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            output.read_text().splitlines(),
            [
                "bootstrap_required=false",
                "ordinary_required=false",
                "build_required=false",
                "ordinary_levels=[]",
                "ordinary_level_count=0",
                "ordinary_recipes=[]",
                "retest_recipes=[]",
                "test_recipes=[]",
            ],
        )

    def test_invalid_plan_fails_before_control_outputs(self):
        result, output = self.plan_from_report({"valid": False, "selected": []})
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(output.exists())


class JobGateTests(unittest.TestCase):
    def setUp(self):
        workflow = (ROOT / ".github/workflows/packages.yml").read_text()
        script = workflow.split("python3 - <<'PY'\n", 1)[1].rsplit("          PY", 1)[0]
        import textwrap

        self.script = textwrap.dedent(script)

    def gate(
        self,
        bootstrap,
        ordinary,
        overrides=None,
        *,
        cache_hit=False,
        reuse=False,
        plan_outputs=None,
    ):
        jobs = {
            "plan": {
                "result": "success",
                "outputs": {
                    "bootstrap_required": str(bootstrap).lower(),
                    "bootstrap_build_required": str(
                        bootstrap and not cache_hit and not reuse
                    ).lower(),
                    "ordinary_required": str(ordinary).lower(),
                    "reuse": str(reuse).lower(),
                },
            }
        }
        for name, value in (plan_outputs or {}).items():
            jobs["plan"]["outputs"][name] = value
        for name in (
            "dirty",
            "result",
            "selfhost",
            "smoke",
            "ordinary",
            "ordinary-test",
        ):
            required = ordinary if name.startswith("ordinary") else bootstrap
            if name in ("dirty", "result", "selfhost") and (cache_hit or reuse):
                required = False
            if name == "ordinary" and reuse:
                required = False
            jobs[name] = {"result": "success" if required else "skipped"}
            if name in ("dirty", "result", "selfhost"):
                jobs[name]["outputs"] = {"status": "complete"}
        for name, result in (overrides or {}).items():
            jobs[name]["result"] = result
        return subprocess.run(
            [sys.executable, "-c", self.script],
            env={**os.environ, "NEEDS_JSON": json.dumps(jobs)},
            capture_output=True,
        ).returncode

    def test_intentional_skip_combinations(self):
        for bootstrap in (False, True):
            for ordinary in (False, True):
                self.assertEqual(self.gate(bootstrap, ordinary), 0)

    def test_cache_hit_skips_only_compile_jobs(self):
        self.assertEqual(self.gate(True, True, cache_hit=True), 0)
        self.assertEqual(self.gate(True, False, cache_hit=True), 0)
        for job in ("smoke", "ordinary"):
            for result in ("skipped", "failure", "cancelled"):
                self.assertNotEqual(
                    self.gate(True, True, {job: result}, cache_hit=True), 0
                )
        self.assertNotEqual(
            self.gate(True, True, {"dirty": "success"}, cache_hit=True), 0
        )

    def test_adoption_skips_every_build_but_keeps_smoke_and_tests(self):
        for bootstrap in (False, True):
            self.assertEqual(self.gate(bootstrap, True, reuse=True), 0)
        # A built or failed Assemble is wrong when the channels were adopted.
        for result in ("success", "failure", "cancelled"):
            self.assertNotEqual(
                self.gate(True, True, {"ordinary": result}, reuse=True), 0
            )
        for job in ("smoke", "ordinary-test"):
            for result in ("skipped", "failure", "cancelled"):
                self.assertNotEqual(self.gate(True, True, {job: result}, reuse=True), 0)
        # Adoption and a bootstrap build cannot both be planned.
        self.assertNotEqual(
            self.gate(
                True,
                True,
                reuse=True,
                plan_outputs={"bootstrap_build_required": "true"},
            ),
            0,
        )

    def test_failure_cancellation_and_dependency_skip_fail_gate(self):
        for stage in (
            "plan",
            "dirty",
            "result",
            "selfhost",
            "smoke",
            "ordinary",
            "ordinary-test",
        ):
            for result in ("failure", "cancelled", "skipped"):
                self.assertNotEqual(self.gate(True, True, {stage: result}), 0)

    def test_incomplete_stage_fails_gate_even_when_every_slot_succeeded(self):
        for stage in ("dirty", "result", "selfhost"):
            jobs = {
                stage: {
                    "result": "success",
                    "outputs": {"status": "incomplete"},
                }
            }
            self.assertNotEqual(self.gate(True, True, jobs), 0)


if __name__ == "__main__":
    unittest.main()
