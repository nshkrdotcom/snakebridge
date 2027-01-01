# Approved guest execution

This unreleased foundation checkpoint still has ordinary native, observer and joined qualification-fixture work open. The agent2 and common Remote Direct facade are now authored in the coordinated Sub source; their full native assertions and routed consumer joins remain open. The selected 2.0.0 interfaces are source changes, not a completed release. Remote source branches do not establish the required actual two-host evidence.

`SnakeBridge.Direct` assembles a reviewed Bridge profile with Pit's owned Guest shell and an explicit Sub custody provider. It validates the installed deployment before acquisition. The same semantic definitions can also be used with an attached Endpoint and a genuine external PG3 service. Custody, application conversation and carrier are separate choices; no Bridge socket manager or second resource registry is introduced.

## Reviewed local installation

Prepare the generated wrapper, export table and guest with the source-owned authoring pipeline in [build and release](build_and_release.md). `SnakeBridge.Launch.profile(releases, language, release_id)` resolves the approved selector; its four-argument form additionally pins the manifest's independently approved SHA-256. A profile contains exactly language, digest, manifest, manifest_sha256, exports and binding. The `exports` field is nil only for an explicitly reviewed non-generated Python ABI2 profile.

A local binding is `{:local, absolute_binding_path}`. The binding JSON has exactly `manifest_sha256`, `launcher`, `pyvenv_cfg` and `guest_transport`. Rust's `pyvenv_cfg` is null. Python binds the private environment configuration by path and actual digest. The approved transport file contains the installed principal policies and the selected managed/local/TLS route; TLS credentials and trust roots are private installation inputs outside the public semantic report and deployment seal.

```elixir
{:ok, profile} = SnakeBridge.Launch.profile(releases, "python", MyBindings.digest(), approved_pin)
{:ok, pid} = SnakeBridge.Direct.start_link(
  profile: profile,
  principal: approved_principal,
  admission_policy: reviewed_admission_policy,
  custody: %{provider: Snakepit.Sub.Binding},
  interaction: :managed,
  channel: :stdio
)
```

`approved_principal` is the exact trusted host principal. `reviewed_admission_policy` checks the principal, requested operation/interface, approved catalog/binding, deployment and required guarantees, then returns Pit's exact evidence and grant. A request, export row or guest advertisement cannot authorize itself. The private integration fixture demonstrates a closed policy for its own reviewed catalog in `scripts/fixture_installation.exs`; applications supply their own trust decision.

Wait for readiness with `SnakeBridge.Direct.await_ready/2`, then obtain the pinned context with `context/1`. Every generated call carries the selected operation/interface reference and original attempt budget. Competing normal calls to one serial endpoint refuse as busy. Use distinct clients for independent progress. An ordinary foreign exception is completed execution with an error; an invalid foreign result may quarantine its resource domain. Lost post-dispatch evidence produces an unknown outcome. No automatic replay is permitted.

## Carriers and custody

The selected custody provider is either Local Direct, Local Independent, Remote Direct or Remote Independent. Its interaction is managed, custody-only or hybrid. All twelve cells belong to the foundation source and qualification inventory; their actual positive host evidence is recorded separately. A carrier failure never selects another carrier.

For managed interaction, `channel: :stdio` uses the protected inherited bootstrap and managed message stream. Approved local IPC uses `channel: :local`. Explicit application TLS uses the closed `{:carrier, Snakepit.Carrier.TLS, spec}` route and approved certificate/trust profiles; numeric routing and certificate peer identity are independent fields. Local and TLS application carriers use a fixed finite guest grant. Hybrid additionally retains managed diagnostics/native control, without making the application stream the custody controller.

`qualified_linked_custody` in the installed guest transport is true only for the verified Local Direct, managed, stdio composition. It is false for Independent, Remote Direct, local IPC, TLS and external services. Local Direct managed stdio has linked lifetime. Managed stdio with Independent or Remote Direct uses a finite managed lease with independent native and guest horizons. A host cannot turn an arbitrary route into linked lifetime by changing a Hello field or a timeout. Use separate approved installation bindings for these route variants; they may reference the same sealed semantic deployment.

