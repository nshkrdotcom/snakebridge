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

## Explicit unary contracts

`SnakeBridge.Observer.Linked.python/3` runs selected imports through the bounded
observer. It records each callable route, declared input/output, source digest
and `observed` or `unavailable` signature status. A proven arity mismatch always
fails. An unavailable signature requires explicit
`accept_unavailable: [export_name]` supplied by the reviewing build. This is a
review assertion, not fabricated introspection. The compiler checks the evidence
against the exact selected row; no symbol receives an implicit exemption.

The explicit Rust fixture projection supports its declared owned unary types and
the fallible outputs `Result<i64,String>` and `Result<Vec<u8>,String>`. It preserves the actual `Err` text as a completed foreign
error. Other Result shapes, pointers, nested types and borrowed ABIs remain
unsupported. Resource policies are copy, retain or borrow; one export cannot
combine handle input and handle output. Qualified Rust paths own source
evidence, and public leaf export collisions fail.

## Linked discovery

Use the [linked manifest](../../examples/libraries.json) with [the CLI or build API](../../examples/README.md#discover-and-review-bindings). Observer.Linked acquires inputs. LinkedFrontend classifies every candidate and builds OperationIR. Surface reviews the selection, checks a supplied plan ID and checks the emitter’s exported functions, interfaces and binding IDs. Static emits linked wrappers and guest tables. No dependency discovery runs during a call.

Python observes public module members in the selected interpreter. Linked calls require a synchronous module function with one required positional input. Primitive live types, strings and matching stub alternatives reconcile separately for each position. Public pins use an ordered `arities` list. Reviewed optional keywords generate a second arity with a binary-key map or list of pairs. Unknown defaults may be omitted. Contradictions block projection. The compression and image policies select observed call shapes. A byte hint alone cannot authorize opaque byte expansion.

Use an absolute interpreter via `executable` and optionally pin the exact `python_version`. The review records actual interpreter evidence. PATH selection alone establishes no expected environment. Startup checks the approved root, recorded defining modules and loaded native package extensions once per module. Built-in and frozen modules use the interpreter executable. Imports already run before these checks. Provision trusted wheels, transitive libraries and interpreter separately.

JSON admits at most 10,000 nodes including root and keys, depth 32 and a 1 MiB aggregate value budget. The encoded envelope imposes its own limits. Integer values must fit signed 64 bits. Select the deserialize_json conversion for a Python bytes-to-JSON parser. Both that projection and the Rust text and byte parsers check integer tokens before rounding or duplicate-key collapse. The last duplicate wins. Integer -0 becomes zero. Decimal and exponent tokens must produce finite floats. Completed copied-result limit errors allow reuse. A lost response remains unknown and cannot be replayed.

Rust resolves direct dependency names and source evidence through host-filtered locked Cargo metadata. Specify public namespaces such as `flate2::read`. From the Cargo library root the observer follows ordinary public modules and direct named `pub use crate::...` declarations, including groups. It records public functions and inherent methods, hashes each traversed file and lists imports without matching declarations under `resolution[].unresolved`. For a named re-export only, opposite feature guards on public and private declarations of the same external module prove both branches load the same source. Macro expansion, glob imports, aliases, chained re-exports, custom paths and other conditional visibility remain outside this traversal. The Rust `json` policy matches the generic binder to the borrowed input or Result and its Serialize or Deserialize bound. Each parser has a normalized text projection and a structured `#value` projection with its own operation and binding. Serializers accept the same JSON domain and return text or bytes. Other policies drain compatible readers or project image formats and BMP dimensions. A selected signature still has to compile against the actual crate. Ambiguous declarations block only their route. Inspect the inventory for owner specializations and cfg predicates. Unsupported signatures remain in the review.

The linked manifest exposes all supported candidates with `--full`, subject to exclusions. Review the set before use. Prefer a pinned selection for deployment. In preferred mode use `preferred` routes for a subset. The example’s Python Markdown rename and local Rust Markdown function preserve the separate rendering demonstration.
