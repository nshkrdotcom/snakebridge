# SnakeBridge

Generate Elixir calls to reviewed Python and Rust exports. Start with the [working Linux consumer](guides/contract_development.md) and [Direct API](guides/direct.md).

SnakeBridge owns observation, generation, typed adapters, documentation and guest object tables. Snakepit owns execution, the neutral guest protocol and custody adapters. Each linked client uses a separate persistent external guest on the original local VM.

Use the [source composition guide](guides/composition_and_packaging.md) to choose dependencies. See the [architecture](https://github.com/nshkrdotcom/docs/tree/main/snake-v2-architecture) for the broader design. The local consumer does not qualify remote execution, Windows or published packages.

See [LICENSE](LICENSE).
