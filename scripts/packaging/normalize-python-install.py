#!/usr/bin/env python3
"""Make the Python bytecode of an installed prefix reproducible.

rattler-build compiles every new .py file that has no .pyc yet during
packaging, with py_compile on a temporary copy of the prefix. The bytecode
then records the random temporary path as co_filename and, with timestamp
invalidation, the current time as the source mtime, so two builds of the same
recipe differ. uv also stamps the install time into every uv_cache.json.

Called from a build script with the prefix, this compiles the recipe's own .py
files in place before packaging, so rattler-build finds every .pyc and adds
none, using the interpreter that will run them so co_filename is the
installation path. The bytecode uses checked hash invalidation, the mode CPython
selects for reproducible builds: the header holds the source hash instead of
the source mtime, so the files stay valid whatever mtimes the installer writes.
uv_cache.json timestamps are pinned to the fixed epoch and their RECORD lines
are updated to match.

Files that installed packages own, as listed under conda-meta, are left alone;
they belong to their packages and are not part of the new files anyway.

usage: normalize-python-install.py --python PYTHON PREFIX [PREFIX ...]
"""

from __future__ import annotations

import argparse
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


def normalize_uv_cache(prefix: Path, owned: set[str]) -> int:
    """Pin the install time in uv_cache.json files and fix their RECORD lines."""
    count = 0
    for cache in prefix.rglob("uv_cache.json"):
        if cache.parent.suffix != ".dist-info":
            continue
        if not is_own_file(cache, prefix, owned):
            continue
        data = cache.read_bytes()
        data = SECS.sub(b'"secs_since_epoch":%d' % FIXED_MTIME, data)
        data = NANOS.sub(b'"nanos_since_epoch":0', data)
        cache.write_bytes(data)
        record = cache.parent / "RECORD"
        if record.exists():
            key = f"{cache.parent.name}/uv_cache.json,"
            digest = urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=")
            entry = f"{key}sha256={digest.decode()},{len(data)}"
            lines = record.read_text().splitlines()
            replaced = False
            for index, line in enumerate(lines):
                if line.startswith(key):
                    lines[index] = entry
                    replaced = True
            if not replaced:
                print(f"warning: no RECORD entry for {cache}", file=sys.stderr)
            record.write_text("\n".join(lines) + "\n")
        count += 1
    return count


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


def compile_sources(python: str, prefix: Path, owned: set[str]) -> None:
    """Compile the recipe's .py files in place with checked hash invalidation."""
    sources = own_sources(prefix, owned)
    failed = 0
    for path in sources:
        try:
            py_compile.compile(
                str(path),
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
        count = normalize_uv_cache(prefix, owned)
        if count:
            print(f"{prefix}: pinned {count} uv_cache.json")
        if not args.no_compile:
            compile_sources(args.python, prefix, owned)


if __name__ == "__main__":
    main()
