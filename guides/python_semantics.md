# Python values and guest resources

The semantic implementation is `core/snakebridge_runtime/priv/python/snakebridge_guest`. The channel server imports that one implementation. There is no separate object registry in Elixir, no second guest table in the transport, and no weak-reference table presented as durable ownership.

## Value model

| Value | Encoding/behavior |
|---|---|
| `None`/boolean | Explicit null/boolean tags |
| Integer | Decimal text preserves arbitrary precision within byte/node limits |
| Finite float | Explicit float tag |
| Text and bytes | Separate UTF-8 text and base64 byte tags |
| List | Ordered recursive values |
| String-key map | Tagged pair-list; keys resembling envelope fields stay user data |
| Python tuple/set/non-string-key dict | Explicit Python namespaced extension where supported; never silently stringify keys |
| Other Python object | Scope-owned handle, or scope-required/capacity error |
| Unsupported extension/nonfinite numeric shape | Explicit error unless the profile defines that extension |

Core bounds neutral data and knows no Python descriptor semantics. Bridge validates Python-specific extensions. Unknown extension names do not dynamically import code. Python dictionary/hash-container construction happens only after every nested handle has been validated.

## Exact identity and ownership

A handle contains authority/epoch, domain ID/epoch, scope ID/generation, owner ID, resource ID and kind. The Python worker profile maps worker/incarnation into that domain. It is inert data. A resource is usable only when the authenticated session, request scope, endpoint ownership and guest table agree. A resource ID is never interpreted outside its exact scope. Reusing an address, logical worker name, or a Python `id()` value cannot revive a handle.

The guest holds strong references. Releasing a token invalidates all aliases of that token. It does not promise to destroy an object still referenced by other Python code. No eviction policy silently drops live references to make room for new ones; capacity failure is explicit. The guest defaults to 1,024 live objects and 4,096 scopes; an endpoint defaults to 1,024 local scopes and may impose a lower limit. Resource counts and frame bounds constrain bridge-owned state, while the deployment's process/container limits constrain arbitrary guest heap allocation.

## Validation before effects

Nested handles are preflighted before importing a requested module, touching a descriptor, or constructing a dictionary/set that could call user-defined hash/equality methods. Mixed scopes, stale generations and wrong incarnations fail without partially invoking the requested operation. Scope provenance from a pool is not a second authorization authority.

Python callable execution can itself have side effects during import, descriptor lookup, argument binding or the function body. A Python exception does not imply absence of those effects. Return-value encoding cannot roll them back.

## Transactional handle publication

One result is traversed under the serial guest lock. New resources are staged provisionally; repeated objects within the result retain one alias identity where applicable. The full encoded response envelope must pass depth, item, byte and frame limits before table entries commit. A failed result conversion rolls back new entries while preserving earlier live resources.

Only after commit may bytes be returned to gRPC. If delivery fails after that point, the caller sees uncertainty and the guest may retain those bounded entries until scope/session cleanup. Neither side can infer that the other did not receive the response.

## Cursors, closure and finalizers

A pull cursor is a scoped resource. Each `next` consumes an ordinary endpoint operation; exhaustion removes it. Explicit close invokes the relevant finalizer and removes ownership according to the result. Partial consumption preserves the cursor for later `next` or close.

Scope close/session cleanup can execute Python finalizers. They can fail or hang. A Close transport acknowledgement therefore means admission is closing, not that arbitrary Python cleanup is complete. The channel does not release an exclusive session until semantic cleanup succeeds. Owned reclamation can stop its contained process; attachment cannot invent that authority.

## Deferred capabilities

The initial profile does not advertise push streaming, host callbacks, async generators, zero-copy tensors or cross-worker resource transfer. Their motivations remain in the requirement ledger. A push stream would need bounded demand/sequence/terminality and producer-cessation semantics; a callback would need a scoped revocable capability and a rule preventing synchronous re-entry deadlock; a buffer would need placement, aliasing, lifetime and release evidence. None is emulated with an unbounded queue or a local pointer disguised as a portable value.


## Initial activity, trust and result contracts

The versioned reflective namespace is `snakebridge.python/2`. `contract_bound` requires the generated table and verifies pair, kind and route. Only `trusted_dynamic` allows raw reflection. `constrained_service` registers only explicit `app.*` versioned named-operation adapters. The latter has no generic reflection or resource-control operation by default. Adapter preparation is validation-only; invocation returns a semantic result to the one Guest settlement/staging pipeline. No adapter owns a separate resource table. Deployment must trust the adapter code itself.

The initial ordinary-awaitable policy is `refuse`: an awaitable is not returned as a successful opaque handle. A newly created native coroutine can be closed without executing its body; an arbitrary external task is not cancelled. Async event-loop ownership is a separate later profile.

After a cursor advances, a failure anywhere in value validation or complete-frame encoding invalidates it terminally. The completed error `cursor_item_encoding_failed` identifies advancement, invalidation and cleanup status. No later pull silently skips the item. Failed/hung finalization retains cleanup responsibility and blocks session reuse; uncertain delivery remains unknown. `:copy`, `:strict_copy`, and `:ref` are Context controls, not Python kwargs. Materialization is a copied snapshot with the reference lifetime unchanged.

Sources: `snake20261127.zip::snakepit_bridge_slop_report/snakebridge/04-runtime-lifecycle.md`; `snake20261127.zip::snakepit_bridge_slop_report/snakebridge/06-findings.md` (R-06–R-13); `snake20261128.zip::snake/historical_designs/06_alternative_runtimes_and_distribution/ferrousbridge/03_b_resource_lifecycle_design.md`; `snake20261128.zip::snake/historical_designs/06_alternative_runtimes_and_distribution/elixir_py/0240_claude.md`.

### ABI 2 changes

Python dictionaries use the ordered `python/dict` extension even when all keys
are strings. Ordered keyword pair lists preserve insertion order; ordinary maps
are unordered conveniences. Duplicate keyword names are refused. Managed cursor
handles are not reflective receivers or ordinary nested arguments. Awaitables,
futures and asynchronous iterables are not published as managed values. Cursor
cleanup revokes the handle before invoking user code, retains unresolved failure,
and never automatically repeats arbitrary finalizers. The guest retires an
uncertain incarnation rather than equating a new lease with recovery.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.
