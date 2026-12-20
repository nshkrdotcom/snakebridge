# Composition and canonical ownership

Lite selects Runtime and Pit Lite. Full selects Pit Full, Runtime, Channel, Compiler, Env and Observer. Runtime depends on Pit Core. Channel owns the Python server. Runtime owns the semantic guest.

| Library apps and future package names |
|---|
| `snakebridge_runtime` |
| `snakebridge_compiler` |
| `snakebridge_env` |
| `snakebridge_observer` |
| `snakebridge_channel` |
| `snakebridge_lite` |
| `snakebridge` |

Keep one package per library app in this graph. Sibling path dependencies
remain source-only. Publication must preserve each edge, optional flag and
private asset owner when resolving versioned packages. Never flatten Full
or redirect a Lite or Core edge to Full. Blitz remains workspace tooling.
The four-root consumer is in SnakeBridge. Release assembly is deferred.

## Independent Python assets

| Package | Source owner | Bundled/installed use |
|---|---|---|
| `snakebridge_guest` | Runtime | Python semantics and one resource authority |
| `snakebridge_channel` | Channel | Authenticated channel and session admission |
| `snakebridge_observe` | Observer | Explicit build-time acquisition only |

`SnakeBridge.Guest.profile/1` accepts a resolved environment (or an explicitly chosen interpreter), worker identity, listener, credential paths, TLS and profile options. It returns a command, argv and child-only environment without launching/installing. Bundled mode uses actual OTP application ownership to locate the two execution asset roots. Installed mode uses `python -I -m snakebridge_channel` and needs no bundle paths. Observer resolves its own asset path through `SnakeBridge.Observer`; its acquisition profile never asks Guest for Python paths.

`python/assemble.py DEST --schema ../snakepit/extensions/snakepit_grpc/priv/proto/snakepit_channel.proto` assembles a self-contained staging tree from the two canonical guest packages and `pyproject.toml`. `--build` explicitly invokes Python's build frontend (requires build dependencies already installed). The source distribution must be rebuildable without either repository; the wheel exposes `snakebridge-guest`. The observer is not included. Schema identity is metadata for the canonical Pit schema; generation equivalence is independently checked by `scripts/check_schema.sh`. There is no implicit install or requirement to publish on PyPI.

## Deployment and trust

Local, remote, or separately managed container guests use the same authenticated channel. TLS is the default; insecure loopback is explicit. The default `contract_bound` profile requires the release export table. Explicit `trusted_dynamic` executes arbitrary Python with guest account privileges. `constrained_service` permits only registered exact-version named handlers and defaults to copied-only results. Neither is a Python sandbox. Resource limits and process privileges are deployment choices. Systemd ownership is optional and requires positive containment evidence; a portable external guest remains attached, never silently downgraded to an owned best-effort process group.

## Configuration

Use explicit options and `SnakeBridge.Env.Spec`/`Resolution`, not global project OS variables. [Configuration](configuration.md) defines the selected policy. [Verification](verification.md) distinguishes actual Python results, tested staging and unrun native steps.

See [foundation refinement](foundations.md) for the authoritative plan, operation reference, adapter and distribution boundaries, and deferred execution paths.
