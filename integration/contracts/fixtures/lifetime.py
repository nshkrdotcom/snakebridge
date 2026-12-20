"""Hold OS identities before stop and abrupt VM halt. Never kill by a recycled PID."""
import contextlib
import ctypes
from ctypes import wintypes
import json
import os
from pathlib import Path
import queue
import select
import shutil
import subprocess
import sys
import threading
import time
import unittest


@contextlib.contextmanager
def witness(pid):
    if sys.platform == "linux":
        fd = os.pidfd_open(pid)
        try:
            yield lambda seconds: bool(select.select([fd], [], [], seconds)[0])
        finally:
            os.close(fd)
    elif os.name == "nt":
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
        kernel.OpenProcess.restype = wintypes.HANDLE
        kernel.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        handle = kernel.OpenProcess(0x100000, False, pid)
        if not handle:
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            yield lambda seconds: kernel.WaitForSingleObject(handle, int(seconds * 1000)) == 0
        finally:
            kernel.CloseHandle(handle)
    else:
        raise RuntimeError("unsupported_platform")


class Lifetime(unittest.TestCase):
    def exercise(self, route, action):
        cmd = [shutil.which("mix"), "run", "--no-compile", "fixtures/lifetime.exs", route]
        with subprocess.Popen(cmd, cwd=Path(__file__).resolve().parents[1], text=True,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
            messages = queue.Queue()

            def read():
                for line in proc.stdout:
                    if line.startswith(("WITNESS ", "STOPPED")):
                        messages.put(line.strip())
                messages.put("EOF")

            threading.Thread(target=read, daemon=True).start()
            try:
                event = messages.get(timeout=30)
                self.assertTrue(event.startswith("WITNESS "), event)
                pids = [pid for pid in json.loads(event[8:]) if pid is not None]
                self.assertEqual(len(pids), 2 if os.name == "nt" else 1)
                with contextlib.ExitStack() as stack:
                    gone = [stack.enter_context(witness(pid)) for pid in pids]
                    self.assertFalse(any(wait(0) for wait in gone))
                    proc.stdin.write(action + "\n")
                    proc.stdin.flush()
                    if action != "halt":
                        self.assertEqual(messages.get(timeout=10), "STOPPED")
                    else:
                        self.assertEqual(proc.wait(timeout=10), 71)
                    deadline = time.monotonic() + 10
                    for wait in gone:
                        self.assertTrue(wait(max(0, deadline - time.monotonic())))
                    if action != "halt":
                        self.assertIsNone(proc.poll())
            finally:
                proc.stdin.close()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5)

    def test_custody(self):
        for route in ("rust-socket", "rust-stdio", "python-grpc", "python-stdio"):
            for action in ("stop", "owner", "halt"):
                with self.subTest(route=route, action=action):
                    self.exercise(route, action)


if __name__ == "__main__":
    unittest.main()
