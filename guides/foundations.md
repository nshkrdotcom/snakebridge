# RFC 002 foundation refinement (D-17–D-26)

See the coordinated [architecture docset](https://github.com/nshkrdotcom/docs/tree/main/snake-v2-architecture), `20261219/foundations.md`. This is an architecture and skeleton revision only.

| Area | Current skeleton | Deferred |
|---|---|---|
| Canonical compiler | `Compiler.OperationIR`, Inventory projections, `Surface.plan`/`review`/`emit(plan, expected)`; emit directly from selected records | Rich types and full semantic discovery |
| Identity | Origin/item/projection and canonical ABI semantic fingerprint; exact pair list | Verified origin discovery, specialization machinery and complete upgrade classifier |
| Frontends | Explicit `Compiler.Frontend` and host-configured `Runtime.Frontend` ABI map; `Lite.connect_profile` seam | New languages; generic resolution/observation/build orchestration |
| Admission | Wrappers supply `Invocation.ref` and the authority builds the approved native dispatch; Python guest checks actual module route against trusted export table | Table staging/authenticated deployment, generated receiver authority and live qualification |
| Resource/data | Domain fences in Python guest and wire; existing trusted dynamic scope controls | Typed resource IR lowering, native-local execution, bulk transfers |
| Causality | Rust dispatch distinguishes rejected, completed and unknown; durable worker refuses referenced work | Full durable admission and streams |
| Packages/recipes | `Compiler.Integration.Recipe` and `PackageManifest` design shapes, pair diff | Recipe execution, publication/signing, detached package qualification |

`Surface.plan` is the authoritative in-memory plan, with validated per-language lowering records. `Surface.review` provides the public review view; emit does not reselect from observation. The explicit-selection Python/Rust conveniences project into the same IR. Foreign syntax remains frontend specific. Current types remain bounded dynamic Python and owned Rust scalar calls. A declared library origin is evidence, not authenticated ownership. Unresolved origins are for local development only. The current projection is `direct`; arbitrary generic specialization remains unimplemented. Public names, docs, generation, artifacts and deployment approval do not redefine semantic interface identity.

The executing authority owns generated lowering. Direct reflection selects an explicit frontend. The compiler never imports Runtime. Python resource/cursor convenience remains profile-specific. Generated calls carry a semantic pair on the actual operation; the host authorizes the exact request and the guest verifies dispatch. The generated module-call export table must be supplied by a trusted deployment. Missing table or referenced custom/receiver dispatch rejects. Generated method/attribute receivers are intentionally blocked in the selection ledger until typed receiver authority exists. Existing trusted dynamic Python remains separate. Live generated Python qualification is blocked, not claimed. Preserve original-owner publication and resource scope rules.

The generated package/recipe shapes are not a registry or publication implementation. Independently maintained generated packages should use canonical Runtime/Core; native build, observation, distribution and Full conveniences remain optional. No automatic native download or install at invocation. Review semantic and public API changes separately from artifact and documentation changes.

Greenfield versions: body `snakepit.body/3`, operation `/3`, interface `/4`, binding `/1`, Surface `/2`, compiler `/4`, plan ETF `/2`; Python descriptor ABI 2 and Rust ABI 1 are independent. Durable prototype schema 4 is dynamic-only. No build, test, native dispatch or runtime qualification was performed. See [verification](verification.md).

Existing executable consumer fixtures are not a verification result. Some positive generated-Python and receiver scenarios now require the deferred approved export-table and receiver profiles; retain these as blocked acceptance obligations rather than treating a skipped or refused call as success. The model policies in fixtures are not production authorization.

## Review boundaries

One selected IR record supplies the review view, wrapper shape and native lowering. The public view includes arity. A repeated exact pair in a dispatch table is ambiguous even when the wrappers have different names. Reject it before effects. Several interfaces for one operation remain legal. Keep conflicting dependency closures in separate deployments. Missing origin is local development only. Conflicting origin evidence requires a new decision.

The selected authority resolves the local catalog, checks arguments, constructs the route and verifies principal-bound admission. Snakepit applies the installed result definition before releasing the owner. Snakepit alone settles the attempt. A correlated completion with a bad semantic value remains completed with `:invalid_foreign_result`, no value and quarantine before reuse. A lost or uncorrelated terminal after possible dispatch is unknown. A rejected or uncertain attempt cannot become successful through an adapter.

The consumer fixtures use `__snakebridge_bindings__/0` as an independent model input. That map describes what the client expects. A production policy needs evidence from the actual approved deployment. The generated receiver profile remains blocked. Dynamic scope scenarios exercise a separate explicit trust profile and do not qualify generated methods.

## Boundaries before implementation

Follow [D-27 through D-34](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/boundaries.md). Keep the Observer and Env in build tooling. `Build.frontend/2` captures the exports of an explicitly selected adapter. Only trusted deterministic inventory and emission functions run inside the compiler. The Runtime shell supplies executor export facts to Pit Core. No release may depend on discovering a module from foreign text.

The compiler owns an opaque snapshot. Consume `Surface.review/1` and emit from the original snapshot with its reviewed ID. Internal syntax, selection, lowering and report representations can evolve independently. Use `snakebridge.semantic/1` for operation, interface and binding fingerprints. Compiler-local review pins and generated byte digests serve other purposes. An encoding change needs a distinct version, new review and regeneration. Cross-target reference vectors are required before publication. No migration of old data is in scope.

The user-facing surface consists of documented generated calls, context acquisition and public outcomes. Treat SDK hooks, lowering records and local supervisor handles as private. Keep a dependency-free copied call possible and select lifecycle and transport at host composition. See [Rust architecture](../native/rust/README.md) for the native adapter contract.

## Foundation freeze · D-43–49

Use the [cross-repository contracts](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/foundation-freeze.md). These are design targets. Unsupported session profiles and rich declaration lowering remain explicit build or connection errors.

- `Compiler.Schema` defines the versioned projection used by `Identity.operation/1` for both native and qualified interfaces. `Frontend.declare/2` takes reviewed evidence through `OperationIR.declared/3`. The same reviewed IR must drive documentation, wrapper, host definition and independent guest exports. Reject unsupported shapes before generation. B1 covers a Rust record with a domain result and a scoped Python method with a stream.
- The canonical concurrent wire source is Pit gRPC's `snakepit_session.proto`. Python `snakebridge_channel/session.py` and Rust `guest/src/session.rs` describe the post-negotiation guest ports. They require a negotiated release, bounded frames, lanes, dual credit, separate cancellation and cessation, and explicit attachment cleanup. The existing unary descriptor gate covers only the serial profile. Concurrent code generation and interoperability are pending.
- Lite forwards `session_profile: :multiplex` and `continuity: :stateless` independently. Defaults are serial and pinned. Only a dedicated local Sub Direct guest can use automatic installed approval. Revalidate every new dispatch. B3 covers delegated denial. B4 uses `Lite.await_ready/2` to observe replacement and count effects without replay.
- Pit owns custody quarantine. No guest SDK may infer authority from a process restart. Both root pairs resolve one canonical application per package. Detached packaging remains an unqualified release gate.
