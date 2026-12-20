# Native development and release evidence

[Canonical owners](composition_and_packaging.md) define the release graph.
Keep Blitz and documentation tooling at the workspace root.

## Native source and docs

Use sibling repositories named `snakepit` and `snakebridge`:

```sh
python3 scripts/check_toolchain.py source
scripts/check.sh
```

The script resolves tooling and component dependencies, compiles and tests all
source projects via Blitz, runs the offline downstream compiler/Docs
fixture, builds composition docs, then checks formatting. Individual projects
retain `mix deps.get`, `mix compile` and `mix test`. Run `mix format` explicitly
when applying formatting; the qualification script does not edit sources.
The root `mix docs` alias runs `mix deps.get` before the composition's real
ExDoc task. Neither normal compilation nor offline compiler tests need to
launch a Python worker.

## Consumer qualification

Use SnakeBridge's `scripts/check_consumer.sh` for the mixed sibling graph.
Before publishing, resolve the same four roots from a signed isolated registry
with `scripts/check_hex_consumer.sh URL PUBLIC_KEY ARCHIVE_DIRECTORY`. Require
one owner per module and asset, matching archive bytes and a detached consumer
without source paths. Check Lite alone separately for accidental Full edges.
These are pending gates. No Hex producer or publication is enabled here.

## Real transport prerequisites and evidence

```sh
python3 scripts/check_toolchain.py grpc
python3 scripts/check_toolchain.py generate
```

`grpc` requires Erlang, Elixir, Mix, Python `grpc` and `google.protobuf`.
`generate` additionally requires `protoc`, `protoc-gen-elixir`, and Python
`grpc_tools`. The schema gate requires `protoc-gen-elixir` 0.17.1. It compares
the complete regenerated Elixir tree with Pit's checked-in output before
checking cross-language descriptor, RPC and wire compatibility.

```sh
scripts/check_schema.sh ../snakepit
```

The same neutral `.proto` owns both language bindings. Python guest execution,
reflection and object tables belong to Bridge. Pit owns the neutral protocol
and its Elixir transport; it contains no Python guest implementation.

Missing prerequisites cause exit code 2 and a `blocked` report. A missing tool,
blocked dependency download, static inspection, or independent Python probe
cannot be reported as native, package, downstream, or actual public gRPC success.
Keep the individual outcomes and exact commands in the handoff.

## Explicit runtime integration profiles

```sh
scripts/check_runtime.sh --offline
scripts/check_python.sh
scripts/check_runtime.sh
scripts/check_runtime.sh --remote --config /absolute/path/remote.exs
scripts/check_runtime.sh --owned --config /absolute/path/owned.exs
```

Remote/owned configuration is a trusted Elixir Config file loaded only in an isolated fixture copy. No custom process environment variable selects a topology or carries its options. Example remote file:

```elixir
import Config
config :snakebridge_runtime_fixture, :remote,
  endpoint: "worker.example.org:7443", worker_id: "remote-worker",
  token_file: "/run/secrets/worker.token", cacertfile: "/etc/worker-ca.pem"
```

Owned file:

```elixir
import Config
config :snakebridge_runtime_fixture, :owned,
  allow_systemd: true, user: "fixture-account", python: "/absolute/venv/bin/python"
```

The owned profile requires the Systemd system manager, version 254+, cgroup v2, controller permissions and a service account resolving to the invoking UID. It retains records on unresolved reclamation. Attachment and deterministic provider fixtures do not prove physical reclamation. Separate test file lists avoid inadvertently selecting remote or owned profiles. The local/default profile is an attached fixture; no provider is auto-selected.

