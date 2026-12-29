# SnakeBridge compiler

Development builds emit the same operation identities across placements. Pair each generated client with the reviewed deployment inputs for its execution target. See [generation](../../examples/generate.exs).

This project turns recorded observations and an explicit selection into ordinary
Elixir source. It has no dependencies, application callback, runtime process,
filesystem operation, module-loading operation or Python execution path.

```elixir
{:ok, symbols} = SnakeBridge.Compiler.normalize(observation_map)
{:ok, plan} = SnakeBridge.Compiler.plan(symbols, selections)
{:ok, artifacts} = SnakeBridge.Compiler.emit(plan)
```

`artifacts` contains paths, source strings and exact export lists. A separate
build shell writes or compiles them. `verify_exports/2` compares the plan with
an export list supplied by that shell; it does not load modules itself.

`environment/1` separately validates recorded `snakebridge.environment/1`
evidence. `normalize/1` validates that evidence while returning symbols; the
build shell retains the evidence alongside its whole-input digest. Missing
evidence stays the explicit value `"unknown"`. This path performs no local
interpreter, ABI, file, distribution or runtime-version lookup.

## Observations

The ingress schema is `snakebridge.observation/2`. Each symbol records an exact
Python lookup identity (`[module | attribute_path]`) and explicit
`route: %{"module" => "package.submodule", "path" => ["Public", "member"]}`.
The import module is one exact string, including dots; the remaining path is
attribute traversal. Both forms must agree. Missing or conflicting routes are
rejected before generation. Each symbol also records callable kind,
provenance, raw documentation and either unknown signature shape or separate
signature alternatives. Each alternative has its own shape provenance,
annotations provenance, ordered parameters and return observation. Defaults are
missing, present but unknown, or an observed literal. A literal `nil` means
Python `None`; it is never inserted in place of an omitted argument.

Runtime observation, text-signature evidence, qualified stub evidence and
manually reviewed observations can use the same schema. This compiler does not
acquire or rank those sources. The first included observer acquires runtime
signatures only. It reports unknown shape honestly when extraction fails.
Overload alternatives supplied offline remain separate. No longest-overload
selection, default evaluation or type-driven synthetic call shape occurs.

Selection entries are maps with `:module`, `:name` and `:identity`. Names and
paths are bounded and collisions fail. Public lookup aliases remain distinct
from optional origin information. One plan owns generated names, target
descriptors, paths and exports.

## Generated API

Only explicitly pinned positional projections take individual values after the context.
Other module functions, constructors and class/static methods take `(context, args,
kwargs)`. Generated instance methods remain blocked until a typed receiver profile
binds the member to the owning domain. The trusted dynamic API supports explicit receivers.
Wrappers submit a semantic pair and input through the generated Runtime entry points. Emitting that source requires
neither the runtime nor Snakepit to be installed.

The uniform argument containers preserve Python's exact calling conventions.
The compiler retains signatures and types as evidence. Signature-specific
convenience functions remain a separate transformation that must derive from
the same plan; none are fabricated here.

## Verification

Run `mix test` from this project. The tests cover deterministic selection,
unknown versus empty shape, disjoint overloads, omission, receiver semantics,
collisions, invalid parameter order, literal source emission and export checks.
The composition integration fixture separately compiles generated source with
documentation enabled, reads the resulting BEAM binary's `Docs` chunk and
checks generated runtime calls.

See the [generated consumer](../../guides/contract_development.md) for the linked compiler and live qualification commands.

## Explicit selections

The contract consumer uses the ordinary Python inventory and Cargo dependency
graph. Explicit selections enter the same Surface review and emitter. A scoped
constructor with no inspectable signature needs a separate trusted declaration.
A missing symbol, contradictory signature or unsupported ownership policy blocks
the selected plan. Runtime callers cannot change these declarations.

## Linked discovery

Use the [linked manifest](../../examples/libraries.json) with [the CLI or build API](../../examples/README.md#discover-and-review-bindings). Observer.Linked acquires inputs into `DiscoveryIR`, LinkedFrontend lowers candidates into `SemanticIR` + `LoweringPlan` (`Schema` v2 with nominal `TypeDef` registries and the WIT return-position borrow ban), Surface reviews the selection and checks plan/export/binding invariants, and Static emits linked wrappers and guest tables. No dependency discovery runs during a call, and author-time tools (`trustfall_rustdoc`, `griffe`, `mypy`) never enter deployed runtime environments.

Python authoring requires the isolated observer environment. Griffe reads static evidence before approved runtime observation. The batched mypy probe checks eligible typed module functions. Missing imports fail the probe and Any cannot prove a result. Multiple overloads are conservatively excluded even when one call reveals a single type. Stubtest checks adjacent and selected typeshed stubs using the target interpreter with author tooling available. Use matching interpreter ABIs. Imports and builds require trusted environments.

Use an absolute interpreter via `executable` and optionally pin the exact `python_version`. The review records actual interpreter evidence. PATH selection alone establishes no expected environment. Startup checks the approved root, recorded defining modules and loaded native package extensions once per module. Built-in and frozen modules use the interpreter executable. Provision trusted wheels, transitive libraries and interpreter separately.

JSON admits at most 10,000 nodes including root and keys, depth 32 and a 1 MiB aggregate value budget. The encoded envelope imposes its own limits. Integer values must fit signed 64 bits. Declare parser routes under json_documents. Both that projection and the Rust text and byte parsers check integer tokens before rounding or duplicate-key collapse. The last duplicate wins. Integer -0 becomes zero. Decimal and exponent tokens must produce finite floats. Completed copied-result limit errors allow reuse. A lost response remains unknown and cannot be replayed.

Rust discovery invokes `cargo doc --no-deps --lib --message-format=json` under locked host-filtered Cargo metadata (Option B: host stable `>= 1.98` via `Command::env("RUSTC_BOOTSTRAP", "1")` with optional `--toolchain` override), queries `trustfall_rustdoc` (`VisibilityTracker` across all 4 namespaces, aliases, globs, expanded macros, `#[cfg]`, and `#[doc(hidden)]`), and joins `compiler-artifact` `.rmeta` paths to Cargo `PackageId`s for multi-version and cross-crate `pub use` resolution. Local package identity uses the workspace-relative path, name and version. A public route participates in operation identity. The defining item, package, features and compiler configuration participate in binding identity. An rmeta suffix is local artifact evidence only. A selected signature still has to compile against the actual crate via `cargo build --locked --release`.

The linked manifest exposes all supported candidates with `--full`, subject to exclusions. Review the set before use. Prefer a pinned selection for deployment. In preferred mode use `preferred` routes for a subset. The example’s Python Markdown rename and local Rust Markdown function preserve the separate rendering demonstration.

### Linked language support

| Family | Python | Rust |
|---|---|---|
| Scalar and copied | Checked numeric, boolean, text, bytes, JSON and unit | Concrete supported numeric, boolean, text, bytes, JSON and unit signatures |
| Structured | Declared lists, maps, tuples, options, records, enums, flags and variants with matching guest values | List and option codecs, supported tuple results, configuration records of optional positive u32/u64 fields, writer enum inputs. No general flags or variant emission. |
| Resources | Reviewed constructors, attributes and methods with scoped handles and named finalizers | Generated typed slots, shared or exclusive borrow, consume and owned results. Borrowed resource returns are excluded. |
| Specializations | Explicit keywords, omitted defaults, nullable values and bounded binary readers | Reviewed generic instantiations, verified standard traits, bounded readers and cursor writers |

Wire validation alone does not establish that a language can emit a call. Review the selected signature and compile the generated guest. The direct reflection fixture uses a separate ABI.
