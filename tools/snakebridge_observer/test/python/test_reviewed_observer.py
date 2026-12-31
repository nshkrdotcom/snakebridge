"""Review evidence and bounded acquisition through the production observer."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2] / "priv/python"


class ReviewedObserverTests(unittest.TestCase):
    def run_linked(self, source, *options):
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "reviewed_fixture.py").write_text(source)
            env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", PYTHONPATH=os.pathsep.join([str(ROOT), directory]))
            return subprocess.run([sys.executable, "-m", "snakebridge_observe", "--owner-receipt", str(Path(directory, "owner.json")),
                                   "--module", "reviewed_fixture", "--surface", "linked",
                                   "--symbol", "echo", *options],
                                  env=env, encoding="utf-8", capture_output=True, timeout=5)

    def test_import_stdout_cannot_corrupt_result_and_is_bounded(self):
        noise = "import os\nprint('hello')\nos.write(1,b'raw noise')\ndef echo(v):\n return v\n"
        result = self.run_linked(noise)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["symbols"][0]["identity"], ["reviewed_fixture","echo"])
        overflow = self.run_linked("print('x' * 100000)\ndef echo(v):\n return v\n",
                                   "--max-output-bytes", "4096")
        self.assertNotEqual(overflow.returncode, 0)
        self.assertIn("observation_output_limit", overflow.stderr)

    def test_blocked_import_is_bounded(self):
        blocked = self.run_linked("import threading\nthreading.Event().wait()\n", "--timeout-ms", "50")
        self.assertNotEqual(blocked.returncode, 0)
        self.assertIn("observation_timeout", blocked.stderr)

    def test_timeout_retires_imported_descendant_that_holds_diagnostic_pipe(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory, "descendant.pid")
            source = ("import subprocess,sys\nfrom pathlib import Path\n"
                      "child=subprocess.Popen([sys.executable,'-c','import threading;threading.Event().wait(30)'])\n"
                      f"Path({str(marker)!r}).write_text(str(child.pid))\n"
                      "import threading; threading.Event().wait()\n"
                      "def echo(value):\n return value\n")
            result = self.run_linked(source,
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
            env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", PYTHONPATH=os.pathsep.join([str(ROOT), directory]))
            result = subprocess.run([sys.executable, "-m", "snakebridge_observe", "--owner-receipt", str(Path(directory, "owner.json")), "--module",
                                     "package.submodule", "--symbol", "alias"], env=env,
                                    encoding="utf-8", capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            symbol = json.loads(result.stdout)["symbols"][0]
            self.assertEqual(symbol["route"], {"module": "package.submodule", "path": ["alias"]})
            self.assertEqual(symbol["identity"], ["package.submodule", "alias"])


if __name__ == "__main__":
    unittest.main()
