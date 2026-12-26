"""Build-input fingerprints and payload hashes; maintenance plan, phase 4.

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
    key = (entry["name"], entry["version"], entry["build_string"])
    if key in index["by_build"]:
        return index["by_build"][key]
    if entry["sha256"] in index["by_sha256"]:
        return index["by_sha256"][entry["sha256"]]
    url = entry.get("url") or ""
    if url.startswith("file://"):
        path = Path(url[len("file://") :].split("#")[0])
        if path.is_file():
            return payload_hash(path)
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
    replacing = {key[:3] for key in uploaded}
    packages = {
        key: entry for key, entry in packages.items() if key[:3] not in replacing
    }
    for entry in entries:
        key = (entry["name"], entry["version"], entry["subdir"], entry["build_string"])
        packages[key] = entry
    return {"schema": 1, "packages": [packages[key] for key in sorted(packages)]}


def published_entry(tables: list[dict], name: str, version: str, number: int):
    for table in tables:
        for entry in table.get("packages", []):
            if (
                entry["name"] == name
                and entry["version"] == version
                and entry["build_number"] == number
            ):
                return entry
    return None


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


def newest_published(channel: str, subdir: str, name: str, version: str):
    """The newest published build of a version, from the channel's repodata."""
    base = channel.rstrip("/")
    url = f"{base}/{subdir}/repodata.json"
    if base.startswith(("http://", "https://")):
        # The index is regenerated asynchronously; do not read a cached copy.
        url += f"?ts={time.time_ns()}"
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            repodata = json.load(response)
    except (urllib.error.URLError, OSError, ValueError):
        return None
    best = None
    for section in ("packages", "packages.conda"):
        for filename, info in (repodata.get(section) or {}).items():
            if info.get("name") != name or info.get("version") != version:
                continue
            if best is None or info["build_number"] > best["build_number"]:
                best = {**info, "filename": filename}
    return best


def newest_published_build(
    channel: str, subdir: str, name: str, version: str, number: int | None = None
):
    """The newest published build of a version, or the one with a given build
    number when the caller names it."""
    best = newest_published(channel, subdir, name, version)
    if best is None or (number is not None and best["build_number"] != number):
        return None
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
    best = newest_published_build(channel, subdir, name, version, number)
    if best is None:
        return None
    return fetch(f"{channel.rstrip('/')}/{subdir}/{best['filename']}", destination)


def sidecar_path(archive: Path) -> Path:
    return archive.with_name(archive.name + SIDECAR_SUFFIX)


def version_key(version: str) -> tuple:
    """A version as comparable numbers; the manifest's 0.<time> sorts by time."""
    return tuple(int(part) for part in re.findall(r"\d+", version))


def newest_of_name(channel: str, name: str):
    """The newest published build of a package, over every version."""
    best = None
    for subdir in ("linux-64", "noarch"):
        base = f"{channel.rstrip('/')}/{subdir}/repodata.json"
        if base.startswith(("http://", "https://")):
            base += f"?ts={time.time_ns()}"
        try:
            repodata = fetch_json(base)
        except (urllib.error.URLError, OSError, ValueError):
            continue
        for section in ("packages", "packages.conda"):
            for filename, info in (repodata.get(section) or {}).items():
                if info.get("name") != name:
                    continue
                key = version_key(info["version"])
                if best is None or key > best[0]:
                    best = (key, {**info, "filename": filename, "subdir": subdir})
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
    table = json.loads(read_member(archive, "fingerprints.json"))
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
    index = table_index(tables)
    upload = []
    conflicts = []
    for archive in archives:
        info = archive_info(archive)
        identity = f"{info['name']} {info['version']} {info['build']}"
        published = index["by_build"].get(
            (info["name"], info["version"], info["build"])
        )
        if published is None:
            upload.append(archive)
        elif payload_hash(archive) != published:
            conflicts.append(
                f"{archive.name} differs from the published build of {identity}"
            )
    return upload, conflicts


def recipe_dirs(root: Path = ROOT) -> list[Path]:
    return sorted(path.parent for path in (root / "recipes").glob("*/recipe.yaml"))


