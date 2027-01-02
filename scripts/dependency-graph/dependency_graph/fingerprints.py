"""Build-input fingerprints and payload hashes.

F(P) = H(rendered recipe including number and string, the recipe's other
files, the variant, the global build inputs, and every dependency of the build
environment as (kind, name, version, payload hash)). A dependency enters by its
payload, not by its inputs: a dependency whose recipe changed but whose files
did not leaves every consumer's fingerprint unchanged. The build number is part
of the fingerprint because it is part of the archive: a cached archive with
another number cannot be published as this one. It does not propagate through
dependencies, which enter by payload.

An archive whose fingerprint equals the planned one would be reproduced by a
rebuild, so it is taken instead of built: the published one, an archive of an
earlier run, or the artifact of the merged pull request. The payload hash is
the digest compare-archives.py computes over the members outside info/.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.request
import zipfile
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[3]
COMPARE_ARCHIVES = ROOT / "scripts/compare-archives.py"
USER_AGENT = "devkit-fingerprints"
# The only scripts whose content reaches a package; see plan.GLOBAL_INPUTS.
GLOBAL_INPUT_FILES = (
    "scripts/build-package.sh",
    "scripts/build-in-namespace.sh",
    "scripts/normalize-timestamps.py",
)
KINDS = ("build", "host", "run")
SIDECAR_SUFFIX = ".fingerprint.json"
MANIFEST_PACKAGE = "devkit-manifest"
_COMPARE = None


def compare_archives_module():
    global _COMPARE
    if _COMPARE is None:
        spec = importlib.util.spec_from_file_location(
            "compare_archives", COMPARE_ARCHIVES
        )
        module = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(module)
        _COMPARE = module
    return _COMPARE


def canonical(data: Any) -> bytes:
    return json.dumps(data, sort_keys=True, separators=(",", ":")).encode()


def sha256_file(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def _tar_member(source, name: str, mode: str = "r:") -> bytes:
    with tarfile.open(fileobj=source, mode=mode) as tar:
        stream = tar.extractfile(tar.getmember(name))
        assert stream is not None
        return stream.read()


def read_member(archive: Path, name: str) -> bytes:
    """Read one member of a .conda or .tar.bz2 package archive."""
    if archive.name.endswith(".conda"):
        with zipfile.ZipFile(archive) as bundle:
            prefix = "info-" if name.startswith("info") else "pkg-"
            inner = next(n for n in bundle.namelist() if n.startswith(prefix))
            import compression.zstd

            raw = compression.zstd.decompress(bundle.read(inner))
        return _tar_member(io.BytesIO(raw), name)
    if archive.name.endswith(".tar.bz2"):
        with archive.open("rb") as stream:
            return _tar_member(stream, name, "r:bz2")
    raise ValueError(f"unsupported archive: {archive}")


def archive_info(archive: Path) -> dict:
    """The index of a package archive: name, version, build, depends."""
    return json.loads(read_member(archive, "info/index.json"))


def payload_hash(archive: Path) -> str:
    """The digest of the payload outside info/, as compare-archives sees it."""
    members = compare_archives_module().members(archive)
    return hashlib.sha256(canonical(members)).hexdigest()


def depends(archive: Path) -> list[str]:
    return sorted(archive_info(archive).get("depends", []))


def compare(first: Path, second: Path) -> dict:
    """Payload and declared run dependencies, the two published properties."""
    module = compare_archives_module()
    payload = module.compare(module.members(first), module.members(second))
    same_depends = depends(first) == depends(second)
    return {
        "payload_equal": payload["equal"],
        "depends_equal": same_depends,
        "equal": payload["equal"] and same_depends,
        "differences": payload["differences"],
    }


def compare_published(archive: Path, table: Path, channel: str, destination: Path):
    """Compare against the baseline chosen by Plan, even if repodata changes."""
    current = load_json(sidecar_path(archive))
    reference = max(
        (
            entry
            for entry in load_json(table)["packages"]
            if all(entry[key] == current[key] for key in ("subdir", "name", "version"))
        ),
        key=lambda entry: entry["build_number"],
        default=None,
    )
    if reference is None:
        return None
    payload_equal = current["payload_hash"] == reference["payload_hash"]
    depends_equal = current["depends"] == reference["depends"]
    report = {
        "equal": payload_equal and depends_equal,
        "payload_equal": payload_equal,
        "depends_equal": depends_equal,
        "differences": [],
    }
    if not payload_equal:
        # Fetch an exact old archive for the file-level report. If cleanup
        # removed it before taking the snapshot, the manifest still suffices
        # to establish the payload difference.
        filename = reference["filename"]
        path = destination / reference["subdir"] / filename
        try:
            fetch(f"{channel.rstrip('/')}/{reference['subdir']}/{filename}", path)
        except urllib.error.HTTPError as error:
            error.close()
            if error.code != 404:
                raise
        except urllib.error.URLError as error:
            if not isinstance(error.reason, FileNotFoundError):
                raise
        else:
            if sha256_file(path) != reference["sha256"]:
                raise ValueError(f"{filename} disagrees with the published baseline")
            report = compare(archive, path)
    return report


def normalized_render(render: dict) -> dict:
    """The parts of a render that identify the build it describes. Timestamps
    and directories differ between an archive and a live render."""
    recipe = render["recipe"]
    configuration = render.get("build_configuration") or {}
    return {
        "version": recipe["package"]["version"],
        "build_number": recipe["build"]["number"],
        "build_string": recipe["build"]["string"],
        "recipe": recipe,
        "variant": configuration.get("variant"),
        "variant_hash": (configuration.get("hash") or {}).get("hash"),
    }


def resolved_dependencies(render: dict) -> list[dict]:
    """The archives the build environment resolves to: build and host
    requirements and the run requirements the render lists with them. Test
    requirements are not part of the build environment."""
    resolved = []
    for kind in KINDS:
        section = (render.get("finalized_dependencies") or {}).get(kind) or {}
        for entry in section.get("resolved") or []:
            resolved.append(
                {
                    "kind": kind,
                    "name": entry["name"],
                    "version": entry["version"],
                    "build_string": entry["build"],
                    "sha256": entry["sha256"],
                    "url": entry.get("url"),
                }
            )
    return resolved


def recipe_files(recipe_dir: Path) -> dict:
    """Every file of a recipe except its READMEs, by content."""
    files = {}
    for path in sorted(recipe_dir.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        relative = path.relative_to(recipe_dir).as_posix()
        if relative == "README.md" or relative.endswith("/README.md"):
            continue
        files[relative] = sha256_file(path)
    return files


def global_inputs(root: Path = ROOT) -> dict:
    return {name: sha256_file(root / name) for name in GLOBAL_INPUT_FILES}


def load_json(path: Path) -> dict:
    return json.loads(path.read_text())


def tables_from(*sources) -> list[dict]:
    """Tables from manifest files, sidecar files and directories of them."""
    tables = []
    for source in sources:
        path = Path(source)
        if path.is_dir():
            for sidecar in sorted(path.rglob(f"*{SIDECAR_SUFFIX}")):
                tables.append({"packages": [load_json(sidecar)]})
        elif path.name.endswith(SIDECAR_SUFFIX):
            tables.append({"packages": [load_json(path)]})
        elif path.is_file():
            tables.append(load_json(path))
    return tables


def table_index(tables: list[dict]) -> dict:
    """Index tables by (name, version, build string) and by archive sha256."""
    by_build: dict[tuple, str] = {}
    by_sha256: dict[str, str] = {}
    for table in tables:
        for entry in table.get("packages", []):
            payload = entry.get("payload_hash")
            if not payload:
                continue
            by_build[(entry["name"], entry["version"], entry["build_string"])] = payload
            if entry.get("sha256"):
                by_sha256[entry["sha256"]] = payload
    return {"by_build": by_build, "by_sha256": by_sha256}


def payload_hash_of(entry: dict, index: dict) -> str | None:
    """The payload hash of a resolved dependency, or None when unknown.

    Tables record it for published and earlier archives. A seed package is
    recorded nowhere; the render resolved it from a local channel, so the hash
    is computed from that file.
    """
    checksum = entry.get("sha256")
    if checksum in index["by_sha256"]:
        return index["by_sha256"][checksum]
    url = entry.get("url") or ""
    if url.startswith("file://"):
        path = Path(url[len("file://") :].split("#")[0])
        if path.is_file():
            return payload_hash(path)
    if checksum is None:
        key = (entry["name"], entry["version"], entry["build_string"])
        return index["by_build"].get(key)
    return None


def fingerprint(
    render: dict, recipe_dir: Path, tables: list[dict], root: Path = ROOT
) -> dict:
    """The fingerprint of the build a render describes, or None with the
    dependencies whose payload hash no table records."""
    index = table_index(tables)
    dependencies = []
    for entry in resolved_dependencies(render):
        payload = payload_hash_of(entry, index)
        if payload is None:
            return {
                "fingerprint": None,
                "unknown": f"{entry['name']} {entry['version']} {entry['build_string']}",
            }
        dependencies.append([entry["kind"], entry["name"], entry["version"], payload])
    inputs = {
        **normalized_render(render),
        "files": recipe_files(recipe_dir),
        "global": global_inputs(root),
        "dependencies": sorted(dependencies),
    }
    return {
        "fingerprint": hashlib.sha256(canonical(inputs)).hexdigest(),
        "inputs": inputs,
    }


def output_render(live: list[dict], name: str) -> dict:
    """The render of one output of a recipe that may have several."""
    for output in live:
        if output["recipe"]["package"]["name"] == name:
            return output
    raise ValueError(f"the recipe renders no output named {name}")


def sidecar_for(
    archive: Path,
    live: list[dict],
    recipe_dir: Path,
    tables: list[dict],
    root: Path = ROOT,
) -> dict:
    """Everything the manifest records about one built archive."""
    info = archive_info(archive)
    computed = fingerprint(output_render(live, info["name"]), recipe_dir, tables, root)
    if computed["fingerprint"] is None:
        raise ValueError(
            f"cannot fingerprint {archive.name}: no payload hash for {computed['unknown']}"
        )
    return {
        "name": info["name"],
        "version": info["version"],
        "build_number": info["build_number"],
        "build_string": info["build"],
        "subdir": info.get("subdir"),
        "filename": archive.name,
        "sha256": sha256_file(archive),
        "payload_hash": payload_hash(archive),
        "depends": sorted(info.get("depends", [])),
        "fingerprint": computed["fingerprint"],
    }


def write_sidecar(archive: Path, sidecar: dict) -> Path:
    path = archive.with_name(archive.name + SIDECAR_SUFFIX)
    path.write_text(json.dumps(sidecar, indent=2, sort_keys=True) + "\n")
    return path


def merge_table(previous: dict | None, entries: list[dict], uploaded: set) -> dict:
    """The table of the channel after a publish: the uploaded entries
    replace the superseded builds of their (name, version, subdir) and every
    other entry stays, which is exactly what the cleanup deletes."""
    packages = {}
    for entry in (previous or {}).get("packages", []):
        key = (entry["name"], entry["version"], entry["subdir"], entry["build_string"])
        packages[key] = entry
    replacements = {}
    for entry in entries:
        key = (entry["name"], entry["version"], entry["subdir"], entry["build_string"])
        if key in uploaded:
            published = packages.get(key)
            if published is None:
                replacements[key] = entry
                continue
            if not same_contents(entry, published):
                raise ValueError(
                    f"{entry['filename']} differs from the published build"
                )
            # The uploader keeps equal existing archives and their exact bytes.
            replacements[key] = {
                **published,
                "fingerprint": entry["fingerprint"] or published["fingerprint"],
            }
        elif (
            key in packages
            and entry["fingerprint"]
            and same_contents(entry, packages[key])
        ):
            # An equal rebuild establishes a new input fingerprint for the
            # existing archive. Keep its published checksum for future solves.
            packages[key] = {**packages[key], "fingerprint": entry["fingerprint"]}
    if uploaded != replacements.keys():
        raise ValueError(
            f"missing sidecars for {sorted(uploaded - replacements.keys())}"
        )
    replacing = {key[:3] for key in uploaded}
    packages = {
        key: entry for key, entry in packages.items() if key[:3] not in replacing
    }
    packages.update(replacements)
    return {"schema": 1, "packages": [packages[key] for key in sorted(packages)]}


def cached_entry(
    tables: list[dict], name: str, version: str, number: int, fingerprint: str
):
    for table in tables:
        for entry in table.get("packages", []):
            if (
                entry["name"] == name
                and entry["version"] == version
                and entry["build_number"] == number
                and entry["fingerprint"] == fingerprint
            ):
                return entry
    return None


def same_contents(first: dict, second: dict) -> bool:
    return first["sha256"] == second["sha256"] or (
        first["payload_hash"] == second["payload_hash"]
        and "depends" in first
        and first["depends"] == second.get("depends")
    )


def matches_archive(archive: Path, entry: dict) -> bool:
    return sha256_file(archive) == entry["sha256"] or (
        "depends" in entry
        and depends(archive) == entry["depends"]
        and payload_hash(archive) == entry["payload_hash"]
    )


def render(
    recipe: Path,
    rattler_build: str,
    channels: list[str],
    variant_config: Path | None,
    target_platform: str = "linux-64",
) -> dict:
    """Render a recipe with its solved dependencies, as the build will."""
    command = [
        rattler_build,
        "build",
        "--recipe",
        str(recipe),
        "--render-only",
        "--with-solve",
        "--target-platform",
        target_platform,
        "--no-config",
        "--channel-priority",
        "strict",
        "--output-dir",
        os.environ.get("DEVKIT_RENDER_DIR", "/tmp/devkit-fingerprints-render"),
    ]
    if variant_config is not None:
        command += ["--variant-config", str(variant_config)]
    for channel in channels:
        command += ["--channel", channel]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError(
            f"failed to render {recipe} (exit {result.returncode}):\n{result.stderr[-2000:]}"
        )
    return json.loads(result.stdout)


def fetch(url: str, destination: Path) -> Path:
    destination.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=600) as response:
        with destination.open("wb") as stream:
            shutil.copyfileobj(response, stream)
    return destination


def newest_published(
    channel: str, subdir: str, name: str, version: str, number: int | None = None
):
    """The newest published build of a version, from the channel's repodata."""
    base = channel.rstrip("/")
    url = f"{base}/{subdir}/repodata.json"
    if base.startswith(("http://", "https://")):
        # The index is regenerated asynchronously; do not read a cached copy.
        url += f"?ts={time.time_ns()}"
    repodata = fetch_json(url)
    best = None
    for section in ("packages", "packages.conda"):
        for filename, info in (repodata.get(section) or {}).items():
            if info.get("name") != name or info.get("version") != version:
                continue
            if number is not None and info["build_number"] != number:
                continue
            if best is None or info["build_number"] > best["build_number"]:
                best = {**info, "filename": filename}
    return best


