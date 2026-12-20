# SnakeBridge runtime

This source project depends only on `snakepit_core`. It lowers Rust and Python operations
and values and calls an explicitly supplied core-compatible executor. It starts
no registry, pool, scheduler, worker or interpreter.

```elixir
{:ok, context} = SnakeBridge.Context.new(target,
  executor: MyExecutor,
  budget_ms: 5_000,
  trace: trace
)

SnakeBridge.Runtime.invoke(context,
  %{abi: 2, kind: :call, module: "math", path: ["sqrt"]}, [9], %{}
)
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

`priv/python/snakebridge_guest` owns actual Python dispatch and strong resource
references. It supports synchronous module/constructor/member calls,
attributes, explicit scopes and pull iterators. It validates nested references
before constructing hashed containers or performing imports and descriptor
lookup. New resource handles are staged and committed together after complete
reply validation. Capacity exhaustion rejects new handles without evicting
existing live objects. Cursor exhaustion closes and removes the cursor.

The gRPC channel calls `Guest.execute(request, finalize=encoder)`. `finalize`
must encode and bound the whole frame without sending it. Resource publication
occurs only after that check. Actual sending follows; a send failure cannot
prove the caller did not receive the response.

`Guest.close_all()` ends an authenticated session only after execution is
quiescent. Finalizer errors retain unfinished obligations and must quarantine
the session. The guest's lock enforces serial execution even when more than one
external client could reach a worker. There is no claim to interrupt arbitrary
Python or native code.

Callbacks, push streams, durable jobs, replay and session resumption are not
advertised. Their absence is explicit capability data, not a success stub.

## Verification

```sh
mix test
python3 -m unittest discover -s test/python -v
```

The Python suite exercises real object storage, stale handles, rollback,
preflight before `__hash__`, exact scope cleanup, cursors, trace identity and
value bounds. Native tests are present but unrun in the authoring environment
because Mix is unavailable. This does not establish gRPC qualification.

The explicit source dependency mode defaults to `source`. The publication
wrapper uses `SNAKEBRIDGE_DEPENDENCY_MODE=published` to depend on application
`:snakepit` itself. It never embeds a second copy of the core in Bridge.

Historical rationale:
`snake20261127.zip::snakepit_bridge_slop_report/snakebridge/04-runtime-lifecycle.md`.
