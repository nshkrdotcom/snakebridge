# Calling Python through explicit targets

## Four worker compositions

| Choice | Host starts | Caller chooses | Scope lifetime |
|---|---|---|---|
| Direct owned worker | One owned endpoint/custodian pair | A worker target | Endpoint, guest incarnation and owner |
| Several direct endpoints | Several independent endpoint children | A worker target per operation | Same; no pool required |
| Optional pools | Endpoints plus separately configured pool services | A pool target | Endpoint-owned; affinity derived from scope |
| Attached network guest | Endpoint plus authenticated gRPC binding | The same worker or pool target | Leased guest session and endpoint owner; no OS kill authority |

The same generated binding and `SnakeBridge.call/5` work with all four. Selecting a pool does not change Python arguments or signatures. Selecting a remote Python address does not require a remote Elixir node.

## Context controls

Construct a context explicitly:

```elixir
{:ok, ctx} = SnakeBridge.context(target,
  budget_ms: 5_000,
  trace: Snakepit.trace(trace_id: "your-existing-trace", span_id: "your-span"))
```

A runtime-only consumer uses `SnakeBridge.Context.new/2` and supplies `executor:`. The composition defaults that port to `Snakepit.Executor`; a source host must include the Pit composition to use it. Missing executor capability is a configuration error before dispatch, not evidence that Python ran.

A context contains a portable target and trusted local executor selection/options, optional scope, duration budget, trace, explicit result policy, requirements, and optional generation-specific environment approvals. It contains no GenServer address, gRPC channel, or absolute monotonic timestamp. A fresh call consumes a fresh budget of that duration. To share one larger workflow deadline, the host passes a reduced remaining duration for each step.

`node` belongs to target placement. Omission preserves the target's default `:local`. The Bridge composition's optional `node:` override changes that data only. The initial local executor rejects another selector. A future remote executor must supply real owner authentication/leases; a copied PID or an automatic `:rpc.call` is not a substitute.

## Argument and descriptor semantics

Python positionals are a list and kwargs are a string-key map. They never share the namespace used for execution controls. A key called `"timeout"`, `"node"`, or `"__runtime__"` remains Python data. Explicit `nil` is `None`; an omitted argument lets Python apply its own default. No compiler-generated guessed default is inserted.

`call` invokes a selected module path; `construct` invokes the class object using Python's actual class-call behavior. `get` obtains a module attribute, including an existing value of `None`. `method`, `attr`, and `set_attr` use an explicit receiver handle. The compiler records descriptor binding; it never removes a parameter solely because it is named `self` or `cls`.

Generated wrappers take three arguments for module/static/class/constructor operations and four for instance operations, including the receiver. They remain a faithful base ABI. Signature-shaped convenience functions can be layered on the same plan later, but they must not independently invent omission, overload or export rules.

## Scopes and async host code

Open a scope from its intended owner process, then create a scoped context with `Context.with_scope/2`. For a direct target, its authority and worker must match the scope. A pool/custom target can select an endpoint owned by another authority; the executor validates that membership. Context must not confuse selector identity with resource ownership. Every use/release/close must come from that owner. An ordinary `Task.async` is a different owner; copying the context into it does not delegate ownership. A GenServer that owns Python state can receive commands and perform calls itself; the current API is synchronous. A richer asynchronous owner API is not implied by returning a Task.

Copied-value calls can use ordinary tasks because they hold no scope. The pool's internal task preserves the original owner through trusted local metadata. Caller monitors remain in the endpoint, not in an ephemeral pool task.

`next` and `close_cursor` are explicit ordinary operations on a scoped iterator. An idle cursor holds an object reference, not an execution slot. Closing or exhausting it invalidates that cursor. There is no implicit `Enumerable` implementation that could silently lose an iterator after a partially consumed enumeration.

## Results and errors

Every invocation returns the Core Outcome; a Python exception is a completed guest result with a bounded error. A local refusal is rejected. Loss after possible dispatch is unknown. The caller decides whether an application-level retry is safe. Request IDs and trace IDs do not provide exactly-once semantics.


## Result policy and environment requirements

`SnakeBridge.Context.with_result_policy/2` selects `:copy` (portable values plus scoped opaque leaves), `:strict_copy` (no handles exported) or `:ref` (root result exported as an authorized scoped reference). `SnakeBridge.materialize/2` requests a strict copied snapshot without releasing the handle. `Context.with_scope/2` preserves all other controls.

A runtime instance is selected explicitly, for example `executor_options: [runtime: Snakepit.Runtime.ref(authority_id: "analysis", registry: MyHost.Registry)]`. This is local metadata, not part of the target/wire. `requirements:` contains neutral matching constraints, optional `isolation: :external`, and for generated calls the operation's `contract` (`operation_id` and `interface_id`). Host `admission_policy` checks current deployment evidence and permission before dispatch. See [configuration](configuration.md).

Sources: `0200_architecture_requirements.md`; `snake20261128.zip::snake/historical_designs/03_snakepit_decomposition/snakepit_rearch/03_pool_layer.md`; `snake20261127.zip::snakepit_bridge_slop_report/snakebridge/06-findings.md` (G-01/G-05, I-01/I-02, R-01/R-05).
