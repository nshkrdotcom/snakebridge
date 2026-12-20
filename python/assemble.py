#!/usr/bin/env python3
"""Assemble a self-contained guest distribution source tree; never install implicitly."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGES = [ROOT/"core/snakebridge_runtime/priv/python/snakebridge_guest",
            ROOT/"core/snakebridge_channel/priv/python/snakebridge_channel"]

def descriptor_identity(schema):
    # The build explicitly receives a canonical schema and a local protoc.
    # No installation or network fallback; verify before publication.
    with tempfile.TemporaryDirectory() as temporary:
        output = Path(temporary) / "schema.pb"
        subprocess.run(["protoc", f"--proto_path={schema.parent}",
                        f"--descriptor_set_out={output}", schema.name], check=True)
        checker = """
import hashlib, sys
from pathlib import Path
from google.protobuf import descriptor_pb2
from snakebridge_channel.protocol_pb2 import DESCRIPTOR
from snakebridge_channel.protocol_pb2_grpc import METHODS, SERVICE
files = descriptor_pb2.FileDescriptorSet.FromString(Path(sys.argv[1]).read_bytes()).file
if len(files) != 1: raise ValueError('unexpected descriptor set')
def normalize(value):
    value = descriptor_pb2.FileDescriptorProto.FromString(value.SerializeToString())
    value.ClearField('source_code_info')
    for message in value.message_type:
        for field in message.field: field.ClearField('json_name')
    return value
canonical = normalize(files[0])
authored = normalize(descriptor_pb2.FileDescriptorProto.FromString(DESCRIPTOR.serialized_pb))
if canonical != authored: raise ValueError('descriptor mismatch')
if SERVICE != canonical.package + '.' + canonical.service[0].name or list(METHODS) != [m.name for m in canonical.service[0].method]:
    raise ValueError('service mapping mismatch')
print(hashlib.sha256(canonical.SerializeToString(deterministic=True)).hexdigest())
"""
        bootstrap = "import sys; sys.path[:0] = sys.argv[1:3]; sys.argv = sys.argv[2:]; exec(sys.argv.pop())"
        return subprocess.check_output([sys.executable, "-I", "-c", bootstrap,
            str(PACKAGES[0].parent), str(PACKAGES[1].parent), str(output), checker], text=True).strip()


def assemble(destination, schema):
    destination = Path(destination).resolve()
    schema = Path(schema).resolve()
    raw = schema.read_bytes()
    if schema.name != "snakepit_channel.proto" or b"service Endpoint" not in raw:
        raise ValueError("explicit canonical Snakepit schema required")
    descriptor = descriptor_identity(schema)
    destination.mkdir(parents=True, exist_ok=False)
    for package in PACKAGES:
        shutil.copytree(package, destination/package.name,
                        ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    shutil.copyfile(ROOT/"python/pyproject.toml", destination/"pyproject.toml")
    shutil.copyfile(ROOT/"LICENSE", destination/"LICENSE")
    metadata = {"protocol": 1, "body_contract": "snakepit.body/2", "runtime_abi": "snakebridge.abi/2",
                "descriptor_sha256": descriptor, "schema_sha256": hashlib.sha256(raw).hexdigest(),
                "bindings_sha256": hashlib.sha256((PACKAGES[1]/"protocol_pb2.py").read_bytes()).hexdigest(),
                "grpc_bindings_sha256": hashlib.sha256((PACKAGES[1]/"protocol_pb2_grpc.py").read_bytes()).hexdigest()}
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
