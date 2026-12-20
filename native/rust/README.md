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
