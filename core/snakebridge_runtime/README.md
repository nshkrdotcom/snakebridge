# SnakeBridge runtime

Use the [development examples](../../examples/README.md) to follow a generated operation through a pinned context. A context and its live handles expire with their authority.

This source project depends only on `snakepit_core`. It lowers Rust and Python operations
and values and calls an explicitly supplied core-compatible executor. It starts
no registry, pool, scheduler, worker or interpreter.

```elixir
{:ok, context} = SnakeBridge.Context.new(target,
  executor: MyExecutor,
  budget_ms: 5_000,
  trace: trace
)

Client.Math.sqrt(context, [9], %{})
```

The target is portable selection data. The executor is trusted local
composition. The same operation can target a direct worker, a pool or another
selection implementation. `node: :local` describes the Elixir authority; a
worker reached by that authority may be on another machine.

`Context.new/2` verifies that the explicitly supplied executor module is
available and exports invoke/3. Only scoped and reference calls need the full resource callback group. A missing executor
is a configuration error before invocation. Unknown context controls are
rejected. This local runtime check is separate from the pure compiler, which
never loads modules. Supply a parent trace to correlate calls. Each invocation receives a new span, request and attempt. Without a parent each call starts a trace.

## Outcomes, scopes and values

Outcomes retain request/attempt identity and the supplied trace. Rejection,
completed Python exceptions and unknown outcomes remain distinct. Runtime does
not retry after executor failure. Each invocation carries a relative budget;
there is no portable absolute monotonic timestamp.

Scope close and handle release use the same settlement validation and executor
failure handling as ordinary calls. Bridge allocates their request and attempt
IDs once and forwards those IDs with the original trace. Scope opening keeps
its `{:ok, scope} | {:error, error}` API: returned scopes must match the owner.
Direct worker targets also require matching endpoint authority and worker ID;
pool and custom selectors may reside on another authority, so their executor
decides scope membership and routing. Uncertain results use
`:scope_open_unknown`. Every scope-opening error carries bounded request,
attempt and trace identifiers in its details.

Copied values need no scope. `open_scope/2` creates endpoint-owned authority;
put the returned scope into a context with `Context.with_scope/2`. Passing that
context or a handle to another PID does not transfer ownership. Nested handles
must match authority epoch, resource domain and epoch, scope generation and owner.
Pools may derive affinity from this identity; Bridge has no affinity table.

Core values distinguish UTF-8 strings from `Value.Bytes`. Python-specific
tuples, sets, arbitrary-key dictionaries and nonfinite floats use explicit
`Value.Extension` values. Convenience constructors are in `SnakeBridge.Python`.
Every keyword name remains Python data, including `"timeout"`.

## Python guest

`python/src/snakebridge_guest` owns actual Python dispatch and strong resource
references. It supports synchronous module/constructor/member calls,
attributes, explicit scopes and pull iterators. It validates nested references
before constructing hashed containers or performing imports and descriptor
lookup. New resource handles are staged and committed together after complete
reply validation. Capacity exhaustion rejects new handles without evicting
existing live objects. Cursor exhaustion closes and removes the cursor.

The [linked profile](../../guides/direct.md) has a narrower reviewed unary surface. The Pit driver validates the session and encodes the response before the Bridge handler commits staged mutations. The endpoint fences the lane until the owner acknowledges a new resource. Loss retires the domain without replay.

## Verification

Run `mix test` here and `scripts/check_python.sh` from the prepared repository root. See the [live consumer](../../guides/contract_development.md) for end-to-end coverage.
