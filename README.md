# SnakeBridge

**Under active development.** Use matching source checkouts of SnakeBridge, Snakepit and Sub. These examples target Elixir 1.20 on OTP 29, CPython 3.13 and Rust 1.98.

Generate Elixir calls to reviewed Python and Rust exports. Run the [Markdown examples](examples/README.md) on Linux, WSL or native Windows. Start from this directory on Linux or WSL.

```sh
./examples/run_all.sh
```

On Windows run `elixir.bat examples/run.exs` in the signed development session described in the examples. Each language has a basic example and a concurrent example with three independent clients. See the [Direct API](guides/direct.md) and [consumer acceptance guide](guides/contract_development.md) for details.

SnakeBridge owns observation, generation, typed adapters, documentation and guest object tables. Snakepit owns execution, the neutral guest protocol and custody adapters. Each linked client uses a separate persistent external guest on the original local VM.

Use the [source composition guide](guides/composition_and_packaging.md) to choose dependencies. See the [architecture](https://github.com/nshkrdotcom/docs/tree/main/snake-v2-architecture) for the broader design. For local recovery or execution through an authenticated native agent, choose [Independent custody](examples/README.md#independent-custody). The controller retains execution authority in both cases.

See [LICENSE](LICENSE).