Independent custody is supplied as a map with provider `Snakepit.Sub.Independent`, the explicit local or authenticated remote client, namespace, exclusive durable record and selected containment. Its persistent record remains an obligation until actual matching cleanup evidence settles it. Root or helper exit does not by itself establish process-group or Windows Job cessation.

Remote Direct uses the explicit remote provider and configured Sub agent profile. Select managed stdio or an authenticated network carrier. Both local IPC forms require a peer PID on the controller host and fail before remote acquisition.

Supply the remote installation evidence in this form.

```elixir
%{language: "python", digest: MyBindings.digest(),
  manifest: controller_manifest_path, manifest_sha256: approved_pin,
  exports: controller_exports_path,
  binding: {:remote, %{manifest: target_manifest_path, transport: target_transport_path}}}
```

The controller verifies portable approved manifest/export evidence. The target control/installation authority verifies the actual target executable and environment before launch. Hello binds the approved deployment to the authenticated live peer and incarnation. A controller-local file check is not remote filesystem attestation. Obtain exact executable/argv from `Launch.resolve/1`; do not reconstruct or shorten the isolated Python startup arguments. Missing profiles, incompatible carriers, wrong identities and malformed routes refuse before acquisition.

## Python and Rust installed profiles

The schema3 seal records guest_message4, retained PG3/1 value encoding, handler ABI2, selected Bridge ABI, Surface3 plan ID, compiler5 identity, exact SDK versions and the five-field static handler policy. The SDK constructs one immutable SessionContext after admission and invokes one statically selected factory. A decoded request never selects a module or factory.

Linked `snakebridge.owned/3` supports Python and Rust under contract_bound admission with exactly the sealed wrapper and export table. Linked values are bounded copies or scoped typed handles; each direction has one cumulative node/byte/depth budget. Optional parameter omission follows the reviewed canonical record. Omission does not insert None, and nullable does not imply optional. Rust f32 conversion is native binary32 rounding, not a widened float approximation.

Python `snakebridge.python/2` preserves ordered kwargs/dicts, bounded bigint, tuple/set/frozenset and cursor/resource semantics. Contract-bound reflection requires its exact approved export table. Trusted dynamic reflection requires explicit trusted-host policy. Constrained service exposes only statically installed approved app operations with copied-only limits. A deliberate runtime-only plan has no invented wrapper or exports. The simple custom `snakebridge.rust/1` executor surface is distinct from an installed owned3 guest.

Python startup retains `-I -B -S`, the approved private site directory, bounded non-symlink inventory and exact launcher/configuration binding. Workloads depending on editable installs, `.pth` hooks or unapproved site packages must be packaged into that installation. The interpreter, standard library, loader and foreign implementation remain trusted. No hostile-runtime isolation is claimed.

## Resources and terminal cleanup

Open a scope with `SnakeBridge.Runtime.open_scope/2`, put it into the context, and use generated retain/borrow/release operations. Handles are inert values fenced by authority, domain/incarnation, scope/generation, owner and resource identity. Their creating process owns the context. A stale token, another owner's context or a mismatched resource kind refuses before effect. Linked limits are at most one scope and 32 live handles; Python ABI2 has its independently negotiated richer horizon.

Resource results are staged until the complete response passes encoding and final grant checks. Commit publishes once and performs no fallible foreign finalization. Abort and close return cached typed CleanupResult. Python finalizers returning ordinary False succeed normally; a raise or hang leaves unresolved cleanup. Revocation precedes foreign finalization, and failed debt is retained. A late terminal metadata refinement cannot reopen a caller result, publish a late reference or release cleanup debt.

`SnakeBridge.Direct.stop/1` returns actual custody cleanup evidence. Preserve unresolved obligations, original records, identity pins and required old helpers. After controller loss, `reclaim/1` is cleanup-only successor recovery with the original record/route/namespace. It does not adopt an application session, revive a handle or replay an uncertain invocation. An externally provisioned service has its own lifecycle owner; stopping an attached Endpoint does not grant Sub kill authority. Every SDK process serves once. A new session requires a fresh process/incarnation and does not discharge predecessor debt.

See [verification](verification.md) for the exact source, native-host, package and blind-FFI evidence boundaries.
