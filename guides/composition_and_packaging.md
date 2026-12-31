# Source composition and package ownership

This unreleased foundation checkpoint still has ordinary native, observer and joined qualification-fixture work open. The agent2 and common Remote Direct facade are now authored in the coordinated Sub source; their full native assertions and routed consumer joins remain open. The selected 2.0.0 interfaces are source changes, not a completed release. Remote source branches do not establish the required actual two-host evidence.

| Package | Responsibility | Runtime closure |
|---|---|---|
| snakebridge_runtime | Context, semantic calls, canonical conversion and result projection | snakepit_core only |
| snakebridge_compiler | Pure deterministic observation/IR/plan/emission | Authoring only |
| snakebridge_env | Explicit interpreter selection and environment evidence | Authoring only |
| snakebridge_observer | Trusted discovery, generation, signing and sealing | Authoring only |
| snakebridge | Verified deployment selection and explicit host assemblies | Runtime plus the selected Snakepit worker |

Generated clients depend on `snakebridge_runtime` at exact version 2.0.0. They
carry approved operation/interface references and binding metadata; they do not
load foreign code, spawn processes, select credentials or start application
supervisors. One runtime module/application owner serves multiple generated
clients. Authoring namespaces must not collide with generated or runtime modules.

The host may use the neutral Runtime API with an injected executor, an attached
Endpoint, Direct custody, Independent custody, or explicit fixed-member Pool and
Runtime composition. The common admission owner stays in Snakepit. Bridge does
not add another scheduler, session database, custody manager or replay policy.

Python `snakebridge-guest==2.0.0` depends on `snakepit-guest==2.0.0` and requires
Python 3.13+. The linked owned/3 handler and rich Python ABI2 adapter both use the
same SDK2 driver. The adapter keeps one Guest/table/staging owner. A session's
factory runs only after its immutable authenticated context is established.

Rust `snakebridge-guest = "=2.0.0"` uses exact-version neutral guest/wire SDKs.
Development manifests may also state local paths; normalized public packages
retain versioned registry requirements. The optional `tls` feature selects its
explicit transport dependencies. Observer and custody implementation crates are
excluded from public guest SDK packages. The independent custom Rust descriptor
contract remains a separately selected API; it is not an old linked-guest reader.

The five main Bridge package graphs are runtime-only, Direct, Independent, both
providers and Independent with Pool/Runtime. Additional detached external-service
and authoring-only consumers prove their smaller closures. External-service
consumers have no Sub application or native helper; their service owner remains
responsible for process creation and physical cleanup.

Use the single [prepublication coordinator](build_and_release.md) for actual
Cargo, Hex and Python verification. All archive/extracted content and consumer
locks must be real. Public SDK releases need not already exist in registries.
Only the private extracted-package fixture patches unpublished Cargo SDK names;
release manifests contain no such overrides. Runtime packages never import live
sibling source, compiler/observer code or a temporary package registry.
