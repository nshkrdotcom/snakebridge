# Bridge Rust workspace

Build the development observer with the pinned Rust toolchain and `cargo build --locked -p snakebridge-rust-observer` here. The [Markdown crate](../examples/rust) shows the separate guest build.

The observer runs only at build time. The guest crate provides the General
dispatch table and the feature-gated `linked` handler (enabled by default).
Neither owns a transport. Include each General generated file in its own module and register its
`EXPORTS` table once. A consumer owns its own Cargo workspace, Cargo.lock, feature and
target pins. Commit the resolved lock with the workspace and verify builds using `--locked`.

Use registry dependencies by default. A manual vendor/<crate>/UPSTREAM.toml
records source URL, package version, exact revision, checksum, license,
notices and local changes. Import pristine sources separately from patches.
Keep generated modules outside vendor. Stage executables outside target/.

## Dependency and ownership rules

The [native architecture](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/native-rust.md) governs the workspace. Keep observation, transport and language-runtime ownership outside `guest`. The linked handler uses the neutral `snakepit-wire` contract, JSON values and OS randomness for fresh resource identities; it does not launch processes or select a transport. Keep parsing in the observer library. Its CLI owns file and console effects. Workspace dependency versions and safety lints apply to both crates. The integration consumer compiles one concrete facade separately. Feature additions must compose when several generated libraries share a host.

The paired guest SDK exposes constructors, read-only accessors and `invoke`. The driver authenticates the launch, bounds input and checks deployment. `invoke` matches exactly one operation/interface pair, ABI and remaining budget. Only then can a generated private adapter consume `Matched`, check argument types and call an ordinary Rust function. This is an internal build interface shared with the generator. Neither crate is a published ABI.

The private `native` module preserves design shapes for a future in-process resource domain. That adapter is not implemented. The separate `linked` module already owns the external guest's scoped buffer table, staged publication and release. The neutral Pit guest owns its serving loop. Share immutable exports and preserve one serial lane per active domain. Keep callbacks, reentrant dispatch and cross-lane pointer access disabled. A future NIF or C adapter must live outside these safe crates, with reviewed scheduling, allocation and unwind rules.

## Recorded Cargo input

Produce a trusted Cargo metadata file in the consumer workspace with format version 1, locked dependencies and the intended platform and feature selection. Keep its resolve graph. Supply the exact package ID from that file. Recorded metadata contains host paths and belongs in the trusted build environment.

    [
      {"language":"rust","module":"Client.Text","cargo_metadata":"metadata.json",
       "package_id":"EXACT_ID_FROM_PACKAGES","lockfile":"Cargo.lock",
       "toolchain":"PINNED_RUSTC","target":"x86_64-pc-windows-msvc"}
    ]

The bind task locates one library target and records package, version, source, active features, lock digest and module digest. Target and toolchain are operator declarations. It does not invoke Cargo, validate the complete dependency tree or prove that cfg and reexports match the built artifact. The reviewed release requires an actual typed dispatch build with those inputs. Direct source mode remains available for a handwritten facade.

## Linked owned values and terminal errors

The linked table uses `snakepit_wire::HandlerResult` for invocation and output
conversion. `HandlerError::Foreign(String)` is a completed foreign failure with
bounded text; `InvalidResult(String)` is completed execution with invalid result
representation. `Protocol(&'static str)` terminates the session. Input conversion
continues to use the wire validation result and can convert via `?`.

A linked Rust function may take owned values, immutable text or byte slices.
The guest borrows &str and &[u8] for the duration of the call. Vec<u8> inputs
copy just the selected range. The frame codec checks ordering and full
coverage across all arguments. The guest checks that a retained result
occupies the complete output tail. Fenced buffer handles avoid retransmission.
Release validates all zero to 32 distinct live fenced handles,
stages one remove-many operation and changes the table only on commit. Abort
preserves the complete pre-call inventory.
