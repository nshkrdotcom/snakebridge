"""Explicit preparation-only binding to a selected private virtual environment."""
import hashlib
import importlib
import json
import os
from pathlib import Path
import re
import sys


def home(text):
    values = re.findall(r"^[\t ]*home[\t ]*=[\t ]*([^\r\n]*)", text, re.MULTILINE)
    if len(values) != 1 or not Path(values[0].strip()).is_absolute():
        raise ValueError("one absolute pyvenv home required")
    return Path(values[0].strip())


def binding(launcher):
    launcher = Path(launcher)
    if not launcher.is_absolute():
        raise ValueError("absolute launcher required")
    prefix = Path(sys.prefix).resolve(strict=True)
    config = launcher.parent.parent / "pyvenv.cfg"
    if config.parent.resolve(strict=True) != prefix:
        raise ValueError("selected launcher and prepared environment differ")
    with config.open("rb") as stream:
        raw = stream.read(65_537)
    if len(raw) > 65_536:
        raise ValueError("pyvenv config limit")
    base = home(raw.decode("utf-8"))
    if not base.is_dir():
        raise ValueError("pyvenv home is missing")
    program = base / "python.exe" if os.name == "nt" else launcher
    if not program.is_file():
        raise ValueError("actual interpreter is missing")
    roots = {}
    for name in ("snakebridge_guest", "snakepit_guest"):
        module = importlib.import_module(name)
        root = Path(module.__file__).parent.resolve(strict=True)
        if root.name != name or not root.is_relative_to(prefix):
            raise ValueError("SDK outside selected prepared environment")
        roots[name] = root.as_posix()
    return {"launcher": launcher.as_posix(), "program": program.as_posix(),
            "environment_roots": roots,
            "pyvenv_cfg": {"path": config.as_posix(), "sha256": hashlib.sha256(raw).hexdigest()}}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("one absolute selected launcher required")
    print(json.dumps(binding(sys.argv[1]), sort_keys=True, separators=(",", ":")))
