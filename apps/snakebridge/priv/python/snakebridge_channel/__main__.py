"""Explicit user-managed or host-owned guest process entry point."""
import argparse
import json
from importlib import import_module
import sys


def main():
    parser = argparse.ArgumentParser(description="Run the authenticated SnakeBridge gRPC guest")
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
    parser.add_argument("--trust-profile", choices=("trusted_ffi", "constrained_service"), default="trusted_ffi")
    parser.add_argument("--adapter", action="append", default=[], help="trusted module:factory")
    parser.add_argument("--environment-file", help="bounded operator-attested compatibility claims JSON")
    args = parser.parse_args()
    try:
        from .server import create_server, read_token
    except ImportError:
        parser.exit(2, "SnakeBridge channel requires grpcio and protobuf in this Python environment.\n")
    try:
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
        server, service, endpoint = create_server(listen=args.listen, worker_id=args.worker_id,
            token=read_token(args.token_file), tls_cert=args.tls_cert, tls_key=args.tls_key,
            client_ca=args.client_ca, insecure_loopback=args.insecure_loopback,
            session_ttl_ms=args.session_ttl_ms, max_frame_bytes=args.max_frame_bytes,
            maximum_concurrent_rpcs=args.maximum_concurrent_rpcs, trust_profile=args.trust_profile,
            adapters=adapters, environment_claims=claims)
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
