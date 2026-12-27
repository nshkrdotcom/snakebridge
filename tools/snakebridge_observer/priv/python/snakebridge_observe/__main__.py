"""Bounded explicit observer runner; never a Mix compiler hook."""
import argparse
import json
import os
import queue
import threading
import signal
import subprocess
import sys
import time
from pathlib import Path

from .etf import encode


def windows_job(process):
    # No workload import until the child belongs to this private Job.
    import ctypes
    from ctypes.wintypes import BOOL, DWORD, HANDLE, LPCWSTR, LPVOID
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateJobObjectW.argtypes = [LPVOID, LPCWSTR]
    kernel.CreateJobObjectW.restype = HANDLE
    kernel.AssignProcessToJobObject.argtypes = [HANDLE, HANDLE]
    kernel.AssignProcessToJobObject.restype = BOOL
    kernel.TerminateJobObject.argtypes = [HANDLE, DWORD]
    kernel.TerminateJobObject.restype = BOOL
    kernel.CloseHandle.argtypes = [HANDLE]
    kernel.CloseHandle.restype = BOOL
    job = HANDLE(kernel.CreateJobObjectW(None, None))
    if not job or not kernel.AssignProcessToJobObject(job, HANDLE(process._handle)):
        error = ctypes.WinError(ctypes.get_last_error())
        if job:
            kernel.CloseHandle(job)
        raise error
    return kernel, job


def capture(process, deadline, limit):
    # Anonymous Windows pipes cannot use selectors. Bound both streams together.
    result = queue.SimpleQueue()
    lock = threading.Lock()
    output = bytearray()

    def drain(pipe):
        nonlocal limit
        try:
            while chunk := pipe.read1(8192):
                with lock:
                    limit -= len(chunk)
                    if limit < 0:
                        result.put("observation_output_limit")
                        return
                    if pipe is process.stdout:
                        output.extend(chunk)
            result.put(None)
        except OSError:
            result.put("observation_failed")

    for pipe in (process.stdout, process.stderr):
        threading.Thread(target=drain, args=(pipe,), daemon=True).start()
    try:
        for _ in range(2):
            error = result.get(timeout=max(0, deadline - time.monotonic()))
            if error:
                raise RuntimeError(error)
        if os.name == "nt":
            code = process.wait(timeout=max(0, deadline - time.monotonic()))
        else:
            # Keep the leader PID reserved until the group has been killed.
            exited = queue.SimpleQueue()

            def wait_exit():
                try:
                    state = os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOWAIT)
                    exited.put(state.si_status if state.si_code == os.CLD_EXITED else -1)
                except OSError:
                    exited.put(-1)

            threading.Thread(target=wait_exit, daemon=True).start()
            code = exited.get(timeout=max(0, deadline - time.monotonic()))
    except (queue.Empty, subprocess.TimeoutExpired):
        raise RuntimeError("observation_timeout") from None
    if code:
        raise RuntimeError("observation_failed")
    return json.loads(output)


def observe(module, symbols, timeout_ms, max_output_bytes, *, manifest_sha256=None, surface="preferred", receivers=()):
    arguments = ["--module", module, "--surface", surface]
    if manifest_sha256 is not None:
        arguments.extend(["--manifest-sha256", manifest_sha256])
    for name in receivers:
        arguments.extend(["--receiver", name])
    for symbol in symbols:
        arguments.extend(["--symbol", symbol])
    return run_worker("snakebridge_observe.worker", arguments, timeout_ms, max_output_bytes)


def observe_linked(rows, accepted, timeout_ms, max_output_bytes):
    return run_worker("linked", [json.dumps(rows), json.dumps(accepted)], timeout_ms, max_output_bytes)


