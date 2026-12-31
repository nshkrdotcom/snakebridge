<p align="center">
  <img src="assets/snakebridge-225.png" alt="SnakeBridge Logo" width="225" height="225">
</p>

[![Hex.pm](https://img.shields.io/hexpm/v/snakebridge.svg)](https://hex.pm/packages/snakebridge)
[![Docs](https://img.shields.io/badge/docs-hexdocs-blue.svg)](https://hexdocs.pm/snakebridge)

# SnakeBridge

SnakeBridge generates Elixir functions for selected Python and Rust library operations. You choose the exports and prepare a guest for the target machine. Your application calls the generated functions with a context that identifies a running client.

**Development status** — We are testing the architecture against real libraries, concurrent callers and failures on Linux and Windows. The supported surface is deliberately small. The Hex badges refer to earlier releases. Use the source checkouts below for this implementation.

[Add a library](guides/onboarding.md) to discover functions, review the proposed API and prepare a local client from one manifest.

## Run the examples

Keep [Snakepit](https://github.com/nshkrdotcom/snakepit), [Sub](https://github.com/nshkrdotcom/sub) and SnakeBridge in sibling directories named `snakepit`, [`sub_pinned`](https://github.com/nshkrdotcom/snakepit#start-here) and `snakebridge`. Use Elixir 1.18 or later built for OTP 28 or later, a compatible OTP runtime, Mix and Hex, uv for Python 3.13, Rust 1.98 with Cargo, and a native build toolchain.

From the SnakeBridge root on Linux or WSL, run

```sh
./examples/run_all.sh
```

On native Windows, run `elixir.bat examples/run.exs` in the [signed development session](examples/README.md#prerequisites).

The Elixir runner prepares locked dependencies, generates both clients and builds the guests. [Python Markdown and Rust pulldown-cmark](examples/README.md) each render one document, then three independently started clients render two documents each. The runner also checks generated calls for JSON, bounded decompression and PNG output in both languages, exercises an offline httpx client and Rust regex and verifies guest cleanup. Run `elixir examples/run.exs python basic` to start with one library.

## How a call works

The [example client](examples/render.exs) uses the generated API like this once it has a ready Python context.

```elixir
{:ok, html} = PythonExamples.render(ctx, "# Hello, **Elixir**!")

# html == "<h1>Hello, <strong>Elixir</strong>!</h1>"
```

1. **Prepare the library.** The observer inspects trusted inputs. The compiler generates an Elixir module and a table of approved operations. For Rust it also generates typed dispatch code that Cargo links with the crate.
2. **Start a client.** Bridge checks the deployment and obtains a pinned context from Snakepit. A persistent guest serves repeated calls. The build tools stay out of the call path.
3. **Invoke an operation.** Bridge handles language-specific values, errors and object lifetimes. Snakepit owns admission, transport and the execution outcome. Sub owns the process and supplies cleanup evidence.

Use `PythonExamples.render_outcome(ctx, text)` when you need the full receipt. Call one form per operation.

Each client has one serial execution lane. A competing call can return `:busy`. Start separate clients for independent progress. Check the outcome before using a value. A foreign exception can arrive in a completed response. An unknown outcome means an effect may have occurred, so the client never automatically retries it.

## What works today

The [Direct consumer](guides/direct.md) exercises reviewed unary functions, including math, compression, collections, raw bytes and scoped buffers. Its [integration checks](guides/contract_development.md) cover 1, 2 and 8 persistent clients, blocked calls, owner loss, stale handles and shutdown. Full with pooling disabled follows the same execution path.

| Deployment | What changes |
|---|---|
| Linked, the default | The guest stays on the original local VM's host. The client depends on that VM for its lifetime. |
| Local Independent | A private record and renewable custody let a replacement controller reclaim the original process after loss. |
| Remote Independent | An authenticated native agent runs an approved guest on the target host. The execution authority stays on the controller. |

The same generated API runs across all three. Qualify [Independent custody](examples/README.md#independent-custody) for each controller-to-target direction. Historical forward-route and Windows-loopback results do not establish the reverse cross-host route, which remains an explicit qualification gate. Reclaiming a process cannot restore an interrupted result or a previous guest's handles.

## Direction

The goal is to make an integration repeatable across library versions and deployment choices. A reviewed binding plan should drive generated functions, types, documentation, exclusions and deployable artifacts. The next work is to broaden the supported signatures and resource lifetimes, extend execution through Snakepit's managed and distributed profiles, and verify reproducible packaging. Each new profile needs its own failure and performance evidence.

Read the [binding compiler guide](guides/binding_compiler.md), [source composition guide](guides/composition_and_packaging.md) and [shared architecture](https://github.com/nshkrdotcom/docs/tree/main/snake-v2-architecture) for design and contribution details.

## Building local Hex archives

Run `mix hex.build` inside an active library project with no MIX_ENV override. Projects with workspace dependencies select the package environment for Hex builds. Use `MIX_ENV=package` explicitly in automated builds. Ordinary workspace development continues to use the checked-out sources. Inspect the archive requirements before release. Building an archive neither publishes it nor installs native programs.

A generated client needs only `snakebridge_runtime`, which pulls in `snakepit_core`. The host application can add `snakebridge` and its chosen execution provider. Each Sub adapter also needs the corresponding Sub packages and a qualified native installation. Keep observer tools, Python environments and Rust builds on the author side. Use a private registry with the coordinated archives for installation checks. Earlier public versions are not a substitute for this development set.

## License

MIT — see [LICENSE](https://github.com/nshkrdotcom/snakebridge/blob/main/LICENSE).
