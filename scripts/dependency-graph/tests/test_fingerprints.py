"""Build-input fingerprints, payload hashes and the take-or-build decision."""

import importlib.util
import io
import json
import os
import subprocess
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError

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
    """A minimal repodata.json per subdirectory of a local channel."""
    for subdir in ("linux-64", "noarch"):
        packages = {}
        for archive in archives:
            if archive.parent.name != subdir:
                continue
            packages[archive.name] = {
                **FP.archive_info(archive),
                "sha256": FP.sha256_file(archive),
            }
        path = channel / subdir / "repodata.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(
            json.dumps({"info": {}, "packages": packages, "packages.conda": {}})
        )


def manifest_archive(directory: Path, table: dict, version: str) -> Path:
    """A devkit-manifest package carrying a fingerprint table."""
    import compression.zstd

    payload = zst_tar({"share/devkit/fingerprints.json": json.dumps(table).encode()})
    stem = f"devkit-manifest-{version}-noarch"
    index = {
        "name": "devkit-manifest",
        "version": version,
        "build": "noarch",
        "build_number": 0,
        "subdir": "noarch",
        "depends": [],
    }
    path = directory / "noarch" / f"{stem}.conda"
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as bundle:
        bundle.writestr("metadata.json", "{}")
        bundle.writestr(f"pkg-{stem}.tar.zst", payload)
        bundle.writestr(
            f"info-{stem}.tar.zst",
            zst_tar({"info/index.json": json.dumps(index).encode()}),
        )
    return path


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

    def test_compare_with_pinned_published_table(self):
        channel = self.root / "channel"
        old = make_conda(channel, "pkg", "1.0", 0, "h1_0", {"x": b"old"})
        baseline = self.root / "baseline.json"
        baseline.write_text(json.dumps(table(FP.archive_entry(old))))
        candidate = make_conda(
            self.root / "candidate", "pkg", "1.0", 1, "h1_1", {"x": b"new"}
        )
        FP.write_sidecar(candidate, FP.archive_entry(candidate))
        index(channel, candidate)

        report = FP.compare_published(
            candidate, baseline, channel.as_uri(), self.root / "old"
        )
        self.assertFalse(report["equal"])
        self.assertEqual([entry["path"] for entry in report["differences"]], ["x"])

        with patch.object(FP, "fetch") as fetch:
            FP.write_sidecar(old, FP.archive_entry(old))
            report = FP.compare_published(
                old, baseline, channel.as_uri(), self.root / "old"
            )
            self.assertTrue(report["equal"])
            fetch.assert_not_called()

        old.unlink()
        report = FP.compare_published(
            candidate, baseline, channel.as_uri(), self.root / "old"
        )
        self.assertFalse(report["equal"])
        self.assertEqual(report["differences"], [])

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
            [
                table(
                    {
                        **dep_entry(build="h2_1"),
                        "payload_hash": "payload-dep",
                        "sha256": "sha-dep-2",
                    }
                )
            ],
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
            [render(number=3, string="h1_3")],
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
        merged = FP.merge_table(
            old, [other, uploaded_pkg], {("other", "2.0", "linux-64", "o_0")}
        )
        self.assertEqual(
            sorted((p["name"], p["build_string"]) for p in merged["packages"]),
            [("dep", "h2_0"), ("dep", "h2_9"), ("other", "o_0")],
        )
        # Uploading dep replaces its superseded builds; other stays.
        merged = FP.merge_table(
            merged, [uploaded_pkg], {("dep", "2.0", "linux-64", "h2_10")}
        )
        self.assertEqual(
            sorted(p["filename"] for p in merged["packages"]),
            ["dep-2.0-h2_10.conda", "other-2.0-o_0.conda"],
        )

    def test_manifest_package_round_trips_through_a_channel(self):
        channel = self.root / "manifest-channel"
        table = {"schema": 1, "packages": [dep_entry()]}
        newest = manifest_archive(channel, table, "0.2000000000")
        manifest_archive(channel, {"schema": 1, "packages": []}, "0.1000000000")
        index(channel, newest, *sorted(channel.glob("noarch/*.conda")))
        output = self.root / "fingerprints.json"
        self.assertIs(FP.fetch_manifest(channel.as_uri(), output), output)
        self.assertEqual(FP.load_json(output), table)
        # Before the first publish there is nothing to fetch.
        empty = self.root / "empty"
        empty.mkdir()
        index(empty)
        self.assertIsNone(FP.fetch_manifest(empty.as_uri(), output))

    def test_merge_keeps_published_checksum_for_equal_bootstrap_archive(self):
        published = make_conda(
            self.root / "old", "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"}
        )
        rebuilt = make_conda(
            self.root / "rebuilt", "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"}
        )
        with zipfile.ZipFile(rebuilt, "a") as bundle:
            bundle.comment = b"different container bytes"
        entry = FP.archive_entry(published)
        rebuilt_entry = FP.archive_entry(rebuilt)
        self.assertNotEqual(entry["sha256"], rebuilt_entry["sha256"])
        merged = FP.merge_table(
            table(entry), [rebuilt_entry], {("pkg", "1.0", "linux-64", "h1_0")}
        )
        self.assertEqual(merged["packages"], [entry])

    def test_variant_config_follows_the_recipe_condition(self):
        # A recipe that selects its toolchain with the bare condition needs
        # the variant; one that reads it through the default filter does not.
        self.assertIsNone(FP.variant_config_for(self.recipe_dir, self.root))
        (self.recipe_dir / "recipe.yaml").write_text(
            "requirements:\n"
            "  build:\n"
            "    - if: sysroot_triplet == 'x86_64-conda-linux-gnu'\n"
            "      then:\n"
            "        - clang-23 23.1.*\n"
        )
        self.assertEqual(
            FP.variant_config_for(self.recipe_dir, self.root),
            self.root / "variants.yaml",
        )
        (self.recipe_dir / "recipe.yaml").write_text(
            "build:\n"
            "  script:\n"
            "    env:\n"
            '      SYSROOT_TRIPLET: "${{ sysroot_triplet }}"\n'
        )
        self.assertEqual(
            FP.variant_config_for(self.recipe_dir, self.root),
            self.root / "variants.yaml",
        )
        (self.recipe_dir / "recipe.yaml").write_text(
            "tests:\n"
            "  - script:\n"
            "      - echo ${{ sysroot_triplet | default('') }}\n"
        )
        self.assertIsNone(FP.variant_config_for(self.recipe_dir, self.root))

    def test_upload_plan_skips_equal_and_refuses_changed_builds(self):
        channel = self.root / "channel"
        published = make_conda(channel, "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"})
        index(channel, published)
        entry = FP.sidecar_for(
            published, [render()], self.recipe_dir, [table(dep_entry())], self.root
        )
        manifest = self.root / "manifest.json"
        manifest.write_text(json.dumps(table(entry)))
        tables = FP.tables_from(manifest)
        # The published archive itself is already published: nothing to upload.
        self.assertEqual(FP.upload_plan([published], tables), ([], []))
        # A rebuild with the same payload and other container bytes is the
        # same build, whatever its archive bytes are.
        import shutil
        import zipfile

        rebuilt = self.root / published.name
        shutil.copy2(published, rebuilt)
        with zipfile.ZipFile(rebuilt, "a") as bundle:
            bundle.comment = b"another build"
        self.assertEqual(FP.upload_plan([rebuilt], tables), ([], []))
        # Another payload under the same identity must not replace it.
        changed = make_conda(
            self.root / "changed", "pkg", "1.0", 0, "h1_0", {"bin/x": b"two"}
        )
        upload, conflicts = FP.upload_plan([changed], tables)
        self.assertEqual(upload, [])
        self.assertEqual(len(conflicts), 1)
        changed_depends = make_conda(
            self.root / "changed-depends",
            "pkg",
            "1.0",
            0,
            "h1_0",
            {"bin/x": b"one"},
            ["dep >=3"],
        )
        upload, conflicts = FP.upload_plan([changed_depends], tables)
        self.assertEqual(upload, [])
        self.assertEqual(len(conflicts), 1)
        # A new identity is uploaded.
        new = make_conda(self.root / "new", "pkg", "1.0", 1, "h1_1", {"bin/x": b"two"})
        self.assertEqual(FP.upload_plan([new], tables), ([new], []))

    def test_number_conflicts_name_builds_below_the_published_one(self):
        channel = self.root / "numbers"
        published = make_conda(channel, "pkg", "1.0", 7, "h1_7", {"bin/x": b"one"})
        index(channel, published)
        conflicts = FP.number_conflicts(
            channel.as_uri(),
            [
                {
                    "name": "pkg",
                    "version": "1.0",
                    "subdir": "linux-64",
                    "build_number": 7,
                },
                {
                    "name": "pkg",
                    "version": "1.0",
                    "subdir": "linux-64",
                    "build_number": 3,
                },
                {
                    "name": "pkg",
                    "version": "2.0",
                    "subdir": "linux-64",
                    "build_number": 0,
                },
            ],
        )
        self.assertEqual(len(conflicts), 1)
        self.assertIn("build 3 is below the published build 7", conflicts[0])

    def test_table_init_records_published_contents_without_guessing_inputs(self):
        channel = self.root / "init-channel"
        dep = make_conda(channel, "dep", "2.0", 0, "h2_0", {"lib/libdep.so": b"d"})
        pkg = make_conda(channel, "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"})
        newer = make_conda(channel, "pkg", "1.0", 1, "h1_1", {"bin/x": b"two"})
        index(channel, dep, pkg, newer)
        manifest = FP.table_init(channel.as_uri())
        entries = {e["filename"]: e for e in manifest["packages"]}
        self.assertEqual(set(entries), {dep.name, pkg.name, newer.name})
        self.assertEqual(entries[pkg.name]["payload_hash"], FP.payload_hash(pkg))
        self.assertIsNone(entries[pkg.name]["fingerprint"])
        FP.validate_manifest(channel.as_uri(), manifest)
        manifest["packages"] = [
            entry for entry in manifest["packages"] if entry["filename"] != newer.name
        ]
        with self.assertRaisesRegex(ValueError, "missing from manifest"):
            FP.validate_manifest(channel.as_uri(), manifest)

    def test_table_init_tolerates_only_superseded_missing_builds(self):
        channel = self.root / "stale-index"
        old = make_conda(channel, "pkg", "1.0", 0, "h1_0", {"bin/x": b"old"})
        new = make_conda(channel, "pkg", "1.0", 1, "h1_1", {"bin/x": b"new"})
        index(channel, old, new)
        fetch = FP.fetch

        def fetch_from_storage(url, destination):
            filename = url.rsplit("/", 1)[-1]
            if not (channel / "linux-64" / filename).exists():
                raise HTTPError(url, 404, "Not found", None, None)
            return fetch(url, destination)

        with patch.object(FP, "fetch", fetch_from_storage):
            old.unlink()
            self.assertEqual(
                FP.table_init(channel.as_uri())["packages"], [FP.archive_entry(new)]
            )
            new.unlink()
            with self.assertRaisesRegex(ValueError, new.name):
                FP.table_init(channel.as_uri())

    def test_manifest_drops_only_missing_superseded_archives(self):
        channel = self.root / "manifest-channel"
        old = make_conda(channel, "pkg", "2026b", 7, "h1_7", {"bin/x": b"old"})
        previous = make_conda(channel, "pkg", "2026c", 0, "h1_0", {"bin/x": b"prev"})
        current = make_conda(channel, "pkg", "2026c", 1, "h1_1", {"bin/x": b"new"})
        index(channel, old, previous, current)
        table = FP.table_init(channel.as_uri())

        index(channel, current)
        with self.assertRaisesRegex(ValueError, "missing from repodata"):
            FP.validate_manifest(channel.as_uri(), table)
        reconciled = FP.validate_manifest(channel.as_uri(), table, drop_superseded=True)
        self.assertEqual(reconciled["packages"], [FP.archive_entry(current)])

        index(channel, old, previous)
        with self.assertRaisesRegex(ValueError, "missing from repodata"):
            FP.validate_manifest(channel.as_uri(), table, drop_superseded=True)

        index(channel, old, previous, current)
        entry = next(row for row in table["packages"] if row["filename"] == old.name)
        entry["sha256"] = "different"
        with self.assertRaisesRegex(ValueError, "disagrees with repodata"):
            FP.validate_manifest(channel.as_uri(), table, drop_superseded=True)

    def test_decide_takes_the_published_archive_or_builds(self):
        channel = self.root / "channel"
        published = make_conda(channel, "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"})
        index(channel, published)
        entry = FP.sidecar_for(
            published, [render()], self.recipe_dir, [table(dep_entry())], self.root
        )
        manifest = self.root / "manifest.json"
        manifest.write_text(json.dumps(table(dep_entry(), entry)))
        destination = self.root / "destination"
        decision = FP.decide(
            [render()],
            self.recipe_dir,
            FP.tables_from(manifest),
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
            [render()],
            self.recipe_dir,
            FP.tables_from(manifest),
            channel.as_uri(),
            self.root / "d2",
            root=self.root,
        )
        self.assertEqual(decision["decision"], "build")
        self.assertEqual(decision["reason"], "no matching fingerprint for pkg 0")
        # No published build of the identity: a new output is built.
        decision = FP.decide(
            [render(number=1, string="h1_1")],
            self.recipe_dir,
            FP.tables_from(manifest),
            channel.as_uri(),
            self.root / "d3",
            root=self.root,
        )
        self.assertEqual(decision["reason"], "no matching fingerprint for pkg 1")
        # An earlier run's archive is taken before the channel is asked.
        (self.recipe_dir / "tests" / "smoke.sh").write_text("true\n")
        cache = self.root / "cache"
        (cache / "linux-64").mkdir(parents=True)
        import shutil

        shutil.copy2(published, cache / "linux-64" / published.name)
        decision = FP.decide(
            [render()],
            self.recipe_dir,
            FP.tables_from(manifest),
            "https://invalid.invalid/channel",
            self.root / "d4",
            cache,
            root=self.root,
        )
        self.assertEqual(decision["decision"], "skip")

    def test_decide_takes_an_equal_rebuild_with_other_container_bytes(self):
        # The payload is the identity: a rebuild that compares equal is taken
        # even when its archive bytes differ from the published one's.
        channel = self.root / "channel"
        published = make_conda(channel, "pkg", "1.0", 0, "h1_0", {"bin/x": b"one"})
        index(channel, published)
        entry = FP.sidecar_for(
            published, [render()], self.recipe_dir, [table(dep_entry())], self.root
        )
        manifest = self.root / "manifest.json"
        manifest.write_text(json.dumps(table(dep_entry(), entry)))
        import shutil
        import zipfile

        cache = self.root / "cache"
        (cache / "linux-64").mkdir(parents=True)
        rebuilt = cache / "linux-64" / published.name
        shutil.copy2(published, rebuilt)
        with zipfile.ZipFile(rebuilt, "a") as bundle:
            bundle.comment = b"another build"
        self.assertNotEqual(FP.sha256_file(rebuilt), entry["sha256"])
        self.assertEqual(FP.payload_hash(rebuilt), entry["payload_hash"])
        decision = FP.decide(
            [render()],
            self.recipe_dir,
            FP.tables_from(manifest),
            "https://invalid.invalid/channel",
            self.root / "destination",
            cache,
            root=self.root,
        )
        self.assertEqual(decision["decision"], "skip")
        self.assertEqual(
            FP.sha256_file(Path(decision["archives"][0])), FP.sha256_file(rebuilt)
        )

    def test_closure_cache_restores_two_fingerprints_for_the_same_filename(self):
        artifacts = self.root / "artifacts"
        artifacts.mkdir()
        gh = self.root / "gh"
        gh.write_text('#!/usr/bin/env bash\ncp "$ARTIFACTS/$5.tar.gz" "$7"\n')
        gh.chmod(0o755)
        cache = self.root / "cache"
        inputs = []
        for name, directory, payload in (
            ("closure-work-1-1", "channel", "initial"),
            ("closure-channel", "closure", "converged"),
        ):
            archive = make_conda(
                self.root / name / directory,
                "pkg",
                "1.0",
                0,
                "h1_0",
                {"bin/x": payload.encode()},
            )
            tables = [table(dep_entry(payload=payload))]
            entry = FP.sidecar_for(
                archive, [render()], self.recipe_dir, tables, self.root
            )
            sidecar = FP.write_sidecar(archive, entry)
            with tarfile.open(artifacts / f"{name}.tar.gz", "w:gz") as bundle:
                bundle.add(archive, f"{directory}/linux-64/{archive.name}")
                bundle.add(sidecar, f"{directory}/linux-64/{sidecar.name}")
            inputs.append((entry, tables))

        result = subprocess.run(
            [
                "bash",
                ROOT / "fetch-closure-cache.sh",
                "123",
                cache,
            ],
            env={
                **os.environ,
                "PATH": f"{self.root}:{os.environ['PATH']}",
                "ARTIFACTS": str(artifacts),
            },
            input="closure-work-1-1\nclosure-channel\n",
            text=True,
            capture_output=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("closure-work-1-1", result.stdout)
        self.assertIn("closure-channel", result.stdout)
        for entry, tables in inputs:
            with self.subTest(fingerprint=entry["fingerprint"]):
                result = FP.decide(
                    [render()],
                    self.recipe_dir,
                    tables,
                    "https://invalid.invalid/channel",
                    self.root / "destination",
                    cache,
                    root=self.root,
                )
                self.assertEqual(result["decision"], "skip")
                taken = Path(result["archives"][0])
                self.assertEqual(FP.sha256_file(taken), entry["sha256"])


if __name__ == "__main__":
    unittest.main()