def fetch_published(
    channel: str,
    subdir: str,
    name: str,
    version: str,
    destination: Path,
    number: int | None = None,
):
    """Download the newest published build of a version, or a given build."""
    best = newest_published(channel, subdir, name, version, number)
    if best is None:
        return None
    return fetch(f"{channel.rstrip('/')}/{subdir}/{best['filename']}", destination)


def sidecar_path(archive: Path) -> Path:
    return archive.with_name(archive.name + SIDECAR_SUFFIX)


def version_key(version: str) -> tuple:
    """A version as comparable numbers; the manifest's 0.<time> sorts by time."""
    return tuple(int(part) for part in re.findall(r"\d+", version))


def newest_of_name(channel: str, name: str):
    """The newest published version of a noarch package."""
    best = None
    base = f"{channel.rstrip('/')}/noarch/repodata.json"
    if base.startswith(("http://", "https://")):
        base += f"?ts={time.time_ns()}"
    repodata = fetch_json(base)
    for section in ("packages", "packages.conda"):
        for filename, info in (repodata.get(section) or {}).items():
            if info.get("name") != name:
                continue
            key = version_key(info["version"])
            if best is None or key > best[0]:
                best = (key, {**info, "filename": filename, "subdir": "noarch"})
    return best[1] if best else None


