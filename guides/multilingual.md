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
      "interfaces" => %{"snakebridge.rust/1" => %{build.interface => true}}}

The guest adapter decodes Core.Value positional arguments into generated Value variants and calls dispatch(namespace, payload.interface, name, args). It owns limits, error mapping and correlated settlement. The generated module has no dependency on sockets, Sub or a NIF. Version 1 accepts owned String, bool and i64 only. An endpoint can advertise several independently generated interfaces. The fingerprint covers the selected mapping and types. Approving the binary is separate.

    {:ok, opts} = Snakepit.Worker.Direct.pin(target, endpoint)
    {:ok, context} = SnakeBridge.Context.new(target, opts)
    MyApp.Text.normalize(context, "Example")

This sketch assumes an authenticated endpoint. The Rust transport host and wire adapter are pending. Switching local custody providers changes the host's startup and recovery policy. Recreate the pinned context after replacement. No generated function changes.

## Independent direct clients

Include apps/snakebridge_lite. Add snakepit_sub for local launches, snakepit_grpc for gRPC and snakebridge_channel to bundle the Python guest.
Pass an existing DynamicSupervisor PID. Repeat connect for any number of
clients with independent IDs. Generated functions always take the context.

    {:ok, a} = SnakeBridge.Lite.connect(supervisor, :python,
      custody: :attached, id: "existing", binding_options: grpc_options)
    {:ok, b} = SnakeBridge.Lite.connect(supervisor, :rust, executable: absolute_path)
    MyApp.Text.normalize(b.context, "Example")
    SnakeBridge.Lite.stop(b)

The second call illustrates the planned API. Managed Sub startup currently
returns a deferred error. The default Rust transport is :socket, Python
uses :grpc. Select :stdio or :cli explicitly. :port requires :port_owner.
:nif requires Rust and :embedded. A pool supplies a different context and
owns instance selection. Never pass a direct stop handle to the pool.

## Batch generation with docs

    libraries = [
      %{language: :python, module: "Client.Math", observation: python_inventory},
      %{language: :rust, module: "Client.Text", observation: rust_inventory}
    ]
    SnakeBridge.Build.libraries(libraries, "generated")
    SnakeBridge.Build.libraries(libraries, "generated_full", :full)

Supply observations as decoded JSON. Run the Python observer with --module
and optionally --surface full or repeated --symbol. Run the Rust observer
with a dependency name and module source on stdin. Omitting function names
selects public free functions. Override automatic selection per library with
preferred: [selection] using the corresponding compiler's selection shape.
The full mode covers the supplied inventory only. Acquire full observations
first. A single-module scan cannot establish package coverage. Split large
inventories by module and supply distinct Elixir namespaces.

Include generated/lib in the consumer's elixirc_paths. Add ExDoc as a dev
dependency and run mix docs in that consumer. Keep the full and preferred
trees separate. Review inventory.json for omissions, failures and file
digests. Register generated/native modules in the consumer guest using
snakebridge-guest from native/rust/crates/guest. The generated EXPORT
constants form its dispatch table. This build never starts a guest.

### Mix entry

With the observer project available, run
`mix snakebridge.bind libraries.json generated` or add `--full` with
a fresh destination. Example trusted build input follows.

    [
      {"language":"python","package":"math","module":"Client.Math"},
      {"language":"rust","package":"text_ops","source":"src/lib.rs","module":"Client.Text"}
    ]

Set executable per entry to a selected interpreter or built Rust observer
if not on PATH. Input paths resolve from the manifest. Alternatively supply
inventory instead of package and source to read recorded JSON, including
on Windows where the current isolated Python observer cannot run. Live
observation executes trusted build tools. It never installs dependencies.
System.cmd here is a build-time launcher only. Runtime custody belongs to Sub.
