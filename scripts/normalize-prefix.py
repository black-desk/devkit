#!/usr/bin/env python3
"""Rewrite build-time paths and timestamps in a package archive to fixed values.

Rattler-build records the host prefix, which includes the build directory, in
paths.json and in text files, and replaces it with the install prefix at
installation time. The build directory varies between builds, so the archive
content varies too. conda-build uses a fixed placeholder for this; this script
applies the same idea after the build: every text file and every
paths.json prefix_placeholder is rewritten to FIXED_PLACEHOLDER, which the
installer then replaces with the install prefix. The placeholder does not need
to be long: conda-build pads it only for binary prefix replacement, and this
project disables binary relocation.

The info/ tar also records the build directory (rendered_recipe.yaml) and the
build time (index.json). Those fields are informational, so they are normalized
too; otherwise two builds in different directories produce different archives
even though their payloads compare equal.

Binary prefix placeholders are replaced with a fixed placeholder of the same
length. The installer replaces the placeholder with the install prefix and pads
it with null bytes to the placeholder length, so the length must not change.
"""

import argparse
import hashlib
import io
import json
import re
import sys
import tarfile
import zipfile
from pathlib import Path

import compression.zstd

FIXED_PLACEHOLDER = "/opt/devkit-placeholder"
FIXED_BUILD_DIR = "/opt/devkit-build"
FIXED_TIMESTAMP = "1980-01-01T00:00:00Z"
FIXED_MTIME = 315532800  # 1980-01-01, the ZIP epoch
ZIP_DATE_TIME = (1980, 1, 1, 0, 0, 0)
ZIP_EXTERNAL_ATTR = 0o20151000000


def fixed_binary_placeholder(length: int) -> bytes:
    """Return a same-length placeholder for a binary prefix."""
    base = FIXED_PLACEHOLDER.encode()
    if length < len(base):
        raise ValueError(f"binary placeholder is shorter than {FIXED_PLACEHOLDER!r}")
    return base + b"/" * (length - len(base))


def read_members(raw: bytes) -> dict[str, bytes]:
    members = {}
    with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
        for member in tar:
            if member.isfile():
                members[member.name] = tar.extractfile(member).read()
    return members


def rewrite_tar(
    raw: bytes, replacements: dict[str, tuple[bytes, bytes]]
) -> tuple[bytes, dict]:
    """Copy a tar, replacing the build prefix in the listed files.

    Text replacements change the file length. Binary replacements keep the
    original length so that the installer can pad the install prefix to the
    placeholder length.
    """
    hashes = {}
    hardlinks = {}
    output = io.BytesIO()
    with (
        tarfile.open(fileobj=io.BytesIO(raw), mode="r|") as source,
        tarfile.open(fileobj=output, mode="w|") as target,
    ):
        for member in source:
            content = source.extractfile(member) if member.isfile() else None
            member.mtime = FIXED_MTIME
            member.uid = member.gid = 0
            member.uname = member.gname = ""
            if member.name in replacements and member.isfile():
                old, new = replacements[member.name]
                data = content.read()
                if old not in data:
                    raise SystemExit(
                        f"error: prefix placeholder not found in {member.name}"
                    )
                data = data.replace(old, new)
                member.size = len(data)
                hashes[member.name] = (
                    hashlib.sha256(data).hexdigest(),
                    len(data),
                )
                content = io.BytesIO(data)
            elif member.islnk():
                hardlinks[member.name] = member.linkname
            target.addfile(member, content)
    for name, target_name in hardlinks.items():
        if target_name in hashes:
            hashes[name] = hashes[target_name]
    return output.getvalue(), hashes


def rewrite_info(name: str, data: bytes, output_dir: Path, build_dir: Path) -> bytes:
    """Normalize the informational build directory and timestamp in info/."""
    text = data.decode()
    if name == "info/index.json":
        text = re.sub(r'"timestamp":\s*\d+', f'"timestamp": {FIXED_MTIME * 1000}', text)
    elif name == "info/recipe/rendered_recipe.yaml":
        # Replace the longer path first when one is a prefix of the other.
        for old in sorted({str(build_dir), str(output_dir)}, key=len, reverse=True):
            text = text.replace(old, FIXED_BUILD_DIR)
        # The build directory name ends in the build timestamp.
        text = re.sub(r"rattler-build_[^/\s]+", "rattler-build", text)
        text = re.sub(
            r"^  timestamp: .*$", f"  timestamp: {FIXED_TIMESTAMP}", text, flags=re.M
        )
    return text.encode()