def fetch_json(url: str):
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=120) as response:
        return json.load(response)


def fetch_manifest(channel: str, output: Path) -> Path | None:
    """The published fingerprint table, or None before the first publish."""
    best = newest_of_name(channel, MANIFEST_PACKAGE)
    if best is None:
        return None
    archive = fetch(
        f"{channel.rstrip('/')}/{best['subdir']}/{best['filename']}",
        output.with_suffix(".conda"),
    )
    table = json.loads(read_member(archive, "share/devkit/fingerprints.json"))
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(table, indent=2, sort_keys=True) + "\n")
    archive.unlink()
    return output


def number_conflicts(channel: str, uploaded: list[dict]) -> list[str]:
    """Uploaded builds whose version already has a higher build published."""
    conflicts = []
    for entry in uploaded:
        newest = newest_published(
            channel, entry["subdir"], entry["name"], entry["version"]
        )
        build = entry.get("build_number")
        if build is None:
            continue
        if newest is not None and newest["build_number"] > build:
            conflicts.append(
                f"{entry['name']} {entry['version']} build {build} is below the "
                f"published build {newest['build_number']}"
            )
    return conflicts


def upload_plan(
    archives: list[Path], tables: list[dict]
) -> tuple[list[Path], list[str]]:
    """The archives to upload, and the conflicts with published builds.

    An archive whose identity the table records with the same payload is
    already published and is left out. One with another payload must not be
    uploaded over it: the channel would hold a build that differs from the
    one this tree verified.
    """
    published = {
        (entry["subdir"], entry["filename"]): entry
        for table in tables
        for entry in table.get("packages", [])
    }
    upload = []
    conflicts = []
    for archive in archives:
        info = archive_info(archive)
        entry = published.get((info["subdir"], archive.name))
        if entry is None:
            upload.append(archive)
        elif not matches_archive(archive, entry):
            conflicts.append(f"{archive.name} differs from the published build")
    return upload, conflicts


