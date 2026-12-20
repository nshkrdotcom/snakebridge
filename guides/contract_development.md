# Direct consumer onboarding

Read the [acceptance contract](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/20261219/acceptance.md). Run Pit's Lite consumer first. This consumer selects Bridge Lite plus the Sub, gRPC, Python channel and build-time observer extensions. Full is exercised separately in integration/runtime. The Bridge suite uses sibling snakepit and sub checkouts. Use the RFC 002 branches together, record all three commit IDs and keep the test consumer lock independent of the publication root. No pool, SQLite, systemd, Docker or language-wide test framework is required.

## Native host

Use x86-64 Linux with glibc and a C linker or x64 Windows with the Visual Studio C++ Build Tools and Windows SDK in a Developer PowerShell. macOS is a future target. Use OTP 29.1.2, Elixir 1.20.5 built for OTP 29, Hex, Rebar3, CPython 3.13 and rustup with Rust 1.98.0. Install Hex and Rebar explicitly via `mix local.hex` and `mix local.rebar` if absent. Follow Sub's native prerequisites including its Windows signing requirements. The doctor does not sign or compile a probe.

Create a local virtual environment from the Bridge root. On Windows use `py -3.13 -m venv .venv` and replace every `.venv/bin/python` below with `.venv/Scripts/python.exe`. No activation, PYTHONPATH, shell profile or user-set environment variables.

    python3.13 -m venv .venv
    rustup toolchain install 1.98.0 --profile minimal --component rustfmt,clippy
    elixir scripts/doctor.exs tools
    .venv/bin/python -I -m pip install --only-binary=:all: -r core/snakebridge_channel/priv/python/snakebridge_channel/requirements.txt
    cd native/rust
    cargo fetch --locked
    cd ../../../sub/native
    cargo fetch --locked
    cd ../../snakebridge/integration/contracts
    mix deps.get --check-locked
    cd ../..
    elixir scripts/doctor.exs ready

The first actual dependency resolution is deliberately pending. In native/rust run `cargo generate-lockfile` once. In integration/contracts run `mix deps.get` once. Review and commit those locks before using the locked commands. The direct Python requirements are exact candidate pins. Before release resolve the full wheel closure per OS and interpreter, record hashes and require pip --require-hashes. Do not invent a checksum or silently substitute an available wheel. The doctor checks installed direct versions, imports, pip consistency, frozen Cargo metadata and Mix dependency load paths. It does not establish reproducibility of unpinned transitive wheels, runtime readiness or coverage.

## Reference commands

    .venv/bin/python -I integration/contracts/fixtures/test_guest.py
    cd integration/contracts
    mix snakebridge.bind libraries.json generated --full
    mix test --only consumer
    mix docs
    cd ../..
    elixir scripts/doctor.exs live
    cd integration/contracts
    mix test
    ../../.venv/bin/python -I fixtures/lifetime.py

Run from a fresh consumer generation directory. It is intentionally immutable. Generate again in a clean checkout for release work. Use `mix test --only consumer` for the offline generation tests only. The complete command has no exclusions. For live tests the full generation must be compiled in both dev and test environments. mix docs compiles the dev consumer used by the separate lifetime VM.

B1 compiles real generated Elixir and Rust and checks visible docs. The Python test invokes Guest directly. B2–B4 require authenticated Sub bootstrap and a Rust host staged as integration/contracts/stage/reference_guest[.exe] with the full generated interface. These are pending. A deferred result or missing binary blocks the gate. The lifetime driver observes Linux root exit via pidfd and Windows root plus descendant exit via retained process handles. It requires Python pidfd support on Linux. A supervisor exit alone cannot satisfy this gate.

For B5 package the actual release and run a clean consumer outside the checkout, with no sibling paths or local interpreter imports. Archive lock digests, tool versions, ExUnit seed and result including omissions. A source-only pass never certifies the packaged release.

The attached gate (`mix test --only attached`) needs the generated consumer
and a working local venv. It starts an independent Python service as a test
peer on an ephemeral loopback listener and proves both denial and success.
Its test-only Port does not exercise Sub. For B5 copy fixtures/staged.exs
to the isolated candidate consumer and run
`mix run --no-compile staged.exs VENV_PYTHON RUST_HOST MODULE_DIRECTORY DOC_DIRECTORY`
with relative paths to staged artifacts. Remove access to sibling checkouts.
The existing signed Hex consumer gate covers package identity separately.
