# Source consumer acceptance

Before work and on resumption, refresh the [whole-system working method](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/working-method.md). Trace affected ownership and failure paths. Simplify at the responsible layer, preserve guarantees and remove obsolete paths. Consolidate evidence in existing consumer scenarios and qualify coherent changes together.

Define observable results and failure cases first. Keep ExUnit cases async and isolated. Use ephemeral ports and event barriers. An unavailable prerequisite fails the run. Keep credentials out of artifacts. Never replay an uncertain request.

Run `./examples/run_all.sh` first for the [four end-to-end Markdown examples](../examples/README.md). Use the following consumer for the wider contract and fault matrix.

Use Linux with OTP 29, matching Elixir 1.20, Hex, Python 3.13 with venv, Cargo and the pinned Rust toolchain. Clone snakepit and sub alongside snakebridge. From the Bridge root run

```sh
elixir scripts/check_boundaries.exs
scripts/prepare-linked.sh
scripts/check_python.sh
scripts/check_runtime.sh
scripts/check_full.sh
cd integration/contracts
./run-prod.sh measure.exs >_build/results.jsonl
```

Preparation installs both local SDKs and the fixture in .venv, observes reviewed inputs, generates Elixir and Rust, builds the locked consumer executable and stages executable hashes. Review generate.exs and fixtures before running trusted code. The Sub compiler builds into the consumer's _build/native and stages the selected guardian. Keep the running BEAM and its binding owner alive for the entire linked session.

The [example](direct.md) and live.exs exercise actual persistent clients. Check the neutral consumer separately in snakepit/integration/contracts. The production probe uses Linux /proc and a fixed idle observation window. It reports nearest-rank percentiles in microseconds and process CPU in clock ticks. A percentile with fewer than one observation in its upper tail is reported as null. Keep raw trials with the corresponding artifact identities. Native Windows, independent custody, authenticated network profiles and packaged releases need separate qualification.