def variant_config_for(recipe_dir: Path, root: Path = ROOT):
    """The variant file the recipe is built with, as the closure iteration picks it.

    A recipe that selects its toolchain with `if: sysroot_triplet == ...`, or
    reads the variant without the `default` filter, has no value for it unless
    one is given; the recipes that only use it through that filter render
    without one, as ordinary recipes do. Reading the usage from the recipe
    keeps the list in one place.
    """
    text = (recipe_dir / "recipe.yaml").read_text()
    if re.search(r"\bif:\s*sysroot_triplet\s*==", text) or re.search(
        r"\$\{\{\s*sysroot_triplet\s*\}\}", text
    ):
        return root / "variants.yaml"
    return None


def channel_packages(channel: str):
    for subdir in ("linux-64", "noarch"):
        url = f"{channel.rstrip('/')}/{subdir}/repodata.json"
        if url.startswith(("http://", "https://")):
            url += f"?ts={time.time_ns()}"
        repodata = fetch_json(url)
        for section in ("packages", "packages.conda"):
            for filename, info in (repodata.get(section) or {}).items():
                if info["name"] != MANIFEST_PACKAGE:
                    yield subdir, filename, info


def archive_entry(archive: Path) -> dict:
    info = archive_info(archive)
    return {
        "name": info["name"],
        "version": info["version"],
        "build_number": info["build_number"],
        "build_string": info["build"],
        "subdir": info["subdir"],
        "filename": archive.name,
        "sha256": sha256_file(archive),
        "payload_hash": payload_hash(archive),
        "depends": sorted(info.get("depends", [])),
        "fingerprint": None,
    }


