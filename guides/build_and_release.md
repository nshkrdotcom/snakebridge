# Native development and release evidence

[Canonical owners](composition_and_packaging.md) define the release graph.
Keep Blitz and documentation tooling at the workspace root.

## Native source and docs

Use sibling repositories named `snakepit` and `snakebridge`:

```sh
python3 scripts/check_toolchain.py source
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

Use SnakeBridge's `scripts/check_consumer.sh` for the mixed sibling graph.
Prepare both Markdown targets using `elixir examples/run.exs`. Use the
Sub test fixture from the signed or local native suite to provision an isolated
private namespace for each installation. Run `python3 scripts/check_hex_consumer.py PATH_TO_STARTUP_FIXTURE_IND` from this
checkout with the sibling repositories present. Use Python 3.11 or later,
a populated Hex and Cargo cache and the signed development session on Windows.
The command projects tracked sources and locked native workspaces, builds
candidate archives, signs an ephemeral local registry and resolves consumers
from an empty Hex cache. It checks exact bytes, dependency closure, module
ownership and release helpers and calls Python and Rust from bundled ERTS.
The guest targets remain separately provisioned at their prepared paths.
No package is published. The signing key is deleted immediately after signing.
For two targets, add --export DIR on the producer and send only that public snapshot.
Use --registry DIR --key-sha256 DIGEST on the second target. Verify DIGEST
against the producer output through a trusted channel. Both hosts install the
same signed package bytes and compile native binaries for their own OS.
This gate covers generated clients, pinned Direct, local Independent and both.
It also installs optional Pool and Runtime with Independent alone, checks a
scheduled call and uses the pinned member again after stopping the pool.
Network qualification runs separately.

## Live linked source gate

Run the [consumer procedure](contract_development.md). Keep packaged release, remote transport and custody qualification separate. A local source pass establishes none of those claims.
