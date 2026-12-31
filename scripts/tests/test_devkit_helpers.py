"""Exercise the packaged helpers through their command line."""

import json
import os
import shutil
import stat
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / "recipes/devkit-check-package/check-package.pl"
FINALIZE = ROOT / "recipes/devkit-finalize-elf/finalize-elf.c"


def elf64(*, needed=(), runpath=None, rpath=None, dynamic=True, shared=False):
    """A minimal little-endian ELF64 file with one loadable segment."""
    phnum = 2 if dynamic else 1
    dynamic_offset = 64 + 56 * phnum
    strings = bytearray(b"\0")

    def string(text):
        offset = len(strings)
        strings.extend(text.encode() + b"\0")
        return offset

    entries = [(1, string(name)) for name in needed]  # DT_NEEDED
    if rpath is not None:
        entries.append((15, string(rpath)))  # DT_RPATH
    if runpath is not None:
        entries.append((29, string(runpath)))  # DT_RUNPATH
    string_table = dynamic_offset + 16 * (len(entries) + 2)
    entries.append((5, string_table))  # DT_STRTAB
    entries.append((0, 0))  # DT_NULL
    size = string_table + len(strings)
    ident = b"\x7fELF" + bytes([2, 1, 1, 0]) + b"\0" * 8
    elf_type = 3 if shared else 2
    header = ident + struct.pack(
        "<HHIQQQIHHHHHH", elf_type, 0x3E, 1, 0, 64, 0, 0, 64, 56, phnum, 0, 0, 0
    )
    load = struct.pack("<IIQQQQQQ", 1, 5, 0, 0, 0, size, size, 0x1000)
    program = [load]
    if dynamic:
        program.append(
            struct.pack(
                "<IIQQQQQQ",
                2,
                6,
                dynamic_offset,
                dynamic_offset,
                dynamic_offset,
                16 * len(entries),
                16 * len(entries),
                8,
            )
        )
    section = b"".join(struct.pack("<qQ", tag, value) for tag, value in entries)
    return header + b"".join(program) + section + bytes(strings)


class HelperTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.prefix = Path(self.tmp.name).resolve() / "prefix"
        self.prefix.mkdir()

    def write(self, relative, data=b""):
        path = self.prefix / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data.encode() if isinstance(data, str) else data)
        return path

    def check(self, *arguments):
        return subprocess.run(
            ["perl", str(CHECK), str(self.prefix), *arguments],
            capture_output=True,
            text=True,
        )


