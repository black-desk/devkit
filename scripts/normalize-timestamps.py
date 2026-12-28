#!/usr/bin/env python3
"""Normalize build timestamps in a package archive to fixed values.

Rattler-build records the build time in info/index.json, in
info/recipe/rendered_recipe.yaml and in the modification times of the archive
members. Those fields are informational, but they still make two otherwise
equal archives differ, so they are set to 1980-01-01, the ZIP epoch.

This is the only normalization. Every package is built at a fixed path inside a
mount namespace, so the build prefix that rattler-build records as the
install-time placeholder in paths.json and in text files is already identical
for every build. The installer replaces that placeholder with the install
prefix, so no post-build path rewriting is needed.

Rattler-build also sets SOURCE_DATE_EPOCH to the build time. A recipe whose
tools embed a build date must set a stable value before running those tools.
This pass changes archive timestamps and leaves compiled content alone.
"""

import argparse
import io
import json
import re
import sys
import tarfile
import zipfile
from pathlib import Path

import compression.zstd

FIXED_TIMESTAMP = "1980-01-01T00:00:00Z"
FIXED_MTIME = 315532800  # 1980-01-01, the ZIP epoch
ZIP_DATE_TIME = (1980, 1, 1, 0, 0, 0)
ZIP_EXTERNAL_ATTR = 0o20151000000


def read_members(raw: bytes) -> dict[str, bytes]:
    members = {}
    with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
        for member in tar:
            if member.isfile():
                members[member.name] = tar.extractfile(member).read()
    return members


def rewrite_tar(raw: bytes, contents: dict[str, bytes] | None = None) -> bytes:
    """Copy a tar, fixing member metadata and replacing the listed contents."""
    output = io.BytesIO()
    with (
        tarfile.open(fileobj=io.BytesIO(raw), mode="r|") as source,
        tarfile.open(fileobj=output, mode="w|") as target,
    ):
        for member in source:
            member.mtime = FIXED_MTIME
            member.uid = member.gid = 0
            member.uname = member.gname = ""
            if contents and member.name in contents and member.isfile():
                data = contents[member.name]
                member.size = len(data)
                target.addfile(member, io.BytesIO(data))
            else:
                content = source.extractfile(member) if member.isfile() else None
                target.addfile(member, content)
    return output.getvalue()


def rewrite_info(name: str, data: bytes) -> bytes:
    """Normalize the informational timestamp in info/."""
    text = data.decode()
    if name == "info/index.json":
        text = re.sub(
            r'"timestamp":\s*\d+',
            f'"timestamp": {FIXED_MTIME * 1000}',
            text,
        )
    elif name == "info/recipe/rendered_recipe.yaml":
        text = re.sub(
            r"^  timestamp: .*$", f"  timestamp: {FIXED_TIMESTAMP}", text, flags=re.M
        )
    return text.encode()


def normalize(archive: Path) -> dict:
    with archive.open("rb") as stream:
        if stream.read(4) != b"PK\x03\x04":
            # Test fixtures and legacy .tar.bz2 archives are not .conda zips.
            print(f"warning: not a .conda zip, skipped: {archive}", file=sys.stderr)
            return {"archive": str(archive), "skipped": True}
    with zipfile.ZipFile(archive) as package:
        metadata = package.read("metadata.json")
        pkg_name = next(n for n in package.namelist() if n.startswith("pkg-"))
        info_name = next(n for n in package.namelist() if n.startswith("info-"))
        pkg_raw = compression.zstd.decompress(package.read(pkg_name))
        info_raw = compression.zstd.decompress(package.read(info_name))

    info_members = read_members(info_raw)
    changed = {}
    for name in ("info/index.json", "info/recipe/rendered_recipe.yaml"):
        if name in info_members:
            changed[name] = rewrite_info(name, info_members[name])

    pkg_out = rewrite_tar(pkg_raw)
    info_out = rewrite_tar(info_raw, changed)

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
    return {"archive": str(archive), "normalized": True}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, nargs="+")
    args = parser.parse_args()
    for archive in args.archive:
        print(json.dumps(normalize(archive)))


if __name__ == "__main__":
    main()
