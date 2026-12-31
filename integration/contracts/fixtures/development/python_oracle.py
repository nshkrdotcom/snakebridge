"""Independent development oracle: direct upstream calls, no Bridge/Pit imports.

Run with the same pinned CPython 3.13 environment as the generated guest. The
package inventory is checked by prepare.py before this process starts. This
program deliberately does not read generated wrappers, compiler output, or the
scenario catalog. It computes observations from the native library itself.
"""
from __future__ import annotations

import argparse
import importlib.metadata
import json
import os
from pathlib import Path
import sys


VERSIONS = {
    "packaging": "26.4", "idna": "3.18", "click": "8.4.2",
    "pyhumps": "3.8.0", "wcwidth": "0.9.5", "webcolors": "24.8.0",
    "httpx": "0.28.1", "pillow": "13.0.0", "pyyaml": "6.0.3",
    "parso": "0.8.7", "charset-normalizer": "3.5.3", "pygments": "2.21.0",
}


def encoded(value):
    if isinstance(value, bytes):
        return {"bytes_hex": value.hex()}
    if value is None or type(value) in (str, int, bool, float):
        return value
    if type(value) in (list, tuple):
        return [encoded(item) for item in value]
    if type(value) is dict and all(type(key) is str for key in value):
        return {key: encoded(item) for key, item in value.items()}
    raise TypeError(f"native output outside this finite oracle: {type(value).__name__}")


def completed(value, identity="value"):
    return {"id": identity, "status": "completed", "value": encoded(value), "error": None}


def observe(family, role):
    installed = importlib.metadata.version(family)
    if installed != VERSIONS[family]:
        raise RuntimeError(f"wrong native package version: {family} {installed}")
    if role == "negative":
        # Each negative supplies a JSON object for a declared string, bytes, or
        # integer input (adler2 supplies text for bytes in the Rust oracle).
        # This is an independent domain witness, not an attempted native call
        # followed by pretending its effects did not happen. The real generated
        # wrapper must reject before foreign dispatch; its error code and empty
        # physical effect inventory are compared by the generic runner.
        return [{"id": "value", "status": "rejected", "value": None,
                 "error": {"code": "invalid_arguments", "message": "outside declared native input domain"}}]

    if family == "packaging":
        from packaging.utils import canonicalize_name
        result = canonicalize_name("Snake_Bridge", **({"validate": True} if role == "declared" else {}))
    elif family == "idna":
        import idna
        result = idna.encode("bücher.de") if role == "selection_only" else idna.decode(b"xn--bcher-kva.de")
    elif family == "click":
        import click
        result = click.unstyle("\x1b[31mred\x1b[0m") if role == "selection_only" else click.style("word", fg="green", bold=True)
    elif family == "pyhumps":
        import humps
        result = humps.decamelize("someKey" if role == "selection_only" else [{"someKey": 1}, {"anotherKey": [2, 3]}])
    elif family == "wcwidth":
        from wcwidth import wcswidth
        result = wcswidth("漢字") if role == "selection_only" else wcswidth("·", ambiguous_width=2)
    elif family == "webcolors":
        import webcolors
        result = webcolors.normalize_hex("#abc") if role == "selection_only" else webcolors.hex_to_name("#ff0000", spec="css3")
    elif family == "httpx":
        import httpx
        if role == "selection_only":
            result = httpx.codes.is_client_error(404)
        else:
            response = httpx.Response(200, content=b"abc")
            try:
                body = response.read()
                observations = [completed({"handle_kind": "httpx_response"}, "create"), completed(body, "read")]
            finally:
                response.close()
            if not response.is_closed:
                raise RuntimeError("native HTTP response did not close")
            return observations
    elif family == "pillow":
        # Importing this actual extension is mandatory. An unavailable native
        # module is an environment failure, never a substituted Python oracle.
        from PIL import Image, _imaging
        if not getattr(_imaging, "__file__", "").endswith((".so", ".pyd")):
            raise RuntimeError("Pillow native extension is required")
        if role == "selection_only":
            result = Image.getmodebands("RGB")
        else:
            image = Image.new("L", (2, 2), color=7)
            try:
                pixel = image.getpixel((1, 1))
                observations = [completed({"handle_kind": "pil_image"}, "create"), completed(pixel, "pixel")]
            finally:
                image.close()
            try:
                image.getpixel((1, 1))
            except ValueError:
                return observations
            raise RuntimeError("native image remained usable after close")
    elif family == "pyyaml":
        import yaml
        result = yaml.safe_load("name: snake\nvalues: [1, 2, 3]\n" if role == "selection_only" else "outer:\n  inner: [true, false, null]\n")
    elif family == "parso":
        from parso.utils import split_lines
        result = split_lines("one\ntwo") if role == "selection_only" else split_lines("one\r\ntwo", keepends=True)
    elif family == "charset-normalizer":
        from charset_normalizer.utils import is_accentuated, remove_accent
        result = is_accentuated("é") if role == "selection_only" else remove_accent("é")
    elif family == "pygments":
        from pygments.util import get_bool_opt
        result = get_bool_opt({"enabled": "yes"}, "enabled") if role == "selection_only" else get_bool_opt({}, "enabled", default=True)
    else:
        raise ValueError("unknown native family")
    return [completed(result)]


def main():
    if sys.version_info[:2] != (3, 13):
        raise RuntimeError("this development cycle is pinned to CPython 3.13")
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("family", choices=sorted(VERSIONS))
    parser.add_argument("role", choices=("selection_only", "declared", "negative"))
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    words = sys.argv[1:]
    words = words[:words.index("--")] if "--" in words else words
    singletons = [word.partition("=")[0] for word in words if word.startswith("--")]
    if len(singletons) != len(set(singletons)):
        parser.error("duplicate singleton option")
    args = parser.parse_args()
    root = args.root.absolute()
    if root.is_symlink() or not root.is_dir() or any(root.iterdir()):
        raise RuntimeError("fresh empty native effect directory required")
    output = args.output.absolute()
    if output.parent != root or output.name != "observation.json":
        raise RuntimeError("native observation must be inside its owned directory")
    values = observe(args.family, args.role)
    # The chosen families perform no file effects; this checks the physical
    # native directory, not a caller-provided claim about effect count.
    if any(root.iterdir()):
        raise RuntimeError("unexpected native file effect")
    record = {"schema": "snakebridge.ffi.observation/1", "status": "completed",
              "values": values, "effects": {}, "cleanup": "complete", "live_objects": 0}
    with output.open("x", encoding="utf-8") as stream:
        json.dump(record, stream, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)
        stream.flush()
        os.fsync(stream.fileno())


if __name__ == "__main__":
    main()