class CheckPackageTests(HelperTests):
    def test_resolves_through_runpath(self):
        self.write(
            "lib/devkit/libexec/tool/bin/probe",
            elf64(needed=["libfoo.so.1"], runpath="$ORIGIN/../lib"),
        )
        self.write("lib/devkit/libexec/tool/lib/libfoo.so.1")
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout, "package layout and ELF RUNPATH: OK (completed prefix)\n"
        )

    def test_resolves_through_sysroot(self):
        self.write("bin/probe", elf64(needed=["libbar.so.1"]))
        self.write("x86_64-pc-linux-gnu/sysroot/usr/lib64/libbar.so.1")
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_needed_is_reported(self):
        elf = self.write(
            "bin/probe", elf64(needed=["libmissing.so.1"], runpath="$ORIGIN/../lib")
        )
        result = self.check()
        self.assertEqual(result.returncode, 1)
        self.assertEqual(
            result.stderr, f"unresolved NEEDED entry in {elf}: libmissing.so.1\n"
        )

    def test_host_glibc_is_allowed(self):
        self.write("bin/probe", elf64(needed=["libc.so.6", "linux-vdso.so.1"]))
        self.assertEqual(self.check().returncode, 0)

    def test_static_elf_has_nothing_to_resolve(self):
        self.write("bin/probe", elf64(dynamic=False))
        self.assertEqual(self.check().returncode, 0)

    def test_foreign_architecture_elf_test_data_is_not_audited(self):
        # Go ships PowerPC objects and other architectures under debug/elf/testdata.
        big_endian = b"\x7fELF" + bytes([2, 2, 1, 0]) + b"\0" * 8 + b"\0" * 48
        self.write("lib/go/src/debug/elf/testdata/ppc.obj", big_endian)
        self.write(
            "lib/go/src/debug/elf/testdata/i386.obj",
            b"\x7fELF" + bytes([1, 1]) + b"\0" * 62,
        )
        self.assertEqual(self.check().returncode, 0, self.check().stderr)

    def test_rpath_and_non_runtime_or_escaping_runpath_are_reported(self):
        rpath = self.write("bin/a", elf64(needed=[], rpath="$ORIGIN/../lib"))
        foreign = self.write("bin/b", elf64(runpath="/usr/lib"))
        escaping = self.write("bin/c", elf64(runpath="$ORIGIN/../../elsewhere"))
        token = self.write("bin/d", elf64(runpath="$ORIGIN/$LIB"))
        result = self.check()
        self.assertEqual(result.returncode, 1)
        self.assertEqual(
            result.stderr.splitlines(),
            [
                f"DT_RPATH is forbidden; use DT_RUNPATH: {rpath}",
                f"non-runtime search path in {foreign}: '/usr/lib'",
                f"runtime search path escapes prefix in {escaping}: $ORIGIN/../../elsewhere",
                f"unsupported runtime path token in {token}: '$ORIGIN/$LIB'",
            ],
        )

    def test_metadata_search_path_is_reported(self):
        elf = self.write("bin/probe", elf64(runpath="$ORIGIN/../lib/devkit/include"))
        result = self.check()
        self.assertEqual(
            result.stderr,
            f"metadata runtime search path in {elf}: $ORIGIN/../lib/devkit/include\n",
        )

    def test_redundant_runpath_checks_usage_and_duplicate_directories(self):
        binary = self.write(
            "lib/devkit/libexec/tool/probe",
            elf64(
                needed=["libfoo.so.1", "libbar.so.1"],
                runpath="$ORIGIN:$ORIGIN/../tool:$ORIGIN/../unused:$ORIGIN/../../lib",
            ),
        )
        self.write("lib/devkit/libexec/tool/libfoo.so.1")
        self.write("lib/devkit/libexec/unused/libfoo.so.1")
        self.write("lib/devkit/lib/libbar.so.1")
        self.assertEqual(self.check().returncode, 0)
        result = self.check("--check-redundant-runpath")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(
            result.stderr.splitlines(),
            [
                f"duplicate runtime search directory in {binary}: $ORIGIN/../tool",
                f"unused runtime search directory in {binary}: $ORIGIN/../unused",
            ],
        )

    def test_unused_plugin_runpath_can_be_allowed_for_one_file(self):
        entry = "$ORIGIN/plugins"
        fixture = elf64(needed=["libc.so.6"], runpath=entry, shared=True)
        self.write("lib/devkit/lib/libfoo.so.1", fixture)
        other = self.write("lib/devkit/lib/libbar.so.1", fixture)
        args = (
            "--check-redundant-runpath",
            "--allow-unused-runpath",
            f"lib/devkit/lib/libfoo.so.1={entry}",
        )
        result = self.check(*args)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(
            result.stderr, f"unused runtime search directory in {other}: {entry}\n"
        )
        other.unlink()
        result = self.check(*args)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_unused_channel_library_runpath_is_allowed_once(self):
        entry = "$ORIGIN/../lib/devkit/lib"
        binary = self.write("bin/probe", elf64(needed=["libc.so.6"], runpath=entry))
        self.write("lib/devkit/lib/libfoo.so.1", elf64(runpath="$ORIGIN", shared=True))
        self.write(
            "lib/devkit/lib/linux/runtime.so", elf64(runpath="$ORIGIN/..", shared=True)
        )
        self.write("lib/devkit/libexec/tool/probe", elf64(runpath="$ORIGIN/../../lib"))
        args = ("--check-redundant-runpath",)
        result = self.check(*args)
        self.assertEqual(result.returncode, 0, result.stderr)

        binary.write_bytes(elf64(runpath=f"{entry}:{entry}/.:$ORIGIN"))
        helper = self.write("lib/devkit/libexec/helper", elf64(runpath=entry))
        result = self.check(*args)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(
            result.stderr.splitlines(),
            [
                f"duplicate runtime search directory in {binary}: {entry}/.",
                f"unused runtime search directory in {binary}: $ORIGIN",
                f"unused runtime search directory in {helper}: {entry}",
            ],
        )

    def test_layout_rules(self):
        public = self.write("include/foo.h")
        static = self.write("lib/libfoo.a")
        link = self.write("lib/libfoo.so", b"\0" * 8)
        link.unlink()
        link.symlink_to("libbar.so.1")
        runtime = self.write("lib/libbar.so.1", elf64())
        result = self.check()
        self.assertEqual(
            result.stderr.splitlines(),
            [
                f"public development interface: {public}",
                f"public runtime library: {runtime}",
                f"public link-time interface: {static}",
                f"public link-time interface: {link}",
            ],
        )

    def test_seed_runtime_alias_is_allowed_only_on_request(self):
        self.write("lib/devkit/lib/libfoo.so.1.2.3", elf64())
        alias = self.write("lib/libfoo.so.1", b"\0" * 8)
        alias.unlink()
        alias.symlink_to("devkit/lib/libfoo.so.1.2.3")
        self.assertEqual(self.check().returncode, 1)
        result = self.check("--allow-seed-runtime-aliases")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.check("--skip-runpath-check").returncode, 1)

    def test_development_links(self):
        broken = self.write("lib/devkit/include/broken.h", b"\0" * 8)
        broken.unlink()
        broken.symlink_to("missing.h")
        absolute = self.write("lib/devkit/include/absolute.h", b"\0" * 8)
        absolute.unlink()
        target = self.write("lib/devkit/include/existing.h")
        absolute.symlink_to(target)
        good = self.write("lib/devkit/include/good.h", b"\0" * 8)
        good.unlink()
        good.symlink_to("existing.h")
        result = self.check()
        self.assertEqual(
            result.stderr.splitlines(),
            [
                f"non-relocatable development link: {absolute} -> {target}",
                f"broken symbolic link: {broken} -> missing.h",
            ],
        )

    def test_owned_binary_link_must_resolve_in_installed_prefix(self):
        target = self.write("libexec/tool")
        link = self.prefix / "bin/tool"
        link.parent.mkdir()
        link.symlink_to("../libexec/tool")
        self.write(
            "conda-meta/tool-1.0-0.json",
            json.dumps({"name": "tool", "files": ["bin/tool"]}),
        )
        self.assertEqual(self.check("--package", "tool").returncode, 0)
        target.unlink()
        result = self.check("--package", "tool", "--skip-runpath-check")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(
            result.stderr, f"broken symbolic link: {link} -> ../libexec/tool\n"
        )

    def test_runtime_elf_in_metadata_directory(self):
        elf = self.write("lib/devkit/share/cmake/plugin.so", elf64())
        result = self.check()
        self.assertEqual(result.stderr, f"runtime ELF in metadata directory: {elf}\n")
        self.assertEqual(
            self.check("--skip-runpath-check").stderr,
            f"runtime ELF in metadata directory: {elf}\n",
        )

    def test_non_ascii_file_names_are_found(self):
        # The installer writes the Go test data name as literal UTF-8.
        name = "lib/go/1.27.1/test/fixedbugs/issue27836.dir/Þfoo.go"
        self.write(name, "package main\n")
        for ensure_ascii in (False, True):
            with self.subTest(ensure_ascii=ensure_ascii):
                self.write(
                    "conda-meta/tool-1.0-0.json",
                    json.dumps(
                        {"name": "tool", "files": [name]}, ensure_ascii=ensure_ascii
                    ),
                )
                result = self.check("--package", "tool")
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_owned_files_only_and_invalid_paths(self):
        self.write("bin/tool", elf64(needed=["libdep.so.1"], runpath="$ORIGIN/../lib"))
        self.write("lib/libdep.so.1")
        self.write(
            "conda-meta/dep-1.0-0.json",
            json.dumps({"name": "dep", "files": ["lib/libdep.so.1"]}),
        )
        self.write(
            "conda-meta/tool-1.0-0.json",
            json.dumps({"name": "tool", "files": ["bin/tool"]}),
        )
        # The whole prefix has a public runtime library.
        self.assertEqual(self.check().returncode, 1)
        # The dependency's library is not this package's problem.
        self.assertEqual(self.check("--package", "tool").returncode, 0)
        self.write(
            "conda-meta/tool-1.0-0.json",
            json.dumps({"name": "tool", "files": ["../escape"]}),
        )
        result = self.check("--package", "tool")
        self.assertEqual(result.returncode, 1)
        self.assertIn("invalid package file path: ../escape", result.stderr)
        self.write(
            "conda-meta/tool-1.0-0.json", json.dumps({"name": "tool", "files": []})
        )
        self.write(
            "conda-meta/tool-2.0-0.json", json.dumps({"name": "tool", "files": []})
        )
        result = self.check("--package", "tool")
        self.assertEqual(result.returncode, 1)
        self.assertIn("expected one installed record for tool, got 2", result.stderr)


