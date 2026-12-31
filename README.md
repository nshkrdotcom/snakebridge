<p align="center">
  <img src="assets/snakebridge-225.png" alt="SnakeBridge Logo" width="225" height="225">
</p>

[![Hex.pm](https://img.shields.io/hexpm/v/snakebridge.svg)](https://hex.pm/packages/snakebridge)
[![Docs](https://img.shields.io/badge/docs-hexdocs-blue.svg)](https://hexdocs.pm/snakebridge)

# SnakeBridge

SnakeBridge generates Elixir functions for selected Python and Rust library operations. You choose the exports and prepare a guest for the target machine. Your application calls the generated functions with a context that identifies a running client.

**Unreleased, incomplete foundation checkpoint** — Ordinary coordinated native implementation and joined qualification-fixture source remain open. The 2.0.0 metadata is the selected next protocol/package boundary, not a completed or qualified release. This coordinated source changes the guest protocol, handler ABI, deployment schema and owned binding ABI together. It is not a qualified or published release. Existing Hex badges refer to earlier releases. Build, host, signing, detached-package and independently selected FFI evidence must match the actual replacement source; historical runs do not qualify it.

[Add a library](guides/onboarding.md) to discover functions, review the proposed API and prepare a local client from one manifest.

## Run the examples

Keep [Snakepit](https://github.com/nshkrdotcom/snakepit), [Sub](https://github.com/nshkrdotcom/sub) and SnakeBridge in sibling directories named `snakepit`, [`sub`](https://github.com/nshkrdotcom/snakepit#start-here) and `snakebridge`. Use Elixir 1.20.5 built for OTP 29, OTP 29.1.2, Mix and Hex, uv for Python 3.13 or newer, Rust 1.98.0 with Cargo, and the actual native target toolchain. Regenerate incompatible removed lockfiles with their named producers before using locked commands; see the build guide.

From the SnakeBridge root on a prepared native Linux host, run

```sh
./examples/run_all.sh /absolute/selected/mix --tool-receipt /absolute/tools.json --command-output /absolute/fresh-example-evidence
```

On native Windows, use the selected Mix `run --no-compile --no-start run.exs` from the prepared examples project with the same explicit tool/evidence flags in the [signed development session](examples/README.md#prerequisites).

Prepare the locked dependencies, native observer and private Python environments before freezing their actual receipt. The runner verifies that receipt, generates both clients and builds their guests under original native command ownership. [Python Markdown and Rust pulldown-cmark](examples/README.md) each render one document, then three independently started clients render two documents each. The runner also checks generated calls for JSON, bounded decompression and PNG output in both languages, exercises an offline httpx client and Rust regex and verifies guest cleanup. Append `python basic` to the prepared runner command to start with one library.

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

## Source contracts and qualification

The [Direct consumer](guides/direct.md) exercises reviewed unary functions, including math, compression, collections, raw bytes and scoped buffers. Its [integration checks](guides/contract_development.md) cover 1, 2 and 8 persistent clients, blocked calls, owner loss, stale handles and shutdown. Full with pooling disabled follows the same execution path.

Custody, interaction and carrier are independent choices. The source contract
selects Local Direct, Local Independent, Remote Direct or Remote Independent
custody; managed, custody-only or hybrid interaction; and explicit stdio, local
IPC or direct mTLS application conversation where applicable. This yields twelve
Sub product configurations before language and native-target expansion.

Every selected positive capability needs actual execution and failure evidence.
Remote routes require separate controller/target identities, numeric application
addresses, approved trust and target installation profiles. Source branches or a
loopback run do not establish physical two-host parity. A provider can recover
old custody for cleanup; it cannot adopt the old application's SDK session,
restore an interrupted result or revive its handles. Externally owned services
use the attached path without any Sub acquisition or stop authority.

## Direction

The goal is to make an integration repeatable across library versions and deployment choices. A reviewed binding plan should drive generated functions, types, documentation, exclusions and deployable artifacts. The next work is to broaden the supported signatures and resource lifetimes, extend execution through Snakepit's managed and distributed profiles, and verify reproducible packaging. Each new profile needs its own failure and performance evidence.

Read the [binding compiler guide](guides/binding_compiler.md), [source composition guide](guides/composition_and_packaging.md) and [shared architecture](https://github.com/nshkrdotcom/docs/tree/main/snake-v2-architecture) for design and contribution details.

## Building local Hex archives

Run `mix hex.build` inside an active library project with no MIX_ENV override. Projects with workspace dependencies select the package environment for Hex builds. Use `MIX_ENV=package` explicitly in automated builds. Ordinary workspace development continues to use the checked-out sources. Inspect the archive requirements before release. Building an archive neither publishes it nor installs native programs.

A generated client needs only `snakebridge_runtime`, which pulls in `snakepit_core`. The host application can add `snakebridge` and its chosen execution provider. Each Sub adapter also needs the corresponding Sub packages and a qualified native installation. Keep observer tools, Python environments and Rust builds on the author side. Use the single artifact-only prepublication coordinator described in [build and release](guides/build_and_release.md). It verifies actual extracted Cargo/Hex/Python consumers without a temporary registry or live sibling source. Earlier public versions are not a substitute for this coordinated set.

## License

MIT — see [LICENSE](https://github.com/nshkrdotcom/snakebridge/blob/main/LICENSE).
