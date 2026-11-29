#!/usr/bin/env python3
"""Assemble a self-contained guest distribution source tree; never install implicitly."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PACKAGES = [ROOT/"core/snakebridge_runtime/priv/python/snakebridge_guest",
            ROOT/"apps/snakebridge/priv/python/snakebridge_channel"]

def assemble(destination, schema):
    destination = Path(destination).resolve()
    schema = Path(schema).resolve()
    raw = schema.read_bytes()
    if schema.name != "snakepit_channel.proto" or b"service Endpoint" not in raw:
        raise ValueError("explicit canonical Snakepit schema required")
    destination.mkdir(parents=True, exist_ok=False)
    for package in PACKAGES:
        shutil.copytree(package, destination/package.name,
                        ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    shutil.copyfile(ROOT/"python/pyproject.toml", destination/"pyproject.toml")
    shutil.copyfile(ROOT/"LICENSE", destination/"LICENSE")
    metadata = {"protocol": 1, "schema_sha256": hashlib.sha256(raw).hexdigest(),
                "bindings_sha256": hashlib.sha256((PACKAGES[1]/"protocol_pb2.py").read_bytes()).hexdigest()}
    (destination/"snakebridge_channel/schema_identity.json").write_text(json.dumps(metadata, indent=2)+"\n")
    return destination

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("destination")
    parser.add_argument("--schema", required=True)
    parser.add_argument("--build", action="store_true")
    args = parser.parse_args()
    directory = assemble(args.destination, args.schema)
    if args.build:
        subprocess.run([sys.executable, "-m", "build", str(directory)], check=True)
    print(directory)
