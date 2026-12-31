# Offline binding compiler

The compiler's public pipeline is `normalize → plan → emit`, with `verify_exports` comparing the plan against supplied observations. All four are pure functions. File decoding, Python observation, BEAM compilation and publication live outside this Mix project.

## The semantic model

| Concern | Required distinction in the model |
|---|---|
| Lookup identity | Public module/path versus the object's origin or alias |
| Availability | Observed, qualified stub-only, missing/failed observation |
| Callable kind | Function, class construction, bound instance method, class/static method, attribute |
| Shape | Unknown signature versus a known empty parameter list |
| Alternatives | Separate overloads; never synthesize one impossible combined signature |
| Parameter binding | Positional-only, positional/keyword, variadic, keyword-only, variadic keyword |
| Defaults | Missing, present-but-unknown, or recorded literal; literal `nil` is distinct |
| Types | Unknown/scalars, sequences, maps, unions, callables, opaque/Python identities |
| Evidence | Separate shape and annotation provenance; raw documentation and symbol provenance |
| Effects/resources/activity | Recorded facts or explicit unknown; no fabricated purity or resource precision |
| Plan | Exact selected modules, names, paths, descriptors, arities and exports |

These structs and bounded validation rules are in `snakebridge_compiler`. The language-specific observer must describe the callable **after actual descriptor binding**. It must not drop a parameter by spelling, treat `None` as missing, replace unknown shape with arity zero, or reduce class calling to `__init__` alone.

A single Plan owns output naming, collision detection and export verification. Emitted documentation is a properly escaped literal. Consumer tests enable documentation during compilation and inspect the actual `Docs` chunk in the BEAM binary returned by the compiler. They also compare compiled exports and invoke the generated functions; inspecting source text alone does not establish that documentation survived compilation.

## Explicit selection

Observation does not imply selection. A user supplies the exact public symbols and desired Elixir names. Duplicate identities, invalid names, duplicate exports and output-path collisions are errors. Imported aliases retain the actual public Python lookup route. Observations carry exact `route.module` and `route.path` fields, and the canonical identity is `[module | path]`. A dotted import module remains one string. Missing or conflicting routes fail normalization; origin metadata cannot change what a generated call imports.

The base generated ABI preserves all positional/keyword information. Functions and static/class/constructor operations default to `/3`. Only an approved positional projection over a single fixed required signature takes a context followed by each value. Generated receivers are deferred. Only the trusted dynamic profile currently accepts a live receiver. The compiler does not load the runtime to decide what to emit, does not scan Elixir source for accidental call-site coverage, and does not execute recorded defaults.

## Observation is a separate effect

The explicit observer imports only selected modules/paths in a bounded subprocess. It preserves raw documentation, `None`, runtime descriptor binding and unknown signatures. It does not install dependencies, mutate process-wide integer limits, evaluate forward annotations, or stringify arbitrary opaque defaults as stable metadata.

Observed Python/ABI/module evidence and any supplied environment identity belong to the observation record and generation manifest. Unknown evidence remains unknown. A build fingerprint is evidence about recorded inputs; it is not a claim that every transitive package or behavior was fully proven equivalent. The deployment owns its Python environment/lock/container and must select a compatible guest. Stub acquisition, full native-signature fallback and broader library discovery remain explicit observation tools, not hidden `mix compile` work.

The included observer uses POSIX process groups or a native Windows Job and bounds combined output. The result channel is isolated from Python and native writes during imports. This is build-time inspection, not a sandbox for malicious imported code.

## Immutable generation instead of mutable publication machinery

The build shell writes only a new destination. Source files are immutable and a content manifest is committed last. A failed writer removes its own private stage; it cannot replace the generation already selected by a consumer. The complete nonempty stage is published by same-parent directory rename. Verification checks the exact file set, paths and hashes and rejects symlinks/special files. A build chooses one verified directory as ordinary `elixirc_paths`.

This removes the need for a mutable “current generation” pointer, cross-VM writer lock, stale-lock recovery, automatic stale-file deletion, or compiler hooks that publish while compiling. Concurrent writers to one destination yield one complete generation and a typed destination-exists result for the loser. Separate builds can pin different complete generations. Changing the selected generation is an explicit build configuration operation. Filesystem power-loss damage is detected by verification; the manifest is not a claim of transactional durability beyond the filesystem contract.

The command examples and serialized input format are in [the explicit tools guide](build_tools.md). Python is absent from the ordinary compilation path.


## Selected ABI, availability and identity

The planner accepts options explicitly; required missing or failed observations are rejected. Optional missing symbols can be omitted under `missing_policy: :omit`; stub-only symbols require `stub_only_policy: :allow_unverified`. Unknown shapes are never fabricated. The normalized failure record carries identity with no callable kind. Full stub acquisition, documentation fallback and diagnostic-stub emission remain buildout of this boundary.

The Python authority definition and direct reflection use native ABI 2. Generated calls contain a semantic reference and bounded input. Generated modules expose `__snakebridge_abi__/0` and `__snakebridge_generation__/0`. Each generated operation carries its own `operation_id` and callable `interface_id`, independent of Elixir wrapper spelling, sibling exports and `generation_id`. Plan identity is calculated before source emission, with source integrity hashes recorded separately. Reserve framework module namespaces and explicitly supplied host/generated module inventories. Compiler receives those inventories as data; it never loads host modules to discover them. Environment observation evidence remains in the manifest and review digest. Per-operation interface identities exclude documentation and acquisition metadata. Host admission policy decides which deployments and authorities are permitted to execute each operation contract.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.

## Linked conversion limits

Rust resources match the public owner path or its observed canonical path with matching generic arguments. Adding a module to a path does not establish a re-export. The evidence covers the observed inventory. It does not establish identity across arbitrary Cargo package aliases. Recursive codecs support selected combinations of value types. Nested options and lifetime-dependent returned borrows are refused.

Python dynamic copies have a per-value budget of 10,000 nodes, depth 32 and 1 MiB in each direction. Each key counts as a node. Strings and keys cost their UTF-8 length, binary values cost their byte length, numbers cost eight bytes, booleans one and null zero. The frame limit applies separately. Arbitrary objects require an approved resource binding.

When optional positionals and keyword options overlap at the same arity, a dynamic or JSON positional argument can itself be a map or list. Pass that data directly. To supply options instead at that position, use `{:options, %{"key" => value}}`. After all positional arguments, the final options argument remains a map or keyword list. Rust method `arg_types` must describe exactly the non-receiver arguments. The observed method supplies the receiver.
