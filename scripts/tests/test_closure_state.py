"""The closure iteration state: rounds, per-recipe progress and signatures."""

import importlib.util
import io
import json
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "closure_state", ROOT / "scripts/closure-state.py"
)
STATE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(STATE)


def zst_tar(members):
    import compression.zstd

    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w") as tar:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    return compression.zstd.compress(buffer.getvalue())


def make_conda(directory, name, version="1.0", number=0, string="h1_0"):
    """A minimal .conda whose payload and depends the state can hash."""
    stem = f"{name}-{version}-{string}"
    index = {
        "name": name,
        "version": version,
        "build": string,
        "build_number": number,
        "subdir": "linux-64",
        "depends": [],
    }
    path = directory / "linux-64" / f"{stem}.conda"
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as bundle:
        bundle.writestr("metadata.json", "{}")
        bundle.writestr(f"pkg-{stem}.tar.zst", zst_tar({"bin/x": b"one"}))
        bundle.writestr(
            f"info-{stem}.tar.zst",
            zst_tar({"info/index.json": json.dumps(index).encode()}),
        )
    return path


class ClosureStateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.work = self.root / "work"
        self.channel = self.root / "channel"
        make_conda(self.channel, "a")
        self.plan = self.root / "plan.json"
        self.plan.write_text("{}")
        self.env = {**os.environ, "PLAN_FILE": str(self.plan)}

    def run_state(self, *args):
        return subprocess.run(
            [sys.executable, str(ROOT / "scripts/closure-state.py"), *args],
            env=self.env,
            capture_output=True,
            text=True,
        )

    def test_rounds_converge_on_equal_signatures(self):
        result = self.run_state(
            "init",
            "--work",
            str(self.work),
            "--channel-dir",
            str(self.channel),
            "--",
            "a",
            "b",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.run_state("round", "--work", str(self.work)).stdout.strip(), "1"
        )
        self.assertEqual(
            self.run_state("show", "--work", str(self.work), "a").stdout.strip(),
            "pending",
        )
        self.run_state("start", "--work", str(self.work), "a")
        self.run_state(
            "done",
            "--work",
            str(self.work),
            "--channel-dir",
            str(self.channel),
            "--archive",
            "linux-64/a-1.0-h1_0.conda",
            "a",
        )
        self.assertEqual(
            self.run_state("show", "--work", str(self.work), "a").stdout.strip(),
            "done",
        )
        self.assertIn(
            "linux-64/a-1.0-h1_0.conda",
            self.run_state("manifest", "--work", str(self.work)).stdout,
        )
        signatures = self.run_state("signatures", "--channel-dir", str(self.channel))
        self.assertEqual(signatures.returncode, 0, signatures.stderr)
        sig = self.root / "sig.json"
        sig.write_text(signatures.stdout)
        # Round 1 has no previous round: the signatures are recorded and
        # another round is needed.
        first = self.run_state(
            "round-finish", "--work", str(self.work), "--signatures", str(sig)
        )
        self.assertEqual(first.returncode, 75, first.stderr)
        self.assertEqual(
            self.run_state("round", "--work", str(self.work)).stdout.strip(), "2"
        )
        second = self.run_state(
            "round-finish", "--work", str(self.work), "--signatures", str(sig)
        )
        self.assertEqual(second.returncode, 75, second.stderr)
        third = self.run_state(
            "round-finish", "--work", str(self.work), "--signatures", str(sig)
        )
        self.assertEqual(third.returncode, 0, third.stderr)
        self.assertIn('"converged": true', third.stdout)

    def test_third_round_reports_differences_without_advancing_on_retry(self):
        state = self.run_state(
            "init",
            "--work",
            str(self.work),
            "--channel-dir",
            str(self.channel),
            "--",
            "a",
        )
        self.assertEqual(state.returncode, 0, state.stderr)
        sig = self.root / "signatures.json"
        sig.write_text('{"linux-64/a.conda": {"payload_hash": "original"}}')
        args = ("round-finish", "--work", str(self.work), "--signatures", str(sig))
        for _ in range(2):
            self.assertEqual(self.run_state(*args).returncode, 75)
        sig.write_text('{"linux-64/a.conda": {"payload_hash": "changed"}}')
        for _ in range(2):
            result = self.run_state(*args)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(json.loads(result.stdout)["changed"], ["linux-64/a.conda"])
            self.assertEqual(STATE.load(self.work)["round"], 3)
