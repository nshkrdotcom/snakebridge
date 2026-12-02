# Native development, publication and integration

The tooling root coordinates five independent Mix components: Runtime, Compiler, Env, Observer and composition. See [composition and packaging](composition_and_packaging.md). Blitz and Weld remain tooling-only. Ordinary compilation does not launch Python or install packages.

## Fixed source dependencies and explicit publication

Runtime's authored dependency is `{:snakepit_core, path: "../../../snakepit/core/snakepit_core"}`. There is no dependency-mode environment variable or Mix environment alias for publication. `scripts/prepare_publication.py` creates a content-addressed isolated workspace under `.publication/`, replaces that exact declaration with `{:snakepit, "~> 1.0.0"}`, and checks staged authored files before reuse. The source tree is never edited. `scripts/weld.sh` evaluates the staged native graph with real Weld. This is an explicit caller-side adaptation, not an undocumented Weld manifest key or a package alias. The actual Weld projection must retain the public dependency and no private apps or copied Pit modules. The staging operation was exercised; native Weld execution was unavailable.

## Native source and docs

Use sibling repositories named `snakepit` and `snakebridge`:

```sh
python3 scripts/check_toolchain.py source
scripts/check.sh
```

The script resolves tooling and component dependencies, compiles and tests all
five source projects via Blitz, runs the offline downstream compiler/Docs
fixture, builds composition docs, then checks formatting. Individual projects
retain `mix deps.get`, `mix compile` and `mix test`. Run `mix format` explicitly
when applying formatting; the qualification script does not edit sources.
The root `mix docs` alias runs `mix deps.get` before the composition's real
ExDoc task. Neither normal compilation nor offline compiler tests need to
launch a Python worker.

## Real Weld lane

```sh
scripts/weld.sh bootstrap
scripts/weld.sh setup
scripts/weld.sh plan --artifact snakebridge --format json
scripts/weld.sh project --artifact snakebridge --kind full
scripts/verify_weld.sh
```

The wrapper passes the real CLI through unchanged apart from the explicit root
and isolated publication workspace. The manifest selects `apps/snakebridge`; the internal closure
must select Runtime, Compiler, Env and Observer and leave Snakepit external. Flat mode uses
mapped source tests. It does not support `verify.artifact_tests` or configured
smoke, so the independent consumer is outside the artifact manifest.

When Pit 1.0.0 has not been published, use a signed loopback registry containing
its exact prepared archive and all third-party/dev dependencies:

```sh
scripts/verify_weld.sh \
  --registry-url http://127.0.0.1:8765 \
  --registry-public-key /absolute/path/to/public_key
```

Weld's supplied 0.20.3 guide documents these options for isolated qualification.
The declaration remains an ordinary Hex dependency. A path override is not
evidence of Hex installation. `hex_publish_check: false` leaves native and exact
Hex-consumer qualification enabled. No script publishes or pushes anything.

## Independent downstream consumers

First obtain full projected trees from real Weld in each repository. Then run:

```sh
scripts/check_consumer.sh /absolute/pit/full/project /absolute/bridge/full/project
```

The runner checks both projections, copies their regular sources into a new
temporary directory, copies `integration/consumer` and the common runtime
acceptance fixtures, clears inherited Mix code and build paths, then resolves,
compiles and tests the two artifacts together
using ordinary path dependencies. The output directory is retained for review.
The consumer checks the product application identities, absence of private
component/tooling applications, disjoint product modules, Snakepit module code
locations, and Bridge private guest assets. The same run executes generated
public calls over real gRPC, direct workers, two pools, scoped objects,
post-dispatch connection loss and stale-incarnation handling. Python paths come
from the installed product's actual OTP module ownership, with no source-tree
fallback. Native BEAM and Python gRPC dependencies are therefore required.

For ordinary signed Hex consumption of both exact archives together, run:

```sh
scripts/check_hex_consumer.sh \
  http://127.0.0.1:8765 /absolute/path/to/public_key \
  /absolute/path/to/pit/package.tar /absolute/path/to/bridge/package.tar
```

This uses a new Hex home and the ordinary versioned fixture dependencies. It
compares the fetched Hex cache archives with the exact supplied tar bytes before
compilation, retains their SHA-256 hashes and the consumer lock, and runs the
same application/module/asset assertions and public gRPC calls. The public key is supplied explicitly;
the runner enables no unsafe registry flags and needs no signing private key.
The registry must already be serving the two archives and their dependency
closure. Registry construction and Weld's exact-byte package qualification are
separate prerequisites, not fabricated by this consumer script.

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
cannot be reported as native, Weld, downstream, or actual public gRPC success.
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

## Supplied tool contracts

`weld_guides.zip::guides/manifest_reference.md` defines closed schema 2,
canonical dependency declarations, flat identities and private-asset rules.
`weld_guides.zip::guides/release_process.md` documents signed candidate registry
qualification. `weld_guides.zip::guides/consumer_repo_integration.md` distinguishes
path and Hex evidence. `README_blitz.md` and
`guides_blitz.zip::guides/downstream_integration.md` assign source overlays to
the caller while Blitz schedules isolated commands.
