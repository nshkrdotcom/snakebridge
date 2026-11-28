# SnakeBridge

SnakeBridge owns guest-language semantics and binding compilation above Snakepit. It has no application callback, supervisor, session manager, ref manager or runtime discovery registry. Loading the app or compiling a generated module starts no guest.

## One invocation path

```elixir
context = SnakeBridge.Context.new(server, 1_000, scope)
outcome = SnakeBridge.call(context, "operator", "add", [20, 22], %{})
```

The same context keeps one absolute local deadline. A new operation does not silently refresh its budget. Controls and Python kwargs occupy different positions. `call`, `construct`, `get`, `method`, `attr`, `set_attr`, `release`, `next` and `close_cursor` lower to one versioned Python Operation and submit once through Snakepit. In this skeleton the production runtime refuses execution with `not_implemented`.

Generated wrappers have one v1 shape: `name(context, positional_list, literal_kwargs_map)`. The compiler derives that wrapper and its exact export from one plan. Rich typed observations preserve disjoint signature alternatives, unknown facts, provenance and language-owned extensions without inventing positional overloads.

`SnakeBridge.Compiler.plan` and `emit` are pure. `mix snakebridge.check` plans the trusted module selected by `snakebridge_manifest: MyApp.CheckedBindings` in the consumer Mix project; it launches no Python. The task may run ordinary Elixir compilation and does not certify a published generation. `publish/2` returns `:publication_unavailable`; the architecture requires immutable generations and stable reader selection before filesystem publication is enabled. No automatic custom Mix compiler is installed.

## Guest resources

The Python package under `priv/snakebridge/python` imports the single `snakepit_guest` SDK from Snakepit. It owns a bounded object table under exact route and scope identities. Result handles commit together only after validating the complete reply. Nested handles are preflighted before descriptor/hash effects. A live cursor has one owning scope; same-scope export reuses its token. Explicit release/close and failed-finalization obligations are visible.

The Python suite tests real guest semantics; the ExUnit suite specifies IR/planner/compiled-wrapper/owner contracts and remains unexecuted in this environment. Consult the accompanying architecture validation report before drawing stronger conclusions.
