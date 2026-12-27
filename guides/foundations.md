# Foundation contracts and current profiles

The coordinated [architecture docset](https://github.com/nshkrdotcom/docs/tree/main/snake-v2-architecture) records the design contracts. This guide distinguishes implemented contracts from design declarations. Use the [linked consumer](contract_development.md) and [verification guide](verification.md) for qualification; a source fixture alone is not an executed result.

## Two compiler profiles

General/Surface and Static/Linked serve different reviewed surfaces. Both remain supported source owners.

| Area | Implemented contract | Intentional boundary |
|---|---|---|
| General compiler | `Compiler.OperationIR`, Inventory projections and opaque `Surface.plan` / `review` / `emit` snapshots; the emitter uses the selected lowering records | Full semantic discovery, arbitrary specializations and richer callable lowering remain unimplemented |
| General Python | Explicit import module plus attribute path; bounded positional and ordered keyword data; trusted export table for referenced calls | Generated receivers are blocked until reviewed receiver authority exists; trusted dynamic receiver calls are separate |
| General Rust | Owned `String`, `bool` and `i64` arguments/results through the paired SDK and generated dispatch | Borrowed ABIs, native resources and rich declaration execution are not supplied by this profile |
| Static/Linked | Reviewed named Python and Rust calls with bounded optional Python keywords, copied values, retained buffers and handle-based input; exact portable release and local/remote binding | Only the three existing ownership modes are supported; Rust handle input still supplies an owned `Vec<u8>` |
| Identity | Separate operation, interface and native binding identities; public API, documentation, generation and artifact identities remain distinct | Recorded origin is evidence, not publisher authentication or deployment permission |
| Integration review | `Compiler.Integration.semantic_diff/2` compares reviewed operations, public names, unresolved imports, evidence, docs and build resolution | Recipe execution, artifact fetching, signing and registry publication are not implemented |

General `Surface.plan` owns validated per-language lowering records. `Surface.review` exposes coverage, selections, blockers and public API. Emit from the original snapshot with its reviewed ID; emission does not repeat discovery or selection. Explicit-selection Python and Rust conveniences use the same operation IR. Static generation separately enforces its unary evidence, type and ownership restrictions. A broader General declaration never silently expands Static dispatch.

Foreign syntax remains frontend-specific. Missing or conflicting Python module/path evidence blocks generation rather than prompting runtime import guesses. Unresolved library origin is for local development only. Review semantic and public API changes separately from artifact and documentation changes.

## Admission and settlement

Generated calls carry a semantic operation/interface pair and bounded input. The executing authority resolves the installed catalog, lowers that input into the approved native operation and checks exact-request permission. The guest verifies its selected dispatch table. A generated binding table describes what the client expects; production approval also needs independently verified deployment evidence.

Public direct reflection cannot supply reviewed operation/interface/binding IDs. Direct Rust descriptor invocation is rejected. The retained Rust lowerer belongs to approved catalog execution. Unreferenced Python reflection and explicitly selected custom frontends retain their own trust boundary. The compiler never imports Runtime to decide what it can emit.

Snakepit owns framing, session control, admission, caller disposition and resource authority. Bridge owns language conversion, reviewed foreign routes and guest resource tables. A correlated completion with an invalid semantic result remains completed, with `:invalid_foreign_result`, no published value and quarantine. Loss or an uncorrelated terminal after possible dispatch remains unknown. Neither a reconnect nor a fresh process authorizes replay.

Static/Linked preparation seals the wrapper, exact export table, executable identity and complete installed SDK source inventory. Local paths belong to a separate trusted binding; a remote target requires authenticated agent approval of the exact target program, environment and argv. This is the implemented deployment path described in [Direct](direct.md). General export-table and injected-executor fixtures do not independently qualify every General guest deployment or generated receiver scenario.

## Resource and composition boundaries

The external linked guest supports one active scope and up to 32 retained buffers. Publication is staged until the neutral guest has encoded the complete frame and checked its lease. The host holds the lane until the original owner confirms a new resource. A handle borrows only from its matching authority, domain incarnation, scope generation and owner. Pool selection does not create another resource authority.

The broader Python semantic guest preserves explicit scopes, trusted dynamic receivers and pull iterators. Its result policy and finalizer obligations are independent of the Static retain declaration. Typed General resource lowering, native-local execution, callbacks, rich streams and bulk transfers remain design work; the existing declarations are not callable implementations.

Current Direct clients are serial and pinned. `session_profile` and `continuity` are not accepted Direct options. Full with `pool: false` delegates to the same client. Hosts can compose ready members with an explicit Pool and can select registered targets through Runtime. No facade automatically provisions workers or changes the guest after uncertainty.

Independent custody can restore authority to reconcile and clean up the original process after controller loss. It does not recover an interrupted result or old live handles. Detached source/release verification, signed registry installation and each remote controller/target direction remain distinct qualification gates.

## Pure planning and preserved design declarations

Keep Observer and Env in explicit build tooling. `Build.frontend/2` captures the exports of an application-selected adapter before planning. Only trusted deterministic inventory and emission functions run inside the compiler. Runtime validates the explicitly configured executor's export facts against Pit Core. No release discovers a module from foreign text.

One selected IR record supplies the review view, wrapper shape and native lowering. Its public view includes arity. A repeated exact operation/interface pair is ambiguous even when wrappers have different names and fails before effects. Several interfaces for one operation remain legal. Keep conflicting dependency closures in separate deployments.

`Compiler.Schema` defines the versioned semantic projection. `Frontend.declare/2` and `OperationIR.declared/3` retain reviewed records, variants, results, scoped receivers and stream declarations. The consumer's declared-record and scoped-stream test verifies that semantic model; it does not generate or execute those richer calls. Keep the private native-domain design types for the same reason.

Current encodings are `snakebridge.semantic/1`, operation `/3`, interface `/4`, binding `/1`, Surface `/2`, compiler `/4` and plan ETF `/2`. Python descriptor ABI 2 and General Rust ABI 1 are separate contracts. Neutral frame and body formats belong to Snakepit. An identity encoding change requires a new version, review and regeneration; no migration of old generated data is implied.

User-facing APIs are documented generated calls, context acquisition and public outcomes. SDK hooks, lowering records and local supervisor handles are internal build/composition interfaces. A runtime-only copied call needs Runtime and Pit Core with an explicit executor; observation, custody, scheduling and transport are additional choices. See [source composition](composition_and_packaging.md), [Rust architecture](../native/README.md) and [build/release qualification](build_and_release.md).
