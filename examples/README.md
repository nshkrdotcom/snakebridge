# Render Markdown from Elixir

From the SnakeBridge root on Linux or WSL, run all four examples with one command.

```sh
./examples/run_all.sh
```

The shell script starts `elixir examples/run.exs`. Elixir checks the tools, installs locked dependencies, generates the clients, builds the guests and runs the examples. The first build needs network access or populated package caches. Later runs reuse local builds.

## Prerequisites

Keep `snakebridge`, `snakepit` and `sub` as sibling source checkouts. Use Elixir 1.20 on OTP 29 with Mix and Hex, a C compiler (`cc`), rustup with Rust 1.98.0 and Cargo, and uv for Python. Both languages use Rust to build the Sub guardian. If needed, install Hex with `mix local.hex` and the toolchain with `rustup toolchain install 1.98.0`. uv selects or downloads CPython 3.13 and manages `examples/.venv`.

Run `elixir examples/run.exs check` to check the tools alone. Missing prerequisites, failed builds, unexpected HTML or unconfirmed shutdown make the runner exit nonzero.

## Run one example

Each command prepares its own dependencies. No shell activation, environment variables or separate guest launch are needed.

| Command | Guest and work |
|---|---|
| `elixir examples/run.exs python basic` | Python Markdown 3.10.2 renders one heading |
| `elixir examples/run.exs python concurrent` | Three Python guests each render two documents |
| `elixir examples/run.exs rust basic` | Rust pulldown-cmark 0.13.6 renders one heading |
| `elixir examples/run.exs rust concurrent` | Three Rust guests each render two documents |

The basic call prints the returned HTML.

```text
"# Hello, **Elixir**!" → <h1>Hello, <strong>Elixir</strong>!</h1>
```

The concurrent calls render headings and paragraphs for Café, 東京 and Zürich. Output order can vary. A full run checks 14 results and prints four PASS lines after confirmed process-group cleanup.

## Follow a call

[Generation](generate.exs) selects Python’s `markdown.markdown` and a [typed Rust function](rust/src/lib.rs) that passes the parser to `html::push_html`. The generated Elixir modules expose `PythonMarkdown.render(ctx, [text], %{})` and `RustMarkdown.render(ctx, [text], %{})`.

[The examples](render.exs) start real external guests through SnakeBridge Direct, Snakepit and linked Sub on the same Linux host. Each client owns one serial lane. The concurrent example waits for three clients to become ready, then gives each Elixir task its own context. Each task reuses that guest for its second call. The owner stops each client in an `after` block. Keep the original BEAM running throughout.

Use trusted local source and build outputs. The examples run the code you just built. Cross-host execution requires separate deployment and qualification. For the broader fault and resource checks, see [consumer acceptance](../guides/contract_development.md).