def run_worker(entry, arguments, timeout_ms, max_output_bytes):
    root = str(Path(__file__).resolve().parent.parent)
    # Explicit prepared roots are inherited by the isolated contained child.
    roots = list(dict.fromkeys([root] + [p for p in sys.path if p and os.path.isabs(p)]))
    bootstrap = "import sys,runpy; sys.stdin.buffer.read(1) or sys.exit(1); n=int(sys.argv[1]); sys.path[:0]=sys.argv[2:2+n]; entry=sys.argv[2+n]; sys.argv=[entry]+sys.argv[3+n:]; runpy.run_module(entry,run_name='__main__')"
    # The Windows venv launcher can spawn its actual interpreter before we
    # attach the launcher's process to our Job. Start the real interpreter;
    # the explicit roots above preserve the selected environment under -I -S.
    executable = sys._base_executable if os.name == "nt" else sys.executable
    command = [executable, "-I", "-S", "-B", "-X", "utf8", "-c", bootstrap, str(len(roots)), *roots, entry, *arguments]
    deadline = time.monotonic() + timeout_ms / 1000
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, start_new_session=True) as process:
        job = None
        try:
            if os.name == "nt":
                job = windows_job(process)
            process.stdin.write(b"1")
            process.stdin.close()
            return capture(process, deadline, max_output_bytes)
        finally:
            if job:
                kernel, handle = job
                terminated = kernel.TerminateJobObject(handle, 1)
                kernel.CloseHandle(handle)
                if not terminated:
                    process.kill()
                    raise RuntimeError("observation_cleanup_failed")
            elif os.name == "nt":
                process.kill()
            else:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass


def main():
    parser = argparse.ArgumentParser(description="Observe selected Python symbols explicitly")
    parser.add_argument("--module")
    parser.add_argument("--linked-selection", help="explicit reviewed unary rows as JSON")
    parser.add_argument("--accept-unavailable", action="append", default=[])
    parser.add_argument("--source")
    parser.add_argument("--receiver", action="append", default=[])
    parser.add_argument("--symbol", action="append", default=[])
    parser.add_argument("--surface", choices=("preferred", "full", "linked"), default="preferred")
    parser.add_argument("--timeout-ms", type=int, default=10_000)
    parser.add_argument("--max-output-bytes", type=int, default=1_048_576)
    parser.add_argument("--format", choices=["json", "etf"], default="json")
    parser.add_argument("--output")
    parser.add_argument("--manifest-sha256", help="optional operator-supplied Python lock or environment manifest SHA-256")
    options = parser.parse_args()
    if not 1 <= options.timeout_ms <= 300_000 or not 1024 <= options.max_output_bytes <= 16_777_216 or len(options.symbol) + len(options.receiver) > 256:
        parser.error("invalid observation limits")
    if bool(options.module) == bool(options.linked_selection):
        parser.error("select one module or linked selection")
    if options.linked_selection and (options.source or options.symbol or options.manifest_sha256):
        parser.error("linked selection does not accept module controls")
    if not options.linked_selection and options.accept_unavailable:
        parser.error("signature review is a linked selection control")
    try:
        if options.linked_selection:
            if len(options.linked_selection.encode("utf-8")) > 1_048_576:
                raise ValueError("selection_limit")
            data = observe_linked(json.loads(options.linked_selection), options.accept_unavailable,
                                  options.timeout_ms, options.max_output_bytes)
        elif options.source:
            if options.symbol or options.manifest_sha256:
                parser.error("source inventory requires selection at plan time")
            from .static_inventory import inventory
            data = inventory(options.module, options.source)
        else:
            data = observe(options.module, options.symbol, options.timeout_ms, options.max_output_bytes,
                           manifest_sha256=options.manifest_sha256, surface=options.surface, receivers=options.receiver)
        output = encode(data) if options.format == "etf" else json.dumps(data, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode("utf-8")
        if len(output) > options.max_output_bytes:
            raise RuntimeError("observation_output_limit")
        if options.output:
            with open(options.output, "xb") as stream:
                stream.write(output)
        else:
            sys.stdout.buffer.write(output)
    except (RuntimeError, ValueError, OSError, subprocess.TimeoutExpired) as error:
        print("Observation failed: " + (str(error) if isinstance(error, RuntimeError) else type(error).__name__), file=sys.stderr)
        raise SystemExit(1) from None


if __name__ == "__main__":
    main()
