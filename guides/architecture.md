# Architecture and independent roles

SnakeBridge owns Python and Rust semantics. The pure Surface planner turns inventory evidence into selected operations, coverage and review identity. The emitters pair a documented Elixir API with a Python export table or typed Rust dispatch. Snakepit owns neutral execution and resource authority. This dependency goes in one direction: Bridge Runtime → Pit Core. Pit does not import Bridge to decode a transport response, discover Python, or launch a language-specific script.

## Functional core and effect shells

`snakebridge_compiler` is a pure, dependency-free Mix project. Its input is recorded semantic data and explicit selections. Its output is a plan, source artifacts, or diagnostics. It performs no filesystem I/O, process management, time/random access, module loading, Python import, publication, or live runtime discovery. Tests and the build shell may compile its output; the compiler does not do so itself.

`SnakeBridge.Python` is the pure Python operation/value lowering inside the runtime project. The public runtime adds request identity, preserves context trace, validates references, and calls an injected executor. This effect boundary belongs to runtime because it is what a generated or dynamic caller uses. Splitting another Bridge Core project solely to give the lowering modules their own `mix.exs` would not create a smaller independent consumer closure. It would add a contract owner and coordination surface without eliminating a dependency.

The host supplies the executor explicitly. The facade verifies the prepared guest launch profile. The independent Env component owns environment resolution, explicit preparation plans and compatibility policy; Observer depends only on Env and the pure Compiler. It owns `SnakeBridge.Build` and the observer subprocess assets. No component installs Python or starts a worker on application load.

## Why no Bridge supervisor or scope manager

Runtime calls execute in the caller's process. The scope's local PID monitor and final dispatch authority belong to the endpoint. The Python object table lives in the guest. A Bridge registry or manager would duplicate one of those owners and create a recovery protocol between them.

For a pinned client the host starts the selected provider through SnakeBridge.Direct. A supplied pool context can use the same prepared operations and ready members. Named management is optional. Bridge never starts a second scheduler, catalog service or lifecycle manager.

## What reaches a client

| Selection | First-party applications |
|---|---|
| Generated library with injected executor | snakebridge_runtime and snakepit_core |
| Pinned facade before custody | Above plus snakebridge and snakepit |
| VM-bound guest | Facade plus `snakepit_sub`, `sub`, `sub_host`, `sub_agent`, `sub_ind_core`, and `sub_core` |
| Local Independent guest | Facade plus `snakepit_sub_ind`, `sub` (`SubInd.Local`), `sub_ind_core`, `sub_host`, `sub_agent`, and `sub_core` |
| Remote Independent guest | Facade plus `snakepit_sub_ind`, `sub` (`SubIndRemote`, `config :sub, native: false`), `sub_ind_core`, `sub_host`, `sub_agent`, and `sub_core` |
| Direct and local Independent | Facade plus `snakepit_sub`, `snakepit_sub_ind`, `sub`, and shared `core/*` |
| Scheduling | Add snakepit_pool explicitly |
| Offline observation and emission | snakebridge_observer, snakebridge_env and snakebridge_compiler outside the deployed closure |

The host provisions the selected guest, workload and approved target separately. [Detached consumer qualification](build_and_release.md#consumer-qualification) checks a selected runtime closure without paths into sibling checkouts. This source or release check does not establish signed registry installation. The [live consumer](contract_development.md) covers pinned and pooled execution. The future standalone Snakepit gRPC extension is not required by these consumers.

## From selection to settlement

The compiler checks generated names, arities and binding identity for a reviewed operation. The native and Python lowerings retain their own type and failure semantics. The linked client verifies the selected target, submits through the supplied executor and projects a single checked outcome into a tagged result. The corresponding outcome function exposes the complete settlement. Choose one entry point per attempt. Repeating a call to recover metadata could repeat a foreign effect.

Snakepit owns the trace, budget, resource authority, frame encoding and settlement. Bridge owns exported operations and language conversions. A binding or deployment mismatch must prevent invocation. Publication requires authority over the actual scope and incarnation. Restarting the controller never recreates a live resource.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.
