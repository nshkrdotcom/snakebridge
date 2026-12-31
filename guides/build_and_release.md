# Build, installation and release evidence

The candidate package versions are SnakeBridge/Snakepit 2.0.0, both Python SDKs
2.0.0, all three public guest crates 2.0.0, and Sub 0.2.0. A source version does
not establish publication availability. Runtime applications depend on exact
coordinated package versions; development paths remain explicit checkout inputs.

Use OTP 29.1.2, Elixir 1.20.5 built for OTP 29, Rust 1.98.0 and Python 3.13 or
newer. The native targets are Linux GNU and Windows MSVC on x86_64 and aarch64.
A cross-build is build evidence; native ARM64 execution needs a native ARM64 host.

## Authoring and the acyclic release graph

The binding author owns a reviewed observation, canonical parameter/omission
policy, selection, source and environment evidence, and semantic plan. Use the
existing observer task to inspect and then emit precisely that plan:

```sh
mix snakebridge.bind /absolute/libraries.json --plan --tool-receipt /absolute/tools.json --command-output /absolute/fresh-plan-evidence
mix snakebridge.bind /absolute/libraries.json /absolute/output --expect-plan ACTUAL_PLAN_ID --tool-receipt /absolute/tools.json --command-output /absolute/fresh-emission-evidence
mix snakebridge.bind /absolute/libraries.json /absolute/output --expect-plan ACTUAL_PLAN_ID --prepare --tool-receipt /absolute/tools.json --command-output /absolute/fresh-preparation-evidence
```

Run in the observer project or the prepared contracts project that includes its
task. `ACTUAL_PLAN_ID` is the hash returned by the reviewed plan. Preserve the
review and any structural refusal; changing a selected input requires another
review. A plan pin detects drift and does not authorize arbitrary discovery code.

Preparation follows this order:

1. Emit wrapper, exports and typed Rust guest source from the approved plan.
2. Install the Python environment or build the linked Rust guest with real locks.
3. Apply the approved Windows signing policy, timestamp and verify final bytes.
4. Hash those final executable/environment bytes.
5. Build closed deployment schema3 from file hashes, static handler policy,
   target, contracts and plan provenance.
6. Hash the manifest, publish its immutable release directory, then publish the
   host installation binding and the selected deployment pin.

The manifest never includes itself, its selector or an installation report in its
hash-bearing file list. The Rust guest embeds the export release identity, not
the final deployment pin. Python and Rust receive the final manifest path and
pin as trusted launch inputs. A prepared schema3 release has exactly
`manifest.json`, `wrapper.ex` and `exports.json` for generated profiles. Explicit
runtime-only Python profiles have no generated file roles.

Windows preparation accepts an explicit `windows_signing` policy file. It names
separate Python/Rust profiles with exact SignTool/PowerShell and canonical release-sign.ps1 paths and SHA256 pins, publisher certificate thumbprint, policy identity, certificate store and approved HTTPS timestamp service. Python's selected interpreter must already
have the required valid publisher signature; Rust final guest bytes may be
signed only through this policy. Missing credentials, an unsigned required
publisher, a wrong signer or failed timestamp verification stop preparation.
The schema is snakebridge.windows-signing/1; its profiles map has exactly python and rust. Each profile has policy_id, powershell, powershell_sha256, publisher_thumbprint, release_script, release_script_sha256, signtool, signtool_sha256, store_location, store_name, timestamp_url, native_scope_sha256, native_scope_shell_sha256 and native_scope_powershell_sha256. Those last three pins identify the actual Sub tool bundle's build_support/native_scope.py, build_support/native_scope_shell.py and scripts/native-scope.ps1. The caller passes the selected actual base Python image and hash, all three source hashes and a fresh retained evidence directory through the six mandatory native-owner flags. The complete canonical Sub release-sign.ps1 tool bundle is an explicitly installed author-time input. All embedded signatures must satisfy the selected publisher/timestamp policy. No placeholder signature or hash is emitted. Sign before final hashing; any
later executable mutation invalidates the deployment.

## Installation variants

The semantic release does not select a physical carrier or custody provider.
A local binding has exactly `manifest_sha256`, `launcher`, `pyvenv_cfg` and
`guest_transport`. The transport file is approved installation data outside the
semantic/deployment identity. It supplies a closed route and principal-policy
mapping, and, for TLS, numeric application addresses and independent certificate
identity/trust. Credentials remain outside source archives and reports.

`qualified_linked_custody` is true only for a verified Local Direct installation
using managed interaction and stdio. Independent and Remote Direct stdio use
managed leases and set it false. Every local IPC or TLS conversation uses a fixed
grant and sets it false. Owned launches set `bootstrap: true`; an independently
provisioned service uses its explicitly configured external route. A transport
failure never chooses a different carrier or a fresh SDK session.

