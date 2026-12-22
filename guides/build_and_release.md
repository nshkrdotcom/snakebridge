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
Before publishing, resolve the same four roots from a signed isolated registry
with `scripts/check_hex_consumer.sh URL PUBLIC_KEY ARCHIVE_DIRECTORY`. Require
one owner per module and asset, matching archive bytes and a detached consumer
without source paths. Check Direct alone separately for accidental Full edges.
These are pending gates. No Hex producer or publication is enabled here.

## Live linked source gate

Run the [consumer procedure](contract_development.md). Keep packaged release, remote transport and custody qualification separate. A local source pass establishes none of those claims.
