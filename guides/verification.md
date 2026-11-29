# Verification and implementation status

## What exists

The source includes a pure offline compiler, real generated-source emission, an explicit observation/build shell, a runtime with injected execution, the actual Python semantic guest and a gRPC channel/server. The initial operations and resource rules are implemented sufficiently to make their architecture executable. The code does not return fake successes for missing network, lifecycle or compiler work.

**Erlang/Elixir/Mix compilation and real product qualification remain unverified.** Those executables are absent here. Python grpcio/protobuf and protoc are also absent. The two repository ZIPs are source skeletons; no generated Weld product or passing downstream result is represented by them.

## Observed Python evidence

The final `scripts/check_python.sh` run executed:

| Suite | Result | Scope of evidence |
|---|---|---|
| Semantic guest | 13 passed | Real object table, None/omission, nested handle preflight, staged export rollback, exact cleanup, cursor exhaustion and trace preservation. |
| Wire and lease | 9 passed | Tagged values/frame bounds, duplicate/deep JSON rejection, session expiry, renew versus execution and cleanup quarantine. |
| Observer | 6 passed | Runtime signature/doc evidence, environment evidence, import timeout/output bounds and honest unknown file identity. |
| Actual Python gRPC | 2 skipped | Missing grpcio/protobuf; no network result. |

That is **28 passing tests and 2 explicit skips**. The script's final toolchain gate exits **2 / blocked**, so the full qualification command is not a pass. The semantic tests execute Python directly; wire/lease tests exercise the actual codec/lease classes but do not traverse a gRPC connection.

## Native and composed specifications

| Gate | Included executable specification | Status |
|---|---|---|
| Runtime leaf | Context/executor validation, argument lowering, trace identity, scope fences and outcomes | Unrun. |
| Compiler leaf | Unknown/empty shape, separate overloads, defaults, binding, naming/collisions, literal emission and exports | Unrun. |
| Composition | Immutable generation and manifest verification, public dynamic/generated API | Unrun. |
| Offline downstream compiler | Compile generated source to BEAM and inspect real Docs chunks | Unrun. |
| Local gRPC | Actual public generated call, direct endpoints, independent pools, scope survival, connection loss and stale incarnation | Unrun. |
| Remote TLS | Same public binding against separately operated authenticated guest | Unrun. |
| Owned Systemd | Actual launch/readiness/call/retirement and absence proof | Unrun. |
| Schema equivalence | Real protoc output, authored DSL/stub comparison and cross-language bytes | Unrun. |
| Source/Weld/consumer | Native source, real flat projections, detached path and exact signed-Hex coexistence | Unrun. |

The fixture includes a deterministic dispatch barrier for a true post-dispatch loss. A separate replacement test accepts rejection or uncertainty after the old guest has stopped, because lease renewal can detect the failure before the next dispatch. It still requires the new incarnation to reject stale resources. Tests do not impose an outcome stronger than the available evidence.

## Honest implementation limits

The included observer acquires selected runtime signatures and docs; automatic stub acquisition and exhaustive package discovery are absent. The compiler accepts richer supplied evidence, including distinct alternatives, without claiming to have observed it. Generation integrity verifies recorded inputs, not a future environment's behavioral equivalence.

The initial runtime omits callbacks, push streaming, automatic Enumerable lifetime, same-incarnation resume, durable jobs, native/NIF execution and zero-copy transfers. There is no Python environment installer or implicit compile hook. Those are deliberate capability choices described in the architecture, not hidden placeholders.

`integration/runtime` and [build and release](build_and_release.md) define the exact profile and consumer commands. A missing prerequisite is a blocked gate. Static source review, Python parsing and shell syntax checks cannot establish native compilation, live protocol compatibility or successful Weld mode propagation.
