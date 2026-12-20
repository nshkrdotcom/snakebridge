<div align="center">
  <img src="assets/snakebridge.png" alt="SnakeBridge Logo" width="225">
</div>

# SnakeBridge

[Compiler boundaries](guides/foundations.md) · [Rust architecture](native/rust/README.md)

Start with [SnakeBridge Lite](guides/lite.md) for independent Python and Rust clients. Select apps/snakebridge for Full.
Start with the [contract consumer and onboarding guide](guides/contract_development.md).

[![Hex.pm](https://img.shields.io/hexpm/v/snakebridge.svg)](https://hex.pm/packages/snakebridge)
[![Docs](https://img.shields.io/badge/docs-hexdocs-blue.svg)](https://hexdocs.pm/snakebridge)

Generate documented Python and Rust APIs from recorded evidence. Each call lowers to an operation for an explicit Snakepit executor. A copied call can use invoke/3 alone. Add workers and scopes for persistent objects. See [reviewing an export plan](guides/multilingual.md#review-before-emission).

This repository is an architectural skeleton with executable contracts, an offline compiler, Python semantic guest, and actual gRPC server code. Native and real-wire qualification status is explicit in [verification](guides/verification.md); Python unit tests do not substitute for those gates.

See [multilingual generation](guides/multilingual.md) for the Rust observer, paired emitters and shared invocation path.

## Lite starter and Full composition

| Project | Source dependencies | Responsibility |
|---|---|---|
| `apps/snakebridge_lite` | Runtime + Snakepit Lite | Independent direct clients |
| `core/snakebridge_channel` | Runtime + Env | Optional Python channel assets and launch profile |
| `core/snakebridge_runtime` | `snakepit_core` | Python lowering, runtime invocation and guest object semantics |
| `core/snakebridge_compiler` | None | Pure offline semantic model, selection, planning, emission and export comparison |
| `tools/snakebridge_env` | None | Environment declaration, resolution, preparation planning and compatibility policy |
| `tools/snakebridge_observer` | Env + Compiler | Bounded acquisition, observation assets and explicit generation/build tools |
| `apps/snakebridge` | Full Pit + Runtime + Channel + Compiler + Env + Observer | Registry and pool clients, job submission |

The root coordinates Blitz/Weld only. Source dependencies are fixed; explicit isolated publication staging translates the Runtime dependency into the public Snakepit package. The compiler is a real dependency-free functional core. Runtime calls an injected executor and never imports a pool, worker implementation, or gRPC channel. The composition's default executor comes from Snakepit; the Full root selects it explicitly.

Weld produces the existing `snakebridge` artifact with a dependency on the welded `snakepit` artifact. Snakepit owns the neutral contract once. Bridge does not embed a second copy of Core or Pit's private assets.

## Durable Python jobs (prototype)

SQLite and direct guest writes are under architecture review. The release requirement is durable acceptance and recovery without silent replay.

Create a private persistent directory, open it once to initialize the job schema, then have Systemd run the following command independently of the BEAM:

```sh
/opt/app/venv/bin/python -m snakebridge_channel.jobs /var/lib/myapp/jobs --release-id billing-2026-12
```

Use the assembled Python package or set the service’s `PYTHONPATH` to the installed welded product’s `priv/python`. Run as the store owner, set `KillMode=control-group` and `Restart=on-failure`, and enable the service at boot. The worker claims queued jobs whose release ID exactly matches its deployment. Jobs for other releases remain queued until claimed by a matching worker, cancelled, or expired. A service restart drops its Python heap and resolves unfinished claims as unknown.

```elixir
{:ok, store} = Snakepit.Jobs.open("/var/lib/myapp/jobs")
{:ok, id} = SnakeBridge.submit(store, "invoice-73/v1", "billing-2026-12", "math", "sqrt", [81], %{}, 30_000)
# A fresh BEAM can reopen the directory and use the saved id.
Snakepit.result(store, id)  # {:ok, 9.0} after completion
```

Cancellation settles queued work immediately. An active job can finish after cancellation was requested. The trusted worker reserves SIGALRM for its hard deadline. Use copied inputs and results. Keep refs, iterators and callbacks with their synchronous scope owner. Submitting an identical key and input recovers the original ID through the retention window. `Snakepit.Jobs.prune/1` removes terminal rows at least seven days old. Schedule it according to the application’s retention needs. One store holds up to 1,024 rows including retained results.

## Calling Python

Start a contract-bound worker with the [host admission policy](guides/configuration.md) and matching generated Python export table. With `Client.Math` generated for the approved module, call it through the chosen target.

```elixir
target = Snakepit.worker("python-a", authority_id: "analysis")
{:ok, ctx} = SnakeBridge.context(target, budget_ms: 5_000, trace: Snakepit.trace())

Client.Math.sqrt(ctx, [9], %{})
# %Snakepit.Core.Outcome{status: :completed, value: 3.0, ...}
```

Choose `Snakepit.pool("batch", authority_id: "analysis")` for the same call through a pool. The target's optional `node` selects the Elixir authority; the initial default is `:local`. A Python guest at a remote TCP address still uses this local owner selector. Bridge composition can explicitly override the target selector with `context(target, node: ...)`; it does not translate it into a guest hostname or start BEAM distribution.

Copied values need no scope. Raw `SnakeBridge.call/5` and reflective receiver methods require a separate trusted Python guest and worker explicitly configured for `:trusted_dynamic`. Given that connection’s `dynamic_ctx`, open an owner-bound scope for live objects.

```elixir
{:ok, scope} = SnakeBridge.open_scope(dynamic_ctx, "model-owner")
{:ok, scoped} = SnakeBridge.Context.with_scope(dynamic_ctx, scope)
# Construct/call using scoped; use release/2 or close_scope/1 explicitly.
```

Runtime controls live in the context. Python kwargs remain a separate string-key map, so keys such as `"timeout"` stay ordinary Python arguments. Passing `nil` means Python `None`; leaving an argument out means omission.

## Offline bindings

`mix compile` never starts Python or installs an environment. Explicit observation creates recorded data. The pure compiler validates it, plans selected public bindings, and emits source values. Explicit build tooling writes a new immutable generation and commits its manifest last. A consumer verifies and chooses that generation as ordinary Elixir source.

Generated Python functions accept an explicit context followed by fixed positional values or argument containers. Receiver-bound generation is deferred. Trusted dynamic calls support explicit receivers in their owning scope.

See the [compiler guide](guides/binding_compiler.md) for the semantic schema and the [explicit tools guide](guides/build_tools.md) for the exact observer/generation commands.

## Build and inspect

Keep `snakepit/` beside `snakebridge/` for source development:

```sh
mix setup
mix ci
mix docs
scripts/check_python.sh
```

`integration/runtime` exercises actual public calls and the real gRPC guest. `scripts/check_runtime.sh` requires Elixir and Python gRPC dependencies and fails clearly when they are absent. `integration/consumer` and the projection scripts qualify the detached products together. The native source graph is fixed; publication uses an explicit isolated staging graph; see [packaging](guides/composition_and_packaging.md).

## Guides

- [Explicit configuration](guides/configuration.md)

- [Architecture and independent roles](guides/architecture.md)
- [Direct, pooled, and networked Python calls](guides/calling_python.md)
- [Python values, objects, and cursors](guides/python_semantics.md)
- [Offline binding compiler](guides/binding_compiler.md) and [explicit observation/build tools](guides/build_tools.md)
- [Failure, ownership, and trace identity](guides/failure_and_causality.md)
- [Composition, guest deployment, and packaging](guides/composition_and_packaging.md)
- [Build and release commands](guides/build_and_release.md)
- [Verification and implementation status](guides/verification.md)

The [shared Snakepit & SnakeBridge architecture specification](https://github.com/nshkrdotcom/docs/tree/main/snake-v2-architecture) contains the cross-repository architecture, diagrams, decisions, requirements, and implementation-phase plan.

## License

MIT

## Foundation refinement

See [D-17–D-26 skeleton boundaries](guides/foundations.md) for the coordinated architecture revision and explicit deferred profile boundaries. This revision is not a release or runtime qualification.
