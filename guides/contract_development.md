# Direct consumer onboarding

Read the [acceptance contract](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/20261219/acceptance.md). Run Pit's Lite consumer first. This consumer selects Bridge Lite plus the Sub, gRPC, Python channel and build-time observer extensions. Full is exercised separately in integration/runtime. The Bridge suite uses sibling snakepit and sub checkouts. Use the RFC 002 branches together, record all three commit IDs and keep the test consumer lock independent of the publication root. No pool, SQLite, systemd, Docker or language-wide test framework is required.

## Native host

Use x86-64 Linux with glibc and a C linker or x64 Windows with the Visual Studio C++ Build Tools and Windows SDK in a Developer PowerShell. macOS is a future target. Use OTP 29.1.2, Elixir 1.20.5 built for OTP 29, Hex, Rebar3, CPython 3.13 and rustup with Rust 1.98.0. Install Hex and Rebar explicitly via `mix local.hex` and `mix local.rebar` if absent. Follow Sub's native prerequisites including its Windows signing requirements. The doctor does not sign or compile a probe.

Create a local virtual environment from the Bridge root. On Windows use `py -3.13 -m venv .venv` and replace every `.venv/bin/python` below with `.venv/Scripts/python.exe`. No activation, PYTHONPATH, shell profile or user-set environment variables.

    python3.13 -m venv .venv
    rustup toolchain install 1.98.0 --profile minimal --component rustfmt,clippy
    elixir scripts/doctor.exs tools
    .venv/bin/python -I -m pip install --only-binary=:all: -r core/snakebridge_channel/priv/python/snakebridge_channel/requirements.txt
    cd integration/contracts/fixtures/hex_facade
    cargo fetch --locked
    cd ../../../../native/rust
    cargo fetch --locked
    cd ../../../sub/native
    cargo fetch --locked
    cd ../../snakebridge/integration/contracts
    mix deps.get --check-locked
    cd ../..
    elixir scripts/doctor.exs ready

The first actual dependency resolution is deliberately pending. In both native/rust and integration/contracts/fixtures/hex_facade run `cargo generate-lockfile` once. In integration/contracts run `mix deps.get` once. Review and commit those locks before using the locked commands. The direct Python requirements are exact candidate pins. Before release resolve the full wheel closure per OS and interpreter, record hashes and require pip --require-hashes. Do not invent a checksum or silently substitute an available wheel. The doctor checks installed direct versions, imports, pip consistency, frozen Cargo metadata and Mix dependency load paths. It does not establish reproducibility of unpinned transitive wheels, runtime readiness or coverage.

## Reference commands

    .venv/bin/python -I integration/contracts/fixtures/test_guest.py
    cd integration/contracts
    mix test --only consumer
    ../../.venv/bin/python -I fixtures/acquire.py
    mix snakebridge.bind libraries.json --full --plan
    mix snakebridge.bind libraries.json generated --full --expect-plan REVIEW_ID
    mix docs
    cd ../..
    elixir scripts/doctor.exs live
    cd integration/contracts
    mix test
    ../../.venv/bin/python -I fixtures/lifetime.py

Stage the built snakebridge-rust-observer[.exe] under integration/contracts/stage before running acquire.py. This driver resolves frozen Cargo metadata and observes Python math in the selected interpreter. Replace REVIEW_ID with the reviewed plan ID. Run from a fresh consumer generation directory. It is intentionally immutable. Generate again in a clean checkout for release work. Use `mix test --only consumer` for the offline generation tests only. The complete command has no exclusions. For live tests the full generation must be compiled in both dev and test environments. mix docs compiles the dev consumer used by the separate lifetime VM.

## The Lite gate

The offline consumer can start from recorded inputs before managed guests exist. The live reference build must implement the following fixture contracts. There is no automatic staging command yet.

- Generate Reference.Python, Reference.Rust and Reference.Hex. The separate concrete hex facade exercises a real Cargo dependency without adding that dependency to the SDK. The recorded Summary schema is a target for owned records, options and typed errors. An unsupported export blocks this build. Python uses the existing protobuf wheel.
- Build the reference guest and probe entry points described in [wire fixtures](../integration/contracts/fixtures/wire.md). The normal serving loops must expose the actual channel label. Stage outside Cargo target. Keep probes out of shipped applications.
- Run the whole consumer and external drivers on both native operating systems. The four routes in fixtures/routes.exs are mandatory on each. Keep the same reviewed SDK across routes. Save the OS, locks, release identity, failing seed, minimized commands and observed route with each result.

StreamData 1.4.0 is test-only. The live property reuses four guests for 100 short histories. Reproduce a failure with the printed seed. The per-route cases use barriers to establish contention, deadlines and loss after a recorded effect. Wire-specific destructive faults run once per common adapter on each OS.

B1 compiles real generated Elixir and Rust and checks visible docs. The Python test invokes Guest directly. Stage the matching Python `exports_<generation>.json` as `integration/contracts/stage/exports.json` for managed and attached cases. B2–B4 require authenticated Sub bootstrap and a Rust host staged as integration/contracts/stage/reference_guest[.exe] with the full generated interface. These are pending. A deferred result or missing binary blocks the gate. The lifetime driver covers normal stop, supervisor death and abrupt VM halt. It observes Linux root exit via pidfd and Windows root plus descendant exit via retained process handles. It requires Python pidfd support on Linux. A supervisor exit alone cannot satisfy this gate.

For B5 package the actual release and run a clean consumer outside the checkout, with no sibling paths or local interpreter imports. Archive lock digests, tool versions, ExUnit seed and result including omissions. A source-only pass never certifies the packaged release.

The attached gate (`mix test --only attached`) needs the generated consumer
and a working local venv. It starts an independent Python service as a test
peer on an ephemeral loopback listener and proves both denial and success.
Its test-only Port does not exercise Sub. For B5 copy fixtures/staged.exs and fixtures/routes.exs
to the isolated candidate consumer and run
`mix run --no-compile staged.exs VENV_PYTHON RUST_HOST MODULE_DIRECTORY DOC_DIRECTORY EXPORT_TABLE`
with relative paths to staged artifacts. Remove access to sibling checkouts.
The existing signed Hex consumer gate covers package identity separately.

B1 inspects the public call boundary and separately checks the generated host
definitions and guest exports. B3 denies wrong authority, principal, route,
binding and raw fallback before effects. An invoke-only fixture must resolve
and assess its definition locally. A caller cannot supply a result validator.

D-43–49 extend B1, B3, B4 and B5. Use the declared-schema examples, local and
delegated admission cases, one replacement history and the mixed consumer.
A placeholder returning `:not_implemented` leaves the corresponding gate open.
See [foundation decisions](foundations.md).
