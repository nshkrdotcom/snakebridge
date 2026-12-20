# Architecture and independent roles

SnakeBridge owns Python and Rust semantics. The pure Surface planner turns inventory evidence into selected operations, coverage and review identity. The emitters pair a documented Elixir API with a Python export table or typed Rust dispatch. Snakepit owns neutral execution and resource authority. This dependency goes in one direction: Bridge Runtime → Pit Core. Pit does not import Bridge to decode a transport response, discover Python, or launch a language-specific script.

## Functional core and effect shells

`snakebridge_compiler` is a pure, dependency-free Mix project. Its input is recorded semantic data and explicit selections. Its output is a plan, source artifacts, or diagnostics. It performs no filesystem I/O, process management, time/random access, module loading, Python import, publication, or live runtime discovery. Tests and the build shell may compile its output; the compiler does not do so itself.

`SnakeBridge.Python` is the pure Python operation/value lowering inside the runtime project. The public runtime adds request identity, preserves context trace, validates references, and calls an injected executor. This effect boundary belongs to runtime because it is what a generated or dynamic caller uses. Splitting another Bridge Core project solely to give the lowering modules their own `mix.exs` would not create a smaller independent consumer closure. It would add a contract owner and coordination surface without eliminating a dependency.

The composition project supplies the default executor and guest launch profile. The independent Env component owns environment resolution, explicit preparation plans and compatibility policy; Observer depends only on Env and the pure Compiler. It owns `SnakeBridge.Build` and the observer subprocess assets. No component installs Python or starts a worker on application load.

## Why no Bridge supervisor or scope manager

Runtime calls execute in the caller's process. The scope's local PID monitor and final dispatch authority belong to the endpoint. The Python object table lives in the guest. A Bridge registry or manager would duplicate one of those owners and create a recovery protocol between them.

A host application supervises `Snakepit.Runtime`; that composition owns endpoints and optional pools. Bridge supplies the Python profile used by an owned endpoint or external service manager. This arrangement is unchanged when both products are welded. No Bridge application callback secretly starts a second Snakepit runtime.

## Source/deployment relationship

| Consumer | Native closure | State/process requirement |
|---|---|---|
| Offline plan/emission | Compiler only | None |
| Environment resolution/preparation planning | Env only | Explicit effect boundary |
| Explicit acquisition/build | Observer + Env + Compiler | Bounded Python observer only if acquiring |
| Dynamic/generated caller with another executor | Runtime + Pit Core + consumer executor | Whatever that executor explicitly owns |
| Initial Python host | Bridge composition + Pit composition | One host runtime; explicit endpoints/pools |
| External Python service | Bridge Python assets + grpcio/protobuf | One Python process/session authority; no BEAM required beside it |
| Initial Hex consumer | Welded Bridge + welded Pit | Full product code/assets installed; workers still explicitly supervised |

The published compiler-only closure remains larger than its source closure because the initial release intentionally has two artifacts. This cost is stated openly. A future compiler-only or caller-only product can be projected from an existing tested source closure; it does not need an architectural extraction first.

## Cross-repository contracts

The compiler emits semantic Runtime calls and separate authority metadata without importing Runtime. A single binding plan owns generated paths, names, arities and expected exports. The Python operation descriptor belongs to Bridge and carries ABI 2 plus the immutable generation identity for generated calls. Structural semantics are fixed; compatibility policy is resolved by the host rather than baking an observed interpreter into a wrapper. Runtime lowers it to a Core Operation with namespace `snakebridge.python/2`; Python positional/keyword/receiver semantics stay in its payload.

Core owns target, trace, budget, scope, handle, value and outcome meaning. The gRPC component owns transport envelopes and schema. Bridge's Python bindings implement that schema; generated or authored language bindings are projections, not competing schema owners. Resource references are checked at the caller, endpoint and guest against the authority each side can establish.

Sources: `0220_mix_composition_and_rebuild_spec.md`; `snake20261127.zip::snakepit_bridge_slop_report/snakebridge/03-compiler-generation.md`; `snake20261127.zip::snakepit_bridge_slop_report/snakebridge/04-runtime-lifecycle.md`; `snake20261127.zip::snakepit_bridge_slop_report/0006_why_decompose.md`.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.
