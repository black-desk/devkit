"""Build-input fingerprints, payload hashes and the take-or-build decision."""

import importlib.util
import io
import json
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path

from dependency_graph import fingerprints as FP

ROOT = Path(__file__).resolve().parents[2]


def zst_tar(members: dict) -> bytes:
    import compression.zstd

    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w") as tar:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mtime = 315532800
            tar.addfile(info, io.BytesIO(data))
    return compression.zstd.compress(buffer.getvalue())


def make_conda(
    directory: Path,
    name,
    version,
    number,
    string,
    files,
    depends=(),
    subdir="linux-64",
):
    """A .conda archive with the given payload; what compare-archives reads."""
    stem = f"{name}-{version}-{string}"
    index = {
        "name": name,
        "version": version,
        "build": string,
        "build_number": number,
        "subdir": subdir,
        "depends": list(depends),
    }
    path = directory / subdir / f"{stem}.conda"
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as bundle:
        bundle.writestr("metadata.json", "{}")
        bundle.writestr(f"pkg-{stem}.tar.zst", zst_tar(files))
        bundle.writestr(
            f"info-{stem}.tar.zst",
            zst_tar({"info/index.json": json.dumps(index).encode()}),
        )
    return path


def render(
    name="pkg",
    version="1.0",
    number=0,
    string="h1_0",
    deps=(("build", "dep", "2.0", "h2_0", "sha-dep", None),),
    extra=None,
):
    resolved = {
        kind: {
            "specs": [],
            "resolved": [
                {"name": n, "version": v, "build": b, "sha256": s, "url": u}
                for k, n, v, b, s, u in deps
                if k == kind
            ],
        }
        for kind in ("build", "host", "run")
    }
    for kind in list(resolved):
        if not resolved[kind]["resolved"]:
            resolved[kind] = None
    recipe = {
        "package": {"name": name, "version": version},
        "build": {"number": number, "string": string},
        "requirements": {},
        **(extra or {}),
    }
    return {
        "recipe": recipe,
        "build_configuration": {
            "variant": {"__glibc": ">=2.28"},
            "hash": {"hash": "h1"},
            "timestamp": "now",
            "directories": {"build_prefix": "/elsewhere"},
        },
        "finalized_dependencies": resolved,
    }


def index(channel: Path, *archives):
    """A minimal repodata.json for a local channel directory."""
    packages = {}
    for archive in archives:
        info = FP.archive_info(archive)
        packages[archive.name] = info
    path = channel / "linux-64" / "repodata.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps({"info": {}, "packages": packages, "packages.conda": {}})
    )


def dep_entry(name="dep", version="2.0", build="h2_0", payload="payload-dep"):
    return {
        "name": name,
        "version": version,
        "build_number": 0,
        "build_string": build,
        "subdir": "linux-64",
        "filename": f"{name}-{version}-{build}.conda",
        "sha256": "sha-dep",
        "payload_hash": payload,
        "fingerprint": "f-dep",
    }


def table(*entries):
    return {"schema": 1, "packages": list(entries)}


class FingerprintsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        for name in FP.GLOBAL_INPUT_FILES:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("driver\n")
        self.recipe_dir = self.root / "recipes" / "pkg"
        self.recipe_dir.mkdir(parents=True)
        (self.recipe_dir / "recipe.yaml").write_text("name: pkg\n")
        (self.recipe_dir / "build.sh").write_text("echo build\n")
        (self.recipe_dir / "README.md").write_text("docs\n")
        (self.recipe_dir / "tests").mkdir()
        (self.recipe_dir / "tests" / "smoke.sh").write_text("true\n")

    def test_payload_hash_ignores_build_metadata_and_follows_content(self):
        first = make_conda(self.root / "a", "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"})
        again = make_conda(self.root / "b", "pkg", "1.0", 7, "h1_7", {"bin/x": b"one"})
        changed = make_conda(
            self.root / "c", "pkg", "1.0", 1, "h1_1", {"bin/x": b"two"}
        )
        self.assertEqual(FP.payload_hash(first), FP.payload_hash(again))
        self.assertNotEqual(FP.payload_hash(first), FP.payload_hash(changed))
        info = FP.archive_info(first)
        self.assertEqual((info["name"], info["build_number"]), ("pkg", 0))

    def test_compare_covers_payload_and_depends(self):
        first = make_conda(
            self.root / "a", "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"}, ["dep >=2"]
        )
        same = make_conda(
            self.root / "b", "pkg", "1.0", 1, "h1_1", {"bin/x": b"one"}, ["dep >=2"]
        )
        other_depends = make_conda(
            self.root / "c", "pkg", "1.0", 2, "h1_2", {"bin/x": b"one"}, ["dep >=3"]
        )
        other_payload = make_conda(
            self.root / "d", "pkg", "1.0", 3, "h1_3", {"bin/x": b"two"}
        )
        self.assertTrue(FP.compare(first, same)["equal"])
        self.assertFalse(FP.compare(first, other_depends)["equal"])
        self.assertFalse(FP.compare(first, other_payload)["equal"])

    def test_dependencies_enter_by_payload_not_by_inputs(self):
        tables = [table(dep_entry(payload="payload-dep"))]
        base = FP.fingerprint(render(), self.recipe_dir, tables, self.root)
        rebuilt_dep = FP.fingerprint(
            render(deps=(("build", "dep", "2.0", "h2_1", "sha-dep-2", None),)),
            self.recipe_dir,
            [table({**dep_entry(build="h2_1"), "payload_hash": "payload-dep"})],
            self.root,
        )
        self.assertEqual(base["fingerprint"], rebuilt_dep["fingerprint"])
        changed_dep = FP.fingerprint(
            render(),
            self.recipe_dir,
            [table(dep_entry(payload="payload-new"))],
            self.root,
        )
        self.assertNotEqual(base["fingerprint"], changed_dep["fingerprint"])

    def test_identity_files_and_global_inputs_are_part_of_the_fingerprint(self):
        tables = [table(dep_entry())]
        base = FP.fingerprint(render(), self.recipe_dir, tables, self.root)
        bumped = FP.fingerprint(
            render(number=1, string="h1_1"), self.recipe_dir, tables, self.root
        )
        self.assertNotEqual(base["fingerprint"], bumped["fingerprint"])
        (self.recipe_dir / "tests" / "smoke.sh").write_text("false\n")
        edited = FP.fingerprint(render(), self.recipe_dir, tables, self.root)
        self.assertNotEqual(base["fingerprint"], edited["fingerprint"])
        (self.recipe_dir / "README.md").write_text("other docs\n")
        self.assertEqual(
            edited["fingerprint"],
            FP.fingerprint(render(), self.recipe_dir, tables, self.root)["fingerprint"],
        )
        other_root = self.root / "root2"
        for name in FP.GLOBAL_INPUT_FILES:
            path = other_root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("driver\n")
        driver = other_root / FP.GLOBAL_INPUT_FILES[0]
        before = FP.fingerprint(render(), self.recipe_dir, tables, other_root)
        driver.write_text("driver changed\n")
        self.assertNotEqual(
            before["fingerprint"],
            FP.fingerprint(render(), self.recipe_dir, tables, other_root)[
                "fingerprint"
            ],
        )

    def test_unrecorded_dependency_leaves_the_fingerprint_unknown(self):
        unknown = FP.fingerprint(render(), self.recipe_dir, [], self.root)
        self.assertIsNone(unknown["fingerprint"])
        self.assertEqual(unknown["unknown"], "dep 2.0 h2_0")
        # A seed package resolved from a local channel is hashed from its file.
        dep = make_conda(
            self.root / "seed", "dep", "2.0", 0, "h2_0", {"lib/libdep.so": b"d"}
        )
        live = render(deps=(("build", "dep", "2.0", "h2_0", "sha-dep", dep.as_uri()),))
        computed = FP.fingerprint(live, self.recipe_dir, [], self.root)
        self.assertIsNotNone(computed["fingerprint"])
        self.assertEqual(
            computed["inputs"]["dependencies"],
            [["build", "dep", "2.0", FP.payload_hash(dep)]],
        )

    def test_sidecar_records_identity_payload_and_fingerprint(self):
        archive = make_conda(
            self.root / "out", "pkg", "1.0", 3, "h1_3", {"bin/x": b"one"}
        )
        sidecar = FP.sidecar_for(
            archive,
            render(number=3, string="h1_3"),
            self.recipe_dir,
            [table(dep_entry())],
            self.root,
        )
        self.assertEqual(sidecar["build_number"], 3)
        self.assertEqual(sidecar["sha256"], FP.sha256_file(archive))
        self.assertEqual(sidecar["payload_hash"], FP.payload_hash(archive))
        path = FP.write_sidecar(archive, sidecar)
        self.assertEqual(FP.load_json(path), sidecar)
        self.assertEqual(FP.tables_from(self.root / "out")[0]["packages"], [sidecar])

    def test_merge_table_replaces_superseded_builds_only(self):
        old = table(
            dep_entry(), {**dep_entry(build="h2_9"), "filename": "dep-2.0-h2_9.conda"}
        )
        uploaded_pkg = {
            **dep_entry(payload="new"),
            "filename": "dep-2.0-h2_10.conda",
            "build_string": "h2_10",
        }
        other = {
            **dep_entry(name="other"),
            "build_string": "o_0",
            "filename": "other-2.0-o_0.conda",
        }
        # dep was not uploaded: both of its builds stay, the new package joins.
        merged = FP.merge_table(old, [other], {("other", "2.0", "linux-64")})
        self.assertEqual(
            sorted((p["name"], p["build_string"]) for p in merged["packages"]),
            [("dep", "h2_0"), ("dep", "h2_9"), ("other", "o_0")],
        )
        # Uploading dep replaces its superseded builds; other stays.
        merged = FP.merge_table(merged, [uploaded_pkg], {("dep", "2.0", "linux-64")})
        self.assertEqual(
            sorted(p["filename"] for p in merged["packages"]),
            ["dep-2.0-h2_10.conda", "other-2.0-o_0.conda"],
        )

    def test_decide_takes_the_published_archive_or_builds(self):
        channel = self.root / "channel"
        published = make_conda(channel, "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"})
        index(channel, published)
        entry = {
            **FP.sidecar_for(
                published, render(), self.recipe_dir, [table(dep_entry())], self.root
            ),
        }
        manifest = self.root / "manifest.json"
        manifest.write_text(json.dumps(table(dep_entry(), entry)))
        destination = self.root / "destination"
        decision = FP.decide(
            render(),
            self.recipe_dir,
            FP.tables_from(manifest),
            "pkg",
            "1.0",
            0,
            channel.as_uri(),
            destination,
            root=self.root,
        )
        self.assertEqual(decision["decision"], "skip")
        taken = destination / "linux-64" / "pkg-1.0-h1_0.conda"
        self.assertEqual(FP.sha256_file(taken), entry["sha256"])
        self.assertEqual(FP.load_json(FP.sidecar_path(taken)), entry)
        # A changed test file changes the inputs: rebuild and compare.
        (self.recipe_dir / "tests" / "smoke.sh").write_text("false\n")
        decision = FP.decide(
            render(),
            self.recipe_dir,
            FP.tables_from(manifest),
            "pkg",
            "1.0",
            0,
            channel.as_uri(),
            self.root / "d2",
            root=self.root,
        )
        self.assertEqual(decision["decision"], "build")
        self.assertEqual(decision["reason"], "inputs changed")
        # No published build of the identity: a new output is built.
        decision = FP.decide(
            render(number=1, string="h1_1"),
            self.recipe_dir,
            FP.tables_from(manifest),
            "pkg",
            "1.0",
            1,
            channel.as_uri(),
            self.root / "d3",
            root=self.root,
        )
        self.assertEqual(decision["reason"], "no published build of this identity")
        # An earlier run's archive is taken before the channel is asked.
        (self.recipe_dir / "tests" / "smoke.sh").write_text("true\n")
        cache = self.root / "cache"
        (cache / "linux-64").mkdir(parents=True)
        import shutil

        shutil.copy2(published, cache / "linux-64" / published.name)
        decision = FP.decide(
            render(),
            self.recipe_dir,
            FP.tables_from(manifest),
            "pkg",
            "1.0",
            0,
            "https://invalid.invalid/channel",
            self.root / "d4",
            cache,
            root=self.root,
        )
        self.assertEqual(decision["decision"], "skip")


if __name__ == "__main__":
    unittest.main()
