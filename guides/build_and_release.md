# Native development and release evidence

[Canonical owners](composition_and_packaging.md) define the release graph.
Keep Blitz and documentation tooling at the workspace root.

## Native source and docs

Use sibling repositories named `snakepit` and `snakebridge`:

```sh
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

Run `mix test --warnings-as-errors` in `integration/consumer` for the mixed sibling graph, and use the
[Markdown examples](../examples/README.md) for the live custody and transport
combinations. Assemble releases from their production dependencies, without
compiler, observer or development applications in the runtime closure.

A detached installation must use only its selected package sources and locked
external dependencies, with no paths into sibling checkouts. Verify unique
module ownership, exact native artifact identity and the five product graphs:
runtime-only, Direct, Independent, both providers, and Independent with Pool
and Runtime. The existing `scripts/pooled_consumer.ex` is the live pooled
Independent witness for an installed consumer with the prepared Markdown guests.

Package construction and source isolation do not require a registry or a
network listener. A local package or release check is not evidence of signed
registry installation. No publication or registry server is part of the
product tooling.

## Live linked source gate

Run the [consumer procedure](contract_development.md). Keep packaged release, remote transport and custody qualification separate. A local source pass establishes none of those claims.
