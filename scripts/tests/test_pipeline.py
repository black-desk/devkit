"""Exercise stage handoffs and CI failure/skip behavior without compiling packages."""

import hashlib
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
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
        self.plan = self.root / "plan.json"
        self.plan.write_text(
            json.dumps(
                {
                    "head_sha": "abc",
                    "valid": True,
                    "selected": [{"recipe": "recipes/compiler", "bootstrap": True}],
                    "bootstrap_required": True,
                    "ordinary_recipes": [],
                    "ordinary_dependencies": {},
                }
            )
        )
        self.addCleanup(patch.stopall)
        patch.object(ARTIFACT, "ROOT", self.root).start()
        patch.object(ARTIFACT, "head", return_value="abc").start()
        patch.object(ARTIFACT, "closure_digest", return_value="closure-inputs").start()
        self.channel = self.root / "closure"
        self.make_channel(self.channel)
        ARTIFACT.seal(self.channel, "closure", self.plan, [])

    def make_channel(self, path):
        for subdir in ("linux-64", "noarch"):
            (path / subdir).mkdir(parents=True)
            (path / subdir / "repodata.json").write_text("{}")
        (path / "linux-64/pkg.conda").write_bytes(b"package")
        (path / "stage-packages.txt").write_text("linux-64/pkg.conda\n")

    def ordinary_plan(self, recipes=("first",)):
        for recipe in recipes:
            path = self.root / "recipes" / recipe
            path.mkdir(parents=True)
            (path / "recipe.yaml").touch()
        report = json.loads(self.plan.read_text())
        report.update(
            bootstrap_required=True,
            ordinary_recipes=list(recipes),
            retest_recipes=[],
            ordinary_dependencies={recipe: [] for recipe in recipes},
            selected=[
                {"recipe": "recipes/compiler", "bootstrap": True},
                *(
                    {"recipe": f"recipes/{recipe}", "bootstrap": False}
                    for recipe in recipes
                ),
            ],
        )
        self.plan.write_text(json.dumps(report))
        # The closure channel's seal must match the plan the ordinary stage uses.
        ARTIFACT.seal(self.channel, "closure", self.plan, [])

    def test_portable_channel_and_parent_handoff(self):
        self.ordinary_plan()
        moved = self.root / "another-runner" / "closure"
        moved.parent.mkdir()
        shutil.move(self.channel, moved)
        ARTIFACT.verify(moved, "closure", self.plan)
        ordinary = self.root / "ordinary"
        self.make_channel(ordinary)
        ARTIFACT.seal(ordinary, "ordinary", self.plan, [("closure", moved)])
        state = ARTIFACT.verify(ordinary, "ordinary", self.plan)
        self.assertEqual(
            state["inputs"],
            {"closure": ARTIFACT.digest(moved / "stage-state.json")},
        )
        self.assertNotIn(str(self.root), (ordinary / "stage-state.json").read_text())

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
                ARTIFACT.verify(self.channel, "closure", self.plan)
            restore()
        ARTIFACT.verify(self.channel, "closure", self.plan)

    def test_closure_is_bound_to_commit_plan_and_inputs(self):
        ARTIFACT.verify(self.channel, "closure", self.plan)
        with patch.object(ARTIFACT, "head", return_value="different"):
            with self.assertRaises(ValueError):
                ARTIFACT.verify(self.channel, "closure", self.plan)
        with patch.object(ARTIFACT, "closure_digest", return_value="changed"):
            with self.assertRaisesRegex(ValueError, "closure input"):
                ARTIFACT.verify(self.channel, "closure", self.plan)

    def test_ordinary_is_still_bound_to_current_commit_and_plan(self):
        self.ordinary_plan()
        ordinary = self.root / "ordinary"
        self.make_channel(ordinary)
        ARTIFACT.seal(ordinary, "ordinary", self.plan, [("closure", self.channel)])
        ARTIFACT.verify(ordinary, "ordinary", self.plan)
        self.plan.write_text(self.plan.read_text() + "\n")
        with self.assertRaisesRegex(ValueError, "commit/plan"):
            ARTIFACT.verify(ordinary, "ordinary", self.plan)

    def test_rejects_missing_parents_and_escaping_manifest(self):
        self.ordinary_plan()
        ordinary = self.root / "ordinary"
        self.make_channel(ordinary)
        # Ordinary needs the closure channel as its parent.
        with self.assertRaises(ValueError):
            ARTIFACT.seal(ordinary, "ordinary", self.plan, [])
        (self.channel / "stage-packages.txt").write_text("../outside.conda\n")
        with self.assertRaises(ValueError):
            ARTIFACT.seal(self.channel, "closure", self.plan, [])

    def test_failed_merge_preserves_destination(self):
        self.ordinary_plan()
        ordinary = self.root / "ordinary"
        self.make_channel(ordinary)
        ARTIFACT.seal(ordinary, "ordinary", self.plan, [("closure", self.channel)])
        destination = self.root / "destination"
        destination.mkdir()
        sentinel = destination / "keep"
        sentinel.touch()
        (self.channel / "linux-64/pkg.conda").unlink()
        with self.assertRaises(ValueError):
            ARTIFACT.merge(
                destination,
                self.plan,
                [("closure", self.channel), ("ordinary", ordinary)],
            )
        self.assertTrue(sentinel.exists())

    def test_publication_skips_archives_the_ordinary_stage_took(self):
        self.ordinary_plan(recipes=["first", "taken"])
        ordinary = self.root / "ordinary"
        self.make_channel(ordinary)
        (ordinary / "linux-64/pkg.conda").unlink()
        for name in ("first-1.0-h1_0.conda", "taken-1.0-h1_0.conda"):
            (ordinary / "linux-64" / name).write_bytes(name.encode())
        (ordinary / "stage-packages.txt").write_text("linux-64/first-1.0-h1_0.conda\n")
        (ordinary / "taken-packages.txt").write_text("linux-64/taken-1.0-h1_0.conda\n")
        ARTIFACT.seal(ordinary, "ordinary", self.plan, [("closure", self.channel)])
        with patch.object(ARTIFACT.subprocess, "run"):
            ARTIFACT.merge(
                self.root / "publication",
                self.plan,
                [("closure", self.channel), ("ordinary", ordinary)],
            )
        published = sorted(
            p.name for p in (self.root / "publication/linux-64").glob("*.conda")
        )
        self.assertEqual(published, ["first-1.0-h1_0.conda", "pkg.conda"])

    def test_publication_rejects_mixed_closure_attempts(self):
        self.ordinary_plan()
        ordinary = self.root / "ordinary"
        self.make_channel(ordinary)
        (ordinary / "linux-64/pkg.conda").rename(ordinary / "linux-64/first.conda")
        (ordinary / "stage-packages.txt").write_text("linux-64/first.conda\n")
        ARTIFACT.seal(ordinary, "ordinary", self.plan, [("closure", self.channel)])
        # Each artifact is valid, but the closure channel changed after ordinary.
        (self.channel / "linux-64/pkg.conda").write_bytes(b"new build")
        ARTIFACT.seal(self.channel, "closure", self.plan, [])
        with self.assertRaisesRegex(ValueError, "different stage attempts"):
            ARTIFACT.merge(
                self.root / "publication",
                self.plan,
                [("closure", self.channel), ("ordinary", ordinary)],
            )

    def test_publication_can_verify_a_plan_at_the_tested_head(self):
        with patch.object(ARTIFACT, "head", return_value="merged"):
            with self.assertRaisesRegex(ValueError, "another commit"):
                ARTIFACT.verify(self.channel, "closure", self.plan)
            with patch.object(ARTIFACT.subprocess, "run"):
                output = self.root / "publication"
                ARTIFACT.merge(
                    output, self.plan, [("closure", self.channel)], expected_head="abc"
                )
                self.assertEqual(
                    (output / "linux-64/pkg.conda").read_bytes(), b"package"
                )
            (self.channel / "linux-64/pkg.conda").write_bytes(b"tampered")
            with self.assertRaisesRegex(ValueError, "corrupted"):
                ARTIFACT.verify(self.channel, "closure", self.plan, expected_head="abc")


class PipelineTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "scripts").mkdir()
        for name in (
            "build-ordinary.sh",
            "affected-plan.sh",
            "channel-artifact.py",
            "channel-generation.py",
            "channel-snapshot.py",
            "clean-build-outputs.py",
            "normalize-timestamps.py",
            "stage-state.py",
            "build-package.sh",
            "build-in-namespace.sh",
            "ordinary.sh",
            "closure.sh",
            "closure-state.py",
            "package-build-cache.py",
            "replay-closure.sh",
            "test-closure-channel.sh",
            "compare-archives.py",
            "bootstrap-estimates.json",
        ):
            shutil.copy2(ROOT / "scripts" / name, self.root / "scripts" / name)
        # closure-state.py imports the real fingerprint helpers.
        shutil.copytree(
            ROOT / "scripts" / "dependency-graph" / "dependency_graph",
            self.root / "scripts" / "dependency-graph" / "dependency_graph",
        )
        (self.root / "scripts" / "dependency-graph" / "graph").write_text(
            """#!/usr/bin/env bash
# The real tool renders and fingerprints; the fixture decides from the environment.
exec python3 - "$@" <<'PY'
import hashlib, json, os, shutil, sys
from pathlib import Path
args = sys.argv[1:]
with open(os.environ['PIPELINE_LOG'], 'a') as stream:
    stream.write(json.dumps({'tool': 'graph', 'args': args}) + '\\n')
sub = args[1] if args[0] == 'fingerprints' else args[0]
if sub == 'plan':
    print(json.dumps({'schema': 'devkit-affected-build-plan-v2', 'retired': [],
                      'changed_recipes': [], 'selected': [{'recipe': 'recipes/cmake', 'bootstrap': True}], 'ordinary_dependencies': {},
                      'valid': True, 'global_change': False}))
elif sub == 'decide':
    destination = Path(args[args.index('--destination') + 1])
    recipe = Path(args[args.index('--recipe-dir') + 1]).name
    archives = []
    skip = os.environ.get('PIPELINE_SKIP_DIR')
    if skip:
        for archive in sorted(Path(skip).glob(recipe + '-*.conda')):
            target = destination / 'linux-64' / archive.name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(archive, target)
            archives.append(str(target))
    if '--cache-dir' in args:
        cache = Path(args[args.index('--cache-dir') + 1])
        for archive in sorted(cache.glob(f'*/*/{recipe}-*.conda')):
            target = destination / archive.parent.name / archive.name
            if not target.exists():
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(archive, target)
                shutil.copy2(
                    archive.with_suffix('.conda.fingerprint.json'),
                    target.with_suffix('.conda.fingerprint.json'),
                )
            break
    if recipe != os.environ.get('PIPELINE_REBUILD_RECIPE'):
        for sidecar in sorted(destination.glob(f'*/{recipe}-*.fingerprint.json')):
            archives.append(str(sidecar.with_name(sidecar.name.replace('.fingerprint.json', ''))))
    print(json.dumps({'decision': 'skip' if archives else 'build', 'archives': list(dict.fromkeys(archives)),
                      'reason': 'fixture'}))
elif sub == 'sidecar':
    archive = Path(args[args.index('--archive') + 1])
    recipe = Path(args[args.index('--recipe-dir') + 1]).name
    sys.path.insert(0, str(Path(os.environ['PIPELINE_ROOT']) / 'scripts/dependency-graph'))
    from dependency_graph import fingerprints as fp
    sidecar = {'name': recipe, 'version': '1.0', 'build_number': 0,
               'build_string': 'h1_0', 'subdir': 'linux-64',
               'filename': archive.name, 'sha256': fp.sha256_file(archive),
               'payload_hash': fp.payload_hash(archive),
               'depends': [], 'fingerprint': hashlib.sha256(
                   (recipe + os.environ.get('PIPELINE_FINGERPRINT_SUFFIX', '')).encode()
               ).hexdigest()}
    path = archive.with_name(archive.name + '.fingerprint.json')
    path.write_text(json.dumps(sidecar))
    print(json.dumps({'sidecar': str(path), **sidecar}))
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
"""
        )
        (self.root / "scripts" / "dependency-graph" / "graph").chmod(0o755)
        (self.root / "bootstrap-order.json").write_text('["llvm-libgcc", "cmake"]')
        for name in ("llvm-libgcc", "cmake", "first", "second", "third"):
            path = self.root / "recipes" / name
            path.mkdir(parents=True)
            (path / "recipe.yaml").touch()
        (self.root / "variants.yaml").write_text("result")
        self.table = self.root / "fingerprints.json"
        self.table.write_text('{"schema": 1, "packages": []}')
        self.log = self.root / "calls.jsonl"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = {
            **os.environ,
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "PIPELINE_LOG": str(self.log),
            "PIPELINE_ROOT": str(self.root),
            "DEVKIT_FINGERPRINTS": str(self.table),
        }
        self.write_script(
            self.bin / "rattler-build",
            """#!/usr/bin/env python3
import io, json, os, sys, tarfile, time, zipfile
from pathlib import Path
import compression.zstd
args=sys.argv[1:]
with open(os.environ['PIPELINE_LOG'],'a') as stream:
 stream.write(json.dumps({'tool':'rattler-build','args':args})+'\\n')
if args[0]=='test':
 sys.exit(int(os.environ.get('FAIL_PACKAGE_TEST','0')))
recipe=Path(args[args.index('--recipe')+1]).parent.name
if args[0]=='build' and os.environ.get('FAIL_BUILD')==recipe:
 sys.exit(1)
if os.environ.get('PIPELINE_DAG_TEST'):
 root=Path(os.environ['PIPELINE_ROOT'])
 marker=root/'third-started'
 if recipe=='second':
  deadline=time.monotonic()+8
  while not marker.exists() and time.monotonic()<deadline:
   time.sleep(0.02)
  assert marker.exists(), 'unrelated recipe blocked an eligible consumer'
 if recipe=='third':
  inputs=Path(args[args.index('--channel')+1])/'linux-64'
  assert sorted(path.name for path in inputs.glob('*.conda'))==['first-1.0-h1_0.conda']
  assert (inputs/'first-1.0-h1_0.conda.fingerprint.json').is_file()
  marker.touch()
output=Path(args[args.index('--output-dir')+1])/'linux-64'
output.mkdir(parents=True,exist_ok=True)
plan=json.loads(Path(os.environ['PLAN_FILE']).read_text())
item=next((item for item in plan['selected'] if item['recipe']=='recipes/'+recipe), {})
build=item.get('build_string','h1_0')
stem=recipe+'-1.0-'+build
index={'name':recipe,'version':'1.0','build':build,'build_number':item.get('build_number',0),'subdir':'linux-64','depends':[]}
def zst(members):
 buffer=io.BytesIO()
 with tarfile.open(fileobj=buffer,mode='w') as tar:
  for name,data in members.items():
   info=tarfile.TarInfo(name); info.size=len(data); tar.addfile(info,io.BytesIO(data))
 return compression.zstd.compress(buffer.getvalue())
payload = recipe + os.environ.get('PIPELINE_PAYLOAD_SUFFIX', '')
with zipfile.ZipFile(output/(stem+'.conda'),'w') as bundle:
 bundle.writestr('metadata.json','{}')
 bundle.writestr('pkg-'+stem+'.tar.zst', zst({'bin/'+recipe: payload.encode()}))
 bundle.writestr('info-'+stem+'.tar.zst', zst({'info/index.json': json.dumps(index).encode()}))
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
            self.root / "scripts" / "check-result.sh",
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

    def set_plan(self, bootstrap, ordinary, dependencies=None, fields=None):
        selected = (
            [
                {
                    "bootstrap": True,
                    "recipe": f"recipes/{recipe}",
                    "package": recipe,
                    "action": "publish",
                }
                for recipe in ("llvm-libgcc", "cmake")
            ]
            if bootstrap
            else []
        )
        selected += [
            {
                "bootstrap": False,
                "recipe": "recipes/" + r,
                "package": r,
                "version": "1.0",
                "build_number": 0,
                "build_string": "h1_0",
                "action": "verify",
                **(fields or {}).get(r, {}),
            }
            for r in ordinary
        ]
        self.plan.write_text(
            json.dumps(
                {
                    "head_sha": self.head,
                    "valid": True,
                    "bootstrap_required": bootstrap,
                    "closure_iteration": True,
                    "ordinary_recipes": ordinary,
                    "retest_recipes": [],
                    "ordinary_dependencies": {
                        recipe: (dependencies or {}).get(recipe, [])
                        for recipe in ordinary
                    },
                    "selected": selected,
                }
            )
        )

    def closure(self, check=False, extra=None, resume=False):
        # A round that needs another one exits 75, which is not a failure.
        args = ["bash", "scripts/closure.sh"]
        if resume:
            args.append("--resume")
        return self.run_cmd(args, check=check, extra=extra)

    def converge_closure(self):
        self.assertEqual(self.closure().returncode, 75)
        second = self.closure(resume=True)
        self.assertEqual(second.returncode, 75, second.stdout + second.stderr)
        third = self.closure(resume=True)
        self.assertEqual(third.returncode, 0, third.stdout + third.stderr)

    def closure_test(self, check=True, extra=None):
        return self.run_cmd(
            ["bash", "scripts/closure.sh", "test"], check=check, extra=extra
        )

    def ordinary(self, check=False, extra=None):
        return self.run_cmd(
            ["bash", "scripts/build-ordinary.sh"], check=check, extra=extra
        )

    def calls(self):
        if not self.log.is_file():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def builds(self):
        return [
            Path(c["args"][c["args"].index("--recipe") + 1]).parent.name
            for c in self.calls()
            if c["tool"] == "rattler-build" and c["args"][0] == "build"
        ]

    def state(self):
        return json.loads(
            (self.root / ".build-output/stage-work/closure/state.json").read_text()
        )

    def reproduction_matrix(self, stage, previous):
        published = self.root / "published-fingerprints.json"
        published.write_text(json.dumps({"packages": previous}))
        result = self.run_cmd(
            [
                sys.executable,
                "scripts/package-build-cache.py",
                "matrix",
                "--stage",
                stage,
                "--plan",
                str(self.plan),
                "--channel",
                str(self.root / "channels" / stage),
                "--published",
                str(published),
            ]
        )
        return json.loads(result.stdout)

    def test_closure_rounds_build_then_converge(self):
        first = self.closure()
        self.assertEqual(first.returncode, 75, first.stderr)
        self.assertEqual(self.state()["round"], 2)
        self.assertEqual(self.builds(), ["llvm-libgcc", "cmake"])
        second = self.closure(resume=True)
        self.assertEqual(second.returncode, 75, second.stdout + second.stderr)
        third = self.closure(resume=True)
        self.assertEqual(third.returncode, 0, third.stdout + third.stderr)
        self.assertIn("converged", third.stdout)
        self.assertTrue((self.root / "channels/closure/stage-state.json").is_file())
        smoke = self.closure_test(check=False)
        self.assertEqual(smoke.returncode, 0, smoke.stdout + smoke.stderr)

    def test_closure_reproduction_uses_the_sealed_candidate(self):
        self.converge_closure()
        channel = self.root / "channels/closure"
        before = (channel / "stage-state.json").read_bytes()
        command = ["bash", "scripts/closure.sh", "reproduce", "llvm-libgcc"]
        cache = self.root / "verified"
        result = self.run_cmd(command, extra={"DEVKIT_CACHE_OUTPUT": str(cache)})
        self.assertIn("Verified reproducible outputs", result.stdout)
        self.assertEqual(self.builds(), ["llvm-libgcc", "cmake", "llvm-libgcc"])
        call = next(
            call
            for call in reversed(self.calls())
            if call["tool"] == "rattler-build" and call["args"][0] == "build"
        )
        self.assertEqual(
            call["args"][call["args"].index("--channel") + 1], str(channel)
        )
        self.assertEqual((channel / "stage-state.json").read_bytes(), before)
        result = self.run_cmd(command, extra={"DEVKIT_ORDINARY_CACHE": str(cache)})
        self.assertIn("Reusing reproducibility verification", result.stdout)
        self.assertEqual(self.builds(), ["llvm-libgcc", "cmake", "llvm-libgcc"])

    def test_equal_closure_rebuild_payload_still_requires_matching_inputs(self):
        self.converge_closure()
        cache = self.root / "verified"
        result = self.run_cmd(
            ["bash", "scripts/closure.sh", "reproduce", "llvm-libgcc"],
            check=False,
            extra={
                "PIPELINE_FINGERPRINT_SUFFIX": "other-input",
                "DEVKIT_CACHE_OUTPUT": str(cache),
            },
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("build input fingerprint differs", result.stderr)
        self.assertFalse(cache.exists())

    def test_closure_matrix_selects_only_new_fingerprints(self):
        self.converge_closure()
        channel = self.root / "channels/closure"
        previous = [
            json.loads(path.read_text())
            for path in channel.glob("*/*.fingerprint.json")
        ]
        self.assertEqual(self.reproduction_matrix("closure", previous), [])
        for entry in previous:
            if entry["name"] == "cmake":
                entry["fingerprint"] = "0" * 64
        self.assertEqual(self.reproduction_matrix("closure", previous), ["cmake"])

    def test_fresh_closure_slot_replays_completed_packages_from_cache(self):
        import compression.zstd
        from urllib.parse import unquote, urlsplit

        # Exercise the real snapshot tool against a local published channel.
        curl = self.bin / "curl"
        curl.unlink()
        curl.symlink_to(shutil.which("curl", path=os.environ["PATH"]))
        published = self.root / "published"
        path = published / "noarch/devkit-manifest-0.1-noarch.conda"
        path.parent.mkdir(parents=True)
        path.write_bytes(b"published manifest")
        indexes = {
            "linux-64": {"packages.conda": {}},
            "noarch": {
                "packages.conda": {
                    path.name: {
                        "name": "devkit-manifest",
                        "version": "0.1",
                        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                    }
                }
            },
        }
        for subdir, index in indexes.items():
            directory = published / subdir
            directory.mkdir(exist_ok=True)
            metadata = json.dumps(index).encode()
            (directory / "repodata.json").write_bytes(metadata)
            (directory / "repodata.json.zst").write_bytes(
                compression.zstd.compress(metadata)
            )
        (published / "notices.json").write_text("{}")
        digest = self.run_cmd(
            [
                "python3",
                "scripts/channel-generation.py",
                published.as_uri(),
                "--index-digest",
            ]
        ).stdout.strip()
        plan = json.loads(self.plan.read_text())
        plan.update(published_generation="0.1", published_index_sha256="0" * 64)
        self.plan.write_text(json.dumps(plan))
        cache = self.root / "build-cache"
        options = {
            "DEVKIT_CACHE_OUTPUT": str(self.root / "contribution"),
            "DEVKIT_ORDINARY_CACHE": str(cache),
            "DEVKIT_CHANNEL": published.as_uri(),
            "DEVKIT_DEADLINE": "2100-01-01 00:00:00 UTC",
        }
        replay = ["bash", "scripts/replay-closure.sh"]
        mismatch = self.run_cmd(replay, check=False, extra=options)
        self.assertNotEqual(mismatch.returncode, 0)
        self.assertIn("Published index differs from Plan", mismatch.stderr)
        self.assertFalse(self.log.exists())

        plan["published_index_sha256"] = digest
        self.plan.write_text(json.dumps(plan))
        stopped = self.closure(extra={**options, "FAIL_BUILD": "cmake"})
        self.assertNotEqual(stopped.returncode, 0)
        self.assertEqual(len(list(cache.glob("*/*/*.conda"))), 1)
        shutil.rmtree(self.root / ".build-output/stage-work")
        shutil.rmtree(self.root / "channels/closure")
        before = len(self.calls())
        result = self.run_cmd(replay, extra=options)
        self.assertEqual(result.stdout.count("Verified 1 package archives"), 1)
        self.assertIn("Taking recipes/llvm-libgcc", result.stdout)
        self.assertIn("Closure converged in round 3", result.stdout)
        self.assertEqual(self.builds(), ["llvm-libgcc", "cmake", "cmake"])
        calls = self.calls()[before:]
        decisions = [
            call["args"]
            for call in calls
            if call["args"][:2] == ["fingerprints", "decide"]
        ]
        self.assertEqual(len(decisions), 6)
        fallback = decisions[0][decisions[0].index("--published-channel") + 1]
        snapshot = Path(unquote(urlsplit(fallback).path))
        self.assertEqual(urlsplit(fallback).scheme, "file")
        self.assertNotEqual(snapshot, published)
        self.assertFalse(snapshot.parent.exists())
        expected_channels = [str(self.root / "channels/closure"), fallback]
        build = next(
            call["args"]
            for call in calls
            if call["tool"] == "rattler-build" and call["args"][0] == "build"
        )
        for args in [*decisions, build]:
            channels = [args[i + 1] for i, arg in enumerate(args) if arg == "--channel"]
            self.assertEqual(channels, expected_channels)
        for args in decisions:
            self.assertEqual(args[args.index("--published-channel") + 1], fallback)

    def test_closure_takes_an_archive_from_an_earlier_round(self):
        self.assertEqual(self.closure().returncode, 75)
        before = len(self.builds())
        second = self.closure(resume=True)
        self.assertEqual(second.returncode, 75, second.stdout + second.stderr)
        self.assertEqual(self.closure(resume=True).returncode, 0)
        self.assertEqual(len(self.builds()), before)
        self.assertIn("Taking recipes/llvm-libgcc", second.stdout)
        channel = self.root / "channels/closure"
        self.assertIn(
            "linux-64/llvm-libgcc-1.0-h1_0.conda",
            (channel / "stage-packages.txt").read_text(),
        )
        self.assertEqual(
            len((channel / "recipe-packages.txt").read_text().splitlines()), 2
        )

    @unittest.skipUnless(shutil.which("rattler-index"), "rattler-index is needed")
    def test_closure_reindexes_an_archive_replaced_in_place(self):
        indexer = self.bin / "rattler-index"
        indexer.unlink()
        indexer.symlink_to(shutil.which("rattler-index"))
        first = self.closure()
        self.assertEqual(first.returncode, 75, first.stdout + first.stderr)
        channel = self.root / "channels/closure/linux-64"
        archive = channel / "llvm-libgcc-1.0-h1_0.conda"
        old_bytes = archive.read_bytes()
        second = self.closure(
            resume=True,
            extra={
                "PIPELINE_REBUILD_RECIPE": "llvm-libgcc",
                "PIPELINE_PAYLOAD_SUFFIX": " rebuilt in round two",
            },
        )
        self.assertEqual(second.returncode, 75, second.stdout + second.stderr)
        data = archive.read_bytes()
        self.assertNotEqual(data, old_bytes)
        record = json.loads((channel / "repodata.json").read_text())["packages.conda"][
            archive.name
        ]
        self.assertEqual(record["size"], len(data))
        self.assertEqual(record["sha256"], hashlib.sha256(data).hexdigest())

    def test_closure_deadline_stops_before_a_recipe(self):
        deadline = self.run_cmd(
            ["date", "-u", "-d", "-1 second", "+%Y-%m-%dT%H:%M:%SZ"]
        ).stdout.strip()
        stopped = self.run_cmd(
            ["bash", "scripts/closure.sh", "--deadline", deadline], check=False
        )
        self.assertEqual(stopped.returncode, 75)
        self.assertIn("would not finish before the deadline", stopped.stdout)
        self.assertEqual(self.builds(), [])

    def test_closure_resume_rejects_a_foreign_plan(self):
        self.assertEqual(self.closure().returncode, 75)
        self.plan.write_text(self.plan.read_text() + "\n")
        resumed = self.run_cmd(["bash", "scripts/closure.sh", "--resume"], check=False)
        self.assertNotEqual(resumed.returncode, 0)
        self.assertIn("plan_sha256", resumed.stderr)

    def test_resume_preserves_the_completed_recipe_for_publication(self):
        failed = self.closure(extra={"FAIL_BUILD": "cmake"})
        self.assertNotEqual(failed.returncode, 0)
        self.assertEqual(self.state()["recipes"]["llvm-libgcc"]["status"], "done")
        self.assertEqual(self.closure(resume=True).returncode, 75)
        self.assertEqual(self.closure(resume=True).returncode, 75)
        self.assertEqual(self.closure(resume=True).returncode, 0)
        manifest = self.root / "channels/closure/stage-packages.txt"
        self.assertEqual(
            set(manifest.read_text().splitlines()),
            {"linux-64/llvm-libgcc-1.0-h1_0.conda", "linux-64/cmake-1.0-h1_0.conda"},
        )

    def test_level_takes_an_archive_whose_inputs_match_the_published_one(self):
        self.set_plan(True, ["first"])
        self.converge_closure()
        published = self.root / "published"
        published.mkdir()
        # A fake published archive only needs to exist for fetch-published.
        (published / "first.conda").write_bytes(b"published")
        skip = self.root / "skip"
        skip.mkdir()
        (skip / "first-1.0-h1_0.conda").write_bytes(b"published")
        result = self.ordinary(
            extra={
                "PIPELINE_PUBLISHED_DIR": str(published),
                "PIPELINE_SKIP_DIR": str(skip),
            }
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Taking recipes/first", result.stdout)
        self.assertNotIn("first", self.builds())

    def test_unbumped_rebuild_that_differs_fails_the_level_and_stays(self):
        self.set_plan(True, ["first"])
        self.converge_closure()
        published = self.root / "published"
        published.mkdir()
        (published / "first.conda").write_bytes(b"published")
        result = self.ordinary(
            check=False,
            extra={
                "PIPELINE_PUBLISHED_DIR": str(published),
                "PIPELINE_COMPARE_EQUAL": "false",
            },
        )
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(
            (self.root / "channels/ordinary/linux-64/first-1.0-h1_0.conda").is_file()
        )
        self.assertIn("changed without a bump", result.stderr)

    def test_unbumped_rebuild_that_is_equal_is_not_published(self):
        self.set_plan(True, ["first"])
        self.converge_closure()
        published = self.root / "published"
        published.mkdir()
        (published / "first.conda").write_bytes(b"published")
        result = self.ordinary(extra={"PIPELINE_PUBLISHED_DIR": str(published)})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        manifest = self.root / "channels/ordinary/stage-packages.txt"
        self.assertNotIn("first-1.0-h1_0.conda", manifest.read_text())
        self.assertIn(
            "first-1.0-h1_0.conda",
            (self.root / "channels/ordinary/taken-packages.txt").read_text(),
        )

    def test_bumped_rebuild_that_is_equal_fails_the_stage(self):
        self.set_plan(
            True,
            ["first"],
            fields={"first": {"build_number": 1, "action": "publish"}},
        )
        self.converge_closure()
        published = self.root / "published"
        published.mkdir()
        (published / "first.conda").write_bytes(b"published")
        result = self.ordinary(
            check=False, extra={"PIPELINE_PUBLISHED_DIR": str(published)}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("bumped but equal", result.stderr)

    def test_bumped_rebuild_that_differs_is_published(self):
        self.set_plan(
            False,
            ["first", "second"],
            fields={
                "first": {
                    "build_number": 1,
                    "build_string": "h1_1",
                    "action": "publish",
                },
                "second": {"action": "publish"},
            },
        )
        published = self.root / "published"
        published.mkdir()
        (published / "first.conda").write_bytes(b"published")
        self.ordinary(
            check=True,
            extra={
                "PIPELINE_PUBLISHED_DIR": str(published),
                "PIPELINE_COMPARE_EQUAL": "false",
            },
        )
        self.assertCountEqual(self.builds(), ["first", "second"])
        manifest = self.root / "channels/ordinary/stage-packages.txt"
        self.assertIn(
            "linux-64/first-1.0-h1_1.conda", manifest.read_text().splitlines()
        )

    def test_ordinary_only_uses_overlay_and_online_baseline(self):
        self.set_plan(False, ["first"], fields={"first": {"action": "publish"}})
        self.ordinary()
        self.assertEqual(self.builds(), ["first"])
        args = next(
            call["args"]
            for call in self.calls()
            if call["tool"] == "rattler-build" and call["args"][0] == "build"
        )
        self.assertEqual(
            [args[j + 1] for j, a in enumerate(args) if a == "--channel"],
            [
                str(self.root / ".build-output/ordinary-views/first/ordinary"),
                "https://prefix.dev/black-desk",
            ],
        )

    def test_published_recipe_needs_an_independent_build_or_verified_output(self):
        self.set_plan(False, ["first"], fields={"first": {"action": "publish"}})
        self.ordinary(check=True)
        command = ["bash", "scripts/ordinary.sh", "reproduce", "first"]
        cache = self.root / "build-cache"
        options = {"DEVKIT_CACHE_OUTPUT": str(cache)}
        wrong = self.run_cmd(
            command,
            check=False,
            extra={**options, "PIPELINE_PAYLOAD_SUFFIX": " differs"},
        )
        self.assertNotEqual(wrong.returncode, 0)
        self.assertIn("independent builds differ", wrong.stderr)
        self.assertFalse(cache.exists())
        self.run_cmd(command, extra=options)
        self.assertEqual(self.builds(), ["first", "first", "first"])
        result = self.run_cmd(command, extra={"DEVKIT_ORDINARY_CACHE": str(cache)})
        self.assertIn("Reusing reproducibility verification", result.stdout)
        self.assertEqual(self.builds(), ["first", "first", "first"])

    def test_ordinary_recipe_with_equal_payload_reproduces_new_inputs(self):
        self.set_plan(False, ["first"])
        published = self.root / "published"
        published.mkdir()
        (published / "first.conda").write_bytes(b"published")
        self.ordinary(check=True, extra={"PIPELINE_PUBLISHED_DIR": str(published)})
        channel = self.root / "channels/ordinary"
        self.assertEqual((channel / "stage-packages.txt").read_text(), "")
        entry = json.loads(next(channel.glob("*/*.fingerprint.json")).read_text())
        self.assertEqual(self.reproduction_matrix("ordinary", [entry]), [])
        entry["fingerprint"] = "0" * 64
        self.assertEqual(self.reproduction_matrix("ordinary", [entry]), ["first"])
        self.run_cmd(["bash", "scripts/ordinary.sh", "reproduce", "first"])
        self.assertEqual(self.builds(), ["first", "first"])

    def test_ordinary_rebuild_prefers_the_same_closure_as_the_first_build(self):
        self.set_plan(True, ["first"], fields={"first": {"action": "publish"}})
        self.converge_closure()
        self.ordinary(check=True)
        self.run_cmd(["bash", "scripts/ordinary.sh", "reproduce", "first"])
        builds = [
            call["args"]
            for call in self.calls()
            if call["tool"] == "rattler-build" and call["args"][0] == "build"
        ]
        expected_dependencies = [
            str(self.root / "channels/closure"),
            "https://prefix.dev/black-desk",
        ]
        first, rebuilt = [
            [args[i + 1] for i, arg in enumerate(args) if arg == "--channel"]
            for args in builds[-2:]
        ]
        self.assertEqual(
            first,
            [
                str(self.root / ".build-output/ordinary-views/first/ordinary"),
                *expected_dependencies,
            ],
        )
        overlay = self.root / ".build-output/reproduce/first/ordinary"
        self.assertEqual(rebuilt, [str(overlay), *expected_dependencies])

    def test_ready_consumer_builds_while_unrelated_recipe_is_running(self):
        recipes = ["first", "second", "third"]
        self.set_plan(
            False,
            recipes,
            dependencies={"third": ["first"]},
            fields={recipe: {"action": "publish"} for recipe in recipes},
        )
        self.ordinary(check=True, extra={"PIPELINE_DAG_TEST": "1"})
        self.assertCountEqual(self.builds(), recipes)
        self.run_cmd(
            ["bash", "scripts/ordinary.sh", "reproduce", "third"],
            extra={"PIPELINE_DAG_TEST": "1"},
        )

    def test_ordinary_retry_reuses_a_completed_provider(self):
        recipes = ["first", "second"]
        self.set_plan(
            False,
            recipes,
            dependencies={"second": ["first"]},
            fields={recipe: {"action": "publish"} for recipe in recipes},
        )
        cache = self.root / "build-cache"
        failed = self.ordinary(
            extra={"FAIL_BUILD": "second", "DEVKIT_CACHE_OUTPUT": str(cache)}
        )
        self.assertNotEqual(failed.returncode, 0)
        self.assertFalse((self.root / "channels/ordinary/stage-state.json").exists())
        self.ordinary(check=True, extra={"DEVKIT_ORDINARY_CACHE": str(cache)})
        self.assertEqual(self.builds(), ["first", "second", "second"])

    def test_package_test_failure_propagates(self):
        self.set_plan(False, ["first"], fields={"first": {"action": "publish"}})
        failed = self.ordinary(check=False, extra={"FAIL_PACKAGE_TEST": "3"})
        self.assertEqual(failed.returncode, 3, failed.stdout + failed.stderr)

    def test_bad_input_stops_before_clearing_output(self):
        (self.root / "channels/ordinary/linux-64").mkdir(parents=True)
        sentinel = self.root / "channels/ordinary/linux-64/keep"
        sentinel.touch()
        self.plan.write_text("{")
        failed = self.ordinary(check=False)
        self.assertNotEqual(failed.returncode, 0)
        self.assertTrue(sentinel.exists())

    def test_empty_plan_skips_all_builds(self):
        self.set_plan(False, [])
        result = self.ordinary()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.builds(), [])

    def test_plan_has_commit_control_outputs_and_ordered_unique_recipes(self):
        result = self.run_cmd(
            ["bash", "scripts/affected-plan.sh", self.head],
            extra={"GITHUB_OUTPUT": str(self.root / "out.txt")},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.root / "out.txt").read_text()
        for line in (
            "bootstrap_required=true",
            "ordinary_required=false",
            "ordinary_recipes=[]",
            "retest_recipes=[]",
            "test_recipes=[]",
        ):
            self.assertIn(line, output)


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
        reproduce=False,
        closure_reproduce=False,
        plan_outputs=None,
    ):
        jobs = {
            "plan": {
                "result": "success",
                "outputs": {
                    "bootstrap_required": str(bootstrap).lower(),
                    "ordinary_required": str(ordinary).lower(),
                },
            }
        }
        for name, value in (plan_outputs or {}).items():
            jobs["plan"]["outputs"][name] = value
        for name in ("closure", "smoke", "ordinary", "ordinary-test"):
            required = ordinary if name.startswith("ordinary") else bootstrap
            jobs[name] = {"result": "success" if required else "skipped"}
            if name == "closure":
                jobs[name]["outputs"] = {
                    "status": "complete",
                    "reproduce-recipes": json.dumps(
                        ["llvm-libgcc"] if closure_reproduce else []
                    ),
                }
            elif name == "ordinary":
                jobs[name]["outputs"] = {
                    "reproduce-recipes": json.dumps(["first"] if reproduce else [])
                }
        jobs["ordinary-reproduce"] = {"result": "success" if reproduce else "skipped"}
        jobs["closure-reproduce"] = {
            "result": "success" if closure_reproduce else "skipped"
        }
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

    def test_closure_and_smoke_are_required(self):
        for job in ("smoke", "ordinary"):
            for result in ("skipped", "failure", "cancelled"):
                self.assertNotEqual(self.gate(True, True, {job: result}), 0)
        self.assertNotEqual(self.gate(True, True, {"closure": "failure"}), 0)

    def test_changed_ordinary_recipe_requires_reproducibility_gate(self):
        self.assertEqual(self.gate(False, True, reproduce=True), 0)
        for status in ("skipped", "cancelled", "failure"):
            self.assertNotEqual(
                self.gate(False, True, {"ordinary-reproduce": status}, reproduce=True),
                0,
            )

    def test_changed_closure_recipe_requires_reproducibility_gate(self):
        self.assertEqual(self.gate(True, False, closure_reproduce=True), 0)
        self.assertNotEqual(
            self.gate(
                True, False, {"closure-reproduce": "skipped"}, closure_reproduce=True
            ),
            0,
        )

    def test_failure_cancellation_and_dependency_skip_fail_gate(self):
        for stage in ("plan", "closure", "smoke", "ordinary", "ordinary-test"):
            for result in ("failure", "cancelled", "skipped"):
                self.assertNotEqual(self.gate(True, True, {stage: result}), 0)

    def test_incomplete_stage_fails_gate_even_when_every_slot_succeeded(self):
        jobs = {"closure": {"result": "success", "outputs": {"status": "incomplete"}}}
        self.assertNotEqual(self.gate(True, True, jobs), 0)


if __name__ == "__main__":
    unittest.main()
