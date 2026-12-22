# Public runtime integration fixture

For development with persistent guests use [the source consumer](../../guides/contract_development.md). The Full comparison runs the same generated operations through Direct with pooling disabled.

This is a non-product Mix consumer of the source Pit and Bridge compositions.
It uses the same generated binding for direct endpoints, two pools, resource
operations and externally managed network workers. It is part of qualification,
not part of any published package.

```sh
mix deps.get
mix test
mix test test/runtime_test.exs --include grpc
```

The normal test run includes the offline compiler/Docs regression. The explicit
gRPC gate requires Python and the channel's `grpcio`/`protobuf` dependencies.
It starts separately managed Python servers, verifies ready receipts, and
exercises:

- Two independently managed direct endpoints with no pools.
- The same generated calls through two pools with different queue limits.
- Loss and restart of one pool while its sibling and endpoint-owned scope live.
- A distinct selection implementation using the same public service contract.
- A TCP connection dropped after a Python dispatch barrier, with the caller
  receiving unknown and the attached worker continuing its work.
- Rejection of a handle after the worker incarnation is replaced.

The ordinary gRPC fixture manager owns its test subprocesses. The attached
Elixir endpoints have no kill authority. The separate owned gate below uses the
actual production lifecycle adapter. Neither is evidence of completed host
qualification until the corresponding gate runs on its supported environment.

For a separately operated TLS worker, install `fixtures/snakebridge_fixture.py`
on that worker, set `SNAKEBRIDGE_REMOTE_ENDPOINT`, `SNAKEBRIDGE_REMOTE_WORKER_ID`,
`SNAKEBRIDGE_REMOTE_TOKEN_FILE` and `SNAKEBRIDGE_REMOTE_CA_FILE`, then run:

```sh
mix test test/remote_test.exs --include remote
```

## Explicit owned host qualification

This gate starts a system-manager service and reclaims its cgroup. Enable it
only on a host where that operation is intended:

```sh
SNAKEBRIDGE_RUN_SYSTEMD=1 \
SNAKEBRIDGE_SYSTEMD_USER=your_local_account \
mix test test/owned_test.exs --include systemd
```

Set `SNAKEBRIDGE_SYSTEMD_PYTHON=/absolute/venv/bin/python` when the configured
interpreter differs from the host's `python3`. The selected account must resolve
to the invoking user's UID; the fixture checks this with `id` before launching
anything. This keeps its generated directory at 0700 and token at 0600. The
account must also read the interpreter and installed package assets.
The host needs Linux with cgroup v2, systemd 254+, GNU `timeout`, `sync`, `find`,
POSIX `env` and `id`, and permission to create the system service. Python requires the
declared channel dependencies. The fixture explicitly budgets 1 GiB of memory
and 64 tasks for its guest.

`owned_test.exs` builds `Guest.profile`, starts the real Systemd/Lifecycle/Owned
composition, relies on bounded authenticated channel readiness, calls the same
generated bindings, creates and closes a scope, then requires both custodian
capacity release and Systemd absence evidence. A private record directory is
removed only after reconciliation proves cleanup. Failure retains those
records. This test does not kill its own BEAM VM or qualify host-crash recovery;
that requires a separate destructive host gate.

The composition configures a `lifecycle_stores` entry independently of desired
workers; its owned worker references that store by ID. Keeping the store in
configuration allows startup reconciliation even after the last owned worker
is removed from the desired topology.

The fixture sets grpc-elixir's global protobuf receive bound to 8,388,603 bytes,
leaving five bytes for the gRPC prefix in the complete 8 MiB frame, and disables
its global channel pooling. This is separate from Snakepit pool policy.

These tests are executable acceptance specifications, but were not run in the
authoring environment: Erlang/Elixir/Mix and grpcio were unavailable. The Python
semantic and observer unit suites are independent, smaller gates.