@unittest.skipUnless(shutil.which("cc"), "needs a C compiler")
class FinalizeElfTests(HelperTests):
    """The finalizer is a C program; build it with the host compiler."""

    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.build.cleanup)
        cls.binary = Path(cls.build.name).resolve() / "devkit-finalize-elf"
        subprocess.run(
            [
                "cc",
                "-std=c11",
                "-O2",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-o",
                str(cls.binary),
                str(FINALIZE),
            ],
            check=True,
        )

    def setUp(self):
        super().setUp()
        self.log = Path(self.tmp.name).resolve() / "patchelf.log"
        fake = Path(self.tmp.name).resolve() / "bin"
        fake.mkdir()
        (fake / "patchelf").write_text(
            '#!/bin/sh\nprintf \'%s\\n\' "$*" >> "$FAKE_LOG"\n'
        )
        (fake / "patchelf").chmod(0o755)
        self.env = {
            **os.environ,
            "PATH": f"{fake}:{os.environ['PATH']}",
            "FAKE_LOG": str(self.log),
        }

    def finalize(self):
        return subprocess.run(
            [str(self.binary), str(self.prefix)],
            capture_output=True,
            text=True,
            env=self.env,
        )

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_sets_relative_runpath_on_new_dynamic_files_only(self):
        binary = self.write("bin/tool", elf64())
        library = self.write("lib/devkit/lib/libprivate.so.1", elf64(shared=True))
        self.write("bin/static", elf64(dynamic=False))
        self.write("bin/script", b"#!/bin/sh\n")
        owned = self.write("lib/devkit/lib/libdep.so.1", elf64(shared=True))
        self.write(
            "conda-meta/dep-1.0-0.json",
            json.dumps({"files": ["lib/devkit/lib/libdep.so.1"]}),
        )
        library.chmod(0o555)
        result = self.finalize()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.calls(),
            [
                f"--set-rpath $ORIGIN/../lib/devkit/lib {binary}",
                f"--set-rpath $ORIGIN {library}",
            ],
        )
        self.assertEqual(library.stat().st_mode & 0o777, 0o555)
        self.assertEqual(owned.read_bytes(), elf64(shared=True))

    def test_standard_layout_only_processes_executables_and_direct_libraries(self):
        binary = self.write("bin/tool", elf64())
        library = self.write("lib/devkit/lib/libprivate.so.1", elf64(shared=True))
        self.write("lib/devkit/libexec/tool/helper", elf64())
        self.write("lib/devkit/lib/plugins/plugin.so", elf64(shared=True))
        self.write("bin/plugin.so", elf64(shared=True))
        self.write("lib/devkit/lib/tool", elf64())
        result = self.finalize()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.calls(),
            [
                f"--set-rpath $ORIGIN/../lib/devkit/lib {binary}",
                f"--set-rpath $ORIGIN {library}",
            ],
        )

    def test_records_that_store_the_files_list_as_a_string_are_honored(self):
        # A large record stores the list as one JSON string instead of an array.
        tool = self.write("bin/tool", elf64())
        self.write("lib/libdep.so.1", elf64())
        self.write("bin/other", elf64())
        self.write(
            "conda-meta/dep-1.0-0.json",
            json.dumps({"files": json.dumps(["lib/libdep.so.1", "bin/other"])}),
        )
        self.assertEqual(self.finalize().returncode, 0)
        self.assertEqual(
            self.calls(), [f"--set-rpath $ORIGIN/../lib/devkit/lib {tool}"]
        )

    def test_rejects_other_elf_classes(self):
        self.write("bin/tool", b"\x7fELF" + bytes([1, 1]) + b"\0" * 62)
        result = self.finalize()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unsupported ELF class", result.stderr)

    def test_patchelf_failure_fails_the_build_and_restores_the_mode(self):
        binary = self.write("bin/tool", elf64())
        binary.chmod(0o555)
        fake = Path(self.tmp.name).resolve() / "bin/patchelf"
        fake.write_text("#!/bin/sh\nexit 3\n")
        result = self.finalize()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(binary.stat().st_mode & 0o777, 0o555)


if __name__ == "__main__":
    unittest.main()
