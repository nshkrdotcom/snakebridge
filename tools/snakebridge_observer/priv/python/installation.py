"""Explicit preparation-only binding to a selected private virtual environment."""
import hashlib
import importlib
import json
import os
from pathlib import Path
import re
import sys
import sysconfig


def home(text):
    values = re.findall(r"^[\t ]*home[\t ]*=[\t ]*([^\r\n]*)", text, re.MULTILINE)
    if len(values) != 1 or not Path(values[0].strip()).is_absolute():
        raise ValueError("one absolute pyvenv home required")
    return Path(values[0].strip())


def inventory(site):
    files = {}
    pending = [site]
    count = total = 0
    while pending:
        directory = pending.pop()
        with os.scandir(directory) as children:
            for index, item in enumerate(children):
                count += 1
                relative = Path(item.path).relative_to(site)
                key = relative.as_posix()
                if (count > 16384 or index >= 4096 or len(relative.parts) > 32
                        or len(key.encode()) > 512 or "\\" in key):
                    raise ValueError("Python installation inventory limit")
                if item.is_dir(follow_symlinks=False):
                    pending.append(item.path)
                elif (item.is_file(follow_symlinks=False) and len(files) < 4096
                      and item.stat(follow_symlinks=False).st_size <= 268435456):
                    total += item.stat(follow_symlinks=False).st_size
                    if total > 1_073_741_824:
                        raise ValueError("Python installation byte limit")
                    with open(item.path, "rb") as source:
                        files[key] = hashlib.file_digest(source, "sha256").hexdigest()
                else:
                    raise ValueError("unsupported Python installation entry")
    return files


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
    site = Path(sysconfig.get_path("purelib")).resolve(strict=True)
    if (site != Path(sysconfig.get_path("platlib")).resolve(strict=True)
            or not site.is_relative_to(prefix) or site.name != "site-packages"
            or sys.prefix == sys.base_prefix):
        raise ValueError("expected a single private site-packages directory")
    if re.findall(r"^\s*include-system-site-packages\s*=\s*(\S+)", raw.decode().lower(), re.M) != ["false"]:
        raise ValueError("system site packages must be disabled")
    base_paths = [Path(p).resolve() for p in (sys.base_prefix, sys.base_exec_prefix)]
    for entry in map(Path, sys.path):
        resolved = entry.resolve()
        if resolved not in (site, prefix) and not any(resolved.is_relative_to(p) for p in base_paths):
            raise ValueError("unexpected Python import root")
    for name in ("snakebridge_guest", "snakepit_guest"):
        module = importlib.import_module(name)
        if Path(module.__file__).resolve(strict=True) != site / name / "__init__.py":
            raise ValueError("SDK outside the selected site-packages directory")
    return {"launcher": launcher.as_posix(), "program": program.as_posix(),
            "environment": {"site": site.relative_to(prefix).as_posix(), "files": inventory(site)},
            "pyvenv_cfg": {"path": config.as_posix(), "sha256": hashlib.sha256(raw).hexdigest()}}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("one absolute selected launcher required")
    print(json.dumps(binding(sys.argv[1]), sort_keys=True, separators=(",", ":")))
