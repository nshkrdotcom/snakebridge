# Generate a direct call · architecture skeleton

The Python build entry is
`SnakeBridge.Compiler.Bindings.generate(:python, observation, selections, opts)`.
It retains the existing plan, Python guest and ABI 2. The Rust entry emits both sides from the same selected signatures. No runtime compiler or observer dependency.

For a dependency named `text_ops` exporting `pub fn normalize(value: String) -> String`, feed a resolved source module to the offline observer.

    snakebridge-rust-observer text_ops normalize < src/lib.rs > observation.json

In the trusted build step, decode the JSON and select a public Elixir name.

    {:ok, build} = SnakeBridge.Compiler.Bindings.generate(
      :rust, observation,
      [%{path: "text_ops::normalize", name: "normalize"}],
      module: "MyApp.Text"
    )

Stage build.elixir in the consumer's generated source tree and build.guest in a dedicated Rust module with the selected Cargo dependency. The build owner checks module/path collisions and pins target, crate identity, lockfile and features. The generated fn pointer makes Rust check the declared signature. The observer sees explicit free functions in one module. No Cargo discovery, macro expansion, cfg evaluation, traits, borrows, generics or automatic staging yet. A trusted build can also supply the observation directly.

The binding must authenticate the release and advertise these capabilities, with the actual interface fingerprint substituted.

    %{"capability_schema" => "snakepit.capabilities/1",
      "operations" => %{"snakebridge.rust/1" => true},
      "interfaces" => %{"snakebridge.rust/1" => build.interface}}

The guest adapter decodes Core.Value positional arguments into generated Value variants and calls dispatch(namespace, payload.interface, name, args). It owns limits, error mapping and correlated settlement. The generated module has no dependency on sockets, Sub or a NIF. Version 1 accepts owned String, bool and i64 only. Multiple functions share one interface per active Rust endpoint. The fingerprint covers the selected mapping and types. Approving the binary is separate.

    {:ok, opts} = Snakepit.Worker.Direct.pin(target, endpoint)
    {:ok, context} = SnakeBridge.Context.new(target, opts)
    MyApp.Text.normalize(context, "Example")

This sketch assumes an authenticated endpoint. The Rust transport host and wire adapter are pending. Switching local custody providers changes the host's startup and recovery policy. Recreate the pinned context after replacement. No generated function changes.