def normalize(
    archive: Path, output_dir: Path | None = None, build_dir: Path | None = None
) -> dict:
    with archive.open("rb") as stream:
        if stream.read(4) != b"PK\x03\x04":
            # Test fixtures and legacy .tar.bz2 archives are not .conda zips.
            print(f"warning: not a .conda zip, skipped: {archive}", file=sys.stderr)
            return {"archive": str(archive), "rewritten": 0, "skipped": True}
    if output_dir is None:
        # Archives live at <output-dir>/<subdir>/<archive>.
        output_dir = archive.resolve().parent.parent
    else:
        output_dir = output_dir.resolve()
    build_dir = build_dir.resolve() if build_dir is not None else output_dir
    with zipfile.ZipFile(archive) as package:
        metadata = package.read("metadata.json")
        pkg_name = next(n for n in package.namelist() if n.startswith("pkg-"))
        info_name = next(n for n in package.namelist() if n.startswith("info-"))
        pkg_raw = compression.zstd.decompress(package.read(pkg_name))
        info_raw = compression.zstd.decompress(package.read(info_name))

    info_members = read_members(info_raw)
    for name in ("info/index.json", "info/recipe/rendered_recipe.yaml"):
        if name in info_members:
            info_members[name] = rewrite_info(
                name, info_members[name], output_dir, build_dir
            )
    paths = json.loads(info_members["info/paths.json"])
    replacements = {}
    for entry in paths["paths"]:
        placeholder = entry.get("prefix_placeholder")
        if not placeholder:
            continue
        if entry.get("file_mode") != "text":
            try:
                new_placeholder = fixed_binary_placeholder(
                    len(placeholder.encode())
                ).decode()
            except ValueError as exc:
                raise SystemExit(
                    f"error: {exc} in {archive}: {entry['_path']}"
                ) from exc
        else:
            new_placeholder = FIXED_PLACEHOLDER
        replacements[entry["_path"]] = (placeholder.encode(), new_placeholder.encode())

    pkg_out, hashes = rewrite_tar(pkg_raw, replacements)
    for entry in paths["paths"]:
        path = entry["_path"]
        if path in hashes:
            entry["prefix_placeholder"] = replacements[path][1].decode()
            entry["sha256"], entry["size_in_bytes"] = hashes[path]

    info_members["info/paths.json"] = (json.dumps(paths, indent=2) + "\n").encode()
    # Rewrite the info tar with the updated paths.json; the other members are
    # copied unchanged.
    info_buffer = io.BytesIO()
    with (
        tarfile.open(fileobj=io.BytesIO(info_raw), mode="r|") as source,
        tarfile.open(fileobj=info_buffer, mode="w|") as target,
    ):
        for member in source:
            member.mtime = FIXED_MTIME
            member.uid = member.gid = 0
            member.uname = member.gname = ""
            if member.name in info_members and member.isfile():
                data = info_members[member.name]
                member.size = len(data)
                target.addfile(member, io.BytesIO(data))
            else:
                content = source.extractfile(member) if member.isfile() else None
                target.addfile(member, content)
    info_out = info_buffer.getvalue()

    temporary = archive.with_suffix(".normalized.conda")
    with zipfile.ZipFile(temporary, "w") as package:
        for name, data in (
            ("metadata.json", metadata),
            (pkg_name, compression.zstd.compress(pkg_out)),
            (info_name, compression.zstd.compress(info_out)),
        ):
            entry = zipfile.ZipInfo(name, date_time=ZIP_DATE_TIME)
            entry.compress_type = zipfile.ZIP_STORED
            entry.external_attr = ZIP_EXTERNAL_ATTR
            package.writestr(entry, data)
    temporary.chmod(archive.stat().st_mode)
    temporary.replace(archive)
    return {"archive": str(archive), "rewritten": len(hashes)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, nargs="+")
    parser.add_argument(
        "--output-dir",
        type=Path,
        help="build output directory (default: the archive's grandparent)",
    )
    parser.add_argument(
        "--build-dir",
        type=Path,
        help="fixed build directory used inside the namespace (default: --output-dir)",
    )
    args = parser.parse_args()
    for archive in args.archive:
        print(json.dumps(normalize(archive, args.output_dir, args.build_dir)))


if __name__ == "__main__":
    main()
