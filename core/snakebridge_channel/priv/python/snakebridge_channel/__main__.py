"""Explicit user-managed or host-owned guest process entry point."""
import argparse
import json
import os
from pathlib import Path
from importlib import import_module
import sys
import hashlib
from importlib import metadata, util


def verify_installed():
    distribution = metadata.distribution("snakebridge-guest")
    files = {str(entry): entry for entry in distribution.files or ()}
    names = ("snakebridge_channel/__init__.py", "snakebridge_channel/__main__.py",
             "snakebridge_channel/protocol_pb2.py", "snakebridge_channel/protocol_pb2_grpc.py",
             "snakebridge_channel/schema_identity.json", "snakebridge_guest/__init__.py")
    if not all(name in files for name in names):
        raise ValueError("incomplete guest distribution")
    paths = {name: Path(distribution.locate_file(files[name])).resolve() for name in names}
    for package in ("snakebridge_channel", "snakebridge_guest"):
        spec = util.find_spec(package)
        if spec is None or spec.origin is None or Path(spec.origin).resolve() != paths[package + "/__init__.py"]:
            raise ValueError("guest package origin mismatch")
    if Path(__file__).resolve() != paths["snakebridge_channel/__main__.py"]:
        raise ValueError("guest entry point origin mismatch")
    data = paths["snakebridge_channel/schema_identity.json"].read_bytes()
    if len(data) > 4096:
        raise ValueError("invalid schema identity")
    identity = json.loads(data)
    if identity.get("protocol") != 1 or identity.get("body_contract") != "snakepit.body/3" or identity.get("runtime_abi") != "snakebridge.abi/2":
        raise ValueError("guest distribution contract mismatch")
    for name, key in (("protocol_pb2.py", "bindings_sha256"), ("protocol_pb2_grpc.py", "grpc_bindings_sha256")):
        if hashlib.sha256(paths["snakebridge_channel/" + name].read_bytes()).hexdigest() != identity.get(key):
            raise ValueError("guest binding identity mismatch")


def main():
    parser = argparse.ArgumentParser(description="Run the authenticated SnakeBridge gRPC guest")
    parser.add_argument("--installed", action="store_true", help="require assembled distribution identity")
    parser.add_argument("--listen", required=True)
    parser.add_argument("--worker-id", required=True)
    parser.add_argument("--token-file", required=True)
    parser.add_argument("--tls-cert")
    parser.add_argument("--tls-key")
    parser.add_argument("--client-ca")
    parser.add_argument("--insecure-loopback", action="store_true", help="explicit development fixture on 127.0.0.1 or ::1")
    parser.add_argument("--session-ttl-ms", type=int, default=30_000)
    parser.add_argument("--max-frame-bytes", type=int, default=8_388_608)
    parser.add_argument("--maximum-concurrent-rpcs", type=int, default=32)
    parser.add_argument("--trust-profile", choices=("contract_bound", "trusted_dynamic", "constrained_service"), default="contract_bound")
    parser.add_argument("--export-table")
    parser.add_argument("--adapter", action="append", default=[], help="trusted module:factory")
    parser.add_argument("--environment-file", help="bounded operator-attested compatibility claims JSON")
    args = parser.parse_args()
    try:
        from .server import create_server, read_token
    except ImportError:
        parser.exit(2, "SnakeBridge channel requires grpcio and protobuf in this Python environment.\n")
    try:
        if args.installed or (Path(__file__).resolve().parent / "schema_identity.json").is_file():
            verify_installed()
        adapters = []
        for entry in args.adapter:
            module, separator, factory = entry.partition(":")
            if not separator or not module or not factory:
                raise ValueError("adapter must be module:factory")
            adapters.append(getattr(import_module(module), factory)())
        claims = None
        if args.environment_file:
            with open(args.environment_file, "rb") as handle:
                data = handle.read(65537)
            if len(data) > 65536:
                raise ValueError("environment claims exceed limit")
            claims = {"operator_attested": json.loads(data)}
        if (args.trust_profile == "contract_bound") != (args.export_table is not None):
            raise ValueError("export table and profile disagree")
        table = None
        if args.export_table is not None:
            with Path(args.export_table).open("rb") as handle:
                raw = handle.read(16_777_217)
            if len(raw) > 16_777_216:
                raise ValueError("export table exceeds limit")
            table = json.loads(raw)
        launch_secret = None
        credentials = os.environ.get("CREDENTIALS_DIRECTORY")
        if credentials:
            proof = Path(credentials) / "snakepit-launch-proof"
            if proof.is_file():
                with proof.open("rb") as handle:
                    launch_secret = handle.read(33)
                if len(launch_secret) != 32:
                    raise ValueError("invalid launch credential")
        server, service, endpoint = create_server(listen=args.listen, worker_id=args.worker_id,
            token=read_token(args.token_file), tls_cert=args.tls_cert, tls_key=args.tls_key,
            client_ca=args.client_ca, insecure_loopback=args.insecure_loopback,
            session_ttl_ms=args.session_ttl_ms, max_frame_bytes=args.max_frame_bytes,
            maximum_concurrent_rpcs=args.maximum_concurrent_rpcs, trust_profile=args.trust_profile,
            adapters=adapters, export_table=table, environment_claims=claims, launch_secret=launch_secret)
        server.start()
        service.start()
    except (ValueError, OSError, ImportError, AttributeError):
        parser.exit(2, "SnakeBridge channel configuration or bind failed.\n")
    print(json.dumps({"event": "ready", "endpoint": endpoint, "worker_id": service.worker_id,
                      "incarnation_id": service.incarnation_id}), flush=True)
    try:
        server.wait_for_termination()
    except KeyboardInterrupt:
        service.stop()
        server.stop(grace=0)
    return 0


if __name__ == "__main__":
    sys.exit(main())
