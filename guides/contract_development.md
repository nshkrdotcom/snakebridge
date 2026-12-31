# Source consumer acceptance

Use the [architecture boundaries](architecture.md) and [verification gates](verification.md) for each change. Trace affected ownership and failure paths. Simplify at the responsible layer, preserve guarantees and remove obsolete paths. Consolidate evidence in existing consumer scenarios and qualify coherent changes together.

Define observable results and failure cases first. Keep ExUnit cases async and isolated. Use observed effects, local event barriers and pinned process-death witnesses. An unavailable prerequisite fails the run. Keep credentials out of artifacts. Never replay an uncertain request.

Run `./examples/run_all.sh` first for the [end-to-end examples](../examples/README.md). Use the following consumer for the wider contract and fault matrix.

Use native Linux GNU or Windows MSVC with OTP 29.1.2, Elixir 1.20.5 built for OTP 29, Hex 2.8.0, Python 3.13 and Rust/Cargo 1.98.0. Keep snakepit and the [pinned Sub checkout](https://github.com/nshkrdotcom/snakepit#start-here) as `sub` alongside snakebridge. The source-only delivery requires the exact Cargo/uv locks and generated deployments listed in the living engineering set's `REGENERATION.md`; generate them with the approved offline caches before using these locked commands. From the Bridge root run

```sh
elixir scripts/check_boundaries.exs
scripts/prepare-linked.sh
scripts/check_python.sh
scripts/check_runtime.sh
cd integration/contracts
mix test --include slow --include local --warnings-as-errors
./run-prod.sh full.exs
./run-prod.sh measure.exs >_build/results.jsonl
```

`full.exs` runs the same source-owned public consumer as Q-32: four real
`pool: false` clients, two generated catalogs alive in one VM, repeated calls,
cross-catalog and cross-domain refusals, scoped resources, actual two-member
Pool selection and original-identity cleanup. Native SP3 allocation evidence
records each original handle, workload PID and the native interaction resource
inventory. The former exact two-BEAM-process/one-Port assumption predates the
physically separate SP3 control/data owners and no longer describes that
topology. The complete owner/task/debt allocation bounds belong to Q-30; this
consumer does not claim to close them. Use `measure.exs` for latency, throughput
and runtime census evidence.

Preparation installs both local SDKs and the fixture in .venv, observes reviewed inputs, generates Elixir and Rust, builds the locked consumer executable and publishes a content-addressed target with a manifest pin and separate trusted installation binding. The seal uses exact portable inventory bytes; copy its manifest, wrapper and exports together for remote review. Update approved agent argv to the final target manifest pin. Detached local consumers copy that pin and the trusted local binding explicitly; neither runtime nor package installation rediscovers the environment. Review generate.exs and fixtures before running trusted code. The Sub compiler shares the selected Cargo target directory and stages the selected guardian. Keep the running BEAM and its binding owner alive for the entire linked session.

The [example](direct.md) and live.exs exercise actual persistent clients. Check the neutral consumer separately in snakepit/integration/contracts. The production probe uses Linux /proc and a fixed idle observation window. It reports nearest-rank percentiles in microseconds and process CPU in clock ticks. A percentile with fewer than one observation in its upper tail is reported as null. Keep raw trials with the corresponding artifact identities. On Windows use process handles, working set bytes and CPU in 100 ns ticks. The reported guest PID comes from the real pressure operation. The latency probe records three uninstrumented trials and one traced trial per workload. Its trace-delivery barrier separates warm-up from counted calls. The fixed idle window is a measurement interval, not test synchronization. Contention is a separate measurement: run `./run-prod.sh measure.exs --contention` (on Windows, `elixir.bat @paths measure.exs --contention`). The contention snapshot collects OS counters and pins the actual guest process before dispatch. The guest emits one diagnostic byte and blocks; observe that effect through custody, then require real process exit. Neither measurement opens a TCP listener.

## Native Windows

Run inside the [signed session](../examples/README.md). Use the pinned MSVC toolchain. Use a Visual Studio Developer PowerShell session with the x64 linker on PATH. From the Bridge root, sync the locked contract guest environment into `.venv`. Check each command succeeds before continuing.

```powershell
$env:UV_PROJECT_ENVIRONMENT = Join-Path $PWD.Path '.venv'
uv sync --project integration/contracts --locked --python 3.13
Remove-Item Env:UV_PROJECT_ENVIRONMENT
uv pip check --python .venv/Scripts/python.exe
.venv/Scripts/python.exe -I -B -m unittest discover -s ../snakepit/python/tests -v
.venv/Scripts/python.exe -I -B -m unittest discover -s core/snakebridge_runtime/test/python -v
.venv/Scripts/python.exe -I -B -m unittest discover -s python/tests -v
uv sync --project tools/snakebridge_observer --locked --python 3.13
tools/snakebridge_observer/.venv/Scripts/python.exe -I -B -m unittest discover -s tools/snakebridge_observer/test/python -v
cargo build --locked --manifest-path native/Cargo.toml -p snakebridge-rust-observer
Set-Location integration/contracts
mix.bat deps.get --check-locked
mix.bat run --no-start authoring.exs
mix.bat run generate.exs
cargo build --locked --release --manifest-path guest/Cargo.toml
mix.bat run --no-start prepare.exs
mix.bat test --include slow --include local --seed 41 --warnings-as-errors
$env:MIX_ENV = "prod"
mix.bat compile --warnings-as-errors
# Match run-prod.sh. Stale build directories may contain duplicate modules.
$apps = 'snakebridge_contracts','snakebridge','snakebridge_runtime','snakepit','snakepit_core','snakepit_pool','snakepit_runtime','snakepit_sub','snakepit_sub_ind','sub','sub_host','sub_agent','sub_ind_core','sub_core','telemetry'
$paths = foreach ($app in $apps) { '-pa'; (Get-Item ('_build/prod/lib/' + $app + '/ebin')).FullName }
elixir.bat @paths live.exs
elixir.bat @paths measure.exs
```

For Full, run `elixir.bat @paths full.exs` in `integration/contracts` using the production paths above. The same project supplies the generated bindings, Full and Pool dependencies.

For Independent use the [same examples](../examples/README.md#independent-custody) on each target. Record the authenticated execution host, exact deployment, controller loss, original attachment epoch and physical cleanup separately. Keep all private credentials outside the checkout.

## Independent histories

Prepare the contract guests on that host using the steps above. Local histories load PyExample and RustExample from integration/contracts/generated/lib and use the matching contract deployments. The generated Markdown clients belong to the examples runner. Run from examples in the independent environment with a private host configuration in SNAKEBRIDGE_EXAMPLE_CUSTODY. Run `mix run --no-compile ../integration/contracts/independent.exs live` and repeat with `crash` then `recover`. Use separate VMs for these commands. The crash step deliberately halts the controller after observing native and guest renewal. The controller recovers cleanup authority only. Agent qualification also requires a target-approved pair of generated modules and tables under the controller records directory, the matching target executable profiles, and a fresh denied identity for denials.exs. The cut step takes a language and a new absolute target-local marker path. The target guest appends and flushes one byte before blocking. Observe that original marker on the execution host, terminate the agent only after the recorded effect, and restart on the same address before allowing reconciliation. Verify the marker remains exactly one byte; never authorize a replay. Never reuse a failed namespace for a new test.

## Local fault qualification

The agent START reply-loss case uses the actual Independent Connection and its
test-only receive cut. From `examples`, select the `MIX_ENV=agent_fault`
qualification profile and the approved `SNAKEBRIDGE_EXAMPLE_CUSTODY` path;
rebuild `sub_ind_core` with
`mix deps.compile sub_ind_core --force`, then run
`mix run --no-compile ../integration/contracts/denials.exs`. The fixture allows
real EVENT and DATA_OFFER processing before holding the exact correlated native
success reply. It discards that reply, closes the original TLS socket and exits
its actual Connection owner; the public START caller must return uncertainty.
The old fixed-request/raw-prefix cut is no longer accepted. The ordinary `agent`
and production profiles exclude the receive hook. This source-owned fixture still needs
actual routed agent2 execution and must not be recorded as passed from a source
inspection.

Build the optional relay from the Bridge root with `cargo build --locked --release --manifest-path ../snakepit/native/Cargo.toml -p snakepit-local`. Use the same signed Cargo target on Windows. From `integration/contracts` run `mix test --include slow --include local --warnings-as-errors` after preparing the contracts. The local cases transfer real payloads and terminate either the relay or guardian during an observed operation. All contention and loss cases use the existing signed native startup fixture to pin and observe the guest process (pidfd or Windows process handle); no TCP listener or firewall permission is needed. Only the real authenticated agent transport requires separately authorized networking.

## Ingress and preparation regression gates

From the respective component roots run `mix test --seed 41 --warnings-as-errors`
for `apps/snakebridge`, `core/snakebridge_runtime`,
`core/snakebridge_compiler` and `tools/snakebridge_observer`. The new launch tests
cover exact shapes including integer schema identity, pin/file/config corruption, target mismatch, remote evidence
and no-provider-call refusal. Publication tests use event barriers for competing
writers and failure cuts. Sealing tests compare byte-identical portable manifests
across installation roots and ensure failed publication leaves the pin unchanged.
Observer tests create a real isolated virtual environment without pip to qualify
selected SDK roots, along with timeout and native stdout containment witnesses.

Run the native tests and lint on both supported hosts:

```sh
cargo fmt --all --manifest-path native/Cargo.toml -- --check
cargo test --workspace --locked --manifest-path native/Cargo.toml
cargo clippy --workspace --all-targets --locked --manifest-path native/Cargo.toml -- -D warnings
```

The linked guest witnesses cover exact owned byte boundaries, invalid retained
output, typed nonfinite conversion and zero/one/two/32-handle atomic release,
including duplicate/missing rejection and abort. Complete live checks still
require real generated artifacts, Sub custody and target OS cleanup evidence.

## Consumer versions

Compiler, Runtime, Pit Core, examples and Sub adapters use the coordinated Elixir `~> 1.20.5` source line. Qualification uses the exact OTP 29.1.2 and Elixir 1.20.5-otp-29 pins. In examples, `MIX_ENV=client mix deps.tree --only client` should show just Runtime and Pit Core beneath the consumer.
