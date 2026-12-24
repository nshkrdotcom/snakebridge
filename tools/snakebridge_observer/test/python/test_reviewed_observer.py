"""Review evidence and bounded acquisition through the production observer."""
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2] / "priv/python"
SPEC = importlib.util.spec_from_file_location("linked_observer", ROOT / "linked.py")
linked = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(linked)


class ReviewedObserverTests(unittest.TestCase):
    def run_linked(self, source, rows, *options):
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "reviewed_fixture.py").write_text(source)
            env = dict(os.environ, PYTHONPATH=os.pathsep.join([str(ROOT), directory]))
            return subprocess.run([sys.executable, "-m", "snakebridge_observe",
                                   "--linked-selection", json.dumps(rows), *options],
                                  env=env, encoding="utf-8", capture_output=True, timeout=5)

    def test_signature_evidence_and_exact_selected_route(self):
        result = self.run_linked("def echo(value):\n return value\n",
                                 [["echo", "reviewed_fixture", "echo", "i64", "i64"]])
        self.assertEqual(result.returncode, 0, result.stderr)
        evidence = json.loads(result.stdout)["echo"]
        self.assertEqual(evidence["signature"], "observed")
        self.assertEqual(evidence["callable"], {"module": "reviewed_fixture", "path": ["echo"]})
        self.assertEqual(evidence["declared"], {"input": "i64", "output": "i64"})
        self.assertTrue(evidence["accepted"])
        self.assertEqual(len(evidence["source_sha256"]), 64)

    def test_unavailable_signature_needs_explicit_review_and_bad_arity_rejects(self):
        rows = [["retain", "builtins", "bytearray", "bytes", "handle"]]
        unavailable = self.run_linked("", rows)
        self.assertEqual(unavailable.returncode, 0, unavailable.stderr)
        self.assertEqual(json.loads(unavailable.stdout)["retain"]["signature"], "unavailable")
        self.assertFalse(json.loads(unavailable.stdout)["retain"]["accepted"])
        reviewed = self.run_linked("", rows, "--accept-unavailable", "retain")
        self.assertTrue(json.loads(reviewed.stdout)["retain"]["accepted"])
        with tempfile.TemporaryDirectory() as directory:
            base, launcher = Path(directory, "base.exe"), Path(directory, "launcher.exe")
            base.write_bytes(b"interpreter")
            launcher.write_bytes(b"redirector")
            expected = hashlib.sha256(base.read_bytes()).hexdigest()
            with patch.object(sys, "platform", "win32"), \
                    patch.object(sys, "executable", str(launcher)), \
                    patch.object(sys, "_base_executable", str(base)):
                evidence = linked.observe(rows[0], ["retain"])
            self.assertEqual(evidence["source_sha256"], expected)
        bad = self.run_linked("def echo(first, second):\n return first\n",
                              [["echo", "reviewed_fixture", "echo", "i64", "i64"]],
                              "--accept-unavailable", "echo")
        self.assertNotEqual(bad.returncode, 0)

    def test_import_stdout_cannot_corrupt_result_and_is_bounded(self):
        rows = [["echo", "reviewed_fixture", "echo", "i64", "i64"]]
        noise = "import os\nprint('hello')\nos.write(1,b'raw noise')\ndef echo(v):\n return v\n"
        result = self.run_linked(noise, rows)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("echo", json.loads(result.stdout))
        overflow = self.run_linked("print('x' * 100000)\ndef echo(v):\n return v\n", rows,
                                   "--max-output-bytes", "4096")
        self.assertNotEqual(overflow.returncode, 0)
        self.assertIn("observation_output_limit", overflow.stderr)

    def test_duplicate_selection_rejected_and_blocked_import_is_bounded(self):
        rows = [["echo", "reviewed_fixture", "echo", "i64", "i64"]]
        duplicate = self.run_linked("def echo(v):\n return v\n", rows + rows)
        self.assertNotEqual(duplicate.returncode, 0)
        blocked = self.run_linked("import threading\nthreading.Event().wait()\n", rows, "--timeout-ms", "50")
        self.assertNotEqual(blocked.returncode, 0)
        self.assertIn("observation_timeout", blocked.stderr)

    def test_timeout_retires_imported_descendant_that_holds_diagnostic_pipe(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory, "descendant.pid")
            source = ("import subprocess,sys\nfrom pathlib import Path\n"
                      "child=subprocess.Popen([sys.executable,'-c','import threading;threading.Event().wait(30)'])\n"
                      f"Path({str(marker)!r}).write_text(str(child.pid))\n"
                      "def echo(value):\n return value\n")
            result = self.run_linked(source, [["echo", "reviewed_fixture", "echo", "i64", "i64"]],
                                     "--timeout-ms", "1000")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("observation_timeout", result.stderr)
            pid = int(marker.read_text())
            if os.name == "nt":
                import ctypes
                from ctypes.wintypes import BOOL, DWORD, HANDLE
                kernel = ctypes.WinDLL("kernel32", use_last_error=True)
                kernel.OpenProcess.argtypes = [DWORD, BOOL, DWORD]
                kernel.OpenProcess.restype = HANDLE
                handle = kernel.OpenProcess(0x00100000, False, pid)
                if handle:
                    try:
                        kernel.WaitForSingleObject.argtypes = [HANDLE, DWORD]
                        self.assertEqual(kernel.WaitForSingleObject(handle, 2000), 0)
                    finally:
                        kernel.CloseHandle.argtypes = [HANDLE]
                        kernel.CloseHandle(handle)
                else:
                    self.assertEqual(ctypes.get_last_error(), 87)
            else:
                # A killed orphan can remain a zombie until PID 1 reaps it.
                # That is not a live descendant capable of retaining custody.
                try:
                    state = Path(f"/proc/{pid}/stat").read_text().split(") ", 1)[1].split()[0]
                except FileNotFoundError:
                    state = None
                self.assertIn(state, (None, "Z", "X"))

    def test_general_dotted_module_and_alias_route_are_observed_explicitly(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory, "package")
            package.mkdir()
            (package / "__init__.py").write_text("")
            (package / "submodule.py").write_text("def echo(v):\n return v\nalias = echo\n")
            env = dict(os.environ, PYTHONPATH=os.pathsep.join([str(ROOT), directory]))
            result = subprocess.run([sys.executable, "-m", "snakebridge_observe", "--module",
                                     "package.submodule", "--symbol", "alias"], env=env,
                                    encoding="utf-8", capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            symbol = json.loads(result.stdout)["symbols"][0]
            self.assertEqual(symbol["route"], {"module": "package.submodule", "path": ["alias"]})
            self.assertEqual(symbol["identity"], ["package.submodule", "alias"])


if __name__ == "__main__":
    unittest.main()
