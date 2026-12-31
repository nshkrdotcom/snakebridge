# Multilingual generation

For a new linked library start with [onboarding](onboarding.md). For the lower-level contract consumer see [Direct](direct.md) and integration/contracts/generate.exs. The observer reads trusted Python declarations and Rust source. The compiler returns the API, export table and Rust dispatch source. The host builds that source in integration/contracts/guest. The broader recipe and batch APIs below have separate acceptance cases.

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

For Python, source reads top-level functions from one module with the standard AST library. Live imports require explicit `runtime_observation` approval and the bounded observer, which contains the import worker in a POSIX process group or a native Windows Job. Recorded evidence remains an explicit alternative on either host. Python defaults to `Client.Math.isqrt(ctx, [144], %{})`. A reviewed positional projection can yield `Client.Math.isqrt(ctx, 144)`. The default Guest requires a generated `snakebridge.python.exports/2` table from an authenticated release. It restricts reflective module routes. Generated receiver operations remain blocked until a reviewed receiver profile exists. Trusted dynamic receivers are a separate profile. This filter does not sandbox trusted Python code.

The Rust observer reports syntax for one module. The [recorded Cargo workflow](../native/README.md) adds resolution evidence to the plan. Use Cargo resolution and concrete compiler checks before claiming an export works. Keep generics behind explicit specializations and resource-heavy libraries behind reviewed facades. See the [binding design](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/20261219/generation.md) for release gates and deferred work.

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
snakebridge-guest from native/crates/guest. The generated EXPORTS
slices form its dispatch table. This build never starts a guest.

### Mix entry

With the observer project available, run
`mix snakebridge.bind libraries.json generated --tool-receipt /absolute/tools.json --command-output /absolute/fresh-command-evidence` or add `--full` with
a fresh destination. Example trusted build input follows.

    [
      {"language":"python","package":"math","runtime_observation":true,"module":"Client.Math"},
      {"language":"rust","package":"text_ops","source":"src/lib.rs","module":"Client.Text"}
    ]

Set executable per entry to a selected interpreter or built Rust observer
if not on PATH. Input paths resolve from the manifest. Alternatively supply
inventory instead of package and source to read recorded JSON on either
supported host. Live
observation executes trusted build tools. It never installs dependencies.
System.cmd here is a build-time launcher only. Runtime custody belongs to Sub.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.

## What to approve

Review `Surface.review(plan).libraries`. Copy the complete ordered `public_api` for each selected library into its manifest entry. Each row fixes the route, module, name, arity, argument convention, return and error forms. For a fixed Python signature choose `"arguments": "positional"` and set arity to one plus the argument count. Rust uses positional arguments. Changed discovery can require semantic review even when the public surface stays fixed. Unsupported projections and drift block emission. Check the reviewed plan ID again at emission.

Direct operations are scoped by language and origin. Only a trusted build caller may supply `equivalences` keyed by route. Each `OperationIR.Equivalence` pins an exact native binding and qualification record before assigning a common semantic family and interface. The reviewed qualification must cover conversions, effects, failure and ownership semantics. A different binding still needs independent deployment approval. The SDK never switches languages on failure.

See [D-35 through D-39](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/contract-ownership.md) for settlement, admission and composition.
