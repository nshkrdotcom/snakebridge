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

See the [generated consumer](../../guides/contract_development.md) for the linked unary compiler and live qualification commands.

## Explicit unary contracts

`SnakeBridge.Observer.Linked.python/3` runs selected imports through the bounded
observer. It records each callable route, declared input/output, source digest
and `observed` or `unavailable` signature status. A proven arity mismatch always
fails. An unavailable signature requires explicit
`accept_unavailable: [export_name]` supplied by the reviewing build. This is a
review assertion, not fabricated introspection. The compiler checks the evidence
against the exact selected row; no symbol receives an implicit exemption.

The linked Rust projection supports its declared owned unary types and
the fallible outputs `Result<i64,String>` and `Result<Vec<u8>,String>`. It preserves the actual `Err` text as a completed foreign
error. Other Result shapes, pointers, nested types and borrowed ABIs remain
unsupported. Resource policies are copy, retain or borrow; one export cannot
combine handle input and handle output. Qualified Rust paths own source
evidence, and public leaf export collisions fail.

## Linked discovery

Use the [linked manifest](../../examples/libraries.json) with [the CLI or build API](../../examples/README.md#discover-and-review-bindings). Observer.Linked acquires inputs. LinkedFrontend classifies every candidate and builds OperationIR. Surface reviews the selection, checks a supplied plan ID and checks the emitter’s exported functions, interfaces and binding IDs. Static emits linked wrappers and guest tables. No dependency discovery runs during a call.

Python observes public module members in the selected interpreter. The linked profile requires a synchronous module function with one positional input and no other required arguments. Primitive annotations provide types. A colocated stub can narrow an untyped live signature using ordered per-module alternatives. A type policy can cover an unannotated function. Neither can add a callable. JSON conversion bounds structure to depth 32 and 9,999 nodes, with a 1 MiB string budget and the ordinary transport limits.

Rust resolves direct dependency names and source evidence through locked Cargo metadata. Specify public namespaces such as `flate2::read`. From the Cargo library root the observer follows ordinary public modules and direct named `pub use crate::...` declarations, including groups. It records public functions and inherent methods, hashes each traversed file and lists imports without matching declarations under `resolution[].unprojected_imports`. Macro expansion, glob imports, aliases, chained re-exports, custom paths and conditional visibility are outside this traversal. Explicit conversion policies specialize deserialization to the crate’s Value, drain compatible readers, or convert image formats to MIME strings. A selected signature still has to compile against the actual crate. Unsupported signatures remain in the review.

The linked manifest exposes all supported candidates with `--full`, subject to exclusions. Review the set before use. Prefer a pinned selection for deployment. In preferred mode use `preferred` routes for a subset. The example’s Python Markdown rename and local Rust Markdown function preserve the separate rendering demonstration.
