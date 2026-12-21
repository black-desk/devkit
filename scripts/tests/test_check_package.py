"""Exercise the NEEDED audit of check-package."""

import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "check_package", ROOT / "scripts/packaging/check-package.py"
)
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)


class NeededTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.prefix = Path(self.tmp.name)

    def dynamic(self, needed, runpath=None):
        lines = []
        if runpath:
            lines.append(
                f" 0x000000000000001d (RUNPATH)      Library runpath: [{runpath}]"
            )
        for name in needed:
            lines.append(f" 0x0000000000000001 (NEEDED)       Shared library: [{name}]")
        return "\n".join(lines)

    def test_resolves_through_runpath(self):
        elf = self.prefix / "lib/devkit/libexec/tool/bin/probe"
        elf.parent.mkdir(parents=True)
        library = self.prefix / "lib/devkit/libexec/tool/lib"
        library.mkdir(parents=True)
        (library / "libfoo.so.1").touch()
        dynamic = self.dynamic(["libfoo.so.1"], "$ORIGIN/../lib")
        self.assertEqual(CHECK.needed_errors(elf, self.prefix, dynamic), [])

    def test_resolves_through_sysroot(self):
        elf = self.prefix / "bin/probe"
        sysroot = self.prefix / "x86_64-pc-linux-gnu/sysroot/usr/lib64"
        sysroot.mkdir(parents=True)
        (sysroot / "libbar.so.1").touch()
        dynamic = self.dynamic(["libbar.so.1"])
        self.assertEqual(CHECK.needed_errors(elf, self.prefix, dynamic), [])

    def test_missing_needed_is_reported(self):
        elf = self.prefix / "bin/probe"
        dynamic = self.dynamic(["libmissing.so.1"], "$ORIGIN/../lib")
        self.assertEqual(
            CHECK.needed_errors(elf, self.prefix, dynamic),
            [f"unresolved NEEDED entry in {elf}: libmissing.so.1"],
        )

    def test_host_glibc_is_allowed(self):
        elf = self.prefix / "bin/probe"
        dynamic = self.dynamic(["libc.so.6", "linux-vdso.so.1"])
        self.assertEqual(CHECK.needed_errors(elf, self.prefix, dynamic), [])


if __name__ == "__main__":
    unittest.main()
