#!/usr/bin/env python3
"""Create an immutable-source publication workspace, without modifying checkout Mix files.

Only Full is staged. Its two Pit source edges share one publication dependency. Build caches are local to
this content-addressed copy and reused by subsequent explicit Weld commands.
"""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import os

EXCLUDED = {".git", "_build", "deps", ".weld", ".blitz", ".publication", "__pycache__", ".pytest_cache", "doc", ".DS_Store", ".venv"}
SOURCE = b'{:snakepit_core, path: "../../../snakepit/core/snakepit_core"}'
PUBLISHED = b'{:snakepit, "~> 1.0.0"}'
RUNTIME = "core/snakebridge_runtime/mix.exs"

def stage(repo):
    repo = Path(repo).resolve()
    included = []
    for group in ("apps", "core", "tools", "build_support", "scripts", "config", "guides", "assets"):
        for path in (repo / group).rglob("*"):
            relative = path.relative_to(repo)
            if relative.parts[:2] == ("apps", "snakebridge_lite"):
                continue
            if any(part in EXCLUDED for part in relative.parts):
                continue
            if path.is_symlink():
                raise ValueError(f"publication source contains symlink: {relative}")
            if path.is_file():
                included.append(relative)
    included += [Path(name) for name in ("README.md", "LICENSE", "mix.exs", "mix.lock", ".formatter.exs") if (repo/name).is_file()]
    digest = hashlib.sha256(b"snakebridge-publication/1\0")
    contents = []
    for relative in sorted(included):
        raw = (repo / relative).read_bytes()
        if relative.as_posix() == "apps/snakebridge/mix.exs":
            root_edge = b'{:snakepit, path: "../../../snakepit/core/snakepit"}'
            if raw.count(root_edge) != 1:
                raise ValueError("review Full Snakepit source edge")
            raw = raw.replace(root_edge, PUBLISHED)
        if relative.as_posix() == RUNTIME:
            if raw.count(SOURCE) != 1:
                raise ValueError("source dependency declaration changed; review publication mapping")
            raw = raw.replace(SOURCE, PUBLISHED)
        name = relative.as_posix().encode()
        digest.update(len(name).to_bytes(4, "big") + name + hashlib.sha256(raw).digest())
        contents.append((relative, raw, (repo/relative).stat().st_mode & 0o777))
    root = repo / ".publication"
    root.mkdir(exist_ok=True)
    target = root / digest.hexdigest()
    if not target.exists():
        temporary = Path(tempfile.mkdtemp(prefix="staging-", dir=root))
        try:
            for relative, raw, mode in contents:
                destination = temporary / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(raw)
                destination.chmod(mode)
            # Weld resolves the checkout root and inventories tracked inputs.
            # Give this isolated projection its own local repository.
            subprocess.run(["git", "init", "-q", str(temporary)], check=True)
            subprocess.run(["git", "add", "--", "."], cwd=temporary, check=True)
            subprocess.run(["git", "-c", "user.name=Weld staging", "-c",
                            "user.email=staging@localhost", "-c", "commit.gpgsign=false",
                            "commit", "-qm", "Stage publication sources"], cwd=temporary, check=True)
            try:
                temporary.rename(target)
            except OSError:
                if not target.is_dir():
                    raise
        finally:
            if temporary.exists():
                shutil.rmtree(temporary)
    # Reject edits to the staged authored sources; generated caches are distinct.
    for relative, raw, _mode in contents:
        # Mix may update its lockfile after deps.get. It is a generated build artifact here.
        if relative.name == "mix.lock":
            continue
        if (target/relative).is_symlink() or (target/relative).read_bytes() != raw:
            raise ValueError(f"publication workspace changed: {relative}; remove this stage explicitly")
    return target

if __name__ == "__main__":
    print(stage(sys.argv[1]))