def variant_config_for(recipe_dir: Path, root: Path = ROOT):
    """The variant file the recipe is built with, as bootstrap.sh picks it.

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
        return root / "variants/result.yaml"
    return None


_REPODATA: dict[tuple[str, str], dict | None] = {}


def repodata(channel: str, subdir: str):
    """A subdirectory's repodata, fetched once per process."""
    key = (channel, subdir)
    if key not in _REPODATA:
        base = f"{channel.rstrip('/')}/{subdir}/repodata.json"
        if base.startswith(("http://", "https://")):
            # The index is regenerated asynchronously; do not read a cached copy.
            base += f"?ts={time.time_ns()}"
        try:
            _REPODATA[key] = fetch_json(base)
        except (urllib.error.URLError, OSError, ValueError):
            _REPODATA[key] = None
    return _REPODATA[key]


def published_build(channel: str, name: str, version: str):
    """(subdir, info) of the newest published build of a version, over both
    subdirectories, or None."""
    best = None
    for subdir in ("linux-64", "noarch"):
        rep = repodata(channel, subdir)
        for section in ("packages", "packages.conda"):
            for filename, info in ((rep or {}).get(section) or {}).items():
                if info.get("name") != name or info.get("version") != version:
                    continue
                candidate = {**info, "filename": filename}
                if best is None or info["build_number"] > best[1]["build_number"]:
                    best = (subdir, candidate)
    return best


def table_init(
    channel: str,
    rattler_build: str,
    directories: list[Path],
    root: Path = ROOT,
    work: Path | None = None,
) -> dict:
    """The table of a channel that has none: every published archive with its
    payload hash, and the fingerprint of every recipe whose identity is
    published, rendered against the channel the way the build would be.

    Dependencies enter the fingerprint by payload hash, so the table is built
    in two passes: the payload hashes of all published archives first, then the
    fingerprints, which look their dependencies up in that first pass.
    """
    import tempfile

    work = work or Path(tempfile.mkdtemp(prefix="devkit-table-init-"))
    entries: list[dict] = []
    renders: list[tuple[Path, dict]] = []
    for recipe_dir in directories:
        live = render(
            recipe_dir / "recipe.yaml",
            rattler_build,
            [channel],
            variant_config_for(recipe_dir, root),
        )
        for output in live:
            package = output["recipe"]["package"]["name"]
            version = output["recipe"]["package"]["version"]
            number = output["recipe"]["build"]["number"]
            best = published_build(channel, package, version)
            if best is None or best[1]["build_number"] != number:
                continue
            subdir, info = best
            archive = fetch(
                f"{channel.rstrip('/')}/{subdir}/{info['filename']}",
                work / subdir / info["filename"],
            )
            entries.append(
                {
                    "name": package,
                    "version": version,
                    "build_number": info["build_number"],
                    "build_string": info["build"],
                    "subdir": subdir,
                    "filename": archive.name,
                    "sha256": sha256_file(archive),
                    "payload_hash": payload_hash(archive),
                    "fingerprint": None,
                }
            )
            renders.append((recipe_dir, output))
    seeded = {"schema": 1, "packages": entries}
    for recipe_dir, output in renders:
        computed = fingerprint(output, recipe_dir, [seeded], root)
        if computed["fingerprint"] is None:
            raise ValueError(
                f"cannot fingerprint {output['recipe']['package']['name']}: "
                f"no payload hash for {computed['unknown']}"
            )
        package = output["recipe"]["package"]["name"]
        number = output["recipe"]["build"]["number"]
        for entry in entries:
            if entry["name"] == package and entry["build_number"] == number:
                entry["fingerprint"] = computed["fingerprint"]
    return {
        "schema": 1,
        "packages": sorted(
            entries, key=lambda e: (e["name"], e["version"], e["subdir"])
        ),
    }


def _untake(taken: list[str], reason: str) -> dict:
    for path in taken:
        Path(path).unlink(missing_ok=True)
        sidecar_path(Path(path)).unlink(missing_ok=True)
    return {"decision": "build", "reason": reason}


