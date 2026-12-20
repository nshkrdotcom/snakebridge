# Bridge Rust workspace

The observer runs only at build time. The guest crate provides a transport-free
dispatch table. Include each generated file in its own module and register its
EXPORT once. A consumer owns its own Cargo workspace, Cargo.lock, feature and
target pins. The first actual build must resolve and commit the workspace lock.
No vendored dependency or toolchain version is claimed by this skeleton.

Use registry dependencies by default. A manual vendor/<crate>/UPSTREAM.toml
records source URL, package version, exact revision, checksum, license,
notices and local changes. Import pristine sources separately from patches.
Keep generated modules outside vendor. Stage executables outside target/.

## Recorded Cargo input

Produce a trusted Cargo metadata file in the consumer workspace with format version 1, locked dependencies and the intended platform and feature selection. Keep its resolve graph. Supply the exact package ID from that file. Recorded metadata contains host paths and belongs in the trusted build environment.

    [
      {"language":"rust","module":"Client.Text","cargo_metadata":"metadata.json",
       "package_id":"EXACT_ID_FROM_PACKAGES","lockfile":"Cargo.lock",
       "toolchain":"PINNED_RUSTC","target":"x86_64-pc-windows-msvc"}
    ]

The bind task locates one library target and records package, version, source, active features, lock digest and module digest. Target and toolchain are operator declarations. It does not invoke Cargo, validate the complete dependency tree or prove that cfg and reexports match the built artifact. The reviewed release requires an actual typed dispatch build with those inputs. Direct source mode remains available for a handwritten facade.
