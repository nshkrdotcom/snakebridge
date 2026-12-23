# Generated runtime consumer

Run `mix deps.get` and `mix test --warnings-as-errors` in this directory, or run `scripts/check_runtime.sh --offline` from the Bridge root. This source consumer compiles generated bindings and checks the BEAM documentation chunk, explicit target selection and refusal of unsupported placement. It uses an injected executor.

Use the [live consumer](../../guides/contract_development.md) to exercise actual Python and Rust guests, including pinned calls, pool checkout, resource ownership and cleanup. The [signed registry check](../../guides/build_and_release.md#consumer-qualification) verifies detached application closures.
