# Native development and release evidence

[Canonical owners](composition_and_packaging.md) define the release graph.
Blitz coordinates workspace checks; documentation belongs to its owning project.

## Native source and docs

Use sibling repositories named `snakepit` and `snakebridge`:

```sh
scripts/check.sh
```

The script resolves tooling and component dependencies once, then runs each
component's `mix test --warnings-as-errors` via Blitz. Mix compiles in the test
environment; there is no separate development compile. The script also runs the
offline downstream compiler/Docs fixture, builds composition docs and checks
formatting. To generate only the documentation, run
`mix docs --warnings-as-errors` in `apps/snakebridge` after its development
dependencies are prepared.
Individual projects retain ordinary Mix commands. Neither normal compilation
nor offline compiler tests launch a Python worker.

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
