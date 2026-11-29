# Build, dependency selection and qualification

The repository root is tooling only. The three ordinary Mix projects are the Python runtime integration and
offline compiler under `core/`, and the composition under `apps/`.
Blitz and Weld stay at the root. The compiler has no dependencies; the runtime
depends only on Snakepit's neutral core in a source checkout. ExDoc is a
development dependency of the composition and tooling root.

## Source and published dependency modes

`snakebridge_runtime/mix.exs` makes one explicit build-time choice:

| Mode | Native Mix dependency seen by the build |
| --- | --- |
| `source` (default) | `{:snakepit_core, path: "../../../snakepit/core/snakepit_core"}` |
| `published` | `{:snakepit, "~> 1.0.0"}` |

Set `SNAKEBRIDGE_DEPENDENCY_MODE` to select the mode. Unknown values are errors.
The choice does not depend on `MIX_ENV`, missing directories, or whether a
package happens to be installed. Normal source development therefore retains
the core-only boundary. Root source CI explicitly selects `source`. The Weld
wrapper explicitly selects `published` before Weld evaluates the native Mix
projects, so real Weld receives the intended ordinary `:snakepit` dependency.

This is a small composition correction to the requested cross-repository
mapping. Weld's supplied schema 2 accepts app-keyed canonical declarations with
`requirement` and `opts`; it does not document a source app identity rename.
`hex: :snakepit` alone would leave `:snakepit_core` as the Mix dependency app.
This repository does not claim that package aliases solve that mismatch, add
unsupported manifest keys, or copy the Pit core into Bridge.

The dependency selector lives directly in the selected runtime project's
`mix.exs`. The manifest also records the tooling root and wrapper as structural
inputs and declares the public mode context. Root tooling caches are separated
by mode. Source component directories stay independent, and Weld owns isolated
probe, baseline and generated-product builds. Qualification always runs fresh;
no proof reuse is claimed from a context label alone. Actual environment
propagation through the installed Weld probes and source baseline remains a
native qualification gate.

The resulting flat artifact must have a fixed versioned `:snakepit` dependency,
no selector or helper, no `:snakepit_core` dependency, and no copied Pit source
or private assets. `scripts/check_projection.exs` checks those boundaries before
real Weld verification. The external Pit package must be available either from
official Hex or from the documented signed candidate registry.

## Native source and docs

Use sibling repositories named `snakepit` and `snakebridge`:

```sh
python3 scripts/check_toolchain.py source
scripts/check.sh
```

The script resolves tooling and component dependencies, compiles and tests all
three source projects via Blitz, runs the offline downstream compiler/Docs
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
and build mode. The manifest selects `apps/snakebridge`; the internal closure
must select runtime and compiler and leave Snakepit external. Flat mode uses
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
`grpc_tools`. The authored standard-library bindings can be compiled without
regeneration, but actual compiler equivalence is a separate required gate:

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

## Explicit runtime qualification profiles

```sh
scripts/check_runtime.sh --offline
scripts/check_python.sh
scripts/check_runtime.sh
scripts/check_runtime.sh --remote
```

The offline profile compiles generated bindings into real BEAM files and checks
their Docs chunks. The default runtime profile uses separately managed local
Python gRPC processes through attached endpoints. `--remote` selects only the
independently managed TLS test, requiring `SNAKEBRIDGE_REMOTE_ENDPOINT`,
`SNAKEBRIDGE_REMOTE_WORKER_ID`, `SNAKEBRIDGE_REMOTE_TOKEN_FILE` and
`SNAKEBRIDGE_REMOTE_CA_FILE`. The scripts use explicit test file lists because
ExUnit inclusion filters override exclusions. Remote and Systemd tests also
carry distinct profile tags rather than the local `:grpc` tag.

Owned OS reclamation is a distinct host qualification:

```sh
SNAKEBRIDGE_RUN_SYSTEMD=1 SNAKEBRIDGE_SYSTEMD_USER=fixture-account \
  scripts/check_runtime.sh --owned
```

This explicit profile starts and reclaims a real Systemd containment unit. It
requires systemd 254+, unified cgroup v2, GNU timeout/sync/find, system-manager
permission, and a configured service account resolving to the invoking test
UID so the private fixture directory and token stay readable without broader
permissions. `SNAKEBRIDGE_SYSTEMD_PYTHON` may select an absolute environment
interpreter. The test retains durable records if reclamation cannot be proved.
Controlled lifecycle/provider unit tests and attached-process fixtures do not
qualify this owned profile, and none of these native profiles ran in the
authoring environment.

## Supplied tool contracts

`weld_guides.zip::guides/manifest_reference.md` defines closed schema 2,
canonical dependency declarations, flat identities and private-asset rules.
`weld_guides.zip::guides/release_process.md` documents signed candidate registry
qualification. `weld_guides.zip::guides/consumer_repo_integration.md` distinguishes
path and Hex evidence. `README_blitz.md` and
`guides_blitz.zip::guides/downstream_integration.md` assign source overlays to
the caller while Blitz schedules isolated commands.