def table_init(channel: str) -> dict:
    """Record published contents without asserting how they were built."""
    entries = []
    indexed = list(channel_packages(channel))
    newest = latest_build_numbers(indexed)
    with tempfile.TemporaryDirectory(prefix="devkit-table-init-") as directory:
        for subdir, filename, info in indexed:
            try:
                archive = fetch(
                    f"{channel.rstrip('/')}/{subdir}/{filename}",
                    Path(directory) / filename,
                )
            except urllib.error.HTTPError as error:
                group = (subdir, info["name"], info["version"])
                error.close()
                # Storage can delete an old build before the index drops it.
                if error.code == 404 and info["build_number"] < newest[group]:
                    continue
                raise ValueError(
                    f"cannot fetch published archive {subdir}/{filename}: {error}"
                ) from error
            entry = archive_entry(archive)
            if info.get("sha256") and entry["sha256"] != info["sha256"]:
                raise ValueError(f"{filename}: published archive checksum mismatch")
            entries.append(entry)
            archive.unlink()
    return {
        "schema": 1,
        "packages": sorted(entries, key=lambda e: (e["subdir"], e["filename"])),
    }


def latest_build_numbers(indexed):
    newest = {}
    for subdir, _, info in indexed:
        group = (subdir, info["name"], info["version"])
        newest[group] = max(newest.get(group, -1), info["build_number"])
    return newest