The example and contract producers create separate Local Direct, leased-stdio
and local-IPC installation bindings for the same sealed release. TLS and remote
routes require approved actual target installation inputs. Keep original helper
versions and receipts available while old native obligations remain unresolved.

## Exact regeneration after source changes

Regenerate removed incompatible locks using the real selected tools. From the
SnakeBridge root, the Rust producer is `cargo generate-lockfile --manifest-path
native/Cargo.toml`; the example and contract guest producers use respectively
`examples/rust/Cargo.toml` and `integration/contracts/guest/Cargo.toml`. The Python
producers are `uv lock --project examples`, `uv lock --project
integration/contracts` and `uv lock --project tools/snakebridge_observer`.
Inspect resulting dependency versions/checksums and then rerun with `--locked`.
These are mechanical outputs only when the complete manifests and source are
already correct; a resolver/build failure requires correcting its source owner.
Never write a guessed lock checksum.

Tool rebuilding and Python environment installation must finish before their
receipt is frozen. After preparing real locks,
dependencies, native artifacts and the actual tool receipt, the contracts
project's authoring.exs, generate.exs, prepare.exs and prepare-reflection.exs each
require `--tool-receipt /absolute/tools.json --command-output /absolute/fresh-evidence`.
Run each with the selected Mix `run --no-start SCRIPT`. Windows prepare.exs and
prepare-reflection.exs additionally take `--windows-signing /absolute/signing-policy.json`.
Signing precedes schema3 final-byte hashing. Remaining guessed fixture artifact
routes and the complete native experiment/saturation preparation are ordinary
source work in this checkpoint, so these commands are not a complete qualification claim.

Authoring commands retain the original Python helper, target bootstrap, selected
target PID, both stream readers and native command tree. Linux uses an original
subreaper scope; Windows uses original non-breakaway Job accounting. The Rust
observer independently joins that same finite protocol before a later compiler
command. A helper exit, cancellation or logical timeout cannot release missing
original wait/scope evidence. These Rust and BEAM owners are source-authored;
native compilation and all four target executions remain required.

## Detached prepublication packages

The sole prepublication coordinator is in Snakepit's existing contracts project:

```sh
mix snakepit.packages prepare --repositories /absolute/repositories --inputs /absolute/inputs.json --output /absolute/packages
mix snakepit.packages verify --artifacts /absolute/packages/artifacts.json --graph all --output /absolute/packages/results
```

It prepares a private three-SDK source-staging Cargo workspace and packages all
three members in one simultaneous offline `cargo package --workspace --registry
crates-io --offline --no-verify` operation. Package creation is only
`packaged_not_verified`. Fresh consumers verify actual crate bytes, normalized
registry dependency metadata, extracted contents, real locks and builds. Only
those consumer roots may patch exactly the three unpublished SDK names to the
verified extracted package directories. No patch points to a live sibling tree.

Hex consumers extract actual package archives and compile their declared exact
closures. Python consumers install real hash-pinned wheels and wheels rebuilt
from the actual sdist in isolated environments. Runtime-only, Direct,
Independent, both-provider, pooled Independent/Runtime, zero-native remote,
external service and separate authoring graphs each require their own actual
witness. Generated wrapper/export/manifest/inventory files are copied and pinned
into the artifact capsule before original checkouts become inaccessible.

No temporary registry, registry server, source welding or fictional unpublished
registry entry is part of this procedure. A prepublication package pass does not
grant publication permission or prove public registry availability.

### Static constrained-service assembly

A constrained Python installation supplies exactly one trusted assembly at
`site-packages/snakebridge_application.py`. Its public function is
`create_adapters(context)`, returning a tuple of one through 64 statically chosen
application adapters. The reviewed runtime profile's `installed_sources` must
include that file's SHA-256. Final environment inventory and launch verification
must match the same bytes. The fixed entry point is source-owned; no manifest,
transport record or protocol request supplies a module or callback name.

The installed launcher reads and checks the approved source without importing it.
Only the neutral driver's authenticated, one-use factory executes that assembly
and calls `create_adapters`. Failed authentication and an attempted second SDK
session cannot import it. A failed factory consumes the same process permit;
it is not retried. Adapters expose unique versioned `app.NAME/N` namespaces, at
most 64 in total, and accept copied values with no scope. Generic reflection and
resource control remain unavailable in this profile. The concrete application
fixture is `integration/contracts/fixtures/foundation/application/snakebridge_application.py`.
`trusted_dynamic` uses the reflection factory independently and does not load
that application assembly.

Windows final preparation also checks the canonical signature tool's returned
`sub.signature-receipt/1`: exact policy/publisher/target, final executable size
and digest, and the actual count of all verified embedded signatures. The
observer emits that bounded receipt before the final deployment record so an
actual authoring run can retain it with its command evidence.
