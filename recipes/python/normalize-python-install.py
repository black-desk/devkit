#!/usr/bin/env python3
"""Make the Python bytecode of an installed prefix reproducible.

rattler-build compiles every new .py file that has no .pyc yet during
packaging, with py_compile on a temporary copy of the prefix. The bytecode
then records the random temporary path as co_filename and, with timestamp
invalidation, the current time as the source mtime, so two builds of the same
recipe differ. uv also stamps the install time into every uv_cache.json.

Called from a build script with the prefix, this compiles the recipe's own .py
files in place before packaging, so rattler-build finds every .pyc and adds
none. With --installed-prefix, co_filename uses the final installation prefix
and uv-generated paths refer to that prefix as well. The bytecode uses checked
hash invalidation, the mode CPython selects for reproducible builds: the header
holds the source hash instead of the source mtime, so the files stay valid
whatever mtimes the installer writes.
uv_cache.json timestamps are pinned to the fixed epoch and their RECORD lines
are updated to match.

Files that installed packages own, as listed under conda-meta, are left alone;
they belong to their packages and are not part of the new files anyway.

usage: normalize-python-install.py --python PYTHON [--installed-prefix PREFIX] ROOT [ROOT ...]
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import py_compile
import re
import sys
from base64 import urlsafe_b64encode
from pathlib import Path

FIXED_MTIME = 315532800  # 1980-01-01, the ZIP epoch, see normalize-timestamps.py
SECS = re.compile(rb'"secs_since_epoch":\d+')
NANOS = re.compile(rb'"nanos_since_epoch":\d+')


def dependency_files(prefix: Path) -> set[str]:
    """Return the paths that installed packages own, relative to the prefix."""
    owned: set[str] = set()
    for record in (prefix / "conda-meta").glob("*.json"):
        for path in json.loads(record.read_text()).get("files", []):
            owned.add(path)
            owned.add(path.rstrip("/"))
    return owned


def is_own_file(path: Path, prefix: Path, owned: set[str]) -> bool:
    relative = path.relative_to(prefix).as_posix()
    while relative:
        if relative in owned:
            return False
        relative = relative.rpartition("/")[0]
    return True


def normalize_uv_cache(prefix: Path, owned: set[str]) -> set[Path]:
    """Pin the install time in uv_cache.json files."""
    updated = set()
    for cache in prefix.rglob("uv_cache.json"):
        if cache.parent.suffix != ".dist-info":
            continue
        if not is_own_file(cache, prefix, owned):
            continue
        data = cache.read_bytes()
        data = SECS.sub(b'"secs_since_epoch":%d' % FIXED_MTIME, data)
        data = NANOS.sub(b'"nanos_since_epoch":0', data)
        cache.write_bytes(data)
        updated.add(cache)
    return updated


def relocate_uv_paths(prefix: Path, installed_prefix: Path) -> set[Path]:
    """Fix scripts, receipts and links created by uv in the staged tree."""
    old = os.fsencode(prefix)
    new = os.fsencode(installed_prefix)
    updated = set()
    for link in prefix.rglob("*"):
        if not link.is_symlink():
            continue
        target = link.readlink()
        if target.is_relative_to(prefix):
            link.unlink()
            link.symlink_to(os.path.relpath(target, link.parent))
    tools = prefix / "lib/devkit/share/devkit/python-tools"
    # uv patches standalone CPython's sysconfig data using the extraction
    # location. Tools installed into virtualenvs also record their location.
    paths = list(prefix.glob("lib/uv-python/*/lib/python*/_sysconfigdata_*.py"))
    for tool in tools.glob("*"):
        paths.extend(
            [*tool.glob("bin/*"), tool / "uv-receipt.toml", tool / "pyvenv.cfg"]
        )
    for path in paths:
        if path.is_symlink() or not path.is_file():
            continue
        data = path.read_bytes()
        if old not in data:
            continue
        # uv emits text metadata, entry points and activators. A binary
        # executable shipped by a wheel cannot be relocated here.
        data.decode("utf-8")
        path.write_bytes(data.replace(old, new))
        updated.add(path)
    return updated


def update_records(prefix: Path, updated: set[Path]) -> None:
    """Refresh wheel hashes for rewritten entry points and uv metadata."""
    updated = {path.absolute() for path in updated}
    for record in prefix.rglob("*.dist-info/RECORD"):
        site_packages = record.parent.parent
        with record.open(newline="") as stream:
            rows = list(csv.reader(stream))
        changed = False
        for row in filter(None, rows):
            path = Path(os.path.abspath(site_packages / row[0]))
            if path in updated:
                data = path.read_bytes()
                digest = urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=")
                row[1:] = [f"sha256={digest.decode()}", str(len(data))]
                changed = True
        if changed:
            with record.open("w", newline="") as stream:
                csv.writer(stream, lineterminator="\n").writerows(rows)


def own_sources(prefix: Path, owned: set[str]) -> list[Path]:
    sources = []
    for directory, subdirs, files in os.walk(prefix):
        # Symlinked directories lead outside the prefix; do not follow them.
        subdirs[:] = [
            name
            for name in subdirs
            if not os.path.islink(os.path.join(directory, name))
        ]
        for name in files:
            path = Path(directory, name)
            if (
                name.endswith(".py")
                and not path.is_symlink()
                and is_own_file(path, prefix, owned)
            ):
                sources.append(path)
    return sorted(sources)


def compile_sources(prefix: Path, installed_prefix: Path, owned: set[str]) -> None:
    """Compile the recipe's .py files in place with checked hash invalidation."""
    sources = own_sources(prefix, owned)
    failed = 0
    for path in sources:
        try:
            py_compile.compile(
                str(path),
                dfile=str(installed_prefix / path.relative_to(prefix)),
                doraise=True,
                optimize=-1,
                invalidation_mode=py_compile.PycInvalidationMode.CHECKED_HASH,
            )
        except py_compile.PyCompileError as error:
            # Bad inputs such as the standard library's badsyntax_*.py stay
            # uncompiled, as they would with rattler-build alone.
            failed += 1
            print(f"warning: {error}", file=sys.stderr)
    print(f"{prefix}: {len(sources) - failed} of {len(sources)} sources compiled")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Make the Python bytecode of an installed prefix reproducible."
    )
    parser.add_argument(
        "--python", required=True, help="the interpreter that runs the files"
    )
    parser.add_argument(
        "--no-compile", action="store_true", help="only pin uv_cache.json"
    )
    parser.add_argument(
        "--installed-prefix", type=Path, help="final prefix for staged files"
    )
    parser.add_argument("prefixes", nargs="+", type=Path)
    args = parser.parse_args()
    # py_compile writes bytecode for the interpreter that runs it, so run with
    # the interpreter that will execute the files.
    if os.path.realpath(args.python) != os.path.realpath(sys.executable):
        os.execv(
            args.python, [args.python, str(Path(__file__).resolve()), *sys.argv[1:]]
        )
    for prefix in args.prefixes:
        owned = dependency_files(prefix)
        updated = normalize_uv_cache(prefix, owned)
        if args.installed_prefix is not None:
            updated.update(relocate_uv_paths(prefix, args.installed_prefix))
        if updated:
            update_records(prefix, updated)
        if not args.no_compile:
            compile_sources(prefix, args.installed_prefix or prefix, owned)


if __name__ == "__main__":
    main()