def validate_manifest(
    channel: str, table: dict, *, drop_superseded: bool = False
) -> dict:
    """Validate published identities and return the records still indexed."""
    from rattler import Version

    packages = list(channel_packages(channel))
    indexed = {(subdir, filename): info for subdir, filename, info in packages}
    recorded = set()
    available = []
    newest = latest_build_numbers(packages)
    latest = {}
    if drop_superseded:
        for subdir, _, info in packages:
            package = (subdir, info["name"])
            rank = (Version(info["version"]), info["build_number"])
            if package not in latest or rank > latest[package]:
                latest[package] = rank
    for entry in table["packages"]:
        key = (entry["subdir"], entry["filename"])
        if key in recorded:
            raise ValueError(f"duplicate manifest entry for {key}")
        recorded.add(key)
        info = indexed.get(key)
        if info is None:
            # Drop superseded identities before planning or reusing archives.
            published = latest.get((entry["subdir"], entry["name"]))
            if (
                published is not None
                and (Version(entry["version"]), entry["build_number"]) < published
            ):
                continue
            raise ValueError(f"published archive missing from repodata: {key}")
        if (
            entry["name"],
            entry["version"],
            entry["build_string"],
            entry["build_number"],
            entry["depends"],
        ) != (
            info["name"],
            info["version"],
            info["build"],
            info["build_number"],
            sorted(info.get("depends", [])),
        ) or (
            info.get("sha256") and entry["sha256"] != info["sha256"]
        ):
            raise ValueError(f"manifest disagrees with repodata for {key}")
        available.append(entry)
    for key, info in indexed.items():
        group = (key[0], info["name"], info["version"])
        # Repodata may still list superseded builds while cleanup propagates.
        if info["build_number"] == newest[group] and key not in recorded:
            raise ValueError(f"published archive missing from manifest: {key}")
    return {**table, "packages": available}


