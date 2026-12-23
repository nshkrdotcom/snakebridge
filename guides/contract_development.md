# Source consumer acceptance

Before work and on resumption, refresh the [whole-system working method](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/working-method.md). Trace affected ownership and failure paths. Simplify at the responsible layer, preserve guarantees and remove obsolete paths. Consolidate evidence in existing consumer scenarios and qualify coherent changes together.

Define observable results and failure cases first. Keep ExUnit cases async and isolated. Use ephemeral ports and event barriers. An unavailable prerequisite fails the run. Keep credentials out of artifacts. Never replay an uncertain request.

Run `./examples/run_all.sh` first for the [four end-to-end Markdown examples](../examples/README.md). Use the following consumer for the wider contract and fault matrix.

Use Linux with OTP 29, matching Elixir 1.20, Hex, uv with Python 3.13, Cargo and the pinned Rust toolchain. Clone snakepit and sub alongside snakebridge. From the Bridge root run

```sh
elixir scripts/check_boundaries.exs
scripts/prepare-linked.sh
scripts/check_python.sh
scripts/check_runtime.sh
scripts/check_full.sh
cd integration/contracts
./run-prod.sh measure.exs >_build/results.jsonl
```

Preparation installs both local SDKs and the fixture in .venv, observes reviewed inputs, generates Elixir and Rust, builds the locked consumer executable and publishes a content-addressed target with a manifest pin. Review generate.exs and fixtures before running trusted code. The Sub compiler shares the selected Cargo target directory and stages the selected guardian. Keep the running BEAM and its binding owner alive for the entire linked session.

The [example](direct.md) and live.exs exercise actual persistent clients. Check the neutral consumer separately in snakepit/integration/contracts. The production probe uses Linux /proc and a fixed idle observation window. It reports nearest-rank percentiles in microseconds and process CPU in clock ticks. A percentile with fewer than one observation in its upper tail is reported as null. Keep raw trials with the corresponding artifact identities. On Windows use process handles, working set bytes and CPU in 100 ns ticks. The reported guest PID comes from the real pressure operation. The contention snapshot collects OS counters before the barrier so observation does not consume the call budget.

## Native Windows

Run inside the [signed session](../examples/README.md). Use the pinned MSVC toolchain. For the optional doctor check, use a Visual Studio Developer PowerShell session with the x64 linker on PATH. From the Bridge root, create the project venv once with `uv venv --python 3.13 .venv`. Check each command succeeds before continuing.

```powershell
uv pip install --no-deps --reinstall --python .venv/Scripts/python.exe ../snakepit/python ./python ./integration/contracts/fixtures/python
uv pip check --python .venv/Scripts/python.exe
.venv/Scripts/python.exe -I -m unittest discover -s ../snakepit/python/tests -v
.venv/Scripts/python.exe -I -m unittest discover -s core/snakebridge_runtime/test/python -v
.venv/Scripts/python.exe -I -m unittest discover -s tools/snakebridge_observer/test/python -v
cargo build --locked --manifest-path native/Cargo.toml -p snakebridge-rust-observer
Set-Location integration/contracts
mix.bat deps.get --check-locked
mix.bat run generate.exs
cargo build --locked --release --manifest-path guest/Cargo.toml
mix.bat run --no-start prepare.exs
mix.bat test --seed 41 --warnings-as-errors
$env:MIX_ENV = "prod"
mix.bat compile --warnings-as-errors
$paths = @(Get-ChildItem "_build/prod/lib/*/ebin" -Directory | Where-Object { $_.Parent.Name -ne "boundary" } | ForEach-Object { "-pa"; $_.FullName })
elixir.bat @paths live.exs
elixir.bat @paths measure.exs
```

For Full, compile `integration/runtime` in production and run `full.exs` from contracts with its generated `snakebridge_contracts/ebin` plus the runtime project's production ebin directories. See [the Linux equivalent](../scripts/check_full.sh).

For Independent use the [same examples](../examples/README.md#independent-custody) on each target. Record the authenticated execution host, exact deployment, controller loss, original attachment epoch and physical cleanup separately. Keep all private credentials outside the checkout.

## Independent histories

Prepare the contract guest and both Markdown deployments first. Run from examples in the independent environment with a private host configuration in MARKDOWN_CUSTODY. Run `mix run --no-compile ../integration/contracts/independent.exs live` and repeat with `crash` then `recover`. Use separate VMs for these commands. The crash step deliberately halts the controller after observing native and guest renewal. The controller recovers cleanup authority only. Agent qualification also requires a target-approved pair of generated modules and tables under the controller records directory, the matching target executable profiles, and a fresh denied identity for denials.exs. The cut step takes a language and a target-local barrier port. Terminate the agent only after the real effect and restart on the same address before allowing reconciliation. Never reuse a failed namespace for a new test.

## Local fault qualification

Build the optional relay from the Bridge root with `cargo build --locked --release --manifest-path ../snakepit/native/Cargo.toml -p snakepit-local`. Use the same signed Cargo target on Windows. From `integration/contracts` run `mix test --include slow --include local --warnings-as-errors` after preparing the contracts. The local cases transfer real payloads and terminate either the relay or guardian during an observed operation.
