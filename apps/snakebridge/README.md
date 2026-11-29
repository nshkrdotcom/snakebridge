# SnakeBridge composition

This application composes the independently usable runtime and offline compiler.
It supplies the Python guest profile, the ordinary dynamic API and explicit build
commands. Loading the application starts no processes. The host supervises
`Snakepit.Runtime` explicitly.

```elixir
target = Snakepit.worker("python", authority_id: "my-app")
{:ok, context} = SnakeBridge.context(target)
SnakeBridge.call(context, "math", "sqrt", [9])
```

`SnakeBridge.context/2` defaults to `Snakepit.Executor`. That module is supplied
by the Pit composition, which a source host includes separately. The runtime
component itself does not import worker, pool or gRPC implementations.
An unavailable executor is rejected when constructing the context. An optional
`node: selector` overrides the target's owner placement; omission preserves its
existing selector. This does not translate a node label into a guest address.
The initial Pit executor accepts only `:local`, including when its actual guest
is reached over the network, and explicitly rejects other owner placements.

`SnakeBridge.Guest.profile/1` constructs a command and Python import paths for
either source apps or the welded product. An external operator can run the same
`python -m snakebridge_channel` entry point. The profile starts nothing and
installs nothing. TLS is required unless the explicit local-test
`insecure_loopback: true` setting is chosen; token authentication is still
required. See the repository guides for the network and custody contracts.

## Explicit tools and verification

The [build tools guide](../../guides/build_tools.md) defines exact observation, selection, generation and integrity-check commands. Ordinary compilation only compiles already selected Elixir files. No Python environment is installed or inspected by a compiler hook.

Run `mix deps.get`, `mix compile --warnings-as-errors` and `mix test --warnings-as-errors` here. The [verification guide](../../guides/verification.md) separates native, Python, real network, Weld and downstream evidence. Loading this composition starts no Snakepit workers or Bridge background services.
