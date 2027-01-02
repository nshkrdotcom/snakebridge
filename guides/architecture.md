# Architecture and deployment closures

SnakeBridge owns Python and Rust language semantics, surface planning, and code generation. [Snakepit](https://github.com/nshkrdotcom/snakepit) owns language-neutral execution, PG3 framing, and resource settlement. [Sub](https://github.com/nshkrdotcom/sub) owns optional OS process custody.

The generated library depends only on the caller runtime. The host supplies the executor.

```text
  Authoring Tools (offline only)          Runtime Closure (deployed BEAM)
 +------------------------------+        +-----------------------------------+
 | snakebridge_observer         |        | Generated Elixir Library          |
 |   -> snakebridge_env         |        |   -> snakebridge_runtime          |
 |   -> snakebridge_compiler    |        |        -> snakepit_core           |
 +------------------------------+        +-----------------+-----------------+
   (zero runtime presence)                                 |
                                                           v (host-injected executor)
                                         +-----------------------------------+
                                         | snakebridge + snakepit            |
                                         |   + optional snakepit_sub / _ind  |
                                         |   + optional snakepit_pool        |
                                         +-----------------------------------+
```

Snakepit never imports SnakeBridge to decode a transport frame, locate a Python interpreter, or launch a language-specific helper.

## Pure compiler core versus thin runtime shell

- **`snakebridge_compiler` (pure, zero-dependency Mix package):** Consumes recorded semantic inventories and explicit manifest selections, returning deterministic plans (`Surface.plan/2`), review digests (`Surface.review/1`), generated source files, or structured diagnostics. It performs no filesystem I/O, subprocess execution, clock/random reads, dynamic module loading, or live Python imports.
- **`snakebridge_runtime` (minimal caller dependency):** Houses pure operation/value lowering alongside thin request-ID allocation, trace propagation, handle domain checks, and calls into an explicitly supplied Snakepit executor. Keeping pure lowering inside `snakebridge_runtime` avoids inventing an extra coordination package when every generated library already targets `snakebridge_runtime` + `snakepit_core`.
- **`snakebridge_env` and `snakebridge_observer` (build-time authoring):** Resolve locked interpreters and Cargo targets, run static Griffe/typeshed/stubtest or `rustdoc` JSON extraction (containing opt-in Python runtime observation inside a POSIX process group or Windows Job), and seal release manifests. Neither component runs on application boot.

## Why SnakeBridge runs no background supervisor or object table

Generated calls execute synchronously in the caller's BEAM process against the supplied executor context:

1. Local PID monitoring and final dispatch fencing live in the Snakepit worker (`Worker.Guest` or `Worker.Endpoint`).
2. The live foreign object table lives inside the Python interpreter or compiled Rust guest process.
3. Process containment and restart survival live in Sub (`subd` / `subd_ind`).

Adding a parallel SnakeBridge supervisor, handle registry, or pool would duplicate one of those three authorities and force a distributed reconciliation protocol between two local managers. When an application wants pooling, it passes a `snakepit_pool` target explicitly; when it wants a single pinned lane, it starts `SnakeBridge.Direct`.

## Exact dependency closures by deployment topology

The generated library needs only `snakebridge_runtime` and its dependency `snakepit_core`. For the standard host, add `snakebridge`, which brings in `snakepit`. Choose the remaining dependencies by who owns the process.

| Deployment | Add to the standard host |
| --- | --- |
| Externally managed mTLS service | No custody adapter. The service owner manages its process. |
| Local or remote Direct | `snakepit_sub`, which brings in `sub` |
| Local or remote Independent | `snakepit_sub_ind` and `sub` for the concrete `SubInd.Local` or `SubIndRemote` client |
| Both lifetimes on one BEAM | Both adapters share the same Sub packages. |
| Fixed-member pool | Add `snakepit_pool` to the chosen deployment. |

A remote-only controller can set `config :sub, native: :none`. The execution host still needs its agent and native helpers. Keep `snakebridge_observer`, `snakebridge_env` and `snakebridge_compiler` on the authoring side.

## End-to-end path of one generated call

1. The compiler checks the selected identifiers, arities, conversions and ownership rules, then emits the Elixir API and matching guest dispatch code.
2. `SnakeBridge.Runtime` lowers arguments, checks handles and supplies request, attempt and trace identifiers to the executor.
3. Snakepit checks authority and deadlines before dispatch. The outcome form returns a `Snakepit.Core.Outcome` with status `:rejected`, `:completed` or `:unknown`. The value form projects a usable result to `{:ok, value}` and failures to `{:error, %SnakeBridge.Error{}}`.
4. `SnakeBridge.next/2` advances a Python iterator by one request. `SnakeBridge.close_cursor/2` releases it. For the limits of this pull model, see [`foundations.md`](foundations.md).
