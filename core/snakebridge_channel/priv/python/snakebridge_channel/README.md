# SnakeBridge channel guest

This is a runnable Python gRPC server. Python language semantics and resource
tables are implemented by the separate `snakebridge_guest` package under
`snakebridge_runtime`; this package owns authentication, wire framing, exclusive
client sessions, bounded admission and lease-driven cleanup. The canonical
protobuf schema and neutral transport specification belong to Snakepit’s
`snakepit_grpc` source application.

Create an explicit Python environment and install the declared dependencies:

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r core/snakebridge_channel/priv/python/snakebridge_channel/requirements.txt
export PYTHONPATH="$PWD/core/snakebridge_channel/priv/python:$PWD/core/snakebridge_runtime/priv/python"
.venv/bin/python -m snakebridge_channel \
  --listen 127.0.0.1:50051 --worker-id worker-a \
  --token-file /absolute/guest-token --insecure-loopback
```

The install command is an instruction for a provisioned environment; package
resolution and live execution were not run in the authoring environment. The
current candidate versions are grpcio 1.85.4 and protobuf 7.36.2, from their
[official](https://pypi.org/project/grpcio/)
[release metadata](https://pypi.org/project/protobuf/).

Use TLS for any non-fixture endpoint:

```bash
.venv/bin/python -m snakebridge_channel \
  --listen 0.0.0.0:50051 --worker-id worker-a \
  --token-file /absolute/guest-token \
  --tls-cert /absolute/server.pem --tls-key /absolute/server-key.pem \
  --session-ttl-ms 30000 --max-frame-bytes 8388608
```

Add `--client-ca /absolute/client-ca.pem` to require client certificates as well
as bearer authentication. The insecure switch permits only literal loopback
addresses and cannot be combined with TLS arguments. Token contents and private
key material are never printed. After `server.start()` the process emits one
JSON readiness line with `event`, actual bound `endpoint`, `worker_id` and fresh
`incarnation_id`; `--listen 127.0.0.1:0` therefore reports the assigned port.

Host-supplied Python execution is synchronous and has the permissions of this
process. gRPC admission is bounded; one active operation owns the guest. The
lease uses local monotonic time. Renew can run while Python executes. Expiry or
Close blocks new work, and resource cleanup waits for that call to return.
Failed or hanging finalizers quarantine the guest; they never grant a new owner
access to abandoned objects. No channel method launches or kills an OS process.

Both source private directories appear on `PYTHONPATH` during development.
Weld projects them into a single published `snakebridge/priv/python` directory,
which supplies both packages. A downstream host obtains this path from the
surviving `:snakebridge` application. No Python assets are projected into the
published `snakepit` product.

Run the wire/lease and live-network tests from the repository with
`scripts/check_python.sh`. Missing grpcio/protobuf makes live tests explicitly
skip, and the gate exits nonzero instead of granting channel acceptance. Run
`scripts/check_schema.sh ../snakepit` after installing `protoc`, the Elixir
protobuf escript and matching `grpcio-tools==1.85.4`. The authored descriptor and
stubs are not claimed to be generated output until that actual compiler
equivalence gate passes.