def decide(
    live: list[dict],
    recipe_dir: Path,
    tables: list[dict],
    published_channel: str,
    destination: Path,
    cache_dir: Path | None = None,
    root: Path = ROOT,
) -> dict:
    """skip: every output of the recipe has an archive with the
    planned inputs, and the archives are placed in the destination. build:
    with the reason they cannot be taken. `live` is the recipe's render, which
    lists one entry per output."""
    # History supplies candidates. The solver only sees the current channels,
    # so historical sidecars cannot describe the dependencies it resolved.
    candidates = tables + tables_from(cache_dir) if cache_dir else tables
    taken = []
    with tempfile.TemporaryDirectory(prefix="devkit-take-") as directory:
        for output in live:
            package = output["recipe"]["package"]["name"]
            version = output["recipe"]["package"]["version"]
            number = output["recipe"]["build"]["number"]
            computed = fingerprint(output, recipe_dir, tables, root)
            value = computed["fingerprint"]
            if value is None:
                return {
                    "decision": "build",
                    "reason": f"no payload hash for {computed['unknown']}",
                }
            entry = cached_entry(candidates, package, version, number, value)
            if entry is None:
                return {
                    "decision": "build",
                    "reason": f"no matching fingerprint for {package} {number}",
                }
            relative = Path(entry["subdir"]) / entry["filename"]
            destination_archive = destination / relative
            sources = [destination_archive]
            if cache_dir is not None:
                sources.extend((cache_dir / value / relative, cache_dir / relative))
            source = next(
                (p for p in sources if p.is_file() and matches_archive(p, entry)), None
            )
            if source is None:
                source = fetch_published(
                    published_channel,
                    entry["subdir"],
                    package,
                    version,
                    Path(directory) / relative,
                    number,
                )
                if source is None or not matches_archive(source, entry):
                    return {
                        "decision": "build",
                        "reason": f"no matching archive for {package} {number}",
                    }
            taken.append((source, destination_archive, entry))
        for source, archive, entry in taken:
            if source != archive:
                archive.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, archive)
            # Equal container contents can come from a different archive.
            write_sidecar(archive, {**entry, "sha256": sha256_file(archive)})
    return {"decision": "skip", "archives": [str(archive) for _, archive, _ in taken]}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)

    p = sub.add_parser("payload", help="print the payload hash of an archive")
    p.add_argument("archive", type=Path)

    p = sub.add_parser("compare", help="compare two archives")
    p.add_argument("first", type=Path)
    p.add_argument("second", type=Path)

    p = sub.add_parser(
        "compare-published", help="compare with the plan's published table"
    )
    p.add_argument("archive", type=Path)
    p.add_argument("--table", type=Path, required=True)
    p.add_argument("--channel", required=True)
    p.add_argument("--destination", type=Path, required=True)

    p = sub.add_parser(
        "fetch-published", help="download the newest published build of a version"
    )
    p.add_argument("--channel", required=True)
    p.add_argument("--name", required=True)
    p.add_argument("--version", required=True)
    p.add_argument("--number", type=int, help="a given build instead of the newest")
    p.add_argument("--destination", type=Path, required=True)

    p = sub.add_parser(
        "sidecar", help="fingerprint a built archive from a fresh render"
    )
    p.add_argument("--archive", type=Path, required=True)
    p.add_argument("--recipe-dir", type=Path, required=True)
    p.add_argument("--variant-config", type=Path)
    p.add_argument("--channel", action="append", default=[])
    p.add_argument("--tables", nargs="*", default=[], help="manifests or sidecars")

    p = sub.add_parser(
        "decide", help="whether a planned build can take existing archives instead"
    )
    p.add_argument("--recipe-dir", type=Path, required=True)
    p.add_argument("--variant-config", type=Path)
    p.add_argument("--channel", action="append", default=[])
    p.add_argument("--published-channel", required=True)
    p.add_argument("--tables", nargs="*", default=[])
    p.add_argument("--cache-dir", type=Path, help="archives of earlier runs")
    p.add_argument("--destination", type=Path, required=True)

    p = sub.add_parser(
        "fetch-manifest", help="download the published fingerprint table"
    )
    p.add_argument("--channel", required=True)
    p.add_argument("--output", type=Path, required=True)

    p = sub.add_parser(
        "check-numbers", help="uploaded builds below a published build of the version"
    )
    p.add_argument("--channel", required=True)
    p.add_argument("--manifest", type=Path, required=True)

    p = sub.add_parser(
        "upload-plan", help="archives to upload, refusing changed published builds"
    )
    p.add_argument("--tables", nargs="*", default=[])
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("archives", type=Path, nargs="+")

    p = sub.add_parser(
        "table-init", help="record the contents of the published channel"
    )
    p.add_argument("--channel", required=True)
    p.add_argument("--output", type=Path, required=True)

    p = sub.add_parser("validate-manifest", help="check the table against repodata")
    p.add_argument("--channel", required=True)
    p.add_argument("--table", type=Path, required=True)
    p.add_argument(
        "--drop-superseded", action="store_true", help="allow missing old archives"
    )
    p.add_argument("--output", type=Path, help="write the validated live entries")

    p = sub.add_parser("table-merge", help="the manifest after a publish")
    p.add_argument("--previous", type=Path)
    p.add_argument("--sidecars", type=Path, nargs="*", default=[])
    p.add_argument("--uploaded", type=Path, required=True, help="published manifest")
    p.add_argument(
        "--archive-dir", type=Path, help="publication archives without sidecars"
    )
    p.add_argument("--output", type=Path, required=True)

    args = parser.parse_args(argv)
    rattler_build = os.environ.get("RATTLER_BUILD") or shutil.which("rattler-build")
    if not rattler_build:
        print("error: rattler-build not found", file=sys.stderr)
        return 2

    if args.action == "fetch-manifest":
        table = fetch_manifest(args.channel, args.output)
        if table is None:
            print("error: no published manifest", file=sys.stderr)
            return 3
        print(f"manifest: {len(load_json(table)['packages'])} package(s)")
        return 0
    if args.action == "table-init":
        table = table_init(args.channel)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(table, indent=2, sort_keys=True) + "\n")
        print(f"manifest: {len(table['packages'])} package(s)")
        return 0
    if args.action == "validate-manifest":
        table = validate_manifest(
            args.channel, load_json(args.table), drop_superseded=args.drop_superseded
        )
        if args.output:
            with tempfile.TemporaryDirectory(dir=args.output.parent) as directory:
                temporary = Path(directory) / args.output.name
                temporary.write_text(json.dumps(table, indent=2, sort_keys=True) + "\n")
                temporary.replace(args.output)
        return 0
    if args.action == "check-numbers":
        conflicts = number_conflicts(args.channel, load_json(args.manifest)["packages"])
        for line in conflicts:
            print(line, file=sys.stderr)
        return 1 if conflicts else 0
    if args.action == "upload-plan":
        upload, conflicts = upload_plan(args.archives, tables_from(*args.tables))
        for line in conflicts:
            print(line, file=sys.stderr)
        if conflicts:
            return 1
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text("".join(f"{archive}\n" for archive in upload))
        print(
            f"upload: {len(upload)} archive(s); already published: "
            f"{len(args.archives) - len(upload)}"
        )
        return 0
    if args.action == "fetch-published":
        for subdir in ("linux-64", "noarch"):
            best = newest_published(
                args.channel, subdir, args.name, args.version, args.number
            )
            if best is not None:
                filename = best["filename"]
                archive = fetch(
                    f"{args.channel.rstrip('/')}/{subdir}/{filename}",
                    args.destination / subdir / filename,
                )
                print(archive)
                return 0
        return 3
    if args.action == "payload":
        print(payload_hash(args.archive))
    elif args.action == "compare":
        # The verdict is in the report; the caller decides what it means.
        print(json.dumps(compare(args.first, args.second), indent=2))
    elif args.action == "compare-published":
        report = compare_published(
            args.archive, args.table, args.channel, args.destination
        )
        if report is None:
            return 3
        print(json.dumps(report, indent=2))
    elif args.action == "sidecar":
        recipe_dir = args.recipe_dir.resolve()
        live = render(
            recipe_dir / "recipe.yaml", rattler_build, args.channel, args.variant_config
        )
        sidecar = sidecar_for(args.archive, live, recipe_dir, tables_from(*args.tables))
        path = write_sidecar(args.archive, sidecar)
        print(json.dumps({"sidecar": str(path), **sidecar}, indent=2))
    elif args.action == "decide":
        recipe_dir = args.recipe_dir.resolve()
        live = render(
            recipe_dir / "recipe.yaml", rattler_build, args.channel, args.variant_config
        )
        decision = decide(
            live,
            recipe_dir,
            tables_from(*args.tables),
            args.published_channel,
            args.destination,
            args.cache_dir,
        )
        print(json.dumps(decision, indent=2))
        return 0
    elif args.action == "table-merge":
        previous = load_json(args.previous) if args.previous else None
        tables = tables_from(*args.sidecars)
        entries = [e for table in tables for e in table["packages"]]
        manifest = load_json(args.uploaded)["packages"]
        if args.archive_dir is not None:
            covered = {(entry["subdir"], entry["filename"]) for entry in entries}
            for item in manifest:
                if (item["subdir"], item["filename"]) not in covered:
                    # The legacy bootstrap stages do not record build fingerprints.
                    entries.append(
                        archive_entry(
                            args.archive_dir / item["subdir"] / item["filename"]
                        )
                    )
        uploaded = {
            (p["name"], p["version"], p["subdir"], p["build"]) for p in manifest
        }
        table = merge_table(previous, entries, uploaded)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(table, indent=2, sort_keys=True) + "\n")
        print(f"manifest: {len(table['packages'])} package(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
