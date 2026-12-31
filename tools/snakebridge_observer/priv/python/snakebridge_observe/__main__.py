"""Bounded explicit observer runner; never a Mix compiler hook."""
from .arguments import Arguments
import json
import os
import subprocess
import sys
from pathlib import Path

from .etf import encode
from .native_owner import Owner


def observe(owner, module, symbols, timeout_ms, max_output_bytes, *, manifest_sha256=None, surface="preferred", receivers=(), extra_symbols=()):
    arguments = ["--module", module, "--surface", surface]
    if manifest_sha256 is not None:
        arguments.extend(["--manifest-sha256", manifest_sha256])
    for name in receivers:
        arguments.extend(["--receiver", name])
    for symbol in symbols:
        arguments.extend(["--symbol", symbol])
    for extra in extra_symbols:
        arguments.extend(["--extra-symbol", extra])
    entry = "snakebridge_observe.worker"
    root = str(Path(__file__).resolve().parent.parent)
    # Explicit prepared roots are inherited by the isolated contained child.
    roots = list(dict.fromkeys([root] + [p for p in sys.path if p and os.path.isabs(p)]))
    bootstrap = "import sys,runpy; n=int(sys.argv[1]); sys.path[:0]=sys.argv[2:2+n]; entry=sys.argv[2+n]; sys.argv=[entry]+sys.argv[3+n:]; runpy.run_module(entry,run_name='__main__')"
    command = [sys.executable, "-I", "-S", "-B", "-X", "utf8", "-c", bootstrap,
               str(len(roots)), *roots, entry, *arguments]
    result = owner.run(command, limit=max_output_bytes)
    if result.returncode:
        raise RuntimeError("observation_failed")
    return json.loads(result.stdout)


def main():
    parser = Arguments(repeatable=('--receiver', '--symbol', '--extra-symbol'), description="Observe selected Python symbols explicitly")
    parser.add_argument("--module", required=True)
    parser.add_argument("--owner-receipt", required=True)
    parser.add_argument("--original-end-ns", type=int)
    parser.add_argument("--source")
    parser.add_argument("--receiver", action="append", default=[])
    parser.add_argument("--symbol", action="append", default=[])
    parser.add_argument("--extra-symbol", action="append", default=[])
    parser.add_argument("--surface", choices=("preferred", "full", "linked"), default="preferred")
    parser.add_argument("--timeout-ms", type=int, default=10_000)
    parser.add_argument("--max-output-bytes", type=int, default=1_048_576)
    parser.add_argument("--format", choices=["json", "etf"], default="json")
    parser.add_argument("--output")
    parser.add_argument("--manifest-sha256", help="optional operator-supplied Python lock or environment manifest SHA-256")
    options = parser.parse_args()
    if (not 1 <= options.timeout_ms <= 600_000 or not 1024 <= options.max_output_bytes <= 8_388_608
            or len(options.symbol) + len(options.receiver) + len(options.extra_symbol) > 256):
        parser.error("invalid observation limits")
    try:
        if options.source:
            raise RuntimeError("use snakebridge_observe.static_analysis for static source inspection")
        with Owner(options.timeout_ms, options.owner_receipt, [sys.executable], deadline_ns=options.original_end_ns) as owner:
            data = observe(owner, options.module, options.symbol, options.timeout_ms, options.max_output_bytes,
                           manifest_sha256=options.manifest_sha256, surface=options.surface,
                           receivers=options.receiver, extra_symbols=options.extra_symbol)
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
