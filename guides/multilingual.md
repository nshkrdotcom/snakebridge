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

Stage build.elixir in the consumer's generated source tree and build.guest in a dedicated Rust module with the selected Cargo dependency. The build owner checks module/path collisions and pins target, crate identity, lockfile and features. The generated fn pointer makes Rust check the declared signature. The observer sees explicit free functions in one module. The optional recorded Cargo graph selects one library. Macro expansion, cfg evaluation, traits, borrows, generics and automatic staging remain deferred. A trusted build can also supply the observation directly.

The binding authenticates the release and advertises the Rust operation namespace. Peer capability advertisements confer no execution permission; the host `admission_policy` supplies trusted `Snakepit.Core.Admission.Evidence` (an independently verified pair-to-binding map shaped like `build.bindings`) and a `Grant` for the selected binding, request, authority and deployment.

    %{"capability_schema" => "snakepit.capabilities/1",
      "operations" => %{"snakebridge.rust/1" => true}}

The guest adapter decodes Core.Value positional arguments into generated Value variants and calls `invoke(generated::EXPORTS, call)` with `operation_id` and `interface_id`. It owns limits and error mapping and provides a correlated receipt. Snakepit settles the attempt. The generated module has no dependency on sockets, Sub or a NIF. Version 1 accepts owned String, bool and i64 only. Adding an unrelated sibling export or renaming an Elixir wrapper leaves existing `operation_id` and `interface_id` contracts unchanged while producing a new `build.generation_id`. Approving the binary deployment is separate.

    {:ok, opts} = Snakepit.Worker.Direct.pin(target, endpoint)
    {:ok, context} = SnakeBridge.Context.new(target, opts)
    MyApp.Text.normalize(context, "Example")

This sketch assumes an authenticated endpoint. The Rust transport host and wire adapter are pending. Switching local custody providers changes the host's startup and recovery policy. Recreate the pinned context after replacement. No generated function changes.

## Independent direct clients

Include apps/snakebridge_lite. Add snakepit_sub for local launches, snakepit_grpc for gRPC and snakebridge_channel to bundle the Python guest.
Pass an existing DynamicSupervisor PID. Repeat connect for any number of
clients with independent IDs. Generated functions always take the context.

    {:ok, a} = SnakeBridge.Lite.connect(supervisor, :python,
      custody: :attached, id: "existing", catalog: python_catalog, admission_policy: policy, binding_options: grpc_options)
    {:ok, b} = SnakeBridge.Lite.connect(supervisor, :rust, executable: absolute_path, catalog: rust_catalog, admission_policy: policy)
    MyApp.Text.normalize(b.context, "Example")
    SnakeBridge.Lite.stop(b)

The second call illustrates the planned API. Managed Sub startup currently
returns a deferred error. The default Rust transport is :socket, Python
uses :grpc. Select :stdio or :cli explicitly. :port requires :port_owner.
:nif requires Rust and :embedded. A pool supplies a different context and
owns instance selection. Never pass a direct stop handle to the pool.

## Review before emission

    mix snakebridge.bind libraries.json --plan
    mix snakebridge.bind libraries.json generated --expect-plan REVIEW_ID

Use the same --full choice on both commands. Substitute the returned id. A mismatch blocks writing. The single-command form below is for preparing an initial candidate tree. Pin the review for repeat builds. Release approval independently checks the built guest and environment.

    [
      {"language":"python","module":"Client.Math","inventory":"math.json",
       "preferred":[["math","isqrt"]]},
      {"language":"rust","module":"Client.Text","inventory":"text.json",
       "preferred":["text_ops::normalize"]}
    ]

Surface.plan/2 returns coverage, selection reasons, blockers, operation contracts and evidence references. Each library may exclude exact routes. Unknown or contradictory rules fail. Empty preferred input never widens. The starter budgets are 64 preferred or 1,024 full exports per library. Split a large inventory into explicit scopes. A full plan accounts for every supplied candidate including unsupported shapes. Narrow or correct a blocked plan before emission.

For Python, source reads top-level functions from one module with the standard AST library. Live imports require explicit runtime_observation approval and the POSIX launcher. Use recorded evidence on Windows until live containment qualifies. Python defaults to `Client.Math.isqrt(ctx, [144], %{})`. A reviewed positional projection can yield `Client.Math.isqrt(ctx, 144)`. The default Guest requires a generated `snakebridge.python.exports/2` table from an authenticated release. It restricts reflective module routes. Receiver operations require the separate scoped profile and are denied under this table. This filter does not sandbox trusted Python code.

The Rust observer reports syntax for one module. The [recorded Cargo workflow](../native/rust/README.md) adds resolution evidence to the plan. Use Cargo resolution and concrete compiler checks before claiming an export works. Keep generics behind explicit specializations and resource-heavy libraries behind reviewed facades. See the [binding design](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/20261219/generation.md) for release gates and deferred work.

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
preferred: [route] using Python identity lists or Rust path strings.
The full mode covers the supplied inventory only. Acquire full observations
first. A single-module scan cannot establish package coverage. Split large
inventories by module and supply distinct Elixir namespaces.

Include generated/lib in the consumer's elixirc_paths. Add ExDoc as a dev
dependency and run mix docs in that consumer. Keep the full and preferred
trees separate. Review inventory.json for omissions, failures and file
digests. Register generated/native modules in the consumer guest using
snakebridge-guest from native/rust/crates/guest. The generated EXPORTS
slices form its dispatch table. This build never starts a guest.

### Mix entry

With the observer project available, run
`mix snakebridge.bind libraries.json generated` or add `--full` with
a fresh destination. Example trusted build input follows.

    [
      {"language":"python","package":"math","runtime_observation":true,"module":"Client.Math"},
      {"language":"rust","package":"text_ops","source":"src/lib.rs","module":"Client.Text"}
    ]

Set executable per entry to a selected interpreter or built Rust observer
if not on PATH. Input paths resolve from the manifest. Alternatively supply
inventory instead of package and source to read recorded JSON, including
on Windows where the current isolated Python observer cannot run. Live
observation executes trusted build tools. It never installs dependencies.
System.cmd here is a build-time launcher only. Runtime custody belongs to Sub.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.

## What to approve

Review `Surface.review(plan).libraries`. Copy the complete ordered `public_api` for each selected library into its manifest entry. Each row fixes the route, module, name, arity, argument convention, return and error forms. For a fixed Python signature choose `"arguments": "positional"` and set arity to one plus the argument count. Rust uses positional arguments. Changed discovery can require semantic review even when the public surface stays fixed. Unsupported projections and drift block emission. Check the reviewed plan ID again at emission.

Direct operations are scoped by language and origin. Only a trusted build caller may supply `equivalences` keyed by route. Each `OperationIR.Equivalence` pins an exact native binding and qualification record before assigning a common semantic family and interface. The reviewed qualification must cover conversions, effects, failure and ownership semantics. A different binding still needs independent deployment approval. The SDK never switches languages on failure.

See [D-35 through D-39](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/contract-ownership.md) for settlement, admission and composition.
