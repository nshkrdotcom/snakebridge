# SnakeBridge architecture skeleton

This greenfield review baseline `1.0.0-dev.0` has one product at `apps/snakebridge` and a root Blitz/Weld tooling project. Extract it as a sibling of `snakepit`; the native product declares that exact local source dependency. No environment-dependent source switch or embedded Snakepit copy is used.

The accompanying `snake_architecture_design.zip` is authoritative rationale and semantics. The product contains the typed compiler IR, explicit frontend, pure planning/emission, dynamic lowering, guest resource kernel and contract tests. Elixir compilation and real Weld qualification were **not executable in the authoring environment**. Publication and production foreign execution are unavailable rather than simulated.

## Source workspace

```bash
mix deps.get
mix blitz.workspace deps_get
mix blitz.workspace compile
mix blitz.workspace test
```

Ordinary Mix also works from `apps/snakebridge` when its sibling source exists. Normal compilation invokes no Python, generator registry, dependency installer or pool. To exercise the actual guest semantics against the canonical sibling SDK:

```bash
PYTHONPATH=apps/snakebridge/priv/snakebridge/python:../snakepit/apps/snakepit/priv/python python3 -B -m unittest discover -s apps/snakebridge/test/python -v
```

## Weld product

`build_support/weld.exs` declares one flat `snakebridge` artifact and rewrites the external source path dependency to the explicit candidate Snakepit version. It does not weld Snakepit inside Bridge. A consumer installing both gets one common contract and one `:snakepit` application.

```bash
mix weld setup --root .
mix weld plan --root . --artifact snakebridge
mix weld project --root . --artifact snakebridge --kind full
```

Exact verification of the unpublished `1.0.0-dev.0` candidate requires a signed `hexpm` candidate registry containing Snakepit and its closure, using Weld's paired `--registry-url` and `--registry-public-key` options. A detached full-path consumer is a separate composition gate, not a substitute for exact archive verification. The companion docset's `verification/verify.py` runs and records those distinct gates when tools/artifacts are available.
