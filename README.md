<p align="center">
  <img src="assets/snakebridge-225.png" alt="SnakeBridge Logo" width="225" height="225">
</p>
<p align="center">
  <a href="https://github.com/nshkrdotcom/snakebridge"><img src="https://img.shields.io/badge/GitHub-snakebridge-30363d?logo=github" alt="GitHub repository" /></a>
  <a href="https://hex.pm/packages/snakebridge"><img src="https://img.shields.io/hexpm/v/snakebridge.svg" alt="Hex.pm" /></a>
  <a href="https://hexdocs.pm/snakebridge"><img src="https://img.shields.io/badge/docs-hexdocs-blue.svg" alt="Docs" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-64748b" alt="MIT License" /></a>
</p>

# SnakeBridge

Compile-time binding planner and polyglot Elixir interface generator for Python packages and Rust crates, backed at run time by [Snakepit](https://github.com/nshkrdotcom/snakepit) execution and optional [Sub](https://github.com/nshkrdotcom/sub) process custody.

You declare the modules or functions to expose in a reviewed manifest, inspect the discovered surface and plan ID, and emit idiomatic Elixir modules alongside verified Python export tables or compiled Rust dispatch code. At run time, your application invokes ordinary Elixir functions against persistent local or remote guests with explicit control over carriers, scoped foreign handles, and failure outcomes.

> **Unreleased source.** Use SnakeBridge and Snakepit `2.0.0` with Sub `0.2.0` for owned guests. The guest protocol is version 4 and the PG3 codec is version 3. The Hex and HexDocs badges refer to earlier releases. See [development evidence](#development-evidence).

## Build time versus run time

SnakeBridge keeps discovery tools, AST/rustdoc observers, and compilers strictly off the production call path:

```text
  BUILD TIME (AUTHOR WORKSTATION)                 RUN TIME (DEPLOYED APPLICATION)
 +-------------------------------------+         +-----------------------------------------+
 | Manifest (`libraries.json`)         |         | Generated Elixir Module                 |
 |   Python: Griffe + stubs + optional |         |   `render(ctx, md)` / `render_outcome`  |
 |           contained live observer   |         +--------------------+--------------------+
 |   Rust:   locked Cargo + rustdoc    |                              |
 +------------------+------------------+                              v
                    |                            +-----------------------------------------+
                    v                            | SnakeBridge.Runtime -> Snakepit (PG3)   |
 +-------------------------------------+         |   Serial admission, deadlines & scopes  |
 | Pure `snakebridge_compiler`         |         |   `:stdio` | Local IPC | Mutual TLS 1.3 |
 |   `Surface.plan/2` -> pinned ID     |         +--------------------+--------------------+
 |   Emits Elixir API + Python table   |                              |
 |   or typed Rust Cargo dispatch      |                              v
 +-------------------------------------+         +-----------------------------------------+
                                                 | Persistent Python / Rust Guest          |
                                                 |   Sub owns OS process (or external mTLS)|
                                                 +-----------------------------------------+
```

Start with [Add a library (`guides/onboarding.md`)](guides/onboarding.md) to plan, review, pin, and prepare a Python module or Rust crate from a single manifest.

## One generated style across Python and Rust

The [render example](examples/render.ex) calls Python's `markdown` and Rust's `pulldown-cmark` through the same Elixir interface. Each context selects its own guest. The Rust renderer includes a final newline.

```elixir
markdown = "# Hello, **Elixir**!"

{:ok, "<h1>Hello, <strong>Elixir</strong>!</h1>"} =
  PythonExamples.render(python_ctx, markdown)

{:ok, "<h1>Hello, <strong>Elixir</strong>!</h1>\n"} =
  RustExamples.render(rust_ctx, markdown)
```

Choose `render/2` for a value or error. Choose `render_outcome/2` **instead** when you need the full receipt. Each call makes a separate attempt. A `:rejected` attempt was refused before execution, `:completed` can carry a value or a foreign error, and `:unknown` means the effect is uncertain. [Reconcile uncertainty](guides/failure_and_causality.md) before considering another attempt.

### Scoped foreign handles and consumption fencing

A scope owns guest objects across calls. The Rust encoder's `write_all` borrows the encoder (`&mut self`), so you can write again. A successful `finish` consumes it (`self`) and returns copied bytes. A later write through any alias is rejected locally as `:stale_handle`.

```elixir
alias Snakepit.Core.Value.Bytes

{:ok, scope} = SnakeBridge.open_scope(rust_ctx, "media-rust")
scoped = %{rust_ctx | scope: scope}

try do
  {:ok, level} = RustExamples.compression_new(scoped, 6)
  {:ok, enc} = RustExamples.gz_encoder_new(scoped, %Bytes{data: <<>>}, level)
  {:ok, nil} = RustExamples.gz_encoder_write_all(scoped, enc, %Bytes{data: <<0, 255, 128, 42>>})
  {:ok, %Bytes{data: gz}} = RustExamples.gz_encoder_finish(scoped, enc)

  %{status: :rejected, error: %{code: :stale_handle}} =
    RustExamples.gz_encoder_write_all_outcome(scoped, enc, %Bytes{data: <<>>})
after
  %{status: :completed, error: nil} = SnakeBridge.close_scope(scoped)
end
```

## Iterator cursors and streaming boundaries

| Need | What the current API provides |
| --- | --- |
| Advance a Python iterator | Call `SnakeBridge.next/2` for one item per request. Release the cursor early with `SnakeBridge.close_cursor/2`. |
| Read a bounded value | Python's `read_limit` and Rust's `bounded_read` read up to one byte past the limit to detect overflow. The result is a single bounded copy. |
| Transport guest requests | `:stdio` uses Sub's managed pipes and backpressure. Local IPC and mutual TLS 1.3 carry application traffic separately. Hybrid custody can keep stderr diagnostics under Sub's control. |

Each invocation still has a single settlement. Elixir `Enumerable` wrappers, batched pulls, generated Rust iterators, incremental results during a running call, bidirectional streaming and application selection of hybrid diagnostic streams remain open.

## Running the polyglot examples

Keep `sub`, `snakepit` and `snakebridge` in sibling directories. Follow the [example setup](examples/README.md) to prepare the locked dependencies, Python 3.13 environment and toolchains. On Windows, run inside the sibling Sub checkout's `scripts/dev.ps1` session.

From the repository root, run one example on either host with a language and a scenario (`basic`, `concurrent` or `media`).

```sh
cd examples
elixir run.exs python basic
elixir run.exs rust media
```

Omit both arguments for the full set. The Linux wrapper `./examples/run_all.sh` runs the full set from the repository root.

## Workspace packages and minimal deployment closures

| Package | Path | Role |
| --- | --- | --- |
| `snakebridge_compiler` | `core/snakebridge_compiler` | Pure, dependency-free `Surface` planner, type-lowering verifier, and Elixir/Python/Rust code emitter. |
| `snakebridge_runtime` | `core/snakebridge_runtime` | Lightweight caller runtime (`Context`, Python lowering, handle checks, executor dispatch). Depends only on `snakepit_core`. |
| `snakebridge` | `apps/snakebridge` | Host facade (`SnakeBridge`, `SnakeBridge.Direct`, `SnakeBridge.Launch`) pairing generated modules with Snakepit workers. |
| `snakebridge_env` | `tools/snakebridge_env` | Author/host Python environment resolution, preparation plans, and `Compatibility` policy checks. |
| `snakebridge_observer` | `tools/snakebridge_observer` | Offline Griffe/stubtest Python observer (contained in a POSIX group or Windows Job) and `rustdoc` JSON Cargo observer. |

A generated library depends on `snakebridge_runtime`, which brings in `snakepit_core`. The host supplies the executor. The [deployment table](guides/architecture.md#exact-dependency-closures-by-deployment-topology) shows which adapters to add for an owned process, a remote-only controller or an externally managed mTLS endpoint.

## Development evidence

Through January 1, 2027, the [qualification record](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/qualification.md) reports **48 of 48** source deployments across 12 Sub configurations, two guest languages and two execution hosts (x86-64 WSL Linux and development-signed Windows). The matrix used Bridge `19b3e4f`. Twenty of those cases were also exercised over direct cross-host connections. Earlier checks covered 40 sealed integration contracts and 1,728 three-way PG3 differential cases.

**Discovery on unseen libraries remains experimental.** In the second set of the later discovery evaluation, Python passed 17 of 20 positive cases and 9 of 10 expected refusals with one hard failure. Rust passed 14 of 20 and 8 of 10 with two hard failures. The deployment matrix covers already selected bindings. Automatic discovery still has to pass the two-batch criteria.

## Source contracts and packaging

- Run `mix ci` at the repository root for [workspace checks](guides/contract_development.md).
- Run `mix snakebridge.qualify` from `integration/contracts` for the [FFI evaluation workflow](guides/verification.md).
- Follow [build and release](guides/build_and_release.md) to build and verify extracted Hex, Cargo and Python packages outside the sibling workspaces.

## Guides

- [Onboarding: add a Python or Rust library](guides/onboarding.md)
- [Architecture and deployment closures](guides/architecture.md)
- [Binding compiler and conversion matrix](guides/binding_compiler.md)
- [Multilingual batch generation and review pins](guides/multilingual.md)
- [Direct execution and custody profiles](guides/direct.md)
- [Python calling conventions and semantics](guides/calling_python.md)
- [Python object and descriptor rules](guides/python_semantics.md)
- [Failure, ownership, and trace causality](guides/failure_and_causality.md)
- [Explicit configuration and compatibility](guides/configuration.md)
- [Build tools and observers](guides/build_tools.md)
- [Composition and packaging](guides/composition_and_packaging.md)
- [Builds, artifacts, and release gates](guides/build_and_release.md)
- [Contract development](guides/contract_development.md)
- [Foundations](guides/foundations.md)
- [Blind FFI qualification and verification](guides/verification.md)

## License

Copyright © 2025 nshkrdotcom. Released under the [MIT License](LICENSE).
