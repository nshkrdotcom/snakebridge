"""Bounded explicit observer runner for POSIX hosts; never a Mix compiler hook."""
import argparse
import json
import os
import selectors
import signal
import subprocess
import sys
import time
from pathlib import Path

from .etf import encode


def observe(module, symbols, timeout_ms, max_output_bytes, *, manifest_sha256=None, surface="preferred"):
    if os.name != "posix" or not hasattr(os, "waitid") or not hasattr(os, "WNOWAIT"):
        raise RuntimeError("observer_requires_posix_waitid_and_process_groups")
    root = str(Path(__file__).resolve().parent.parent)
    # Propagate the actual selected import paths explicitly, even under -I.
    # Empty paths are not implicit cwd authority.
    roots = list(dict.fromkeys([root] + [p for p in sys.path if p and os.path.isabs(p)]))
    bootstrap = "import sys,runpy; n=int(sys.argv[1]); sys.path[:0]=sys.argv[2:2+n]; sys.argv=['snakebridge_observe.worker']+sys.argv[2+n:]; runpy.run_module('snakebridge_observe.worker',run_name='__main__')"
    command = [sys.executable, "-I", "-c", bootstrap, str(len(roots)), *roots, "--module", module, "--surface", surface]
    if manifest_sha256 is not None:
        command.extend(["--manifest-sha256", manifest_sha256])
    for symbol in symbols:
        command.extend(["--symbol", symbol])
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, start_new_session=True)
    selector = selectors.DefaultSelector()
    selector.register(process.stdout, selectors.EVENT_READ, "stdout")
    selector.register(process.stderr, selectors.EVENT_READ, "stderr")
    chunks = {"stdout": bytearray(), "stderr": bytearray()}
    deadline = time.monotonic() + timeout_ms / 1000
    try:
        while selector.get_map():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError("observation_timeout")
            for key, _ in selector.select(min(remaining, 0.05)):
                data = os.read(key.fileobj.fileno(), 8192)
                if not data:
                    selector.unregister(key.fileobj)
                    continue
                chunks[key.data].extend(data)
                if sum(len(value) for value in chunks.values()) > max_output_bytes:
                    raise RuntimeError("observation_output_limit")
        # Observe exit without reaping. The leader's PID must remain reserved
        # until its process group is signalled, avoiding a PID-reuse kill race.
        while True:
            state = os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT)
            if state is not None:
                returncode = state.si_status if state.si_code == os.CLD_EXITED else -state.si_status
                break
            if time.monotonic() >= deadline:
                raise RuntimeError("observation_timeout")
            time.sleep(0.005)
        if returncode != 0:
            raise RuntimeError("observation_failed")
        return json.loads(chunks["stdout"])
    finally:
        # The child and any descendants it keeps in this process group belong
        # to this explicit tool run. Arbitrary code may escape; no sandbox claim.
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()
        selector.close()
        process.stdout.close()
        process.stderr.close()


def main():
    parser = argparse.ArgumentParser(description="Observe selected Python symbols explicitly")
    parser.add_argument("--module", required=True)
    parser.add_argument("--source")
    parser.add_argument("--symbol", action="append", default=[])
    parser.add_argument("--surface", choices=("preferred", "full"), default="preferred")
    parser.add_argument("--timeout-ms", type=int, default=10_000)
    parser.add_argument("--max-output-bytes", type=int, default=1_048_576)
    parser.add_argument("--format", choices=["json", "etf"], default="json")
    parser.add_argument("--output")
    parser.add_argument("--manifest-sha256", help="optional operator-supplied Python lock or environment manifest SHA-256")
    options = parser.parse_args()
    if not 1 <= options.timeout_ms <= 300_000 or not 1024 <= options.max_output_bytes <= 16_777_216 or len(options.symbol) > 256:
        parser.error("invalid observation limits")
    try:
        if options.source:
            if options.symbol or options.manifest_sha256:
                parser.error("source inventory requires selection at plan time")
            from .static_inventory import inventory
            data = inventory(options.module, options.source)
        else:
            data = observe(options.module, options.symbol, options.timeout_ms, options.max_output_bytes,
                           manifest_sha256=options.manifest_sha256, surface=options.surface)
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
