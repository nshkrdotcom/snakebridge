# SnakeBridge

Generate Elixir calls to reviewed Python and Rust exports. Run the [Markdown examples](examples/README.md) on Linux or WSL to exercise both languages through the full linked stack.

```sh
./examples/run_all.sh
```

Each language has a basic example and a concurrent example with three independent clients. See the [Direct API](guides/direct.md) and [consumer acceptance guide](guides/contract_development.md) for details.

SnakeBridge owns observation, generation, typed adapters, documentation and guest object tables. Snakepit owns execution, the neutral guest protocol and custody adapters. Each linked client uses a separate persistent external guest on the original local VM.

Use the [source composition guide](guides/composition_and_packaging.md) to choose dependencies. See the [architecture](https://github.com/nshkrdotcom/docs/tree/main/snake-v2-architecture) for the broader design. The local consumer does not qualify remote execution, Windows or published packages.

See [LICENSE](LICENSE).
