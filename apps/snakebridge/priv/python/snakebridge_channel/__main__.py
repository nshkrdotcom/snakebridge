"""Explicit user-managed or host-owned guest process entry point."""
import argparse
import json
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
    args = parser.parse_args()
    try:
        from .server import create_server, read_token
    except ImportError:
        parser.exit(2, "SnakeBridge channel requires grpcio and protobuf in this Python environment.\n")
    try:
        server, service, endpoint = create_server(listen=args.listen, worker_id=args.worker_id,
            token=read_token(args.token_file), tls_cert=args.tls_cert, tls_key=args.tls_key,
            client_ca=args.client_ca, insecure_loopback=args.insecure_loopback,
            session_ttl_ms=args.session_ttl_ms, max_frame_bytes=args.max_frame_bytes,
            maximum_concurrent_rpcs=args.maximum_concurrent_rpcs)
        server.start()
        service.start()
    except (ValueError, OSError):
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
