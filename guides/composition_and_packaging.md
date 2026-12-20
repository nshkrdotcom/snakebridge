# Composition, guest deployment and packaging

**Release boundary.** Lite and Full must coexist in one dependency graph. Each shared OTP app, module and private asset has one source owner. The current flat Weld commands below exercise an isolated Full fixture only. Never ship that projection or rewrite a shared leaf to the Full root in a consumer release. Publication requires a detached mixed consumer with duplicate-owner checks. See [composition policy](https://github.com/nshkrdotcom/docs/blob/main/snake-v2-architecture/20261219/lite.md).

## Native and projected dependency graph

```text
snakebridge_lite (apps/snakebridge_lite) --> snakebridge_runtime + snakepit_lite

snakebridge (apps/snakebridge)
  |-- snakepit [Full]
  |-- snakebridge_channel --> snakebridge_runtime + snakebridge_env
  |-- snakebridge_runtime --> snakepit_core [source]
  |-- snakebridge_compiler [pure, no product deps]
  |-- snakebridge_env [no product deps]
  `-- snakebridge_observer --> snakebridge_env + snakebridge_compiler
```

The tooling-only root discovers `apps/*`, `core/*`, `tools/*`. The integration projects are independent fixtures. The compiler emits the Runtime ABI without importing Runtime. The Full source root includes the Pit composition; custom callers can use Runtime + Pit Core alone. Observation has no Runtime or Pit edge. No Bridge registry or worker supervisor starts implicitly.

The authored Runtime dependency is fixed. The explicit publication wrapper stages a content-addressed copy with the dependency translated to `{:snakepit, "~> 1.0.0"}`. Real Weld then uses the staged graph, rooted at `apps/snakebridge`, to flatten the Full closure. No dependency-mode OS variable, fallback based on directory presence, undocumented manifest option, private Hex dependency or duplicated Core. Lite is source-only. Its eventual Weld projection is deferred. See [native and projection commands](build_and_release.md).

## Independent Python assets

| Package | Source owner | Bundled/installed use |
|---|---|---|
| `snakebridge_guest` | Runtime | Python semantics and one resource authority |
| `snakebridge_channel` | Channel | Authenticated channel and session admission |
| `snakebridge_observe` | Observer | Explicit build-time acquisition only |

`SnakeBridge.Guest.profile/1` accepts a resolved environment (or an explicitly chosen interpreter), worker identity, listener, credential paths, TLS and profile options. It returns a command, argv and child-only environment without launching/installing. Bundled mode uses actual OTP application ownership to locate the two execution asset roots. Installed mode uses `python -I -m snakebridge_channel` and needs no bundle paths. Observer resolves its own asset path through `SnakeBridge.Observer`; its acquisition profile never asks Guest for Python paths. In the flat product the private trees merge without independent copies of authored files.

`python/assemble.py DEST --schema ../snakepit/extensions/snakepit_grpc/priv/proto/snakepit_channel.proto` assembles a self-contained staging tree from the two canonical guest packages and `pyproject.toml`. `--build` explicitly invokes Python's build frontend (requires build dependencies already installed). The source distribution must be rebuildable without either repository; the wheel exposes `snakebridge-guest`. The observer is not included. Schema identity is metadata for the canonical Pit schema; generation equivalence is independently checked by `scripts/check_schema.sh`. There is no implicit install or requirement to publish on PyPI.

## Deployment and trust

Local, remote, or separately managed container guests use the same authenticated channel. TLS is the default; insecure loopback is explicit. The default `contract_bound` profile requires the release export table. Explicit `trusted_dynamic` executes arbitrary Python with guest account privileges. `constrained_service` permits only registered exact-version named handlers and defaults to copied-only results. Neither is a Python sandbox. Resource limits and process privileges are deployment choices. Systemd ownership is optional and requires positive containment evidence; a portable external guest remains attached, never silently downgraded to an owned best-effort process group.

## Configuration

Use explicit options and `SnakeBridge.Env.Spec`/`Resolution`, not global project OS variables. [Configuration](configuration.md) defines the selected policy. [Verification](verification.md) distinguishes actual Python results, tested staging and unrun native steps.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.
