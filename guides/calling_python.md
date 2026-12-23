# Calling Python through explicit targets

Use [Direct](direct.md) for generated, approved local calls. The examples below describe the broader context API. Network services, pools and dynamic calls need their own configured authority and are outside the linked consumer.

## Context controls

Construct a context explicitly:

```elixir
{:ok, ctx} = SnakeBridge.context(target,
  executor: executor,
  budget_ms: 5_000,
  trace: %Snakepit.Core.Trace{trace_id: "your-existing-trace", span_id: "your-span"})
```

Supply the executor explicitly for a target. A runtime-only consumer uses `SnakeBridge.Context.new/2`. A ready Direct client supplies its pinned context through `SnakeBridge.Direct.context(pid)`.

A context holds the selected executor and target, a finite frontend map and host controls. Requirements constrain dispatch. Deployment permission belongs to the executing authority and must remain current.

`node` belongs to target placement. Omission preserves the target's default `:local`. The Bridge composition's optional `node:` override changes that data only. The initial local executor rejects another selector. A future remote executor must supply real owner authentication/leases; a copied PID or an automatic `:rpc.call` is not a substitute.

## Argument and descriptor semantics

Python positionals are a list and kwargs are a string-key map. They never share the namespace used for execution controls. A key called `"timeout"`, `"node"`, or `"__runtime__"` remains Python data. Explicit `nil` is `None`; an omitted argument lets Python apply its own default. No compiler-generated guessed default is inserted.

`call` invokes a selected module path; `construct` invokes the class object using Python's actual class-call behavior. `get` obtains a module attribute, including an existing value of `None`. `method`, `attr`, and `set_attr` use an explicit receiver handle. The compiler records descriptor binding; it never removes a parameter solely because it is named `self` or `cls`.

Generated wrappers take three arguments for module/static/class/constructor operations and four for instance operations, including the receiver. They remain a faithful base ABI. Signature-shaped convenience functions can be layered on the same plan later, but they must not independently invent omission, overload or export rules.

## Scopes and async host code

Open a scope from its intended owner process, then create a scoped context with `Context.with_scope/2`. For a direct target, its authority and worker must match the scope. A pool/custom target can select an endpoint owned by another authority; the executor validates that membership. Context must not confuse selector identity with resource ownership. Every use/release/close must come from that owner. An ordinary `Task.async` is a different owner; copying the context into it does not delegate ownership. A GenServer that owns Python state can receive commands and perform calls itself; the current API is synchronous. A richer asynchronous owner API is not implied by returning a Task.

Copied-value calls can use ordinary tasks because they hold no scope. For fixed local members the caller submits directly to the endpoint using its reservation. The endpoint monitors the caller.

`next` and `close_cursor` are explicit ordinary operations on a scoped iterator. An idle cursor holds an object reference, not an execution slot. Closing or exhausting it invalidates that cursor. There is no implicit `Enumerable` implementation that could silently lose an iterator after a partially consumed enumeration.

## Results and errors

Generated wrappers return `{:ok, value}` or `{:error, %SnakeBridge.Error{}}`. The matching `_outcome` function invokes once and returns the Core receipt. Choose one form per call. In that receipt, a Python exception is a completed guest result with a bounded error. A local refusal is rejected. Loss after possible dispatch is unknown. The caller decides whether an application-level retry is safe. Request IDs and trace IDs do not provide exactly-once semantics.


## Result policy and environment requirements

`SnakeBridge.Context.with_result_policy/2` selects `:copy` (portable values plus scoped opaque leaves), `:strict_copy` (no handles exported) or `:ref` (root result exported as an authorized scoped reference). `SnakeBridge.materialize/2` requests a strict copied snapshot without releasing the handle. `Context.with_scope/2` preserves all other controls.

A host can select a runtime with executor_options. Generated calls carry an operation and interface pair on Invocation.ref. Hard requirements can demand external isolation. Current host permission covers the exact request and deployment. See [configuration](configuration.md).

Sources: `0200_architecture_requirements.md`; `snake20261128.zip::snake/historical_designs/03_snakepit_decomposition/snakepit_rearch/03_pool_layer.md`; `snake20261127.zip::snakepit_bridge_slop_report/snakebridge/06-findings.md` (G-01/G-05, I-01/I-02, R-01/R-05).