def decide(
    live: list[dict],
    recipe_dir: Path,
    tables: list[dict],
    published_channel: str,
    destination: Path,
    cache_dir: Path | None = None,
    root: Path = ROOT,
) -> dict:
    """skip: every output of the recipe has a published archive with the
    planned inputs, and the archives are placed in the destination. build:
    with the reason they cannot be taken. `live` is the recipe's render, which
    lists one entry per output."""
    taken = []
    for output in live:
        package = output["recipe"]["package"]["name"]
        version = output["recipe"]["package"]["version"]
        number = output["recipe"]["build"]["number"]
        computed = fingerprint(output, recipe_dir, tables, root)
        if computed["fingerprint"] is None:
            return _untake(taken, f"no payload hash for {computed['unknown']}")
        entry = published_entry(tables, package, version, number)
        if entry is None:
            return _untake(taken, f"no published build of {package} {number}")
        if entry["fingerprint"] != computed["fingerprint"]:
            return _untake(taken, f"inputs of {package} {number} changed")
        archive = destination / entry["subdir"] / entry["filename"]
        if cache_dir is not None:
            cached = cache_dir / entry["subdir"] / entry["filename"]
            if cached.is_file():
                archive.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(cached, archive)
        if not archive.is_file():
            fetched = fetch_published(
                published_channel,
                entry["subdir"],
                package,
                version,
                archive,
                number,
            )
            if fetched is None:
                return _untake(
                    taken, f"published archive of {package} {number} not found"
                )
        # The payload is the published identity; the container bytes of an
        # equal rebuild need not be the same.
        if (
            sha256_file(archive) != entry["sha256"]
            and payload_hash(archive) != entry["payload_hash"]
        ):
            archive.unlink()
            return _untake(taken, f"archive of {package} {number} does not match")
        write_sidecar(archive, entry)
        taken.append(str(archive))
    return {"decision": "skip", "archives": taken}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)

    p = sub.add_parser("payload", help="print the payload hash of an archive")
    p.add_argument("archive", type=Path)

    p = sub.add_parser("compare", help="compare two archives")
    p.add_argument("first", type=Path)
    p.add_argument("second", type=Path)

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
        "table-init", help="the table of a channel that has none, from live renders"
    )
    p.add_argument("--channel", required=True)
    p.add_argument("--root", type=Path, default=ROOT)
    p.add_argument("--recipe-dir", type=Path, action="append", default=[])
    p.add_argument("--output", type=Path, required=True)

    p = sub.add_parser("table-merge", help="the manifest after a publish")
    p.add_argument("--previous", type=Path)
    p.add_argument("--sidecars", type=Path, nargs="*", default=[])
    p.add_argument("--uploaded", type=Path, required=True, help="published manifest")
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
            return 1
        print(f"manifest: {len(load_json(table)['packages'])} package(s)")
        return 0
    if args.action == "table-init":
        directories = args.recipe_dir or recipe_dirs(args.root)
        table = table_init(args.channel, rattler_build, directories, args.root)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(table, indent=2, sort_keys=True) + "\n")
        print(f"manifest: {len(table['packages'])} package(s)")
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
            archive = fetch_published(
                args.channel,
                subdir,
                args.name,
                args.version,
                args.destination / subdir / "published.conda",
                args.number,
            )
            if archive is not None:
                print(archive)
                return 0
        return 1
    if args.action == "payload":
        print(payload_hash(args.archive))
    elif args.action == "compare":
        # The verdict is in the report; the caller decides what it means.
        print(json.dumps(compare(args.first, args.second), indent=2))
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
        sources = list(args.tables) + ([args.cache_dir] if args.cache_dir else [])
        decision = decide(
            live,
            recipe_dir,
            tables_from(*sources),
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
        uploaded = {
            (p["name"], p["version"], p["subdir"])
            for p in load_json(args.uploaded)["packages"]
        }
        table = merge_table(previous, entries, uploaded)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(table, indent=2, sort_keys=True) + "\n")
        print(f"manifest: {len(table['packages'])} package(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
